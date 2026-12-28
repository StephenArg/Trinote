export declare function arrayRemove<T>(array: T[], item: T): T[];
export declare function arrayInsert<T>(array: T[], item: T, index: number): T[];
/**
 * Wraps an array around itself at a given start index
 * Example: `wrapArray(['a', 'b', 'c', 'd'], 2) === ['c', 'd', 'a', 'b']`
 */
export declare function wrapArray<T>(array: T[], index: number): T[];
//# sourceMappingURL=array.d.mts.map