import * as React from 'react';
import { type Slot } from '@radix-ui/react-slot';
import { OrderedDict, type ReadOnlyOrderedDict } from './ordered-dictionary.mjs';
type SlotProps = React.ComponentPropsWithoutRef<typeof Slot>;
interface CollectionSlotProps extends SlotProps {
    scope: any;
}
interface BaseItemData {
    id?: string | undefined;
}
type ItemDataWithElement<ItemData extends BaseItemData, ItemElement extends HTMLElement> = ItemData & {
    element: ItemElement;
};
type BaseCollectionDict<ItemElement extends HTMLElement, ItemData extends BaseItemData> = OrderedDict<ItemElement, ItemDataWithElement<ItemData, ItemElement>>;
type CollectionDict<ItemElement extends HTMLElement, ItemData> = ReadOnlyOrderedDict<ItemElement, ItemDataWithElement<ItemData & BaseItemData, ItemElement>>;
/**
 * Creates a collection that tracks its items in document order and exposes them
 * during render via `useCollection`.
 *
 * Item data passed to `ItemSlot` (every prop other than `scope` and `children`)
 * must be referentially stable across renders. It is compared shallowly, and any
 * change re-registers the item and replaces the item map. Memoize objects,
 * arrays and callbacks with `useMemo` / `useCallback`, or define them outside of
 * render.
 */
declare function createCollection<ItemElement extends HTMLElement, ItemData extends {} = {}>(name: string): readonly [{
    readonly Provider: React.FC<{
        children?: React.ReactNode | undefined;
        scope: any;
        state?: [ItemMap: BaseCollectionDict<ItemElement, ItemData & BaseItemData>, SetItemMap: React.Dispatch<React.SetStateAction<BaseCollectionDict<ItemElement, ItemData & BaseItemData>>>] | undefined;
    }>;
    readonly Slot: React.ForwardRefExoticComponent<CollectionSlotProps & React.RefAttributes<HTMLElement>>;
    readonly ItemSlot: React.ForwardRefExoticComponent<React.PropsWithoutRef<ItemData & BaseItemData & {
        children: React.ReactNode;
        scope: any;
    }> & React.RefAttributes<ItemElement>>;
}, {
    createCollectionScope: import("@radix-ui/react-context").CreateScope;
    useCollection: (scope: any) => CollectionDict<ItemElement, ItemData & BaseItemData>;
    useGetCollection: (scope: any) => () => CollectionDict<ItemElement, ItemData & BaseItemData>;
    useInitCollection: () => [BaseCollectionDict<ItemElement, ItemData & BaseItemData>, React.Dispatch<React.SetStateAction<BaseCollectionDict<ItemElement, ItemData & BaseItemData>>>];
}];
export { createCollection };
export type { CollectionSlotProps, CollectionDict };
//# sourceMappingURL=collection.d.mts.map