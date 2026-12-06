import { pathToFileURL } from 'node:url';
import { cameraPlannerRuntime } from '../camera-planner.mjs';

const { model, contextLength, keepAlive } = cameraPlannerRuntime;
const usage = `Prepare the installed LunaPods camera planner before a shoot.
  npm run prepare:camera
  npm run prepare:camera -- --port 11434

Contacts Ollama on IPv4 loopback only. The model is held for ${keepAlive} after use.
Exit codes: 0 verified, 2 runtime unavailable, 3 model missing, 4 preload failed,
5 readback unavailable, 6 model or context mismatch, 64 invalid arguments.`;

function listedModel(catalogue) {
  if (!Array.isArray(catalogue.models)) throw new Error('The model list is unavailable.');
  return catalogue.models.find(entry => entry.name === model || entry.model === model);
}

export async function prepareCameraPlanner({ port = 11434, fetchLocal = fetch } = {}) {
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    return { code: 64, message: 'Supply a local port number from 1 to 65535.' };
  }
  const base = `http://127.0.0.1:${port}`;
  async function request(route, timeoutMs, body) {
    const options = { redirect: 'error', signal: AbortSignal.timeout(timeoutMs) };
    if (body) {
      options.method = 'POST';
      options.headers = { 'Content-Type': 'application/json' };
      options.body = JSON.stringify(body);
    }
    const response = await fetchLocal(base + route, options);
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const payload = await response.json();
    if (!payload || typeof payload !== 'object' || payload.error) {
      throw new Error('Ollama returned an invalid response.');
    }
    return payload;
  }

  let installed;
  try {
    installed = listedModel(await request('/api/tags', 3000));
  } catch (error) {
    return { code: 2, message: `Cannot read the model catalogue at ${base} (${error.message}). Check that local Ollama is running.` };
  }
  if (!installed) return { code: 3, message: `The installed model catalogue does not contain ${model}.` };

  try {
    const loaded = await request('/api/generate', 180000, {
      model, stream: false, keep_alive: keepAlive, options: { num_ctx: contextLength },
    });
    if (loaded.done !== true) throw new Error('Ollama did not confirm completion.');
  } catch (error) {
    return { code: 4, message: `Preload failed for ${model} (${error.message}).` };
  }

  let resident;
  try {
    resident = listedModel(await request('/api/ps', 3000));
  } catch (error) {
    return { code: 5, message: `Preload was accepted. Cannot verify the running model and context (${error.message}).` };
  }
  if (!resident) return { code: 6, message: `After preload, ${model} is missing from the running model list.` };
  if (!Number.isInteger(resident.context_length) || resident.context_length < 1) {
    return { code: 5, message: `${model} is running. This Ollama response does not report its context length.` };
  }
  if (resident.context_length !== contextLength) {
    return { code: 6, message: `${model} is running with a ${resident.context_length}-token context. The camera planner requires ${contextLength}.` };
  }
  return { code: 0, message: `Ready for this shoot. ${model} is running at ${base} with a verified ${contextLength}-token context.` };
}

async function main(args) {
  if (args.length === 1 && args[0] === '--help') {
    console.log(usage);
    return 0;
  }
  if (args.length && !(args.length === 2 && args[0] === '--port' && /^\d+$/.test(args[1]))) {
    console.error(usage);
    return 64;
  }
  const result = await prepareCameraPlanner(args.length ? { port: Number(args[1]) } : {});
  if (result.code) console.error(result.message);
  else console.log(result.message);
  return result.code;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exitCode = await main(process.argv.slice(2));
}
