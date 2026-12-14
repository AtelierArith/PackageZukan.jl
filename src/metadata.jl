"""
Metadata enrichment from the JuliaEcosystemGraph snapshot.

The General registry does not contain package descriptions, GitHub topics,
stars or download counts. JuliaEcosystemGraph publishes a single N-Quads
snapshot containing those fields for the whole ecosystem. We parse only the
package and per-package snapshot triples, which keeps the reader dependency
free (no RDF engine required) and fast enough for an interactive build.

Snapshot: https://github.com/mthelm85/JuliaEcosystemGraph
"""

using CodecZlib
using HTTP
using Serialization

const SNAPSHOT_URL =
    "https://raw.githubusercontent.com/mthelm85/JuliaEcosystemGraph/main/web/data.nq.gz"
const PKG_IRI_PREFIX = "https://juliahub.com/ui/Packages/General/"
const SNAP_IRI_PREFIX = "https://julia-ecosystem.org/snapshots/"
const TOPIC_IRI_PREFIX = "https://github.com/topics/"
const SPDX_IRI_PREFIX = "https://spdx.org/licenses/"
const GITHUB_IRI_PREFIX = "https://github.com/"
const NOISY_TOPICS = Set(["julia", "julia-language", "julialang", "hacktoberfest"])

_pred_name(pred::AbstractString)::String = begin
    i = findlast('/', pred)
    if !isnothing(i) && i < lastindex(pred)
        return String(pred[nextind(pred, i):end])
    end
    j = findlast('#', pred)
    if !isnothing(j) && j < lastindex(pred)
        return String(pred[nextind(pred, j):end])
    end
    return String(pred)
end

function _strip_iri_prefix(value::AbstractString, prefix::AbstractString)::String
    return startswith(value, prefix) ? String(value[length(prefix)+1:end]) : String(value)
end

_parse_int(value::AbstractString)::Int = begin
    v = tryparse(Int, strip(value))
    isnothing(v) ? 0 : v
end

_parse_float(value::AbstractString)::Float64 = begin
    v = tryparse(Float64, strip(value))
    isnothing(v) ? 0.0 : v
end

_parse_bool(value::AbstractString)::Bool = lowercase(strip(value)) in ("true", "1")

function _short_datetime(value::AbstractString)::String
    s = strip(value)
    i = findfirst('T', s)
    return isnothing(i) ? s : String(s[1:prevind(s, i)])
end

"""
Parses a single N-Quads line into `(subject, predicate, object, object_is_iri)`.
The graph label is ignored. Only the subset of N-Quads emitted by the snapshot
is supported (IRIs and literals).
"""
function _parse_nq_line(line::AbstractString)
    s = strip(line)
    startswith(s, '<') || return nothing
    i = findfirst(==('>'), s)
    isnothing(i) && return nothing
    subject = String(SubString(s, nextind(s, firstindex(s)), prevind(s, i)))

    j = findnext(==('<'), s, nextind(s, i))
    isnothing(j) && return nothing
    k = findnext(==('>'), s, nextind(s, j))
    isnothing(k) && return nothing
    predicate = String(SubString(s, nextind(s, j), prevind(s, k)))

    pos = nextind(s, k)
    while pos <= lastindex(s) && isspace(s[pos])
        pos = nextind(s, pos)
    end
    pos > lastindex(s) && return nothing

    c = s[pos]
    if c == '<'
        q = findnext(==('>'), s, nextind(s, pos))
        isnothing(q) && return nothing
        object = String(SubString(s, nextind(s, pos), prevind(s, q)))
        return subject, predicate, object, true
    elseif c == '"'
        io = IOBuffer()
        idx = nextind(s, pos)
        while idx <= lastindex(s)
            ch = s[idx]
            if ch == '\\'
                next_idx = nextind(s, idx)
                next_idx > lastindex(s) && break
                escaped = s[next_idx]
                if escaped == 'u' || escaped == 'U'
                    n = escaped == 'u' ? 4 : 8
                    hex = IOBuffer()
                    cursor = nextind(s, next_idx)
                    for _ in 1:n
                        cursor > lastindex(s) && break
                        print(hex, s[cursor])
                        cursor = nextind(s, cursor)
                    end
                    code = tryparse(UInt32, String(take!(hex)); base = 16)
                    !isnothing(code) && isvalid(Char, code) && print(io, Char(code))
                    idx = cursor
                    continue
                else
                    print(io, escaped == 'n' ? '\n' : escaped == 't' ? '\t' : escaped == 'r' ? '\r' : escaped)
                    idx = nextind(s, next_idx)
                    continue
                end
            elseif ch == '"'
                break
            else
                print(io, ch)
                idx = nextind(s, idx)
            end
        end
        return subject, predicate, String(take!(io)), false
    end
    return nothing
end

function _apply_package_triple!(rec::SnapshotRecord, predicate::AbstractString, value::AbstractString, is_iri::Bool)
    key = _pred_name(predicate)
    if key == "identifier"
        rec.uuid = String(value)
    elseif key == "description"
        rec.description = String(value)
    elseif key == "subject" && is_iri
        topic = strip(_strip_iri_prefix(value, TOPIC_IRI_PREFIX))
        isempty(topic) || push!(rec.topics, lowercase(topic))
    elseif key == "latestVersion"
        rec.latest_version = String(value)
    elseif key == "latestReleaseDate"
        rec.latest_release_date = _short_datetime(value)
    elseif key == "codeRepository"
        rec.repo = _normalize_repo(value)
    elseif key == "owner" && is_iri
        rec.owner = _strip_iri_prefix(value, GITHUB_IRI_PREFIX)
    elseif key == "created"
        rec.created_at = _short_datetime(value)
    elseif key == "lastPushedAt"
        rec.last_pushed_at = _short_datetime(value)
    elseif key == "license" && is_iri
        rec.license = _strip_iri_prefix(value, SPDX_IRI_PREFIX)
    elseif key == "dependsOn" && is_iri
        dep = _strip_iri_prefix(value, PKG_IRI_PREFIX)
        isempty(dep) || push!(rec.depends_on, dep)
    elseif key == "isJLL"
        rec.is_jll = _parse_bool(value)
    elseif key == "isStdlib"
        rec.is_stdlib = _parse_bool(value)
    elseif key == "isArchived"
        rec.is_archived = _parse_bool(value)
    end
    return nothing
end

function _apply_snapshot_triple!(rec::SnapshotRecord, predicate::AbstractString, value::AbstractString, is_iri::Bool)
    is_iri && return nothing
    key = _pred_name(predicate)
    if key == "stars"
        rec.stars = _parse_int(value)
    elseif key == "forks"
        rec.forks = _parse_int(value)
    elseif key == "openIssues"
        rec.open_issues = _parse_int(value)
    elseif key == "watchers"
        rec.watchers = _parse_int(value)
    elseif key == "releaseCount"
        rec.release_count = _parse_int(value)
    elseif key == "commitCount"
        rec.commit_count = _parse_int(value)
    elseif key == "contributorCount"
        rec.contributor_count = _parse_int(value)
    elseif key == "monthlyDownloads"
        rec.monthly_downloads = _parse_int(value)
    elseif key == "directDependents"
        rec.direct_dependents = _parse_int(value)
    elseif key == "transitiveDependents"
        rec.transitive_dependents = _parse_int(value)
    elseif key == "pagerank"
        rec.pagerank = _parse_float(value)
    end
    return nothing
end

function _clean_record!(rec::SnapshotRecord)
    unique!(rec.topics)
    filter!(t -> !(t in NOISY_TOPICS), rec.topics)
    sort!(rec.topics)
    unique!(rec.depends_on)
    sort!(rec.depends_on)
    return rec
end

"""
    load_snapshot_metadata(path; cache=true) -> (records, by_uuid, snapshot_date)

Parses the gzipped N-Quads snapshot. Results are keyed by package name and UUID.
"""
function load_snapshot_metadata(path::AbstractString; cache::Bool = true)
    records = Dict{String, SnapshotRecord}()
    by_uuid = Dict{String, SnapshotRecord}()
    snapshot_date = ""

    if !isfile(path)
        return records, by_uuid, snapshot_date
    end

    cache_path = path * ".jls"
    if cache && isfile(cache_path) && mtime(cache_path) >= mtime(path)
        try
            data = open(cache_path, "r") do io
                Serialization.deserialize(io)
            end
            if data isa NamedTuple && haskey(data, :records) && haskey(data, :date)
                return data.records, data.by_uuid, data.date
            end
        catch
            # Fall through and rebuild the cache.
        end
    end

    open(GzipDecompressorStream, path) do io
        for line in eachline(io)
            startswith(line, "<" * PKG_IRI_PREFIX) || startswith(line, "<" * SNAP_IRI_PREFIX) || continue
            parsed = _parse_nq_line(line)
            isnothing(parsed) && continue
            subject, predicate, value, is_iri = parsed

            if startswith(subject, PKG_IRI_PREFIX)
                name = subject[length(PKG_IRI_PREFIX)+1:end]
                isempty(name) && continue
                rec = get!(records, name) do
                    SnapshotRecord(name)
                end
                _apply_package_triple!(rec, predicate, value, is_iri)
            elseif startswith(subject, SNAP_IRI_PREFIX)
                rest = subject[length(SNAP_IRI_PREFIX)+1:end]
                slash = findfirst('/', rest)
                isnothing(slash) && continue
                date = String(rest[1:prevind(rest, slash)])
                name = String(rest[nextind(rest, slash):end])
                isempty(name) && continue
                snapshot_date = max(snapshot_date, date)
                rec = get!(records, name) do
                    SnapshotRecord(name)
                end
                _apply_snapshot_triple!(rec, predicate, value, is_iri)
            end
        end
    end

    for rec in values(records)
        _clean_record!(rec)
        isempty(rec.uuid) || (by_uuid[rec.uuid] = rec)
    end

    if cache
        try
            open(cache_path, "w") do io
                Serialization.serialize(io, (records = records, by_uuid = by_uuid, date = snapshot_date))
            end
        catch err
            @warn "Could not write snapshot metadata cache" path = cache_path exception = err
        end
    end

    return records, by_uuid, snapshot_date
end

"""
    ensure_snapshot(path; url=SNAPSHOT_URL, download=true) -> Bool

Makes sure the metadata snapshot exists. Returns `false` when the file is
missing and downloading is disabled or fails.
"""
function ensure_snapshot(
    path::AbstractString;
    url::AbstractString = SNAPSHOT_URL,
    download::Bool = true,
)
    isfile(path) && return true
    download || return false
    mkpath(dirname(abspath(path)))
    try
        @info "Downloading package metadata snapshot" url destination = path
        HTTP.download(url, path)
        return isfile(path)
    catch err
        @warn "Could not download package metadata snapshot; continuing with registry data only" url exception = err
        return false
    end
end
