import assert from 'node:assert/strict';
import test from 'node:test';
import { once } from 'node:events';
import { createLocalVisionServer } from '../local-vision.mjs';

test('local vision authorizes pairing and forwards just the bounded turn to Ollama', async (t) => {
  let calls = 0;
  const referenceRequests = [];
  let output = { edits: ['brighterSubject', 'darkerBackground'], reply: '' };
  const token = 'sk-test-only';
  const server = createLocalVisionServer({
    token,
    fetchLocal: async (url, request) => {
      calls += 1;
      if (url.endsWith('/api/tags')) return Response.json({ models: [{ name: 'qwen3.8:27b' }] });
      assert.equal(url, 'http://127.0.0.1:11434/api/chat');
      const body = JSON.parse(request.body);
      assert.equal(body.model, 'qwen3.8:27b');
      const context = JSON.parse(body.messages[1].content);
      if (context.media) {
        assert.equal(body.messages[1].images, undefined);
        assert.equal(body.format.properties.route.enum.includes('composition'), true);
        referenceRequests.push(context);
        return Response.json({ done_reason: 'stop', message: { content: JSON.stringify(output) } });
      }
      assert.deepEqual(body.messages[1].images, ['/9j/2Q==']);
      if (context.recentOutcome) {
        assert.equal(context.request, 'A little more');
        assert.equal(context.recentOutcome, 'Background brightness -0.35 EV.');
        assert.equal(context.previousRequest, undefined);
      } else if (context.request) {
        assert.equal(context.request, 'The black one');
        assert.equal(context.previousRequest, 'Blur everything behind the controller');
      } else assert.deepEqual(Object.keys(context), ['words', 'language', 'subjectLocked', 'look']);
      assert.equal(body.think, false);
      return Response.json({ done_reason: 'stop', message: { content: JSON.stringify(output) } });
    },
  }).listen(0, '127.0.0.1');
  t.after(() => { server.closeAllConnections(); server.close(); });
  await once(server, 'listening');
  const base = 'http://127.0.0.1:' + server.address().port;
  const turn = {
    words: 'Make this person stand out', language: 'en', image: '/9j/2Q==', subjectLocked: true,
    look: { strength: 0, subjectEV: 0, backgroundEV: 0, contrast: 0, blur: 0 },
  };
  const post = (body, auth = token, path = '/v1/live-look') => fetch(base + path, {
    method: 'POST', headers: { authorization: 'Bearer ' + auth, 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });
  assert.equal((await post(turn, 'other-key')).status, 401);
  assert.equal((await post({ ...turn, image: 'notAJpeg' })).status, 400);
  assert.equal(calls, 0);
  const status = await fetch(base + '/healthz', { headers: { authorization: 'Bearer ' + token } });
  assert.equal(status.status, 200);
  assert.deepEqual(await (await post(turn)).json(), output);
  output = { edits: ['brighterSubject', 'darkerSubject'], reply: '' };
  assert.equal((await post(turn)).status, 502);
  output = { edits: ['startRecording'], reply: '' };
  assert.equal((await post(turn)).status, 502);
  const followup = { ...turn, words: 'The black one', previousRequest: 'Blur everything behind the controller' };
  assert.equal((await post(followup, 'wrong-key', '/v1/camera-plan')).status, 401);
  assert.equal((await post({ ...followup, previousRequest: 'x'.repeat(321) }, token, '/v1/camera-plan')).status, 400);
  output = { mode: 'apply', subject: { label: 'black controller', box: [0.2, 0.2, 0.3, 0.3] }, actions: [{ tool: 'blur', value: 0.5 }], reply: '' };
  assert.deepEqual(await (await post(followup, token, '/v1/camera-plan')).json(), output);
  const refinement = { ...turn, words: 'A little more', recentOutcome: 'Background brightness -0.35 EV.' };
  assert.equal((await post({ ...refinement, recentOutcome: 'x'.repeat(321) }, token, '/v1/camera-plan')).status, 400);
  assert.deepEqual(await (await post(refinement, token, '/v1/camera-plan')).json(), output);

  const reference = { words: 'I want the subject to have room to breathe', language: 'en', media: 'photo' };
  const path = '/v1/reference-intent';
  assert.equal((await post(reference, 'incorrect', path)).status, 401);
  assert.equal((await post({ ...reference, image: '/9j/2Q==' }, token, path)).status, 400);
  assert.deepEqual(referenceRequests, []);
  output = { route: 'composition', brief: 'Leave negative space around the subject.', focus: 'all' };
  assert.deepEqual(await (await post(reference, token, path)).json(), output);
  assert.deepEqual(referenceRequests, [reference]);
  output = { route: 'clarify', brief: '', focus: 'all' };
  assert.deepEqual(await (await post({ ...reference, words: '像这个一样就好。', language: 'zh' }, token, path)).json(), output);
  output = { route: 'composition', brief: 'Use negative space.', focus: 'shadows' };
  assert.equal((await post(reference, token, path)).status, 502);
  output = { route: 'startRecording', brief: 'Record the video.', focus: 'all' };
  assert.equal((await post(reference, token, path)).status, 502);
});

test('paired plan hands only permitted text to the semantic planner and keeps pixel checks local', async (t) => {
  const received = [];
  const grounded = [];
  const result = { mode: 'apply', subject: { label: 'person', box: [0.2, 0.1, 0.4, 0.8] },
    actions: [{ tool: 'backgroundEV', value: -0.25 }], reply: '' };
  const server = createLocalVisionServer({
    token: 'fixture-key',
    semantic: [
      async (text) => { received.push(text); throw new Error('primary unavailable'); },
      async (text) => { received.push(text); return 'Darken the environment and retain the skin tones.'; },
    ],
    fetchLocal: async (_url, options) => {
      const body = JSON.parse(options.body);
      const messages = body.messages;
      assert.deepEqual(messages[1].images, ['/9j/2Q==']);
      grounded.push({ context: JSON.parse(messages[1].content), system: messages[0].content });
      return Response.json({ done_reason: 'stop', message: { content: JSON.stringify(result) } });
    },
  }).listen(0, '127.0.0.1');
  t.after(() => { server.closeAllConnections(); server.close(); });
  await once(server, 'listening');
  const payload = {
    words: 'Give the photo depth while keeping skin colour natural', language: 'en', image: '/9j/2Q==',
    subjectLocked: true, selection: [0.2, 0.1, 0.4, 0.8],
    look: { strength: 0, contrast: 0, blur: 0, subjectEV: 0, backgroundEV: 0 },
  };
  const send = (patch) => fetch('http://127.0.0.1:' + server.address().port + '/v1/camera-plan', {
    method: 'POST', headers: { 'Content-Type': 'application/json', authorization: 'Bearer fixture-key' },
    body: JSON.stringify({ ...payload, ...patch }),
  });
  assert.equal((await send({ allowSemanticAssist: 'true' })).status, 400);
  assert.equal((await send({})).status, 200);
  assert.equal((await send({ allowSemanticAssist: true, words: 'Stay local. Make the background darker.' })).status, 200);
  assert.equal(received.length, 0);
  assert.deepEqual(await (await send({ allowSemanticAssist: true })).json(), result);
  assert.deepEqual(received, [0, 1].map(() => ({ request: payload.words, language: 'en' })));
  assert.match(grounded[2].context.visualGoal, /skin tones/);
  assert.equal(grounded[2].context.request, payload.words);
  assert.doesNotMatch(grounded[2].system, /"exposure":/);

  result.subject = null;
  result.actions = [{ tool: 'exposure', value: 0.4 }];
  assert.equal((await send({ allowSemanticAssist: true })).status, 502);
});
