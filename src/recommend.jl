"""
Package-to-package recommendation.

Given a package name, PackageZukan combines:

1. description similarity (what the package does),
2. GitHub topic / dependency-community similarity (where it belongs),
3. dependency-profile overlap and co-usage (what people install with it).

No LLM or external recommendation service is used; everything is computed
locally from the registry and the metadata snapshot.
"""

function _recommendable(item::PackageItem; include_jll::Bool, include_stdlib::Bool)::Bool
    item.name == "julia" && return false
    endswith(item.name, "Generated") && return false
    include_jll || !item.is_jll || return false
    include_stdlib || !item.is_stdlib || return false
    return true
end

function _co_usage_scores(engine::PackageSearchEngine, src_idx::Int)::Dict{Int, Float64}
    scores = Dict{Int, Float64}()
    for user in engine.dependents[src_idx]
        deps = engine.dep_ids[user]
        isempty(deps) && continue
        weight = 1.0 / sqrt(max(length(deps) - 1, 1))
        for dep in deps
            dep == src_idx && continue
            scores[dep] = get(scores, dep, 0.0) + weight
        end
    end
    for dep in engine.dep_ids[src_idx]
        users = engine.dependents[dep]
        isempty(users) && continue
        # Ubiquitous infrastructure would otherwise dominate every recommendation.
        length(users) > 500 && continue
        weight = 0.35 / sqrt(length(users))
        for user in users
            user == src_idx && continue
            scores[user] = get(scores, user, 0.0) + weight
        end
    end
    return scores
end

function _normalize_scores(scores::Dict{Int, Float64})::Dict{Int, Float64}
    isempty(scores) && return scores
    max_score = maximum(values(scores))
    max_score <= 0.0 && return scores
    return Dict(k => v / max_score for (k, v) in scores)
end

function _reason_topics(src::PackageItem, candidate::PackageItem)::Vector{String}
    isempty(src.topics) && return String[]
    shared = intersect(Set(src.topics), Set(candidate.topics))
    isempty(shared) && return String[]
    ordered = [t for t in src.topics if t in shared]
    return first(ordered, min(length(ordered), 3))
end

function _reason_shared_deps(engine::PackageSearchEngine, src_idx::Int, cand_idx::Int)::Vector{String}
    shared = intersect(engine.dep_sets[src_idx], engine.dep_sets[cand_idx])
    isempty(shared) && return String[]
    names = [engine.items[i].name for i in shared]
    sort!(names; by = lowercase)
    return first(names, min(length(names), 3))
end

function _recommendation_reasons(
    engine::PackageSearchEngine,
    src::PackageItem,
    src_idx::Int,
    candidate::PackageItem,
    cand_idx::Int,
    description_score::Float64,
    co_score::Float64,
)::Vector{String}
    reasons = String[]
    topics = _reason_topics(src, candidate)
    !isempty(topics) && push!(reasons, "共通トピック: " * join(topics, ", "))
    shared_deps = _reason_shared_deps(engine, src_idx, cand_idx)
    !isempty(shared_deps) && push!(reasons, "共通の依存: " * join(shared_deps, ", "))
    if !isempty(src.owner) && lowercase(src.owner) == lowercase(candidate.owner)
        push!(reasons, "同じ作者・組織")
    end
    if co_score > 0.15
        push!(reasons, "一緒に使われています")
    end
    if description_score > 0.20 && length(reasons) < 3
        push!(reasons, "説明が類似")
    end
    return first(reasons, min(length(reasons), 3))
end

"""
    similar_packages(engine, name; topk=12, include_jll=false, exclude_deps=true)

Returns packages that are content- and community-similar to `name`. Direct
dependencies and direct dependents are excluded by default so the result is a
useful "alternative / neighbouring package" list rather than a dependency dump.
"""
function similar_packages(
    engine::PackageSearchEngine,
    name::AbstractString;
    topk::Int = 12,
    include_jll::Bool = false,
    include_stdlib::Bool = true,
    exclude_deps::Bool = true,
    page::Int = 1,
)::Vector{SearchResult}
    src_idx = _resolve_index(engine, name)
    src_idx == 0 && return SearchResult[]
    src = engine.items[src_idx]
    n = length(engine.items)

    desc_scores = score_view(engine.index.description_view, extract_package_description_features(src))
    topic_scores = score_view(engine.index.topic_view, extract_package_topic_features(src))
    text_scores = score_view(engine.index.text_view, extract_package_text_features(src))
    co_scores = _normalize_scores(_co_usage_scores(engine, src_idx))
    dep_set = engine.dep_sets[src_idx]
    dependent_set = Set(engine.dependents[src_idx])

    candidates = Vector{Tuple{Float64, Int, Float64, Float64, Float64, Float64}}()
    for i in 1:n
        i == src_idx && continue
        item = engine.items[i]
        _recommendable(item; include_jll, include_stdlib) || continue
        # Direct dependencies are already installed with the package. Direct
        # dependents are useful neighbours, so keep them with a small penalty.
        exclude_deps && i in dep_set && continue
        _family_key(item) == _family_key(src) && continue

        ds = Float64(desc_scores[i])
        ts = Float64(topic_scores[i])
        xs = Float64(text_scores[i])
        co = get(co_scores, i, 0.0)
        shared = length(intersect(dep_set, engine.dep_sets[i]))
        union_size = length(dep_set) + length(engine.dep_sets[i]) - shared
        jac = union_size == 0 ? 0.0 : shared / union_size
        owner_bonus = (!isempty(src.owner) && lowercase(src.owner) == lowercase(item.owner)) ? 0.03 : 0.0
        dependent_penalty = i in dependent_set ? 0.02 : 0.0
        total = 0.50 * ds + 0.22 * ts + 0.13 * xs + 0.10 * co + 0.10 * jac +
                0.03 * engine.popularity[i] + owner_bonus - dependent_penalty
        total <= 0.012 && continue
        push!(candidates, (total, i, ds, ts, xs, co))
    end

    isempty(candidates) && return SearchResult[]
    sort!(candidates; by = x -> (-x[1], x[2]))
    offset = (max(page, 1) - 1) * topk
    order = _diversified_order(engine, candidates, topk; max_per_key = 2)
    results = SearchResult[]
    for rank in Iterators.take(Iterators.drop(order, offset), topk)
        total, i, ds, ts, xs, co = candidates[rank]
        item = engine.items[i]
        reasons = _recommendation_reasons(engine, src, src_idx, item, i, ds, co)
        push!(results, SearchResult(item, total, xs, ts, ds, engine.popularity[i], reasons))
    end
    return results
end

"""
    together_packages(engine, name; topk=12)

Finds packages that tend to be installed alongside `name`, based on packages
that depend on both (co-usage) and shared dependency neighbourhoods.
"""
function together_packages(
    engine::PackageSearchEngine,
    name::AbstractString;
    topk::Int = 12,
    include_jll::Bool = false,
    include_stdlib::Bool = true,
)::Vector{SearchResult}
    src_idx = _resolve_index(engine, name)
    src_idx == 0 && return SearchResult[]
    src = engine.items[src_idx]
    co_scores = _normalize_scores(_co_usage_scores(engine, src_idx))
    isempty(co_scores) && return SearchResult[]

    desc_scores = score_view(engine.index.description_view, extract_package_description_features(src))
    topic_scores = score_view(engine.index.topic_view, extract_package_topic_features(src))
    dep_set = engine.dep_sets[src_idx]

    candidates = Vector{Tuple{Float64, Int, Float64, Float64, Float64, Float64}}()
    for (i, co) in co_scores
        i == src_idx && continue
        item = engine.items[i]
        _recommendable(item; include_jll, include_stdlib) || continue
        i in dep_set && continue
        _family_key(item) == _family_key(src) && continue
        ds = Float64(desc_scores[i])
        ts = Float64(topic_scores[i])
        total = 0.70 * co + 0.15 * ds + 0.10 * ts + 0.05 * engine.popularity[i]
        total <= 0.012 && continue
        push!(candidates, (total, i, ds, ts, Float64(co), Float64(co)))
    end
    isempty(candidates) && return SearchResult[]

    sort!(candidates; by = x -> (-x[1], x[2]))
    order = _diversified_order(engine, candidates, topk; max_per_key = 2)
    results = SearchResult[]
    for rank in Iterators.take(order, topk)
        total, i, ds, ts, co, _ = candidates[rank]
        item = engine.items[i]
        reasons = String[]
        examples = Tuple{Float64, String}[]
        for user in engine.dependents[src_idx]
            if i in engine.dep_sets[user]
                push!(examples, (engine.popularity[user], engine.items[user].name))
            end
        end
        sort!(examples; by = first, rev = true)
        names = first([x[2] for x in examples], min(length(examples), 2))
        !isempty(names) && push!(reasons, "同じパッケージと一緒に使われています: " * join(names, ", "))
        !isempty(intersect(Set(src.topics), Set(item.topics))) &&
            push!(reasons, "共通トピック: " * join(_reason_topics(src, item), ", "))
        isempty(reasons) && push!(reasons, "依存関係の使われ方が類似")
        push!(results, SearchResult(item, total, 0.0, ts, ds, engine.popularity[i], reasons))
    end
    return results
end

"""
    recommend_from_stack(engine, names; topk=12, exclude_deps=true) ->
        (results, resolved_names, unknown_names)

Recommends packages for a set of packages the user already uses. Direct
dependencies of the stack are excluded by default because they are already
pulled in automatically.
"""
function recommend_from_stack(
    engine::PackageSearchEngine,
    names::Vector{String};
    topk::Int = 12,
    include_jll::Bool = false,
    include_stdlib::Bool = true,
    exclude_deps::Bool = true,
)
    resolved = String[]
    unknown = String[]
    indices = Int[]
    for name in names
        i = _resolve_index(engine, name)
        if i == 0
            push!(unknown, name)
        else
            push!(indices, i)
            push!(resolved, engine.items[i].name)
        end
    end
    isempty(indices) && return (SearchResult[], resolved, unknown)

    text_q = String[]
    topic_q = String[]
    desc_q = String[]
    co_scores = Dict{Int, Float64}()
    stack_deps = Set{Int}()
    stack_set = Set(indices)
    for i in indices
        item = engine.items[i]
        append!(text_q, extract_package_text_features(item))
        append!(topic_q, extract_package_topic_features(item))
        append!(desc_q, extract_package_description_features(item))
        union!(stack_deps, engine.dep_sets[i])
        for (k, v) in _co_usage_scores(engine, i)
            co_scores[k] = get(co_scores, k, 0.0) + v
        end
    end
    co_scores = _normalize_scores(co_scores)
    text_scores = score_view(engine.index.text_view, text_q)
    topic_scores = score_view(engine.index.topic_view, topic_q)
    desc_scores = score_view(engine.index.description_view, desc_q)

    all_dep_sets = [engine.dep_sets[i] for i in indices]
    candidates = Vector{Tuple{Float64, Int, Float64, Float64, Float64, Float64}}()
    for i in 1:length(engine.items)
        i in stack_set && continue
        item = engine.items[i]
        _recommendable(item; include_jll, include_stdlib) || continue
        exclude_deps && i in stack_deps && continue

        ds = Float64(desc_scores[i])
        ts = Float64(topic_scores[i])
        xs = Float64(text_scores[i])
        co = get(co_scores, i, 0.0)
        shared = 0
        for s in all_dep_sets
            shared = max(shared, length(intersect(s, engine.dep_sets[i])))
        end
        denom = maximum((length(s) for s in all_dep_sets); init = 0) + length(engine.dep_sets[i]) - shared
        jac = denom <= 0 ? 0.0 : shared / denom
        total = 0.43 * ds + 0.21 * ts + 0.11 * xs + 0.12 * co + 0.06 * jac +
                0.08 * engine.popularity[i]
        total <= 0.012 && continue
        push!(candidates, (total, i, ds, ts, xs, co))
    end

    isempty(candidates) && return (SearchResult[], resolved, unknown)
    sort!(candidates; by = x -> (-x[1], x[2]))
    order = _diversified_order(engine, candidates, topk; max_per_key = 1)
    results = SearchResult[]
    stack_topics = Set{String}()
    for i in indices
        union!(stack_topics, engine.items[i].topics)
    end
    for rank in Iterators.take(order, topk)
        total, i, ds, ts, xs, co = candidates[rank]
        item = engine.items[i]
        reasons = String[]
        shared_topics = [t for t in item.topics if t in stack_topics]
        !isempty(shared_topics) && push!(reasons, "スタックと共通のトピック: " * join(first(shared_topics, 3), ", "))
        if co > 0.15
            push!(reasons, "スタックと一緒に使われています")
        end
        if ds > 0.20 && length(reasons) < 3
            push!(reasons, "説明が類似")
        end
        isempty(reasons) && push!(reasons, "依存関係が類似")
        push!(results, SearchResult(item, total, xs, ts, ds, engine.popularity[i], reasons))
    end
    return results, resolved, unknown
end

"""
    dependencies_of(engine, name; topk=50) -> Vector{PackageItem}

Direct dependencies resolved to package records, sorted by popularity.
"""
function dependencies_of(engine::PackageSearchEngine, name::AbstractString; topk::Int = 50)::Vector{PackageItem}
    i = _resolve_index(engine, name)
    i == 0 && return PackageItem[]
    items = [engine.items[j] for j in engine.dep_ids[i]]
    sort!(items; by = x -> (-engine.popularity[x.id], lowercase(x.name)))
    return first(items, min(length(items), topk))
end

"""
    dependents_of(engine, name; topk=50) -> Vector{PackageItem}

Direct reverse dependencies, sorted by popularity.
"""
function dependents_of(engine::PackageSearchEngine, name::AbstractString; topk::Int = 50)::Vector{PackageItem}
    i = _resolve_index(engine, name)
    i == 0 && return PackageItem[]
    items = [engine.items[j] for j in engine.dependents[i]]
    sort!(items; by = x -> (-engine.popularity[x.id], lowercase(x.name)))
    return first(items, min(length(items), topk))
end
