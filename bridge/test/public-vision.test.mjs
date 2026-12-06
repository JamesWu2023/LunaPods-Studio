import assert from 'node:assert/strict';
import { execFile, execFileSync } from 'node:child_process';
import { createHash, X509Certificate } from 'node:crypto';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { request } from 'node:https';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import test from 'node:test';
import { createPublicVisionServer } from '../public-vision.mjs';
import { traceBodyLimit, validationArchive } from '../validation-traces.mjs';
import { captureRoute, localCaptureAddress } from '../capture-archive.mjs';

const token = 'lp-' + '8'.repeat(64);
const wrong = 'lp-' + 'c'.repeat(64);

test('capture address and timing limits include exact Tailscale IPv4 boundaries', () => {
  for (const ip of ['100.64.0.0', '100.127.255.255', '::ffff:100.70.2.3', '192.168.1.50']) {
    assert.equal(localCaptureAddress(ip), true);
  }
  for (const ip of ['100.63.255.255', '100.128.0.0', '192.169.0.104']) {
    assert.equal(localCaptureAddress(ip), false);
  }
  const file = '/v1/capture/2a953450-2460-40e4-aabb-55102cab6ee4/timing.json';
  assert.equal(captureRoute(`${file}/${traceBodyLimit}/0`).total, 4_000_000);
  assert.equal(captureRoute(`${file}/${traceBodyLimit + 1}/0`), null);
});

test('HTTPS gateway accepts paired devices and rejects unpaired requests without invoking Qwen', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'luna-public-vision-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const keyPath = join(folder, 'key.pem');
  const certPath = join(folder, 'cert.pem');
  const configPath = join(folder, 'openssl.cnf');
  await writeFile(configPath, `[req]
distinguished_name = name
x509_extensions = workstation
[name]
[workstation]
subjectAltName = IP:127.0.0.1
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
basicConstraints = critical,CA:FALSE
`);
  execFileSync('openssl', ['req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256',
    '-nodes', '-days', '1', '-subj', '/CN=LunaPods Test', '-keyout', keyPath, '-out', certPath, '-config', configPath]);
  const cert = await readFile(certPath);
  let grant = createHash('sha256').update(token).digest();
  const forwarded = [];
  let studio;
  const server = createPublicVisionServer({
    key: await readFile(keyPath), cert, loadGrant: () => grant, loopbackToken: 'fixture-loopback-token',
    workstation: () => studio,
    archiveTrace: validationArchive(join(folder, 'recordings')),
    archiveCapture: () => { throw new Error('Status and auth checks must not write files'); },
    upstream: async (url, options) => {
      forwarded.push({url, ...options});
      return new Response(JSON.stringify(url.endsWith('/healthz') ? { ready: true } : { edits: ['moreContrast'], reply: '' }));
    },
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const port = server.address().port;
  function call(path, value, body, ca = cert, declaredLength) {
    return new Promise((resolve, reject) => {
      const headers = value ? { Authorization: 'Bearer ' + value } : {};
      if (body || declaredLength !== undefined) {
        headers['Content-Type'] = 'application/json';
        headers['Content-Length'] = declaredLength ?? Buffer.byteLength(body);
      }
      const req = request({host: '127.0.0.1', port, path, method: headers['Content-Length'] ? 'POST' : 'GET', ca, headers}, (reply) => {
        reply.resume().on('end', () => resolve(reply.statusCode));
      });
      req.on('error', reject).end(body);
    });
  }
  await assert.rejects(call('/healthz', token, undefined, Buffer.alloc(0)), /self.signed|verify/i);
  assert.equal(await call('/healthz'), 401);
  assert.equal(await call('/v1/live-look', wrong, '{}'), 401);
  assert.equal(await call('/v1/camera-plan', wrong, '{}'), 401);
  assert.equal(await call('/v1/reference-intent', wrong, '{}'), 401);
  assert.equal(await call('/v1/validation-trace', wrong, '{}'), 401);
  assert.equal(await call('/v1/capture/status', wrong), 401);
  assert.equal(await call('/v1/workstation/model-status', wrong), 401);
  assert.equal(await call('/v1/workstation/portrait-preview', wrong, '{}'), 401);
  assert.equal(await call('/v1/workstation/model-status', token), 503);
  let ready = false;
  let editorCalls = 0;
  studio = {
    status: () => ({ ready }),
    edit: async (packet) => {
      editorCalls++;
      if (packet.busy) throw Error('busy');
      return {mode:'apply', actions:{subjectEV:0.48}};
    },
  };
  assert.equal(await call('/v1/workstation/model-status', token), 200);
  assert.equal(await call('/v1/workstation/portrait-preview', token, JSON.stringify({frame:'x'.repeat(190000)})), 503);
  assert.equal(editorCalls, 0);
  ready = true;
  assert.equal(await call('/v1/workstation/portrait-preview', token, undefined, cert, 1050001), 413);
  assert.equal(await call('/v1/workstation/portrait-preview', token, '{'), 400);
  assert.equal(await call('/v1/workstation/portrait-preview', token, '{"busy":true}'), 429);
  assert.equal(await call('/v1/workstation/portrait-preview', token, '{}'), 200);
  assert.equal(editorCalls, 2);
  assert.equal(await call('/v1/capture/status', token), 200);
  assert.equal(await call('/v1/validation-trace', token, undefined, cert, traceBodyLimit + 1), 413);
  assert.equal(await call('/api/chat', token, '{}'), 404);
  assert.equal(forwarded.length, 0);
  assert.equal(await call('/healthz', token), 200);
  assert.equal(await call('/v1/live-look', token, '{}'), 200);
  assert.equal(forwarded[1].headers.Authorization, 'Bearer fixture-loopback-token');
  assert.equal(forwarded[1].body.toString(), '{}');
  assert.equal(await call('/v1/live-look', token, undefined, cert, 240001), 413);
  assert.equal(await call('/v1/camera-plan', token, '{}'), 200);
  assert.equal(forwarded[2].url, 'http://127.0.0.1:43155/v1/camera-plan');
  assert.equal(await call('/v1/reference-intent', token, undefined, cert, 4097), 413);
  const direction = '{"words":"两边留点空间","media":"photo","language":"zh"}';
  assert.equal(await call('/v1/reference-intent', token, direction), 200);
  assert.equal(forwarded[3].url, 'http://127.0.0.1:43155/v1/reference-intent');
  assert.equal(forwarded[3].body.toString(), direction);
  assert.equal(forwarded.length, 4);

  const trace = { version: 1, id: '2A953450-2460-40E4-AABB-55102CAB6EE4', build: '49',
    startedAt: '2026-12-01T01:00:00Z', omitted: 0,
    events: [{ sequence: 0, kind: 'recording_started', elapsedMs: 0 },
      { sequence: 1, kind: 'sync_mark', elapsedMs: 1, values: { number: 1 } },
      { sequence: 2, kind: 'recording_stopped', elapsedMs: 16 }] };
  const archive = join(folder, 'recordings');
  const savedPath = join(archive, trace.id.toLowerCase() + '.json');
  assert.equal(await call('/v1/validation-trace', token, JSON.stringify({...trace, transcript: 'private'})), 400);
  await assert.rejects(readFile(savedPath), {code: 'ENOENT'});
  const traceBody = JSON.stringify(trace);
  assert.equal(await call('/v1/validation-trace', token, traceBody), 201);
  assert.equal(await call('/v1/validation-trace', token, traceBody), 201);
  assert.equal(await call('/v1/validation-trace', token, JSON.stringify({...trace, build: '50'})), 409);
  assert.equal(await readFile(savedPath, 'utf8'), traceBody);
  assert.equal(forwarded.length, 4);

  if (process.env.LUNA_PUBLIC_SWIFT_TEST) {
    const pin = createHash('sha256').update(new X509Certificate(cert).raw).digest('hex');
    await promisify(execFile)(process.env.LUNA_PUBLIC_SWIFT_TEST, [String(port), pin, token, wrong], { timeout: 20000 });
  }

  grant = null;
  assert.equal(await call('/healthz', token), 401);
});
