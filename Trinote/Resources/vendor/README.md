# Vendored web assets

These files are bundled inside the iOS app and loaded from `editor.html`,
`mermaid-viewer.html`, `mermaid-editor.html`, `mindmap-*.html`,
`geomap-*.html`, etc.

The directory is added to the Xcode target as a **folder reference**
(`type: folder` in `project.yml`), so the relative paths used inside the
HTML files (`vendor/<file>`) work both in the simulator and on device.

## `mermaid.min.js`

Tracks the version of Mermaid that the latest tested Trilium release ships,
so notes that adopt new diagram types (Venn, Ishikawa, Tree View, Wardley
Maps, etc. introduced in Mermaid 11.x) render the same way as in the
desktop / web client.

| Trilium release | Mermaid version | Source URL |
|-----------------|-----------------|------------|
| v0.109.0        | 12.4.1          | `https://cdn.jsdelivr.net/npm/mermaid@12.4.1/dist/mermaid.min.js` |
| v0.107.0        | 12.3.0          | `https://cdn.jsdelivr.net/npm/mermaid@12.3.0/dist/mermaid.min.js` |
| v0.106.0        | 12.0.0          | `https://cdn.jsdelivr.net/npm/mermaid@12.0.0/dist/mermaid.min.js` |
| v0.105.0        | 11.16.1         | `https://cdn.jsdelivr.net/npm/mermaid@11.16.1/dist/mermaid.min.js` |
| v0.103.0        | 11.15.0         | `https://cdn.jsdelivr.net/npm/mermaid@11.15.0/dist/mermaid.min.js` |
| v0.102.x        | 10.9.3          | `https://cdn.jsdelivr.net/npm/mermaid@10.9.3/dist/mermaid.min.js` |

To upgrade:

```bash
Scripts/bump_vendor.sh mermaid <VERSION>
```

The bundle declares `globalThis.mermaid = …` at the end, which is what
the HTML files consume via `window.mermaid.initialize`, `.run`, `.render`.

Mermaid 12 bundles ELK and makes it the default layout, with a new `neo`
default look. Every `mermaid.initialize` call (`mermaid-viewer.html`,
`mermaid-editor.html`, `editor.html`, `HTMLNoteView.swift`) pins
`layout: 'dagre'` and `look: 'classic'`, as Trilium v0.106 does, so stored
diagrams keep their layout; a diagram's front matter can still ask for
`layout: elk`. Mermaid 12 targets Safari 17.4+, which is why the app's
deployment target is iOS 17.4.

## `MindElixir.iife.js` / `MindElixir.css`

The Mind Elixir library that draws mind-map notes (`mindmap-editor.html`, `mindmap-viewer.html`), in the version the
latest tested Trilium release uses. The script and the CSS must be bumped together.

| Trilium release | Mind Elixir version |
|-----------------|---------------------|
| v0.109.0        | 6.0.3               |
| v0.105.0        | 5.15.1              |
| v0.103.x        | 5.10.0              |

```bash
Scripts/bump_vendor.sh mind-elixir <VERSION>   # needs canvas-editor-build's esbuild (npm install there)
```

Version 6 is published as ES modules only, which WKWebView doesn't run on `file://` pages, so the script bundles the
npm package into one classic script. It sets `MindElixir` with the constructor as `MindElixir.default`.

After an upgrade, check: a map with icons, tags, links, a remark, a picture, an arrow and a summary in light and dark
mode; a long press on a node, an arrow and a summary; a double tap to rename; undo; and what is saved
(`MindMapPageTests` covers most of it).

## `mindmap-common.js` / `mindmap-common.css` / `mindmap-gestures.js`

What the mind-map editor and reader share (`window.trinoteMindMap`): reading and writing the note's JSON without losing
what Mind Elixir doesn't know, only harmless HTML in nodes, the light and dark theme (the stored one isn't used, as in
Trilium), icons of the app's icon packs, links that open in the app, and undo for remarks. `MindMapPageHost.swift` is
the app's side. `mindmap-gestures.js` zooms and moves the map from the second finger until the last one is gone, in place
of the library's own pinch, and loads pictures stored in Trilium (`api/attachments|images/{id}/…`) through
`trinote-img://` without changing the saved JSON.

## `mindmap-node-menu.js` / `mindmap-node-menu.css`

The panel for the selected node in `mindmap-editor.html`: size, colors, icons, picture, link to a page or a note, tags
and a remark, stored in the same fields as Trilium v0.109's panel (`installMindMapNodeMenu(mind, changed)`, after
`trinoteMindMap.create`).

## `leaflet.js` / `leaflet.css` (removed)

Replaced by MapLibre GL for geo-map notes (see below).

## `maplibre-gl.js` / `maplibre-gl.css`

MapLibre GL **6.16.0** for geo-map editor/viewer (`geomap-*.html`). Matches Trilium v0.107.

MapLibre 6 ships as ES modules only, and WKWebView runs neither module scripts nor module workers on the
`file://` pages the maps load from. `Scripts/build_maplibre.sh` therefore rebuilds the release into one classic
script: it sets `window.maplibregl` as the 5.x UMD build did, and starts MapLibre's worker from a blob URL
(the `#.cjs` fragment makes MapLibre start it as a classic worker). To upgrade:

```bash
Scripts/build_maplibre.sh <VERSION>   # needs node and canvas-editor-build's esbuild (npm install there)
```

After an upgrade, check a geo map with both styles (OpenStreetMap raster and VersaTiles vector, whose
style JSON still uses legacy filters), pins, GPX tracks, shapes, and the 3D view.

## `geomap-core.js` / `geomap-marker-images.js` / `gpx.js`

Shared MapLibre map engine, rasterized marker pins (colour + Boxicons glyph), and GPX parsing for `geomap-editor.html` / `geomap-viewer.html`.

## `geomap-styles/`

VersaTiles Colorful vector style JSON (`versatiles-colorful.json`), copied from Trilium v0.105. Tile URLs point at `https://tiles.versatiles.org/`.

## `katex/`

Vendored KaTeX **0.19.1** (`katex.min.js`, `katex.min.css`, `fonts/`) for
inline math in HTML and mermaid notes. Matches Trilium v0.107.

```bash
curl -sSfL -o /tmp/katex.tgz https://registry.npmjs.org/katex/-/katex-0.19.1.tgz
tar xzf /tmp/katex.tgz -C /tmp
cp /tmp/package/dist/katex.min.{js,css} Trinote/Resources/vendor/katex/
cp /tmp/package/dist/fonts/* Trinote/Resources/vendor/katex/fonts/
```

KaTeX 0.18 prefixes its internal CSS classes; Trinote only styles `.katex`
and `.katex-display`, which keep their names.

## `rrule.min.js`

rrule 2.8.1 (BSD, license at the top of the file), the version Trilium v0.109 uses. `RecurrenceRuleEngine` runs it in
JavaScriptCore for calendar events whose rule Trinote doesn't read itself, such as the last Friday of a month.

```bash
Scripts/bump_vendor.sh rrule <VERSION>
```

## `force-graph.min.js`

force-graph 1.52.1 (MIT, license at the top of the file), the version Trilium v0.109 uses. `note-map.html` lays out and draws
note maps with it.

```bash
Scripts/bump_vendor.sh force-graph <VERSION>
```

## `script-runtimes/`

Interpreters for the Run button on code notes. `script-runner.html` runs each script in a fresh Web Worker, so
Stop can end any script, an endless loop included. About 1 MB in all.

| File | What | Version |
|------|------|---------|
| `micropython.js` + `micropython.wasm` | Python (`text/x-python`): MicroPython's webassembly port, plain build (no ulab or settrace) | npm `@micropython/micropython-webassembly-pyscript` 1.29.0-6 |
| `wasmoon.js` + `wasmoon.wasm` | Lua 5.4.5 (`text/x-lua`) | npm `wasmoon` 1.16.0 |
| `dayjs.min.js` | `api.dayjs` in Trilium frontend scripts | npm `dayjs` 1.11.23 |
| `LICENSE-*.txt` | MIT licenses of MicroPython, wasmoon, Lua and dayjs | |

JavaScript needs no file: it runs in the worker itself.

MicroPython ships as an ES module, and WKWebView runs no module workers on `file://` pages (see MapLibre above).
`bump_vendor.sh micropython` therefore rewrites it into a classic script: the exports become globals, and the
file runs inside an async function whose promise is `globalThis.__trinoteMicroPythonReady`. Swift hands the
`.js` and `.wasm` files to the runner page (`ScriptRunner`), which builds the worker from them; the worker never
fetches a `file://` address.

To upgrade:

```bash
Scripts/bump_vendor.sh micropython <NPM VERSION>   # e.g. 1.29.0-6; checks the result with node --check
Scripts/bump_vendor.sh wasmoon <VERSION>           # also writes Lua's license from the lua.h wasmoon builds
Scripts/bump_vendor.sh dayjs <VERSION>
```

After an upgrade, run `ScriptRunnerTests` (they run Python, Lua and JavaScript in a real web view).

## `code-view.js`, `code-themes.json`

Colours code with CodeMirror's grammars and the themes Trilium offers, and draws
the code blocks of the reading view. Built from `../code-view-build`:

```sh
cd Trinote/Resources/code-view-build && npm install && npm run build
```

The library versions in its `package.json` are the ones Trilium uses. After an
upgrade, run `CodeBlockReadingTests` and `CodeSyntaxHighlighterTests`.

## `images/`

Static images used by HTML viewers (placeholders, fallbacks).

## Device QA (mermaid + mind map)

After bumping Mermaid or MindElixir, verify on a physical device against a
Trilium v0.105 server. Spreadsheet / geo-map QA lives in those vendors' own
READMEs.

### Mermaid

- Light/dark appearance toggle still re-themes the diagram
- Wide diagrams (Gantt, sequence) scroll horizontally instead of squashing
- Beta types (venn, ishikawa, wardley, radar) render
- Include-note cards still pre-render via `MermaidRenderer`
- Starter templates in the mermaid editor still compile

### Mind map

- Create a map on iOS → open on Trilium desktop v0.105; color, font, icon,
  image, and memo survive the round-trip
- A desktop-uploaded node photo (`api/attachments/…`) renders on iOS; saving
  on iOS keeps the original URL (MindElixir `imageProxy` + `trinote-img://`)
- A desktop-edited styled node renders on iOS
- Tapping a node opens the style panel; X closes it; canvas tap dismisses it
- Holding a node opens its menu; moving on with the finger down closes the menu
  and drags the node, and dropping it opens nothing
- Two fingers via `mindmap-gestures.js`: zoom and move at once, put the second
  finger down while moving, lift one after zooming and go on moving; none of it
  may make the map jump
- Context menu, arrow-link removal, and the save chip still work
