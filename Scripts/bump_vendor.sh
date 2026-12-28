#!/usr/bin/env bash
# Download a pinned Mermaid, MindElixir or script-runtime build into Trinote/Resources/vendor.
# Usage:
#   Scripts/bump_vendor.sh mermaid <version>
#   Scripts/bump_vendor.sh mind-elixir <version>
#   Scripts/bump_vendor.sh micropython <npm version>   (e.g. 1.29.0-6)
#   Scripts/bump_vendor.sh wasmoon <version>
#   Scripts/bump_vendor.sh dayjs <version>
#   Scripts/bump_vendor.sh rrule <version>
#   Scripts/bump_vendor.sh force-graph <version>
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
  mind-elixir <ver>   MindElixir.iife.js + MindElixir.css from npm, made a classic script
  micropython <ver>   MicroPython (webassembly port) from npm, made a classic script
  wasmoon <ver>       wasmoon (Lua 5.4) from npm
  dayjs <ver>         dayjs.min.js from npm (api.dayjs in Trilium frontend scripts)
  rrule <ver>         rrule.min.js from npm (calendar events that repeat by an unusual rule)
  force-graph <ver>   force-graph.min.js from npm (note maps)

Examples:
  $(basename "$0") mermaid 11.16.1
  $(basename "$0") mind-elixir 6.0.3
  $(basename "$0") micropython 1.29.0-6
  $(basename "$0") wasmoon 1.16.0
  $(basename "$0") dayjs 1.11.23
  $(basename "$0") rrule 2.8.1
  $(basename "$0") force-graph 1.52.1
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
        esbuild="${ROOT}/Trinote/Resources/canvas-editor-build/node_modules/.bin/esbuild"
        if [[ ! -x "${esbuild}" ]]; then
            echo "error: esbuild not found; run 'npm install' in Trinote/Resources/canvas-editor-build first" >&2
            exit 1
        fi
        tmp="$(mktemp -d)"
        trap 'rm -rf "${tmp}"' EXIT
        npm_package "mind-elixir" "${ver}" "${tmp}"
        # Since version 6 there is only an ES module, and WKWebView runs none on the file:// pages the maps load
        # from. This makes it a classic script that sets window.MindElixir to the module's exports.
        "${esbuild}" "${tmp}/package/dist/MindElixir.js" --bundle --format=iife --global-name=MindElixir --minify \
            --target=es2022 --log-level=warning --outfile="${tmp}/MindElixir.iife.js"
        {
            echo "/* mind-elixir ${ver} (https://github.com/SSShooter/mind-elixir-core)"
            cat "${tmp}/package/LICENSE"
            echo "*/"
            cat "${tmp}/MindElixir.iife.js"
        } > "${VENDOR}/MindElixir.iife.js"
        cp "${tmp}/package/dist/MindElixir.css" "${VENDOR}/MindElixir.css"
        echo "wrote ${VENDOR}/MindElixir.iife.js ($(wc -c < "${VENDOR}/MindElixir.iife.js" | tr -d ' ') bytes) and MindElixir.css"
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
    rrule)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        tmp="$(mktemp -d)"
        trap 'rm -rf "${tmp}"' EXIT
        npm_package "rrule" "${ver}" "${tmp}"
        {
            echo "/* rrule ${ver} (https://github.com/jkbrzt/rrule)"
            cat "${tmp}/package/LICENCE"
            echo "*/"
            grep -v '^//# sourceMappingURL=' "${tmp}/package/dist/es5/rrule.min.js"
        } > "${VENDOR}/rrule.min.js"
        echo "wrote ${VENDOR}/rrule.min.js ($(wc -c < "${VENDOR}/rrule.min.js" | tr -d ' ') bytes)"
        ;;
    force-graph)
        if [[ $# -ne 1 ]]; then
            usage
            exit 1
        fi
        ver="$1"
        tmp="$(mktemp -d)"
        trap 'rm -rf "${tmp}"' EXIT
        npm_package "force-graph" "${ver}" "${tmp}"
        {
            echo "/* force-graph ${ver} (https://github.com/vasturiano/force-graph)"
            cat "${tmp}/package/LICENSE"
            echo "*/"
            grep -v '^//# sourceMappingURL=' "${tmp}/package/dist/force-graph.min.js"
        } > "${VENDOR}/force-graph.min.js"
        echo "wrote ${VENDOR}/force-graph.min.js ($(wc -c < "${VENDOR}/force-graph.min.js" | tr -d ' ') bytes)"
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
