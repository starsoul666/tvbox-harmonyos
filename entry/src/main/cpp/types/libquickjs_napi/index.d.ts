export type HostBridgeHandler = (callId: number, op: string, payloadJson: string) => void;

export const setHostBridge: (handler: HostBridgeHandler) => void;
export const resolveHostCall: (callId: number, resultJson: string) => void;
export const createRuntime: (runtimeId: string) => number;
export const evalCode: (handle: number, code: string, filename: string, isModule: boolean) => Promise<string>;
export const evalBytecode: (handle: number, bytecode: ArrayBuffer, filename: string) => Promise<string>;
export const callMethod: (handle: number, objectKey: string, methodName: string, argsJson: string) => Promise<string>;
export const destroyRuntime: (handle: number) => Promise<void>;
