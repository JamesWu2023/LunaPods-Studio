import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { cameraPlannerRuntime } from '../camera-planner.mjs';
import { prepareCameraPlanner } from '../tools/prepare-camera-planner.mjs';

const { model, contextLength, keepAlive } = cameraPlannerRuntime;
const catalogue = { models: [{ name: model }] };
const ready = { models: [{ name: model, context_length: contextLength }] };
const helper = fileURLToPath(new URL('../tools/prepare-camera-planner.mjs', import.meta.url));

function responses(...payloads) {
  const calls = [];
  return {
    calls,
    async fetchLocal(url, options) {
      calls.push({ url, options });
      assert.ok(payloads.length, 'unexpected extra HTTP request');
      const payload = payloads.shift();
      if (payload instanceof Error) throw payload;
      return payload instanceof Response ? payload : Response.json(payload);
    },
  };
}

test('prepare uses only the installed camera model and production context, without a prompt or a frame', async () => {
  const rpc = responses(catalogue, { done: true }, ready);
  const result = await prepareCameraPlanner({ port: 17891, fetchLocal: rpc.fetchLocal });
  assert.equal(result.code, 0);
  assert.match(result.message, new RegExp(String(contextLength)));
  assert.deepEqual(rpc.calls.map(c => c.url), ['tags', 'generate', 'ps'].map(k => 'http://127.0.0.1:17891/api/' + k));
  assert.ok(rpc.calls.every(c => c.options.redirect === 'error' && c.options.signal instanceof AbortSignal));
  assert.deepEqual(JSON.parse(rpc.calls[1].options.body), {
    model, stream: false, keep_alive: keepAlive, options: { num_ctx: contextLength },
  });
});

test('offline runtime and missing installed model are distinguishable before preload', async () => {
  for (const [payload, code] of [[new Error('connection refused'), 2], [{}, 2], [{ models: [{ name:'another:1b' }] }, 3]]) {
    const rpc = responses(payload);
    assert.equal((await prepareCameraPlanner(rpc)).code, code);
    assert.equal(rpc.calls.length, 1);
  }
});

test('a failed or unfinished load does not report readiness', async () => {
  for (const payload of [new Response(null, { status: 503 }), { done: false }]) {
    const rpc = responses(catalogue, payload);
    assert.equal((await prepareCameraPlanner(rpc)).code, 4);
    assert.equal(rpc.calls.length, 2);
  }
});

test('readback distinguishes unavailable metadata from a real model or context mismatch', async () => {
  for (const [readback, code] of [
    [new Response(null, { status: 404 }), 5], [catalogue, 5],
    [{ models: [] }, 6], [{ models: [{ name: model, context_length: contextLength * 2 }] }, 6],
  ]) {
    const rpc = responses(catalogue, { done: true }, readback);
    assert.equal((await prepareCameraPlanner(rpc)).code, code);
  }
});

test('the CLI explains its use and accepts only local port numbers', async () => {
  assert.match(execFileSync(process.execPath, [helper, '--help'], { encoding: 'utf8' }), /loopback/);
  for (const args of [['--url', 'https://example.invalid'], ['--port', '65536'], ['--port', '-1']]) {
    assert.throws(() => execFileSync(process.execPath, [helper, ...args], { stdio:'pipe' }), { status: 64 });
  }
  const rpc = responses();
  assert.equal((await prepareCameraPlanner({ port: 'http://example.invalid', fetchLocal: rpc.fetchLocal })).code, 64);
  assert.equal(rpc.calls.length, 0);
});
