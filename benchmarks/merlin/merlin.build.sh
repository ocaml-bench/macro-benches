#!/usr/bin/env bash
set -euo pipefail

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/lib-portable.sh"

BENCH_DIR="${RUNNING_OCAML_BENCH_DIR:-$(cd "$(dirname "$0")" && pwd)}"
OUT="${RUNNING_OCAML_OUTPUT:-${BENCH_DIR}/merlin_bench-${RUNNING_OCAML_RUNTIME_NAME:-runtime}}"
MONOREPO_DIR="$(cd "${BENCH_DIR}/../.." && pwd)"
RUNTIME_TAG="${RUNNING_OCAML_RUNTIME_NAME:-default}"
BUILD_DIR="${MONOREPO_DIR}/_build-${RUNTIME_TAG//[^a-zA-Z0-9._-]/_}"

dune_locked build --root "${MONOREPO_DIR}" --build-dir "${BUILD_DIR}" \
  duniverse/merlin/src/frontend/ocamlmerlin/ocamlmerlin.exe \
  duniverse/merlin/src/frontend/ocamlmerlin/ocamlmerlin_server.exe \
  duniverse/merl-an/bin/main.exe

OCAMLMERLIN_EXE="${BUILD_DIR}/default/duniverse/merlin/src/frontend/ocamlmerlin/ocamlmerlin.exe"

DUNE_BUILD_DIR="${BUILD_DIR}" "${BUILD_DIR}/default/duniverse/merl-an/bin/main.exe" commands \
  --merlin "${OCAMLMERLIN_EXE}" \
  --project "${MONOREPO_DIR}/duniverse/merl-an/lib" \
  --data "${BENCH_DIR}" \
  -y

cat > "${OUT}" << WRAPPER
#!/usr/bin/env bash
set -euo pipefail
export DUNE_BUILD_DIR="${BUILD_DIR}"
"${OCAMLMERLIN_EXE}" "\$@" >/dev/null || [ \$? -eq 255 ]
WRAPPER
chmod +x "${OUT}"
