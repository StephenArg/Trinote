// Notes shown on a canvas: the cards over embeddables that point at a Trilium note (`root/<noteId>`), and, in the
// reading view, the links of the exported picture. Shared by canvas-editor.html, canvas-viewer.html and the page
// CanvasSVGWebView builds. The app describes the notes: this file asks with `canvasNotesNeeded` and is answered with
// `canvasNoteCards.show`. A note's own HTML only ever goes into a sandboxed frame, where nothing can run.
window.canvasNoteCards = (() => {
  /** Note id → what the app said about it: { noteId, title, icon, body, message }. */
  const known = new Map();
  const asked = new Set();
  /** Cards on the page, by note id. */
  const shown = new Map();
  let waiting = [];

  const style = document.createElement("style");
  style.textContent = `
    .canvas-note-card { width: 100%; height: 100%; display: flex; flex-direction: column; overflow: hidden;
      box-sizing: border-box; text-align: start; background: #fff; color: #1c1c1e; font: 15px -apple-system, system-ui, sans-serif; }
    .canvas-note-card__title { flex: none; display: flex; align-items: center; gap: 6px; padding: 7px 10px;
      font-weight: 600; border-bottom: 1px solid rgba(128, 128, 128, 0.28); }
    .canvas-note-card__title > span:last-child { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .canvas-note-card__title .tn-icon { flex: none; opacity: 0.7; }
    .canvas-note-card iframe { flex: 1; width: 100%; min-height: 0; border: 0; background: transparent; }
    .canvas-note-card__message { margin: auto; padding: 12px 18px; text-align: center; opacity: 0.6; }
    @media (prefers-color-scheme: dark) { .canvas-note-card { background: #1c1c1e; color: #f2f2f7; color-scheme: dark; } }
    .canvas-note-layer { position: absolute; transform-origin: 0 0; pointer-events: none; }
    .canvas-note-layer > * { position: absolute; pointer-events: auto; }
    .canvas-note-layer iframe { pointer-events: none; }
    .canvas-link-badge { width: calc(18px / var(--fit)); height: calc(18px / var(--fit)); padding: 0; border: 0;
      background: none; color: #3478c6; margin: calc(-19px / var(--fit)) 0 0 calc(1px / var(--fit)); }
    .canvas-link-badge svg { width: 100% !important; height: 100% !important; filter: none !important; }
    @media (prefers-color-scheme: dark) { .canvas-link-badge { color: #7db4f0; } }
  `;
  const iconStyle = document.createElement("style");
  document.head.append(style, iconStyle);

  function post(handler, body) {
    try { window.webkit.messageHandlers[handler].postMessage(body); } catch (_) {}
  }

  /** The note a link names (`root/<noteId>`, `#root/<path>/<noteId>`), or null for any other link. */
  function noteIdOf(link) {
    const match = /^#?root\/(?:[^?#]*\/)?([^/?#]+)\/?(?:[?#].*)?$/.exec((link || "").trim());
    return match ? match[1] : null;
  }

  function ask(noteId) {
    if (asked.has(noteId)) return;
    asked.add(noteId);
    if (!waiting.length) {
      queueMicrotask(() => { const ids = waiting; waiting = []; post("canvasNotesNeeded", ids); });
    }
    waiting.push(noteId);
  }

  function fill(card) {
    const note = known.get(card.dataset.noteId);
    card.replaceChildren();
    if (!note) return;
    const title = document.createElement("div");
    title.className = "canvas-note-card__title";
    if (note.icon) {
      const icon = document.createElement("span");
      icon.className = "tn-icon " + note.icon;
      title.append(icon);
    }
    const text = document.createElement("span");
    text.textContent = note.title;
    title.append(text);
    card.append(title);
    if (note.body) {
      const frame = document.createElement("iframe");
      frame.setAttribute("sandbox", "");
      frame.title = note.title;
      frame.srcdoc = note.body;
      card.append(frame);
    } else if (note.message) {
      const message = document.createElement("div");
      message.className = "canvas-note-card__message";
      message.textContent = note.message;
      card.append(message);
    }
  }

  /** A card that shows the note, once the app has described it. */
  function make(noteId) {
    const card = document.createElement("div");
    card.className = "canvas-note-card";
    card.dataset.noteId = noteId;
    if (!shown.has(noteId)) shown.set(noteId, new Set());
    shown.get(noteId).add(card);
    fill(card);
    ask(noteId);
    return card;
  }

  function discard(card) {
    shown.get(card.dataset.noteId)?.delete(card);
  }

  function show(notes, iconCSS) {
    if (iconCSS) iconStyle.textContent += "\n" + iconCSS;
    notes.forEach(note => {
      known.set(note.noteId, note);
      shown.get(note.noteId)?.forEach(fill);
    });
  }

  // -------------------------------------------------------------------------
  // Reading view: the exported picture
  // -------------------------------------------------------------------------

  const LINK_ICON = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6M15 3h6v6M10 14 21 3"/></svg>`;

  /** Where a linked element of the picture is, from the transform Excalidraw writes: translate(x y) rotate(° cx cy). */
  function placeOf(link) {
    const transform = link.querySelector("g[transform]")?.getAttribute("transform") || "";
    const match = /translate\(\s*([-\d.e]+)[ ,]+([-\d.e]+)\s*\)\s*rotate\(\s*([-\d.e]+)[ ,]+([-\d.e]+)[ ,]+([-\d.e]+)\s*\)/.exec(transform);
    if (!match) return null;
    const [x, y, angle, cx, cy] = match.slice(1).map(Number);
    return { x, y, angle, width: 2 * cx, height: 2 * cy };
  }

  function linkOf(element) {
    return element.getAttribute("href") || element.getAttributeNS("http://www.w3.org/1999/xlink", "href") || "";
  }

  /** Shows the notes embedded in an exported picture, marks its links and makes both open. */
  function decorate(svg) {
    const box = svg.viewBox?.baseVal;
    if (!box || !box.width) return;
    const links = Array.from(svg.querySelectorAll("a")).filter(a => linkOf(a) && !a.parentElement.closest("a"));
    if (!links.length) return;

    const holder = document.createElement("div");
    holder.style.position = "relative";
    const layer = document.createElement("div");
    layer.className = "canvas-note-layer";
    layer.style.width = box.width + "px";
    layer.style.height = box.height + "px";
    svg.replaceWith(holder);
    holder.append(svg, layer);

    links.forEach(link => {
      const href = linkOf(link);
      const place = placeOf(link);
      if (!place) return;
      const x = place.x - box.x, y = place.y - box.y;
      const noteId = noteIdOf(href);
      // An embeddable is exported as its frame, a label with the link, and an inner link in its place.
      if (noteId && link.querySelector("a[target]")) {
        link.querySelectorAll(":scope > g").forEach(g => { if (g.querySelector("text")) g.style.display = "none"; });
        const card = make(noteId);
        card.dataset.link = href;
        card.setAttribute("role", "link");
        // Inside the frame's outline.
        Object.assign(card.style, {
          left: x + 1 + "px", top: y + 1 + "px", width: place.width - 2 + "px", height: place.height - 2 + "px",
          transform: `rotate(${place.angle}deg)`
        });
        layer.append(card);
        return;
      }
      const badge = document.createElement("button");
      badge.className = "canvas-link-badge";
      badge.dataset.link = href;
      badge.setAttribute("aria-label", href);
      badge.innerHTML = LINK_ICON;
      const turn = place.angle * Math.PI / 180;
      const dx = place.width / 2, dy = -place.height / 2;
      badge.style.left = x + dx + dx * Math.cos(turn) - dy * Math.sin(turn) + "px";
      badge.style.top = y - dy + dx * Math.sin(turn) + dy * Math.cos(turn) + "px";
      layer.append(badge);
    });

    const fit = () => {
      const picture = svg.getBoundingClientRect(), frame = holder.getBoundingClientRect();
      const scale = picture.width / box.width;
      if (!scale) return;
      layer.style.left = picture.left - frame.left + "px";
      layer.style.top = picture.top - frame.top + "px";
      layer.style.transform = `scale(${scale})`;
      layer.style.setProperty("--fit", scale);
    };
    new ResizeObserver(fit).observe(holder);
    fit();

    holder.addEventListener("click", event => {
      event.preventDefault();
      const target = event.target.closest("[data-link]");
      const inPicture = target ? null : event.target.closest("a") && links.find(link => link.contains(event.target));
      const link = target?.dataset.link || linkOf(inPicture || linkAt(event.clientX, event.clientY) || svg);
      if (link) post("canvasOpenLink", link);
    });

    /** The smallest linked element around a point: a shape without a fill is hit only on its outline otherwise. */
    function linkAt(x, y) {
      let found = null, foundArea = Infinity;
      links.forEach(link => {
        const r = link.getBoundingClientRect();
        const area = r.width * r.height;
        if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom && area < foundArea) { found = link; foundArea = area; }
      });
      return found;
    }
  }

  return { noteIdOf, make, discard, show, decorate };
})();
