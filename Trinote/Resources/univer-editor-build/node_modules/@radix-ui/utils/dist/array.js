"use strict";
var __defProp = Object.defineProperty;
var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
var __getOwnPropNames = Object.getOwnPropertyNames;
var __hasOwnProp = Object.prototype.hasOwnProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });
var __export = (target, all) => {
  for (var name in all)
    __defProp(target, name, { get: all[name], enumerable: true });
};
var __copyProps = (to, from, except, desc) => {
  if (from && typeof from === "object" || typeof from === "function") {
    for (let key of __getOwnPropNames(from))
      if (!__hasOwnProp.call(to, key) && key !== except)
        __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
  }
  return to;
};
var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);
var array_exports = {};
__export(array_exports, {
  arrayInsert: () => arrayInsert,
  arrayRemove: () => arrayRemove,
  wrapArray: () => wrapArray
});
module.exports = __toCommonJS(array_exports);
function arrayRemove(array, item) {
  const copy = [...array];
  const index = copy.indexOf(item);
  if (index !== -1) {
    copy.splice(index, 1);
  }
  return copy;
}
__name(arrayRemove, "arrayRemove");
function arrayInsert(array, item, index) {
  return [...array.slice(0, index), item, ...array.slice(index)];
}
__name(arrayInsert, "arrayInsert");
function wrapArray(array, index) {
  if (!Number.isInteger(index) || index < 0) {
    return [...array];
  }
  return array.map((_, r) => array[(index + r) % array.length]);
}
__name(wrapArray, "wrapArray");
//# sourceMappingURL=array.js.map
