import * as React from 'react';
import { Primitive } from '@radix-ui/react-primitive';
interface PortalProviderProps {
    children?: React.ReactNode | undefined;
    /**
     * The default container for portaled content that doesn't specify its own
     * `container`. Falls back to `document.body` when `null` or `undefined`.
     */
    container: Element | DocumentFragment | null | undefined;
}
declare const PortalProvider: React.FC<PortalProviderProps>;
type PrimitiveDivProps = React.ComponentPropsWithoutRef<typeof Primitive.div>;
interface PortalProps extends PrimitiveDivProps {
    /**
     * An optional container where the portaled content should be appended.
     */
    container?: Element | DocumentFragment | null | undefined;
}
declare const Portal: React.ForwardRefExoticComponent<PortalProps & React.RefAttributes<HTMLDivElement>>;
/**
 * Collects the elements rendered by `Portal`s nested in a layer's React tree,
 * including those nested in other registries. They belong to the layer even
 * though they render outside of its DOM subtree, so a modal layer (eg.
 * `Dialog`) keeps them exposed when hiding everything else from assistive
 * technology.
 *
 * Elements are registered while their commit is applied, so those mounting in
 * the same commit as the layer are available in its effects.
 *
 * See: https://github.com/radix-ui/primitives/issues/4380
 */
interface PortalRegistry {
    /**
     * Elements rendered by currently mounted nested `Portal`s.
     */
    readonly elements: ReadonlySet<Element>;
    /**
     * Adds `element` to this registry and its ancestors. Returns a function that
     * removes it again.
     *
     * @returns A function that removes the element from the registry.
     */
    register: (element: Element) => () => void;
    /**
     * Calls `listener` with each registered element, now and as they register,
     * and the function it returns once that element unregisters.
     *
     * @returns A function that stops calling the listener.
     */
    subscribe: (listener: PortalRegistryListener) => () => void;
}
type PortalRegistryListener = (element: Element) => (() => void) | void;
interface PortalRegistryProviderProps {
    registry: PortalRegistry;
    children?: React.ReactNode | undefined;
}
declare function PortalRegistryProvider({ registry, children }: PortalRegistryProviderProps): React.JSX.Element;
declare function usePortalRegistry(): PortalRegistry;
export { Portal, PortalProvider, PortalRegistryProvider, usePortalRegistry, Portal as Root, PortalProvider as Provider, };
export type { PortalProps, PortalProviderProps, PortalRegistry, PortalRegistryProviderProps };
//# sourceMappingURL=portal.d.mts.map