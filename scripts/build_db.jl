using PackageZukan

engine = build_database()
println("Packages: ", length(engine.items))
println("Described: ", engine.stats["with_description"])
println("Topics: ", engine.stats["topic_count"])
println("Database: ", joinpath(default_data_dir(), "packagezukan.sqlite"))
close(engine)
