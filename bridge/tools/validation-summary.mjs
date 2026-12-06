import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { isValidationTrace } from '../validation-traces.mjs';

const time = (value) => Math.round(value * 10) / 10;
const measurements = new Set(['head_pose', 'hevc_frame', 'viewfinder_frame', 'motion_send', 'motion_reply', 'tracking_decision']);

function distribution(values, includeP99 = false) {
  const sorted = values.filter(value => Number.isFinite(value) && value >= 0).sort((a, b) => a - b);
  const percentile = (p) => {
    if (!sorted.length) return null;
    const index = (sorted.length - 1) * p;
    const lower = Math.floor(index);
    return time(sorted[lower] + (index - lower) * (sorted[Math.ceil(index)] - sorted[lower]));
  };
  return { count: sorted.length, medianMs: percentile(0.5), p95Ms: percentile(0.95),
    ...(includeP99 ? { p99Ms: percentile(0.99) } : {}), maxMs: percentile(1) };
}

function cadence(events) {
  const spanMs = (events.at(-1)?.elapsedMs ?? 0) - (events[0]?.elapsedMs ?? 0);
  return spanMs > 0 ? time((events.length - 1) * 1000 / spanMs) : null;
}

function stationaryJitter(head, events, marks) {
  if (!marks) return null;
  const find = (number) => events.find(event => event.kind === 'sync_mark' && event.values?.number === number);
  const [start, end] = marks.map(find);
  if (!start || !end || start.elapsedMs >= end.elapsedMs) throw new Error('Stationary marks must exist in chronological order.');
  const samples = head.filter(event => event.elapsedMs >= start.elapsedMs && event.elapsedMs < end.elapsedMs);
  const rms = (key) => {
    if (samples.length < 2) return null;
    const mean = samples.reduce((sum, event) => sum + event.values[key], 0) / samples.length;
    return Math.sqrt(samples.reduce((sum, event) => sum + (event.values[key] - mean) ** 2, 0) / samples.length);
  };
  const axis = (raw, filtered) => {
    const rawRms = rms(raw), filteredRms = rms(filtered);
    const rounded = (value) => value === null ? null : Math.round(value * 10000) / 10000;
    return { rawRmsDeg: rounded(rawRms), filteredRmsDeg: rounded(filteredRms),
      attenuationPercent: rawRms > 0 ? time(100 * (1 - filteredRms / rawRms)) : null };
  };
  return { marks, samples: samples.length, yaw: axis('rawYawDeg', 'filteredYawDeg'),
    pitch: axis('rawPitchDeg', 'filteredPitchDeg') };
}

// hevc_frame uses the arrival timestamp of an access unit successfully enqueued.
// A display_probe samples a new displayed pixel buffer. Neither is a raw Wi-Fi probe.
function previewEvidence(events, replies, omitted) {
  const episodes = [], recovered = [], displayTimes = [];
  let open, controlState = null, enqueueOnlyProbes = 0;
  const controlStages = new Set(['connected', 'connecting', 'disconnected', 'failed']);
  for (const event of events) {
    const { kind, stage, elapsedMs, values } = event;
    if (kind === 'camera_connection') {
      if (controlStages.has(stage)) {
        controlState = stage;
        if (open) open.controlTransitions.push({ atMs: time(elapsedMs), stage });
      } else if (stage === 'preview_interrupted' && !open) {
        open = { startMs: elapsedMs, liveReportedAtMs: null, timeToStopMs: null,
          controlStateAtStart: controlState, controlTransitions: [],
          enqueuedHevcArrivals: 0, independentHevcArrivals: 0, displayProbes: 0,
          enqueueOnlyProbes: 0, acknowledgedMotionReplies: 0 };
        episodes.push(open);
      } else if (stage === 'preview_live' && open) {
        recovered.push(elapsedMs - open.startMs);
        open.liveReportedAtMs = time(elapsedMs);
        open = undefined;
      }
    } else if (kind === 'viewfinder_frame' && stage === 'display_probe') {
      displayTimes.push(elapsedMs);
      if (open) open.displayProbes++;
    } else if (kind === 'viewfinder_frame' && stage === 'enqueue_only') {
      enqueueOnlyProbes++;
      if (open) open.enqueueOnlyProbes++;
    } else if (open && kind === 'hevc_frame') {
      open.enqueuedHevcArrivals++;
      open.independentHevcArrivals += values.keyframe;
    } else if (open && kind === 'motion_reply' && stage === 'ack' && replies.get(values?.sendSequence) === event) {
      open.acknowledgedMotionReplies++;
    } else if (open && kind === 'recording_stopped') {
      open.timeToStopMs = time(elapsedMs - open.startMs);
    }
  }
  for (const episode of episodes) episode.startMs = time(episode.startMs);
  return {
    displayProbes: displayTimes.length, enqueueOnlyProbes,
    displayProbeIntervalsMs: distribution(displayTimes.slice(1).map((ms, index) => ms - displayTimes[index])),
    episodes, omittedEvents: omitted, recovery: distribution(recovered),
  };
}

function summarizeTurns(recorded, chronological) {
  // ASR backdates the utterance to the detected end of speech, then logs recognition.
  // Use insertion order to pair these events even when another utterance overlaps.
  const endForRecognition = new Map();
  let pending;
  for (const event of recorded) {
    if (event.kind === 'utterance_ended') pending = event;
    if (event.kind === 'recognition_received' && pending) {
      endForRecognition.set(event.sequence, pending.sequence);
      pending = undefined;
    }
  }
  const turnsByEnd = new Map();
  let end, current, recognizedAt, evRequested;
  for (const event of chronological) {
    const { kind, stage, values, elapsedMs } = event;
    if (kind === 'utterance_ended') {
      end = event;
      current = { endOfSpeechAtMs: time(elapsedMs), recognitionMs: null, planMs: null, planOutcome: null,
        cameraEvReadbackMs: null, renderVerificationMs: null, audioPlaybackStartMs: null };
      turnsByEnd.set(end.sequence, current);
      recognizedAt = undefined;
      evRequested = false;
      continue;
    }
    if (kind === 'recognition_received') {
      const sequence = endForRecognition.get(event.sequence);
      const matching = turnsByEnd.get(sequence);
      if (matching) matching.recognitionMs = time(elapsedMs - recorded[sequence].elapsedMs);
      if (matching && matching === current) recognizedAt = elapsedMs;
      // Recognition without a captured endpoint starts an unmeasurable turn.
      if (sequence === undefined) current = undefined;
      continue;
    }
    if (!current || recognizedAt === undefined) continue;
    const delay = elapsedMs - end.elapsedMs;
    // Plan, readback and playback are observations within the active turn window.
    // A render is attributed only if its own monotonic duration also starts at this utterance.
    const duration = values?.durationMs;
    const startedAfterRecognition = Number.isFinite(duration) && duration >= 0 && duration <= elapsedMs - recognizedAt;
    if (kind === 'camera_plan_result' && current.planMs === null &&
        startedAfterRecognition) {
      current.planMs = time(duration);
      current.planOutcome = stage ?? null;
    } else if (kind === 'exposure_request') {
      evRequested = stage === 'relative_ev' || stage === 'absolute_ev';
    } else if (kind === 'exposure_readback' && stage === 'confirmed_ev' && evRequested && startedAfterRecognition) {
      current.cameraEvReadbackMs ??= time(delay);
    } else if (kind === 'audio_playback_started') {
      current.audioPlaybackStartMs ??= time(delay);
    } else if (kind === 'preview_edit_verified' && stage === 'render_difference' && values?.meanRgbChange > 0 &&
        Number.isFinite(duration) && duration >= 0 && Math.abs(delay - duration) < 0.001) {
      current.renderVerificationMs ??= time(delay);
    }
  }
  return [...turnsByEnd.values()];
}

export function summarizeValidationTrace(trace, stationaryMarks) {
  if (!isValidationTrace(trace)) throw new Error('Invalid LunaPods validation recording.');
  const events = [...trace.events].sort((a, b) => a.elapsedMs - b.elapsedMs || a.sequence - b.sequence);
  const ofKind = (kind) => events.filter(event => event.kind === kind);
  const fullRate = trace.events[0].stage === 'characterisation';
  const head = ofKind('head_pose'), frames = ofKind('hevc_frame'), sends = ofKind('motion_send');
  const sendBySequence = new Map(sends.map(event => [event.sequence, event]));
  const replies = new Map();
  for (const event of ofKind('motion_reply')) {
    const sequence = event.values?.sendSequence;
    const send = sendBySequence.get(sequence);
    if (send && event.elapsedMs >= send.elapsedMs && !replies.has(sequence)) replies.set(sequence, event);
  }
  const outcomes = [...replies.values()];
  const countStage = (stage) => outcomes.filter(event => event.stage === stage).length;
  const preview = previewEvidence(events, replies, trace.omitted);
  const turns = summarizeTurns(trace.events, events);
  const timeline = events.filter(event => !measurements.has(event.kind))
    .map(({ elapsedMs, kind, stage, values }) => ({ atMs: time(elapsedMs), kind, stage, values }));
  return {
    id: trace.id, build: trace.build, startedAt: trace.startedAt, omitted: trace.omitted,
    durationMs: time(trace.events.at(-1).elapsedMs), fullRate,
    headMotion: { samples: head.length, cadenceHz: cadence(head),
      poseAgeMs: distribution(sends.map(event => event.values?.poseAgeMs)),
      stationaryJitter: stationaryJitter(head, events, stationaryMarks) },
    ucd2Velocity: { sends: sends.length, cadenceHz: fullRate ? cadence(sends) : null,
      ackRtt: distribution(outcomes.filter(event => event.stage === 'ack').map(event => event.values?.durationMs), true),
      timeouts: countStage('timeout'), rejected: countStage('rejected'), transportErrors: countStage('transport'),
      legacyUnconfirmed: countStage('unconfirmed'), missingReplies: sends.length - replies.size },
    hevcViewfinderInput: { frames: frames.length, fps: cadence(frames),
      interFrame: distribution(frames.slice(1).map((event, index) => event.elapsedMs - frames[index].elapsedMs)),
      previewRecovery: preview.recovery },
    previewOutput: { displayProbes: preview.displayProbes, enqueueOnlyProbes: preview.enqueueOnlyProbes,
      displayProbeIntervalsMs: preview.displayProbeIntervalsMs,
      interruptions: preview.episodes, omittedEvents: preview.omittedEvents },
    turns, timeline,
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [file, option, range, ...rest] = process.argv.slice(2);
  if (!file || rest.length || (option !== undefined && (option !== '--stationary' || !/^\d+:\d+$/.test(range ?? '')))) {
    throw new Error('Usage: node validation-summary.mjs <recording.json> [--stationary START_MARK:END_MARK]');
  }
  const trace = JSON.parse(await readFile(file, 'utf8'));
  console.log(JSON.stringify(summarizeValidationTrace(trace, range?.split(':').map(Number)), null, 2));
}
