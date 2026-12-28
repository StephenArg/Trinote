import * as esbuild from "esbuild";
import { writeFileSync } from "fs";
import { dirname, resolve } from "path";
import { fileURLToPath } from "url";
import { readThemes } from "./themes-source.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const outfile = resolve(here, "..", "vendor", "code-view.js");
const themes = await readThemes();
// The settings list the themes without running the script.
const listed = themes.map(({ id, name, variant, background, foreground }) => ({ id, name, variant, background, foreground }));
writeFileSync(resolve(here, "..", "vendor", "code-themes.json"), `${JSON.stringify(listed, null, 1)}\n`);

const result = await esbuild.build({
    entryPoints: [resolve(here, "code-view.js")],
    bundle: true,
    minify: true,
    format: "iife",
    target: ["safari18"],
    legalComments: "none",
    outfile,
    metafile: true,
    banner: { js: "// Built by Trinote/Resources/code-view-build (npm run build); don't edit by hand." },
    plugins: [{
        name: "themes",
        setup(build) {
            build.onResolve({ filter: /^themes:json$/ }, () => ({ path: "themes", namespace: "themes" }));
            build.onLoad({ filter: /.*/, namespace: "themes" }, () => ({ contents: JSON.stringify(themes), loader: "json" }));
        },
    }],
});

const output = Object.values(result.metafile.outputs)[0];
console.log(`${themes.length} themes, ${(output.bytes / 1024).toFixed(0)} KB`);
const largest = Object.entries(output.inputs).sort((a, b) => b[1].bytesInOutput - a[1].bytesInOutput).slice(0, 8);
for (const [name, { bytesInOutput }] of largest) console.log(`  ${(bytesInOutput / 1024).toFixed(0)} KB  ${name}`);
