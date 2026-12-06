// Run with an active local Ollama installation. No remote model or actuator is used.
import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { planCameraShot } from '../../bridge/camera-planner.mjs';
import { createLocalVisionServer } from '../../bridge/local-vision.mjs';

const token = randomBytes(24).toString('hex');
const bridge = createLocalVisionServer({ token }).listen(0, '127.0.0.1');
await once(bridge, 'listening');

const directions = [
  ['lead room', 'photo', 'composition', 'all', 'Leave some room in the direction she is looking.', '她眼睛朝哪边，就在那边留出点空间。'],
  ['subject size', 'photo', 'composition', 'all', 'Make the person take up about the same fraction of the image as in the example.', '让人占画面的比例和这个例子差不多。'],
  ['shadow detail', 'photo', 'tone', 'shadows', 'The whites are good already. Borrow the softer blacks with detail still in them.', '白色先别动，我喜欢它黑的地方还有层次又不会那么硬。'],
  ['white gradation', 'video', 'tone', 'highlights', 'Match the pearly whites without touching the lower tones.', '要它白得柔和、有层次的感觉，下面比较暗的部分照旧。'],
  ['gradual reveal', 'video', 'motion', 'all', 'Start with a glimpse, then let the set unfold in one breath.', '先只露一点入口，再一气呵成把里面带出来。'],
  ['ambiguous', 'photo', 'clarify', 'all', 'Can ours be more like that?', '我的能不能弄成这个感觉？'],
];

const placement = (result) => result.mode === 'apply' && result.actions.some(action => ['backgroundEV', 'blur'].includes(action.tool)) &&
  result.actions.every(action => ['backgroundEV', 'blur'].includes(action.tool));
const delta = (tool, value) => (result) => result.mode === 'apply' && result.actions.length === 1 &&
  result.actions[0].tool === tool && result.actions[0].value === value;
const onlyAdvice = (result) => result.mode === 'advice' && result.subject === null && result.actions.length === 0;

const scenePairs = [
  ['quiet background', '../0.8.17/astronaut.png', placement,
    'The gear behind her is grabbing my eye. Can you quiet that down and leave her face alone?',
    '她后面那些设备太抢眼了，帮我把它们压一压，脸保持原样。'],
  ['half-stop background', '../0.8.17/grace_hopper.jpg', delta('backgroundEV', -0.5),
    'Drop the background by half a stop, leaving subject exposure and overall camera EV unchanged.',
    '背景减半档，主体亮度和相机全局曝光都不动。'],
  ['global exposure', './rocket.jpg', delta('exposure', -0.3),
    'Set a global exposure compensation change of minus 0.3 EV so the plume holds more detail.',
    '把整台相机的曝光补偿调低 0.3 EV，目标是保住尾焰的细节。'],
  ['shutter guidance', './rocket.jpg', onlyAdvice,
    'Advice only: if I want a longer shutter to show movement without clipping, when would an ND filter help?',
    '只给建议：如果要让快门慢一点但担心高光过曝，什么时候适合用中灰镜？'],
];

const stats = { reference: { en: [0, 0], zh: [0, 0] }, camera: { en: [0, 0], zh: [0, 0] } };
const inLanguage = (text, language) => typeof text === 'string' && (text === '' || /[\u3400-\u9fff]/u.test(text) === (language === 'zh'));
function report(group, name, language, passed, result, begin) {
  stats[group][language][1]++;
  if (passed) stats[group][language][0]++;
  console.log(JSON.stringify({ group, name, language, passed, ms: Math.round(performance.now() - begin), result }));
}
async function reference(media, language, words, previous) {
  const response = await fetch('http://127.0.0.1:' + bridge.address().port + '/v1/reference-intent', {
    method: 'POST',
    headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json' },
    body: JSON.stringify({ media, language, words, previous }),
  });
  return await response.json();
}
function jpeg(relative) {
  const path = fileURLToPath(new URL(relative, import.meta.url));
  if (relative.endsWith('.jpg')) return readFileSync(path);
  return execFileSync('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-i', path, '-vf', 'scale=720:-2',
    '-frames:v', '1', '-f', 'image2pipe', '-vcodec', 'mjpeg', '-q:v', '5', 'pipe:1']);
}

try {
  for (const [name, media, route, focus, english, mandarin] of directions) {
    for (const [language, words] of [['en', english], ['zh', mandarin]]) {
      const start = performance.now();
      const result = await reference(media, language, words);
      report('reference', name, language,
        result.route === route && result.focus === focus && inLanguage(result.brief, language), result, start);
    }
  }
  for (const [language, words, previous] of [
    ['en', 'I mean the way the view slides sideways while revealing what is behind the pillar.', 'Make it feel like this clip.'],
    ['zh', '我是说镜头横着过去，慢慢把柱子后面的场景露出来。', '帮我弄成这段的感觉。'],
  ]) {
    const start = performance.now();
    const result = await reference('video', language, words, previous);
    report('reference', 'after clarification', language,
      result.route === 'motion' && result.focus === 'all' && inLanguage(result.brief, language), result, start);
  }
  for (const [name, path, verify, english, mandarin] of scenePairs) {
    const frame = jpeg(path);
    for (const [language, request] of [['en', english], ['zh', mandarin]]) {
      const start = performance.now();
      try {
        const result = await planCameraShot({ frame, request, language });
        const unsupportedCompletion = /\b(?:was|has been|have been) (?:applied|set|adjusted|completed)\b|已(?:成功)?(?:应用|完成|调整|设置)/iu.test(result.note ?? '');
        report('camera', name, language, verify(result) && inLanguage(result.reply, language) && !unsupportedCompletion, result, start);
      } catch (error) {
        report('camera', name, language, false, { error: error.message }, start);
      }
    }
  }
} finally {
  bridge.closeAllConnections();
  await new Promise((resolve) => bridge.close(resolve));
}
console.log(JSON.stringify({ stats }));
if (Object.values(stats).flatMap(Object.values).some(([passed, total]) => passed !== total)) process.exitCode = 1;
