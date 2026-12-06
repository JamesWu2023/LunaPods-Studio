import { createServer } from 'node:https';
import { configuredWorkstation } from './workstation-models.mjs';
import { createHash, randomBytes, timingSafeEqual, X509Certificate } from 'node:crypto';
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { isIPv4 } from 'node:net';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { traceBodyLimit, validationArchive } from './validation-traces.mjs';
import { captureArchive, captureChunkLimit, captureRoute, localCaptureAddress } from './capture-archive.mjs';

// Pinned-TLS HTTPS gateway (default :8443) exposing authenticated VLM planning, speech, and take-archival routes
// to paired iOS devices over LAN or Tailscale while keeping local Ollama bound to loopback (:43155).
const maxBody = 240_000;
const maxResponse = 3_000;
const tokenFormat = /^lp-[a-f0-9]{64}$/; // 256-bit hex pairing bearer token issued at pairing time
const digest = (value) => createHash('sha256').update(value).digest();

function respond(response, status, bytes) {
  response.writeHead(status, {
    'Content-Type': 'application/json', 'Content-Length': bytes.length,
    'Cache-Control': 'no-store', 'Connection': 'close',
  });
  response.end(bytes);
}

function reject(response, status, error) {
  respond(response, status, Buffer.from(JSON.stringify({ error })));
}

export function createPublicVisionServer({ key, cert, loadGrant, upstream = fetch, loopbackToken, archiveTrace, archiveCapture, workstation = () => null }) {
  let activeEdit = false; // Single-flight concurrency guard so overlapping VLM requests return HTTP 429 instead of queuing stale frames.
  const server = createServer({
    key, cert, minVersion: 'TLSv1.2', maxHeaderSize: 8192, handshakeTimeout: 5000,
    requestTimeout: 25000, headersTimeout: 4000, connectionsCheckingInterval: 1000,
  }, async (request, response) => {
    // 1. Constant-time SHA-256 Bearer token verification against the local pairing grant (unpaired -> HTTP 401).
    const auth = request.headers.authorization ?? '';
    const token = auth.startsWith('Bearer ') ? auth.slice(7) : '';
    try {
      const grant = tokenFormat.test(token) ? await loadGrant() : null;
      if (!grant || grant.length !== 32 || !timingSafeEqual(digest(token), grant)) {
        reject(response, 401, 'pairing_required');
        return;
      }
    } catch {
      reject(response, 503, 'pairing_unavailable');
      return;
    }

    // 2. Loopback-only workstation preview/model-status routes (rejects non-127.0.0.1 callers with HTTP 403).
    const prepareFrame = request.method === 'POST' && request.url === '/v1/workstation/preview-frame';
    const studioEdit = prepareFrame || (request.method === 'POST' && request.url === '/v1/workstation/portrait-preview');
    const studioStatus = request.method === 'GET' && request.url === '/v1/workstation/model-status';
    let models;
    if (studioEdit || studioStatus) {
      if (!['127.0.0.1', '::1', '::ffff:127.0.0.1'].includes(request.socket.remoteAddress)) {
        reject(response, 403, 'workstation_only'); return;
      }
      models = workstation();
      if (!models) { reject(response, 503, 'workstation_models_disabled'); return; }
      if (studioStatus) { respond(response, 200, Buffer.from(JSON.stringify(models.status()))); return; }
      if (!models.status().ready) { reject(response, 503, 'warming'); return; }
      request.socket.setTimeout(18000);
    }
    // 3. Route classification & per-route payload caps (strictly bounded to prevent memory exhaustion).
    const isHealth = request.method === 'GET' && request.url === '/healthz';
    const isEdit = request.method === 'POST' && ['/v1/live-look', '/v1/camera-plan', '/v1/reference-intent'].includes(request.url);
    const isASR = request.method === 'POST' && request.url === '/v1/speech/transcribe';
    const isTTS = request.method === 'POST' && request.url === '/v1/speech/speak';
    const isSpeechHealth = request.method === 'GET' && request.url === '/v1/speech/status';
    const isTrace = request.method === 'POST' && request.url === '/v1/validation-trace' && typeof archiveTrace === 'function';
    const capture = request.method === 'POST' && archiveCapture && captureRoute(request.url);
    const captureStatus = request.method === 'GET' && archiveCapture && request.url === '/v1/capture/status';
    if ((capture || captureStatus) && !localCaptureAddress(request.socket.remoteAddress)) {
      reject(response, 403, 'capture_requires_lan');
      return;
    }
    if (captureStatus) {
      respond(response, 200, Buffer.from('{"ready":true}'));
      return;
    }
    if (capture || isTrace) request.socket.setTimeout(25000);
    const speech = isASR || isTTS || isSpeechHealth;
    const inputCap = prepareFrame ? 245000 : studioEdit ? 1050000 : capture ? (capture.end ? 16000 : captureChunkLimit) :
      isTrace ? traceBodyLimit : isASR ? 780000 : isTTS ? 2000 : request.url === '/v1/reference-intent' ? 4096 : maxBody;
    if (!isHealth && !isEdit && !speech && !isTrace && !capture && !studioEdit) {
      reject(response, 404, 'unknown_route');
      return;
    }
    if (isEdit && activeEdit) {
      reject(response, 429, 'model_busy');
      return;
    }
    if (isEdit) activeEdit = true;
    const cameraPlan = request.url === '/v1/camera-plan';
    if (cameraPlan) request.socket.setTimeout(15000);
    const disconnected = new AbortController();
    response.once('close', () => disconnected.abort());
    try {
      const headers = { Authorization: 'Bearer ' + loopbackToken };
      let body;
      if (studioEdit || isEdit || isASR || isTTS || isTrace || capture) {
        const expected = capture && !capture.end ? 'application/octet-stream' : 'application/json';
        if (request.headers['content-type']?.split(';')[0] !== expected) {
          reject(response, 415, 'invalid_input');
          return;
        }
        if (Number(request.headers['content-length']) > inputCap) {
          reject(response, 413, 'invalid_input');
          return;
        }
        const chunks = [];
        let count = 0;
        const timer = setTimeout(() => request.destroy(), capture || isTrace ? 25000 : 5000);
        try {
          for await (const chunk of request.iterator({ destroyOnReturn: false })) {
            count += chunk.length;
            if (count > inputCap) {
              reject(response, 413, 'invalid_input');
              return;
            }
            chunks.push(chunk);
          }
        } finally {
          clearTimeout(timer);
        }
        body = Buffer.concat(chunks, count);
        headers['Content-Type'] = 'application/json';
      }
      if (studioEdit) {
        if (!models.status().ready) { reject(response, 503, 'warming'); return; }
        let packet;
        try { packet = JSON.parse(body.toString('utf8')); }
        catch { reject(response, 400, 'invalid_input'); return; }
        try {
          const edit = await models.edit(packet, prepareFrame ? 'frame' : 'edit');
          respond(response, 200, Buffer.from(JSON.stringify(edit)));
        } catch (error) {
          const code = {busy:429, invalid_input:400, warming:503, model_timeout:504}[error.message] || 503;
          reject(response, code, code === 400 ? 'invalid_input' : code === 429 ? 'busy' : 'workstation_unavailable');
        }
        return;
      }
      if (capture) {
        const { status, ...receipt } = await archiveCapture(capture, body);
        respond(response, status, Buffer.from(JSON.stringify(receipt)));
        return;
      }
      if (isTrace) {
        const { status, ...receipt } = await archiveTrace(body);
        respond(response, status, Buffer.from(JSON.stringify(receipt)));
        return;
      }
      const backend = speech ? 'http://127.0.0.1:43156' : 'http://127.0.0.1:43155';
      const reply = await upstream(backend + request.url, {
        method: request.method, headers, body, redirect: 'error',
        signal: AbortSignal.any([disconnected.signal, AbortSignal.timeout(cameraPlan ? 14000 : 9000)]),
      });
      const bytes = Buffer.from(await reply.arrayBuffer());
      if (bytes.length > (isTTS ? 850000 : maxResponse)) throw new Error('Invalid response size');
      respond(response, reply.status, bytes);
    } catch {
      if (!response.destroyed) reject(response, 502, 'workstation_unavailable');
    } finally {
      if (isEdit) activeEdit = false;
    }
  });
  server.maxConnections = 48;
  server.setTimeout(10000, (socket) => socket.destroy());
  server.on('checkContinue', (_request, response) => reject(response, 417, 'invalid_input'));
  return server;
}

async function run(argv) {
  const root = process.env.LUNAPODS_CONFIG_DIR || (process.env.LOCALAPPDATA && join(process.env.LOCALAPPDATA, 'LunaPods'));
  if (!root) throw new Error('Run on the Windows workstation.');
  const folder = join(root, 'public-vision');
  await mkdir(folder, { recursive: true });
  const [mode, address] = argv;
  const grantPath = join(folder, 'paired-device.sha256');
  const cert = mode === 'revoke' ? null : await readFile(join(folder, 'gateway.pem'));
  if (mode === 'pair') {
    if (!isIPv4(address)) throw new Error('Specify the workstation public IPv4.');
    const identity = new X509Certificate(cert);
    if (!identity.checkIP(address)) throw new Error('The certificate does not cover this address.');
    const tlsHash = digest(identity.raw).toString('hex');
    const token = 'lp-' + randomBytes(32).toString('hex');
    const payload = Buffer.from(JSON.stringify({ url: 'https://' + address, sha256: tlsHash, token }));
    // Install the new credential atomically. Each new pairing replaces the previous one.
    await replace(grantPath, digest(token));
    await replace(join(folder, 'pairing-code.txt'), 'LP1.' + payload.toString('base64url') + '\n');
    console.log('Pairing code updated in the workstation pairing folder.');
  } else if (mode === 'revoke') {
    await replace(grantPath, Buffer.alloc(0));
    await replace(join(folder, 'pairing-code.txt'), '');
    console.log('Public phone pairing revoked.');
  } else if (mode === 'serve' && isIPv4(address)) {
    const key = await readFile(join(folder, 'gateway-key.pem'));
    const loopbackToken = (await readFile(join(root, 'local-vision-token.txt'), 'utf8')).trim();
    if (!/^sk-[a-f0-9]{64}$/.test(loopbackToken)) throw new Error('Invalid loopback bridge token.');
    const loadGrant = () => readFile(grantPath).catch((error) => {
      if (error.code === 'ENOENT') return null;
      throw error;
    });
    const traceDirectory = process.env.LUNAPODS_VALIDATION_DIR || join(root, 'validation-traces');
    const captureDirectory = process.env.LUNAPODS_CAPTURE_DIR || join(root, 'validation-captures');
    let models;
    const server = createPublicVisionServer({ key, cert, loadGrant, loopbackToken, workstation:() => models,
      archiveTrace: validationArchive(traceDirectory), archiveCapture: captureArchive(captureDirectory) });
    server.once('close', () => models?.close());
    server.listen(8443, address, async () => {
      console.log('LunaPods TLS gateway listening on port 8443.');
      try {
        models = await configuredWorkstation(root);
        if (!server.listening) models?.close();
      } catch { console.error('Local model warm-up configuration unavailable.'); }
    });
  } else {
    throw new Error('Usage: public-vision.mjs serve <IPv4 or 0.0.0.0> | pair <public IPv4> | revoke');
  }
}

async function replace(target, content) {
  const next = target + '.' + randomBytes(8).toString('hex') + '.tmp';
  await writeFile(next, content, { mode: 0o600, flag: 'wx' });
  await rename(next, target);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await run(process.argv.slice(2));
}
