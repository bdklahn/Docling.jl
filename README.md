# Docling.jl

[![Build Status](https://github.com/bdklahn/Docling.jl/actions/workflows/CI.yml/badge.svg?branch=main)](https://github.com/bdklahn/Docling.jl/actions/workflows/CI.yml?query=branch%3Amain)
[![Aqua](https://raw.githubusercontent.com/JuliaTesting/Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/Aqua.jl)

A thin, Python-free Julia wrapper around [`docling-ffi`](https://github.com/docling-project/docling.rs) (`v2.100.1`), distributed via Julia `LazyArtifacts`.

Converts Office documents (DOCX, XLSX, PPTX, ODF), HTML, Markdown, e-mail, and other declarative formats directly in memory without Python, PyTorch, `pdfium`, or ML model downloads.

## Supported Platforms

Prebuilt `docling-ffi` artifacts are downloaded lazily on first use for:

- Linux `x86_64` and `aarch64` (glibc ≥ 2.38)
- macOS `aarch64` (Apple Silicon, macOS ≥ 13)

## Getting Started

```julia
using Docling

# Check the bundled docling.rs library version and recognized extensions
Docling.version()               # v"2.100.1"
Docling.SUPPORTED_EXTENSIONS    # tuple of recognized extensions (lowercase, leading dot)

# Convert a file to Markdown (default)
md = convert_document("report.docx")

# Convert in-memory bytes (format inferred from filename)
html = codeunits("<h1>Title</h1><p>Hello <b>world</b>.</p>")
md = convert_document(html, "page.html")

# Choose output format (`to` accepts String or Symbol) and pass options
json_str = convert_document(html, "page.html"; to = :json)
txt = convert_document(html, "page.html"; options = (to = "text", strict = false))
raw = convert_document(html, "page.html"; options = "{\"to\":\"text\"}")

# Binary output (e.g. "dclx" zip) via `convert_bytes`
dclx_bytes = convert_bytes(html, "page.html"; to = :dclx)

# Batch-convert a directory in parallel using Julia threads
res = convert_directory(
    "docs/",
    "out/";
    to = :md,
    recursive = true,
    ntasks = Threads.nthreads(),
    skip_hidden = true,
    filter = p -> endswith(p, ".docx"),
)
# Pass `on_error = :warn` to continue past individual file failures (inspect `res.failed`)
```

### Pre-fetching Artifacts

Artifacts download lazily on first call. To pre-fetch during a Docker build or before going offline:

```julia
using Docling
ensure_installed()
```

## Updating Artifacts (Maintainers)

```bash
julia scripts/update_artifacts.jl 2.100.1
```
