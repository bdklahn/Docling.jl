module Docling

using JSON
using LazyArtifacts
using Libdl

export DoclingError, convert_bytes, convert_directory, convert_document, ensure_installed
public version, SUPPORTED_EXTENSIONS

"""
    SUPPORTED_EXTENSIONS::Tuple{Vararg{String}}

File extensions (lowercase, with leading dot) recognized by `docling-ffi`, verified by probing
v2.100.1. Includes Office/iWork/ODF, web & markup, data/e-mail/calendar, plain text, a sample of
source-code extensions (auto-fenced in Markdown output), and `.dclx`.

`.pdf` and raster images (`.png`, `.jpg`, ...) are recognized too, but need the layout ONNX models
(`DOCLING_LAYOUT_ONNX`) unless converting a digital PDF with `options = (text_layer_only = true,)`.
The list is not exhaustive for source-code extensions.
"""
const SUPPORTED_EXTENSIONS = (
    # Office, iWork, OpenDocument
    ".docx", ".doc", ".xlsx", ".xls", ".pptx", ".ppt", ".odt", ".ods", ".odp",
    ".pages", ".numbers", ".key",
    # Web, markup, documents
    ".html", ".htm", ".xhtml", ".xml", ".svg", ".md", ".markdown", ".txt", ".text",
    ".adoc", ".asciidoc", ".tex", ".latex", ".rtf", ".epub", ".ipynb", ".vtt", ".dclx",
    # Data, e-mail, calendar
    ".csv", ".tsv", ".json", ".yaml", ".yml", ".toml", ".ini", ".eml", ".msg", ".ics",
    # Source code (sample)
    ".jl", ".py",
    # PDF & images (need ONNX models, except text-layer-only PDFs)
    ".pdf", ".png", ".jpg", ".jpeg", ".webp", ".tif", ".tiff", ".gif", ".bmp",
)

"""
    DoclingError(message::String)

Exception thrown when `docling-ffi` fails to convert a document.
"""
struct DoclingError <: Exception
    message::String
end

Base.showerror(io::IO, err::DoclingError) = print(io, "DoclingError: ", err.message)

struct _DoclingLib
    path::String
    handle::Ptr{Cvoid}
    fn_version::Ptr{Cvoid}
    fn_convert::Ptr{Cvoid}
    fn_output::Ptr{Cvoid}
    fn_output_len::Ptr{Cvoid}
    fn_error::Ptr{Cvoid}
    fn_free::Ptr{Cvoid}
end

function _lib_filename()::String
    if Sys.isapple() && Sys.ARCH === :aarch64
        return "libdocling_ffi.dylib"
    elseif Sys.islinux() && (Sys.ARCH === :x86_64 || Sys.ARCH === :aarch64)
        return "libdocling_ffi.so"
    end
    error(
        "Unsupported platform $(Sys.KERNEL)-$(Sys.ARCH). " *
        "Prebuilt docling-ffi artifacts are available for Linux (x86_64/aarch64 glibc >= 2.38) " *
        "and macOS (aarch64).",
    )
end

const _LIB = Base.OncePerProcess{_DoclingLib}() do
    libname = _lib_filename()
    dir = artifact"docling_ffi"
    libpath = joinpath(dir, libname)
    isfile(libpath) || error("docling-ffi shared library not found at $libpath")
    handle = try
        Libdl.dlopen(libpath)
    catch err
        hint = Sys.islinux() ?
            " (Linux prebuilt binaries require glibc >= 2.38; check `ldd --version`)" :
            ""
        error("Failed to load docling-ffi library at $libpath$hint: $(sprint(showerror, err))")
    end
    try
        return _DoclingLib(
            libpath,
            handle,
            Libdl.dlsym(handle, :docling_version),
            Libdl.dlsym(handle, :docling_convert),
            Libdl.dlsym(handle, :docling_result_output),
            Libdl.dlsym(handle, :docling_result_output_len),
            Libdl.dlsym(handle, :docling_result_error),
            Libdl.dlsym(handle, :docling_result_free),
        )
    catch
        Libdl.dlclose(handle)
        rethrow()
    end
end

"""
    ensure_installed() -> String

Ensure the `docling_ffi` lazy artifact is downloaded and loadable, returning the
path to the shared library. Useful for pre-fetching in Docker builds or offline setups.
"""
ensure_installed()::String = _LIB().path

"""
    Docling.version() -> VersionNumber

Return the underlying `docling.rs` library version.
"""
function version()::VersionNumber
    lib = _LIB()
    ptr = @ccall $(lib.fn_version)()::Cstring
    return VersionNumber(unsafe_string(ptr))
end

const ToType = Union{Nothing,AbstractString,Symbol}
const OptionsType = Union{Nothing,AbstractString,AbstractDict,NamedTuple}

function _serialize_options(to::ToType, options::OptionsType)::String
    to_str = to === nothing ? nothing : String(to)
    if options isa AbstractString
        to_str === nothing || throw(
            ArgumentError(
                "Cannot specify both `to` and a raw JSON string `options`; " *
                "include `\"to\"` inside `options` instead.",
            ),
        )
        return String(options)
    elseif options === nothing
        return to_str === nothing ? "" : JSON.json((; to = to_str))
    elseif to_str === nothing
        return JSON.json(options)
    else
        merged = Dict{String,Any}(string(k) => v for (k, v) in pairs(options))
        haskey(merged, "to") && throw(
            ArgumentError("Cannot specify both `to` and `options[:to]` / `options[\"to\"]`."),
        )
        merged["to"] = to_str
        return JSON.json(merged)
    end
end

function _output_format(opts_json::String)::String
    isempty(opts_json) && return "md"
    parsed = try
        JSON.parse(opts_json)
    catch
        return "md"
    end
    if parsed isa AbstractDict
        val = get(parsed, "to", "md")
        return val isa AbstractString ? String(val) : "md"
    end
    return "md"
end

_is_dclx_format(opts_json::String)::Bool = _output_format(opts_json) == "dclx"

function _convert_raw(
    bytes::AbstractVector{UInt8},
    filename::AbstractString,
    opts_json::String,
    ::Type{T},
)::T where {T<:Union{String,Vector{UInt8}}}
    lib = _LIB()
    dense = bytes isa DenseVector{UInt8} ? bytes : collect(UInt8, bytes)
    fname = String(filename)
    res = GC.@preserve dense begin
        ptr = isempty(dense) ? Ptr{UInt8}(C_NULL) : pointer(dense)
        @ccall $(lib.fn_convert)(
            ptr::Ptr{UInt8},
            Csize_t(length(dense))::Csize_t,
            fname::Cstring,
            opts_json::Cstring,
        )::Ptr{Cvoid}
    end
    try
        err_ptr = @ccall $(lib.fn_error)(res::Ptr{Cvoid})::Cstring
        if err_ptr != C_NULL
            throw(DoclingError(unsafe_string(err_ptr)))
        end
        out_ptr = @ccall $(lib.fn_output)(res::Ptr{Cvoid})::Ptr{UInt8}
        out_len = Int(@ccall $(lib.fn_output_len)(res::Ptr{Cvoid})::Csize_t)
        if T === String
            return out_len == 0 ? "" : unsafe_string(out_ptr, out_len)
        else
            buf = Vector{UInt8}(undef, out_len)
            if out_len > 0
                GC.@preserve buf unsafe_copyto!(pointer(buf), out_ptr, out_len)
            end
            return buf
        end
    finally
        @ccall $(lib.fn_free)(res::Ptr{Cvoid})::Cvoid
    end
end

"""
    convert_bytes(bytes::AbstractVector{UInt8}, filename::AbstractString; to=nothing, options=nothing) -> Vector{UInt8}
    convert_bytes(path::AbstractString; to=nothing, options=nothing) -> Vector{UInt8}

Convert raw document `bytes` (format inferred from `filename`) or a file at `path`,
returning the converted output as a `Vector{UInt8}`. Supports all output formats,
including binary `"dclx"`.
"""
function convert_bytes(
    bytes::AbstractVector{UInt8},
    filename::AbstractString;
    to::ToType = nothing,
    options::OptionsType = nothing,
)::Vector{UInt8}
    opts_json = _serialize_options(to, options)
    return _convert_raw(bytes, filename, opts_json, Vector{UInt8})
end

function convert_bytes(
    path::AbstractString;
    to::ToType = nothing,
    options::OptionsType = nothing,
)::Vector{UInt8}
    return convert_bytes(read(path), basename(path); to, options)
end

"""
    convert_document(bytes::AbstractVector{UInt8}, filename::AbstractString; to=nothing, options=nothing) -> String
    convert_document(path::AbstractString; to=nothing, options=nothing) -> String

Convert raw document `bytes` (format inferred from `filename`) or a file at `path`,
returning the converted text output as a `String`. Throws `ArgumentError` if `to == "dclx"`
(use [`convert_bytes`](@ref) for binary `"dclx"` output).
"""
function convert_document(
    bytes::AbstractVector{UInt8},
    filename::AbstractString;
    to::ToType = nothing,
    options::OptionsType = nothing,
)::String
    opts_json = _serialize_options(to, options)
    if _is_dclx_format(opts_json)
        throw(ArgumentError("Output format \"dclx\" is binary; use `convert_bytes` instead."))
    end
    return _convert_raw(bytes, filename, opts_json, String)
end

function convert_document(
    path::AbstractString;
    to::ToType = nothing,
    options::OptionsType = nothing,
)::String
    return convert_document(read(path), basename(path); to, options)
end

const _FORMAT_EXTENSIONS = Dict{String,String}(
    "md" => ".md",
    "json" => ".json",
    "html" => ".html",
    "text" => ".txt",
    "latex" => ".tex",
    "dclx" => ".dclx",
    "pandoc" => ".json",
    "typst" => ".typ",
    "vtt" => ".vtt",
)

function _collect_directory_jobs(
    input_dir::AbstractString,
    output_dir::AbstractString,
    ext::String,
    recursive::Bool,
    skip_hidden::Bool,
    filter::Function,
)::Vector{Tuple{String,String}}
    jobs = Tuple{String,String}[]
    seen_out = Set{String}()
    keep_file = (inpath, name) -> (!skip_hidden || !startswith(name, ".")) && isfile(inpath) && filter(inpath)
    if recursive
        for (root, dirs, files) in walkdir(input_dir)
            skip_hidden && filter!(d -> !startswith(d, "."), dirs)
            rel_dir = relpath(root, input_dir)
            for file in files
                inpath = joinpath(root, file)
                keep_file(inpath, file) || continue
                stem = splitext(file)[1]
                outpath = rel_dir == "." ?
                    joinpath(output_dir, stem * ext) :
                    joinpath(output_dir, rel_dir, stem * ext)
                _check_job_paths!(seen_out, inpath, outpath)
                push!(jobs, (inpath, outpath))
            end
        end
    else
        for name in readdir(input_dir)
            inpath = joinpath(input_dir, name)
            keep_file(inpath, name) || continue
            stem = splitext(name)[1]
            outpath = joinpath(output_dir, stem * ext)
            _check_job_paths!(seen_out, inpath, outpath)
            push!(jobs, (inpath, outpath))
        end
    end
    return jobs
end

function _check_job_paths!(seen_out::Set{String}, inpath::String, outpath::String)
    norm_out = normpath(abspath(outpath))
    norm_out == normpath(abspath(inpath)) &&
        throw(ArgumentError("Refusing to overwrite input file in place: $inpath"))
    norm_out in seen_out &&
        throw(ArgumentError("Multiple input files map to the same output path: $outpath"))
    push!(seen_out, norm_out)
    return nothing
end

"""
    convert_directory(input_dir, output_dir; to=nothing, options=nothing, recursive=true, ntasks=Threads.nthreads(), on_error=:throw, skip_hidden=true, filter=Returns(true))

Convert files in `input_dir` in parallel using bounded Julia tasks (`ntasks`) and
write the results to `output_dir`, mirroring the directory structure.

- `skip_hidden`: skip hidden files and directories (names starting with `"."`, default `true`).
- `filter`: predicate applied to each file path (default `Returns(true)`).
- `on_error`: `:throw` (default, cancel remaining work and rethrow first error) or
  `:warn` (log warning and continue, recording failures in `(; converted, failed)`).
"""
function convert_directory(
    input_dir::AbstractString,
    output_dir::AbstractString;
    to::ToType = nothing,
    options::OptionsType = nothing,
    recursive::Bool = true,
    ntasks::Integer = Threads.nthreads(),
    on_error::Symbol = :throw,
    skip_hidden::Bool = true,
    filter::Function = Returns(true),
)::NamedTuple{(:converted, :failed),Tuple{Vector{String},Vector{Pair{String,Exception}}}}
    isdir(input_dir) || throw(ArgumentError("Input directory does not exist: $input_dir"))
    ntasks >= 1 || throw(ArgumentError("ntasks must be >= 1, got $ntasks"))
    on_error in (:throw, :warn) ||
        throw(ArgumentError("on_error must be :throw or :warn, got :$on_error"))

    opts_json = _serialize_options(to, options)
    fmt = _output_format(opts_json)
    ext = get(_FORMAT_EXTENSIONS, fmt, "." * fmt)

    jobs = _collect_directory_jobs(input_dir, output_dir, ext, recursive, skip_hidden, filter)
    converted = String[]
    failed = Pair{String,Exception}[]
    isempty(jobs) && return (; converted, failed)

    ensure_installed()
    for dir in unique(dirname(outpath) for (_, outpath) in jobs)
        mkpath(dir)
    end

    ch = Channel{Tuple{String,String}}(length(jobs))
    for job in jobs
        put!(ch, job)
    end
    close(ch)

    cancelled = Threads.Atomic{Bool}(false)
    first_err = Ref{Union{Nothing,Exception}}(nothing)
    result_lock = ReentrantLock()
    nworkers = min(Int(ntasks), length(jobs))
    workers = map(1:nworkers) do _
        Threads.@spawn for (inpath, outpath) in ch
            cancelled[] && break
            try
                out_bytes = _convert_raw(read(inpath), basename(inpath), opts_json, Vector{UInt8})
                cancelled[] && break
                write(outpath, out_bytes)
                lock(result_lock) do
                    push!(converted, outpath)
                end
            catch err
                ex = err isa Exception ? err : ErrorException(sprint(showerror, err))
                if on_error === :throw
                    Threads.atomic_xchg!(cancelled, true)
                    lock(result_lock) do
                        if first_err[] === nothing
                            first_err[] = ex
                        end
                    end
                    break
                end
                @warn "Failed to convert file" path = inpath exception = (ex, catch_backtrace())
                lock(result_lock) do
                    push!(failed, inpath => ex)
                end
            end
        end
    end
    for w in workers
        wait(w)
    end
    first_err[] !== nothing && throw(first_err[])
    sort!(converted)
    sort!(failed; by = first)
    return (; converted, failed)
end

end
