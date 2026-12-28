type Machine<S> = {
    [k: string]: {
        [k: string]: S;
    };
};
type MachineState<T> = keyof T;
type MachineEvent<T> = keyof UnionToIntersection<T[keyof T]>;
type UnionToIntersection<T> = (T extends any ? (x: T) => any : never) extends (x: infer R) => any ? R : never;
export declare function useStateMachine<M>(initialState: MachineState<M>, machine: M & Machine<MachineState<M>>): readonly [keyof M, (event: MachineEvent<M>) => void];
export {};
//# sourceMappingURL=use-state-machine.d.mts.map