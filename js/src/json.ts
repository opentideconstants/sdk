// JSON helpers for tolerant reading.
export type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
/** A parsed JSON object, as the file gives it. */
export type JsonObject = { readonly [key: string]: Json };

/** @internal Parse-boundary provenance used only for retained source authentication. */
const numberTokens = new WeakMap<object, Map<string, {token: string; value: number}>>();
/** @internal Record lexical numeric classes without adding keys to parsed source values. */
export function retainNumberTokens(text: string, value: Json): void {
    let at = 0;
    const whitespace = () => { while (/\s/.test(text[at] ?? '') && at < text.length) at++; };
    const string = (): string => {
        const start = at++;
        while (at < text.length) {
            const c = text[at++];
            if (c === '\\') at++;
            else if (c === '"') break;
        }
        return JSON.parse(text.slice(start, at)) as string;
    };
    const walk = (parent: object, key: string, current: Json): void => {
        whitespace();
        const c = text[at];
        if (c === '{') {
            at++; whitespace();
            while (text[at] !== '}') {
                const name = string(); whitespace(); at++;
                walk(current as object, name, isObject(current) ? current[name] ?? null : null);
                whitespace(); if (text[at] !== ',') break;
                at++; whitespace();
            }
            at++;
        } else if (c === '[') {
            at++; whitespace(); let index = 0;
            while (text[at] !== ']') {
                walk(current as object, String(index), Array.isArray(current) ? current[index] ?? null : null);
                index++; whitespace(); if (text[at] !== ',') break;
                at++; whitespace();
            }
            at++;
        } else if (c === '"') string();
        else {
            const start = at;
            while (at < text.length && !/[\s,\]}]/.test(text[at] as string)) at++;
            const token = text.slice(start, at);
            if (/^-?\d/.test(token) && typeof current === 'number' && typeof parent === 'object' && parent !== null) {
                let tokens = numberTokens.get(parent);
                if (!tokens) { tokens = new Map(); numberTokens.set(parent, tokens); }
                tokens.set(key, {token, value: current});
            }
        }
    };
    walk({value}, 'value', value);
}

/** @internal Preserve private numeric classes when authenticating a copy minus specified fields. */
export function bindingWithout(value: JsonObject, omitted: readonly string[]): {[key: string]: Json} {
    const copy = Object.fromEntries(Object.entries(value).filter(([key]) => !omitted.includes(key)));
    const tokens = numberTokens.get(value);
    if (tokens) numberTokens.set(copy, new Map([...tokens].filter(([key]) => !omitted.includes(key))));
    return copy;
}

function scalarOrder(a: string, b: string): number {
    const left = Array.from(a), right = Array.from(b);
    for (let i = 0; i < Math.min(left.length, right.length); i++) {
        const difference = (left[i]?.codePointAt(0) ?? 0) - (right[i]?.codePointAt(0) ?? 0);
        if (difference) return difference;
    }
    return left.length - right.length;
}

function bindingFloat(value: number): string {
    if (Object.is(value, -0)) return '-0.0';
    const negative = value < 0, plain = Math.abs(value).toString();
    const [mantissa = '', power] = plain.split('e');
    const dot = mantissa.indexOf('.');
    let digits = mantissa.replace('.', ''), exponent = (power === undefined ? 0 : Number(power)) + (dot < 0 ? mantissa.length : dot) - 1;
    while (digits.startsWith('0') && digits.length > 1) { digits = digits.slice(1); exponent--; }
    while (digits.endsWith('0') && digits.length > 1) digits = digits.slice(0, -1);
    let result: string;
    if (value === 0) result = '0.0';
    else if (exponent < -4 || exponent >= 16) {
        result = digits[0] + (digits.length > 1 ? '.' + digits.slice(1) : '') + 'e' + (exponent < 0 ? '-' : '+') + String(Math.abs(exponent)).padStart(2, '0');
    } else {
        const position = exponent + 1;
        result = position <= 0 ? '0.' + '0'.repeat(-position) + digits
            : position >= digits.length ? digits + '0'.repeat(position - digits.length) + '.0'
                : digits.slice(0, position) + '.' + digits.slice(position);
    }
    return (negative ? '-' : '') + result;
}

/** @internal Python's retained-binding JSON bytes; deliberately separate from encode_cache_json cache JSON. */
export function bindingJson(value: Json): string {
    const encode = (current: Json, parent?: object, key?: string): string => {
        if (typeof current === 'number') {
            if (!Number.isFinite(current)) throw new TypeError('nonfinite retained-binding JSON number');
            const provenance = parent && key !== undefined ? numberTokens.get(parent)?.get(key) : undefined;
            if (provenance && Object.is(provenance.value, current)) {
                if (!/[.eE]/.test(provenance.token)) return BigInt(provenance.token).toString();
                return bindingFloat(current);
            }
            return Number.isInteger(current) && !Object.is(current, -0) ? String(current) : bindingFloat(current);
        }
        if (Array.isArray(current)) return '[' + current.map((item, index) => encode(item, current, String(index))).join(',') + ']';
        if (isObject(current)) return '{' + Object.keys(current).sort(scalarOrder).map(name => JSON.stringify(name) + ':' + encode(current[name] ?? null, current, name)).join(',') + '}';
        return JSON.stringify(current);
    };
    return encode(value);
}

/** @internal Synchronous, browser-safe retained-binding authentication. */
export function bindingHash(value: Json): string { return bindingTextHash(bindingJson(value)); }

/** @internal Hash original response text without JSON re-encoding. */
export function bindingTextHash(text: string): string {
    const bytes = new TextEncoder().encode(text), size = Math.ceil((bytes.length + 9) / 64) * 64;
    const padded = new Uint8Array(size); padded.set(bytes); padded[bytes.length] = 0x80;
    const view = new DataView(padded.buffer), bits = bytes.length * 8;
    view.setUint32(size - 8, Math.floor(bits / 0x100000000)); view.setUint32(size - 4, bits >>> 0);
    const h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
    const k = [0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2];
    const rotate = (n: number, count: number) => (n >>> count) | (n << (32 - count));
    const w = new Int32Array(64);
    for (let offset = 0; offset < size; offset += 64) {
        for (let i = 0; i < 16; i++) w[i] = view.getInt32(offset + i * 4);
        for (let i = 16; i < 64; i++) {
            const x = w[i - 15] as number, y = w[i - 2] as number;
            w[i] = ((rotate(x,7) ^ rotate(x,18) ^ (x >>> 3)) + (w[i - 16] as number) + (rotate(y,17) ^ rotate(y,19) ^ (y >>> 10)) + (w[i - 7] as number)) | 0;
        }
        let [a,b,c,d,e,f,g,j] = h as [number,number,number,number,number,number,number,number];
        for (let i = 0; i < 64; i++) {
            const t1 = (j + (rotate(e,6)^rotate(e,11)^rotate(e,25)) + ((e&f)^(~e&g)) + (k[i] as number) + (w[i] as number)) | 0;
            const t2 = ((rotate(a,2)^rotate(a,13)^rotate(a,22)) + ((a&b)^(a&c)^(b&c))) | 0;
            j=g; g=f; f=e; e=(d+t1)|0; d=c; c=b; b=a; a=(t1+t2)|0;
        }
        [a,b,c,d,e,f,g,j].forEach((n,i) => { h[i] = ((h[i] as number) + n) | 0; });
    }
    return h.map(n => (n >>> 0).toString(16).padStart(8,'0')).join('');
}

/** @internal */
export function isObject(v: unknown): v is { [key: string]: Json } {
    return typeof v === "object" && v !== null && !Array.isArray(v);
}

/** @internal */
export function str(o: JsonObject | null | undefined, k: string): string | null {
    const v = o ? o[k] : undefined;
    return typeof v === "string" ? v : null;
}

/** @internal */
export function num(o: JsonObject | null | undefined, k: string): number | null {
    const v = o ? o[k] : undefined;
    return typeof v === "number" ? v : null;
}

/** @internal */
export function obj(o: JsonObject | null | undefined, k: string): JsonObject | null {
    const v = o ? o[k] : undefined;
    return isObject(v) ? v : null;
}

/** @internal */
export function arr(o: JsonObject | null | undefined, k: string): readonly Json[] {
    const v = o ? o[k] : undefined;
    return Array.isArray(v) ? v : [];
}

/** @internal The value as given, or null when absent. */
export function val(o: JsonObject | null | undefined, k: string): Json {
    const v = o ? o[k] : undefined;
    return v === undefined ? null : v;
}

/** @internal Freeze a parsed JSON value in place, deeply. */
export function deepFreeze<T>(v: T): T {
    if (typeof v === "object" && v !== null && !Object.isFrozen(v)) {
        Object.freeze(v);
        for (const k of Object.keys(v)) deepFreeze((v as Record<string, unknown>)[k]);
    }
    return v;
}

/** @internal An enum value, or "other" for a value this SDK does not know. */
export function en<T extends string>(v: Json | undefined, allowed: readonly T[]): T | "other" | null {
    if (v === null || v === undefined) return null;
    return typeof v === "string" && (allowed as readonly string[]).includes(v) ? (v as T) : "other";
}

/** An RFC 3339 date-time: a full date, a time with seconds, an optional fraction, and Z or an offset. */
const RFC3339 = /^(([0-9]{4})-([0-9]{2})-([0-9]{2}))[Tt ](([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.[0-9]+)?)([Zz]|[+-]([0-9]{2}):([0-9]{2}))$/;

/** @internal The days in a month of the proleptic Gregorian calendar (month 1 to 12). */
export function daysInMonth(y: number, m: number): number {
    if (m === 2) return (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0 ? 29 : 28;
    return [4, 6, 9, 11].includes(m) ? 30 : 31;
}

/**
 * @internal An RFC 3339 time as a Date, or null. A string without a zone offset is not read as local time, so the
 * result never depends on the host's time zone. Impossible calendar fields, hour 24, a leap second :60
 * and a time out of years 1 to 9999 in UTC are malformed (null): Date would roll them over.
 */
export function time(v: Json | undefined): Date | null {
    if (typeof v !== "string") return null;
    const m = RFC3339.exec(v);
    if (!m) return null;
    const [y, mo, d, h, mi, s] = [m[2], m[3], m[4], m[6], m[7], m[8]].map(Number) as [number, number, number, number, number, number];
    if (mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo) || h > 23 || mi > 59 || s > 59) return null;
    if (m[10] !== undefined && (Number(m[10]) > 23 || Number(m[11]) > 59)) return null;
    const t = new Date(`${m[1]}T${m[5]}${(m[9] ?? "").toUpperCase()}`);
    const year = t.getUTCFullYear();
    return Number.isNaN(t.getTime()) || year < 1 || year > 9999 ? null : t;
}
