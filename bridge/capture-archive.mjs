import { mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { isIPv4 } from 'node:net';
import { isValidationTrace, traceBodyLimit } from './validation-traces.mjs';

export const captureChunkLimit = 1_048_576;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const movie = /^(?:screen\.mp4|luna-[0-9]{3}\.mov)$/;
const maxTakeBytes = 2_000_000_000;

export function localCaptureAddress(value) {
  const address = value?.replace(/^::ffff:/i, '');
  if (address === '::1') return true;
  if (!isIPv4(address)) return false;
  const [a, b] = address.split('.').map(Number);
  return a === 10 || a === 127 || (a === 192 && b === 168) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 100 && b >= 64 && b <= 127);
}

export function captureRoute(path) {
  const [, api, category, id, name, sizeText, atText, ...rest] = path.split('/');
  if (api !== 'v1' || category !== 'capture' || !uuid.test(id) || rest.length) return null;
  if (name === 'complete' && sizeText === undefined) return { id: id.toLowerCase(), end: true };
  if ((!movie.test(name) && name !== 'timing.json') || !/^\d{1,10}$/.test(sizeText) || !/^\d{1,10}$/.test(atText)) return null;
  const total = Number(sizeText), offset = Number(atText);
  const limit = name === 'timing.json' ? traceBodyLimit : 1_000_000_000;
  return total > 0 && total <= limit && offset <= total ? { id: id.toLowerCase(), name, total, offset } : null;
}

async function length(file) {
  try { return (await stat(file)).size; } catch (error) {
    if (error.code !== 'ENOENT') throw error;
    return null;
  }
}

export function captureArchive(root) {
  const pending = new Map();
  return async (route, bytes) => {
    const previous = pending.get(route.id);
    const next = (async () => {
      if (previous) await previous.catch(() => {});
      const arrived = join(root, route.id);
      const incoming = join(root, `.${route.id}.incoming`);
      const completed = await length(join(arrived, 'capture.json')) !== null;
      if (route.end) {
        let manifest;
        try { manifest = JSON.parse(bytes.toString()); } catch { return { status: 400, error: 'invalid_manifest' }; }
        const files = manifest?.files;
        if (manifest?.version !== 1 || typeof manifest.id !== 'string' || !uuid.test(manifest.id) || manifest.id.toLowerCase() !== route.id ||
            !Array.isArray(files) || files.length < 2 || files.length > 30 ||
            !files.some(file => file?.name === 'timing.json') ||
            new Set(files.map(file => file?.name)).size !== files.length ||
            !files.every(file => file && typeof file.name === 'string' && (movie.test(file.name) || file.name === 'timing.json') &&
              Number.isSafeInteger(file.bytes) && file.bytes > 0 &&
              (file.startMs === undefined || (Number.isFinite(file.startMs) && file.startMs >= 0))) ||
            files.reduce((sum, file) => sum + file.bytes, 0) > maxTakeBytes) return { status: 400, error: 'invalid_manifest' };
        if (completed) {
          const committed = await readFile(join(arrived, 'capture.json'));
          return bytes.equals(committed) ? { status: 201, files: files.length } : { status: 409, error: 'capture_id_conflict' };
        }
        for (const file of files) {
          if (await length(join(incoming, file.name)) !== file.bytes) return { status: 409, error: 'missing_capture_file' };
        }
        let trace;
        try { trace = JSON.parse(await readFile(join(incoming, 'timing.json'), 'utf8')); }
        catch { return { status: 400, error: 'invalid_trace' }; }
        if (!isValidationTrace(trace) || trace.id.toLowerCase() !== route.id) return { status: 400, error: 'invalid_trace' };
        await writeFile(join(incoming, 'capture.json'), bytes, { mode: 0o600 });
        await rename(incoming, arrived);
        return { status: 201, files: files.length };
      }
      const file = join(completed ? arrived : incoming, route.name);
      const have = await length(file) ?? 0;
      if (have > route.total || (completed && have !== route.total)) return { status: 409, error: 'file_size_conflict' };
      if (have === route.total || route.offset !== have) return { status: 200, received: have };
      if (!bytes.length || bytes.length + have > route.total) return { status: 400, error: 'invalid_chunk' };
      await mkdir(incoming, { recursive: true });
      await writeFile(file, bytes, { flag: 'a', mode: 0o600 });
      return { status: 200, received: have + bytes.length };
    })();
    pending.set(route.id, next);
    try { return await next; }
    finally { if (pending.get(route.id) === next) pending.delete(route.id); }
  };
}
