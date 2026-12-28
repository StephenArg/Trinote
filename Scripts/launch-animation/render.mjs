// Draws the launch animation's frames.
//   node render.mjs data_dir frames_dir [width height] [time …]
// Without times: all of its frames, 60 a second.
import { chromium } from "playwright-core";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const [data, out, width = "1200", height = "1600", ...times] = process.argv.slice(2);
mkdirSync(out, { recursive: true });
const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || undefined, args: ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist"] });
const page = await browser.newPage();
page.on("console", (message) => console.log(message.text()));
await page.goto(pathToFileURL(join(dirname(fileURLToPath(import.meta.url)), "animation.html")).href);
const file = (name) => readFileSync(join(data, name)).toString("base64");
console.log(await page.evaluate((options) => setUp(options), {
  width: +width, height: +height, shapes: file("shapes.bin"),
  logo: `data:image/png;base64,${file("logo.png")}`, leaves: `data:image/png;base64,${file("leaves.png")}`,
}));
// The clip's length, and the last moment `animation.html` draws: the same movement can take longer or shorter.
const SECONDS = 0.8, LAST = 0.7, COUNT = Math.round(SECONDS * 60);
const frames = times.length ? times.map(Number) : Array.from({ length: COUNT }, (_, i) => LAST * i / (COUNT - 1));
for (const [i, time] of frames.entries()) {
  const last = !times.length && i === frames.length - 1;
  const png = await page.evaluate(([time, shutter, samples]) => draw(time, shutter, samples), [time, last ? 0 : 0.012, last ? 1 : 16]);
  writeFileSync(join(out, `f${String(i).padStart(3, "0")}.png`), Buffer.from(png, "base64"));
}
await browser.close();
