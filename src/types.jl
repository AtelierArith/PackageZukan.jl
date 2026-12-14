"""
Core data structures and abstract interfaces for PackageZukan.jl.
"""

"""
    PackageItem

One package registered in a Julia package registry (normally General), enriched
with repository metadata such as its description, topics, stars and downloads.
"""
struct PackageItem
    id::Int
    name::String
    uuid::String
    owner::String
    repo::String
    subdir::String
    description::String
    topics::Vector{String}
    license::String
    latest_version::String
    julia_compat::String
    stars::Int
    forks::Int
    open_issues::Int
    watchers::Int
    release_count::Int
    commit_count::Int
    contributor_count::Int
    monthly_downloads::Int
    direct_dependents::Int
    transitive_dependents::Int
    pagerank::Float64
    is_jll::Bool
    is_stdlib::Bool
    is_archived::Bool
    created_at::String
    last_pushed_at::String
    latest_release_date::String
    deps::Vector{String}
end

"""
    SearchResult

A ranked package together with the component scores that produced the rank.
`reasons` is a short human-readable explanation shown in the UI.
"""
struct SearchResult
    item::PackageItem
    score::Float64
    text_score::Float64
    topic_score::Float64
    description_score::Float64
    popularity::Float64
    reasons::Vector{String}
end

"""
    ParsedQuery

Structured representation of a user query. Japanese task descriptions are
expanded into English package-domain terms without an LLM.
"""
struct ParsedQuery
    raw::String
    normalized::String
    mode::Symbol                 # :browse, :exact, :search
    expanded_terms::Vector{String}
    exact_name::Union{Nothing, String}
    topics::Vector{String}
end

"""
    RegistryPackage

Package information read directly from a `Pkg.Registry` instance. This is the
authoritative source for names, UUIDs, repositories, latest versions and
dependencies. Rich metadata (description, topics, stars, ...) is merged on top.
"""
struct RegistryPackage
    name::String
    uuid::String
    repo::String
    subdir::String
    latest_version::String
    julia_compat::String
    deps::Vector{String}
    is_jll::Bool
    is_stdlib::Bool
end

"""
    SnapshotRecord

Raw package metadata parsed from the JuliaEcosystemGraph N-Quads snapshot.
"""
mutable struct SnapshotRecord
    name::String
    uuid::String
    description::String
    topics::Vector{String}
    license::String
    latest_version::String
    latest_release_date::String
    repo::String
    owner::String
    created_at::String
    last_pushed_at::String
    stars::Int
    forks::Int
    open_issues::Int
    watchers::Int
    release_count::Int
    commit_count::Int
    contributor_count::Int
    monthly_downloads::Int
    direct_dependents::Int
    transitive_dependents::Int
    pagerank::Float64
    is_jll::Bool
    is_stdlib::Bool
    is_archived::Bool
    depends_on::Vector{String}
end

function SnapshotRecord(name::AbstractString)
    return SnapshotRecord(
        String(name), "", "", String[], "", "", "", "", "", "", "",
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.0, false, false, false, String[],
    )
end

"""
    AbstractVectorizer

Interface for turning packages and queries into sparse feature vectors.
"""
abstract type AbstractVectorizer end

"""
    AbstractPackageStore

Interface for persisting package metadata.
"""
abstract type AbstractPackageStore end

"""
    AbstractSearchEngine

Interface for package search and recommendation engines.
"""
abstract type AbstractSearchEngine end

function Base.show(io::IO, item::PackageItem)
    flags = String[]
    item.is_jll && push!(flags, "jll")
    item.is_stdlib && push!(flags, "stdlib")
    item.is_archived && push!(flags, "archived")
    flag_text = isempty(flags) ? "" : " [" * join(flags, ",") * "]"
    print(
        io,
        "PackageItem(", item.name, " v", item.latest_version,
        " | ", isempty(item.owner) ? "-" : item.owner,
        " | ★", item.stars, flag_text, ")",
    )
end

function Base.show(io::IO, ::MIME"text/plain", r::SearchResult)
    item = r.item
    println(io, "[", round(r.score; digits=3), "] ", item.name, " v", item.latest_version)
    println(io, "  ", item.description)
    println(
        io,
        "  scores: text=", round(r.text_score; digits=3),
        " topic=", round(r.topic_score; digits=3),
        " desc=", round(r.description_score; digits=3),
        " pop=", round(r.popularity; digits=3),
    )
    !isempty(r.reasons) && println(io, "  reasons: ", join(r.reasons, " · "))
end
