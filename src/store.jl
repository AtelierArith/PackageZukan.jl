"""
SQLite persistence for PackageZukan package metadata.
"""

using SQLite
const DBInterface = SQLite.DBInterface

struct SQLiteStore <: AbstractPackageStore
    path::String
    db::SQLite.DB
end

function SQLiteStore(path::AbstractString)
    mkpath(dirname(abspath(path)))
    db = SQLite.DB(path)
    store = SQLiteStore(abspath(path), db)
    init_schema!(store)
    return store
end

function init_schema!(store::SQLiteStore)
    DBInterface.execute(store.db, """
        CREATE TABLE IF NOT EXISTS metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
    """)
    DBInterface.execute(store.db, """
        CREATE TABLE IF NOT EXISTS packages (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            uuid TEXT NOT NULL,
            owner TEXT NOT NULL,
            repo TEXT NOT NULL,
            subdir TEXT NOT NULL,
            description TEXT NOT NULL,
            topics TEXT NOT NULL,
            license TEXT NOT NULL,
            latest_version TEXT NOT NULL,
            julia_compat TEXT NOT NULL,
            stars INTEGER NOT NULL,
            forks INTEGER NOT NULL,
            open_issues INTEGER NOT NULL,
            watchers INTEGER NOT NULL,
            release_count INTEGER NOT NULL,
            commit_count INTEGER NOT NULL,
            contributor_count INTEGER NOT NULL,
            monthly_downloads INTEGER NOT NULL,
            direct_dependents INTEGER NOT NULL,
            transitive_dependents INTEGER NOT NULL,
            pagerank REAL NOT NULL,
            is_jll INTEGER NOT NULL,
            is_stdlib INTEGER NOT NULL,
            is_archived INTEGER NOT NULL,
            created_at TEXT NOT NULL,
            last_pushed_at TEXT NOT NULL,
            latest_release_date TEXT NOT NULL,
            deps TEXT NOT NULL
        );
    """)
    DBInterface.execute(store.db, "CREATE INDEX IF NOT EXISTS idx_packages_name ON packages(name);")
    DBInterface.execute(store.db, "CREATE INDEX IF NOT EXISTS idx_packages_owner ON packages(owner);")
    DBInterface.execute(store.db, "CREATE INDEX IF NOT EXISTS idx_packages_license ON packages(license);")
    DBInterface.execute(store.db, "CREATE INDEX IF NOT EXISTS idx_packages_jll ON packages(is_jll);")
    return store
end

const _PACKAGE_COLUMNS = """
    id, name, uuid, owner, repo, subdir, description, topics, license,
    latest_version, julia_compat, stars, forks, open_issues, watchers,
    release_count, commit_count, contributor_count, monthly_downloads,
    direct_dependents, transitive_dependents, pagerank, is_jll, is_stdlib,
    is_archived, created_at, last_pushed_at, latest_release_date, deps
"""

function save_items!(
    store::SQLiteStore,
    items::Vector{PackageItem};
    metadata::Dict{String, String} = Dict{String, String}(),
)
    SQLite.transaction(store.db) do
        DBInterface.execute(store.db, "DELETE FROM packages;")
        DBInterface.execute(store.db, "DELETE FROM metadata;")
        stmt = DBInterface.prepare(
            store.db,
            """
            INSERT INTO packages ($(_PACKAGE_COLUMNS)) VALUES (
                ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
            )
            """,
        )
        for item in items
            DBInterface.execute(
                stmt,
                (
                    item.id,
                    item.name,
                    item.uuid,
                    item.owner,
                    item.repo,
                    item.subdir,
                    item.description,
                    join(item.topics, '\n'),
                    item.license,
                    item.latest_version,
                    item.julia_compat,
                    item.stars,
                    item.forks,
                    item.open_issues,
                    item.watchers,
                    item.release_count,
                    item.commit_count,
                    item.contributor_count,
                    item.monthly_downloads,
                    item.direct_dependents,
                    item.transitive_dependents,
                    item.pagerank,
                    item.is_jll ? 1 : 0,
                    item.is_stdlib ? 1 : 0,
                    item.is_archived ? 1 : 0,
                    item.created_at,
                    item.last_pushed_at,
                    item.latest_release_date,
                    join(item.deps, '\n'),
                ),
            )
        end
        meta_stmt = DBInterface.prepare(
            store.db,
            "INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)",
        )
        for (k, v) in metadata
            DBInterface.execute(meta_stmt, (k, v))
        end
    end
    return length(items)
end

_row_to_item(row) = PackageItem(
    Int(row.id),
    String(row.name),
    String(row.uuid),
    String(row.owner),
    String(row.repo),
    String(row.subdir),
    String(row.description),
    isempty(row.topics) ? String[] : split(String(row.topics), '\n'),
    String(row.license),
    String(row.latest_version),
    String(row.julia_compat),
    Int(row.stars),
    Int(row.forks),
    Int(row.open_issues),
    Int(row.watchers),
    Int(row.release_count),
    Int(row.commit_count),
    Int(row.contributor_count),
    Int(row.monthly_downloads),
    Int(row.direct_dependents),
    Int(row.transitive_dependents),
    Float64(row.pagerank),
    Bool(row.is_jll),
    Bool(row.is_stdlib),
    Bool(row.is_archived),
    String(row.created_at),
    String(row.last_pushed_at),
    String(row.latest_release_date),
    isempty(row.deps) ? String[] : split(String(row.deps), '\n'),
)

function load_all_items(store::SQLiteStore)::Vector{PackageItem}
    items = PackageItem[]
    cursor = DBInterface.execute(store.db, "SELECT $(_PACKAGE_COLUMNS) FROM packages ORDER BY id ASC")
    for row in cursor
        push!(items, _row_to_item(row))
    end
    return items
end

function get_item(store::SQLiteStore, id::Int)::Union{PackageItem, Nothing}
    cursor = DBInterface.execute(
        store.db,
        "SELECT $(_PACKAGE_COLUMNS) FROM packages WHERE id = ? LIMIT 1",
        (id,),
    )
    for row in cursor
        return _row_to_item(row)
    end
    return nothing
end

function load_metadata(store::SQLiteStore)::Dict{String, String}
    meta = Dict{String, String}()
    for row in DBInterface.execute(store.db, "SELECT key, value FROM metadata")
        meta[String(row.key)] = String(row.value)
    end
    return meta
end

function db_stats(store::SQLiteStore)::Dict{String, Any}
    total = 0
    for row in DBInterface.execute(store.db, "SELECT COUNT(*) AS cnt FROM packages")
        total = Int(row.cnt)
    end
    by_license = Vector{Pair{String, Int}}()
    for row in DBInterface.execute(
        store.db,
        "SELECT license, COUNT(*) AS cnt FROM packages WHERE license <> '' GROUP BY license ORDER BY cnt DESC",
    )
        push!(by_license, String(row.license) => Int(row.cnt))
    end
    return Dict{String, Any}(
        "total" => total,
        "by_license" => by_license,
        "metadata" => load_metadata(store),
    )
end

Base.close(store::SQLiteStore) = SQLite.close(store.db)
