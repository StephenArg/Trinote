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
var warning_exports = {};
__export(warning_exports, {
  warning: () => warning
});
module.exports = __toCommonJS(warning_exports);
var import_is_development = require("@radix-ui/utils/is-development");
function warning(condition, message) {
  if (import_is_development.IS_DEVELOPMENT) {
    if (condition) {
      return;
    }
    try {
      console.warn(message);
      throw new Error(message);
    } catch {
    }
  }
}
__name(warning, "warning");
//# sourceMappingURL=warning.js.map
