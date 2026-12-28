import * as esbuild from "esbuild";
import { mkdirSync, writeFileSync } from "fs";
import { resolve, dirname } from "path";
import { fileURLToPath } from "url";

const __dirname = dirname(fileURLToPath(import.meta.url));
const outDir = resolve(__dirname, "..", "univer-editor-assets");

mkdirSync(outDir, { recursive: true });

await esbuild.build({
  entryPoints: [resolve(__dirname, "univer-editor-app.js")],
  bundle: true,
  minify: true,
  format: "iife",
  outfile: resolve(outDir, "univer-bundle.js"),
  jsx: "automatic",
  conditions: ["browser", "default"],
  loader: {
    ".woff2": "dataurl",
    ".woff": "dataurl",
    ".ttf": "dataurl",
    ".png": "dataurl",
    ".svg": "dataurl",
    ".css": "css",
  },
  define: {
    "process.env.NODE_ENV": '"production"',
  },
});

// Univer's texts in the app's languages, for those it is translated into (not Hindi, Hungarian and Czech). Each file holds
// what differs from the English texts, which are in the bundle.
const PRESETS = ["core", "drawing", "find-replace", "note", "filter", "sort", "data-validation", "conditional-formatting", "hyper-link"];
const LANGUAGES = ["ar-SA", "de-DE", "es-ES", "fr-FR", "it-IT", "pl-PL", "ru-RU", "zh-CN", "zh-TW"];

async function textsOf(language) {
  const result = await esbuild.build({
    stdin: {
      contents: `import { mergeLocales } from "@univerjs/core";
        ${PRESETS.map((preset, i) => `import t${i} from "@univerjs/preset-sheets-${preset}/locales/${language}";`).join("\n")}
        export default mergeLocales(${PRESETS.map((_, i) => `t${i}`).join(", ")});`,
      resolveDir: __dirname,
    },
    bundle: true,
    write: false,
    format: "iife",
    globalName: "texts",
    conditions: ["browser", "default"],
  });
  return new Function(`${result.outputFiles[0].text}; return texts.default;`)();
}

function difference(texts, english) {
  const kept = {};
  for (const [key, text] of Object.entries(texts)) {
    if (text && typeof text === "object") {
      const inner = difference(text, english?.[key] ?? {});
      if (Object.keys(inner).length) kept[key] = inner;
    } else if (text !== "" && text !== english?.[key]) {
      kept[key] = text;
    }
  }
  return kept;
}

const english = await textsOf("en-US");
for (const language of LANGUAGES) {
  const texts = difference(await textsOf(language), english);
  // A quarter of each file, and spreadsheets have no emoji picker.
  if (texts.ui) delete texts.ui.emojiPicker;
  writeFileSync(resolve(outDir, `texts-${language}.js`), `window.trinoteUniverTexts=${JSON.stringify(texts)};\n`);
}

console.log("Build complete! Output:", outDir);
