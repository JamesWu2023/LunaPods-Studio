import { cameraRequestIntent, checkCameraPlan, planCameraShot } from './camera-planner.mjs';
import { runCodexJob } from './codex-studio.mjs';

const design = /(?:设计|编排|策划|复刻).{0,18}(?:运镜|滤镜|风格|调色)|\b(?:design|plan|choreograph|recreate)\b.{0,50}\b(?:camera move|shot sequence|filter|grade|look)\b/i;
const complexity = /关键帧|曲线|分段|参考|经典|电影|同时|并且|再|约束|\b(?:keyframes?|eas(?:e|ing)|reference|cinematic|film|seconds?|whilst|then|while|and)\b/i;
const scene = /当前|画面|主体|这个|这一帧|画面中|眼前|\b(?:this|these|current|frame|subject|face|person|controller|left|right)\b/i;
const output = {
  type: 'object', additionalProperties: false, required: ['reply'],
  properties: { reply: { type: 'string' } },
};

export function cameraRoute({ request, previousRequest, selection, allowFollow }) {
  return !allowFollow && !previousRequest && !selection && design.test(request) && complexity.test(request) && !scene.test(request)
    ? 'creative' : 'local';
}

export function makeCreativeProviders({ codexPath, deepseekKey, fetchRemote = fetch, semantic = false }) {
  const providers = [];
  const instruction = semantic
    ? [
        'Translate the supplied photography request into a short photographic brief in its language.',
        'You have the words only. Never infer the scene, identify a subject in the image or invent measurements.',
        'Keep the subject description, desired look, protected features and any exact settings or exclusions. If the user chooses a technique, preserve it as the sole requested change unless they explicitly request another.',
        'Describe the intended visual relationships, such as natural skin against cooler shadows or a crisp subject against a soft background.',
        'Separate capture settings from reversible preview edits. Do not propose numbers the user did not give or claim anything ran.',
        'Return the brief as reply, under 240 characters. If intent is ambiguous, describe the ambiguity without choosing for the user.',
      ].join(' ')
    : 'Design a practical, bounded photography workflow for the requested style or shot sequence. Give concrete anchors, timing, exposure, focus and easing choices when relevant. State what the user can preview. The camera has not been moved or adjusted. Reply in the request language, in at most 400 characters.';
  if (codexPath) providers.push(async (turn, signal) => JSON.parse(await runCodexJob({
    name: 'camera_assistant', instruction, text: JSON.stringify(turn), schema: output,
  }, { codexPath, timeoutMs: semantic ? 5600 : 5400, signal })).reply);
  if (deepseekKey) providers.push(async (turn, signal) => {
    const response = await fetchRemote('https://api.deepseek.com/chat/completions', {
      method: 'POST', redirect: 'error', headers: { Authorization: 'Bearer ' + deepseekKey, 'Content-Type': 'application/json' },
      signal: AbortSignal.any([signal, AbortSignal.timeout(1500)]),
      body: JSON.stringify({ model: 'deepseek-flash', thinking: { type: 'disabled' },
        response_format: { type: 'json_object' }, max_tokens: 260,
        messages: [{ role: 'system', content: instruction + ' Return a JSON object with a single string key reply.' },
          { role: 'user', content: JSON.stringify(turn) }] }),
    });
    if (!response.ok) throw new Error('Creative text provider unavailable');
    return JSON.parse((await response.json()).choices[0].message.content).reply;
  });
  return providers;
}

export function canInterpretRemotely(turn) {
  if (!turn.allowSemanticAssist || turn.allowFollow || turn.previousRequest || turn.recentOutcome) return false;
  return !/(?:不要|别|请勿|不许).{0,14}(?:云端|联网|上传|外发|远程)|离线|仅本地|\b(?:offline|stay local|local only|without (?:cloud|internet)|no cloud|(?:do not|don't|never)\s+(?:upload|send|share|use the cloud))\b/iu.test(turn.request);
}

function fastIntent(turn) {
  if (turn.allowFollow || turn.previousRequest || turn.clarificationAnswer || turn.selection || turn.recentOutcome) return null;
  const ev = /^\s*(?:please\s+)?(?:raise|lower|adjust) (?:the )?exposure by ([+-]?(?:\d+(?:\.\d+)?|\.\d+))\s*(?:ev|stops?)\.?\s*$/i.exec(turn.request);
  if (ev) {
    const value = Number(ev[1]);
    const verb = ev[0].trim().toLowerCase().replace(/^please\s+/, '').split(' ')[0];
    if (value === 0 || Math.abs(value) > 1 || (verb === 'raise' && value < 0) ||
        (verb === 'lower' && ev[1].startsWith('+')) || (verb === 'adjust' && !/^[+-]/.test(ev[1]))) return null;
    return { kind: 'exposure', value: verb === 'lower' ? -Math.abs(value) : value };
  }
  const visual = /画面|那[个位]|这[个位张]|窗户|\b(?:window|background|foreground|color|colour|here|that|my|our|it)\b/i;
  return cameraRequestIntent(turn.request) === 'advice' && !scene.test(turn.request) && !visual.test(turn.request)
    ? { kind: 'advice' } : null;
}

function acceptsFast(plan, intent) {
  if (intent.kind === 'advice') return plan.mode === 'advice';
  return plan.mode === 'apply' && plan.subject === null && plan.actions.length === 1 &&
    plan.actions[0].tool === 'exposure' && plan.actions[0].value === intent.value;
}

async function fastPlan(turn, intent, fetchLocal, signal) {
  let output;
  try {
    const response = await fetchLocal('http://127.0.0.1:11434/api/chat', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      signal: AbortSignal.any([signal, AbortSignal.timeout(1800)]),
      body: JSON.stringify({
        model: 'qwen3.6:35b-a3b', stream: false, think: false, format: 'json', keep_alive: '5m',
        options: { temperature: 0, num_ctx: 1024, num_predict: 160 },
        messages: [
          { role: 'system', content: 'Return JSON with mode, subject, actions, reply. Always use null subject. For advice use mode advice, empty actions and concise advice in the requested language. For exposure use mode apply, one {tool:"exposure",value:<signed delta>} action and an empty reply. Never claim a camera change occurred.' },
          { role: 'user', content: JSON.stringify({ request: turn.request, language: turn.language, intent }) },
        ],
      }),
    });
    if (!response.ok) return {};
    output = await response.json();
    if (output.done_reason !== 'stop') return {};
  } catch { return {}; }
  try {
    const content = output.message?.content;
    if (typeof content !== 'string' || content.length > 3000) return { rejected: true };
    const plan = checkCameraPlan(JSON.parse(content));
    return acceptsFast(plan, intent) && (intent.kind === 'exposure' ||
      /[\u3400-\u9fff]/u.test(plan.reply) === (turn.language === 'zh')) ? { plan } : { rejected: plan };
  } catch { return { rejected: true }; }
}

export async function routeCameraPlan(turn, { creative = [], semantic = [], fetchLocal = fetch, signal, fastTier = false, logPair }) {
  const intent = fastTier && fastIntent(turn);
  if (intent) {
    const fast = await fastPlan(turn, intent, fetchLocal, signal);
    signal.throwIfAborted();
    if (fast.plan) return fast.plan;
    const chosen = await planCameraShot(turn, { fetchLocal, signal });
    if (fast.rejected && acceptsFast(chosen, intent)) {
      await logPair?.({ intent: intent.kind, language: turn.language, chosen, rejected: fast.rejected });
    }
    if (intent.kind === 'exposure' && chosen.mode === 'apply' && !acceptsFast(chosen, intent)) {
      return { mode: 'unavailable', subject: null, actions: [], reply: 'Could not verify the exact exposure change.' };
    }
    return chosen;
  }
  if (semantic.length && canInterpretRemotely(turn)) {
    const briefDeadline = AbortSignal.any([signal, AbortSignal.timeout(7300)]);
    const text = { request: turn.request, language: turn.language };
    let brief;
    for (const interpret of semantic) {
      if (briefDeadline.aborted) break;
      try {
        const result = await interpret(text, briefDeadline);
        if (typeof result !== 'string' || !result.trim() || result.length > 240 ||
            /[\u3400-\u9fff]/u.test(result) !== (turn.language === 'zh')) continue;
        if (!briefDeadline.aborted) { brief = result.trim(); break; }
      } catch { /* The next text provider can interpret the original words. */ }
    }
    signal.throwIfAborted();
    return planCameraShot(turn, { fetchLocal, signal, brief });
  }
  if (turn.allowSemanticAssist && canInterpretRemotely(turn) && cameraRoute(turn) === 'creative') {
    const textTurn = { request: turn.request, language: turn.language };
    for (const compose of creative) {
      if (signal.aborted) break;
      try {
        const reply = await compose(textTurn, signal);
        const containsMandarin = typeof reply === 'string' && /[\u3400-\u9fff]/u.test(reply);
        if (containsMandarin !== (turn.language === 'zh')) continue;
        return checkCameraPlan({ mode: 'advice', subject: null, actions: [], reply });
      } catch { /* Continue to the next supported text planner or the local model. */ }
    }
  }
  return planCameraShot(turn, { fetchLocal, signal });
}
