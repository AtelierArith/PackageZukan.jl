"""
HTTP API and static WebUI server for PackageZukan.jl.
"""

using HTTP
using JSON3
using Sockets

const WEB_DIR = abspath(joinpath(@__DIR__, "..", "web"))
const JSON_HEADERS = [
    "Content-Type" => "application/json; charset=utf-8",
    "Access-Control-Allow-Origin" => "*",
    "Access-Control-Allow-Methods" => "GET, POST, OPTIONS",
    "Access-Control-Allow-Headers" => "Content-Type",
]

function _json_response(data; status::Int = 200)
    return HTTP.Response(status, JSON_HEADERS, JSON3.write(data))
end

function _package_dict(item::PackageItem; engine::Union{PackageSearchEngine, Nothing} = nothing)
    dependents_count = isnothing(engine) ? item.direct_dependents : length(engine.dependents[item.id])
    return Dict{String, Any}(
        "id" => item.id,
        "name" => item.name,
        "uuid" => item.uuid,
        "owner" => item.owner,
        "repo" => item.repo,
        "subdir" => item.subdir,
        "description" => item.description,
        "topics" => item.topics,
        "license" => item.license,
        "latest_version" => item.latest_version,
        "julia_compat" => item.julia_compat,
        "stars" => item.stars,
        "forks" => item.forks,
        "open_issues" => item.open_issues,
        "watchers" => item.watchers,
        "release_count" => item.release_count,
        "commit_count" => item.commit_count,
        "contributor_count" => item.contributor_count,
        "monthly_downloads" => item.monthly_downloads,
        "direct_dependents" => dependents_count,
        "transitive_dependents" => item.transitive_dependents,
        "pagerank" => item.pagerank,
        "is_jll" => item.is_jll,
        "is_stdlib" => item.is_stdlib,
        "is_archived" => item.is_archived,
        "created_at" => item.created_at,
        "last_pushed_at" => item.last_pushed_at,
        "latest_release_date" => item.latest_release_date,
        "deps" => item.deps,
        "pkg_add" => "using Pkg; Pkg.add(\"$(item.name)\")",
        "github_url" => isempty(item.repo) ? "" : item.repo,
        "juliahub_url" => "https://juliahub.com/ui/Packages/General/$(item.name)",
        "docs_url" => isempty(item.repo) ? "" : item.repo * (isempty(item.subdir) ? "" : "/tree/HEAD/" * item.subdir) * "#readme",
    )
end

function _result_dict(r::SearchResult, engine::PackageSearchEngine)
    d = _package_dict(r.item; engine)
    d["score"] = round(r.score; digits = 4)
    d["text_score"] = round(r.text_score; digits = 4)
    d["topic_score"] = round(r.topic_score; digits = 4)
    d["description_score"] = round(r.description_score; digits = 4)
    d["popularity"] = round(r.popularity; digits = 4)
    d["reasons"] = r.reasons
    return d
end

function _parse_bool(value, default::Bool)
    value isa Bool && return value
    value isa AbstractString && return lowercase(strip(value)) in ("true", "1", "yes", "on")
    return default
end

function _parse_int_param(value, default::Int, lo::Int, hi::Int)
    if value isa AbstractString
        parsed = tryparse(Int, strip(value))
        return isnothing(parsed) ? default : clamp(parsed, lo, hi)
    end
    value isa Integer && !(value isa Bool) && return clamp(Int(value), lo, hi)
    return default
end

function _params_dict(req::HTTP.Request)
    uri = HTTP.URI(req.target)
    return uri, HTTP.queryparams(uri)
end

function _make_router(engine::PackageSearchEngine)
    index_html_path = joinpath(WEB_DIR, "index.html")

    return function (req::HTTP.Request)
        if req.method == "OPTIONS"
            return HTTP.Response(204, JSON_HEADERS, "")
        end

        uri = HTTP.URI(req.target)
        path = uri.path

        if req.method == "GET" && (path == "/" || path == "/index.html")
            isfile(index_html_path) ||
                return HTTP.Response(404, ["Content-Type" => "text/plain"], "web/index.html not found")
            return HTTP.Response(
                200,
                ["Content-Type" => "text/html; charset=utf-8"],
                read(index_html_path, String),
            )
        end

        if req.method == "GET" && path == "/api/stats"
            stats = engine.stats
            payload = Dict{String, Any}(
                "total" => stats["total"],
                "with_description" => stats["with_description"],
                "jll_count" => stats["jll_count"],
                "stdlib_count" => stats["stdlib_count"],
                "archived_count" => stats["archived_count"],
                "topic_count" => stats["topic_count"],
                "top_topics" => [
                    Dict("name" => t.first, "count" => t.second) for t in first(stats["top_topics"], min(60, length(stats["top_topics"])))
                ],
                "licenses" => [
                    Dict("name" => l.first, "count" => l.second) for l in first(stats["licenses"], min(30, length(stats["licenses"])))
                ],
                "metadata" => stats["metadata"],
                "vocab" => Dict(
                    "text" => length(engine.index.text_view.vocab),
                    "topic" => length(engine.index.topic_view.vocab),
                    "description" => length(engine.index.description_view.vocab),
                ),
            )
            return _json_response(payload)
        end

        if req.method == "GET" && path == "/api/featured"
            _, params = _params_dict(req)
            topk = _parse_int_param(get(params, "topk", 12), 12, 1, 50)
            results, pq, total, page = browse(engine; topk = topk, page = 1)
            return _json_response(
                Dict{String, Any}(
                    "results" => [_result_dict(r, engine) for r in results],
                    "total" => total,
                    "parsed_query" => Dict("mode" => "browse"),
                ),
            )
        end

        if req.method == "POST" && path == "/api/search"
            payload = try
                JSON3.read(String(req.body))
            catch err
                return _json_response(Dict("error" => "Invalid JSON: $(err)"); status = 400)
            end
            payload isa JSON3.Object || return _json_response(Dict("error" => "Expected a JSON object"); status = 400)

            query = get(payload, :query, "")
            query isa AbstractString || return _json_response(Dict("error" => "query must be a string"); status = 400)
            topk = _parse_int_param(get(payload, :topk, 12), 12, 1, 50)
            page = _parse_int_param(get(payload, :page, 1), 1, 1, typemax(Int))
            topic = get(payload, :topic, nothing)
            license = get(payload, :license, nothing)
            owner = get(payload, :owner, nothing)
            include_jll = _parse_bool(get(payload, :include_jll, false), false)
            include_stdlib = _parse_bool(get(payload, :include_stdlib, true), true)
            min_stars = _parse_int_param(get(payload, :min_stars, 0), 0, 0, typemax(Int))
            sort_raw = get(payload, :sort, "relevance")
            sort = sort_raw isa AbstractString ? Symbol(lowercase(sort_raw)) : :relevance
            sort in (:relevance, :stars, :downloads, :dependents, :recent) || (sort = :relevance)

            t0 = time_ns()
            results, pq, total, current_page = search(
                engine,
                query;
                topk,
                page,
                topic = topic isa AbstractString ? topic : nothing,
                license = license isa AbstractString ? license : nothing,
                owner = owner isa AbstractString ? owner : nothing,
                include_jll,
                include_stdlib,
                min_stars,
                sort,
            )
            elapsed_ms = (time_ns() - t0) / 1e6

            exact = nothing
            similar = Any[]
            if pq.mode === :exact && !isnothing(pq.exact_name)
                item = get_package(engine, pq.exact_name)
                if !isnothing(item)
                    exact = _package_dict(item; engine)
                    similar = [_result_dict(r, engine) for r in similar_packages(engine, item.name; topk = 8)]
                end
            end

            return _json_response(
                Dict{String, Any}(
                    "elapsed_ms" => round(elapsed_ms; digits = 2),
                    "total" => total,
                    "page" => current_page,
                    "page_size" => topk,
                    "pages" => cld(total, topk),
                    "parsed_query" => Dict(
                        "mode" => String(pq.mode),
                        "exact_name" => pq.exact_name,
                        "expanded_terms" => pq.expanded_terms,
                        "topics" => pq.topics,
                    ),
                    "exact" => exact,
                    "similar" => similar,
                    "results" => [_result_dict(r, engine) for r in results],
                ),
            )
        end

        if req.method == "GET" && startswith(path, "/api/package/")
            raw_name = String(path[length("/api/package/")+1:end])
            item = get_package(engine, raw_name)
            isnothing(item) && return _json_response(Dict("error" => "Package not found"); status = 404)
            deps = dependencies_of(engine, item.name; topk = 40)
            dependents = dependents_of(engine, item.name; topk = 40)
            similar = similar_packages(engine, item.name; topk = 8)
            together = together_packages(engine, item.name; topk = 8)
            return _json_response(
                Dict{String, Any}(
                    "package" => _package_dict(item; engine),
                    "dependencies" => [_package_dict(it; engine) for it in deps],
                    "dependents" => [_package_dict(it; engine) for it in dependents],
                    "similar" => [_result_dict(r, engine) for r in similar],
                    "together" => [_result_dict(r, engine) for r in together],
                ),
            )
        end

        if req.method == "GET" && startswith(path, "/api/similar/")
            raw_name = String(path[length("/api/similar/")+1:end])
            _, params = _params_dict(req)
            topk = _parse_int_param(get(params, "topk", 12), 12, 1, 50)
            include_jll = _parse_bool(get(params, "include_jll", false), false)
            exclude_deps = _parse_bool(get(params, "exclude_deps", true), true)
            item = get_package(engine, raw_name)
            isnothing(item) && return _json_response(Dict("error" => "Package not found"); status = 404)
            similar = similar_packages(
                engine, item.name; topk, include_jll, exclude_deps,
            )
            together = together_packages(engine, item.name; topk, include_jll)
            return _json_response(
                Dict{String, Any}(
                    "package" => _package_dict(item; engine),
                    "similar" => [_result_dict(r, engine) for r in similar],
                    "together" => [_result_dict(r, engine) for r in together],
                ),
            )
        end

        if req.method == "POST" && path == "/api/recommend"
            payload = try
                JSON3.read(String(req.body))
            catch err
                return _json_response(Dict("error" => "Invalid JSON: $(err)"); status = 400)
            end
            payload isa JSON3.Object || return _json_response(Dict("error" => "Expected a JSON object"); status = 400)
            names = String[]
            raw_packages = get(payload, :packages, nothing)
            if raw_packages isa JSON3.Array
                for value in raw_packages
                    value isa AbstractString && push!(names, String(value))
                end
            elseif raw_packages isa AbstractString
                append!(names, parse_package_names(raw_packages))
            end
            raw_text = get(payload, :text, "")
            raw_text isa AbstractString && !isempty(strip(raw_text)) &&
                append!(names, parse_package_names(raw_text))
            unique!(names)
            isempty(names) && return _json_response(Dict("error" => "packages must not be empty"); status = 400)

            topk = _parse_int_param(get(payload, :topk, 12), 12, 1, 50)
            include_jll = _parse_bool(get(payload, :include_jll, false), false)
            exclude_deps = _parse_bool(get(payload, :exclude_deps, true), true)
            t0 = time_ns()
            results, resolved, unknown = recommend_from_stack(
                engine, names; topk, include_jll, exclude_deps,
            )
            elapsed_ms = (time_ns() - t0) / 1e6
            return _json_response(
                Dict{String, Any}(
                    "elapsed_ms" => round(elapsed_ms; digits = 2),
                    "resolved" => resolved,
                    "unknown" => unknown,
                    "results" => [_result_dict(r, engine) for r in results],
                ),
            )
        end

        return _json_response(Dict("error" => "Not found"); status = 404)
    end
end

function _free_port(host::AbstractString)::Int
    bind_host = host in ("0.0.0.0", "") ? ip"0.0.0.0" :
                host == "::" ? ip"::" :
                host == "localhost" ? ip"127.0.0.1" : parse(IPAddr, host)
    socket = Sockets.listen(bind_host, 0)
    port = Int(Sockets.getsockname(socket)[2])
    close(socket)
    return port
end

function _open_browser(url)
    cmd = if Sys.isapple()
        `open $url`
    elseif Sys.iswindows()
        `rundll32.exe url.dll,FileProtocolHandler $url`
    else
        `xdg-open $url`
    end
    try
        run(cmd)
    catch err
        err isa InterruptException && rethrow()
        @warn "Could not launch the browser. Open the URL manually." url exception = err
    end
end

"""
    serve(engine; host="127.0.0.1", port=8080, async=false, open_browser=false)

Starts the PackageZukan WebUI/API server.
"""
function serve(
    engine::PackageSearchEngine;
    host::AbstractString = "127.0.0.1",
    port::Union{Int, Nothing} = 8080,
    async::Bool = false,
    open_browser::Bool = false,
)
    handler = _make_router(engine)
    requested = something(port, 8080)
    requested == 0 && (requested = _free_port(host))
    server = try
        HTTP.serve!(handler, host, requested; verbose = false)
    catch err
        isnothing(port) && err isa HTTP.AddressInUseError || rethrow()
        HTTP.serve!(handler, host, _free_port(host); verbose = false)
    end
    try
        address = host == "0.0.0.0" ? "127.0.0.1" : host == "::" ? "::1" : host
        authority = occursin(':', address) && !startswith(address, "[") ? "[$address]" : address
        url = "http://$authority:$(HTTP.port(server))"
        @info "PackageZukan WebUI ready" url packages = length(engine.items)
        open_browser && _open_browser(url)
        async && return server
        wait(server)
    catch
        close(server)
        rethrow()
    end
    close(server)
    return server
end

"""
    serve(; data_dir=default_data_dir(), host="127.0.0.1", port=nothing,
          async=false, rebuild=false, open_browser=true)

Loads (or builds if absent) the package database and launches the WebUI.
"""
function serve(;
    data_dir::AbstractString = default_data_dir(),
    host::AbstractString = "127.0.0.1",
    port::Union{Int, Nothing} = nothing,
    async::Bool = false,
    rebuild::Bool = false,
    open_browser::Bool = true,
    download_snapshot::Bool = true,
)
    db_path = joinpath(data_dir, "packagezukan.sqlite")
    engine = (rebuild || !isfile(db_path)) ?
             build_database(data_dir; download_snapshot) : load_engine(data_dir)
    server = nothing
    try
        server = serve(engine; host, port, async, open_browser)
    finally
        if !async || isnothing(server)
            close(engine)
        end
    end
    if async
        errormonitor(@async try
            wait(server)
        finally
            close(engine)
        end)
    end
    return server
end
