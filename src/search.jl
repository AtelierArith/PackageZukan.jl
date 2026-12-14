"""
Search engine, database builder and ranking for PackageZukan.jl.
"""

using Serialization
using Dates

mutable struct PackageSearchEngine <: AbstractSearchEngine
    items::Vector{PackageItem}
    index::PackageIndex
    store::Union{SQLiteStore, Nothing}
    stats::Dict{String, Any}
    db_path::String
    index_path::String
    by_name::Dict{String, Int}        # lowercase name -> id
    by_uuid::Dict{String, Int}
    dependents::Vector{Vector{Int}}   # direct reverse dependencies
    dep_ids::Vector{Vector{Int}}      # dependency ids
    dep_sets::Vector{Set{Int}}
    popularity::Vector{Float64}       # [0, 1]
    topic_counts::Dict{String, Int}
end

default_data_dir() = abspath(joinpath(@__DIR__, "..", "data"))

function _merge_items(
    registry_packages::Vector{RegistryPackage},
    by_uuid::Dict{String, SnapshotRecord},
    by_name::Dict{String, SnapshotRecord},
)
    items = PackageItem[]
    sizehint!(items, length(registry_packages))

    for (idx, pkg) in enumerate(registry_packages)
        rec = get(by_uuid, pkg.uuid, nothing)
        isnothing(rec) && (rec = get(by_name, pkg.name, nothing))

        description = isnothing(rec) ? "" : strip(rec.description)
        topics = isnothing(rec) ? String[] : copy(rec.topics)
        license = isnothing(rec) ? "" : rec.license
        owner = isnothing(rec) ? "" : rec.owner
        repo = isempty(pkg.repo) ? (isnothing(rec) ? "" : rec.repo) : pkg.repo
        isempty(owner) && (owner = _owner_from_repo(repo))

        deps = copy(pkg.deps)
        if isempty(deps) && !isnothing(rec)
            deps = copy(rec.depends_on)
        end

        push!(
            items,
            PackageItem(
                idx,
                pkg.name,
                pkg.uuid,
                owner,
                repo,
                pkg.subdir,
                description,
                topics,
                uppercase(license) == "NOASSERTION" ? "" : license,
                isempty(pkg.latest_version) && !isnothing(rec) ? rec.latest_version : pkg.latest_version,
                pkg.julia_compat,
                isnothing(rec) ? 0 : rec.stars,
                isnothing(rec) ? 0 : rec.forks,
                isnothing(rec) ? 0 : rec.open_issues,
                isnothing(rec) ? 0 : rec.watchers,
                isnothing(rec) ? 0 : rec.release_count,
                isnothing(rec) ? 0 : rec.commit_count,
                isnothing(rec) ? 0 : rec.contributor_count,
                isnothing(rec) ? 0 : rec.monthly_downloads,
                isnothing(rec) ? 0 : rec.direct_dependents,
                isnothing(rec) ? 0 : rec.transitive_dependents,
                isnothing(rec) ? 0.0 : rec.pagerank,
                pkg.is_jll || (!isnothing(rec) && rec.is_jll),
                pkg.is_stdlib || (!isnothing(rec) && rec.is_stdlib),
                isnothing(rec) ? false : rec.is_archived,
                isnothing(rec) ? "" : rec.created_at,
                isnothing(rec) ? "" : rec.last_pushed_at,
                isnothing(rec) ? "" : rec.latest_release_date,
                deps,
            ),
        )
    end

    return items
end

function _compute_popularity(items::Vector{PackageItem})::Vector{Float64}
    n = length(items)
    raw = zeros(Float64, n)
    max_stars = maximum((it.stars for it in items); init = 0)
    max_downloads = maximum((it.monthly_downloads for it in items); init = 0)
    max_dependents = maximum((it.transitive_dependents for it in items); init = 0)
    max_direct = maximum((it.direct_dependents for it in items); init = 0)

    log_stars = log1p(max(max_stars, 1))
    log_downloads = log1p(max(max_downloads, 1))
    log_dependents = log1p(max(max_dependents, 1))
    log_direct = log1p(max(max_direct, 1))

    for (i, it) in enumerate(items)
        raw[i] =
            0.34 * log1p(it.stars) / log_stars +
            0.34 * log1p(it.monthly_downloads) / log_downloads +
            0.22 * log1p(it.transitive_dependents) / log_dependents +
            0.10 * log1p(it.direct_dependents) / log_direct
    end
    return raw
end

function _is_repo_root(item::PackageItem)::Bool
    isempty(item.repo) && return false
    isempty(item.subdir) || return false
    root = replace(basename(item.repo), r"\.jl$"i => "")
    return lowercase(root) == lowercase(item.name)
end

function _quality_bonus(item::PackageItem)::Float64
    score = 0.0
    !isempty(item.description) && (score += 0.035)
    !isempty(item.topics) && (score += 0.020)
    !item.is_archived && (score += 0.020)
    !isempty(item.repo) && (score += 0.010)
    !item.is_jll && (score += 0.010)
    _is_repo_root(item) && (score += 0.040)
    if !isempty(item.latest_release_date)
        year = tryparse(Int, first(item.latest_release_date, min(4, length(item.latest_release_date))))
        !isnothing(year) && year >= 2023 && (score += 0.025)
    end
    return score
end

function _build_graph!(engine::PackageSearchEngine)
    n = length(engine.items)
    engine.dependents = [Int[] for _ in 1:n]
    engine.dep_ids = [Int[] for _ in 1:n]
    for (i, item) in enumerate(engine.items)
        for dep in item.deps
            j = get(engine.by_name, lowercase(dep), 0)
            j == 0 && continue
            j == i && continue
            push!(engine.dep_ids[i], j)
            push!(engine.dependents[j], i)
        end
        unique!(engine.dep_ids[i])
        unique!(engine.dependents[i])
    end
    # Fill in dependents counts from the graph when the snapshot lacked them.
    for i in 1:n
        item = engine.items[i]
        if item.direct_dependents == 0 && !isempty(engine.dependents[i])
            engine.items[i] = PackageItem(
                item.id, item.name, item.uuid, item.owner, item.repo, item.subdir,
                item.description, item.topics, item.license, item.latest_version,
                item.julia_compat, item.stars, item.forks, item.open_issues, item.watchers,
                item.release_count, item.commit_count, item.contributor_count,
                item.monthly_downloads, length(engine.dependents[i]),
                item.transitive_dependents, item.pagerank, item.is_jll, item.is_stdlib,
                item.is_archived, item.created_at, item.last_pushed_at,
                item.latest_release_date, item.deps,
            )
        end
    end
    engine.dep_sets = [Set(ids) for ids in engine.dep_ids]
    return engine
end

function _topic_counts(items::Vector{PackageItem})
    counts = Dict{String, Int}()
    for item in items
        for topic in item.topics
            counts[topic] = get(counts, topic, 0) + 1
        end
    end
    return counts
end

function _license_counts(items::Vector{PackageItem})
    counts = Dict{String, Int}()
    for item in items
        isempty(item.license) && continue
        counts[item.license] = get(counts, item.license, 0) + 1
    end
    return counts
end

function _engine_stats(
    items::Vector{PackageItem},
    topic_counts::Dict{String, Int},
    metadata::Dict{String, String},
)
    top_topics = sort(collect(topic_counts); by = x -> (-x.second, x.first))
    licenses = sort(collect(_license_counts(items)); by = x -> (-x.second, x.first))
    return Dict{String, Any}(
        "total" => length(items),
        "with_description" => count(it -> !isempty(it.description), items),
        "jll_count" => count(it -> it.is_jll, items),
        "stdlib_count" => count(it -> it.is_stdlib, items),
        "archived_count" => count(it -> it.is_archived, items),
        "topic_count" => length(topic_counts),
        "top_topics" => top_topics,
        "licenses" => licenses,
        "metadata" => metadata,
    )
end

"""
    build_engine(items; store=nothing, db_path="", index_path="", metadata=...) -> PackageSearchEngine

Builds the multi-view sparse index and dependency graph in memory.
"""
function build_engine(
    items::Vector{PackageItem};
    store::Union{SQLiteStore, Nothing} = nothing,
    db_path::AbstractString = "",
    index_path::AbstractString = "",
    metadata::Dict{String, String} = Dict{String, String}(),
)::PackageSearchEngine
    index = fit_package_index(items)
    by_name = Dict{String, Int}()
    by_uuid = Dict{String, Int}()
    for (i, item) in enumerate(items)
        by_name[lowercase(item.name)] = i
        isempty(item.uuid) || (by_uuid[item.uuid] = i)
    end
    topic_counts = _topic_counts(items)
    popularity = _compute_popularity(items)
    stats = _engine_stats(items, topic_counts, metadata)
    engine = PackageSearchEngine(
        items, index, store, stats, String(db_path), String(index_path),
        by_name, by_uuid, [Int[] for _ in items], [Int[] for _ in items],
        [Set{Int}() for _ in items], popularity, topic_counts,
    )
    _build_graph!(engine)
    return engine
end

"""
    build_database(data_dir=default_data_dir(); snapshot_path=..., download_snapshot=true, registry_name="General")

Collects the current registry, merges the JuliaEcosystemGraph metadata snapshot,
writes `packagezukan.sqlite`, builds `packagezukan_index.jls`, and returns the engine.
"""
function build_database(
    data_dir::AbstractString = default_data_dir();
    snapshot_path::AbstractString = joinpath(data_dir, "julia_ecosystem.nq.gz"),
    download_snapshot::Bool = true,
    registry_name::AbstractString = "General",
)::PackageSearchEngine
    mkpath(data_dir)
    db_path = joinpath(data_dir, "packagezukan.sqlite")
    index_path = joinpath(data_dir, "packagezukan_index.jls")

    t0 = time()
    @info "Reading package registry" registry_name
    registry_packages = collect_registry_packages(; registry_name)
    t1 = time()
    @info "Registry packages collected" count = length(registry_packages) elapsed_sec = round(t1 - t0; digits = 2)

    snapshot_available = ensure_snapshot(snapshot_path; download = download_snapshot)
    records = Dict{String, SnapshotRecord}()
    by_uuid = Dict{String, SnapshotRecord}()
    snapshot_date = ""
    if snapshot_available
        records, by_uuid, snapshot_date = load_snapshot_metadata(snapshot_path)
        @info "Metadata snapshot loaded" packages = length(records) snapshot_date elapsed_sec = round(time() - t1; digits = 2)
    else
        @warn "No metadata snapshot available; descriptions, topics and popularity will be missing"
    end

    items = _merge_items(registry_packages, by_uuid, records)
    t2 = time()
    @info "Merged package metadata" count = length(items) described = count(it -> !isempty(it.description), items)

    covered = count(items) do it
        haskey(by_uuid, it.uuid) || haskey(records, it.name)
    end
    meta = Dict{String, String}(
        "julia_version" => string(VERSION),
        "created_at" => string(Dates.now()),
        "item_count" => string(length(items)),
        "registry_package_count" => string(length(registry_packages)),
        "snapshot_date" => snapshot_date,
        "snapshot_coverage" => string(covered),
        "snapshot_available" => string(snapshot_available),
        "registry_name" => String(registry_name),
        "metadata_source" => "JuliaEcosystemGraph (N-Quads snapshot) + General registry",
    )

    store = SQLiteStore(db_path)
    save_items!(store, items; metadata = meta)
    @info "Saved package database" db_path elapsed_sec = round(time() - t2; digits = 2)

    engine = build_engine(items; store = store, db_path = db_path, index_path = index_path, metadata = meta)
    open(index_path, "w") do io
        Serialization.serialize(io, engine.index)
    end
    @info "Built package index" text_vocab = length(engine.index.text_view.vocab) topic_vocab = length(engine.index.topic_view.vocab) description_vocab = length(engine.index.description_view.vocab) total_elapsed_sec = round(time() - t0; digits = 2)
    return engine
end

"""
    load_engine(data_dir=default_data_dir()) -> PackageSearchEngine

Loads a previously built SQLite database and serialized sparse index.
"""
function load_engine(data_dir::AbstractString = default_data_dir())::PackageSearchEngine
    db_path = joinpath(data_dir, "packagezukan.sqlite")
    index_path = joinpath(data_dir, "packagezukan_index.jls")
    isfile(db_path) || error("SQLite database not found at $db_path. Run `build_database()` first.")
    store = SQLiteStore(db_path)
    items = load_all_items(store)
    metadata = load_metadata(store)

    index = if isfile(index_path)
        idx = open(index_path, "r") do io
            Serialization.deserialize(io)
        end
        if idx isa PackageIndex && idx.n_docs == length(items)
            idx
        else
            @warn "Index size mismatch with SQLite DB; rebuilding index..."
            rebuilt = fit_package_index(items)
            open(index_path, "w") do io
                Serialization.serialize(io, rebuilt)
            end
            rebuilt
        end
    else
        rebuilt = fit_package_index(items)
        open(index_path, "w") do io
            Serialization.serialize(io, rebuilt)
        end
        rebuilt
    end

    topic_counts = _topic_counts(items)
    popularity = _compute_popularity(items)
    stats = _engine_stats(items, topic_counts, metadata)
    by_name = Dict{String, Int}()
    by_uuid = Dict{String, Int}()
    for (i, item) in enumerate(items)
        by_name[lowercase(item.name)] = i
        isempty(item.uuid) || (by_uuid[item.uuid] = i)
    end
    engine = PackageSearchEngine(
        items, index, store, stats, db_path, index_path,
        by_name, by_uuid, [Int[] for _ in items], [Int[] for _ in items],
        [Set{Int}() for _ in items], popularity, topic_counts,
    )
    _build_graph!(engine)
    return engine
end

function _resolve_index(engine::PackageSearchEngine, name_or_uuid::AbstractString)::Int
    key = strip(name_or_uuid)
    i = get(engine.by_name, lowercase(key), 0)
    i > 0 && return i
    i = get(engine.by_uuid, key, 0)
    return i
end

function get_package(engine::PackageSearchEngine, name_or_uuid::AbstractString)::Union{PackageItem, Nothing}
    i = _resolve_index(engine, name_or_uuid)
    return i == 0 ? nothing : engine.items[i]
end

function _passes_filters(
    item::PackageItem;
    include_jll::Bool,
    include_stdlib::Bool,
    min_stars::Int,
    topic_filter::Union{Nothing, String},
    license_filter::Union{Nothing, String},
    owner_filter::Union{Nothing, String},
)::Bool
    include_jll || !item.is_jll || return false
    include_stdlib || !item.is_stdlib || return false
    item.stars >= min_stars || return false
    if !isnothing(topic_filter)
        lowercase(topic_filter) in item.topics || return false
    end
    if !isnothing(license_filter)
        lowercase(item.license) == lowercase(license_filter) || return false
    end
    if !isnothing(owner_filter)
        lowercase(item.owner) == lowercase(owner_filter) || return false
    end
    return true
end

function _matched_topics(item::PackageItem, pq::ParsedQuery)::Vector{String}
    isempty(item.topics) && return String[]
    terms = Set(pq.expanded_terms)
    hints = Set(pq.topics)
    matched = String[]
    for topic in item.topics
        words = _split_identifier(replace(topic, '-' => ' '))
        if topic in hints || !isempty(intersect(words, terms)) || topic in terms
            push!(matched, topic)
        end
        length(matched) >= 4 && break
    end
    return matched
end

function _search_reasons(
    item::PackageItem,
    pq::ParsedQuery,
    text_score::Float64,
    topic_score::Float64,
    description_score::Float64,
    popularity::Float64,
)::Vector{String}
    reasons = String[]
    name_low = lowercase(item.name)
    if !isempty(pq.normalized) && name_low == pq.normalized
        push!(reasons, "パッケージ名が一致")
    elseif name_low in pq.expanded_terms
        push!(reasons, "パッケージ名が検索語に一致")
    elseif !isempty(pq.normalized) && startswith(name_low, pq.normalized)
        push!(reasons, "パッケージ名が前方一致")
    end
    matched = _matched_topics(item, pq)
    !isempty(matched) && push!(reasons, "トピック: " * join(first(matched, 2), ", "))
    if description_score > 0.18
        push!(reasons, "説明文が類似")
    elseif text_score > 0.20
        push!(reasons, "名前・説明・依存関係が類似")
    end
    if popularity > 0.55 && length(reasons) < 3
        push!(reasons, "人気のあるパッケージ")
    end
    return first(reasons, min(length(reasons), 3))
end

function _family_key(item::PackageItem)::String
    !isempty(item.repo) && return lowercase(item.repo)
    !isempty(item.owner) && return lowercase(item.owner)
    return lowercase(item.name)
end

"""
Promotes at most `max_per_key` packages from the same repository/owner into
the first page. This keeps monorepos such as Makie or SciML from filling the
whole result list with sibling packages.
"""
function _diversified_order(
    engine::PackageSearchEngine,
    candidates,
    topk::Int;
    max_per_key::Int = 1,
)::Vector{Int}
    isempty(candidates) && return Int[]
    promoted = Int[]
    seen = Dict{String, Int}()
    for (rank, candidate) in enumerate(candidates)
        item = engine.items[candidate[2]]
        key = _family_key(item)
        count = get(seen, key, 0)
        count >= max_per_key && continue
        push!(promoted, rank)
        seen[key] = count + 1
        length(promoted) >= topk && break
    end
    promoted_set = Set(promoted)
    rest = [rank for rank in eachindex(candidates) if !(rank in promoted_set)]
    return vcat(promoted, rest)
end

"""
    search(engine, query; topk=12, page=1, topic=nothing, license=nothing,
           include_jll=false, include_stdlib=true, sort=:relevance) ->
        (results, parsed_query, total, page)

Free-text and Japanese task search. A bare package name gets a large exact
bonus and is followed by content-similar packages, so the same endpoint works
as a package-name → similar-package lookup.
"""
function search(
    engine::PackageSearchEngine,
    query::AbstractString;
    topk::Int = 12,
    page::Int = 1,
    topic::Union{Nothing, AbstractString} = nothing,
    license::Union{Nothing, AbstractString} = nothing,
    owner::Union{Nothing, AbstractString} = nothing,
    include_jll::Bool = false,
    include_stdlib::Bool = true,
    min_stars::Int = 0,
    sort::Symbol = :relevance,
    force_mode::Union{Nothing, Symbol} = nothing,
    diversify::Bool = true,
)
    pq = parse_query(query; topic_filter = topic)
    if !isnothing(force_mode)
        pq = ParsedQuery(pq.raw, pq.normalized, force_mode, pq.expanded_terms, pq.exact_name, pq.topics)
    end
    n = length(engine.items)
    (n == 0 || topk <= 0) && return (SearchResult[], pq, 0, 1)

    topic_filter = (isnothing(topic) || isempty(strip(topic)) || lowercase(strip(topic)) == "all") ?
                   nothing : lowercase(strip(topic))
    license_filter = (isnothing(license) || isempty(strip(license)) || lowercase(strip(license)) == "all") ?
                     nothing : lowercase(strip(license))
    owner_filter = (isnothing(owner) || isempty(strip(owner))) ? nothing : lowercase(strip(owner))

    is_browse = pq.mode === :browse
    ts = is_browse ? zeros(Float32, n) : score_view(engine.index.text_view, extract_query_text_features(pq))
    tops = is_browse ? zeros(Float32, n) : score_view(engine.index.topic_view, extract_query_topic_features(pq))
    ds = is_browse ? zeros(Float32, n) : score_view(engine.index.description_view, extract_query_description_features(pq))

    exact_idx = isnothing(pq.exact_name) ? 0 : get(engine.by_name, lowercase(pq.exact_name), 0)
    embedded_exact_idx = 0
    if exact_idx == 0 && pq.mode === :search
        for m in eachmatch(r"[A-Za-z][A-Za-z0-9_]*", pq.raw)
            term = lowercase(m.match)
            (length(term) < 3 || term in QUERY_STOPWORDS) && continue
            candidate = get(engine.by_name, term, 0)
            if candidate == 0 && !endswith(term, "s")
                candidate = get(engine.by_name, term * "s", 0)
            end
            if candidate > 0
                embedded_exact_idx = candidate
                break
            end
        end
    end
    name_query = lowercase(pq.normalized)
    max_log_stars = log1p(maximum((it.stars for it in engine.items); init = 0))
    max_log_downloads = log1p(maximum((it.monthly_downloads for it in engine.items); init = 0))
    candidates = Vector{Tuple{Float64, Int, Float64, Float64, Float64, Float64}}()
    sizehint!(candidates, min(n, 4000))

    for i in 1:n
        item = engine.items[i]
        _passes_filters(
            item;
            include_jll,
            include_stdlib,
            min_stars,
            topic_filter,
            license_filter,
            owner_filter,
        ) || continue

        text_score = Float64(ts[i])
        topic_score = Float64(tops[i])
        description_score = Float64(ds[i])
        popularity = engine.popularity[i]
        quality = _quality_bonus(item)

        if is_browse
            # The landing page shows recognizable, documented packages rather
            # than low-level infrastructure or generated wrappers.
            item.is_stdlib && continue
            item.name == "julia" && continue
            endswith(item.name, "Generated") && continue
            isempty(item.description) && continue
            star_part = max_log_stars > 0 ? log1p(item.stars) / max_log_stars : 0.0
            dl_part = max_log_downloads > 0 ? log1p(item.monthly_downloads) / max_log_downloads : 0.0
            total = 0.78 * star_part + 0.22 * dl_part + 0.03 * quality
            total += _is_repo_root(item) ? 0.05 : 0.0
        else
            sim = 0.38 * text_score + 0.34 * topic_score + 0.28 * description_score
            name_low = lowercase(item.name)
            exact_bonus = 0.0
            if i == exact_idx && exact_idx > 0
                exact_bonus = 2.0
            elseif i == embedded_exact_idx && embedded_exact_idx > 0
                exact_bonus = 0.75
            elseif length(name_query) >= 3 && startswith(name_low, name_query)
                exact_bonus = 0.35
            end
            total = sim + 0.28 * popularity + exact_bonus + 0.08 * quality
            total += _is_repo_root(item) ? 0.03 : 0.0
            if sim <= 0.008 && exact_bonus == 0.0
                continue
            end
        end

        if sort === :stars
            total = log1p(item.stars) + 0.25 * total
        elseif sort === :downloads
            total = log1p(item.monthly_downloads) + 0.25 * total
        elseif sort === :dependents
            total = log1p(item.transitive_dependents) + 0.25 * total
        elseif sort === :recent
            total = 0.25 * total
        end

        push!(candidates, (total, i, text_score, topic_score, description_score, popularity))
    end

    isempty(candidates) && return (SearchResult[], pq, 0, 1)

    if sort === :recent
        sort!(candidates; by = x -> (-engine.items[x[2]].latest_release_date, -x[1], x[2]))
    else
        sort!(candidates; by = x -> (-x[1], x[2]))
    end

    match_count = length(candidates)
    page = clamp(page, 1, cld(match_count, topk))
    offset = (page - 1) * topk
    order = diversify ? _diversified_order(engine, candidates, topk; max_per_key = 1) :
            collect(eachindex(candidates))
    results = SearchResult[]
    for rank in Iterators.take(Iterators.drop(order, offset), topk)
        total, idx, text_score, topic_score, description_score, popularity = candidates[rank]
        item = engine.items[idx]
        reasons = _search_reasons(item, pq, text_score, topic_score, description_score, popularity)
        if idx == embedded_exact_idx && !("パッケージ名が含まれています" in reasons)
            pushfirst!(reasons, "パッケージ名が含まれています")
            reasons = first(reasons, min(length(reasons), 3))
        end
        push!(
            results,
            SearchResult(
                item, total, text_score, topic_score, description_score, popularity, reasons,
            ),
        )
    end
    return results, pq, match_count, page
end

"""
    browse(engine; topk=12, page=1, sort=:popular) -> (results, parsed_query, total, page)

Popular packages when the search box is empty.
"""
function browse(
    engine::PackageSearchEngine;
    topk::Int = 12,
    page::Int = 1,
    topic::Union{Nothing, AbstractString} = nothing,
    license::Union{Nothing, AbstractString} = nothing,
    include_jll::Bool = false,
    include_stdlib::Bool = true,
    sort::Symbol = :relevance,
    diversify::Bool = true,
)
    return search(
        engine, "";
        topk,
        page,
        topic,
        license,
        include_jll,
        include_stdlib,
        sort = sort === :relevance ? :relevance : sort,
        diversify,
    )
end

function Base.close(engine::PackageSearchEngine)
    isnothing(engine.store) || close(engine.store)
end
