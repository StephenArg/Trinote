/**
 * Fork of `aria-hidden`
 *
 * MIT License
 * Copyright (c) 2017 Anton Korzunov
 */
type Undo = () => void;
/**
 * Undoes the call that returned it when invoked.
 */
type HiddenOthers = Undo & {
    /**
     * Keeps `element`, added after the call ran, exposed if it was placed inside
     * a node the call hid. Returns a function to call while `element` is still
     * connected (eg. in a layout effect cleanup) that hides the node again once
     * `element` has been removed.
     */
    keep(element: Element): Undo;
};
type DomParentNode = Element | ShadowRoot;
/**
 * Notifies active `hideOthers`, `inertOthers` and `suppressOthers` calls that
 * an element with `data-radix-aria-hidden-exclude` has mounted after they ran,
 * so it is not left inside a hidden subtree.
 */
declare function notifyExcludedElementMounted(element: Element): void;
/**
 * Notifies active `hideOthers`, `inertOthers` and `suppressOthers` calls that
 * an element with `data-radix-aria-hidden-exclude` is unmounting, so ancestors
 * kept visible on its behalf can be hidden again.
 *
 * Must be called while the element is still connected to the DOM (eg. in a
 * layout effect cleanup) or the notification cannot reach them.
 */
declare function notifyExcludedElementUnmounting(element: Element): void;
/**
 * Marks everything except given nodes as aria-hidden
 *
 * @param originalTargets - elements to keep on the page
 * @param parentNode - top element
 * @param markerName - a special attribute to mark every node
 * @return undo command
 */
declare function hideOthers(originalTargets: Set<Element>, parentNode: DomParentNode, markerName?: string): HiddenOthers;
/**
 * Marks everything except given nodes as inert
 *
 * @param originalTargets - elements to keep on the page
 * @param parentNode - top element
 * @param markerName - a special attribute to mark every node
 * @return undo command
 */
declare function inertOthers(originalTargets: Set<Element>, parentNode: DomParentNode, markerName?: string): HiddenOthers;
declare function supportsInert(): boolean;
/**
 * Automatic function to "suppress" DOM elements - _hide_ or _inert_ in the best
 * possible way.
 *
 * @param originalTargets - elements to keep on the page
 * @param parentNode - top element
 * @param markerName - a special attribute to mark every node
 * @return undo command
 */
declare function suppressOthers(originalTargets: Set<Element>, parentNode: DomParentNode, markerName?: string): HiddenOthers;
export { hideOthers, inertOthers, notifyExcludedElementMounted, notifyExcludedElementUnmounting, supportsInert, suppressOthers, };
export type { HiddenOthers, Undo };
//# sourceMappingURL=aria-hidden.d.mts.map