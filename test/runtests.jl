using Test
using PackageZukan
using CodecZlib
using HTTP
using Sockets

function free_port()
    socket = Sockets.listen(ip"127.0.0.1", 0)
    port = Int(Sockets.getsockname(socket)[2])
    close(socket)
    return port
end

function make_item(
    id::Int,
    name::AbstractString;
    description::AbstractString = "",
    topics::Vector{String} = String[],
    deps::Vector{String} = String[],
    stars::Int = 0,
    downloads::Int = 0,
    direct_dependents::Int = 0,
    transitive_dependents::Int = 0,
    repo::AbstractString = "",
    owner::AbstractString = "",
    license::AbstractString = "MIT",
    latest_version::AbstractString = "1.0.0",
    is_jll::Bool = false,
    is_stdlib::Bool = false,
    is_archived::Bool = false,
    latest_release_date::AbstractString = "2025-01-01",
)
    return PackageItem(
        id, String(name), "uuid-" * string(id), String(owner), String(repo), "",
        String(description), topics, String(license), String(latest_version), "",
        stars, 0, 0, 0, 1, 0, 0, downloads, direct_dependents,
        transitive_dependents, 0.0, is_jll, is_stdlib, is_archived,
        "", "", String(latest_release_date), deps,
    )
end

function synthetic_items()
    return PackageItem[
        make_item(1, "DataFrames";
            description = "In-memory tabular data in Julia",
            topics = ["data", "dataframe", "tabular-data"],
            deps = ["Tables", "DataAPI"],
            stars = 1800, downloads = 270_000, direct_dependents = 4,
            transitive_dependents = 100,
            repo = "https://github.com/JuliaData/DataFrames.jl",
            owner = "JuliaData"),
        make_item(2, "Tables";
            description = "Interface for tabular data",
            topics = ["data", "table"],
            stars = 300, downloads = 400_000,
            repo = "https://github.com/JuliaData/Tables.jl", owner = "JuliaData"),
        make_item(3, "DataFramesMeta";
            description = "Metaprogramming tools for DataFrames",
            topics = ["data", "dataframe"],
            deps = ["DataFrames", "Tables"],
            stars = 400, downloads = 50_000,
            repo = "https://github.com/JuliaData/DataFramesMeta.jl", owner = "JuliaData"),
        make_item(4, "CSV";
            description = "Read and write CSV files",
            topics = ["csv", "data"],
            deps = ["Tables"],
            stars = 500, downloads = 100_000,
            repo = "https://github.com/JuliaData/CSV.jl", owner = "JuliaData"),
        make_item(5, "Plots";
            description = "Powerful visualization and plotting for Julia",
            topics = ["plotting", "visualization"],
            deps = ["RecipesBase"],
            stars = 2000, downloads = 150_000, direct_dependents = 3,
            transitive_dependents = 50,
            repo = "https://github.com/JuliaPlots/Plots.jl", owner = "JuliaPlots"),
        make_item(6, "RecipesBase";
            description = "Base recipes for plotting",
            topics = ["plotting"],
            stars = 200, downloads = 450_000,
            repo = "https://github.com/JuliaPlots/Plots.jl", owner = "JuliaPlots"),
        make_item(7, "Makie";
            description = "Interactive data visualization and plotting in Julia",
            topics = ["plotting", "visualization", "graphics"],
            deps = ["GeometryBasics"],
            stars = 2800, downloads = 75_000,
            repo = "https://github.com/MakieOrg/Makie.jl", owner = "MakieOrg"),
        make_item(8, "Gadfly";
            description = "Statistical graphics and plotting for Julia",
            topics = ["plotting", "graphics"],
            stars = 1900, downloads = 3_000,
            repo = "https://github.com/GiovineItalia/Gadfly.jl", owner = "GiovineItalia"),
        make_item(9, "Flux";
            description = "Relax! Flux is the ML library that doesn't make you tensor",
            topics = ["machine-learning", "deep-learning", "neural-networks"],
            deps = ["NNlib"],
            stars = 4700, downloads = 25_000,
            repo = "https://github.com/FluxML/Flux.jl", owner = "FluxML"),
        make_item(10, "MLJ";
            description = "A Julia machine learning framework",
            topics = ["machine-learning", "statistics"],
            stars = 1900, downloads = 3_000,
            repo = "https://github.com/alan-turing-institute/MLJ.jl",
            owner = "alan-turing-institute"),
        make_item(11, "NNlib";
            description = "Neural network primitives for Julia",
            topics = ["machine-learning", "deep-learning"],
            stars = 300, downloads = 300_000,
            repo = "https://github.com/FluxML/NNlib.jl", owner = "FluxML"),
        make_item(12, "DifferentialEquations";
            description = "Differential equation solvers and scientific machine learning",
            topics = ["differential-equations", "ode", "sciml"],
            deps = ["OrdinaryDiffEq"],
            stars = 3100, downloads = 35_000,
            repo = "https://github.com/SciML/DifferentialEquations.jl", owner = "SciML"),
        make_item(13, "OrdinaryDiffEq";
            description = "High performance ordinary differential equation solvers",
            topics = ["differential-equations", "ode"],
            stars = 600, downloads = 80_000,
            repo = "https://github.com/SciML/OrdinaryDiffEq.jl", owner = "SciML"),
        make_item(14, "AnalysisApp";
            description = "An end-to-end data analysis application",
            topics = ["data", "plotting"],
            deps = ["DataFrames", "CSV", "Plots", "Statistics"],
            stars = 50, downloads = 1_000,
            repo = "https://github.com/example/AnalysisApp.jl", owner = "example"),
    ]
end

@testset "PackageZukan.jl" begin
    @testset "N-Quads snapshot parser" begin
        mktempdir() do dir
            path = joinpath(dir, "test.nq.gz")
            lines = [
                "<https://juliahub.com/ui/Packages/General/DataFrames> <http://purl.org/dc/terms/identifier> \"a93c6f00-e57d-5684-b7b6-d8193f3e46c0\"^^<http://www.w3.org/2001/XMLSchema#string> .",
                "<https://juliahub.com/ui/Packages/General/DataFrames> <https://schema.org/description> \"In-memory tabular data in Julia\"^^<http://www.w3.org/2001/XMLSchema#string> .",
                "<https://juliahub.com/ui/Packages/General/DataFrames> <http://purl.org/dc/terms/subject> <https://github.com/topics/tabular-data> .",
                "<https://juliahub.com/ui/Packages/General/DataFrames> <https://julia-ecosystem.org/ns/dependsOn> <https://juliahub.com/ui/Packages/General/Tables> .",
                "<https://julia-ecosystem.org/snapshots/2026-10-26/DataFrames> <https://julia-ecosystem.org/ns/stars> \"1842\"^^<http://www.w3.org/2001/XMLSchema#integer> <https://julia-ecosystem.org/snapshots/2026-10-26> .",
                "<https://julia-ecosystem.org/snapshots/2026-10-26/DataFrames> <https://julia-ecosystem.org/ns/monthlyDownloads> \"272059\"^^<http://www.w3.org/2001/XMLSchema#integer> .",
                "<https://julia-ecosystem.org/snapshots/2026-10-26/DataFrames> <https://julia-ecosystem.org/ns/forPackage> <https://juliahub.com/ui/Packages/General/DataFrames> <https://julia-ecosystem.org/snapshots/2026-10-26> .",
            ]
            open(path, "w") do io
                gz = GzipCompressorStream(io)
                for line in lines
                    println(gz, line)
                end
                close(gz)
            end
            records, by_uuid, date = load_snapshot_metadata(path; cache = false)
            @test date == "2026-10-26"
            @test haskey(records, "DataFrames")
            rec = records["DataFrames"]
            @test rec.description == "In-memory tabular data in Julia"
            @test rec.topics == ["tabular-data"]
            @test rec.stars == 1842
            @test rec.monthly_downloads == 272_059
            @test rec.depends_on == ["Tables"]
            @test rec.uuid == "a93c6f00-e57d-5684-b7b6-d8193f3e46c0"
            @test by_uuid[rec.uuid] === rec
        end
    end

    @testset "Query parsing" begin
        pq = parse_query("DataFrames")
        @test pq.mode === :exact
        @test pq.exact_name == "DataFrames"
        @test "dataframes" in pq.expanded_terms

        pq = parse_query("機械学習")
        @test pq.mode === :search
        @test "machine" in pq.expanded_terms
        @test "learning" in pq.expanded_terms
        @test !("chemistry" in pq.expanded_terms)

        pq = parse_query("強化学習")
        @test "reinforcement" in pq.expanded_terms
        @test !("chemistry" in pq.expanded_terms)
        @test !("cheminformatics" in pq.expanded_terms)

        pq = parse_query("グラフ理論")
        @test "graph" in pq.expanded_terms
        @test !("plotting" in pq.expanded_terms)

        pq = parse_query("可視化")
        @test "visualization" in pq.expanded_terms
        @test "plotting" in pq.expanded_terms

        @test parse_package_names("using DataFrames, Plots") == ["DataFrames", "Plots"]
        @test parse_package_names("Pkg.add([\"CSV\", \"DataFrames\"])") == ["CSV", "DataFrames"]
    end

    items = synthetic_items()
    engine = build_engine(items)
    try
        @testset "Search" begin
            results, pq, total, page = search(engine, "DataFrames"; topk = 5)
            @test pq.mode === :exact
            @test first(results).item.name == "DataFrames"
            @test total > 0

            results, _, _, _ = search(engine, "可視化"; topk = 5)
            names = [r.item.name for r in results]
            @test "Plots" in names || "Makie" in names

            results, _, _, _ = search(engine, "機械学習"; topk = 5)
            names = [r.item.name for r in results]
            @test "Flux" in names || "MLJ" in names

            results, _, _, _ = search(engine, "微分方程式"; topk = 3)
            @test first(results).item.name == "DifferentialEquations"

            results, _, _, _ = search(engine, "plot"; topk = 5)
            @test first(results).item.name == "Plots"

            results, _, _, _ = browse(engine; topk = 3)
            @test !isempty(results)
            @test all(!isempty(r.item.description) for r in results)
        end

        @testset "Recommendation" begin
            similar = similar_packages(engine, "DataFrames"; topk = 5)
            names = [r.item.name for r in similar]
            @test "DataFramesMeta" in names
            @test !("Tables" in names)

            together = together_packages(engine, "DataFrames"; topk = 5)
            names = [r.item.name for r in together]
            @test "CSV" in names

            recs, resolved, unknown = recommend_from_stack(engine, ["DataFrames"])
            @test resolved == ["DataFrames"]
            @test isempty(unknown)
            rec_names = [r.item.name for r in recs]
            @test "CSV" in rec_names || "Plots" in rec_names
            @test !("Tables" in rec_names)

            deps = dependencies_of(engine, "DataFrames")
            @test [d.name for d in deps] == ["Tables"]

            dependents = dependents_of(engine, "DataFrames")
            dependent_names = Set(d.name for d in dependents)
            @test "DataFramesMeta" in dependent_names
            @test "AnalysisApp" in dependent_names
        end

        @testset "HTTP API" begin
            port = free_port()
            server = serve(engine; port, async = true, open_browser = false)
            try
                base = "http://127.0.0.1:$port"
                stats = HTTP.get(base * "/api/stats")
                @test stats.status == 200
                @test occursin("total", String(stats.body))

                search_response = HTTP.post(
                    base * "/api/search",
                    ["Content-Type" => "application/json"],
                    """{"query":"DataFrames","topk":3}""",
                )
                @test search_response.status == 200
                @test occursin("DataFrames", String(search_response.body))

                similar_response = HTTP.get(base * "/api/similar/DataFrames?topk=3")
                @test similar_response.status == 200
                @test occursin("similar", String(similar_response.body))

                recommend_response = HTTP.post(
                    base * "/api/recommend",
                    ["Content-Type" => "application/json"],
                    """{"packages":["DataFrames"],"topk":3}""",
                )
                @test recommend_response.status == 200
                @test occursin("resolved", String(recommend_response.body))
            finally
                close(server)
            end
        end
    finally
        close(engine)
    end

    @testset "Registry access" begin
        packages = collect_registry_packages()
        @test length(packages) > 1000
        dataframes = only(filter(p -> p.name == "DataFrames", packages))
        @test "Tables" in dataframes.deps
        @test !isempty(dataframes.julia_compat)
    end
end
