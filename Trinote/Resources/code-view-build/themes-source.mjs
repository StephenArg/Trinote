// The colour themes, read once at build time: only the colours go into the app, not the theme packages.

import { HighlightStyle } from "@codemirror/language";
import { EditorState } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import { Tag, tags } from "@lezer/highlight";

/** [id Trilium stores, name, variant, package, export]. `material-mark` is how Trilium spells it. */
const THEMES = [
    ["abyss", "Abyss", "dark", "@fsegurai/codemirror-theme-abyss", "abyss"],
    ["abcdef", "ABCDEF", "dark", "@fsegurai/codemirror-theme-abcdef", "abcdef"],
    ["android-studio", "Android Studio", "dark", "@fsegurai/codemirror-theme-android-studio", "androidStudio"],
    ["andromeda", "Andromeda", "dark", "@fsegurai/codemirror-theme-andromeda", "andromeda"],
    ["basic-dark", "Basic Dark", "dark", "@fsegurai/codemirror-theme-basic-dark", "basicDark"],
    ["basic-light", "Basic Light", "light", "@fsegurai/codemirror-theme-basic-light", "basicLight"],
    ["catppuccin-frappe", "Catppuccin Frappé", "dark", "@catppuccin/codemirror", "catppuccinFrappe"],
    ["catppuccin-latte", "Catppuccin Latte", "light", "@catppuccin/codemirror", "catppuccinLatte"],
    ["catppuccin-macchiato", "Catppuccin Macchiato", "dark", "@catppuccin/codemirror", "catppuccinMacchiato"],
    ["catppuccin-mocha", "Catppuccin Mocha", "dark", "@catppuccin/codemirror", "catppuccinMocha"],
    ["cobalt2", "Cobalt2", "dark", "@fsegurai/codemirror-theme-cobalt2", "cobalt2"],
    ["dracula", "Dracula", "dark", "@fsegurai/codemirror-theme-dracula", "dracula"],
    ["forest", "Forest", "dark", "@fsegurai/codemirror-theme-forest", "forest"],
    ["github-dark", "GitHub Dark", "dark", "@fsegurai/codemirror-theme-github-dark", "githubDark"],
    ["github-light", "GitHub Light", "light", "@fsegurai/codemirror-theme-github-light", "githubLight"],
    ["high-contrast-dark", "High Contrast Dark", "dark", "@fsegurai/codemirror-theme-high-contrast-dark", "highContrastDark"],
    ["high-contrast-light", "High Contrast Light", "light", "@fsegurai/codemirror-theme-high-contrast-light", "highContrastLight"],
    ["gruvbox-dark", "Gruvbox Dark", "dark", "@fsegurai/codemirror-theme-gruvbox-dark", "gruvboxDark"],
    ["gruvbox-light", "Gruvbox Light", "light", "@fsegurai/codemirror-theme-gruvbox-light", "gruvboxLight"],
    ["material-mark", "Material Dark", "dark", "@fsegurai/codemirror-theme-material-dark", "materialDark"],
    ["material-light", "Material Light", "light", "@fsegurai/codemirror-theme-material-light", "materialLight"],
    ["material-ocean", "Material Ocean", "dark", "@fsegurai/codemirror-theme-material-ocean", "materialOcean"],
    ["monokai", "Monokai", "dark", "@fsegurai/codemirror-theme-monokai", "monokai"],
    ["nord", "Nord", "dark", "@fsegurai/codemirror-theme-nord", "nord"],
    ["one-dark", "One Dark", "dark", "@fsegurai/codemirror-theme-one-dark", "oneDark"],
    ["palenight", "Palenight", "dark", "@fsegurai/codemirror-theme-palenight", "palenight"],
    ["rose-pine-dawn", "Rosé Pine Dawn", "light", "@fsegurai/codemirror-theme-rose-pine-dawn", "rosePineDawn"],
    ["solarized-dark", "Solarized Dark", "dark", "@fsegurai/codemirror-theme-solarized-dark", "solarizedDark"],
    ["solarized-light", "Solarized Light", "light", "@fsegurai/codemirror-theme-solarized-light", "solarizedLight"],
    ["synthwave-84", "Synthwave '84", "dark", "@fsegurai/codemirror-theme-synthwave-84", "synthwave84"],
    ["tokyo-night-day", "Tokyo Night Day", "light", "@fsegurai/codemirror-theme-tokyo-night-day", "tokyoNightDay"],
    ["tokyo-night-storm", "Tokyo Night Storm", "dark", "@fsegurai/codemirror-theme-tokyo-night-storm", "tokyoNightStorm"],
    ["volcano", "Volcano", "dark", "@fsegurai/codemirror-theme-volcano", "volcano"],
    ["vs-code-dark", "VS Code Dark", "dark", "@fsegurai/codemirror-theme-vscode-dark", "vsCodeDark"],
    ["vs-code-light", "VS Code Light", "light", "@fsegurai/codemirror-theme-vscode-light", "vsCodeLight"],
];

const MODIFIERS = ["definition", "constant", "function", "standard", "local", "special"];

/** Every tag by identity, named the way `StreamLanguage` names its own: `variableName.definition`. */
function nameTags() {
    const names = new Map();
    const bases = Object.entries(tags).filter(([, value]) => value instanceof Tag);
    for (const [name, tag] of bases) names.set(tag, name);
    for (const [name, tag] of bases) {
        for (const first of MODIFIERS) {
            const once = tags[first](tag);
            if (!names.has(once)) names.set(once, `${name}.${first}`);
            for (const second of MODIFIERS) {
                const twice = tags[second](once);
                if (!names.has(twice)) names.set(twice, `${name}.${first}.${second}`);
            }
        }
    }
    return names;
}

function findHighlightStyle(extension) {
    if (Array.isArray(extension)) {
        for (const child of extension) {
            const found = findHighlightStyle(child);
            if (found) return found;
        }
        return null;
    }
    if (extension?.value instanceof HighlightStyle) return extension.value;
    return extension?.inner ? findHighlightStyle(extension.inner) : null;
}

/** The declaration `property` of the first rule whose selector ends as `suffix` does. */
function declaration(rules, suffix, property) {
    for (const rule of rules) {
        const match = /^([^{]+)\{(.*)\}$/.exec(rule.trim());
        if (!match) continue;
        const selector = match[1].trim();
        if (selector.includes(",") || selector.split(/\s+/).slice(1).join(" ") !== suffix) continue;
        for (const part of match[2].split(";")) {
            const colon = part.indexOf(":");
            if (colon > 0 && part.slice(0, colon).trim() === property) return part.slice(colon + 1).trim();
        }
    }
    return null;
}

const PROPERTIES = {
    color: "color", backgroundColor: "background-color", fontWeight: "font-weight", fontStyle: "font-style",
    textDecoration: "text-decoration",
};

/**
 * The token styles as `[declarations, tag names]` pairs, one per different look. A look that is just the theme's
 * text colour gets no declarations: it only overrides what a token around it would pass on.
 */
function compactStyles(id, specs, names, foreground) {
    const byTag = new Map();
    for (const spec of specs) {
        const declarations = Object.entries(PROPERTIES)
            .filter(([key]) => spec[key] && !(key === "fontWeight" && spec[key] === "normal")
                && !(key === "fontStyle" && spec[key] === "normal") && !(key === "textDecoration" && spec[key] === "none")
                && !(key === "color" && String(spec[key]).toLowerCase() === foreground.toLowerCase()))
            .map(([key, name]) => `${name}:${spec[key]}`)
            .join(";");
        for (const tag of [spec.tag].flat()) {
            if (!names.has(tag)) throw new Error(`${id}: unknown tag ${tag}`);
            byTag.set(names.get(tag), declarations);
        }
    }
    const looks = new Map();
    for (const [tag, declarations] of byTag) looks.set(declarations, [...(looks.get(declarations) ?? []), tag]);
    return [...looks].map(([declarations, tagNames]) => [declarations, tagNames.join(" ")]);
}

export async function readThemes() {
    const names = nameTags();
    const result = [];
    for (const [id, name, variant, module, exported] of THEMES) {
        const extension = (await import(module))[exported];
        if (!extension) throw new Error(`${module} has no ${exported}`);
        const highlight = findHighlightStyle(extension);
        if (!highlight) throw new Error(`${id} has no highlight style`);
        const rules = EditorState.create({ extensions: extension }).facet(EditorView.styleModule)
            .filter((sheet) => sheet !== highlight.module)
            .flatMap((sheet) => sheet.getRules().split("\n"));
        const background = declaration(rules, "", "background-color") ?? declaration(rules, "", "background");
        const foreground = declaration(rules, "", "color");
        if (!background || !foreground) throw new Error(`${id} has no colours`);
        result.push({
            id, name, variant, background, foreground,
            gutter: declaration(rules, ".cm-gutters", "color") ?? foreground,
            styles: compactStyles(id, highlight.specs, names, foreground),
        });
    }
    return result;
}
