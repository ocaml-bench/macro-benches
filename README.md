# macro-benches

A suite of real-world OCaml programs used as macro-benchmarks, for comparing multiple OCaml runtimes on real world workloads: compilers, provers, static analysers, etc.

Every dependency is vendored into the repo with [opam-monorepo](https://github.com/tarides/opam-monorepo), so every runtime compiles byte-identical source.

The benchmarks can be used in two ways:

- **Standalone.** Run `make setup` once, then build any single benchmark under any opam switch and run the binary yourself.
- **Orchestrated.** Point a benchmark orchestrator such as [running-ng](https://github.com/ocaml-bench/running-ng) at the repo and let it manage per-runtime switches and drive cross-runtime or GC-parameter sweeps.

## Choosing the benchmarks

macro-benches follows the approach of Java's [DaCapo](https://doi.org/10.1145/1167473.1167488) benchmarks: it measures real OCaml applications, so the results reflect what users experience and expose regressions that smaller micro-benchmarks miss.

The suite should cover the kinds of application the OCaml community builds and depends on, so that a regression shows up the way users would see it. The 21 tools span 13 categories: text processing, text/media, text formatting, web, database, compression, concurrency, compilers, static analysis, SMT solvers, proof assistants, ML/numerics and bioinformatics. A new benchmark should open a category, or exercise a different runtime behaviour within an existing one.

A benchmark is included when it:

- **is a real-world OCaml application**, not a synthetic kernel (those belong in
  [micro-benches](https://github.com/ocaml-bench/micro-benches))
- **adds diversity**: an application category, or a runtime feature, that the suite does not already cover well
- **runs for roughly 5–25 seconds** at its `default` input size, with other input sizes for shorter or longer runs
- **has public source**
- **builds from fixed source**: its dependencies are vendored with opam-monorepo, so every runtime compiles the same code
- **runs locally**, so contributors can reproduce a result on their own machine
- ideally **builds on OxCaml** as well as OCaml

We want new benchmarks in areas that need more coverage: multi-domain parallelism, ephemerons, compaction, and memory-constrained systems such as unikernels. If you know an OCaml application that fits, or want to suggest one, please
[open an issue](https://github.com/ocaml-bench/macro-benches/issues) or a pull request. See [Build-script contract](#build-script-contract) for how a benchmark plugs in.

## The benchmarks

21 active tools. Each tool has an **input-size ladder** of `small`, `default` and
`large` inputs (a few also have `huge`), chosen so that each input size reaches a
different GC/runtime regime. A bare run executes the `default` input size of every
tool; the other input sizes are opt-in (see [Run sweeps](#run-sweeps)).

| Tool | `default` program | What it runs | Category |
|-----------|-------------------|--------------|----------|
| [menhir](docs/benchmarks/menhir.md) | `menhir_ocamly` | Builds the canonical LR(1) automaton for the OCaml grammar (`--canonical --list-errors`) | Text processing |
| [cpdf](docs/benchmarks/cpdf.md) | `cpdf_squeeze_default` | Merges 24 copies of an ~8.7 MB reference PDF and recompresses every object stream | Text/media |
| [alt-ergo](docs/benchmarks/alt-ergo.md) | `alt_ergo_chain_default` | Proves a 7000-step arithmetic congruence chain (native `.why`) | SMT solver |
| [coq](docs/benchmarks/coq.md) | `coqc_tree_default` | Coq kernel reduction of `tree_size (make_tree 20)` over unary `nat` | Proof assistant |
| [ahrefs-devkit](docs/benchmarks/ahrefs-devkit.md) | `devkit_htmlstream_default` | Devkit's `HtmlStream.parse` GC-stress suite at content scale 3 | Web |
| [irmin](docs/benchmarks/irmin.md) | `irmin_mem_rw_default` | 10000 keys written into one flat directory node of an in-memory Irmin store | Database |
| [ocamlformat](docs/benchmarks/ocamlformat.md) | `ocamlformat_rocq_default` | Formats a ~100k-line OCaml source (30x the reference workload) | Text formatting |
| [decompress](docs/benchmarks/decompress.md) | `test_decompress_default` | Pure-OCaml zlib round-trip over a 256 MB payload | Compression |
| [eio](docs/benchmarks/eio.md) | `eio_conc_default` | 9000 producer/consumer fiber pairs, each on its own bounded stream (needs OCaml 5.2+) | Concurrency |
| [sedlex](docs/benchmarks/sedlex.md) | `sedlex_tokenize_default` | Tokenises 6M generated lines, retaining every token | Text processing |
| [yojson](docs/benchmarks/yojson.md) | `ydump_repeat_default` | Parses a generated 771 MB JSON document (6M records) into a tree | Text processing |
| [zarith](docs/benchmarks/zarith.md) | `zarith_pi_default` | Computes 38000 digits of pi with GMP | ML/Numerics |
| [owl](docs/benchmarks/owl.md) | `owl_gc_default` | Gromov-Wasserstein distances over 400x400 matrices via single-threaded OpenBLAS | ML/Numerics |
| [pplacer](docs/benchmarks/pplacer.md) | `pplacer_like_default` | Felsenstein pruning over a 55k-site alignment (GSL off-heap `Bigarray`s) | Bioinformatics |
| [ocamlc-compile-uucp](docs/benchmarks/ocamlc-compile-uucp.md) | `ocamlc_compile_uucp_default` | The runtime's own `ocamlc` compiling 8 replicas of the uucp Unicode library | Compiler |
| [liquidsoap-lang](docs/benchmarks/liquidsoap-lang.md) | `liq_parse_typecheck_default` | Parses and typechecks a generated ~1.8 MB Liquidsoap script | Compiler |
| [liq-video-frames](docs/benchmarks/liq-video-frames.md) | `liq_video_frames_pool_default` | A refcounted pool of 15000 4K YUV420 video frames (reproduces [#14533](https://github.com/ocaml/ocaml/issues/14533)) | Text/media |
| [frama-c](docs/benchmarks/frama-c.md) | `frama_c_eva_sqlite_default` | Frama-C EVA value analysis of the SQLite amalgamation at `-eva-precision 2` (reproduces [#11733](https://github.com/ocaml/ocaml/issues/11733)) | Static analysis |
| [goblint](docs/benchmarks/goblint.md) | `goblint_gen_default` | Goblint octagon (apron) analysis of a 165-variable bit-vector state machine (reproduces [#13733](https://github.com/ocaml/ocaml/issues/13733)) | Static analysis |
| [js_of_ocaml](docs/benchmarks/js_of_ocaml.md) | `jsoo_default` | Compiles a 14 MB bytecode (80 replicas of the JSOO classics) to JavaScript | Compiler |
| [infer](docs/benchmarks/infer.md) | `infer_default` | Infer's multicore (domains) Java analysis of 215 classes of a real bytecode corpus: guava, byte-buddy, lucene, bcprov | Static analysis |

## Quick start

### Prerequisites

opam 2.3+ and a switch with `dune` and `ocamlfind`, plus the system libraries below.

Debian/Ubuntu:

```bash
sudo apt install build-essential autoconf automake m4 pkg-config zip python3-yaml \
                 libgmp-dev libmpfr-dev libevent-dev libcurl4-openssl-dev \
                 zlib1g-dev libopenblas-dev liblapacke-dev \
                 libgsl-dev libsqlite3-dev libyaml-dev
```

FreeBSD (as root):

```sh
pkg install bash git python3 autoconf automake libtool m4 pkgconf gmake gcc zip \
            gmp mpfr openblas lapacke gsl sqlite3 libyaml perl5 \
            curl libev libevent py311-pyyaml
```

You might also need to set (if not set already):

```sh
export C_INCLUDE_PATH=/usr/local/include LIBRARY_PATH=/usr/local/lib
```

Also set `LOCALBASE` if your packages are somewhere other than `/usr/local`. Several
tools need a source patch on FreeBSD; `make setup` applies them all.

macOS (Apple Silicon, Homebrew):

```sh
brew install autoconf automake pkgconf gmp mpfr libevent openblas gsl \
             sqlite libyaml gcc coreutils
python3 -m pip install --break-system-packages pyyaml
```

No exports are needed, the setup scripts add Homebrew's paths. `gcc` is for
goblint (its C frontend rejects Apple clang) and `coreutils` provides `gtimeout`.

`brew install` also upgrades any of these already installed, and the formulae that
depend on them. Set `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1` to skip the
dependents. If the Command Line Tools are older than your macOS, setup will point
the compilers at the right SDK automatically.

### Setup

```bash
cd ~/macro-benches
make setup          # or: bash scripts/setup-monorepo.sh
```

This pulls the vendored packages, applies the source patches, builds the few non-dune dependencies (pplacer, apron, rocq), replaces ppx preprocessing with its expanded source, and test-builds every binary.

Verified with dune **3.24.2**. If you already have a populated `duniverse/` and are moving to dune 3.24+, rerun `make setup`.

### Run one benchmark by hand

Each benchmark has a build script that writes its binary to
`benchmarks/<tool>/<tool>-runtime`:

```bash
bash benchmarks/eio/eio.build.sh
./benchmarks/eio/eio-runtime
```

The build script assumes the compiler you want to measure is already on `PATH` and writes its binary to `$RUNNING_OCAML_OUTPUT` (defaulting to `<tool>-<runtime>` in the benchmark's own directory). See [Build-script contract](#build-script-contract).

Most programs take an input file or an input size. To find out more about a
program, ask the manifest using the program name from the table above. It prints
*name, tool, script, timeout, expected exit, args*:

```bash
python3 scripts/ci-manifest.py list | grep -E '^(eio_conc_.*|jsoo_.*)\b'
```

The custom-`.ml` benchmarks can also be built straight from the dune workspace:

```bash
dune build -- benchmarks/eio/eio_bench.exe
./_build/default/benchmarks/eio/eio_bench.exe
```

### Run sweeps

For cross-runtime or doing GC-parameter sweeps you want an
orchestrator to manage the per-runtime switches. [running-ng](https://github.com/ocaml-bench/running-ng) can be used
in combination with the macro-benchmarks by checking it out and defining `export RUNNING_MACRO_BENCH_DIR=~/macro-benches`.
The set of scripts helps drive the benchmark runs. To know more about how to use running-ng see its own docs.

running-ng selects programs with `RUNNING_TAG`, either by input size or by
**feature** (the runtime mechanism a program exercises). Values can be combined
with commas to select their union.

| input size (`RUNNING_TAG`) | runs |
|---|---|
| *(unset)* / `default_run` | the `default` input size of every tool (21) |
| `small_run` / `large_run` / `huge_run` | that size across every tool (`huge_run` exists only for zarith and owl) |
| `legacy` | the pre-ladder anchors, extra workloads, and frozen repros (30) |
| `all_benches` | everything at once (95) |

| feature (`RUNNING_TAG`) | the mechanism, and which tools exercise it |
|---|---|
| `weak_refs` | `Weak.Make` hash-consing: alt-ergo (theory terms), frama-c (EVA's state maps) |
| `ephemerons` | the ephemeron *data* field (`Ephemeron.K1` with a value), which `weak_refs` does not reach: coq, through rocq's `CEphemeron` on the bytecode VM's global-slot path |
| `effects` | `Effect.perform` and fiber switching: eio |
| `domains` | `Domain.spawn` / `join` / `DLS`: infer |
| `marshal` | `caml_output_value` / `caml_input_value`: ocamlc (writes .cmi/.cmo), jsoo (reads a whole DATA section), coq (both, for .vo), infer (summary blobs, with closures) |
| `compare_hash` | `compare_val` and `caml_hash` (`runtime/compare.c`, `runtime/hash.c`) under Map, Set and Hashtbl: cpdf, menhir, frama-c, goblint, ocamlformat, `devkit_network`, ocamlc |
| `c_side_allocation` | C allocating in the OCaml heap (`Alloc_small`, `caml_alloc_shr`, `caml_modify`): coq's VM, cpdf's flate stubs |
| `custom_blocks` | `caml_alloc_custom[_mem]` and its custom ops, *including* the `finalize` op (for a Bigarray, the runtime's `caml_ba_finalize`, which is what frees the off-heap data): zarith, owl, liq-video-frames, decompress, `devkit_gzip`, pplacer, infer |
| `bigarrays` | `caml_ba_alloc` and Bigarray access, a subset of `custom_blocks`: owl, liq-video-frames, decompress, pplacer, ocamlc |
| `ffi_bulk` | hot C kernels behind a thin OCaml driver: pplacer, zarith, irmin, owl, cpdf, `devkit_gzip`, `alt_ergo_unsat_smt2`, infer |
| `off_heap_accounting` | the `mem` argument of `caml_alloc_custom_mem` against the major-GC pacer: liq-video-frames |
| `lwt` | Lwt bind chains: irmin (coverage of the pattern; its hot path is hashing) |

### Build and run everything locally

The same three phases CI runs, driven off
[`benchmarks/manifest.yml`](benchmarks/manifest.yml) (the program list):

```bash
python3 scripts/ci-manifest.py check             # manifest vs. tree (seconds)
bash scripts/ci-build-all.sh                     # build every program (all steps + legacy)
bash scripts/ci-run-all.sh                       # run the small step of each tool once
ONLY="jsoo_small goblint_gen_small" bash scripts/ci-run-all.sh  # or just a few
```

When adding a benchmark, add it to the manifest in the same commit as its build script since the CI `check` fails if the two disagree.

### Clean

```bash
make clean          # remove build artifacts, keep vendored sources
make clean-all      # remove everything generated (duniverse/, vendor/, _rocq_prefix/, _build*)
make setup          # repopulate; re-vendors by itself when a setup input changed
```

## How it works

1. Dependencies are locked once (`opam monorepo lock`) into
   `macro-benches.opam.locked`.
2. `opam monorepo pull` downloads all of them into `duniverse/`.
3. `setup-monorepo.sh` applies a set of source patches for newer compilers
   (OCaml trunk and OxCaml), known upstream bugs, and platform differences.
   The OxCaml ones (`scripts/setup-oxcaml.sh`) don't change behaviour on stock
   OCaml, so every compiler still builds the same source.
4. The few packages that are not opam/dune (pplacer, apron, rocq) are vendored and built by their own scripts.
5. ppx preprocessing is replaced by its expanded source depending on the OCaml version.
6. `dune build` compiles everything from local source with whichever compiler is on `PATH`, into a per-runtime `_build-<runtime>/` directory so different runtimes do not contaminate each other.

Third-party versions all come from `sources.yml`, pinned to commits. To bump any of the sources, change that file and rerun `make setup`.
Make sure that if the bump changes any expanded file, run
`bash scripts/ppx-expand.sh --update` and commit `scripts/ppx-expand/manifest`. A few files expand differently per OS (listed in `scripts/ppx-expand/per-os`): their lines are updated by running `--update` on each OS.

## Build-script contract

A `benchmarks/<tool>/<tool>.build.sh` is called with the runtime's opam switch
already activated, so its compiler and `dune` are on `PATH`. It reads:

| Variable | Meaning | Fallback when unset |
|---|---|---|
| `RUNNING_OCAML_BENCH_DIR` | the benchmark's own directory (`benchmarks/<tool>/`) | the script's own directory |
| `RUNNING_OCAML_OUTPUT` | where to write the binary (absolute) | `<bench dir>/<tool>-<runtime>` |
| `RUNNING_OCAML_RUNTIME_NAME` | runtime name, e.g. `ocaml-5.5.0` | `runtime` |
| `RUNNING_OCAML_SWITCH` | the active opam switch | unset |
| `RUNNING_OCAML_SWITCH_PREFIX` | that switch's prefix path (optional; honoured if an orchestrator sets it) | resolved from `RUNNING_OCAML_SWITCH`, else the `ocamlc` on `PATH` |

Benchmarks for several runtimes are built in parallel (`.parallel-builds`
indicates that to the orchestrator). So when creating a build script for a new
benchmark, it must be safe to run next to the same script building another
runtime. For instance, call dune as `dune_locked build ...`, generate shared
inputs between `gen_lock "${BENCH_DIR}/.gen.lock"` and `gen_unlock` (only when
stale), and keep any other writes per runtime.

## Layout

```text
benchmarks/<tool>/   build script + input data (and driver .ml for custom benches)
benchmarks/manifest.yml     the program list                (committed)
docs/benchmarks/     one page per benchmark: what it runs and how to read it
scripts/             setup-monorepo.sh and the vendor-*.sh helpers
sources.yml          pinned versions of every third-party source
dune-overlays/       hand-written dune files for non-dune packages
duniverse/           vendored dependency sources          (generated, gitignored)
vendor/              manually vendored non-dune packages   (generated, gitignored)
macro-benches.opam.locked   the lock file                 (committed)
```

## More documentation

- [docs/benchmarks/](docs/benchmarks) has an AI-generated page per tool.
- [CLAUDE.md](CLAUDE.md) has the operational detail beyond the build-script
  contract above: the CI phases, the in-process iteration and ring-size
  mechanics, the vendored-source patch table, the platform notes, the
  feature coverage matrix and known gaps, the backlog, and the gotchas worth knowing (useful info for LLMs).
