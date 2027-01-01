export const start: () => number;
export const setPlatformHost: (protect?: (id: number, fd: number) => void) => number;
export const resolveProtect: (id: number, ok: boolean) => void;
export const openSession: (deliver: (data: Uint8Array) => void, release?: () => void) => number;
export const send: (session: number, data: Uint8Array) => boolean;
export const closeSession: (session: number) => void;
export const adoptFd: (fd: number) => number;
export const initDiagnostics: (diagLogPath: string) => number;
