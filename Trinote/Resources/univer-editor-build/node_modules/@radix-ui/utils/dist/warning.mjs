var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/warning.ts
import { IS_DEVELOPMENT } from "@radix-ui/utils/is-development";
function warning(condition, message) {
  if (IS_DEVELOPMENT) {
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
export {
  warning
};
//# sourceMappingURL=warning.mjs.map
