var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/array.ts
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
export {
  arrayInsert,
  arrayRemove,
  wrapArray
};
//# sourceMappingURL=array.mjs.map
