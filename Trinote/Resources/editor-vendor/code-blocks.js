/**
 * Code blocks in the text editor: syntax colours while typing, line numbers, wrapping, tab width and a fixed size as
 * the block (or Trilium's options) say, and a button with the block's language that asks the app for its settings.
 *
 * Trilium keeps a block's settings as `data-*` attributes and styles on its `<pre>`. The editor's schema has no place
 * for those, so `trinoteCodeAttrs` carries them (see `trinoteStashCodeAttrs` in editor.html); this file reads and
 * writes that attribute. The colours come from `vendor/code-view.js`, loaded when a note first has a code block.
 */
(function (global) {
  'use strict';

  var AUTO = 'text-x-trilium-auto';
  /** Longer blocks are coloured once typing pauses, not on every key. */
  var LIVE_LENGTH = 6000;
  var PAUSE = 350;
  /** Beyond this many wrapped lines, measuring each one would slow typing: their numbers are left out. */
  var MEASURED_LINES = 400;

  var editor = null;
  var plugin = null;
  var classes = null;
  var views = new Set();
  var detected = new WeakMap();
  var timer = null;
  var coreLoad = null;
  var display = { wrap: false, lineNumbers: false, tabWidth: 4, light: 'vs-code-light', dark: 'vs-code-dark', names: {}, labels: {} };

  // The block's stored settings

  function storedAttributes(node) {
    try {
      return JSON.parse(decodeURIComponent(node.attrs.trinoteCodeAttrs || '')) || {};
    } catch (e) {
      return {};
    }
  }

  function styleValue(style, name) {
    var match = new RegExp('(?:^|;)\\s*' + name + '\\s*:\\s*([^;]+)').exec(style || '');
    return match ? match[1].trim() : '';
  }

  /** What the app's sheet shows: the attributes on `<pre>`, with the two sizes taken out of its style. */
  function settingsOf(node) {
    var pre = storedAttributes(node).pre || {};
    return {
      wrap: pre['data-code-wrap-lines'] || '',
      lineNumbers: pre['data-code-line-numbers'] || '',
      tabWidth: pre['data-code-tab-width'] || '',
      boxSize: pre['data-box-size'] || '',
      position: pre['data-position'] || '',
      width: styleValue(pre.style, '--include-note-width'),
      height: styleValue(pre.style, '--include-note-height'),
    };
  }

  /** `trinoteCodeAttrs` with `settings` (of `settingsOf`'s shape) in place of the block's own. */
  function attributesWith(node, settings) {
    var stored = storedAttributes(node);
    var pre = Object.assign({}, stored.pre || {});
    var put = function (name, value) { if (value) pre[name] = String(value); else delete pre[name]; };
    put('data-code-wrap-lines', settings.wrap);
    put('data-code-line-numbers', settings.lineNumbers);
    put('data-code-tab-width', settings.tabWidth);
    var isFixed = settings.boxSize === 'resizable';
    var wasFixed = !!pre['data-box-size'] && pre['data-box-size'] !== 'full';
    if (isFixed) {
      // A block without a size is editable in Trilium; one with a size only when it says so.
      if (!pre['data-box-size']) pre['data-editable'] = 'true';
      pre['data-box-size'] = 'resizable';
    } else if (wasFixed) {
      // Full size and editable is what a block without these attributes is.
      if (pre['data-editable'] === 'true') { delete pre['data-box-size']; delete pre['data-editable']; }
      else pre['data-box-size'] = 'full';
    }
    if (isFixed || wasFixed) {
      put('data-position', isFixed ? settings.position : '');
      var width = isFixed ? settings.width : '';
      var height = isFixed ? settings.height : '';
      var own = settingsOf(node);
      if (width !== own.width || height !== own.height) {
        put('style', trinoteStoredStyleWith(pre.style, { '--include-note-width': width, '--include-note-height': height }));
      }
    }
    var result = Object.assign({}, stored, { pre: pre, code: stored.code || {} });
    if (!Object.keys(pre).length && !Object.keys(result.code).length && !result.rich) return null;
    return encodeURIComponent(JSON.stringify(result));
  }

  function languageLabel(name) {
    if (!name || name === AUTO) return display.labels.auto || 'Auto-detected';
    if (display.names[name]) return display.names[name];
    return name.replace(/^(?:text|application)-(?:x-)?/, '');
  }

  // Colours

  function loadCore() {
    if (global.TrinoteCode) return Promise.resolve(global.TrinoteCode);
    if (!coreLoad) {
      coreLoad = new Promise(function (resolve, reject) {
        var script = document.createElement('script');
        script.src = 'vendor/code-view.js';
        script.onload = function () { drawTheme(); resolve(global.TrinoteCode); };
        script.onerror = function () { coreLoad = null; reject(new Error('code-view.js is missing')); };
        document.head.appendChild(script);
      });
    }
    return coreLoad;
  }

  function drawTheme() {
    if (!global.TrinoteCode) return;
    var style = document.getElementById('tn-code-theme');
    if (!style) {
      style = document.createElement('style');
      style.id = 'tn-code-theme';
      document.head.appendChild(style);
    }
    style.textContent = global.TrinoteCode.pageCSS(display.light, display.dark);
  }

  /** The bundle exports neither class; the placeholder's decorations are made of both. */
  function decorationClasses() {
    var schema = editor.schema;
    var doc = schema.topNodeType.create(null, schema.nodes.paragraph.create());
    for (var i = 0; i < editor.state.plugins.length; i += 1) {
      var candidate = editor.state.plugins[i];
      if (!candidate.props || !candidate.props.decorations) continue;
      try {
        var set = candidate.props.decorations.call(candidate, { doc: doc, selection: { anchor: 1, head: 1, from: 1, to: 1, empty: true } });
        var found = set && set.find && set.find();
        if (found && found.length) return { set: set.constructor, one: found[0].constructor };
      } catch (e) {}
    }
    return null;
  }

  function codeBlocks(doc) {
    var found = [];
    doc.descendants(function (node, pos) {
      if (node.type.name === 'codeBlock') found.push({ node: node, pos: pos });
      return !node.isTextblock;
    });
    return found;
  }

  function mimeOf(node, previous) {
    var name = node.attrs.language;
    if (name && name !== AUTO) return name;
    return detected.get(node) || (previous && previous.mime) || null;
  }

  function decorationsFor(block, mime) {
    if (!mime || !global.TrinoteCode) return null;
    var pieces = global.TrinoteCode.tokens(block.node.textContent, mime, [[display.light, 'l'], [display.dark, 'd']]);
    if (!pieces) return null;
    return pieces.map(function (piece) {
      return classes.one.inline(block.pos + 1 + piece.from, block.pos + 1 + piece.to, { class: piece.classes });
    });
  }

  function nextState(tr, old, doc) {
    var forced = tr.getMeta(plugin);
    if (!tr.docChanged && !forced) return old;
    var set = tr.docChanged ? old.set.map(tr.mapping, doc) : old.set;
    var before = new Map();
    old.blocks.forEach(function (block) { before.set(tr.docChanged ? tr.mapping.map(block.pos, 1) : block.pos, block); });
    var needsPause = false;
    var blocks = codeBlocks(doc).map(function (block) {
      var previous = before.get(block.pos);
      before.delete(block.pos);
      if (previous && previous.node === block.node && !forced) return Object.assign({}, previous, { pos: block.pos });
      var mime = mimeOf(block.node, previous);
      var entry = { node: block.node, pos: block.pos, mime: mime, isCurrent: false };
      if (!forced && block.node.content.size > LIVE_LENGTH) {
        needsPause = true;
        return entry;
      }
      var decorations = decorationsFor(block, mime);
      if (decorations || !mime) {
        set = set.remove(set.find(block.pos, block.pos + block.node.nodeSize));
        if (decorations) set = set.add(doc, decorations);
      }
      entry.isCurrent = !!decorations;
      if (!decorations || (isAutomatic(block.node) && !detected.has(block.node))) needsPause = true;
      return entry;
    });
    // What was a code block and is text now.
    before.forEach(function (block, pos) {
      var end = Math.min(doc.content.size, pos + block.node.nodeSize);
      if (pos < end) set = set.remove(set.find(pos, end));
    });
    if (needsPause && !forced) colourAfterPause();
    return { set: set, blocks: blocks };
  }

  function isAutomatic(node) {
    return !node.attrs.language || node.attrs.language === AUTO;
  }

  function colourAfterPause() {
    clearTimeout(timer);
    timer = setTimeout(colourNow, PAUSE);
  }

  /** Guesses languages, loads grammars, then draws everything that isn't current. */
  function colourNow() {
    timer = null;
    loadCore().then(function (core) {
      var blocks = codeBlocks(editor.state.doc);
      return Promise.all(blocks.map(function (block) {
        var text = block.node.textContent;
        if (isAutomatic(block.node) && !detected.has(block.node)) detected.set(block.node, core.detectMime(text));
        var mime = mimeOf(block.node, null);
        return mime ? core.prepare(mime, text) : null;
      }));
    }).then(function () {
      if (editor.isDestroyed) return;
      // Redrawing the text an input method is composing would end the composition.
      if (editor.view.composing) { colourAfterPause(); return; }
      editor.view.dispatch(editor.state.tr.setMeta(plugin, true).setMeta('addToHistory', false));
    }).catch(function () {});
  }

  // The block on the page

  function flag(own, common) {
    return own === 'true' ? true : own === 'false' ? false : !!common;
  }

  function element(name, className) {
    var result = document.createElement(name);
    if (className) result.className = className;
    return result;
  }

  function numberElement(value) {
    var number = element('span');
    number.textContent = String(value);
    return number;
  }

  /**
   * div.tn-code > (div.tn-code__box > (pre > code) + gutter) + language button. The `<code>` is a block, so whatever is
   * typed lands inside it, in an empty block too.
   */
  function CodeBlockView(node, view, getPos) {
    this.node = node;
    this.view = view;
    this.getPos = getPos;
    this.dom = element('div', 'trinote-code tn-code');
    this.box = element('div', 'tn-code__box');
    this.pre = element('pre');
    this.pre.spellcheck = false;
    this.contentDOM = element('code');
    this.pre.appendChild(this.contentDOM);
    this.gutter = element('div', 'tn-code__gutter');
    this.gutter.contentEditable = 'false';
    this.gutter.setAttribute('aria-hidden', 'true');
    this.box.append(this.pre, this.gutter);
    this.button = element('button', 'tn-code__menu');
    this.button.type = 'button';
    this.button.contentEditable = 'false';
    this.label = element('span', 'tn-code__language');
    this.button.append(this.label, ' \u22EF');
    this.dom.append(this.box, this.button);

    var self = this;
    ['pointerdown', 'mousedown'].forEach(function (name) {
      self.button.addEventListener(name, function (e) { e.preventDefault(); e.stopPropagation(); });
    });
    this.button.addEventListener('click', function (e) {
      e.preventDefault();
      e.stopPropagation();
      self.openMenu();
    });
    this.pre.addEventListener('scroll', function () { self.gutter.style.transform = 'translateY(' + -self.pre.scrollTop + 'px)'; }, { passive: true });
    this.resize = new ResizeObserver(function () { if (self.isWrapped) self.drawNumbers(); });
    this.resize.observe(this.pre);
    views.add(this);
    this.draw();
  }

  CodeBlockView.prototype.openMenu = function () {
    var pos = typeof this.getPos === 'function' ? this.getPos() : null;
    if (pos == null) return;
    trinoteEditorRequest({
      action: 'codeBlockMenu', pos: pos, language: this.node.attrs.language || '', text: this.node.textContent,
      settings: settingsOf(this.node),
    });
  };

  CodeBlockView.prototype.draw = function () {
    var settings = settingsOf(this.node);
    this.isWrapped = flag(settings.wrap, display.wrap);
    this.hasNumbers = flag(settings.lineNumbers, display.lineNumbers);
    var isFixed = !!settings.boxSize && settings.boxSize !== 'full';
    this.dom.classList.toggle('tn-code--wrap', this.isWrapped);
    this.dom.classList.toggle('tn-code--numbers', this.hasNumbers);
    this.dom.classList.toggle('tn-code--fixed', isFixed);
    if (isFixed && settings.position) this.dom.dataset.position = settings.position;
    else delete this.dom.dataset.position;
    this.dom.style.setProperty('--trinote-code-tab', String(parseInt(settings.tabWidth, 10) || display.tabWidth || 4));
    this.dom.style.setProperty('--include-note-width', isFixed ? settings.width : '');
    this.dom.style.setProperty('--include-note-height', isFixed ? settings.height : '');
    var name = languageLabel(this.node.attrs.language);
    this.label.textContent = name;
    this.button.setAttribute('aria-label', (display.labels.options || 'Code block options') + ', ' + name);
    this.drawNumbers();
  };

  CodeBlockView.prototype.drawNumbers = function () {
    var gutter = this.gutter;
    var shown = gutter.childElementCount;
    if (!this.hasNumbers) { gutter.replaceChildren(); return; }
    var lines = this.node.textContent.split('\n');
    this.dom.style.setProperty('--trinote-code-digits', String(String(lines.length).length));
    if (!this.isWrapped) {
      if (this.hasPlacedNumbers) { gutter.replaceChildren(); shown = 0; }
      this.hasPlacedNumbers = false;
      while (shown > lines.length) { gutter.lastElementChild.remove(); shown -= 1; }
      while (shown < lines.length) { shown += 1; gutter.appendChild(numberElement(shown)); }
      return;
    }
    this.hasPlacedNumbers = true;
    if (lines.length > MEASURED_LINES) { gutter.replaceChildren(); return; }
    var self = this;
    cancelAnimationFrame(this.frame);
    // Where each line begins is known only once the text is laid out.
    this.frame = requestAnimationFrame(function () {
      var start = typeof self.getPos === 'function' ? self.getPos() : null;
      if (start == null || !self.dom.isConnected) return;
      var top = self.pre.getBoundingClientRect().top - self.pre.scrollTop;
      var numbers = document.createDocumentFragment();
      var offset = start + 1;
      try {
        lines.forEach(function (line, index) {
          var number = numberElement(index + 1);
          var place = self.view.coordsAtPos(offset, 1);
          number.style.top = ((place.top + place.bottom) / 2 - top) + 'px';
          numbers.appendChild(number);
          offset += line.length + 1;
        });
      } catch (e) { return; }
      gutter.replaceChildren(numbers);
    });
  };

  CodeBlockView.prototype.update = function (node) {
    if (node.type !== this.node.type) return false;
    var previous = this.node;
    this.node = node;
    if (previous.attrs !== node.attrs) this.draw();
    else if (previous !== node && this.hasNumbers) this.drawNumbers();
    return true;
  };

  CodeBlockView.prototype.stopEvent = function (event) { return this.button.contains(event.target); };

  /** Only what this view draws itself is kept from the editor. A change beside the code must never be: the page would
   *  show text that isn't in the note. */
  CodeBlockView.prototype.ignoreMutation = function (mutation) {
    if (mutation.type === 'selection') return false;
    if (this.dom.contains(this.contentDOM) && this.contentDOM.contains(mutation.target)) return false;
    if (mutation.type === 'attributes' || this.gutter.contains(mutation.target) || this.button.contains(mutation.target)) return true;
    return !this.takeStrayText();
  };

  /**
   * An editing command that splits the block, or puts text beside the code, changes the page around the `<code>`, which
   * is all the editor reads. That text goes back into the code: a piece in an element of its own as a line. Returns
   * whether there was any.
   */
  CodeBlockView.prototype.takeStrayText = function () {
    var selection = this.view.dom.ownerDocument.getSelection();
    var anchor = selection && selection.isCollapsed ? { node: selection.anchorNode, offset: selection.anchorOffset } : null;
    var code = this.contentDOM;
    var found = false;
    if (!this.pre.contains(code)) { this.pre.prepend(code); found = true; }
    if (!this.box.contains(this.pre)) { this.box.prepend(this.pre); found = true; }
    if (!this.dom.contains(this.box)) { this.dom.prepend(this.box); found = true; }
    var own = [code, this.pre, this.box, this.gutter, this.button];
    var strays = [];
    [this.dom, this.box, this.pre].forEach(function (parent) {
      Array.from(parent.childNodes).forEach(function (child) { if (own.indexOf(child) < 0) strays.push(child); });
    });
    // In the order they stand on the page, those after the code first, so that each lands behind the one before it.
    var isAfter = function (node) { return !!(code.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING); };
    strays.sort(function (a, b) { return a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1; });
    var before = strays.filter(function (node) { return !isAfter(node); }).reverse();
    strays.filter(isAfter).concat(before).forEach(function (stray) {
      var goesAfter = before.indexOf(stray) < 0;
      found = true;
      stray.remove();
      if (stray.nodeType === 1) stray.querySelectorAll('.tn-code__gutter, .tn-code__menu').forEach(function (copy) { copy.remove(); });
      if (!stray.textContent && stray.nodeName === 'BR') return;
      var isLine = stray.nodeType === 1 && /^(?:PRE|DIV|CODE|P)$/.test(stray.nodeName);
      var pieces = [stray];
      if (isLine) pieces.splice(goesAfter ? 0 : 1, 0, document.createTextNode('\n'));
      if (goesAfter) {
        // The line break that holds an empty last line open isn't text.
        Array.from(code.querySelectorAll('br')).forEach(function (br) { br.remove(); });
        code.append.apply(code, pieces);
      } else {
        code.prepend.apply(code, pieces);
      }
    });
    if (!found) return false;
    if (anchor && anchor.node && code.contains(anchor.node)) selection.collapse(anchor.node, anchor.offset);
    forgetReturnKey(this.view);
    return true;
  };

  CodeBlockView.prototype.destroy = function () {
    cancelAnimationFrame(this.frame);
    this.resize.disconnect();
    views.delete(this);
  };

  // Typing

  function isCode(node) { return node.type.name === 'codeBlock'; }

  /** ProseMirror remembers a Return key on iOS and carries it out itself a moment later; this one has been dealt with. */
  function forgetReturnKey(view) {
    if (!view.input) return;
    view.input.lastIOSEnter = 0;
    clearTimeout(view.input.lastIOSEnterFallbackTimeout);
  }

  /**
   * Return in a code block: a new line that starts as far in as the one above. A third Return at the end of a block
   * takes the two empty lines back and goes on in a paragraph below, unless `always` (Shift+Return).
   */
  function newLine(view, always) {
    var tr = view.state.tr;
    if (!tr.selection.empty) tr.deleteSelection();
    var $at = tr.selection.$from;
    if (!isCode($at.parent)) { view.dispatch(tr.scrollIntoView()); return; }
    var text = $at.parent.textContent;
    var offset = $at.parentOffset;
    var blank = !always && offset === text.length && /\n[ \t]*\n[ \t]*$/.exec(text);
    if (blank) {
      var container = $at.node(-1);
      var index = $at.indexAfter(-1);
      var paragraph = view.state.schema.nodes.paragraph;
      if (container.canReplaceWith(index, index, paragraph)) {
        tr.delete($at.pos - blank[0].length, $at.pos);
        var below = tr.selection.$from.after();
        tr.insert(below, paragraph.create());
        tr.setSelection(tr.selection.constructor.near(tr.doc.resolve(below + 1)));
        view.dispatch(tr.scrollIntoView());
        return;
      }
    }
    var line = text.slice(text.lastIndexOf('\n', offset - 1) + 1, offset);
    tr.insertText('\n' + /^[ \t]*/.exec(line)[0]);
    view.dispatch(tr.scrollIntoView());
  }

  /** What the page still has to tell the editor, so the state is what the person sees. */
  function settle(view) {
    if (view.domObserver && view.domObserver.forceFlush) view.domObserver.forceFlush();
  }

  function onKeyDown(view, event) {
    if (event.key !== 'Enter' || event.ctrlKey || event.altKey || event.metaKey) return false;
    // The Return that ends a composition belongs to the input method.
    if (event.isComposing || event.keyCode === 229 || view.composing || !view.editable) return false;
    settle(view);
    if (!isCode(view.state.selection.$from.parent)) return false;
    event.preventDefault();
    newLine(view, event.shiftKey);
    return true;
  }

  /** Line breaks that come without a key: dictation, other keyboards, text replacements. */
  function onBeforeInput(view, event) {
    if (event.isComposing || view.composing || !view.editable || !/^insert/.test(event.inputType || '')) return false;
    var breaksLine = event.inputType === 'insertParagraph' || event.inputType === 'insertLineBreak';
    if (!breaksLine && !/[\r\n]/.test(event.data || '')) return false;
    settle(view);
    if (!isCode(view.state.selection.$from.parent)) return false;
    event.preventDefault();
    if (breaksLine) newLine(view, event.inputType === 'insertLineBreak');
    else view.dispatch(view.state.tr.insertText(event.data.replace(/\r\n?/g, '\n')).scrollIntoView());
    return true;
  }

  /** iOS types curly quotes and long dashes, which are errors in code. */
  function plainPunctuation(text) {
    return text.replace(/[\u201C\u201D\u201E\u00AB\u00BB]/g, '"').replace(/[\u2018\u2019\u201A]/g, "'")
      .replace(/\u2014/g, '--').replace(/\u2013/g, '-');
  }

  function onTextInput(view, from, to, text) {
    if (view.composing || !isCode(view.state.doc.resolve(from).parent)) return false;
    var plain = plainPunctuation(text);
    if (plain === text) return false;
    view.dispatch(view.state.tr.insertText(plain, from, to).scrollIntoView());
    return true;
  }

  /** Keeps the caret out from under the line numbers and off the edge of a line longer than the block. */
  function showCaret(view) {
    var $head = view.state.selection.$head;
    if (!isCode($head.parent) || !view.hasFocus()) return;
    var own = Array.from(views).find(function (candidate) { return candidate.getPos() === $head.before(); });
    if (!own || own.isWrapped) return;
    var caret;
    try { caret = view.coordsAtPos($head.pos); } catch (e) { return; }
    var pre = own.pre.getBoundingClientRect();
    var left = pre.left + (own.hasNumbers ? own.gutter.offsetWidth : 0) + 10;
    var right = pre.right - 12;
    if (caret.left < left) own.pre.scrollLeft -= left - caret.left;
    else if (caret.left > right) own.pre.scrollLeft += caret.left - right;
  }

  // The toolbar's button

  /** The blocks of text the selection touches, with their places. */
  function chosenBlocks(state) {
    var blocks = [];
    state.doc.nodesBetween(state.selection.from, state.selection.to, function (node, pos) {
      if (node.isTextblock) blocks.push({ node: node, pos: pos });
      return !node.isTextblock;
    });
    return blocks;
  }

  /** As Trilium's button: a code block becomes a paragraph for each line; chosen paragraphs become one block, each a line. */
  function toggle(tr, state) {
    var schema = state.schema;
    var blocks = chosenBlocks(state);
    if (!blocks.length) return false;
    var near = function (pos) { return tr.selection.constructor.near(tr.doc.resolve(Math.min(pos, tr.doc.content.size))); };
    if (blocks.every(function (block) { return isCode(block.node); })) {
      var head = state.selection.head;
      var caret = null;
      blocks.slice().reverse().forEach(function (block) {
        var lines = block.node.textContent.split('\n');
        tr.replaceWith(block.pos, block.pos + block.node.nodeSize, lines.map(function (line) {
          return schema.nodes.paragraph.create(null, line ? schema.text(line) : null);
        }));
        if (head < block.pos || head > block.pos + block.node.nodeSize) return;
        // Each line before the caret now has the end of its paragraph and the start of the next where its break was.
        var offset = head - block.pos - 1;
        caret = { pos: block.pos + 1 + offset + (block.node.textContent.slice(0, offset).match(/\n/g) || []).length };
        caret.step = tr.steps.length;
      });
      if (caret) tr.setSelection(near(tr.mapping.slice(caret.step).map(caret.pos)));
      return true;
    }
    tr.setBlockType(state.selection.from, state.selection.to, schema.nodes.codeBlock, function (node) {
      return isCode(node) ? node.attrs : null;
    });
    // From the end, so the places of the earlier ones hold.
    for (var i = blocks.length - 1; i > 0; i -= 1) {
      var at = tr.mapping.map(blocks[i].pos, -1);
      var $at = tr.doc.resolve(at);
      if (!$at.nodeBefore || !$at.nodeAfter || !isCode($at.nodeBefore) || !isCode($at.nodeAfter)) continue;
      if (blocks[i - 1].pos + blocks[i - 1].node.nodeSize !== blocks[i].pos) continue;
      tr.insertText('\n', at - 1).join(at + 1);
    }
    return true;
  }

  // What editor.html uses

  global.trinoteCodeBlocks = {
    install: function (value) {
      editor = value;
      classes = decorationClasses();
      var PluginClass = editor.state.plugins[0] && editor.state.plugins[0].constructor;
      if (!classes || !PluginClass) return false;
      plugin = new PluginClass({
        state: {
          init: function (_, state) { return { set: classes.set.create(state.doc, []), blocks: [] }; },
          apply: function (tr, old, oldState, newState) { return nextState(tr, old, newState.doc); },
        },
        props: {
          decorations: function (state) { return plugin.getState(state).set; },
          nodeViews: { codeBlock: function (node, view, getPos) { return new CodeBlockView(node, view, getPos); } },
          // Return is handled before ProseMirror sees it: on iOS it lets the page split the block and only then asks
          // what should have happened, which loses the text before the caret of a block with a view of its own.
          handleDOMEvents: { keydown: onKeyDown, beforeinput: onBeforeInput },
          handleKeyDown: function (view, event) {
            if ((event.metaKey || event.ctrlKey) && event.altKey && event.code === 'KeyC') { global.trinoteCodeBlocks.toggle(); return true; }
            if (event.key !== 'Enter' || event.ctrlKey || event.altKey || event.metaKey) return false;
            if (!isCode(view.state.selection.$from.parent)) return false;
            newLine(view, event.shiftKey);
            return true;
          },
          handleTextInput: onTextInput,
        },
        view: function () {
          return {
            update: function (view, previous) {
              if (previous.doc === view.state.doc && previous.selection.eq(view.state.selection)) return;
              if (isCode(view.state.selection.$head.parent)) requestAnimationFrame(function () { if (!view.isDestroyed) showCaret(view); });
            },
          };
        },
      });
      // First, so that no other plugin takes Return in a code block for its own.
      editor.registerPlugin(plugin, function (own, others) { return [own].concat(others); });
      return true;
    },
    /** The toolbar's Code Block button. */
    toggle: function () {
      return editor.chain().focus().command(function (props) { return toggle(props.tr, props.state); }).run();
    },
    /** The app's settings for code: Trilium's options, the device's themes and the languages' names. */
    configure: function (config) {
      display = Object.assign({}, display, config);
      drawTheme();
      views.forEach(function (view) { view.draw(); });
      if (views.size) colourNow();
    },
    /** From the block's sheet. `language` is a code block language, `''` for Auto-detected. */
    setLanguage: function (pos, language) {
      var node = editor.state.doc.nodeAt(pos);
      if (!node || node.type.name !== 'codeBlock') return;
      editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, Object.assign({}, node.attrs, { language: language || AUTO })));
    },
    setSettings: function (pos, settings) {
      var node = editor.state.doc.nodeAt(pos);
      if (!node || node.type.name !== 'codeBlock') return;
      var stored = attributesWith(node, settings);
      if (stored === (node.attrs.trinoteCodeAttrs || null)) return;
      editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, Object.assign({}, node.attrs, { trinoteCodeAttrs: stored })));
    },
  };
})(window);
