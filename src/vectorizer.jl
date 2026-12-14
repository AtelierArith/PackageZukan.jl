"""
Sparse multi-view TF-IDF indexing for package search and recommendations.

Three views are built:

* `text_view` — name, description, topics, owner, license and dependencies.
* `topic_view` — GitHub topics and dependency names, for ecosystem similarity.
* `description_view` — the prose description, for "what does this package do?"
  similarity.
"""

using SparseArrays
using LinearAlgebra

struct TfidfView
    vocab::Dict{String, Int}
    idf::Vector{Float32}
    matrix::SparseMatrixCSC{Float32, Int32} # (n_docs, n_features), row-L2-normalized
end

struct PackageIndex <: AbstractVectorizer
    text_view::TfidfView
    topic_view::TfidfView
    description_view::TfidfView
    n_docs::Int
end

const TEXT_STOPWORDS = Set([
    "a", "an", "the", "of", "to", "in", "on", "for", "with", "by", "from", "as",
    "is", "are", "was", "were", "be", "been", "being", "that", "this", "these", "those",
    "it", "its", "or", "and", "not", "if", "then", "else", "when", "can", "will", "may",
    "also", "see", "note", "return", "returns", "example", "examples", "julia", "using",
    "package", "packages", "library", "libraries", "tool", "tools", "based", "provide",
    "provides", "support", "supports", "implementation", "implement", "written", "via",
])

function _split_identifier(ident::AbstractString)::Vector{String}
    s = replace(ident, r"^@+" => "")
    s = replace(s, r"([a-z0-9])([A-Z])" => s"\1_\2")
    s = replace(s, r"([A-Z]+)([A-Z][a-z])" => s"\1_\2")
    parts = split(lowercase(s), r"[^a-z0-9]+"; keepempty = false)
    return [String(p) for p in parts if length(p) >= 2]
end

function _simple_stem(w::String)::String
    n = length(w)
    if n > 5 && endswith(w, "ies")
        return w[1:end-3] * "y"
    elseif n > 5 && endswith(w, "ing")
        return w[1:end-3]
    elseif n > 4 && endswith(w, "ed")
        return w[1:end-2]
    elseif n > 4 && endswith(w, "es")
        return w[1:end-2]
    elseif n > 3 && endswith(w, "s") && !endswith(w, "ss")
        return w[1:end-1]
    end
    return w
end

function _append_trigrams!(features::Vector{String}, word::AbstractString)
    for i in eachindex(word)
        j = nextind(word, i, 2)
        j > lastindex(word) && break
        push!(features, "ng3:" * SubString(word, i, j))
    end
    return features
end

"""
    extract_text_features(text) -> Vector{String}

Normalized word / identifier features, including identifier sub-tokens and a
light suffix normalizer. Works for English package metadata; Japanese queries
are expanded before they reach this function.
"""
function extract_text_features(text::AbstractString)::Vector{String}
    feats = String[]
    for m in eachmatch(r"@[A-Za-z_][A-Za-z0-9_!]*|[A-Za-z][A-Za-z0-9_!]*", text)
        raw = m.match
        low = lowercase(raw)
        if length(low) < 2 || low in TEXT_STOPWORDS
            continue
        end
        push!(feats, low)
        stemmed = _simple_stem(low)
        if stemmed != low && length(stemmed) >= 2
            push!(feats, stemmed)
        end
        for sub in _split_identifier(raw)
            if sub != low && !(sub in TEXT_STOPWORDS)
                push!(feats, sub)
                st = _simple_stem(sub)
                st != sub && push!(feats, st)
            end
        end
    end
    return feats
end

"""
    extract_package_text_features(item) -> Vector{String}

Combined features used for free-text search. Package names and topics are
boosted so that a name or topic hit outranks an incidental description match.
"""
function extract_package_text_features(item::PackageItem)::Vector{String}
    feats = String[]

    name_feats = extract_text_features(item.name)
    for _ in 1:2
        append!(feats, name_feats)
    end
    low_name = lowercase(item.name)
    _append_trigrams!(feats, low_name)

    append!(feats, extract_text_features(item.description))

    for topic in item.topics
        topic_feats = extract_text_features(replace(topic, '-' => ' '))
        for _ in 1:2
            append!(feats, topic_feats)
        end
    end

    append!(feats, extract_text_features(item.owner))
    append!(feats, extract_text_features(item.license))

    item.is_jll && push!(feats, "kind:jll")
    item.is_stdlib && push!(feats, "kind:stdlib")
    return feats
end

"""
    extract_package_topic_features(item) -> Vector{String}

Ecosystem / topic features. This is the main signal for "similar package"
recommendations, because descriptions alone often miss the community a package
belongs to.
"""
function extract_package_topic_features(item::PackageItem)::Vector{String}
    feats = String[]
    append!(feats, extract_text_features(item.name))
    for topic in item.topics
        topic_feats = extract_text_features(replace(topic, '-' => ' '))
        for _ in 1:8
            append!(feats, topic_feats)
        end
        push!(feats, "topic:" * lowercase(topic))
    end
    append!(feats, extract_text_features(item.owner))
    return feats
end

"""
    extract_package_description_features(item) -> Vector{String}

Prose-only features, used to compare what packages do rather than which
community they belong to.
"""
function extract_package_description_features(item::PackageItem)::Vector{String}
    return extract_text_features(item.description)
end

"""
    extract_query_text_features(pq) -> Vector{String}

Expanded query features for the combined text view.
"""
function extract_query_text_features(pq::ParsedQuery)::Vector{String}
    feats = String[]
    for term in pq.expanded_terms
        append!(feats, extract_text_features(term))
        low = lowercase(replace(term, r"^@+" => ""))
        isempty(low) || _append_trigrams!(feats, low)
    end
    return feats
end

function extract_query_topic_features(pq::ParsedQuery)::Vector{String}
    feats = String[]
    for term in pq.expanded_terms
        append!(feats, extract_text_features(term))
        low = lowercase(term)
        isempty(low) || push!(feats, "topic:" * low)
    end
    for topic in pq.topics
        append!(feats, extract_text_features(replace(topic, '-' => ' ')))
        push!(feats, "topic:" * lowercase(topic))
    end
    return feats
end

function extract_query_description_features(pq::ParsedQuery)::Vector{String}
    feats = String[]
    for term in pq.expanded_terms
        append!(feats, extract_text_features(term))
    end
    return feats
end

function build_tfidf_view(
    docs_feats::Vector{Vector{String}};
    min_df::Int = 1,
    max_df_ratio::Float64 = 0.85,
)::TfidfView
    n_docs = length(docs_feats)
    n_docs == 0 && return TfidfView(Dict{String, Int}(), Float32[], spzeros(Float32, Int32, 0, 0))

    df = Dict{String, Int}()
    seen = Set{String}()
    for feats in docs_feats
        empty!(seen)
        for f in feats
            if !(f in seen)
                push!(seen, f)
                df[f] = get(df, f, 0) + 1
            end
        end
    end

    max_df = max(min_df, floor(Int, max_df_ratio * n_docs))
    vocab = Dict{String, Int}()
    idf_vec = Float32[]
    for (term, count) in df
        if count >= min_df && count <= max_df
            push!(idf_vec, Float32(log((n_docs + 1.0) / (count + 1.0)) + 1.0))
            vocab[term] = length(idf_vec)
        end
    end

    n_feats = length(idf_vec)
    n_feats == 0 && return TfidfView(vocab, idf_vec, spzeros(Float32, Int32, n_docs, 0))

    I = Int32[]
    J = Int32[]
    V = Float32[]
    tf_counts = Dict{Int, Int}()

    for (doc_id, feats) in enumerate(docs_feats)
        empty!(tf_counts)
        for f in feats
            fid = get(vocab, f, 0)
            fid == 0 && continue
            tf_counts[fid] = get(tf_counts, fid, 0) + 1
        end
        isempty(tf_counts) && continue

        norm_sq = 0.0f0
        start_pos = length(V) + 1
        for (fid, cnt) in tf_counts
            w = (1.0f0 + Float32(log(cnt))) * idf_vec[fid]
            push!(I, Int32(doc_id))
            push!(J, Int32(fid))
            push!(V, w)
            norm_sq += w * w
        end
        inv_norm = norm_sq > 0.0f0 ? (1.0f0 / sqrt(norm_sq)) : 0.0f0
        for p in start_pos:length(V)
            V[p] *= inv_norm
        end
    end

    return TfidfView(vocab, idf_vec, sparse(I, J, V, n_docs, n_feats))
end

function fit_package_index(items::Vector{PackageItem})::PackageIndex
    n = length(items)
    text_docs = Vector{Vector{String}}(undef, n)
    topic_docs = Vector{Vector{String}}(undef, n)
    desc_docs = Vector{Vector{String}}(undef, n)
    for (i, item) in enumerate(items)
        text_docs[i] = extract_package_text_features(item)
        topic_docs[i] = extract_package_topic_features(item)
        desc_docs[i] = extract_package_description_features(item)
    end
    text_view = build_tfidf_view(text_docs; min_df = 1, max_df_ratio = 0.85)
    topic_view = build_tfidf_view(topic_docs; min_df = 1, max_df_ratio = 0.90)
    description_view = build_tfidf_view(desc_docs; min_df = 1, max_df_ratio = 0.90)
    return PackageIndex(text_view, topic_view, description_view, n)
end

function score_view(view::TfidfView, query_feats::Vector{String})::Vector{Float32}
    n_docs = size(view.matrix, 1)
    scores = zeros(Float32, n_docs)
    (n_docs == 0 || isempty(query_feats) || isempty(view.vocab)) && return scores

    tf_counts = Dict{Int, Int}()
    for f in query_feats
        fid = get(view.vocab, f, 0)
        fid == 0 && continue
        tf_counts[fid] = get(tf_counts, fid, 0) + 1
    end
    isempty(tf_counts) && return scores

    q_weights = Vector{Pair{Int, Float32}}()
    norm_sq = 0.0f0
    for (fid, cnt) in tf_counts
        w = (1.0f0 + Float32(log(cnt))) * view.idf[fid]
        push!(q_weights, fid => w)
        norm_sq += w * w
    end
    inv_norm = norm_sq > 0.0f0 ? (1.0f0 / sqrt(norm_sq)) : 0.0f0

    colptr = view.matrix.colptr
    rowval = view.matrix.rowval
    nzval = view.matrix.nzval
    @inbounds for (fid, raw_w) in q_weights
        qw = raw_w * inv_norm
        for p in colptr[fid]:(colptr[fid + 1] - 1)
            scores[rowval[p]] += nzval[p] * qw
        end
    end
    return scores
end
