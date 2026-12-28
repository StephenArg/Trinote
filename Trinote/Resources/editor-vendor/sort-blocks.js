/**
 * Sorts what the selection is in, as Trilium's Sort does: the items of a list (each with the items under it), several
 * selected blocks, or, from a caret in a table, its rows. Uses `trinoteAutoSort` for the order.
 */
(function (global) {
  'use strict';

  var LISTS = ['bulletList', 'orderedList', 'taskList'];
  var ITEMS = ['listItem', 'taskItem'];

  function isList(node) { return LISTS.indexOf(node.type.name) !== -1; }

  /** The children `first`…`last` of `parent` (whose content starts at `start`) that a sort reorders, or null. */
  function target(state) {
    var from = state.selection.$from;
    var to = state.selection.$to;
    var shared = state.selection.empty ? from.depth : from.sharedDepth(to.pos);
    var node = from.node(shared);
    var first = from.index(shared);
    // A selection that ends at the very start of a block doesn't hold it.
    var last = to.depth > shared ? to.index(shared) : Math.max(first, to.indexAfter(shared) - 1);
    if (!isList(node) && !node.isTextblock && last > first && ITEMS.indexOf(node.type.name) === -1 && !state.selection.empty) {
      if (node.type.name === 'tableRow' || node.type.name === 'table') return { kind: 'rows' };
      for (var i = first; i <= last; i += 1) if (isList(node.child(i))) return null;
      return { kind: 'blocks', parent: node, start: from.start(shared), first: first, last: last };
    }
    if (isList(node) && last > first) return { kind: 'listItems', parent: node, start: from.start(shared), first: first, last: last };
    // A caret, or a selection inside one item: every item of its list.
    for (var depth = shared; depth > 0; depth -= 1) {
      var ancestor = from.node(depth);
      if (isList(ancestor)) {
        return ancestor.childCount > 1
          ? { kind: 'listItems', parent: ancestor, start: from.start(depth), first: 0, last: ancestor.childCount - 1 } : null;
      }
      if (ancestor.type.name === 'table') return { kind: 'rows' };
    }
    return null;
  }

  /** The text a block sorts by: that of the first block of text in it. */
  function sortText(block) {
    if (block.isTextblock) return block.textBetween(0, block.content.size, ' ', ' ');
    var text = null;
    block.descendants(function (node) {
      if (text === null && node.isTextblock) text = node.textBetween(0, node.content.size, ' ', ' ');
      return text === null;
    });
    return text || (block.attrs && block.attrs.captionText) || '';
  }

  global.trinoteSortBlocks = {
    canSort: function (state) { return target(state) !== null; },
    /** Returns false when nothing can be sorted here. `sortRows` sorts the table around the caret. */
    sort: function (editor, isDescending, sortRows) {
      var state = editor.state;
      var found = target(state);
      if (!found) return false;
      if (found.kind === 'rows') { sortRows(isDescending); return true; }
      var units = [];
      var at = found.start;
      for (var i = 0; i <= found.last; i += 1) {
        var child = found.parent.child(i);
        if (i >= found.first) units.push({ node: child, from: at, text: sortText(child) });
        at += child.nodeSize;
      }
      var begin = units[0].from;
      var sorted = global.trinoteAutoSort(units, function (unit) { return unit.text; }, { locale: navigator.language, isDescending: !!isDescending });
      if (sorted.every(function (unit, index) { return unit === units[index]; })) return true;

      var selection = state.selection;
      var tr = state.tr.replaceWith(begin, at, sorted.map(function (unit) { return unit.node; }));
      // A caret moves with its block; a selection covers what was sorted.
      var caret = begin;
      if (selection.empty) {
        var home = units.filter(function (unit) { return selection.from >= unit.from && selection.from <= unit.from + unit.node.nodeSize; }).pop();
        var place = begin;
        sorted.some(function (unit) { if (unit === home) return true; place += unit.node.nodeSize; return false; });
        caret = place + (selection.from - home.from);
      }
      editor.view.dispatch(tr);
      try {
        editor.commands.setTextSelection(selection.empty ? caret : { from: begin + 1, to: at - 1 });
      } catch (e) {}
      return true;
    },
  };
})(window);
