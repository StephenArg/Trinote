/** The layout of the code blocks in a reading view. The colours come from `pageCSS`. */
export const PAGE_CSS = `
.trinote-code { position: relative; margin: 1em 0; max-width: 100%; }
li > .trinote-code, td > .trinote-code, th > .trinote-code { margin: 0.5em 0; }
.trinote-code > pre {
  margin: 0; padding: 12px; box-sizing: border-box; max-width: 100%;
  background: var(--trinote-code-background); color: var(--trinote-code-text);
  border: 1px solid var(--border, rgba(128,128,128,0.25)); border-radius: 8px;
  font-family: ui-monospace, Menlo, monospace; line-height: 1.5; tab-size: var(--trinote-code-tab, 4); direction: ltr; text-align: left;
}
.trinote-code > pre > code {
  display: block; box-sizing: border-box; background: none; color: inherit; font-family: inherit; padding: 0;
  padding-left: var(--trinote-code-gutter-width, 0px);
}
.trinote-code:not(.trinote-code--wrap) > pre > code { width: max-content; min-width: 100%; }
.trinote-code--copy:not(.trinote-code--wrap) > pre > code { padding-right: 34px; }
.trinote-code--wrap > pre { white-space: pre-wrap; overflow-wrap: anywhere; }
.trinote-code--copy.trinote-code--wrap > pre > code::before { content: ""; float: right; width: 28px; height: 1.5em; }
.trinote-code--folds { --trinote-code-gutter-width: 8px; }
.trinote-code--numbers { --trinote-code-gutter-width: calc(var(--trinote-code-digits, 1) * 1ch + 20px); }
.trinote-code__line {
  display: inline-block; box-sizing: border-box; position: relative; vertical-align: top; height: 1.5em;
  width: var(--trinote-code-gutter-width); margin-left: calc(-1 * var(--trinote-code-gutter-width));
  color: var(--trinote-code-gutter); -webkit-user-select: none; user-select: none;
  -webkit-tap-highlight-color: transparent;
}
.trinote-code--numbers .trinote-code__line { padding-right: 20px; text-align: right; }
.trinote-code--numbers .trinote-code__line::before { content: attr(data-line); }
.trinote-code__line--fold { cursor: pointer; }
.trinote-code__line--fold::after {
  content: ""; position: absolute; right: 7px; top: calc(0.75em - 4px); width: 5px; height: 5px;
  border-right: 1.5px solid currentColor; border-bottom: 1.5px solid currentColor;
  transform: rotate(45deg); opacity: 0.75;
}
.trinote-code--folds:not(.trinote-code--numbers) .trinote-code__line--fold { margin-left: -20px; width: 20px; }
.trinote-code--folds:not(.trinote-code--numbers) .trinote-code__line--fold::after { right: 10px; }
.trinote-code__line--folded::after { transform: rotate(-45deg); top: calc(0.75em - 3px); }
.trinote-code__folded { display: none; }
.trinote-code__ellipsis {
  display: inline-block; margin: 0 4px; padding: 0 7px; border-radius: 5px; cursor: pointer;
  color: var(--trinote-code-gutter); background: rgba(128,128,128,0.2);
  -webkit-user-select: none; user-select: none; -webkit-tap-highlight-color: transparent;
}
.trinote-code__ellipsis::before { content: "\\2026"; }
/* The end of the first line, from edge to edge: code that runs on under it fades out instead of showing around it. */
.trinote-code__copy {
  position: absolute; top: 1px; right: 1px; width: 52px; height: calc(12px + 1.5em); padding: 12px 12px 0 0; border: 0;
  border-radius: 0 7px 0 0; box-sizing: border-box; font-size: 14px;
  display: flex; align-items: center; justify-content: flex-end; cursor: pointer;
  color: var(--trinote-code-gutter);
  background: linear-gradient(to right, transparent, var(--trinote-code-background) 40%);
  -webkit-tap-highlight-color: transparent; touch-action: manipulation;
}
.trinote-code__copy::after { content: ""; position: absolute; inset: 0 0 -10px; }
.trinote-code__copy:active { opacity: 0.5; }
.trinote-code__copy svg { width: 16px; height: 16px; display: block; }
.trinote-code--sized { width: var(--include-note-width, auto); margin-inline: auto; }
.trinote-code--sized > pre { max-height: var(--include-note-height, 20em); overflow: auto; }
.trinote-code--sized[data-position="left"] { margin-left: 0; margin-right: auto; }
.trinote-code--sized[data-position="right"] { margin-left: auto; margin-right: 0; }
.trinote-code--sized[data-position="wrap-left"] {
  float: left; margin: 0 clamp(0px, 100% - var(--include-note-width, 100%), 1.5em) 0.5em 0;
}
.trinote-code--sized[data-position="wrap-right"] {
  float: right; margin: 0 0 0.5em clamp(0px, 100% - var(--include-note-width, 100%), 1.5em);
}
@media (max-width: 48em) {
  .trinote-code--sized, .trinote-code--sized[data-position] { float: none; clear: both; width: auto; margin: 1em 0; }
}
@media print { .trinote-code__copy { display: none; } .trinote-code > pre { max-height: none; } }
`;
