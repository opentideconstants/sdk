import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { range, nodeApi } from '../dist/node.js';

const body = Buffer.from('exact bounded station bytes');
const options = { headers: { 'User-Agent': 'retry-regression' }, timeout: 2, proxy: null, caFile: null };

async function transport(run) {
    const attempts = new Map();
    const times = new Map();
    const server = createServer((request, response) => {
        const attempt = (attempts.get(request.url) ?? 0) + 1;
        attempts.set(request.url, attempt);
        times.set(request.url, [...(times.get(request.url) ?? []), performance.now()]);
        assert.equal(request.headers['accept-encoding'], 'identity');
        assert.equal(request.headers['user-agent'], options.headers['User-Agent']);
        const fault = request.url.slice(1);
        if (fault === '404' || fault === '503-always' || attempt === 1 && ['503', '429', 'retry-after'].includes(fault)) {
            response.writeHead(fault === '404' ? 404 : fault === '429' ? 429 : 503,
                { 'Retry-After': fault === 'retry-after' ? '1' : '0', 'Content-Length': 0 });
            response.end();
            return;
        }
        if (fault === 'ignored') {
            response.writeHead(200, { 'Content-Length': 500_000_000 });
            response.flushHeaders();
            return;
        }
        const isRange = request.headers.range !== undefined;
        if (isRange) assert.equal(request.headers.range, `bytes=0-${body.length - 1}`);
        response.writeHead(isRange ? 206 : 200, { 'Content-Length': body.length,
            ...(isRange ? { 'Content-Range': `bytes 0-${body.length - 1}/${body.length}` } : {}) });
        if (fault === 'short' && attempt === 1) {
            response.flushHeaders();
            response.write(body.subarray(0, 5), () => response.socket.destroy());
        } else response.end(body);
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try { await run(`http://127.0.0.1:${server.address().port}`, attempts, times); }
    finally { await new Promise(resolve => server.close(resolve)); }
}

test('BGZF Range retries real transient HTTP responses and preserves permanent/header rejection', async () => {
    await transport(async (base, attempts, times) => {
        for (const fault of ['503', '429', 'short', 'retry-after']) {
            assert.deepEqual(await range(`${base}/${fault}`, options, 0, body.length, body.length), body);
            assert.equal(attempts.get(`/${fault}`), 2);
        }
        assert.ok(times.get('/retry-after')[1] - times.get('/retry-after')[0] >= 900);
        assert.ok(times.get('/short')[1] - times.get('/short')[0] >= 900);
        for (const [fault, status, count] of [['404', 404, 1], ['ignored', 200, 1], ['503-always', 503, 3]]) {
            await assert.rejects(range(`${base}/${fault}`, options, 0, body.length, body.length),
                error => error.code === 'network' && error.status === status);
            assert.equal(attempts.get(`/${fault}`), count);
        }
    });
});

test('BGZF streaming transfers restart the real staged file after transient HTTP and partial bodies', async () => {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'otc-transfer-retry-'));
    try {
        await transport(async (base, attempts) => {
            for (const fault of ['503', '429', 'short']) {
                const written = await nodeApi.downloadFiles(directory, [{ name: fault, url: `${base}/${fault}`,
                    sha256: createHash('sha256').update(body).digest('hex'), size: body.length, source: null, bytes: null }], options,
                    message => assert.fail(message));
                assert.deepEqual(written, [path.join(directory, fault)]);
                assert.deepEqual(fs.readFileSync(written[0]), body);
                assert.equal(attempts.get(`/${fault}`), 2);
            }
            for (const [fault, status, count] of [['404', 404, 1], ['503-always', 503, 3]]) {
                await assert.rejects(nodeApi.downloadFiles(directory, [{ name: fault, url: `${base}/${fault}`,
                    sha256: createHash('sha256').update(body).digest('hex'), size: body.length, source: null, bytes: null }], options,
                    message => assert.fail(message)), error => error.code === 'network' && error.status === status);
                assert.equal(attempts.get(`/${fault}`), count);
                assert.equal(fs.existsSync(path.join(directory, fault)), false);
            }
            assert.equal(fs.readdirSync(directory).some(name => name.startsWith('.tmp-')), false);
        });
    } finally { fs.rmSync(directory, { recursive: true, force: true }); }
});
