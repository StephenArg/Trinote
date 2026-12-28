var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/type-checking.ts
function isFunction(value) {
  return !(!value || "[object Function]" !== {}.toString.call(value));
}
__name(isFunction, "isFunction");
function isPromiseLike(value) {
  return typeof value === "object" && value !== null && "then" in value;
}
__name(isPromiseLike, "isPromiseLike");
export {
  isFunction,
  isPromiseLike
};
//# sourceMappingURL=type-checking.mjs.map
