// Colours code for the note web views, the text editor and (through JavaScriptCore) the native code view, with
// CodeMirror's grammars and the colour themes Trilium offers. Exposed as `TrinoteCode`.

import { highlightTree, tagHighlighter, tags } from "@lezer/highlight";
import themeList from "themes:json";
import { detectMime } from "./detect.js";
import { blockName, fencedMimes, loadedLanguage, loadLanguage, resolveMime, supportedMimes } from "./languages.js";
import { configurePage, renderBlocks, revealFolded, unfoldAll } from "./page.js";

const AUTO_LANGUAGE = "text-x-trilium-auto";

/** As much of a code block as Trilium colours: longer ones stay plain from there on. */
const BLOCK_LIMIT = { lines: 500, characters: 50000, milliseconds: 1000 };

const themes = new Map(themeList.map((theme) => [theme.id, theme]));
const highlighters = new Map();

function themeOf(id, fallback) {
    return themes.get(id) ?? themes.get(fallback) ?? themeList[0];
}

function resolveTag(name) {
    const [base, ...modifiers] = name.split(".");
    return modifiers.reduce((tag, modifier) => tags[modifier](tag), tags[base]);
}

/** Gives each token the class `<prefix><index of its style in the theme>`. */
function highlighterFor(theme, prefix) {
    const key = `${prefix}:${theme.id}`;
    let highlighter = highlighters.get(key);
    if (!highlighter) {
        highlighter = tagHighlighter(theme.styles.map(([, names], index) => ({
            tag: names.split(" ").map(resolveTag), class: `${prefix}${index}`,
        })));
        highlighters.set(key, highlighter);
    }
    return highlighter;
}

/** Where colouring stops: `limit.lines` lines or `limit.characters` characters in, whichever comes first. */
function colouredEnd(code, limit) {
    const end = Math.min(code.length, limit.characters);
    let index = -1;
    for (let line = 0; line < limit.lines; line += 1) {
        index = code.indexOf("\n", index + 1);
        if (index < 0 || index >= end) return end;
    }
    return index;
}

/** Parses `code` up to `end`, keeping what was read when the time runs out. `null` if the grammar fails on it. */
function parse(code, language, end, milliseconds) {
    try {
        const run = language.parser.startParse(end < code.length ? code.slice(0, end) : code);
        const deadline = Date.now() + milliseconds;
        for (;;) {
            const tree = run.advance();
            if (tree) return tree;
            if (Date.now() > deadline) run.stopAt(run.parsedPos);
        }
    } catch {
        return null;
    }
}

/** Loads what `tokens` needs for `code`. Resolves to the MIME type it is coloured as, or `null` for plain code. */
async function prepare(name, code) {
    const mime = resolveMime(name);
    if (!mime) return null;
    const wanted = [mime];
    if (mime === "text/x-markdown" || mime === "text/x-gfm") wanted.push(...fencedMimes(code ?? ""));
    await Promise.all(wanted.map((each) => loadLanguage(each).catch(() => null)));
    return loadedLanguage(mime) ? mime : null;
}

/**
 * The coloured pieces of `code`, in order and without overlaps: `{ from, to, classes }`, where the classes are
 * `<prefix><style index>` for each `[theme id, prefix]` of `slots`. Pieces in the text colour are left out.
 * `null` while the language is not loaded (see `prepare`) or when it fails on the code.
 */
function tokens(code, name, slots, limit = BLOCK_LIMIT) {
    const mime = resolveMime(name);
    const language = mime && loadedLanguage(mime);
    if (!language) return null;
    const tree = parse(code, language, colouredEnd(code, limit), limit.milliseconds);
    if (!tree) return null;
    const used = slots.map(([id, prefix]) => [themeOf(id), prefix]);
    const visible = new Map();
    const isVisible = (classes) => {
        let known = visible.get(classes);
        if (known === undefined) {
            known = classes.split(" ").some((one) => used.some(([theme, prefix]) =>
                one.startsWith(prefix) && theme.styles[Number(one.slice(prefix.length))]?.[0]));
            visible.set(classes, known);
        }
        return known;
    };
    const pieces = [];
    highlightTree(tree, used.map(([theme, prefix]) => highlighterFor(theme, prefix)), (from, to, classes) => {
        if (isVisible(classes)) pieces.push({ from, to, classes });
    });
    return pieces;
}

/** The rules for the classes of `tokens` with `[id, prefix]`, each selector after `scope`. */
function themeCSS(id, prefix, scope = "") {
    return themeOf(id).styles
        .map(([declarations], index) => (declarations ? `${scope}.${prefix}${index}{${declarations}}` : ""))
        .join("");
}

/** The code view's colours as custom properties. */
function themeVariables(id) {
    const { background, foreground, gutter } = themeOf(id);
    return `--trinote-code-background:${background};--trinote-code-text:${foreground};--trinote-code-gutter:${gutter};`;
}

/** The styles for blocks coloured with `light` as `l…` and `dark` as `d…`, following the page's appearance. */
function pageCSS(light, dark) {
    const rules = (id, prefix) => `:root{${themeVariables(id)}}${themeCSS(id, prefix, ".trinote-code ")}`;
    return `@media (prefers-color-scheme: light){${rules(light, "l")}}`
        + `@media (prefers-color-scheme: dark){${rules(dark, "d")}}`;
}

/**
 * For the native code view: `{ styles, tokens }` as JSON, where `tokens` is a flat list of start, length and the
 * style's number, and a style is its CSS declarations. Empty while the language is not loaded.
 */
function nativeTokens(code, name, themeId, limit) {
    const pieces = tokens(code, name, [[themeId, "t"]], { ...BLOCK_LIMIT, ...limit });
    if (!pieces) return "";
    const styles = [];
    const numbers = new Map();
    const flat = [];
    const theme = themeOf(themeId);
    for (const { from, to, classes } of pieces) {
        let number = numbers.get(classes);
        if (number === undefined) {
            number = styles.length;
            styles.push(classes.split(" ").map((one) => theme.styles[Number(one.slice(1))][0]).filter(Boolean).join(";"));
            numbers.set(classes, number);
        }
        flat.push(from, to - from, number);
    }
    return JSON.stringify({ styles, tokens: flat });
}

configurePage({ prepare, tokens, pageCSS, detectMime, autoLanguage: AUTO_LANGUAGE });

globalThis.TrinoteCode = {
    autoLanguage: AUTO_LANGUAGE,
    blockName,
    detectMime,
    nativeTokens,
    pageCSS,
    prepare,
    renderBlocks,
    resolveMime,
    revealFolded,
    supportedMimes,
    themeCSS,
    themeVariables,
    themes: themeList.map(({ id, name, variant, background, foreground, gutter }) =>
        ({ id, name, variant, background, foreground, gutter })),
    tokens,
    unfoldAll,
};
