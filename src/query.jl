"""
LLM-free query understanding for package search.

Japanese task descriptions are mapped to English package-domain terms and
GitHub topic names. English queries are split into normalized terms, and bare
package names are detected so the UI can switch to a "similar packages" view.
"""

const KIND_HINT_PATTERN = r"(パッケージ|ライブラリ|package|library)"i

# More specific phrases must come before broader ones.
const JP_DOMAIN_DICTIONARY = Pair{Regex, Tuple{Vector{String}, Vector{String}}}[
    r"(データフレーム|データフレーム操作|表形式|テーブルデータ|表データ|データ操作)" =>
        (["dataframe", "tabular", "table", "data", "manipulation"], ["dataframe", "tabular-data", "data"]),
    r"(グラフ理論|グラフアルゴリズム|ネットワーク分析|ネットワーク科学|複雑ネットワーク)" =>
        (["graph", "graph-theory", "network", "network-analysis", "graph-algorithms"], ["graph", "graph-theory", "network"]),
    r"(可視化|描画|作図|プロット|グラフ.*(?:描|書|表示)|チャート|図示)" =>
        (["visualization", "plotting", "plot", "graphics", "chart", "figure", "visualisation"], ["visualization", "plotting", "graphics"]),
    r"(強化学習|RL|Q学習|方策勾配|マルコフ決定過程)" =>
        (["reinforcement", "learning", "rl", "deep", "q-network", "policy"], ["reinforcement-learning", "deep-reinforcement-learning", "rl"]),
    r"(機械学習|深層学習|ディープラーニング|ニューラルネット|生成モデル|AI)" =>
        (["machine", "learning", "deep", "neural", "network", "ml", "generative"], ["machine-learning", "deep-learning", "neural-network"]),
    r"(統計|統計解析|回帰|分類|クラスタリング|ベイズ|確率|分布|検定)" =>
        (["statistics", "statistical", "regression", "classification", "clustering", "bayesian", "probability", "distribution", "test"], ["statistics", "regression", "bayesian"]),
    r"(微分方程式|常微分|偏微分|力学系|ODE|SDE|PDE|数値解析)" =>
        (["differential", "equation", "ode", "sde", "pde", "dynamical", "system", "solver"], ["differential-equations", "dynamical-systems", "scientific-machine-learning"]),
    r"(最適化|数理最適化|線形計画|整数計画|非線形計画|制約|ソルバー|最適制御)" =>
        (["optimization", "optimisation", "mathematical", "linear", "programming", "mixed", "integer", "solver", "constraint"], ["optimization", "linear-programming", "mathematical-optimization"]),
    r"(線形代数|行列|固有値|固有ベクトル|ベクトル|テンソル)" =>
        (["linear", "algebra", "matrix", "eigenvalue", "vector", "tensor", "decomposition"], ["linear-algebra", "matrix", "tensor"]),
    r"(時系列|時系列予測|時系列解析|予測)" =>
        (["time", "series", "forecasting", "forecast", "temporal"], ["time-series", "forecasting"]),
    r"(画像処理|画像解析|コンピュータビジョン|画像生成|CV)" =>
        (["image", "processing", "computer", "vision", "image-processing"], ["image-processing", "computer-vision", "image"]),
    r"(自然言語処理|テキスト処理|形態素解析|文章|NLP)" =>
        (["natural", "language", "processing", "nlp", "text", "tokenization"], ["natural-language-processing", "nlp", "text"]),
    r"(Web|ウェブ|HTTP|サーバ|API|REST|GraphQL)" =>
        (["web", "http", "server", "api", "rest", "graphql", "client"], ["web", "http", "api"]),
    r"(データベース|SQL|DB|クエリ)" =>
        (["database", "sql", "db", "query", "storage"], ["database", "sql"]),
    r"(並列|並列計算|分散|GPU|高速化|性能|パフォーマンス)" =>
        (["parallel", "distributed", "gpu", "cuda", "performance", "high-performance"], ["parallel-computing", "gpu", "performance"]),
    r"(自動微分|AD|勾配)" =>
        (["automatic", "differentiation", "autodiff", "gradient", "ad"], ["automatic-differentiation", "autodiff"]),
    r"(信号処理|音声|オーディオ|波形)" =>
        (["signal", "processing", "audio", "speech", "wavelet"], ["signal-processing", "audio", "speech"]),
    r"(化学|ケモインフォマティクス|分子|化合物)" =>
        (["chemistry", "cheminformatics", "molecule", "molecular", "compound"], ["chemistry", "cheminformatics", "molecular"]),
    r"(生物|バイオ|ゲノム|生命科学|生物情報)" =>
        (["biology", "bioinformatics", "genomics", "genome", "biological"], ["bioinformatics", "biology", "genomics"]),
    r"(物理|量子|天文|宇宙|素粒子)" =>
        (["physics", "quantum", "astronomy", "astrophysics", "particle"], ["physics", "quantum", "astronomy"]),
    r"(地理|GIS|地図|空間|地理空間)" =>
        (["geospatial", "gis", "spatial", "map", "geography"], ["geospatial", "gis", "spatial"]),
    r"(テスト|デバッグ|プロファイリング|ベンチマーク|検証)" =>
        (["testing", "test", "debugging", "profiling", "benchmark", "verification"], ["testing", "debugging", "profiling", "benchmark"]),
    r"(JSON|TOML|YAML|ファイル|入出力|シリアライズ)" =>
        (["json", "toml", "yaml", "file", "io", "serialization", "parsing"], ["json", "toml", "yaml", "file-io"]),
    r"(補間|数値積分|数値計算|科学技術計算|シミュレーション)" =>
        (["interpolation", "numerical", "integration", "scientific", "computing", "simulation"], ["interpolation", "scientific-computing", "simulation"]),
    r"(金融|経済|ファイナンス|ポートフォリオ)" =>
        (["finance", "financial", "economics", "portfolio", "trading"], ["finance", "economics"]),
    r"(ロボティクス|制御|ロボット|制御工学)" =>
        (["robotics", "control", "robot", "control-systems"], ["robotics", "control"]),
    r"(3D|ゲーム|グラフィックス|レンダリング)" =>
        (["3d", "game", "graphics", "rendering", "visualization"], ["3d", "game", "graphics", "rendering"]),
    r"(クラウド|AWS|GCP|Azure|Kubernetes)" =>
        (["cloud", "aws", "gcp", "azure", "kubernetes"], ["cloud", "aws", "gcp", "azure"]),
    r"(スパース|疎行列|疎)" =>
        (["sparse", "matrix", "sparsity"], ["sparse", "sparse-matrix"]),
    r"(最適輸送|OT)" =>
        (["optimal", "transport", "wasserstein"], ["optimal-transport"]),
    r"(ベイズ推定|MCMC|サンプリング|モンテカルロ)" =>
        (["bayesian", "mcmc", "sampling", "monte", "carlo", "inference"], ["bayesian", "mcmc", "sampling"]),
    r"(パッケージ管理|依存関係|バージョン管理)" =>
        (["package", "management", "dependency", "version", "registry"], ["package-management", "dependency-management"]),
    r"(ドキュメント|文書|マークダウン|LaTeX)" =>
        (["documentation", "document", "markdown", "latex", "publishing"], ["documentation", "markdown", "latex"]),
    r"(Excel|スプレッドシート|表計算)" =>
        (["excel", "spreadsheet", "xlsx", "csv"], ["excel", "spreadsheet"]),
    r"(PDF|文書変換)" =>
        (["pdf", "document", "conversion"], ["pdf"]),
    r"(量子コンピュータ|量子計算|量子回路)" =>
        (["quantum", "computing", "circuit", "qubit"], ["quantum-computing", "quantum"]),
    r"(グラフニューラル|GNN)" =>
        (["graph", "neural", "network", "gnn"], ["graph-neural-network", "graph"]),
    r"(データ|データセット|データ処理)" =>
        (["data", "dataset", "processing", "analysis"], ["data", "dataset"]),
]

const EN_SYNONYMS = Dict{String, Vector{String}}(
    "plot" => ["plot", "plotting", "visualization", "graphics"],
    "plots" => ["plot", "plotting", "visualization", "graphics"],
    "plotting" => ["plot", "plotting", "visualization", "graphics"],
    "viz" => ["visualization", "plotting", "graphics"],
    "visualization" => ["visualization", "plotting", "graphics"],
    "dataframe" => ["dataframe", "tabular", "table", "data"],
    "dataframes" => ["dataframe", "tabular", "table", "data"],
    "tabular" => ["tabular", "dataframe", "table", "data"],
    "ml" => ["machine", "learning", "neural", "network", "ml"],
    "ai" => ["machine", "learning", "neural", "network", "ai"],
    "deeplearning" => ["deep", "learning", "neural", "network"],
    "ode" => ["differential", "equation", "ode", "solver"],
    "pde" => ["differential", "equation", "pde", "solver"],
    "sde" => ["differential", "equation", "sde", "solver"],
    "optimization" => ["optimization", "optimisation", "solver"],
    "optimisation" => ["optimization", "optimisation", "solver"],
    "stats" => ["statistics", "statistical"],
    "statistics" => ["statistics", "statistical"],
    "nlp" => ["natural", "language", "processing", "nlp", "text"],
    "gpu" => ["gpu", "cuda", "parallel"],
    "ad" => ["automatic", "differentiation", "autodiff", "gradient"],
    "autodiff" => ["automatic", "differentiation", "autodiff", "gradient"],
    "io" => ["file", "io", "input", "output"],
    "sparse" => ["sparse", "matrix"],
)

const QUERY_STOPWORDS = Set([
    "a", "an", "the", "of", "to", "in", "on", "for", "with", "by", "from", "as",
    "is", "are", "be", "that", "this", "it", "how", "do", "i", "me", "my",
    "show", "give", "find", "get", "please", "want", "need", "use", "using",
    "julia", "package", "packages", "library", "libraries", "something", "some",
    "can", "could", "would", "should", "and", "or", "not", "any", "all",
    "を", "が", "に", "で", "と", "の", "は", "も", "や", "から", "まで",
    "たい", "する", "したい", "使いたい", "欲しい", "ほしい", "方法", "もの",
])

function _has_japanese(s::AbstractString)::Bool
    return occursin(r"[\p{Hiragana}\p{Katakana}\p{Han}]", s)
end

function _normalize_name_candidate(raw::AbstractString)::Union{Nothing, String}
    s = strip(raw)
    endswith(lowercase(s), ".jl") && (s = s[1:end-3])
    occursin(r"^[A-Za-z][A-Za-z0-9_]*$", s) || return nothing
    length(s) >= 2 || return nothing
    return String(s)
end

function _add_term!(terms::Vector{String}, seen::Set{String}, term::AbstractString)
    t = strip(term)
    isempty(t) && return
    low = lowercase(t)
    (low in QUERY_STOPWORDS || low in seen) && return
    push!(seen, low)
    push!(terms, low)
    return
end

function _add_english_terms!(terms, seen, text)
    for m in eachmatch(r"[A-Za-z][A-Za-z0-9_]*", text)
        word = m.match
        low = lowercase(word)
        _add_term!(terms, seen, low)
        for sub in _split_identifier(word)
            _add_term!(terms, seen, sub)
        end
        if haskey(EN_SYNONYMS, low)
            for syn in EN_SYNONYMS[low]
                _add_term!(terms, seen, syn)
            end
        end
    end
    return terms
end

"""
    parse_query(raw; topic_filter=nothing) -> ParsedQuery

Parses a free-text or Japanese task query. Bare alphanumeric strings are
treated as package-name lookups (`mode = :exact`) so the API/UI can return
that package plus its similar packages.
"""
function parse_query(raw::AbstractString; topic_filter::Union{Nothing, AbstractString} = nothing)::ParsedQuery
    s = strip(raw)
    normalized = lowercase(s)
    exact_name = _normalize_name_candidate(s)
    mode = isempty(s) ? :browse : (isnothing(exact_name) ? :search : :exact)

    expanded_terms = String[]
    seen = Set{String}()
    inferred_topics = String[]

    if !isempty(s)
        if !isnothing(exact_name)
            _add_term!(expanded_terms, seen, exact_name)
            for sub in _split_identifier(exact_name)
                _add_term!(expanded_terms, seen, sub)
            end
        end

        _add_english_terms!(expanded_terms, seen, s)

        if _has_japanese(s)
            # Consume matched spans so that a specific phrase such as
            # 強化学習 is not also matched by the broader 化学 entry.
            remaining = s
            for (pattern, (terms, topics)) in JP_DOMAIN_DICTIONARY
                occursin(pattern, remaining) || continue
                for t in terms
                    _add_term!(expanded_terms, seen, t)
                end
                for t in topics
                    t in inferred_topics || push!(inferred_topics, lowercase(t))
                end
                remaining = replace(remaining, pattern => " ")
            end
        end
    end

    if !isnothing(topic_filter) && !isempty(strip(topic_filter))
        topic = lowercase(strip(topic_filter))
        topic in inferred_topics || push!(inferred_topics, topic)
    end

    return ParsedQuery(
        String(s),
        normalized,
        mode,
        expanded_terms,
        exact_name,
        inferred_topics,
    )
end

"""
    parse_package_names(raw) -> Vector{String}

Extracts package names from a comma/space separated list or a snippet such as
`using DataFrames, Plots` or `Pkg.add(["CSV", "DataFrames"])`.
"""
function parse_package_names(raw::AbstractString)::Vector{String}
    s = replace(String(raw), r"\busing\b"i => " ")
    s = replace(s, r"\bimport\b"i => " ")
    s = replace(s, r"Pkg\.add"i => " ")
    s = replace(s, r"Pkg\.develop"i => " ")
    s = replace(s, r"[\(\)\[\]\{\}\"'`]" => " ")
    s = replace(s, r"#.*$"m => " ")
    names = String[]
    seen = Set{String}()
    for m in eachmatch(r"[A-Za-z][A-Za-z0-9_]*", s)
        name = m.match
        lower = lowercase(name)
        lower in ("using", "import", "pkg", "add", "develop", "julia", "v", "true", "false") && continue
        name in seen && continue
        push!(seen, name)
        push!(names, name)
    end
    return names
end
