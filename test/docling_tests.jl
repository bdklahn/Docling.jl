@testitem "Code quality (Aqua.jl)" begin
    using Aqua, Docling
    Aqua.test_all(Docling; deps_compat = (check_extras = false,))
end

@testitem "Code linting (JET.jl)" begin
    using JET, Docling
    JET.test_package(Docling; target_modules = (Docling,))
end

@testitem "Artifact & version" begin
    using Docling, Test
    libpath = ensure_installed()
    @test isfile(libpath)
    @test Docling.version() == v"2.100.1"
end

@testitem "SUPPORTED_EXTENSIONS" begin
    using Docling, Test
    exts = Docling.SUPPORTED_EXTENSIONS
    @test allunique(exts)
    @test all(e -> startswith(e, ".") && e == lowercase(e), exts)
    @test ".docx" in exts && ".html" in exts
    @test !(".mbox" in exts)
    # Every listed non-binary extension must be recognized by docling-ffi
    for ext in (".html", ".md", ".txt", ".csv", ".json")
        @test ext in exts
        @test convert_document(codeunits("hello"), "x" * ext) isa String
    end
    @test_throws DoclingError convert_document(codeunits("x"), "x.mbox")
end

@testitem "HTML & Markdown conversions" begin
    using Docling, Test
    html = codeunits("<html><body><h1>Title</h1><p>Hello <b>world</b>.</p></body></html>")
    md = convert_document(html, "page.html")
    @test occursin("Title", md)
    @test occursin("Hello", md)
    @test occursin("world", md)

    json_str = convert_document(html, "page.html"; to = :json)
    @test startswith(strip(json_str), "{")

    # NamedTuple, Dict, and raw JSON string options
    from_nt = convert_document(html, "page.html"; options = (to = "text",))
    from_dict = convert_document(html, "page.html"; options = Dict("to" => "text"))
    from_raw = convert_document(html, "page.html"; options = "{\"to\":\"text\"}")
    @test from_nt == from_dict == from_raw
    @test occursin("Hello", from_nt)

    # Non-contiguous byte view
    interleaved = UInt8[]
    for b in html
        push!(interleaved, 0x00, b)
    end
    strided = @view interleaved[2:2:end]
    @test convert_document(strided, "page.html") == md

    # File convenience method
    mktempdir() do dir
        p = joinpath(dir, "sample.md")
        write(p, "# Heading\n\nBody text.\n")
        out = convert_document(p; to = "html")
        @test occursin("<h1>", lowercase(out)) || occursin("Heading", out)
    end
end

@testitem "Binary dclx & error handling" begin
    using Docling, Test
    md = codeunits("# Hello\n\nWorld\n")

    @test_throws ArgumentError convert_document(md, "doc.md"; to = "dclx")
    @test_throws ArgumentError convert_document(md, "doc.md"; to = :dclx)
    @test_throws ArgumentError convert_document(md, "doc.md"; options = (to = "dclx",))
    @test_throws ArgumentError convert_document(md, "doc.md"; to = "md", options = "{\"to\":\"md\"}")
    @test_throws ArgumentError convert_document(md, "doc.md"; to = "md", options = (to = "html",))

    dclx = convert_bytes(md, "doc.md"; to = "dclx")
    @test dclx isa Vector{UInt8}
    @test length(dclx) >= 4
    @test dclx[1:2] == UInt8['P', 'K'] # ZIP magic bytes

    @test_throws DoclingError convert_document(md, "doc.md"; options = (unknown_option_xyz = true,))
    @test_throws DoclingError convert_document(UInt8[], "unknown.xyz_unsupported")
end

@testitem "Directory batch conversion" begin
    using Docling, Test

    mktempdir() do root
        in_dir = joinpath(root, "in")
        sub_dir = joinpath(in_dir, "nested")
        mkpath(sub_dir)
        write(joinpath(in_dir, "a.html"), "<html><body><h1>A</h1></body></html>")
        write(joinpath(sub_dir, "b.md"), "# B\n\nText\n")

        # Hidden files & directories skipped by default
        write(joinpath(in_dir, ".DS_Store"), "junk")
        mkpath(joinpath(in_dir, ".git"))
        write(joinpath(in_dir, ".git", "config"), "junk")

        # Recursive (default) -> Markdown
        out_rec = joinpath(root, "out_rec")
        res = convert_directory(in_dir, out_rec; ntasks = 2)
        @test isempty(res.failed)
        @test length(res.converted) == 2
        @test isfile(joinpath(out_rec, "a.md"))
        @test isfile(joinpath(out_rec, "nested", "b.md"))
        @test !isfile(joinpath(out_rec, ".DS_Store.md"))
        @test !isdir(joinpath(out_rec, ".git"))
        @test occursin("A", read(joinpath(out_rec, "a.md"), String))

        # File-only filter still recurses into subdirectories
        out_filtered = joinpath(root, "out_filtered")
        res_filtered = convert_directory(in_dir, out_filtered; filter = p -> endswith(p, ".md"))
        @test res_filtered.converted == [joinpath(out_filtered, "nested", "b.md")]
        @test !isfile(joinpath(out_filtered, "a.md"))

        # Non-recursive -> JSON
        out_flat = joinpath(root, "out_flat")
        res_flat = convert_directory(in_dir, out_flat; to = :json, recursive = false, ntasks = 1)
        @test length(res_flat.converted) == 1
        @test isfile(joinpath(out_flat, "a.json"))
        @test !isdir(joinpath(out_flat, "nested"))

        # Binary dclx output
        out_dclx = joinpath(root, "out_dclx")
        convert_directory(in_dir, out_dclx; to = :dclx, recursive = false)
        dclx_bytes = read(joinpath(out_dclx, "a.dclx"))
        @test dclx_bytes[1:2] == UInt8['P', 'K']

        # In-place overwrite and output filename collision guards
        @test_throws ArgumentError convert_directory(sub_dir, sub_dir)
        write(joinpath(in_dir, "a.md"), "# Duplicate stem")
        @test_throws ArgumentError convert_directory(in_dir, joinpath(root, "out_dup"); recursive = false)
        rm(joinpath(in_dir, "a.md"))

        # Error handling: :throw (unwrapped DoclingError) vs :warn
        write(joinpath(in_dir, "bad.xyz_unsupported"), "junk")
        @test_throws DoclingError convert_directory(in_dir, joinpath(root, "out_err"); recursive = false)

        out_warn = joinpath(root, "out_warn")
        res_warn = @test_logs (:warn, r"Failed to convert file") convert_directory(
            in_dir,
            out_warn;
            recursive = false,
            on_error = :warn,
        )
        @test length(res_warn.converted) == 1
        @test length(res_warn.failed) == 1
        @test res_warn.failed[1].first == joinpath(in_dir, "bad.xyz_unsupported")
    end

    mktempdir() do d
        @test_throws ArgumentError convert_directory("/nonexistent_docling_dir_xyz", d)
        @test_throws ArgumentError convert_directory(d, d; ntasks = 0)
        @test_throws ArgumentError convert_directory(d, d; on_error = :ignore)
    end
end
