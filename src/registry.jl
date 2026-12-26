"""
Read the Julia General registry through Pkg's registry API.

The registry is the source of truth for package names, UUIDs, repositories,
the latest registered version, dependencies and Julia compatibility. It works
whether Pkg has an unpacked registry directory or a compressed tarball.
"""

using Pkg

const JULIA_UUID = Base.UUID("1222c4b2-2114-5bfd-aeef-88e4692bbb3e")

function _normalize_repo(repo::Union{Nothing, AbstractString})::String
    isnothing(repo) && return ""
    s = strip(String(repo))
    isempty(s) && return ""
    s = replace(s, r"\.git$"i => "")
    s = replace(s, r"/+$" => "")
    if startswith(s, "git@github.com:")
        s = "https://github.com/" * replace(s, "git@github.com:" => "")
    elseif startswith(s, "git://github.com/")
        s = "https://github.com/" * replace(s, "git://github.com/" => "")
    end
    return s
end

function _owner_from_repo(repo::AbstractString)::String
    m = match(r"^https?://(?:www\.)?github\.com/([^/]+)", repo)
    isnothing(m) || return String(m.captures[1])
    m = match(r"^https?://gitlab\.com/([^/]+)", repo)
    isnothing(m) || return String(m.captures[1])
    m = match(r"^https?://bitbucket\.org/([^/]+)", repo)
    isnothing(m) || return String(m.captures[1])
    return ""
end

function _stdlib_names()
    try
        return Dict{String, String}(
            string(uuid) => String(name) for (uuid, (name, _)) in Pkg.Types.stdlibs()
        )
    catch
        return Dict{String, String}()
    end
end

function _stdlib_name_set()
    return Set(values(_stdlib_names()))
end

"""
    collect_registry_packages(; registry_name="General") -> Vector{RegistryPackage}

Reads every package from the requested reachable registry. The latest
non-yanked version is selected, and its dependency UUIDs are resolved to
package or stdlib names.
"""
function collect_registry_packages(; registry_name::AbstractString = "General")::Vector{RegistryPackage}
    registries = Pkg.Registry.reachable_registries()
    isempty(registries) && error(
        "No package registry is available. Run `using Pkg; Pkg.Registry.add(\"General\")` first."
    )

    registry = findfirst(r -> r.name == registry_name, registries)
    reg = isnothing(registry) ? first(registries) : registries[registry]
    stdlib_names = _stdlib_names()
    stdlib_set = _stdlib_name_set()

    packages = RegistryPackage[]
    sizehint!(packages, length(reg.pkgs))

    for (uuid, entry) in reg.pkgs
        info = try
            # Older Pkg versions store the registry on the entry itself.
            if applicable(Pkg.Registry.registry_info, reg, entry)
                Pkg.Registry.registry_info(reg, entry)
            else
                Pkg.Registry.registry_info(entry)
            end
        catch
            continue
        end

        versions = sort!(collect(keys(info.version_info)))
        isempty(versions) && continue

        latest = versions[end]
        for v in Iterators.reverse(versions)
            yanked = info.version_info[v].yanked
            if yanked === false || yanked === nothing
                latest = v
                break
            end
        end

        dep_names = Set{String}()
        for (range, uuids) in info.deps
            latest in range || continue
            # Older registries map names to UUIDs instead of storing a set.
            for duuid in (uuids isa AbstractDict ? values(uuids) : uuids)
                duuid == JULIA_UUID && continue
                other = get(reg.pkgs, duuid, nothing)
                if !isnothing(other)
                    push!(dep_names, other.name)
                elseif haskey(stdlib_names, string(duuid))
                    push!(dep_names, stdlib_names[string(duuid)])
                end
            end
        end

        julia_compat = ""
        for (range, compat) in info.compat
            latest in range || continue
            key = keytype(compat) === String ? "julia" : JULIA_UUID
            if haskey(compat, key)
                julia_compat = string(compat[key])
                break
            end
        end

        name = String(entry.name)
        repo = _normalize_repo(info.repo)
        subdir = isnothing(info.subdir) ? "" : String(info.subdir)
        is_stdlib = haskey(stdlib_names, string(uuid)) || name in stdlib_set

        push!(
            packages,
            RegistryPackage(
                name,
                string(entry.uuid),
                repo,
                subdir,
                string(latest),
                julia_compat,
                sort!(collect(dep_names)),
                endswith(name, "_jll"),
                is_stdlib,
            ),
        )
    end

    sort!(packages; by = p -> lowercase(p.name))
    return packages
end

"""
    default_registry_package(name_or_uuid)

Convenience helper used by tests and the API to find one package in the
current registry.
"""
function default_registry_package(name_or_uuid::AbstractString)::Union{RegistryPackage, Nothing}
    for p in collect_registry_packages()
        if p.name == name_or_uuid || p.uuid == name_or_uuid
            return p
        end
    end
    return nothing
end
