// What the mind map editor and the reader share on top of Mind Elixir. It follows Trilium v0.109's mind map
// (apps/client/src/widgets/type_widgets/mind_map): the note's own background, icons and links on nodes, a dot on nodes
// with a remark, and HTML inside a node made safe before it is drawn.
window.trinoteMindMap = (function () {
    const Core = MindElixir.default;
    const dark = window.matchMedia("(prefers-color-scheme: dark)");
    const text = function (t) { return window.trinoteText ? window.trinoteText(t) : t; };

    function post(name, body) {
        try { window.webkit.messageHandlers[name].postMessage(body); } catch (e) {}
    }

    /// The app's answer to `name`, or null when there is none.
    async function ask(name, body) {
        try { return await window.webkit.messageHandlers[name].postMessage(body); } catch (e) { return null; }
    }

    // MARK: Safe HTML

    // A map can come from anyone, and a node may hold HTML (`dangerouslySetInnerHTML`, the remark). Only these tags,
    // attributes and classes are copied over. Links and pictures keep their address aside: the page never follows one.
    const KEPT = new Set(("A ABBR B BLOCKQUOTE BR CODE DD DEL DIV DL DT EM FIGCAPTION FIGURE H1 H2 H3 H4 H5 H6 HR I IMG INS KBD LI " +
        "MARK OL P PRE S SMALL SPAN STRONG SUB SUP TABLE TBODY TD TFOOT TH THEAD TR U UL").split(" "));
    const DROPPED = new Set("SCRIPT STYLE IFRAME OBJECT EMBED SVG MATH TEMPLATE NOSCRIPT TITLE AUDIO VIDEO TEXTAREA SELECT".split(" "));
    const KEPT_ATTRIBUTE = /^(title|alt|width|height|colspan|rowspan|align|dir|lang|start|type)$/;
    const KEPT_CLASS = /^(language-[\w.-]+|reference-link|todo-list\w*|image[\w-]*|table|text-(tiny|small|big|huge))$/;
    const ADDRESSES = [["data-link", "href"], ["data-src", "src"]];

    function copyAttribute(name, value, to) {
        if (name === "href") {
            to.setAttribute("data-link", value);
            to.setAttribute("href", "#");
        } else if (name === "src") {
            if (!/^\s*(https?:|data:image\/|trinote-img:|\/?api\/)/i.test(value)) return;
            to.setAttribute("data-src", value);
            to.setAttribute("src", window.trinoteMindMapImageProxy ? window.trinoteMindMapImageProxy(value) : value);
        } else if (name === "class") {
            const kept = value.split(/\s+/).filter(function (c) { return KEPT_CLASS.test(c); }).join(" ");
            if (kept) to.setAttribute("class", kept);
        } else if (name === "style") {
            if (!/url\s*\(|expression|position|@import|\\/i.test(value)) to.setAttribute("style", value);
        } else if (KEPT_ATTRIBUTE.test(name)) {
            to.setAttribute(name, value);
        }
    }

    function copySafely(from, to, inert) {
        from.childNodes.forEach(function (node) {
            if (node.nodeType === Node.TEXT_NODE) {
                to.appendChild(inert.createTextNode(node.data));
                return;
            }
            const name = node.nodeName.toUpperCase();
            if (node.nodeType !== Node.ELEMENT_NODE || DROPPED.has(name)) return;
            let target = to;
            if (KEPT.has(name)) {
                target = inert.createElement(name);
                Array.from(node.attributes).forEach(function (a) { copyAttribute(a.name.toLowerCase(), a.value, target); });
                to.appendChild(target);
            }
            copySafely(node, target, inert);
        });
    }

    /// `html` to draw. Nothing in it runs or loads while it is read.
    function safeHTML(html) {
        const inert = document.implementation.createHTMLDocument("");
        copySafely(new DOMParser().parseFromString(String(html), "text/html").body, inert.body, inert);
        return inert.body.innerHTML;
    }

    /// HTML made by `safeHTML` as it is stored: links and pictures with their own address again.
    function storedHTML(html) {
        const inert = document.implementation.createHTMLDocument("");
        inert.body.innerHTML = html;
        ADDRESSES.forEach(function (names) {
            inert.querySelectorAll("[" + names[0] + "]").forEach(function (element) {
                element.setAttribute(names[1], element.getAttribute(names[0]));
                element.removeAttribute(names[0]);
            });
        });
        return inert.body.innerHTML;
    }

    // MARK: Remarks

    // Trilium keeps a remark in `memo`; Mind Elixir's own field for it is `note`, which Trinote wrote before.
    const remark = function (node) { return (node && (node.memo || node.note)) || ""; };

    /// A remark to show. One without markup is plain text (Trilium's earlier text field), where `<` is only a `<`.
    function remarkHTML(node) {
        const value = remark(node);
        if (/<[a-z][\s\S]*>/i.test(value)) return safeHTML(value);
        if (!value) return "";
        return value.split(/\r?\n/).map(function (line) {
            const p = document.createElement("p");
            p.textContent = line;
            return p.outerHTML;
        }).join("");
    }

    // MARK: The note's data

    const KNOWN_KEYS = ["nodeData", "arrows", "summaries", "direction", "theme", "compact", "meta"];
    let otherParts = {};
    let nodeHTML = new Map();

    function eachNode(node, visit) {
        visit(node);
        (node.children || []).forEach(function (child) { eachNode(child, visit); });
    }

    function makeSafe(node) {
        const html = node.dangerouslySetInnerHTML;
        if (typeof html === "string") node.dangerouslySetInnerHTML = safeHTML(storedHTML(html));
    }

    /// The map to draw from a note's JSON. A stored theme is left out, as in Trilium: it is that of the device that
    /// saved the note, so a map saved in dark mode would stay dark everywhere.
    function read(json) {
        const data = JSON.parse(json);
        if (!data || !data.nodeData) throw new Error("nodeData");
        delete data.theme;
        otherParts = {};
        Object.keys(data).forEach(function (key) { if (KNOWN_KEYS.indexOf(key) < 0) otherParts[key] = data[key]; });
        nodeHTML = new Map();
        eachNode(data.nodeData, function (node) {
            const stored = node.dangerouslySetInnerHTML;
            if (typeof stored !== "string") return;
            node.dangerouslySetInnerHTML = safeHTML(stored);
            nodeHTML.set(node.id, { shown: node.dangerouslySetInnerHTML, stored: stored });
        });
        return data;
    }

    /// What is saved: the map with what is being typed right now, and what `read` changed or left out put back.
    function write(mind) {
        const data = mind.getData();
        delete data.theme;
        // Show Only This Branch lays its branch out to the right; the map itself keeps its own layout.
        if (mind.tempDirection != null) data.direction = mind.tempDirection;
        const typed = mind.trinoteTyping();
        eachNode(data.nodeData, function (node) {
            if (typeof node.dangerouslySetInnerHTML === "string") {
                const html = nodeHTML.get(node.id);
                const untouched = html && html.shown === node.dangerouslySetInnerHTML;
                node.dangerouslySetInnerHTML = untouched ? html.stored : storedHTML(node.dangerouslySetInnerHTML);
            }
            if (typed && typed.kind === "node" && typed.id === node.id) node.topic = typed.text;
        });
        if (typed && typed.kind !== "node") {
            (data[typed.kind === "arrow" ? "arrows" : "summaries"] || []).forEach(function (item) {
                if (item.id === typed.id) item.label = typed.text;
            });
        }
        return JSON.stringify(Object.assign({}, otherParts, data));
    }

    // MARK: Icons

    // An icon is a class of an icon pack (`bx bx-star`), which Mind Elixir writes out as words, or an emoji. The app
    // knows its packs, so it says which are classes and how to draw them.
    const iconClasses = new Set();
    const askedIcons = new Set();
    const iconFonts = new Set();

    async function loadIcons(root) {
        const icons = [];
        eachNode(root, function (node) {
            (Array.isArray(node.icons) ? node.icons : []).forEach(function (icon) {
                if (typeof icon !== "string" || askedIcons.has(icon) || icon.split(" ").length !== 2) return;
                askedIcons.add(icon);
                icons.push(icon);
            });
        });
        const answer = icons.length ? await ask("mindmapIcons", icons) : null;
        if (!answer) return;
        answer.classes.forEach(function (name) { iconClasses.add(name); });
        const style = document.createElement("style");
        // Every answer comes with the fonts it needs; one that is here already isn't put in again.
        style.textContent = answer.css.replace(/@font-face\{font-family:'([^']+)'[^}]*\}/g, function (rule, family) {
            if (iconFonts.has(family)) return "";
            iconFonts.add(family);
            return rule;
        });
        document.head.appendChild(style);
        // The nodes are measured with their icons, so the fonts have to be there first.
        await Promise.all(Array.from(document.fonts, function (font) { return font.load().catch(function () {}); }));
    }

    function dressIcons(container) {
        let changed = false;
        container.querySelectorAll(".icons > span").forEach(function (icon) {
            const name = icon.textContent.trim();
            if (!iconClasses.has(name)) return;
            icon.className = "tn-icon " + name;
            icon.textContent = "";
            changed = true;
        });
        // The first icon goes before the text, where a note has its own.
        container.querySelectorAll(".me-tpc").forEach(function (topic) {
            if (topic.querySelector(":scope > .mind-map-lead-icon")) return;
            const icon = topic.querySelector(":scope > .icons > span");
            const words = topic.querySelector(":scope > .text");
            if (!icon || !words) return;
            icon.classList.add("mind-map-lead-icon");
            topic.insertBefore(icon, words);
            changed = true;
        });
        return changed;
    }

    // MARK: Drawing

    /// The library's colours on the note's own background, with neutral buttons and menus.
    function theme() {
        const base = dark.matches ? MindElixir.DARK_THEME : MindElixir.THEME;
        const own = dark.matches
            ? { "--bgcolor": "#000000", "--panel-bgcolor": "#1c1c1e", "--panel-color": "#f2f2f7", "--panel-border-color": "rgba(255, 255, 255, 0.1)" }
            : { "--bgcolor": "#ffffff", "--panel-bgcolor": "#ffffff", "--panel-color": "#1c1c1e", "--panel-border-color": "rgba(0, 0, 0, 0.08)" };
        return Object.assign({}, base, { cssVar: Object.assign({}, base.cssVar, own) });
    }

    /// Links are opened by the app, which knows notes from web pages and refuses what shouldn't open.
    function dressLinks(container) {
        container.querySelectorAll("a.hyper-link:not([data-link])").forEach(function (anchor) {
            anchor.setAttribute("data-link", anchor.getAttribute("href") || "");
            anchor.setAttribute("href", "#");
            anchor.removeAttribute("target");
            anchor.setAttribute("aria-label", text("Open Link"));
        });
    }

    /// Mind Elixir draws every node from its data again, so this runs after each layout. An icon is narrower than the
    /// words it was stored as, so the branches are measured once more when one was put in.
    function dress(mind) {
        dressLinks(mind.nodes);
        mind.nodes.querySelectorAll(".me-tpc").forEach(function (topic) {
            topic.toggleAttribute("data-has-memo", !!remark(topic.nodeObj));
        });
        if (dressIcons(mind.nodes)) mind.linkDiv();
    }

    // MARK: The map

    const layoutOf = function (data) { return [0, 1, 2, 3].indexOf(data.direction) < 0 ? Core.SIDE : data.direction; };

    function menuTexts() {
        return {
            addChild: text("Add Child"), addSibling: text("Add Sibling"), addParent: text("Add Parent"), removeNode: text("Remove Node"),
            moveUp: text("Move Up"), moveDown: text("Move Down"), summary: text("Add a Summary"),
            link: text("Draw an Arrow"), linkBidirectional: text("Draw a Two-Way Arrow"), clickTips: text("Tap the node the arrow should point to."),
            focus: text("Show Only This Branch"), cancelFocus: text("Show the Whole Map")
        };
    }

    /// Names new arrows and summaries in the app's language (the library has no option for it), and keeps track of the
    /// text field open on the map: `mind.trinoteTyping()` is what it holds now, or null.
    function followTyping(mind) {
        let edited = null;
        const follow = function (kind, id) {
            const mine = { kind: kind, id: id, box: null };
            edited = mine;
            // The field comes right after this.
            queueMicrotask(function () { mine.box = document.getElementById("input-box"); });
        };
        mind.trinoteTyping = function () {
            const box = document.getElementById("input-box");
            const words = box && edited && edited.box === box ? box.innerText.trim() : "";
            return words ? { kind: edited.kind, id: edited.id, text: words } : null;
        };
        mind.bus.addListener("operation", function (operation) {
            if (operation.name === "beginEdit") follow("node", operation.target.id);
        });

        const createArrow = mind.createArrow, createSummary = mind.createSummary;
        const editSummary = mind.editSummary, editArrowLabel = mind.editArrowLabel;
        let building = false;
        mind.createArrow = function (from, to, options) {
            createArrow.call(this, from, to, Object.assign({ label: text("Link") }, options));
        };
        mind.createSummary = function (options) {
            building = true;
            try { createSummary.call(this, options); } finally { building = false; }
        };
        mind.editSummary = function (summary) {
            if (!summary || !summary.summaryObj) return;
            if (building) {
                summary.summaryObj.label = text("Summary");
                rename(summary.labelEl, summary.summaryObj.label);
            }
            follow("summary", summary.summaryObj.id);
            editSummary.call(this, summary);
        };
        mind.editArrowLabel = function (arrow) {
            if (!arrow || !arrow.arrowObj) return;
            follow("arrow", arrow.arrowObj.id);
            editArrowLabel.call(this, arrow);
        };
    }

    /// A label is placed by hand against the point it belongs to, so one of another width is placed again.
    function rename(label, words) {
        if (!label) return;
        label.textContent = words;
        const x = Number(label.dataset.x), y = Number(label.dataset.y), width = label.clientWidth;
        label.style.left = (label.dataset.anchor === "end" ? x - width : label.dataset.anchor === "middle" ? x - width / 2 : x) + "px";
        label.style.top = (y - label.clientHeight / 2) + "px";
    }

    const UNDO_STEPS = 30;

    /// Each undo step is a copy of the whole map, pictures included, so only the last ones are kept. A step compares
    /// nodes field by field and doesn't know remarks, so those are put back here.
    function completeUndo(mind) {
        const diffRefresh = mind.diffRefresh;
        mind.diffRefresh = function (data) {
            const inPlace = diffRefresh.call(this, data);
            if (!inPlace) return inPlace;
            const earlier = new Map();
            eachNode(data.nodeData, function (node) { earlier.set(node.id, node); });
            eachNode(this.nodeData, function (node) {
                const was = earlier.get(node.id);
                if (!was) return;
                ["memo", "note"].forEach(function (key) {
                    if (was[key] === undefined) delete node[key];
                    else node[key] = was[key];
                });
            });
            dress(this);
            return inPlace;
        };
        mind.bus.addListener("operation", function () {
            const history = mind.historyStack;
            while (history.entries.length > UNDO_STEPS) {
                history.entries.shift();
                history.index = Math.max(0, history.index - 1);
            }
        });
    }

    function openLink(anchor) {
        const link = anchor.getAttribute("data-link");
        if (link) post("mindmapOpenLink", link);
    }

    function openLinks(mind) {
        mind.container.addEventListener("click", function (e) {
            const anchor = e.target.closest && e.target.closest("a");
            if (!anchor) return;
            e.preventDefault();
            e.stopPropagation();
            if (!mind.panHelper.moved) openLink(anchor);
        }, true);
    }

    /// iOS turns the appearance over and back while it takes its pictures of an app that leaves the screen, so a change
    /// counts once it has stayed.
    function followAppearance(mind) {
        let timer = null;
        dark.addEventListener("change", function () {
            clearTimeout(timer);
            timer = setTimeout(function () {
                const now = theme();
                if (!mind.nodeData || mind.theme.name === now.name) return;
                const active = document.activeElement;
                if (active && active.id === "input-box") active.blur();
                mind.changeTheme(now);
            }, 400);
        });
    }

    /// A map laid out before its web view has a size is measured at 0: laid out again once it has one.
    function followFirstSize(mind) {
        if (mind.nodes.offsetHeight > 0 && mind.container.offsetHeight > 0) return;
        const observer = new ResizeObserver(function () {
            if (!mind.nodes || !mind.nodes.offsetHeight || !mind.container.offsetHeight) return;
            observer.disconnect();
            mind.linkDiv();
            mind.toCenter();
        });
        observer.observe(mind.container);
    }

    /// Mind Elixir centers a node that is mostly outside of the screen when it is selected. One touched with a finger can
    /// be seen, and moving it away would let the tap miss it.
    function holdStillUnderAFinger(mind) {
        const scrollIntoView = mind.scrollIntoView;
        let isTouched = false;
        ["pointerdown", "pointerup", "pointercancel"].forEach(function (type) {
            mind.container.addEventListener(type, function (e) {
                isTouched = type === "pointerdown" && e.pointerType === "touch";
            }, true);
        });
        mind.scrollIntoView = function () {
            if (!isTouched) scrollIntoView.apply(mind, arguments);
        };
    }

    /// Where an element will be once the map has stopped gliding.
    function restingBox(mind, el) {
        const now = new DOMMatrix(getComputedStyle(mind.map).transform), rest = new DOMMatrix(mind.map.style.transform);
        const box = el.getBoundingClientRect();
        return new DOMRect(box.x + rest.e - now.e, box.y + rest.f - now.f, box.width, box.height);
    }

    /// Nodes pasted from the clipboard come from outside as well.
    async function takeInCopies(copies) {
        for (const copy of copies) {
            eachNode(copy.nodeObj, makeSafe);
            await loadIcons(copy.nodeObj);
        }
        return true;
    }

    /// Draws `data` (from `read`) in `el` and returns the map once it stands.
    async function create(el, data, editable) {
        await loadIcons(data.nodeData);
        const mind = new Core({
            el: el,
            direction: layoutOf(data),
            editable: editable,
            contextMenu: editable ? { focus: true, link: true, locale: menuTexts() } : false,
            toolBar: editable,
            keypress: editable,
            allowUndo: editable,
            newTopicName: text("New Node"),
            theme: theme(),
            imageProxy: window.trinoteMindMapImageProxy,
            before: editable ? { copyNodes: takeInCopies } : {}
        });
        followTyping(mind);
        openLinks(mind);
        holdStillUnderAFinger(mind);
        followAppearance(mind);
        mind.bus.addListener("linkDiv", function () { dress(mind); });
        await mind.init(data);
        if (editable) completeUndo(mind);
        followFirstSize(mind);
        return mind;
    }

    /// Shows newer data of the same note, keeping where the reader is and how far they zoomed.
    async function update(mind, data) {
        await loadIcons(data.nodeData);
        mind.direction = layoutOf(data);
        mind.refresh(data);
    }

    return {
        read: read, write: write, create: create, update: update, loadIcons: loadIcons, dress: dress,
        isIconClass: function (icon) { return iconClasses.has(icon); },
        remark: remark, remarkHTML: remarkHTML, safeHTML: safeHTML, storedHTML: storedHTML,
        restingBox: restingBox, openLink: openLink, post: post, ask: ask
    };
})();
