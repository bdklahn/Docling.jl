using Downloads, Pkg, SHA, TOML

function get_artifact(data; version::String)
    filename = "docling-ffi-v$(version)-$(data.target).$(data.ext)"
    url = "https://github.com/docling-project/docling.rs/releases/download/v$(version)/$(filename)"
    return mktempdir() do tmpdir
        archive = joinpath(tmpdir, filename)
        extract_dir = joinpath(tmpdir, "extracted")
        mkpath(extract_dir)
        @info "Downloading $filename"
        Downloads.download(url, archive)
        sha256_hex = bytes2hex(open(SHA.sha256, archive))
        Pkg.PlatformEngines.unpack(archive, extract_dir)
        tree_sha1 = bytes2hex(Pkg.GitTools.tree_hash(extract_dir))
        entry = Dict{String,Any}(
            "git-tree-sha1" => tree_sha1,
            "arch" => data.arch,
            "os" => data.os,
            "lazy" => true,
            "download" => Any[
                Dict("sha256" => sha256_hex, "url" => url),
            ],
        )
        if data.libc !== nothing
            entry["libc"] = data.libc
        end
        return entry
    end
end

function main(; version::String)
    version = lstrip(version, 'v')
    # Note: Pkg.Artifacts only unpacks tarballs (Tar.extract), so Windows (.zip)
    # cannot be unpacked directly from upstream docling.rs releases.
    platforms = [
        (os = "linux", arch = "x86_64", libc = "glibc", target = "x86_64-unknown-linux-gnu", ext = "tar.gz"),
        (os = "linux", arch = "aarch64", libc = "glibc", target = "aarch64-unknown-linux-gnu", ext = "tar.gz"),
        (os = "macos", arch = "aarch64", libc = nothing, target = "aarch64-apple-darwin", ext = "tar.gz"),
    ]
    output = Dict("docling_ffi" => get_artifact.(platforms; version))
    open(joinpath(dirname(@__DIR__), "Artifacts.toml"), "w") do io
        TOML.print(io, output)
    end
    return
end

#   julia scripts/update_artifacts.jl 2.100.1
#
# Update the Artifacts.toml file.
if !isempty(ARGS)
    main(; version = ARGS[1])
end
