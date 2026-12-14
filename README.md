# PackageZukan.jl

PackageZukan.jl は、Julia の General registry に登録されているパッケージを検索し、
パッケージ名から類似パッケージ・一緒に使われるパッケージを推薦するシステムです。
[CodeZukan.jl](../CodeZukan.jl) と同じ「ローカル検索・LLM なし」の方針で、
Registry、SQLite、TF-IDF の疎行列インデックス、HTTP API、Web UI で構成しています。

- 日本語の目的（「可視化したい」「時系列を予測したい」）から検索
- パッケージ名（`DataFrames`、`Plots` など）から類似パッケージを推薦
- 手持ちのパッケージ構成（スタック）から、次に使うパッケージを推薦
- GitHub topics、依存関係、説明文、stars、月間ダウンロード、依存元の数を使ったランキング
- すべてローカルで完結（検索時に外部 API を呼びません）

## クイックスタート

```bash
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=.
```

REPL で次を実行します。

```julia
using PackageZukan
serve()
```

初回は General registry の読み込み、メタデータスナップショットの取得、SQLite と
検索インデックスの構築を行います（数秒〜十数秒）。準備できるとブラウザが開きます。
自動で開かない場合は、REPL に表示された URL を開いてください。

```text
http://127.0.0.1:8080
```

`http://127.0.0.1:8080/?q=DataFrames` のように検索語を URL で渡すこともできます。
スタック推薦は `?mode=stack&stack=DataFrames,Plots` で直接開けます。

## Web UI

![起動直後。人気パッケージと右側の使い方ガイド](./assets/start.png)

### 1. 目的から検索する

検索欄に「データフレーム」「可視化」「機械学習」「微分方程式」「最適化」などを入力します。
日本語は内蔵の辞書で英語のパッケージ用語・GitHub topic に展開されます。

検索結果のカードには次が表示されます。

| 表示 | 意味 |
| --- | --- |
| ★ | GitHub stars |
| ⬇ | 月間ダウンロード数（juliapkgstats.com 由来） |
| ↳ | 直接の依存元パッケージ数 |
| topic | GitHub topics |
| reasons | なぜ上位に来たか（名前一致、トピック、説明文など） |

### 2. パッケージ名から類似パッケージを探す

検索欄に `DataFrames` のようにパッケージ名を入れます。
完全一致のパッケージが先頭に表示され、右側の詳細パネルが自動で開きます。

![DataFrames を検索した状態。右側に詳細と類似パッケージが表示される](./assets/package-similar.png)

詳細パネルには次のタブがあります。

| タブ | 内容 |
| --- | --- |
| 類似 | 説明文・トピック・依存関係が似ているパッケージ |
| 一緒に使う | 同じパッケージと一緒にインストールされることが多いパッケージ |
| 依存 | そのパッケージが直接依存しているパッケージ |
| 使われている | そのパッケージに依存しているパッケージ |

「類似」は単なる依存関係の一覧ではありません。説明文の類似度、GitHub topics の
類似度、依存関係プロファイルの Jaccard 係数、同じ作者かどうか、共起利用を
組み合わせています。直接の依存パッケージは除外し、同じリポジトリの sibling
パッケージも重複表示しないようにしています。

### 3. スタックから推薦する

右上の **スタック推薦** タブで、手持ちのパッケージを入力します。

```text
DataFrames, Plots, CSV
```

または Julia のコードをそのまま貼り付けられます。

```julia
using DifferentialEquations, Plots
```

![DataFrames と Plots のスタックから推薦した状態](./assets/stack.png)

直接の依存パッケージは「すでに入っているもの」として除外し、説明文・トピック・
依存関係・共起利用から次のパッケージを推薦します。

## Julia から使う

データベースを構築した後は、`load_engine()` で検索エンジンを読み込めます。

```julia
using PackageZukan

engine = load_engine()
try
    # 目的から検索
    results, parsed, total, page = search(engine, "可視化"; topk=5)
    for r in results
        println(r.item.name, "  ", r.item.description)
        println("  reasons: ", join(r.reasons, " / "))
    end

    # パッケージ名から類似パッケージ
    for r in similar_packages(engine, "DataFrames"; topk=5)
        println(r.item.name, "  ", join(r.reasons, " / "))
    end

    # 一緒に使われるパッケージ
    for r in together_packages(engine, "Plots"; topk=5)
        println(r.item.name, "  ", join(r.reasons, " / "))
    end
finally
    close(engine)
end
```

### 主な API

| 関数 | 説明 |
| --- | --- |
| `search(engine, query; topk, page, topic, license, include_jll, sort)` | 目的・キーワード検索。空文字なら人気順 |
| `similar_packages(engine, name; topk)` | 類似パッケージ |
| `together_packages(engine, name; topk)` | 一緒に使われるパッケージ |
| `recommend_from_stack(engine, names; topk)` | スタックからの推薦 |
| `dependencies_of(engine, name)` | 直接依存 |
| `dependents_of(engine, name)` | 直接の依存元 |
| `get_package(engine, name_or_uuid)` | パッケージ取得 |
| `build_database(data_dir)` | Registry とメタデータから DB を再構築 |
| `load_engine(data_dir)` | 既存 DB とインデックスを読み込む |
| `serve(; port, open_browser, rebuild)` | Web UI を起動 |

## HTTP API

Web UI は次の JSON API を使っています。外部からも利用できます。

### 検索

```bash
curl -s http://127.0.0.1:8080/api/search \
  -H 'Content-Type: application/json' \
  -d '{"query":"可視化","topk":5}'
```

`query` がパッケージ名のときは、レスポンスに `exact` と `similar` が入ります。

```bash
curl -s http://127.0.0.1:8080/api/search \
  -H 'Content-Type: application/json' \
  -d '{"query":"DataFrames","topk":5}'
```

### 類似パッケージ

```bash
curl -s 'http://127.0.0.1:8080/api/similar/DataFrames?topk=8'
```

### パッケージ詳細

```bash
curl -s 'http://127.0.0.1:8080/api/package/DataFrames'
```

`package`、`dependencies`、`dependents`、`similar`、`together` を返します。

### スタック推薦

```bash
curl -s http://127.0.0.1:8080/api/recommend \
  -H 'Content-Type: application/json' \
  -d '{"text":"using DataFrames, Plots","topk":8}'
```

### 統計

```bash
curl -s http://127.0.0.1:8080/api/stats
curl -s 'http://127.0.0.1:8080/api/featured?topk=12'
```

## データ

### General registry

`Pkg.Registry.reachable_registries()` 経由で読みます。レジストリが圧縮 tarball でも
展開済みディレクトリでも動作します。取得する情報は次のとおりです。

- パッケージ名、UUID、リポジトリ URL、subdir
- 最新の non-yanked バージョン
- 最新バージョンの依存関係（stdlib 名も解決）
- Julia の compat

### メタデータスナップショット

General registry には説明文、GitHub topics、stars、ダウンロード数がありません。
そこで [JuliaEcosystemGraph](https://github.com/mthelm85/JuliaEcosystemGraph) が公開している
N-Quads スナップショット（約 14,600 パッケージ、2026-10-26 時点）を初回にダウンロードし、
`data/julia_ecosystem.nq.gz` に保存します。

取得する情報:

- `schema:description`
- GitHub topics（`dcterms:subject`）
- stars、forks、open issues、watchers
- 月間ダウンロード数、直接・間接の依存元数、PageRank
- license、owner、作成日、最終リリース日
- 依存関係

スナップショットは `scripts/build_db.jl` または `build_database()` で再取得できます。
ネットワークがない場合でも、General registry の名前・依存関係だけで検索できます
（説明文による検索精度は落ちます）。

### 保存先

| ファイル | 内容 |
| --- | --- |
| `data/packagezukan.sqlite` | パッケージメタデータ |
| `data/packagezukan_index.jls` | TF-IDF 疎行列インデックス |
| `data/julia_ecosystem.nq.gz` | メタデータスナップショット |
| `data/julia_ecosystem.nq.gz.jls` | パース済みスナップショットのキャッシュ |

## 検索・推薦の仕組み

### 検索

3 種類の TF-IDF ビューを作ります。

| ビュー | 特徴量 |
| --- | --- |
| text | パッケージ名（2倍）、説明文、topics（2倍）、owner、license |
| topic | topics（8倍）、owner、パッケージ名 |
| description | 説明文のみ |

検索スコアは `0.38 * text + 0.34 * topic + 0.28 * description` に、
人気度（stars、月間 DL、依存元数の対数）と品質ボーナスを加えます。
パッケージ名の完全一致には大きなボーナスを与えます。

検索結果は同じリポジトリの sibling パッケージが並ばないように多様化します
（例: Makie ファミリが一覧を埋めない）。

### 類似パッケージ

```text
0.50 * 説明文類似度
+ 0.22 * topic 類似度
+ 0.13 * text 類似度
+ 0.10 * 共起利用スコア
+ 0.10 * 依存関係 Jaccard
+ 0.03 * 人気度
+ 同じ作者ボーナス
- 直接依存元ペナルティ
```

直接の依存パッケージと同一リポジトリの sibling は除外します。
`reasons` には「共通トピック」「共通の依存」「一緒に使われています」など、
推薦理由を付けます。

### 一緒に使われるパッケージ

あるパッケージに依存しているパッケージ（利用者）を集め、その利用者が同時に
依存している別のパッケージを数えます。さらに、共通の依存パッケージを使っている
パッケージも弱い重みで加えます。ユビキタスな依存（利用者が 500 を超えるもの）は
推薦を支配しないように除外しています。

### 日本語クエリ

[`src/query.jl`](src/query.jl) の辞書で、日本語の目的を英語の検索語と
GitHub topic に変換します。

| 入力 | 展開される語（例） |
| --- | --- |
| データフレーム | dataframe, tabular, table, data, manipulation |
| 可視化 | visualization, plotting, plot, graphics, chart |
| 機械学習 | machine, learning, deep, neural, network, ml |
| 強化学習 | reinforcement, learning, rl, deep, q-network, policy |
| 微分方程式 | differential, equation, ode, sde, pde, solver |
| 最適化 | optimization, mathematical, linear, programming, solver |
| 時系列 | time, series, forecasting, forecast |
| 自然言語処理 | natural, language, processing, nlp, text |

特定的な表現を先に消費するので、「強化学習」が「化学」にもマッチするような
誤展開は起きません。

## スクリプト

```bash
# DB を作り直す
julia --project=. scripts/build_db.jl

# サーバーを起動する（ブラウザは開かない）
julia --project=. scripts/serve.jl 8080
```

`serve(rebuild=true)` で再構築して起動することもできます。

```julia
using PackageZukan
serve(rebuild=true)
```

## テスト

```bash
julia --project=. -e 'using Pkg; Pkg.test()'
```

## 制限

- メタデータはスナップショット時点（2026-10-26）のものです。最新バージョン・依存関係は
  General registry から取得しますが、stars や説明文はスナップショット時点です。
- 説明文がないパッケージ（約 4,000 件、主に JLL や新しいパッケージ）は、名前・topics・
  依存関係だけで検索されます。
- 推薦は「内容の類似」と「共起利用」のヒューリスティックです。LLM による意味理解や
  ユーザの実際のインストール履歴は使いません。
- GitHub のスター数やダウンロード数は popularity のシグナルとして使いますが、
  検索結果を人気だけで埋めないように重みを調整しています。

## ライセンス

MIT
