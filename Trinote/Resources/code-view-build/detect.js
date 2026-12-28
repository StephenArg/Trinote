// Guesses the language of a code block set to "Auto-detected", with highlight.js as Trilium does, among the
// languages Trilium offers by default.

import hljs from "highlight.js/lib/core";
import bash from "highlight.js/lib/languages/bash";
import c from "highlight.js/lib/languages/c";
import cpp from "highlight.js/lib/languages/cpp";
import csharp from "highlight.js/lib/languages/csharp";
import css from "highlight.js/lib/languages/css";
import dockerfile from "highlight.js/lib/languages/dockerfile";
import go from "highlight.js/lib/languages/go";
import ini from "highlight.js/lib/languages/ini";
import java from "highlight.js/lib/languages/java";
import javascript from "highlight.js/lib/languages/javascript";
import json from "highlight.js/lib/languages/json";
import kotlin from "highlight.js/lib/languages/kotlin";
import markdown from "highlight.js/lib/languages/markdown";
import php from "highlight.js/lib/languages/php";
import powershell from "highlight.js/lib/languages/powershell";
import python from "highlight.js/lib/languages/python";
import ruby from "highlight.js/lib/languages/ruby";
import rust from "highlight.js/lib/languages/rust";
import sql from "highlight.js/lib/languages/sql";
import swift from "highlight.js/lib/languages/swift";
import typescript from "highlight.js/lib/languages/typescript";
import xml from "highlight.js/lib/languages/xml";
import yaml from "highlight.js/lib/languages/yaml";

/** In the order Trilium lists its languages: the first of two equal guesses wins. */
const GRAMMARS = [
    ["c", c, "text/x-csrc"], ["csharp", csharp, "text/x-csharp"], ["cpp", cpp, "text/x-c++src"],
    ["css", css, "text/css"], ["dockerfile", dockerfile, "text/x-dockerfile"], ["go", go, "text/x-go"],
    ["xml", xml, "text/html"], ["ini", ini, "text/x-ini"], ["java", java, "text/x-java"],
    ["javascript", javascript, "text/javascript"], ["json", json, "application/json"],
    ["kotlin", kotlin, "text/x-kotlin"], ["markdown", markdown, "text/x-markdown"], ["php", php, "text/x-php"],
    ["powershell", powershell, "application/x-powershell"], ["python", python, "text/x-python"],
    ["ruby", ruby, "text/x-ruby"], ["rust", rust, "text/x-rustsrc"], ["bash", bash, "text/x-sh"],
    ["sql", sql, "text/x-sql"], ["swift", swift, "text/x-swift"],
    ["typescript", typescript, "application/typescript"], ["yaml", yaml, "text/x-yaml"],
];

/** The start of the code is enough to tell. */
const SAMPLE_LENGTH = 2000;

let isReady = false;

/** The MIME type `code` reads as, or `null` when it reads as none of the languages. */
export function detectMime(code) {
    if (!code.trim()) return null;
    if (!isReady) {
        for (const [name, grammar] of GRAMMARS) hljs.registerLanguage(name, grammar);
        isReady = true;
    }
    const { language, relevance } = hljs.highlightAuto(code.slice(0, SAMPLE_LENGTH), GRAMMARS.map(([name]) => name));
    if (!language || !relevance) return null;
    return GRAMMARS.find(([name]) => name === language)?.[2] ?? null;
}
