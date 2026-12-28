var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/id.tsx
import * as React from "react";
import { useLayoutEffect } from "@radix-ui/react-use-layout-effect";
var useReactId = React[" useId ".trim().toString()];
var count = 0;
function useIdModern(deterministicId) {
  const id = useReactId();
  return deterministicId || `radix-${id}`;
}
__name(useIdModern, "useIdModern");
function useIdLegacy(deterministicId) {
  const [id, setId] = React.useState(void 0);
  useLayoutEffect(() => {
    if (!deterministicId) setId((reactId) => reactId ?? String(count++));
  }, [deterministicId]);
  return deterministicId || (id ? `radix-${id}` : "");
}
__name(useIdLegacy, "useIdLegacy");
var useId = typeof useReactId === "function" ? useIdModern : useIdLegacy;
export {
  useId
};
//# sourceMappingURL=index.mjs.map
