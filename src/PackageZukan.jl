module PackageZukan

include("types.jl")
include("registry.jl")
include("metadata.jl")
include("vectorizer.jl")
include("query.jl")
include("store.jl")
include("search.jl")
include("recommend.jl")
include("server.jl")

export PackageItem,
       SearchResult,
       ParsedQuery,
       RegistryPackage,
       SnapshotRecord,
       AbstractVectorizer,
       AbstractPackageStore,
       AbstractSearchEngine,
       SQLiteStore,
       TfidfView,
       PackageIndex,
       PackageSearchEngine,
       default_data_dir,
       collect_registry_packages,
       default_registry_package,
       ensure_snapshot,
       load_snapshot_metadata,
       extract_text_features,
       extract_package_text_features,
       extract_package_topic_features,
       extract_package_description_features,
       extract_query_text_features,
       extract_query_topic_features,
       extract_query_description_features,
       fit_package_index,
       parse_query,
       parse_package_names,
       save_items!,
       load_all_items,
       get_item,
       db_stats,
       build_engine,
       build_database,
       load_engine,
       search,
       browse,
       similar_packages,
       together_packages,
       recommend_from_stack,
       dependencies_of,
       dependents_of,
       get_package,
       serve

end # module PackageZukan
