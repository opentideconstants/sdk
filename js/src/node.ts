/** @internal The Node runtime: file system, disk cache, HTTP with proxies. */
import { createHash, randomBytes } from "node:crypto";
import * as fs from "node:fs";
import * as fsp from "node:fs/promises";
import * as http from "node:http";
import * as https from "node:https";
import * as net from "node:net";
import * as os from "node:os";
import * as path from "node:path";
import * as tls from "node:tls";
import * as zlib from "node:zlib";
import { Readable, type Duplex } from "node:stream";
import { pipeline } from 'node:stream/promises';
import { MessageChannel, receiveMessageOnPort, Worker } from "node:worker_threads";
import { CACHE_LAYOUT_VERSION, MULTI_RANGE_MAX, MULTI_RANGE_MAX_BYTES, RANGE_CONCURRENCY, SDK_ID } from "./constants.js";
import { CacheError, ChecksumError, FileError, InvalidArgumentError, NetworkError, redactUrl } from "./errors.js";
import type { BlockingResult, NodeMod, NodePath } from "./node-api.js";
import type { CacheStore, HttpOptions, HttpResponse, LockOptions, Platform, Unlock } from "./platform.js";
import { httpGet } from './core.js';

export type { BlockingResult } from "./node-api.js";

export function sha256Sync(bytes: Uint8Array): string {
    return createHash("sha256").update(bytes).digest("hex");
}

function createSha256State(): { update(bytes: Uint8Array): void; digest(): string } {
    const hash = createHash("sha256");
    return { update: (bytes) => { hash.update(bytes); }, digest: () => hash.digest("hex") };
}

export function gunzipSync(bytes: Uint8Array): Uint8Array {
    return zlib.gunzipSync(bytes);
}

function env(name: string): string | null {
    const v = process.env[name];
    return v === undefined || v === "" ? null : v;
}

function envAnyCase(name: string): string | null {
    return env(name.toUpperCase()) ?? env(name.toLowerCase());
}

/** The default cache root. */
export function defaultCacheRoot(): string {
    if (process.platform === "darwin") return path.join(os.homedir(), "Library", "Caches", "opentideconstants");
    if (process.platform === "win32") {
        const base = env("LOCALAPPDATA") ?? path.join(os.homedir(), "AppData", "Local");
        return path.join(base, "opentideconstants", "Cache");
    }
    return path.join(env("XDG_CACHE_HOME") ?? path.join(os.homedir(), ".cache"), "opentideconstants");
}

function tmpName(dir: string): string {
    return path.join(dir, `.tmp-${process.pid}-${randomBytes(6).toString("hex")}`);
}

/** Write a new file and fsync it (unless fsync is false). */
function writeFsyncSync(file: string, bytes: Uint8Array, fsync = true): void {
    const fd = fs.openSync(file, "w", 0o644);
    try {
        // writeSync may write less than asked: loop until every byte is written
        let done = 0;
        while (done < bytes.length) done += fs.writeSync(fd, bytes, done, bytes.length - done);
        if (fsync) fs.fsyncSync(fd);
    } finally {
        fs.closeSync(fd);
    }
}

/**
 * Write a file atomically: temporary file in the same directory, fsync, rename. `fsync: false` leaves out the fsync,
 * for a file that every read checks against its SHA-256 (a station record): after a crash such a file can be short or
 * empty, and the read that finds it so fetches it again (or, offline, fails with checksum_mismatch).
 */
export function writeAtomicSync(file: string, bytes: Uint8Array, options: { fsync?: boolean } = {}): void {
    const tmp = tmpName(path.dirname(file));
    try {
        writeFsyncSync(tmp, bytes, options.fsync !== false);
        fs.renameSync(tmp, file);
    } catch (e) {
        try { fs.rmSync(tmp, { force: true }); } catch { /* best effort */ }
        throw e;
    }
}

export function readIfExists(file: string): Uint8Array | null {
    try {
        return fs.readFileSync(file);
    } catch (e) {
        if (isErrno(e, "ENOENT") || isErrno(e, "ENOTDIR")) return null;
        throw new FileError(`cannot read ${file}`, { path: file, cause: e });
    }
}

/** The size of a file, or null when it does not exist. Any other failure is io. */
export function statSize(file: string): number | null {
    try {
        return fs.statSync(file).size;
    } catch (e) {
        if (isErrno(e, "ENOENT") || isErrno(e, "ENOTDIR")) return null;
        throw new FileError(`cannot read ${file}`, { path: file, cause: e });
    }
}

export function readFileOrIo(file: string): Uint8Array {
    try {
        return fs.readFileSync(file);
    } catch (e) {
        throw new FileError(`cannot read ${file}`, { path: file, cause: e });
    }
}

function isErrno(e: unknown, code: string): boolean {
    return typeof e === "object" && e !== null && (e as { code?: unknown }).code === code;
}

/** A positional line reader over an open file (stream mode). */
export function openLineReader(file: string): { read: (offset: number, length: number) => Uint8Array; close: () => void; closeStrict: () => void } {
    let fd: number | null;
    try {
        fd = fs.openSync(file, "r");
    } catch (e) {
        throw new FileError(`cannot open ${file}`, { path: file, cause: e });
    }
    return {
        read(offset, length) {
            if (fd === null) throw new FileError(`${file} is closed`, { path: file });
            const buf = Buffer.alloc(length);
            let got = 0;
            while (got < length) {
                let n: number;
                try {
                    n = fs.readSync(fd, buf, got, length - got, offset + got);
                } catch (e) {
                    // EIO, EBADF, ESTALE...: a local read failure is io, never a raw Node error
                    throw new FileError(`cannot read ${file}`, { path: file, cause: e });
                }
                if (n === 0) break;
                got += n;
            }
            return buf.subarray(0, got);
        },
        close() {
            if (fd !== null) {
                try { fs.closeSync(fd); } catch { /* already closed */ }
                fd = null;
            }
        },
        closeStrict() {
            if (fd !== null) {
                try { fs.closeSync(fd); }
                finally { fd = null; }
            }
        },
    };
}

/**
 * @internal The lock timeshow long a waiter waits before a lock may be stale, how old the lock itself
 * must be to be stale, and the poll interval. The unit tests shorten the wait.
 */
export const lockTimers = { staleMs: 120_000, staleAgeMs: 120_000, pollMs: 500 };

const STARTED_AT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|\+00:00)$/;

/**
 * @internal Milliseconds since the lock was taken: from owner.json `started_at`, or from the
 * mtime of the lock directory when owner.json is missing or cannot be read. null when the lock is gone or its age
 * cannot be read: such a lock is never stale.
 */
export function lockAgeMs(lockDir: string): number | null {
    let started: number | null = null;
    try {
        const owner: unknown = JSON.parse(fs.readFileSync(path.join(lockDir, "owner.json"), "utf8"));
        const at = typeof owner === "object" && owner !== null ? (owner as { started_at?: unknown }).started_at : undefined;
        const t = typeof at === "string" && STARTED_AT.test(at) ? Date.parse(at) : NaN;
        if (Number.isFinite(t)) started = t;
    } catch { /* missing or unreadable: the mtime below */ }
    if (started === null) {
        try {
            started = fs.statSync(lockDir).mtimeMs;
        } catch {
            return null;
        }
    }
    return Date.now() - started;
}

function lockIsStale(lockDir: string): boolean {
    const age = lockAgeMs(lockDir);
    return age !== null && age >= lockTimers.staleAgeMs;
}

/**
 * @internal Take `<dir>/.lock` without waiting, for prune, which then removes the directory with its lock. A lock at least 120 s old is stale: it is removed and taken. False when another
 * process holds a younger lock. A stale lock that cannot be removed is a CacheError.
 */
export function tryLockSync(dir: string): boolean {
    const lockDir = path.join(dir, ".lock");
    for (let attempt = 0; attempt < 2; attempt++) {
        try {
            fs.mkdirSync(lockDir);
            return true;
        } catch (e) {
            if (!isErrno(e, "EEXIST")) throw new CacheError(`cannot take the lock ${lockDir}`, { path: lockDir, cause: e });
        }
        // once only: a process that takes it after the removal holds a young lock
        if (attempt > 0 || !lockIsStale(lockDir)) return false;
        try {
            fs.rmSync(lockDir, { recursive: true, force: true });
        } catch (e) {
            throw new CacheError(`cannot remove the stale lock ${lockDir}`, { path: lockDir, cause: e });
        }
    }
    return false;
}

/** Expired partial directories do not use keep's budget or contribute to prune's removed list. */
export function prunePartialSync(dir: string, verified: (file: string, requireDatestamp: boolean) => boolean,
    log: (level: "info" | "warn", message: string) => void): void {
    const lockDir = path.join(dir, ".lock");
    const ownerFile = path.join(lockDir, "owner.json");
    const token = randomBytes(16).toString("hex");
    let identity: fs.Stats | null = null;
    let published = false;
    let cleared = false;
    const owns = (): boolean => {
        if (!identity) return false;
        const current = fs.statSync(lockDir);
        if (current.dev !== identity.dev || current.ino !== identity.ino) return false;
        if (!published) return true;
        const owner: unknown = JSON.parse(fs.readFileSync(ownerFile, "utf8"));
        return typeof owner === "object" && owner !== null && "token" in owner && owner.token === token;
    };
    try {
        // Taking the lock changes the parent mtime. Judge age only from this pre-take reading.
        const candidate = fs.lstatSync(dir);
        if (!candidate.isDirectory()) return;
        const sameDirectory = (): boolean => {
            const current = fs.lstatSync(dir);
            return current.isDirectory() && current.dev === candidate.dev && current.ino === candidate.ino;
        };
        const mtime = candidate.mtimeMs;
        // Leave a young directory untouched so repeated pruning does not restart its abandonment age.
        if (Date.now() - mtime <= 120_000) return;
        const plant = process.env["OTC_TEST_PRUNE_PLANT_VERIFIED"];
        const scale = process.env["OTC_TEST_LOCK_SCALE"];
        if (plant && scale && /^[1-9]\d*$/.test(scale) && Number(scale) <= 1000 && verified(plant, true)) {
            // Deterministic race hook: immediately before the take's mkdir.
            fs.writeFileSync(path.join(dir, ".verified"), fs.readFileSync(plant));
            log("warn", `test hook planted .verified in ${dir}`);
        }
        if (!sameDirectory()) return;
        if (!tryLockSync(dir)) {
            log("info", `prune: ${dir} is locked by another process; it is kept`);
            return;
        }
        identity = fs.statSync(lockDir);
        writeAtomicSync(ownerFile, new TextEncoder().encode(JSON.stringify({ pid: process.pid, host: os.hostname(),
            sdk: SDK_ID, started_at: new Date().toISOString(), token })));
        published = true;
        if (verified(path.join(dir, ".verified"), false)) {
            log("info", `prune: ${dir} became verified; it is kept`);
            return;
        }
        if (Date.now() - mtime <= 120_000) return;
        if (!owns() || !sameDirectory()) return;
        // Invalidate first; remove content while holding the lock, then release and rmdir, without recursion.
        fs.rmSync(path.join(dir, ".verified"), { force: true });
        for (const name of fs.readdirSync(dir)) {
            if (name !== ".lock") fs.rmSync(path.join(dir, name), { recursive: true, force: true });
        }
        cleared = true;
        log("info", `prune: removed the incomplete release directory ${dir}`);
    } catch (e) {
        log("warn", `prune: cannot clean incomplete release directory ${dir}: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
        if (identity) {
            try { if (owns()) fs.rmSync(lockDir, { recursive: true, force: true }); }
            catch (e) { log("warn", `prune: cannot release ${lockDir}: ${e instanceof Error ? e.message : String(e)}`); }
        }
        if (cleared) {
            try { fs.rmdirSync(dir); }
            catch (e) {
                if (!isErrno(e, "ENOTEMPTY") && !isErrno(e, "EEXIST") && !isErrno(e, "ENOENT")) {
                    log("warn", `prune: cannot remove ${dir}: ${e instanceof Error ? e.message : String(e)}`);
                }
            }
        }
    }
}

class NodeCache implements CacheStore {
    readonly base: string;

    constructor(root: string) {
        this.base = path.join(root, CACHE_LAYOUT_VERSION);
    }

    describe(rel: string): string {
        return path.join(this.base, rel);
    }

    async mkdirs(rel: string): Promise<void> {
        const p = this.describe(rel);
        try {
            await fsp.mkdir(p, { recursive: true });
        } catch (e) {
            throw new CacheError(`cannot create the cache directory ${p}`, { path: p, cause: e });
        }
    }

    async read(rel: string): Promise<Uint8Array | null> {
        // a cache file that is there but cannot be read is cache, never absent and not io
        const p = this.describe(rel);
        try {
            return fs.readFileSync(p);
        } catch (e) {
            if (isErrno(e, "ENOENT") || isErrno(e, "ENOTDIR")) return null;
            throw new CacheError(`cannot read ${p}`, { path: p, cause: e });
        }
    }

    async write(rel: string, bytes: Uint8Array): Promise<void> {
        const p = this.describe(rel);
        try {
            await fsp.mkdir(path.dirname(p), { recursive: true });
            writeAtomicSync(p, bytes);
        } catch (e) {
            throw new CacheError(`cannot write ${p}`, { path: p, cause: e });
        }
    }

    async remove(rel: string): Promise<void> {
        const p = this.describe(rel);
        try {
            await fsp.rm(p, { force: true });
        } catch (e) {
            throw new CacheError(`cannot remove ${p}`, { path: p, cause: e });
        }
    }

    async removeDir(rel: string): Promise<void> {
        const p = this.describe(rel);
        try {
            await fsp.rm(p, { recursive: true, force: true });
        } catch (e) {
            throw new CacheError(`cannot remove ${p}`, { path: p, cause: e });
        }
    }

    async list(rel: string): Promise<string[]> {
        const p = this.describe(rel);
        try {
            return await fsp.readdir(p);
        } catch (e) {
            if (isErrno(e, "ENOENT") || isErrno(e, "ENOTDIR")) return [];
            throw new CacheError(`cannot read the cache directory ${p}`, { path: p, cause: e });
        }
    }

    async lock(rel: string, options: LockOptions = {}): Promise<Unlock | null> {
        const dir = this.describe(rel);
        const lockDir = path.join(dir, ".lock");
        const ownerFile = path.join(lockDir, "owner.json");
        await this.mkdirs(rel);
        let started = Date.now();
        let failedSteals = 0;
        let stolen = false;
        for (;;) {
            let made = false;
            try {
                await fsp.mkdir(lockDir);
                made = true;
            } catch (e) {
                if (!isErrno(e, "EEXIST")) throw new CacheError(`cannot take the lock ${lockDir}`, { path: lockDir, cause: e });
            }
            if (made) {
                // the token proves ownership at release
                const token = randomBytes(16).toString("hex");
                const owner = JSON.stringify({ pid: process.pid, host: os.hostname(), sdk: SDK_ID,
                    started_at: new Date().toISOString().replace(/\.\d{3}Z$/, "Z"), token });
                try {
                    writeAtomicSync(ownerFile, new TextEncoder().encode(owner));
                } catch (e) {
                    await fsp.rm(lockDir, { recursive: true, force: true }).catch(() => undefined);
                    throw new CacheError(`cannot write ${ownerFile}`, { path: ownerFile, cause: e });
                }
                let lost = false;
                const owns = async (): Promise<boolean> => {
                    if (lost) return false;
                    let current: unknown = null;
                    try {
                        current = JSON.parse(await fsp.readFile(ownerFile, "utf8"));
                    } catch {
                        return false; // gone or unreadable: another process took the lock as stale; leave it alone
                    }
                    return typeof current === "object" && current !== null && (current as { token?: unknown }).token === token;
                };
                let stopped = false;
                let refreshing: Promise<void> | undefined;
                const warn = (message: string): void => {
                    try { options.warn?.(message); } catch { /* a logger must not break the SDK */ }
                };
                const refresh = async (): Promise<void> => {
                    let current: unknown;
                    try {
                        current = JSON.parse(await fsp.readFile(ownerFile, "utf8"));
                    } catch (e) {
                        if (!isErrno(e, "ENOENT") && !isErrno(e, "ENOTDIR")) {
                            warn(`cannot refresh the lock ${lockDir}: ${e instanceof Error ? e.message : String(e)}`);
                            return;
                        }
                    }
                    if (stopped) return;
                    if (typeof current !== "object" || current === null || (current as { token?: unknown }).token !== token) {
                        lost = true;
                        stopped = true;
                        clearInterval(heartbeat);
                        warn(`the lock ${lockDir} is now held by another process; leaving it`);
                        return;
                    }
                    const now = new Date();
                    try {
                        writeAtomicSync(ownerFile, new TextEncoder().encode(JSON.stringify({ ...current,
                            started_at: now.toISOString().replace(/\.\d{3}Z$/, "Z") })));
                    } catch (e) {
                        warn(`cannot refresh ${ownerFile}: ${e instanceof Error ? e.message : String(e)}`);
                    }
                    // A failed owner rewrite still touches the directory; the next tick retries the rewrite.
                    try {
                        await fsp.utimes(lockDir, now, now);
                    } catch (e) {
                        warn(`cannot touch the lock ${lockDir}: ${e instanceof Error ? e.message : String(e)}`);
                    }
                };
                const heartbeat = setInterval(() => {
                    if (!stopped && !refreshing) refreshing = refresh().finally(() => { refreshing = undefined; });
                }, 30_000);
                heartbeat.unref();
                const unlock: Unlock = async () => {
                    stopped = true;
                    clearInterval(heartbeat);
                    await refreshing;
                    if (!await owns()) return;
                    try {
                        await fsp.rm(ownerFile, { force: true });
                        await fsp.rmdir(lockDir);
                    } catch (e) {
                        throw new CacheError(`cannot release the lock ${lockDir}`, { path: lockDir, cause: e });
                    }
                };
                unlock.owns = owns;
                return unlock;
            }
            // a non-blocking take (the DOI note) applies only the age test, and tries once more after a removal
            if (options.wait === false && (stolen || !lockIsStale(lockDir))) return null;
            if (options.wait !== false && options.done && await options.done()) return async () => undefined;
            // stale only when this waiter has waited and the lock itself is old; the age is read just before the
            // removal
            if ((options.wait === false || Date.now() - started > lockTimers.staleMs) && lockIsStale(lockDir)) {
                // stale: remove it and take it; 3 failed removals raise cache; after a removal the wait restarts
                let removed = true;
                try {
                    await fsp.rm(lockDir, { recursive: true, force: true });
                } catch {
                    removed = false;
                }
                if (removed) {
                    started = Date.now();
                    stolen = true;
                    continue;
                }
                if (++failedSteals >= 3 || options.wait === false) throw new CacheError(`cannot remove the stale lock ${lockDir}`, { path: lockDir });
            }
            await new Promise((r) => setTimeout(r, lockTimers.pollMs));
        }
    }
}

/** @internal True when NO_PROXY names this host. */
export function noProxy(host: string): boolean {
    const np = envAnyCase("NO_PROXY");
    if (!np) return false;
    const h = host.toLowerCase().replace(/^\[|\]$/g, "");
    for (let rule of np.split(",").map((s) => s.trim().toLowerCase()).filter(Boolean)) {
        if (rule === "*") return true;
        // strip a port: "[::1]:8080" and "host:8080", but not the colons of a bare IPv6 address
        const bracketed = /^\[([^\]]+)\](?::\d+)?$/.exec(rule);
        if (bracketed && bracketed[1]) rule = bracketed[1];
        else if ((rule.match(/:/g) ?? []).length === 1) rule = rule.replace(/:\d+$/, "");
        if (rule.startsWith("*.")) rule = rule.slice(1);
        if (h === rule.replace(/^\./, "") || (rule.startsWith(".") ? h.endsWith(rule) : h.endsWith("." + rule))) return true;
    }
    return false;
}

/**
 * @internal An absolute http or https URL, or null when `v` is not one. A proxy from the environment may
 * leave out the scheme (`host:3128`, as curl reads it); `bareHost` allows that.
 */
export function httpUrl(v: string, bareHost = false): URL | null {
    try {
        const u = new URL(bareHost && !v.includes("://") ? `http://${v}` : v);
        return (u.protocol === "http:" || u.protocol === "https:") && u.hostname !== "" ? u : null;
    } catch {
        return null;
    }
}

function proxyFor(target: URL, explicit: string | null): URL | null {
    if (explicit) {
        const u = httpUrl(explicit);
        if (!u) throw new InvalidArgumentError(`proxy must be an absolute http or https URL; got ${redactUrl(explicit)}`);
        return u;
    }
    if (noProxy(target.hostname)) return null;
    const name = target.protocol === "https:" ? "HTTPS_PROXY" : "HTTP_PROXY";
    // httpoxy: in a CGI process (REQUEST_METHOD set) HTTP_PROXY may come from a request header; use only
    // the lower-case http_proxy then
    const v = name === "HTTP_PROXY" && env("REQUEST_METHOD") !== null ? env("http_proxy") : envAnyCase(name);
    if (!v) return null;
    const u = httpUrl(v, true);
    if (!u) throw new InvalidArgumentError(`the ${name} environment variable is not a proxy URL: ${redactUrl(v)}`);
    return u;
}

const REDIRECTS = new Set([301, 302, 303, 307, 308]);
const MAX_REDIRECTS = 5;

/**
 * One GET that follows up to 5 redirects. A 6th redirect, a redirect from https to http and a
 * redirect with no usable Location are network errors.
 */
type Transfer = { range?: { start: number; length: number; total: number }; multi?: { limit: number; oversized?: boolean }; sink?: number; size?: number | null };
async function nodeGet(url: string, o: HttpOptions, transfer?: Transfer): Promise<HttpResponse> {
    let current = url;
    // decided by the URL asked for, not the redirect hop: a CDN may send the .gz from a URL with no suffix
    const keepGz = new URL(url).pathname.endsWith(".gz");
    for (let hop = 0; ; hop++) {
        const res = await nodeGetOnce(current, o, keepGz, transfer);
        if (!REDIRECTS.has(res.status)) return res;
        const loc = res.header("location");
        let next: URL;
        try {
            if (!loc) throw new Error("no Location header");
            next = new URL(loc, current);
        } catch (e) {
            throw new NetworkError(`HTTP ${res.status} with no usable Location: ${current}`, { url: current, status: res.status, cause: e });
        }
        if (next.protocol !== "http:" && next.protocol !== "https:") {
            throw new NetworkError(`redirect to ${next.protocol} refused: ${current}`, { url: current, status: res.status });
        }
        if (new URL(current).protocol === "https:" && next.protocol === "http:") {
            throw new NetworkError(`redirect from https to http refused: ${current} -> ${next.href}`, { url: current, status: res.status });
        }
        if (hop + 1 > MAX_REDIRECTS) throw new NetworkError(`more than ${MAX_REDIRECTS} redirects: ${url}`, { url, status: res.status });
        current = next.href;
    }
}

let extraCaCerts: readonly string[] | null = null;

/**
 * The CA certificates Node trusts by default: its root store plus NODE_EXTRA_CA_CERTS. Node 23.5+ and 22.15+ give
 * them with tls.getCACertificates("default"). Older Node (22.12) has only tls.rootCertificates, which leaves out
 * NODE_EXTRA_CA_CERTS, so the SDK adds that file itself. Node reads the variable once at start-up and
 * only warns when the file cannot be read, so the SDK reads it once too and skips a file it cannot read.
 */
function defaultCaCerts(): readonly string[] {
    if (typeof tls.getCACertificates === "function") return tls.getCACertificates("default");
    if (extraCaCerts === null) {
        const file = process.env.NODE_EXTRA_CA_CERTS;
        let extra: string[] = [];
        if (file) {
            try {
                extra = [fs.readFileSync(file, "latin1")];
            } catch {
                extra = [];
            }
        }
        extraCaCerts = extra;
    }
    return [...tls.rootCertificates, ...extraCaCerts];
}

/** Proxy-Authorization from the user and password of a proxy URL (percent-decoded), or none. */
function proxyAuth(proxy: URL): Record<string, string> {
    if (!proxy.username && !proxy.password) return {};
    let cred: string;
    try {
        cred = `${decodeURIComponent(proxy.username)}:${decodeURIComponent(proxy.password)}`;
    } catch (e) {
        // a bad %-escape in the user or password: the proxy setting is wrong, never a raw URIError
        throw new InvalidArgumentError(`the proxy's user or password is not valid percent-encoding (${(e as Error).message})`);
    }
    return { "Proxy-Authorization": `Basic ${Buffer.from(cred, "utf8").toString("base64")}` };
}

function nodeGetOnce(url: string, o: HttpOptions, keepGz: boolean, transfer?: Transfer): Promise<HttpResponse> {
    const target = new URL(url);
    const proxy = proxyFor(target, o.proxy);
    const connectMs = (o.timeout ?? 10) * 1000;
    const readMs = (o.timeout ?? 60) * 1000;
    const caPath = o.caFile ?? env("SSL_CERT_FILE");
    // a CA file that cannot be read is io, never a network error to retry
    const caPem = caPath && (target.protocol === "https:" || proxy?.protocol === "https:") ? Buffer.from(readFileOrIo(caPath)) : undefined;
    // the target is verified against caFile alone, as libcurl's CAINFO does
    const ca = target.protocol === "https:" ? caPem : undefined;
    // an https proxy against the default roots plus caFile: a caFile meant for the target must not drop the roots
    // the proxy's certificate chains to, and a private-CA proxy is trusted for http targets too
    const proxyCa = caPem ? [...defaultCaCerts(), caPem] : undefined;
    // and against its own name: without servername, Node takes the name from the Host header, the target's.
    // An IP gets "" (no SNI; the certificate is then checked against the IP).
    const proxyHost = proxy ? proxy.hostname.replace(/^\[|\]$/g, "") : "";
    const proxyName = net.isIP(proxyHost) ? "" : proxyHost;
    const fail = (message: string, cause?: unknown) => new NetworkError(`${message}: ${url}`, { url, cause });

    return new Promise<HttpResponse>((resolve, reject) => {
        let done = false;
        const finish = (err: Error | null, res?: HttpResponse) => {
            if (done) return;
            done = true;
            clearTimeout(connectTimer);
            if (err) reject(err);
            else resolve(res as HttpResponse);
        };
        const connectTimer = setTimeout(() => {
            req?.destroy();
            finish(fail("connect timeout"));
        }, connectMs);
        let req: http.ClientRequest | null = null;

        const onResponse = (res: http.IncomingMessage) => {
            clearTimeout(connectTimer);
            const headers = res.headers;
            const header = (n: string) => {
                const v = headers[n.toLowerCase()];
                return v === undefined ? null : Array.isArray(v) ? v.join(", ") : v;
            };
            if (REDIRECTS.has(res.statusCode ?? 0)) {
                res.destroy();
                finish(null, { status: res.statusCode ?? 0, header, body: new Uint8Array() });
                return;
            }
            const range = transfer?.range, multi = transfer?.multi;
            if (transfer && res.statusCode !== (range || multi ? 206 : 200)) {
                // Preserve status and Retry-After for the shared retry policy, without reading an error/full body.
                res.destroy();
                finish(null, { status: res.statusCode ?? 0, header, body: new Uint8Array() });
                return;
            }
            if (range && (res.statusCode !== 206 || header('content-range') !== `bytes ${range.start}-${range.start + range.length - 1}/${range.total}`
                || header('content-length') !== null && header('content-length') !== String(range.length)
                || header('content-encoding') !== null && header('content-encoding')?.toLowerCase() !== 'identity')) {
                res.destroy();
                finish(new NetworkError(`invalid Range response: ${url}`, { url, status: res.statusCode ?? null }));
                return;
            }
            if (multi && header('content-encoding') !== null && header('content-encoding')?.toLowerCase() !== 'identity') {
                res.destroy();
                finish(new NetworkError(`invalid multi-range response: ${url}`, { url, status: res.statusCode ?? null }));
                return;
            }
            const chunks: Buffer[] = [];
            let received = 0;
            res.setTimeout(readMs, () => {
                res.destroy();
                finish(fail("read timeout"));
            });
            res.on("data", (c: Buffer) => {
                received += c.length;
                const bound = range?.length ?? multi?.limit ?? transfer?.size;
                if (multi && received > multi.limit) {
                    // more than the spans asked for (a server that merged them with the bytes between): left
                    // unread, and the caller reads each span alone
                    multi.oversized = true; finish(null, { status: 206, header, body: new Uint8Array() }); res.destroy(); return;
                }
                if (bound != null && received > bound) { res.destroy(); finish(fail('response exceeds expected size')); return; }
                if (transfer?.sink !== undefined) {
                    try {
                        let sent = 0;
                        while (sent < c.length) sent += fs.writeSync(transfer.sink, c, sent, c.length - sent, received - c.length + sent);
                    } catch (e) { res.destroy(); finish(new FileError('cannot write downloaded file', { path: url, cause: e })); }
                } else chunks.push(c);
            });
            res.on("aborted", () => finish(fail("the connection closed before the body was complete")));
            res.on("error", (e) => finish(fail("the response failed", e)));
            res.on("end", () => {
                if (!res.complete) return finish(fail("the connection closed before the body was complete"));
                if (range && received !== range.length) return finish(fail('short Range response'));
                let body: Uint8Array = Buffer.concat(chunks);
                const enc = (res.headers["content-encoding"] ?? "").toLowerCase();
                // a .gz file sent with Content-Encoding: gzip (some CDNs) is the file itself: keep the bytes
                if ((enc === "gzip" || enc === "x-gzip") && !keepGz) {
                    try {
                        body = zlib.gunzipSync(body);
                    } catch (e) {
                        return finish(fail("the gzip body is broken", e));
                    }
                }
                const headers = res.headers;
                finish(null, {
                    status: res.statusCode ?? 0,
                    header: (n) => {
                        const v = headers[n.toLowerCase()];
                        return v === undefined ? null : Array.isArray(v) ? v.join(", ") : v;
                    },
                    body,
                });
            });
        };
        const onError = (e: Error) => finish(fail("request failed", e));

        const mod = target.protocol === "https:" ? https : http;
        if (!proxy) {
            req = mod.get(target, { headers: o.headers, ca }, onResponse);
        } else if (target.protocol === "http:") {
            // an https:// proxy is reached over TLS; an http:// one in the clear
            const pmod = proxy.protocol === "https:" ? https : http;
            req = pmod.get({
                host: proxy.hostname, port: proxy.port || (proxy.protocol === "https:" ? 443 : 80), path: target.href,
                headers: { ...o.headers, Host: target.host, ...proxyAuth(proxy) }, ca: proxyCa, servername: proxyName,
            }, onResponse);
        } else {
            const pmod = proxy.protocol === "https:" ? https : http;
            const c = pmod.request({
                host: proxy.hostname, port: proxy.port || (proxy.protocol === "https:" ? 443 : 80), method: "CONNECT",
                path: `${target.hostname}:${target.port || 443}`, ca: proxyCa, servername: proxyName,
                headers: { Host: `${target.hostname}:${target.port || 443}`, ...proxyAuth(proxy) },
            });
            req = c;
            c.on("connect", (res: http.IncomingMessage, socket: Duplex) => {
                if (res.statusCode !== 200) {
                    socket.destroy();
                    return finish(new NetworkError(`the proxy refused CONNECT (${res.statusCode}): ${url}`, { url, status: res.statusCode ?? null }));
                }
                req = https.get(target, {
                    headers: o.headers,
                    createConnection: () => tls.connect({ socket, servername: target.hostname, ca }),
                } as https.RequestOptions, onResponse);
                req.on("error", onError);
            });
            c.end();
        }
        req.on("error", onError);
    });
}

async function nodeTransfer(url: string, options: HttpOptions, transfer: Transfer): Promise<HttpResponse> {
    const platform = nodePlatform();
    platform.get = async () => {
        if (transfer.sink !== undefined) {
            try { fs.ftruncateSync(transfer.sink, 0); }
            catch (error) { throw new FileError('cannot restart downloaded file', { path: url, cause: error }); }
        }
        return nodeGet(url, options, transfer);
    };
    const response = await httpGet({ platform, store: null, baseUrl: url, offline: false,
        timeout: options.timeout, proxy: options.proxy, caFile: options.caFile,
        userAgent: options.headers['User-Agent'] ?? SDK_ID, onNetworkError: 'raise', logger: null,
        mode: 'stream', commercialOnly: false }, url);
    if (transfer.multi) return response;
    if (response.status !== (transfer.range ? 206 : 200)) {
        throw new NetworkError(`HTTP ${response.status}: ${url}`, { url, status: response.status });
    }
    return response;
}

export async function range(url: string, options: HttpOptions, start: number, length: number, total: number): Promise<Uint8Array> {
    const response = await nodeTransfer(url, { ...options, headers: { ...options.headers, Range: `bytes=${start}-${start + length - 1}`, 'Accept-Encoding': 'identity' } }, { range: { start, length, total } });
    return response.body;
}

/** @internal [start, length] of a Content-Range "bytes a-b/total", or null. */
function contentRange(value: string | null, total: number): [number, number] | null {
    const m = /^\s*bytes\s+([0-9]+)-([0-9]+)\/([0-9]+)\s*$/.exec(value ?? '');
    if (!m || Number(m[3]) !== total || Number(m[2]) < Number(m[1]) || Number(m[2]) >= total) return null;
    return [Number(m[1]), Number(m[2]) - Number(m[1]) + 1];
}

/** @internal The [start, bytes] parts of a multipart/byteranges body; throws Error when it is not one. */
export function multipartByteranges(body: Uint8Array, contentType: string, total: number): [number, Uint8Array][] {
    const m = /boundary=(?:"([^"]+)"|([^;\s]+))/i.exec(contentType);
    if (!m) throw new Error('no multipart boundary');
    const delimiter = Buffer.from(`--${m[1] ?? m[2]}`, 'latin1'), bytes = Buffer.from(body.buffer, body.byteOffset, body.byteLength);
    let position = bytes.indexOf(delimiter);
    if (position < 0) throw new Error('no multipart delimiter');
    const parts: [number, Uint8Array][] = [];
    for (;;) {
        position += delimiter.length;
        if (bytes.toString('latin1', position, position + 2) === '--') return parts;
        const start = bytes.indexOf('\r\n', position), end = start < 0 ? -1 : bytes.indexOf('\r\n\r\n', start);
        if (start < 0 || end < 0) throw new Error('truncated multipart headers');
        const headers = new Map<string, string>();
        for (const line of bytes.toString('latin1', start + 2, end).split('\r\n')) {
            const colon = line.indexOf(':');
            headers.set((colon < 0 ? line : line.slice(0, colon)).trim().toLowerCase(), colon < 0 ? '' : line.slice(colon + 1).trim());
        }
        const span = contentRange(headers.get('content-range') ?? null, total);
        if (!span) throw new Error('a multipart part has no valid Content-Range');
        const data = bytes.subarray(end + 4, end + 4 + span[1]);
        position = end + 4 + span[1];
        if (data.length !== span[1] || bytes.toString('latin1', position, position + 2) !== '\r\n' || !bytes.subarray(position + 2, position + 2 + delimiter.length).equals(delimiter)) {
            throw new Error('a multipart part is truncated');
        }
        parts.push([span[0], new Uint8Array(data)]);
        position += 2;
    }
}

/** The parts of one multi-range answer, or [] when the server did not answer 206 or sent more bytes than the spans
 * and their part headers need. */
async function multiRange(url: string, options: HttpOptions, spans: readonly [number, number][], total: number): Promise<[number, Uint8Array][]> {
    const header = `bytes=${spans.map(([s, n]) => `${s}-${s + n - 1}`).join(',')}`;
    const limit = spans.reduce((sum, [, n]) => sum + n, 0) + 256 * spans.length + 1024;
    let response: HttpResponse;
    const multi: { limit: number; oversized?: boolean } = { limit };
    try {
        response = await nodeTransfer(url, { ...options, headers: { ...options.headers, Range: header, 'Accept-Encoding': 'identity' } }, { multi });
    } catch (error) {
        // a 4xx other than 429: the server refuses this request, not each span
        if (error instanceof NetworkError && error.status !== null && error.status >= 400 && error.status < 500 && error.status !== 429) return [];
        throw error;
    }
    if (response.status !== 206 || multi.oversized) return [];
    const type = response.header('content-type') ?? '';
    if (!type.toLowerCase().startsWith('multipart/byteranges')) {
        const span = contentRange(response.header('content-range'), total);
        if (!span || span[1] !== response.body.length) throw new NetworkError(`invalid multi-range response: ${url}`, { url, status: 206 });
        return [[span[0], response.body]];
    }
    try { return multipartByteranges(response.body, type, total); }
    catch (cause) { throw new NetworkError(`invalid multipart/byteranges response (${(cause as Error).message}): ${url}`, { url, status: 206, cause }); }
}

/**
 * @internal Several bounded immutable compressed spans: [start, bytes] for every [start, length] asked for. Spans go
 * in multi-range requests of at most MULTI_RANGE_MAX ranges and MULTI_RANGE_MAX_BYTES bytes. A span that a
 * multi-range answer does not cover (the server sent 200, one part, or ignored the request) is read with its own
 * Range request, at most RANGE_CONCURRENCY at once. Any failure is thrown; nothing is partial.
 */
export async function ranges(url: string, options: HttpOptions, spans: readonly [number, number][], total: number): Promise<[number, Uint8Array][]> {
    const sorted = [...new Map(spans.map(span => [`${span[0]}:${span[1]}`, span])).values()].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
    if (sorted.some(([s, n]) => s < 0 || n <= 0 || s + n > total) || sorted.some((span, i) => i > 0 && sorted[i - 1][0] + sorted[i - 1][1] > span[0])) {
        throw new InvalidArgumentError('invalid compressed Range bounds');
    }
    const groups: [number, number][][] = [];
    for (const span of sorted) {
        const group = groups[groups.length - 1];
        if (!group || group.length === MULTI_RANGE_MAX || group.reduce((sum, [, n]) => sum + n, 0) + span[1] > MULTI_RANGE_MAX_BYTES) groups.push([span]);
        else group.push(span);
    }
    const out: [number, Uint8Array][] = [], missing: [number, number][] = [];
    const multi = groups.filter(group => group.length > 1);
    for (const group of groups) if (group.length === 1) missing.push(...group);
    // the multi-range requests, RANGE_CONCURRENCY at once
    await pool(multi.length, async (i) => {
        const group = multi[i], parts = await multiRange(url, options, group, total);
        for (const [s, n] of group) {
            const part = parts.find(([p, data]) => p <= s && s + n <= p + data.length);
            if (part) out.push([s, part[1].slice(s - part[0], s - part[0] + n)]);
            else missing.push([s, n]);
        }
    });
    await pool(missing.length, async (i) => { const [s, n] = missing[i]; out.push([s, await range(url, options, s, n, total)]); });
    return out;
}

/** Run task(0) .. task(count - 1), at most RANGE_CONCURRENCY at once; the first failure is thrown, and no task
 * starts after it. */
async function pool(count: number, task: (index: number) => Promise<void>): Promise<void> {
    let next = 0;
    const worker = async () => {
        while (next < count) {
            try { await task(next++); } catch (error) { next = count; throw error; }
        }
    };
    const results = await Promise.allSettled(Array.from({ length: Math.min(RANGE_CONCURRENCY, count) }, worker));
    const failed = results.find(r => r.status === 'rejected');
    if (failed) throw (failed as PromiseRejectedResult).reason;
}

function gunzipMember(bytes: Uint8Array): Uint8Array { return zlib.gunzipSync(bytes, { maxOutputLength: 65536 }); }

function lockRecord(dir: string): () => void {
    const deadline = Date.now() + lockTimers.staleMs;
    while (!tryLockSync(dir)) {
        if (Date.now() >= deadline) throw new CacheError(`timed out taking ${dir}/.lock`, { path: dir });
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, lockTimers.pollMs);
    }
    const lock = path.join(dir, '.lock'), token = randomBytes(16).toString('hex');
    const identity = fs.statSync(lock);
    try { writeAtomicSync(path.join(lock, 'owner.json'), new TextEncoder().encode(JSON.stringify({ token, pid: process.pid, started_at: new Date().toISOString() }))); }
    catch (error) { fs.rmSync(lock, { recursive: true, force: true }); throw error; }
    return () => {
        try {
            const current = fs.statSync(lock);
            const owner: unknown = JSON.parse(fs.readFileSync(path.join(lock, 'owner.json'), 'utf8'));
            if (current.ino === identity.ino && current.dev === identity.dev && typeof owner === 'object' && owner !== null && 'token' in owner && owner.token === token) fs.rmSync(lock, { recursive: true });
        } catch (error) { if (!isErrno(error, 'ENOENT')) throw new CacheError(`cannot release ${lock}`, { path: lock, cause: error }); }
    };
}

function hashFile(file: string): { digest: string; size: number } | null {
    if (statSize(file) === null) return null;
    const reader = openLineReader(file);
    const hash = createSha256State();
    let size = 0;
    try {
        for (;;) {
            const chunk = reader.read(size, 65536);
            if (!chunk.length) break;
            hash.update(chunk); size += chunk.length;
        }
        return { digest: hash.digest(), size };
    } finally { reader.closeStrict(); }
}

/** @internal Decode only the authenticated small discovery index to its existing derived cache file. */
export async function inflateIndex(bytes: Uint8Array, file: string, expected: string): Promise<number> {
    const temporary = tmpName(path.dirname(file));
    const hash = createSha256State();
    let size = 0;
    try {
        const inflater = zlib.createGunzip();
        inflater.on('data', (chunk: Buffer) => { hash.update(chunk); size += chunk.length; });
        // fsync the handle that wrote the file: Windows refuses fsync on a read-only handle (EPERM)
        const fd = fs.openSync(temporary, 'w', 0o644);
        try {
            await pipeline(Readable.from([bytes]), inflater, fs.createWriteStream(temporary, { fd, autoClose: false }));
            fs.fsyncSync(fd);
        } finally { fs.closeSync(fd); }
        const actual = hash.digest();
        if (actual !== expected) throw new ChecksumError('decoded discovery index checksum differs', { file, expected, actual });
        fs.renameSync(temporary, file);
        return size;
    } finally { fs.rmSync(temporary, { force: true }); }
}

function prepareIndexFile(bytes: Uint8Array, file: string, sha256: string): number {
    const existing = hashFile(file);
    if (existing?.digest === sha256) return existing.size;
    const result = runBlocking(new URL('./range-worker.js', import.meta.url), { op: 'inflate', bytes, file, sha256 });
    if (!result.ok || result.size === undefined) {
        if (result.code === 'checksum_mismatch') throw new ChecksumError(result.message ?? 'decoded discovery differs', { file, expected: sha256, actual: result.actual ?? null });
        throw new FileError(result.message ?? 'cannot prepare discovery index', { path: file });
    }
    return result.size;
}

async function downloadFiles(dir: string, files: Parameters<NodeMod['downloadFiles']>[1], options: HttpOptions, warn: (message: string) => void): Promise<string[]> {
    mkdirp(dir);
    const staged: [string, string][] = [];
    try {
        for (const file of files) {
            const temp = tmpName(dir);
            staged.push([temp, path.join(dir, file.name)]);
            if (file.bytes) writeFsyncSync(temp, file.bytes);
            // r+, not r: Windows refuses fsync on a read-only handle (EPERM)
            else if (file.source) { fs.copyFileSync(file.source, temp); const fd = fs.openSync(temp, 'r+'); try { fs.fsyncSync(fd); } finally { fs.closeSync(fd); } }
            else {
                if (!file.url) throw new FileError('download has no source', { path: file.name });
                const fd = fs.openSync(temp, 'w');
                try { await nodeTransfer(file.url, { ...options, headers: { ...options.headers, 'Accept-Encoding': 'identity' } }, { sink: fd, size: file.size }); fs.fsyncSync(fd); }
                finally { fs.closeSync(fd); }
            }
            const measured = hashFile(temp);
            if (!measured || measured.digest !== file.sha256 || file.size !== null && measured.size !== file.size) throw new ChecksumError(`${file.name}: downloaded checksum differs`, { file: file.name, expected: file.sha256, actual: measured?.digest ?? null });
        }
        renameAllIn(staged, warn);
        return staged.map(([, dest]) => dest);
    } finally { for (const [temp] of staged) fs.rmSync(temp, { force: true }); }
}

export function nodePlatform(): Platform {
    return {
        name: "node",
        sha256: async (b) => sha256Sync(b),
        gunzip: async (b) => gunzipSync(b),
        get: nodeGet,
        cache: async (root) => new NodeCache(root ?? defaultCacheRoot()),
        env,
        sleep: (s) => new Promise((r) => setTimeout(r, s * 1000)),
    };
}

// ------------------------------------------------------------------ files outside the cache

export const nodePath: NodePath = path;

export function exists(p: string): boolean {
    return fs.existsSync(p);
}

export function mkdirp(dir: string): void {
    try {
        fs.mkdirSync(dir, { recursive: true });
    } catch (e) {
        throw new FileError(`cannot create ${dir}`, { path: dir, cause: e });
    }
}

/** The names in a cache directory, or [] when it does not exist. Any other failure is cache. */
export function listDir(dir: string): string[] {
    try {
        return fs.readdirSync(dir);
    } catch (e) {
        if (isErrno(e, "ENOENT") || isErrno(e, "ENOTDIR")) return [];
        throw new CacheError(`cannot read the cache directory ${dir}`, { path: dir, cause: e });
    }
}

/** Throws io unless the file can be read (a ca_file). */
export function checkReadable(file: string): void {
    try {
        fs.accessSync(file, fs.constants.R_OK);
        if (!fs.statSync(file).isFile()) throw new Error("not a file");
    } catch (e) {
        throw new FileError(`cannot read ${file}`, { path: file, cause: e });
    }
}

export function removeFileSync(file: string): void {
    fs.rmSync(file, { force: true });
}

/** Remove a directory tree; throws when any of it is left (rmSync can report success on a read-only tree). */
export function removeDirSync(dir: string): void {
    fs.rmSync(dir, { recursive: true, force: true });
    if (fs.existsSync(dir)) throw new Error(`${dir} is still there after the removal`);
}

/**
 * Write files into a caller's folder, all or nothing. Each file goes to a temporary file in
 * `dir` (fsynced); only when all of them are there are they renamed into place, in the order given. Each original that
 * a new file replaces is first renamed aside to a `.tmp-bak-` name in `dir`. If any rename fails, every original is
 * restored and the new files renamed in are removed, so `dir` is as it was: FileError. If a restore fails too, the
 * error lists the paths that changed. Returns the paths written.
 */
export function writeAllInto(dir: string, files: readonly (readonly [string, Uint8Array])[], warn: (message: string) => void): string[] {
    const staged: [string, string][] = [];
    try {
        for (const [name, bytes] of files) {
            const dest = path.join(dir, name);
            const tmp = tmpName(dir);
            staged.push([tmp, dest]);
            try {
                writeFsyncSync(tmp, bytes);
            } catch (e) {
                throw new FileError(`cannot write ${dest}`, { path: dest, cause: e });
            }
        }
        renameAllIn(staged, warn);
        const written = staged.map(([, dest]) => dest);
        staged.length = 0;
        return written;
    } finally {
        for (const [tmp] of staged) {
            try { fs.rmSync(tmp, { force: true }); } catch { /* best effort */ }
        }
    }
}

function renameAllIn(staged: readonly (readonly [string, string])[], warn: (message: string) => void): void {
    const aside = new Map<string, string>(); // destination -> its original, renamed aside
    const placed: string[] = []; // destinations a new file was renamed into
    let dest = "";
    const why = (e: unknown) => (e instanceof Error ? e.message : String(e));
    try {
        for (const [, d] of staged) {
            dest = d;
            let st: fs.Stats | null = null;
            try {
                st = fs.lstatSync(d);
            } catch (e) {
                if (!isErrno(e, "ENOENT")) throw e;
            }
            if (st && !st.isDirectory()) {
                const bak = path.join(path.dirname(d), `.tmp-bak-${process.pid}-${randomBytes(6).toString("hex")}`);
                fs.renameSync(d, bak);
                aside.set(d, bak);
            }
        }
        for (const [tmp, d] of staged) {
            dest = d;
            fs.renameSync(tmp, d);
            placed.push(d);
        }
    } catch (e) {
        const changed: string[] = [];
        for (const p of [...placed].reverse()) {
            try {
                const bak = aside.get(p);
                if (bak === undefined) fs.unlinkSync(p);
                else {
                    fs.renameSync(bak, p);
                    aside.delete(p);
                }
            } catch (x) {
                warn(`download: cannot restore ${p}: ${why(x)}`);
                changed.push(p);
            }
        }
        for (const [p, bak] of aside) {
            if (changed.includes(p)) continue;
            try {
                fs.renameSync(bak, p);
            } catch (x) {
                warn(`download: cannot restore ${p} from ${bak}: ${why(x)}`);
                changed.push(p);
            }
        }
        const more = changed.length === 0 ? ""
            : `; these paths changed and could not be restored: ${changed.join(", ")} (an original that is not back is in a .tmp-bak- file next to it)`;
        throw new FileError(`cannot write ${dest}${more}`, { path: dest, cause: e });
    }
    for (const [p, bak] of aside) {
        try {
            fs.rmSync(bak, { force: true });
        } catch (x) { // the new file is in place; only the old copy is left over
            warn(`download: cannot remove ${bak} (the replaced ${p}): ${why(x)}`);
        }
    }
}

// ------------------------------------------------------------------ blocking helper for autoUpdate

/**
 * Run a worker module and block until it answers. The query that triggers an automatic update must
 * already see the new release, and JavaScript queries are synchronous, so the check runs
 * to completion in a short-lived worker thread while the calling thread waits.
 *
 * The worker is started through a bootstrap that always posts an answer and wakes the caller, also when the
 * module fails to load or throws outside its own try, so the wait ends when the worker ends, not after
 * the timeout. The worker is terminated after the wait; a lock it held is then stale and taken over.
 */
export function runBlocking(url: URL, data: unknown, timeoutMs = 600_000): BlockingResult {
    const sab = new SharedArrayBuffer(4);
    const flag = new Int32Array(sab);
    const { port1, port2 } = new MessageChannel();
    const boot = `
const { workerData } = require("node:worker_threads");
const { port, sab, url } = workerData;
const flag = new Int32Array(sab);
import(url).catch((e) => {
    // the module failed to load, or failed after it ran (for example a DataCloneError when it posted its result):
    // say what failed, and send the error itself as the cause
    const name = e && e.name ? e.name : "Error";
    const message = e && e.message ? e.message : String(e);
    port.postMessage({ ok: false, message: "the update check failed: " + name + ": " + message,
                       cause: { name, message, stack: e && e.stack ? String(e.stack) : undefined } });
}).finally(() => {
    Atomics.store(flag, 0, 1);
    Atomics.notify(flag, 0);
});`;
    const w = new Worker(boot, { eval: true, workerData: { port: port2, sab, data, url: url.href }, transferList: [port2] });
    // an error event after the wait must not become an uncaught exception in the host
    w.on("error", () => undefined);
    try {
        Atomics.wait(flag, 0, 0, timeoutMs);
        const msg = receiveMessageOnPort(port1);
        if (!msg) return { ok: false, message: "the update check did not finish" };
        return msg.message as BlockingResult;
    } finally {
        port1.close();
        void w.terminate();
    }
}

/** @internal What client.ts uses, through "#node" (node-api.ts). */
export const nodeApi: NodeMod = {
    nodePlatform, nodePath, sha256Sync, createSha256State, gunzipSync, defaultCacheRoot, writeAtomicSync, readIfExists, statSize, readFileOrIo,
    openLineReader, exists, mkdirp, listDir, checkReadable, removeFileSync, removeDirSync, tryLockSync, prunePartialSync, writeAllInto, runBlocking,
    range, gunzipMember, hashFile, prepareIndexFile, downloadFiles, lockRecord,
};
