import "@excalidraw/excalidraw/index.css";
import {
  CaptureUpdateAction, Excalidraw, convertToExcalidrawElements, exportToSvg, getSceneVersion, newElementWith, restoreElements
} from "@excalidraw/excalidraw";
import { createElement, render, useEffect, useRef } from "preact/compat";

let excalidrawApi = null;
let currentSceneVersion = -1;
const SCENE_VERSION_INITIAL = -1;

/** The background colour and grid the note was last loaded or reported with, so changing either counts as an edit. */
let currentLook = "";
/** What the note's JSON has besides the parts this editor rewrites, put back on save. */
let sceneExtras = {};
/** Pictures that came from the note's attachments (titled with the picture's `fileId`), where Trilium v0.106+ keeps
 *  them. They stay there: writing them into the note's JSON as well would store each twice. */
const attachedFileIds = new Set();
let filesNeeded = null;

function postMessage(handler, body) {
  try {
    window.webkit.messageHandlers[handler].postMessage(body);
  } catch (_) {}
}

function getTheme() {
  return window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

function lookOf(appState) {
  return JSON.stringify([appState.viewBackgroundColor, !!appState.gridModeEnabled]);
}

/** The pictures the drawing uses whose data isn't here yet. */
function missingFileIds(elements, files) {
  const ids = new Set();
  elements.forEach(el => { if (el && !el.isDeleted && el.fileId && !files[el.fileId]) ids.add(el.fileId); });
  return Array.from(ids);
}

/** Asks the app for pictures kept as attachments; `canvasBridge.addFiles` answers. */
function requestFiles(ids) {
  if (!ids.length) { filesNeeded = null; return; }
  let done;
  const arrived = new Promise(resolve => { done = resolve; });
  filesNeeded = { arrived, done };
  postMessage("canvasFilesNeeded", ids);
}

function onChangeHandler(_elements, appState) {
  if (!excalidrawApi) return;
  if (currentSceneVersion !== SCENE_VERSION_INITIAL && appState) {
    const look = lookOf(appState);
    if (look !== currentLook) {
      currentLook = look;
      reportLook(appState);
      postMessage("sceneChanged", "changed");
    }
  }
  const elements = excalidrawApi.getSceneElements();
  const sceneVersion = getSceneVersion(elements);
  const isNew = currentSceneVersion === SCENE_VERSION_INITIAL || currentSceneVersion !== sceneVersion;
  const isNotInitial = currentSceneVersion !== SCENE_VERSION_INITIAL;
  if (isNew && isNotInitial) {
    currentSceneVersion = sceneVersion;
    postMessage("sceneChanged", "changed");
  }
}

// ---------------------------------------------------------------------------
// Keyboard-aware viewport: shrink the Excalidraw container when the iOS
// keyboard appears and scroll the canvas so the active text stays visible.
// ---------------------------------------------------------------------------
function setupKeyboardHandling() {
  if (!window.visualViewport) return;
  const root = document.getElementById("root");
  let fullHeight = window.innerHeight;

  function onResize() {
    const vvh = window.visualViewport.height;
    root.style.height = vvh + "px";

    if (!excalidrawApi) return;
    const keyboardOpen = vvh < fullHeight * 0.8;
    if (!keyboardOpen) return;

    requestAnimationFrame(() => {
      const ta = document.querySelector("textarea.excalidraw-wysiwyg");
      if (!ta) return;
      const rect = ta.getBoundingClientRect();
      const targetY = vvh * 0.35;
      const delta = rect.top - targetY;
      if (Math.abs(delta) < 30) return;
      const st = excalidrawApi.getAppState();
      excalidrawApi.updateScene({
        appState: { ...st, scrollY: st.scrollY - delta / st.zoom.value }
      });
    });
  }

  window.visualViewport.addEventListener("resize", onResize);
  window.addEventListener("orientationchange", () => {
    fullHeight = window.innerHeight;
  });
}

// ---------------------------------------------------------------------------
// Touch helper: make it easier to re-enter text editing mode.
// Excalidraw requires a precise second tap on a selected text element.
// We watch for taps and, when the selected element is a text element, we
// simulate a double-click to trigger edit mode reliably.
// ---------------------------------------------------------------------------
function setupTextEditHelper() {
  let lastSelectedTextId = null;
  let lastTapTime = 0;

  document.addEventListener("pointerup", (e) => {
    if (!excalidrawApi || e.pointerType !== "touch") return;
    const appState = excalidrawApi.getAppState();
    const selectedIds = Object.keys(appState.selectedElementIds || {});
    if (selectedIds.length !== 1) { lastSelectedTextId = null; return; }

    const el = excalidrawApi.getSceneElements().find(
      (el) => el.id === selectedIds[0] && el.type === "text" && !el.isDeleted
    );
    if (!el) { lastSelectedTextId = null; return; }

    const now = Date.now();
    if (el.id === lastSelectedTextId && now - lastTapTime < 600) {
      // Already selected from a prior tap — fire a synthetic dblclick so
      // Excalidraw opens its WYSIWYG text editor.
      const canvas = document.querySelector(".excalidraw canvas.interactive");
      if (canvas) {
        const dbl = new MouseEvent("dblclick", {
          bubbles: true, cancelable: true,
          clientX: e.clientX, clientY: e.clientY,
        });
        canvas.dispatchEvent(dbl);
      }
      lastSelectedTextId = null;
    } else {
      lastSelectedTextId = el.id;
      lastTapTime = now;
    }
  }, { passive: true });
}

// ---------------------------------------------------------------------------
// Notes on the canvas (canvas-note-cards.js draws them)
// ---------------------------------------------------------------------------

/** The size Trilium gives a note put on a canvas. */
const NOTE_WIDTH = 480;
const NOTE_HEIGHT = 320;
/** The part of the view a picture added to the drawing can take at most. */
const MAX_PICTURE_SHARE = 0.8;

function NoteCard({ noteId }) {
  const ref = useRef(null);
  useEffect(() => {
    const card = window.canvasNoteCards.make(noteId);
    ref.current.replaceChildren(card);
    return () => window.canvasNoteCards.discard(card);
  }, [noteId]);
  return createElement("div", { ref, style: { width: "100%", height: "100%" } });
}

/** `true` for a link to a note; `undefined` leaves other links to Excalidraw's own list of sites. */
function validateEmbeddable(link) {
  return window.canvasNoteCards.noteIdOf(link) ? true : undefined;
}

function renderEmbeddable(element) {
  const noteId = window.canvasNoteCards.noteIdOf(element.link);
  return noteId ? createElement(NoteCard, { key: noteId, noteId }) : null;
}

function onLinkOpen(element, event) {
  if (!element.link) return;
  event.preventDefault();
  postMessage("canvasOpenLink", element.link);
}

function viewCenter() {
  const { width, height, scrollX, scrollY, zoom } = excalidrawApi.getAppState();
  return { x: width / 2 / zoom.value - scrollX, y: height / 2 / zoom.value - scrollY };
}

/** Adds elements to the drawing, selected and in view, as one step to undo. */
function addElements(elements) {
  excalidrawApi.updateScene({
    elements: [...excalidrawApi.getSceneElements(), ...elements],
    appState: { selectedElementIds: Object.fromEntries(elements.map(({ id }) => [id, true])) },
    captureUpdate: CaptureUpdateAction.IMMEDIATELY
  });
  const { width, height, zoom } = excalidrawApi.getAppState();
  if (elements.some(el => el.width * zoom.value > width || el.height * zoom.value > height)) {
    excalidrawApi.scrollToContent(elements, { fitToViewport: true, viewportZoomFactor: 0.8, animate: true });
  }
}

async function pictureElement(noteId, { dataURL, mimeType, extension }) {
  const image = new Image();
  image.src = dataURL;
  await image.decode();
  const { width: viewWidth, height: viewHeight, zoom } = excalidrawApi.getAppState();
  const natural = { width: image.naturalWidth || 300, height: image.naturalHeight || 300 };
  const scale = Math.min(
    1,
    viewWidth / zoom.value * MAX_PICTURE_SHARE / natural.width,
    viewHeight / zoom.value * MAX_PICTURE_SHARE / natural.height
  );
  const width = natural.width * scale, height = natural.height * scale;
  const { x, y } = viewCenter();
  const fileId = Array.from(crypto.getRandomValues(new Uint8Array(10)), b => b.toString(16).padStart(2, "0")).join("") + "." + extension;
  excalidrawApi.addFiles([{ id: fileId, mimeType, dataURL, created: Date.now() }]);
  return convertToExcalidrawElements([{
    type: "image", fileId, status: "saved", x: x - width / 2, y: y - height / 2, width, height, link: `root/${noteId}`
  }])[0];
}

// ---------------------------------------------------------------------------
// Library. Trilium keeps each item as an attachment of the canvas note, titled with the item's id and name.
// ---------------------------------------------------------------------------

/** The library as the app last had it: item id → attachment title. */
let knownLibrary = new Map();

const libraryTitle = (item) => `${item.id}${item.name}`;

function onLibraryChange(items) {
  const now = new Map(items.map(item => [item.id, libraryTitle(item)]));
  const same = now.size === knownLibrary.size && [...now].every(([id, title]) => knownLibrary.get(id) === title);
  if (same) return;
  knownLibrary = now;
  postMessage("canvasLibraryChanged", items.map(item => ({ title: libraryTitle(item), json: JSON.stringify(item) })));
}

/** Excalidraw's link to its public libraries would leave the app; Trinote lists them itself. */
function interceptLibraryLink(event) {
  const link = event.target.closest?.('a[href^="https://libraries.excalidraw.com"]');
  if (!link) return;
  event.preventDefault();
  event.stopPropagation();
  postMessage("canvasBrowseLibraries", "browse");
}

function reportLook(appState) {
  postMessage("canvasLook", { background: appState.viewBackgroundColor || "transparent", grid: !!appState.gridModeEnabled });
}

function App() {
  return createElement("div", { className: "excalidraw-wrapper", style: { width: "100%", height: "100%" }, onClickCapture: interceptLibraryLink },
    createElement(Excalidraw, {
      langCode: window.TRINOTE_CANVAS_LANGUAGE || "en",
      theme: getTheme(),
      onChange: onChangeHandler,
      zenModeEnabled: false,
      isCollaborating: false,
      detectScroll: false,
      handleKeyboardGlobally: false,
      autoFocus: true,
      onLinkOpen,
      validateEmbeddable,
      renderEmbeddable,
      onLibraryChange,
      excalidrawAPI: (api) => {
        excalidrawApi = api;
        setupKeyboardHandling();
        setupTextEditHelper();
        postMessage("canvasReady", "ready");
      },
      UIOptions: {
        canvasActions: {
          saveToActiveFile: false,
          export: false
        }
      }
    })
  );
}

window.canvasBridge = {
  loadScene(jsonString) {
    if (!excalidrawApi) return;
    try {
      const data = JSON.parse(jsonString);
      const elements = data.elements || [];

      // The desktop's scroll and zoom don't fit a phone's screen, so the drawing is scrolled to instead. Without a
      // saved background the canvas is see-through, as in Trilium.
      const saved = data.appState || {};
      const appState = {
        theme: getTheme(),
        viewBackgroundColor: saved.viewBackgroundColor ?? "transparent",
        gridModeEnabled: saved.gridModeEnabled ?? false
      };
      const { type, version, elements: _e, files: _f, appState: _a, ...extras } = data;
      sceneExtras = extras;
      attachedFileIds.clear();

      const fileArray = [];
      const files = data.files || {};
      if (Array.isArray(files)) {
        files.forEach(f => { if (f && f.id) fileArray.push(f); });
      } else {
        for (const fileId in files) {
          fileArray.push(files[fileId]);
        }
      }

      excalidrawApi.updateScene({ elements, appState });
      excalidrawApi.addFiles(fileArray);
      excalidrawApi.history.clear();

      currentSceneVersion = getSceneVersion(excalidrawApi.getSceneElements());
      currentLook = lookOf(appState);
      reportLook(appState);
      requestFiles(missingFileIds(elements, excalidrawApi.getFiles()));

      // Center content in the viewport after a frame so layout settles
      requestAnimationFrame(() => {
        if (excalidrawApi && elements.length > 0) {
          excalidrawApi.scrollToContent(excalidrawApi.getSceneElements(), { fitToViewport: true, viewportZoomFactor: 0.85 });
        }
      });
    } catch (e) {
      console.error("loadScene error:", e);
    }
  },

  /** The note's library, as the JSON of its items. Merged, in case something was added before it arrived. */
  async setLibrary(items) {
    if (!excalidrawApi) return;
    const libraryItems = items.flatMap(json => { try { return [JSON.parse(json)]; } catch (_) { return []; } });
    knownLibrary = new Map(libraryItems.map(item => [item.id, libraryTitle(item)]));
    await excalidrawApi.updateLibrary({ libraryItems, merge: true });
  },

  /** Adds a library file (`.excalidrawlib`) and shows the library. */
  async addLibrary(text) {
    if (!excalidrawApi) return;
    await excalidrawApi.updateLibrary({
      libraryItems: new Blob([text], { type: "application/json" }), merge: true, openLibraryMenu: true, defaultStatus: "published"
    });
  },

  /** What the app's + menu offers besides notes. */
  run(command) {
    if (!excalidrawApi) return;
    switch (command) {
      case "frame":
      case "embeddable":
        excalidrawApi.setActiveTool({ type: command });
        break;
      case "mermaid":
        excalidrawApi.updateScene({ appState: { openDialog: { name: "ttd", tab: "mermaid" } } });
        break;
      case "library":
      case "search":
        excalidrawApi.toggleSidebar({ name: "default", tab: command, force: true });
        break;
      case "zoomToFit": {
        const elements = excalidrawApi.getSceneElements();
        if (elements.length) excalidrawApi.scrollToContent(elements, { fitToViewport: true, viewportZoomFactor: 0.85, animate: true });
        break;
      }
    }
  },

  /** Sets the background colour or the grid. */
  setLook(appState) {
    if (excalidrawApi) excalidrawApi.updateScene({ appState });
  },

  /** The app's answer to `canvasFilesNeeded`: the pictures it could load, as Excalidraw files. */
  addFiles(files) {
    if (excalidrawApi && files.length) {
      files.forEach(f => attachedFileIds.add(f.id));
      excalidrawApi.addFiles(files);
    }
    if (filesNeeded) { filesNeeded.done(); filesNeeded = null; }
  },

  /** Shows a note on the canvas. The picture of an image note goes in as a picture that links to it, as in Trilium. */
  async insertNote(noteId, picture) {
    if (!excalidrawApi) return;
    if (picture) {
      try {
        addElements([await pictureElement(noteId, picture)]);
        return;
      } catch (e) {
        console.error("insertNote picture error:", e);
      }
    }
    const { x, y } = viewCenter();
    // `restoreElements` fills in what `convertToExcalidrawElements` leaves out of an embeddable.
    addElements(restoreElements([{
      type: "embeddable", x: x - NOTE_WIDTH / 2, y: y - NOTE_HEIGHT / 2, width: NOTE_WIDTH, height: NOTE_HEIGHT, link: `root/${noteId}`
    }], null));
  },

  /** Links the selected elements to a note; with none selected, adds the note's title as a linked text. */
  linkNote(noteId, title) {
    if (!excalidrawApi) return;
    const link = `root/${noteId}`;
    const appState = excalidrawApi.getAppState();
    const selected = new Set(Object.keys(appState.selectedElementIds || {}).filter(id => appState.selectedElementIds[id]));
    const elements = excalidrawApi.getSceneElements();
    if (elements.some(el => selected.has(el.id))) {
      excalidrawApi.updateScene({
        elements: elements.map(el => selected.has(el.id) ? newElementWith(el, { link }) : el),
        captureUpdate: CaptureUpdateAction.IMMEDIATELY
      });
      return;
    }
    const { x, y } = viewCenter();
    const [text] = convertToExcalidrawElements([{
      type: "text", text: title || noteId, x, y, link,
      fontSize: appState.currentItemFontSize, fontFamily: appState.currentItemFontFamily, strokeColor: appState.currentItemStrokeColor
    }]);
    addElements([{ ...text, x: x - text.width / 2, y: y - text.height / 2 }]);
  },

  async getSceneData() {
    if (!excalidrawApi) return { json: "{}", svg: "" };
    // Pictures still on their way belong in the preview.
    if (filesNeeded) await Promise.race([filesNeeded.arrived, new Promise(resolve => setTimeout(resolve, 4000))]);

    const elements = excalidrawApi.getSceneElements();
    const appState = excalidrawApi.getAppState();
    const files = excalidrawApi.getFiles();

    let svgString = "";
    // Without one of its pictures the preview would be wrong everywhere it is shown, so the earlier one stays.
    if (!missingFileIds(elements, files).length) {
      try {
        const svg = await exportToSvg({
          elements,
          appState: { ...appState, exportBackground: false, exportWithDarkMode: false },
          exportPadding: previewPadding(elements),
          files
        });
        svgString = svg.outerHTML;
      } catch (e) {
        console.error("SVG export error:", e);
      }
    }

    const activeFiles = {};
    elements.forEach(element => {
      if ("fileId" in element && element.fileId && files[element.fileId] && !attachedFileIds.has(element.fileId)) {
        activeFiles[element.fileId] = files[element.fileId];
      }
    });

    const content = {
      ...sceneExtras,
      type: "excalidraw",
      version: 2,
      elements: Array.from(elements),
      files: activeFiles,
      appState: {
        scrollX: appState.scrollX,
        scrollY: appState.scrollY,
        zoom: appState.zoom,
        gridModeEnabled: !!appState.gridModeEnabled,
        viewBackgroundColor: appState.viewBackgroundColor
      }
    };

    return {
      json: JSON.stringify(content),
      svg: svgString
    };
  }
};

// Space around the drawing in the saved preview (canvas-export.svg), which is cropped to the drawing: 5% of its
// larger side, at least 16 and at most 96 units, so shapes keep clear of the preview's edge however far a large
// drawing is scaled down to fit. (Trilium's own editor uses a fixed 5.)
function previewPadding(elements) {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const el of elements) {
    if (!el || el.isDeleted) continue;
    minX = Math.min(minX, el.x, el.x + el.width);
    maxX = Math.max(maxX, el.x, el.x + el.width);
    minY = Math.min(minY, el.y, el.y + el.height);
    maxY = Math.max(maxY, el.y, el.y + el.height);
  }
  if (!isFinite(minX)) return 16;
  const size = Math.max(maxX - minX, maxY - minY);
  return Math.round(Math.min(96, Math.max(16, size * 0.05)));
}

// Expose exportToSvg for the read-only canvas viewer (canvas-viewer.html)
// which loads this same bundle but has no #root element.
window.ExcalidrawUtils = { exportToSvg, previewPadding };

const rootEl = document.getElementById("root");
if (rootEl) {
  render(createElement(App), rootEl);
}
