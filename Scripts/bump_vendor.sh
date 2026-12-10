#!/usr/bin/env bash
# Download a pinned Mermaid, MindElixir or script-runtime build into Trinote/Resources/vendor.
# Usage:
#   Scripts/bump_vendor.sh mermaid <version>
#   Scripts/bump_vendor.sh mind-elixir <version>
#   Scripts/bump_vendor.sh micropython <npm version>   (e.g. 1.29.0-6)
#   Scripts/bump_vendor.sh wasmoon <version>
#   Scripts/bump_vendor.sh dayjs <version>
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="${ROOT}/Trinote/Resources/vendor"
# Runtimes for the Run button on code notes (script-runner.html).
RUNTIMES="${VENDOR}/script-runtimes"

usage() {
    cat <<EOF
Usage: $(basename "$0") <subcommand> <version>

Subcommands:
  mermaid <ver>       curl mermaid.min.js from jsDelivr
  mind-elixir <ver>   curl MindElixir.iife.js + MindElixir.css from jsDelivr
  micropython <ver>   MicroPython (webassembly port) from npm, made a classic script
  wasmoon <ver>       wasmoon (Lua 5.4) from npm
  dayjs <ver>         dayjs.min.js from npm (api.dayjs in Trilium frontend scripts)

Examples:
  $(basename "$0") mermaid 11.16.1
  $(basename "$0") mind-elixir 5.15.1
  $(basename "$0") micropython 1.29.0-6
  $(basename "$0") wasmoon 1.16.0
  $(basename "$0") dayjs 1.11.23
EOF
}

download() {
    local url="$1"
    local dest="$2"
    echo "GET ${url}"
    curl -sSfL \
        -A "Trinote-bump-vendor/1.0" \
        -o "${dest}" \
        "${url}"
    if [[ ! -s "${dest}" ]]; then
        echo "error: empty download: ${dest}" >&2
        exit 1
    fi
    local bytes
    bytes="$(wc -c < "${dest}" | tr -d ' ')"
    echo "wrote ${dest} (${bytes} bytes)"
}

# Downloads an npm package tarball and unpacks it into <dir>/package.
npm_package() {
    local name="$1"
    local ver="$2"
    local dir="$3"
    local base="${name##*/}"
    download "https://registry.npmjs.org/${name}/-/${base}-${ver}.tgz" "${dir}/package.tgz"
    tar -xzf "${dir}/package.tgz" -C "${dir}"
}

# MicroPython's npm build is an ES module, and WKWebView runs no module workers on the file:// page the runner
# loads from. This makes it a classic script: the two exports become globals, `import.meta.url` becomes the
# worker's own address, and the whole file runs inside an async function (it has top-level awaits), whose
# promise is `__trinoteMicroPythonReady`.
convert_micropython() {
    local src="$1"
    local dest="$2"
    local ver="$3"
    local body="${dest}.body"
    perl -0pe '
        s/\Qexport default _createMicroPythonModule;\E/globalThis._createMicroPythonModule=_createMicroPythonModule;/ or die "convert_micropython: default export not found\n";
        s/\Qexport async function loadMicroPython(\E/async function loadMicroPython(/ or die "convert_micropython: loadMicroPython export not found\n";
        s/\Qimport.meta.url\E/(globalThis.location?globalThis.location.href:"")/g;
    ' "${src}" > "${body}"
    {
        echo "// MicroPython ${ver} (webassembly port, npm @micropython/micropython-webassembly-pyscript)."
        echo "// Made a classic script by Scripts/bump_vendor.sh micropython; don't edit by hand."
        echo "globalThis.__trinoteMicroPythonReady = (async () => {"
        cat "${body}"
        echo
        echo "globalThis.loadMicroPython = loadMicroPython;"
        echo "})();"
    } > "${dest}"
    rm -f "${body}"
    if command -v node > /dev/null; then
        node --check "${dest}"
    fi
    echo "wrote ${dest} ($(wc -c < "${dest}" | tr -d ' ') bytes)"
}

if [[ $# -lt 1 ]]; then
    usage
    exit 1
fi

cmd="$1"
shift

case "${cmd}" in
    mermaid)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        download \
            "https://cdn.jsdelivr.net/npm/mermaid@${ver}/dist/mermaid.min.js" \
            "${VENDOR}/mermaid.min.js"
        ;;
    mind-elixir)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        download \
            "https://cdn.jsdelivr.net/npm/mind-elixir@${ver}/dist/MindElixir.iife.js" \
            "${VENDOR}/MindElixir.iife.js"
        download \
            "https://cdn.jsdelivr.net/npm/mind-elixir@${ver}/dist/MindElixir.css" \
            "${VENDOR}/MindElixir.css"
        ;;
    micropython)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        tmp="$(mktemp -d)"
        trap 'rm -rf "${tmp}"' EXIT
        npm_package "@micropython/micropython-webassembly-pyscript" "${ver}" "${tmp}"
        mkdir -p "${RUNTIMES}"
        # The plain build: the ulab (numpy-like) and settrace builds are larger and unused.
        cp "${tmp}/package/micropython.wasm" "${RUNTIMES}/micropython.wasm"
        convert_micropython "${tmp}/package/micropython.mjs" "${RUNTIMES}/micropython.js" "${ver}"
        # The npm package has no license file; MicroPython's own, from the release it was built from.
        download \
            "https://raw.githubusercontent.com/micropython/micropython/v${ver%%-*}/LICENSE" \
            "${RUNTIMES}/LICENSE-micropython.txt"
        ;;
    wasmoon)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        tmp="$(mktemp -d)"
        trap 'rm -rf "${tmp}"' EXIT
        npm_package "wasmoon" "${ver}" "${tmp}"
        mkdir -p "${RUNTIMES}"
        cp "${tmp}/package/dist/index.js" "${RUNTIMES}/wasmoon.js"
        cp "${tmp}/package/dist/glue.wasm" "${RUNTIMES}/wasmoon.wasm"
        # wasmoon has no release tags; its license from main, and Lua's from the lua.h it builds with.
        download \
            "https://raw.githubusercontent.com/ceifa/wasmoon/main/LICENSE" \
            "${RUNTIMES}/LICENSE-wasmoon.txt"
        lua_sha="$(gh api repos/ceifa/wasmoon/contents/lua --jq .sha)"
        gh api "repos/lua/lua/contents/lua.h?ref=${lua_sha}" --jq .content | base64 -d \
            | awk '/^\* Copyright \(C\)/ { p = 1 } p && /^\*{20,}\/$/ { exit } p { sub(/^\* ?/, ""); print }' \
            > "${RUNTIMES}/LICENSE-lua.txt"
        if [[ ! -s "${RUNTIMES}/LICENSE-lua.txt" ]]; then
            echo "error: Lua license not found in lua.h" >&2
            exit 1
        fi
        echo "wrote ${RUNTIMES}/LICENSE-lua.txt (Lua at ${lua_sha})"
        ;;
    dayjs)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        tmp="$(mktemp -d)"
        trap 'rm -rf "${tmp}"' EXIT
        npm_package "dayjs" "${ver}" "${tmp}"
        mkdir -p "${RUNTIMES}"
        cp "${tmp}/package/dayjs.min.js" "${RUNTIMES}/dayjs.min.js"
        cp "${tmp}/package/LICENSE" "${RUNTIMES}/LICENSE-dayjs.txt"
        ;;
    -h|--help|help)
        usage
        ;;
    *)
        echo "error: unknown subcommand '${cmd}'" >&2
        usage
        exit 1
        ;;
esac
