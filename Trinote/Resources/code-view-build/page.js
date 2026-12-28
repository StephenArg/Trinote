// Draws the code blocks of a note web view: colours, line numbers, wrapping, folding, size, position and Copy.
// The code's own text nodes stay where they are (links and icons inside code too), and nothing drawn around them
// holds text, so selecting, copying and finding see only the code.

import { PAGE_CSS } from "./page.css.js";

let core = null;

export function configurePage(value) {
    core = value;
}

/** Blocks up to this many lines get no fold arrows: there is nothing to save. */
const FOLD_MINIMUM_LINES = 6;
/** How long blocks may be coloured before the page is let go for a moment. */
const SLICE_MILLISECONDS = 30;

const COPY_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="12" height="12" rx="2.5"/><path d="M5 15H4.5A1.5 1.5 0 0 1 3 13.5v-9A1.5 1.5 0 0 1 4.5 3h9A1.5 1.5 0 0 1 15 4.5V5"/></svg>';
const DONE_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M5 13l4.5 4.5L19 7"/></svg>';

/**
 * Draws every `pre > code` in `root` that has not been drawn yet.
 *
 * `options`: `wrap`, `lineNumbers` and `tabWidth` are what blocks without settings of their own follow; `light` and
 * `dark` are theme ids; `labels` has the texts for `copy`, `copied`, `fold` and `unfold`; `copy(text)` puts text on
 * the clipboard; `changed()` runs when a block changes its height.
 */
export function renderBlocks(root, options) {
    const doc = root.ownerDocument ?? root;
    const blocks = [...root.querySelectorAll("pre > code")].filter((code) => !code.closest(".trinote-code"));
    if (!blocks.length) return Promise.resolve();
    if (!doc.getElementById("trinote-code-styles")) {
        const style = doc.createElement("style");
        style.id = "trinote-code-styles";
        style.textContent = PAGE_CSS + core.pageCSS(options.light, options.dark);
        doc.head.appendChild(style);
    }
    const drawn = blocks.map((code) => frameBlock(code, options));
    options.changed?.();
    return colourBlocks(drawn, options);
}

function flag(value, fallback) {
    return value === "true" ? true : value === "false" ? false : Boolean(fallback);
}

function languageName(code) {
    for (const name of code.classList) {
        if (name.startsWith("language-")) return name.slice("language-".length);
    }
    return "";
}

/** The parts that take room, in one go, so that the block keeps its height while it is coloured. */
function frameBlock(code, options) {
    const pre = code.parentElement;
    const doc = code.ownerDocument;
    for (const lineBreak of code.querySelectorAll("br")) lineBreak.replaceWith("\n");
    const text = code.textContent;
    const settings = pre.dataset;

    const box = doc.createElement("div");
    box.className = "trinote-code";
    if (flag(settings.codeWrapLines, options.wrap)) box.classList.add("trinote-code--wrap");
    const tabWidth = Number.parseInt(settings.codeTabWidth, 10) || options.tabWidth || 4;
    box.style.setProperty("--trinote-code-tab", String(tabWidth));
    if (settings.boxSize && settings.boxSize !== "full") {
        box.classList.add("trinote-code--sized");
        if (settings.position) box.dataset.position = settings.position;
        const height = { small: "10em", medium: "20em" }[settings.boxSize];
        if (height) box.style.setProperty("--include-note-height", height);
        for (const name of ["--include-note-width", "--include-note-height"]) {
            const value = pre.style.getPropertyValue(name);
            if (value) box.style.setProperty(name, value);
        }
    }
    pre.replaceWith(box);
    box.appendChild(pre);

    const name = languageName(code);
    // Included notes are cards that open their note when tapped: their code only gets its colours.
    const isInteractive = !code.closest(".trinote-include");
    const lines = text.split("\n");
    const hasNumbers = flag(settings.codeLineNumbers, options.lineNumbers);
    const folds = isInteractive && name && !/diff|plain/.test(name) ? foldRanges(lines, tabWidth) : new Map();
    if (hasNumbers) {
        box.classList.add("trinote-code--numbers");
        box.style.setProperty("--trinote-code-digits", String(String(lines.length).length));
    }
    if (folds.size) box.classList.add("trinote-code--folds");
    if (hasNumbers || folds.size) insertLineStarts(code, lines, hasNumbers, folds, options);
    if (isInteractive) addCopyButton(box, code, options);
    return { code, name, text };
}

/** The last line of the part that folds under each line: the lines after it that are indented further. */
function foldRanges(lines, tabWidth) {
    const ranges = new Map();
    if (lines.length < FOLD_MINIMUM_LINES) return ranges;
    const open = [];
    let lastFilled = -1;
    const close = (indent) => {
        while (open.length && open[open.length - 1].indent >= indent) {
            const { line } = open.pop();
            if (lastFilled > line) ranges.set(line, lastFilled);
        }
    };
    lines.forEach((line, index) => {
        if (!line.trim()) return;
        let indent = 0;
        for (const character of line) {
            if (character === " ") indent += 1;
            else if (character === "\t") indent += tabWidth - (indent % tabWidth);
            else break;
        }
        close(indent);
        open.push({ line: index, indent });
        lastFilled = index;
    });
    close(-1);
    return ranges;
}

/** Puts an empty element at the start of each line that shows a number or an arrow there. */
function insertLineStarts(code, lines, hasNumbers, folds, options) {
    const doc = code.ownerDocument;
    const starts = [];
    let offset = 0;
    lines.forEach((line, index) => {
        if (hasNumbers || folds.has(index)) starts.push([offset, index]);
        offset += line.length + 1;
    });
    const make = (index) => {
        const mark = doc.createElement("span");
        mark.className = "trinote-code__line";
        if (hasNumbers) mark.dataset.line = String(index + 1);
        if (folds.has(index)) {
            mark.classList.add("trinote-code__line--fold");
            mark.dataset.until = String(folds.get(index));
            mark.dataset.from = String(index);
            mark.setAttribute("role", "button");
            mark.setAttribute("aria-label", options.labels?.fold ?? "Fold");
            mark.setAttribute("aria-expanded", "true");
            mark.addEventListener("click", (event) => {
                event.preventDefault();
                event.stopPropagation();
                toggleFold(code, mark, options);
            });
        } else {
            mark.setAttribute("aria-hidden", "true");
        }
        return mark;
    };
    let next = 0;
    let at = 0;
    for (const node of textNodes(code)) {
        const value = node.nodeValue;
        const end = at + value.length;
        if (next < starts.length && starts[next][0] < end) {
            const fragment = doc.createDocumentFragment();
            let from = at;
            while (next < starts.length && starts[next][0] < end) {
                const [position, index] = starts[next];
                if (position > from) fragment.append(value.slice(from - at, position - at));
                fragment.append(make(index));
                from = position;
                next += 1;
            }
            if (from < end) fragment.append(value.slice(from - at));
            node.replaceWith(fragment);
        }
        at = end;
    }
    for (; next < starts.length; next += 1) code.append(make(starts[next][1]));
}

function textNodes(root) {
    const walker = root.ownerDocument.createTreeWalker(root, 4 /* NodeFilter.SHOW_TEXT */);
    const nodes = [];
    for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node);
    return nodes;
}

/** Colours the blocks from the top of the page down, letting the page breathe between slices. */
async function colourBlocks(blocks, options) {
    let started = Date.now();
    const slots = [[options.light, "l"], [options.dark, "d"]];
    for (const { code, name: saved, text } of blocks) {
        const name = saved === core.autoLanguage ? core.detectMime(text) : saved;
        if (!name || !(await core.prepare(name, text))) continue;
        if (Date.now() - started > SLICE_MILLISECONDS) {
            await new Promise((resolve) => setTimeout(resolve, 0));
            started = Date.now();
        }
        const pieces = core.tokens(text, name, slots);
        // Changed while it waited (a task toggled, a match marked): its text still has to be the same.
        if (pieces?.length && code.isConnected && code.textContent === text) wrapPieces(code, pieces);
    }
}

function wrapPieces(code, pieces) {
    const doc = code.ownerDocument;
    let index = 0;
    let at = 0;
    for (const node of textNodes(code)) {
        const value = node.nodeValue;
        const end = at + value.length;
        while (index < pieces.length && pieces[index].to <= at) index += 1;
        if (index < pieces.length && pieces[index].from < end && !node.parentElement.closest("a")) {
            const fragment = doc.createDocumentFragment();
            let from = at;
            for (let i = index; i < pieces.length && pieces[i].from < end; i += 1) {
                const start = Math.max(pieces[i].from, at);
                const stop = Math.min(pieces[i].to, end);
                if (start > from) fragment.append(value.slice(from - at, start - at));
                const span = doc.createElement("span");
                span.className = pieces[i].classes;
                span.textContent = value.slice(start - at, stop - at);
                fragment.append(span);
                from = stop;
            }
            if (from < end) fragment.append(value.slice(from - at));
            node.replaceWith(fragment);
        }
        at = end;
    }
}

// Folding

function toggleFold(code, mark, options) {
    const folded = foldedPartOf(mark);
    if (folded) unfold(folded);
    else fold(code, mark, options);
    options.changed?.();
}

function foldedPartOf(mark) {
    const id = mark.dataset.folded;
    return id ? mark.closest(".trinote-code").querySelector(`.trinote-code__folded[data-fold="${id}"]`) : null;
}

let foldCount = 0;

function fold(code, mark, options) {
    const doc = code.ownerDocument;
    const lines = code.textContent.split("\n");
    const first = Number(mark.dataset.from);
    const last = Number(mark.dataset.until);
    const lengthTo = (line) => lines.slice(0, line + 1).reduce((sum, each) => sum + each.length + 1, 0) - 1;
    const range = doc.createRange();
    placeBoundary(code, lengthTo(first), (node, offset) => range.setStart(node, offset));
    placeBoundary(code, lengthTo(last), (node, offset) => range.setEnd(node, offset));

    const id = String((foldCount += 1));
    const part = doc.createElement("span");
    part.className = "trinote-code__folded";
    part.dataset.fold = id;
    part.append(range.extractContents());
    const ellipsis = doc.createElement("span");
    ellipsis.className = "trinote-code__ellipsis";
    ellipsis.setAttribute("role", "button");
    ellipsis.setAttribute("aria-label", options.labels?.unfold ?? "Unfold");
    ellipsis.addEventListener("click", (event) => {
        event.preventDefault();
        event.stopPropagation();
        unfold(part);
        options.changed?.();
    });
    range.insertNode(part);
    part.before(ellipsis);
    mark.dataset.folded = id;
    mark.classList.add("trinote-code__line--folded");
    mark.setAttribute("aria-expanded", "false");
    mark.setAttribute("aria-label", options.labels?.unfold ?? "Unfold");
    part._trinoteUnfold = () => {
        delete mark.dataset.folded;
        mark.classList.remove("trinote-code__line--folded");
        mark.setAttribute("aria-expanded", "true");
        mark.setAttribute("aria-label", options.labels?.fold ?? "Fold");
        ellipsis.remove();
        part.replaceWith(...part.childNodes);
        options.changed?.();
    };
}

function unfold(part) {
    part._trinoteUnfold?.();
}

/** Finds the text node at `offset` characters into `root`. */
function placeBoundary(root, offset, place) {
    let at = 0;
    const nodes = textNodes(root);
    for (const node of nodes) {
        if (offset <= at + node.nodeValue.length) {
            place(node, offset - at);
            return;
        }
        at += node.nodeValue.length;
    }
    const last = nodes[nodes.length - 1];
    if (last) place(last, last.nodeValue.length);
}

/** Opens the folded lines around `element`, such as a match of a search. */
export function revealFolded(element) {
    for (let part = element.closest(".trinote-code__folded"); part; part = element.closest(".trinote-code__folded")) {
        if (!part._trinoteUnfold) return;
        part._trinoteUnfold();
    }
}

export function unfoldAll(root) {
    for (let part = root.querySelector(".trinote-code__folded"); part; part = root.querySelector(".trinote-code__folded")) {
        if (!part._trinoteUnfold) return;
        part._trinoteUnfold();
    }
}

// Copy

function addCopyButton(box, code, options) {
    if (!options.copy) return;
    const button = code.ownerDocument.createElement("button");
    button.type = "button";
    button.className = "trinote-code__copy";
    button.innerHTML = COPY_ICON;
    button.setAttribute("aria-label", options.labels?.copy ?? "Copy");
    let reset = 0;
    button.addEventListener("click", (event) => {
        event.preventDefault();
        event.stopPropagation();
        options.copy(code.textContent);
        button.innerHTML = DONE_ICON;
        button.setAttribute("aria-label", options.labels?.copied ?? "Copied");
        clearTimeout(reset);
        reset = setTimeout(() => {
            button.innerHTML = COPY_ICON;
            button.setAttribute("aria-label", options.labels?.copy ?? "Copy");
        }, 1500);
    });
    box.classList.add("trinote-code--copy");
    box.appendChild(button);
}
