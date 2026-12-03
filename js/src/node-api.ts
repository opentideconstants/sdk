/**
 * @internal What client.ts uses from the Node runtime (node.ts), typed without Node's own types. Code that a browser
 * reaches imports only this, so the browser typecheck (tsconfig.browser.json, no Node types) covers it.
 * node.ts gives an object of this type; in a browser build "#node" resolves to no-node.ts, which gives null.
 */
import type { Platform, HttpOptions } from "./platform.js";
import type { FileInfo } from "./types.js";

/** The part of node:path that client.ts uses. */
export interface NodePath {
    resolve(...paths: string[]): string;
    dirname(path: string): string;
    basename(path: string): string;
    join(...paths: string[]): string;
}

export interface BlockingResult {
    ok: boolean;
    bytes?: Uint8Array;
    /** The [start, bytes] of each compressed span of a "ranges" request. */
    spans?: [number, Uint8Array][];
    size?: number;
    datestamp?: string;
    how?: string;
    /** The pointer entry's files, which are release.files after a download of latest. */
    files?: FileInfo[];
    /** The selected pointer entry's DOI, even when its cached receipt could not be refreshed. */
    versionDoi?: string | null;
    message?: string;
    /** The SDK error code of a failure, and its url, status and path when it has them. */
    code?: string;
    url?: string | null;
    status?: number | null;
    path?: string | null;
    /** A ChecksumError's expected and actual SHA-256. */
    expected?: string | null;
    actual?: string | null;
    /** The original failure (name, message, stack), so the client keeps it as the cause. */
    cause?: { name: string; message: string; stack?: string };
}

export interface NodeMod {
    nodePlatform(): Platform;
    nodePath: NodePath;
    sha256Sync(bytes: Uint8Array): string;
    createSha256State(): { update(bytes: Uint8Array): void; digest(): string };
    gunzipSync(bytes: Uint8Array): Uint8Array;
    defaultCacheRoot(): string;
    writeAtomicSync(file: string, bytes: Uint8Array, options?: { fsync?: boolean }): void;
    readIfExists(file: string): Uint8Array | null;
    statSize(file: string): number | null;
    readFileOrIo(file: string): Uint8Array;
    openLineReader(file: string): { read: (offset: number, length: number) => Uint8Array; close: () => void };
    exists(p: string): boolean;
    mkdirp(dir: string): void;
    listDir(dir: string): string[];
    checkReadable(file: string): void;
    removeFileSync(file: string): void;
    removeDirSync(dir: string): void;
    /** Take `<dir>/.lock` without waiting; false when another process holds a young lock. */
    tryLockSync(dir: string): boolean;
    /** Best-effort expired partial cleanup; rechecks its receipt under an owned non-blocking lock. */
    prunePartialSync(dir: string, verified: (file: string, requireDatestamp: boolean) => boolean,
        log: (level: "info" | "warn", message: string) => void): void;
    writeAllInto(dir: string, files: readonly (readonly [string, Uint8Array])[], warn: (message: string) => void): string[];
    runBlocking(url: URL, data: unknown, timeoutMs?: number): BlockingResult;
    range(url: string, options: HttpOptions, start: number, length: number, total: number): Promise<Uint8Array>;
    lockRecord(dir: string): () => void;
    gunzipMember(bytes: Uint8Array): Uint8Array;
    hashFile(file: string): { digest: string; size: number } | null;
    prepareIndexFile(bytes: Uint8Array, file: string, sha256: string): number;
    downloadFiles(dir: string, files: readonly { name: string; url: string | null; sha256: string; size: number | null; source: string | null; bytes: Uint8Array | null }[], options: HttpOptions, warn: (message: string) => void): Promise<string[]>;
}
