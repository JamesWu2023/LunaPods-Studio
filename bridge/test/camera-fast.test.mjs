import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { routeCameraPlan } from '../camera-router.mjs';
import { makeDPOLogger } from '../dpo-flywheel.mjs';
import { checkCameraPlan } from '../camera-planner.mjs';

const frame = Buffer.from([255, 216, 255, 217]);
const advice = { mode: 'advice', subject: null, actions: [], reply: 'Use a tripod.' };
const turn = { frame, request: 'How should I steady a camera?', language: 'en' };
const result = (plan) => Response.json({ done_reason: 'stop', message: { content: JSON.stringify(plan) } });

test('eligible advice uses the opt-in text tier and visual requests retain JPEG grounding', async () => {
  const calls = [];
  const options = { fastTier: true, signal: AbortSignal.timeout(1000),
    fetchLocal: async (_, request) => { calls.push(JSON.parse(request.body)); return result(advice); } };
  assert.deepEqual(await routeCameraPlan(turn, options), advice);
  assert.equal(calls[0].model, 'qwen3.6:35b-a3b');
  assert.equal(calls[0].messages.some(message => message.images), false);
  await routeCameraPlan({ ...turn, request: 'Why is this frame dark?' }, options);
  assert.equal(calls[1].model, 'qwen3.8:27b');
  assert.equal(calls[1].messages.at(-1).images.length, 1);
});

test('invalid fast action falls back and the opt-in log contains only schema preferences', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'luna-dpo-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const path = join(folder, 'pairs.jsonl');
  assert.equal(makeDPOLogger(), undefined);
  const wrong = { mode: 'apply', subject: null, actions: [{ tool: 'exposure', value: 0.4 }], reply: '' };
  const chosen = { ...wrong, actions: [{ tool: 'exposure', value: 0.3 }] };
  const options = { fastTier: true, signal: AbortSignal.timeout(1000), logPair: makeDPOLogger(path),
    fetchLocal: async (_, request) => result(JSON.parse(request.body).model.endsWith('a3b') ? wrong : chosen) };
  assert.deepEqual(await routeCameraPlan({ ...turn, request: 'Raise exposure by 0.3 EV' }, options), chosen);
  const line = await readFile(path, 'utf8');
  assert.deepEqual(JSON.parse(line), {
    prompt: { intent: 'exposure', language: 'en' }, chosen: { mode: 'apply', actions: chosen.actions },
    rejected: { mode: 'apply', actions: wrong.actions }, source: 'schema_repair',
  });
  assert.throws(() => checkCameraPlan({ ...wrong, actions: [{ tool: 'exposure', value: 2 }] }));
});
