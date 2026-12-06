import assert from 'node:assert/strict';
import test from 'node:test';
import { cameraRequestIntent, checkCameraPlan, planCameraShot } from '../camera-planner.mjs';

const subject = { label: 'black controller', box: [0.15, 0.2, 0.3, 0.4] };
const plan = { mode: 'apply', subject, actions: [{ tool: 'blur', value: 0.5 }, { tool: 'exposure', value: 0.3 }], reply: '' };

test('validates normalized subjects, simultaneous controls, and rejects unknown or unsafe parameters', () => {
  assert.deepEqual(checkCameraPlan(plan), plan);
  for (const action of [{ tool: 'record', value: 1 }, { tool: 'exposure', value: 5 }, { tool: 'focus', value: 2 }]) {
    assert.throws(() => checkCameraPlan({ ...plan, actions: [action] }), /Unusable camera plan/);
  }
  assert.throws(() => checkCameraPlan({ ...plan, subject: null }));
  assert.throws(() => checkCameraPlan({ ...plan, subject: { ...subject, box: [0.8, 0.2, 0.4, 0.4] } }));
  assert.throws(() => checkCameraPlan({ ...plan, actions: [plan.actions[0], plan.actions[0]] }));
  assert.throws(() => checkCameraPlan({ ...plan, mode: 'clarify', reply: 'Which controller?' }));
});

test('passes the original composition and edit intent with a follow-up to the local model', async () => {
  const request = '黑色手柄';
  const previousRequest = '虚化手柄外的背景，并调亮画面';
  const turn = { frame: Buffer.from([255, 216, 255, 217]), request, language: 'zh', previousRequest, clarificationAnswer: request };
  const result = await planCameraShot(turn, { fetchLocal: async (url, config) => {
    assert.equal(url, 'http://127.0.0.1:11434/api/chat');
    const input = JSON.parse(config.body).messages.find((m) => m.role === 'user');
    assert.deepEqual(JSON.parse(input.content), { request, language: 'zh', previousRequest, clarificationAnswer: request, intent: 'apply' });
    assert.deepEqual(input.images, ['/9j/2Q==']);
    return Response.json({ done_reason: 'stop', message: { content: JSON.stringify(plan) } });
  } });
  assert.deepEqual(result, plan);
  await assert.rejects(planCameraShot({ ...turn, previousRequest: undefined }), /Invalid camera turn/);
});

test('tries once for an executable plan when a plain-language editing request gets advice', async () => {
  const proposed = { mode:'apply',subject,actions:[{tool:'backgroundEV',value:-0.5},{tool:'subjectEV',value:0.2}],reply:'' };
  const advice = {mode:'advice',subject:null,actions:[],reply:'I would dim the background.'};
  const outputs = [advice,proposed];
  const turn = {frame:Buffer.from([255,216,255,217]),request:'Make the controller stand out more.',language:'en'};
  const actual = await planCameraShot(turn,{fetchLocal:async () => Response.json({done_reason:'stop',message:{content:JSON.stringify(outputs.shift())}})});
  assert.deepEqual(actual,proposed);
  assert.equal(outputs.length,0);
  assert.equal(cameraRequestIntent('只给建议，怎么让手柄更突出？'),'advice');
  assert.equal(cameraRequestIntent('Darken the background but do not change subject exposure.'),'apply');
  assert.throws(() => checkCameraPlan({...proposed,subject:null}));
});

test('named follow uses the visible subject and requires a tracking-enabled turn', async () => {
  const mouse = {label: 'white mouse', box: [0.2, 0.25, 0.3, 0.25]};
  const apply = {mode: 'apply', subject: mouse, actions: [{tool: 'follow', value: 0}], reply: ''};
  const clarification = {mode: 'clarify', subject: null, actions: [], reply: '左边还是右边的白色鼠标？'};
  const missing = {mode: 'unavailable', subject: null, actions: [], reply: 'I cannot see a cat in the view.'};
  assert.throws(() => checkCameraPlan(apply));
  for (const invalid of [
    {...apply, subject: null},
    {...apply, actions: [{tool: 'follow', value: 1}]},
    {...apply, actions: [...apply.actions, {tool: 'exposure', value: 0.4}]},
  ]) assert.throws(() => checkCameraPlan(invalid, {allowFollow: true}));

  const frame = Buffer.from([255,216,255,217]);
  for (const scenario of [
    {request: '白色鼠标', language: 'zh', plan: clarification},
    {request: '右边那个', language: 'zh', previousRequest: '白色鼠标', clarificationAnswer: '右边那个', plan: apply},
    {request: 'the kitten', language: 'en', plan: missing},
  ]) {
    const {plan: response, ...turn} = scenario;
    const actual = await planCameraShot({...turn, frame, allowFollow: true}, {fetchLocal: async (_, config) => {
      const {messages} = JSON.parse(config.body);
      assert.match(messages[0].content, /Actions: {"follow":/);
      assert.equal(JSON.parse(messages[1].content).previousRequest, scenario.previousRequest);
      return Response.json({done_reason: 'stop', message: {content: JSON.stringify(response)}});
    }});
    assert.deepEqual(actual, response);
  }

  await assert.rejects(planCameraShot({request: 'white mouse', frame, language: 'en', allowFollow: true}, {
    fetchLocal: async () => Response.json({done_reason: 'stop', message: {content: JSON.stringify(plan)}}),
  }), /Unrelated camera action/);
});

test('does not apply a plan for an explicitly advice-only turn', async () => {
  const turn = {frame:Buffer.from([255,216,255,217]),request:'Suggest how to brighten it. Advice only.',language:'en'};
  let attempts = 0;
  const result = await planCameraShot(turn, { fetchLocal: async () => {
    attempts += 1;
    return Response.json({ done_reason: 'stop', message: { content: JSON.stringify(plan) } });
  } });
  assert.equal(attempts, 2);
  assert.equal(result.mode, 'unavailable');
  assert.deepEqual(result.actions, []);
  assert.equal(result.subject, null);
});

test('paired camera endpoint respects direction changes and how-to questions', async (t) => {
  const { once } = await import('node:events');
  const { createLocalVisionServer } = await import('../local-vision.mjs');
  const token = 'fixture-only';
  const seen = [];
  let candidate;
  let askForAdvice;
  let explanation;
  const server = createLocalVisionServer({
    token,
    fetchLocal: async (_url, init) => {
      const body = JSON.parse(init.body);
      const context = JSON.parse(body.messages[1].content);
      seen.push({ intent: context.intent, format: body.format, instruction: body.messages[0].content });
      // Simulate an initially helpful model. If the server then insists on making
      // a change, it proposes the previous actionable plan on the second attempt.
      const result = askForAdvice && seen.length === 1 ? explanation : candidate;
      return Response.json({ done_reason: 'stop', message: { content: JSON.stringify(result) } });
    },
  }).listen(0, '127.0.0.1');
  t.after(() => { server.closeAllConnections(); server.close(); });
  await once(server, 'listening');
  const cases = [
    ['en', 'Actually, advice only. What would darkening it do?', 'Darken the background behind the mug.', false, true],
    ['zh', '我只要建议，先讲讲为什么要跟这个主体。', '请跟踪白色鼠标', true, true],
    ['en', 'How could I soften the background while filming?', undefined, false, true],
    ['zh', '我应该怎么把脸调亮，同时保住窗外的细节？', undefined, false, true],
    ['en', 'Could you show me how to brighten the label?', undefined, false, true],
    ['zh', '教我怎么把这片叶子的颜色调亮。', undefined, false, true],
    ['en', 'The cup on the left.', 'Darken the background behind the mug.', false, false],
    ['zh', '右边的白色鼠标。', '请跟踪白色鼠标', true, false],
    ['en', 'Can you soften the background for me?', undefined, false, false],
    ['zh', '帮我把脸调亮，保留窗外的细节。', undefined, false, false],
  ];
  for (const [language, words, previousRequest, allowFollow, advice] of cases) {
    await t.test(words, async () => {
      seen.length = 0;
      askForAdvice = advice;
      explanation = { mode: 'advice', subject: null, actions: [],
        reply: language === 'zh' ? '先看主体和背景之间的亮度差。' : 'Check the brightness difference between the subject and its background.' };
      candidate = { mode: 'apply', subject, actions: [{ tool: allowFollow ? 'follow' : 'backgroundEV', value: allowFollow ? 0 : -0.3 }], reply: '' };
      const response = await fetch('http://127.0.0.1:' + server.address().port + '/v1/camera-plan', {
        method: 'POST', headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json' },
        body: JSON.stringify({ words, language, previousRequest, allowFollow, image: '/9j/2Q==',
          subjectLocked: false, look: { strength: 0, subjectEV: 0, backgroundEV: 0, contrast: 0, blur: 0 } }),
      });
      assert.equal(response.status, 200);
      assert.deepEqual(await response.json(), advice ? explanation : candidate);
      assert.equal(seen.length, 1);
      if (advice) {
        assert.equal(seen[0].intent, 'advice');
        assert.equal(seen[0].format.properties.actions.maxItems, 0);
        assert.match(seen[0].instruction, /has no setting for aperture, shutter duration, ISO/);
        assert.match(seen[0].instruction, /Actions: \{\}/);
      }
    });
  }
});

test('rewrites truncated advice as a whole and preserves necessary conditions in both languages', async () => {
  const turn = { frame: Buffer.from([255,216,255,217]), request: 'Advice only.', language: 'en' };
  const advice = reply => ({ mode: 'advice', subject: null, actions: [], reply });
  const response = reply => ({done_reason:'stop',message:{content:JSON.stringify(advice(reply))}});
  const original = 'The camera can come closer. This only helps when the lamp moves with the camera, ';
  const scripts = [
    ['en',response(original),'Moving closer helps illuminate the subject only if the light moves closer too.'],
    ['zh',response('可以把相机移近。这取决于光源是否也随相机移动，'),'只有光源也随相机靠近时，主体才可能获得更多照明。'],
    ['en',{done_reason:'length',message:{content:'{"mode":"advice","reply":"Move the lamp if'}},
     'Move the lamp closer if you want to increase the light on the subject.'],
    ['zh',response('光'.repeat(299)+'源'),'从侧面补光能改变这一侧的明暗。'],
  ];
  for (const [language, first, final] of scripts) {
    const queued = [first,response(final)];
    const result = await planCameraShot({...turn,language}, {fetchLocal:async (_,init) => {
      const body = JSON.parse(init.body);
      assert.equal(body.format.properties.actions.maxItems,0);
      if (queued.length === 1) assert.match(body.messages[0].content,/whole answer/);
      return Response.json(queued.shift());
    }});
    assert.equal(queued.length,0);
    assert.deepEqual(result,advice(final));
  }
  assert.throws(() => checkCameraPlan(advice(original)), /Unusable camera plan/);
  for (const complete of ['Use f/2.8 on an adjustable lens','“Try softer light.”','在眼睛上对焦。','x'.repeat(299)+'.']) {
    assert.deepEqual(checkCameraPlan(advice(complete)),advice(complete));
  }
});

test('cannot speak the first sentence of repeatedly truncated advice by dropping its qualification', async () => {
  const broken = {mode:'advice',subject:null,actions:[],reply:'Move the camera closer. This is true only if,'};
  let calls = 0;
  const result = await planCameraShot({frame:Buffer.from([255,216,255,217]),language:'en',request:'Advice only.'},{
    fetchLocal:async () => { calls += 1; return Response.json({done_reason:'stop',message:{content:JSON.stringify(broken)}}); },
  });
  assert.equal(calls,2);
  assert.equal(result.mode,'unavailable');
  assert.deepEqual(result.actions,[]);
  assert.match(result.reply,/complete suggestion/);
  assert.doesNotMatch(result.reply,/closer/);

  const unexpectedEdit = {mode:'apply',subject:null,actions:[{tool:'contrast',value:.1}],reply:''};
  const outputs = [broken,unexpectedEdit];
  const repaired = await planCameraShot({frame:Buffer.from([255,216,255,217]),language:'en',request:'Interesting light today.'},{
    fetchLocal:async (_,init) => {
      const body = JSON.parse(init.body);
      if (outputs.length === 1) assert.equal(body.format.properties.actions.maxItems,0);
      return Response.json({done_reason:'stop',message:{content:JSON.stringify(outputs.shift())}});
    },
  });
  assert.equal(repaired.mode,'unavailable');
  assert.deepEqual(repaired.actions,[]);
});


test('camera planner accepts optional multimodal correctedTranscript and strips blank values', () => {
  const withFix = checkCameraPlan({
    mode: 'apply',
    subject: { label: 'grey cat', box: [0.3, 0.2, 0.3, 0.5] },
    actions: [{ tool: 'subjectEV', value: 0.3 }],
    reply: '',
    correctedTranscript: '  把灰猫提亮一点  ',
  });
  assert.equal(withFix.correctedTranscript, '把灰猫提亮一点');

  const withBlank = checkCameraPlan({
    mode: 'advice',
    subject: null,
    actions: [],
    reply: 'Move closer to the window.',
    correctedTranscript: '   ',
  });
  assert.equal(Object.hasOwn(withBlank, 'correctedTranscript'), false);

  assert.throws(() => checkCameraPlan({
    mode: 'advice',
    subject: null,
    actions: [],
    reply: 'Move closer to the window.',
    correctedTranscript: 'x'.repeat(241),
  }), /Unusable camera plan/);
});
