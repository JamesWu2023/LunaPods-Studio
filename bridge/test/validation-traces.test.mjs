import assert from 'node:assert/strict';
import test from 'node:test';
import { isValidationTrace, traceBodyLimit } from '../validation-traces.mjs';
import { summarizeValidationTrace } from '../tools/validation-summary.mjs';

const event = (kind, elapsedMs, values, stage) => ({ kind, elapsedMs, values, stage });
const trace = (events, fullRate = true) => ({
  version: 1, id: '2A953450-2460-40E4-AABB-55102CAB6EE4', build: '52',
  startedAt: '2026-12-01T01:00:00Z', omitted: 0,
  events: [event('recording_started', 0, undefined, fullRate ? 'characterisation' : undefined),
    ...events, event('recording_stopped', 200)].map((item, sequence) => ({ ...item, sequence })),
});
const head = (ms, raw, filtered) => event('head_pose', ms, {
  rawYawDeg: raw, rawPitchDeg: raw, rawYawRate: 0, rawPitchRate: 0,
  filteredYawDeg: filtered, filteredPitchDeg: 0, filteredYawRate: 0, filteredPitchRate: 0,
});

test('validation accepts legacy v1 and only bounded numeric fields in new events', () => {
  assert.equal(isValidationTrace(trace([], false)), true);
  assert.equal(isValidationTrace(trace([head(1, 2, 3), event('hevc_frame', 2, { keyframe: 1 })])), true);
  const privateEvent = head(1, 2, 3);
  privateEvent.values.transcript = 1;
  assert.equal(isValidationTrace(trace([privateEvent])), false);
  assert.equal(isValidationTrace(trace([head(1, NaN, 3)])), false);
  assert.equal(isValidationTrace(trace([{ ...head(1, 2, 3), stage: 'text' }])), false);
  assert.equal(isValidationTrace(trace([event('hevc_frame', 2, { keyframe: '1' })])), false);
  const samples = Array.from({ length: 9999 }, () => head(1, 2, 3));
  assert.equal(isValidationTrace(trace(samples.slice(0, 9998))), true);
  assert.equal(isValidationTrace(trace(samples)), false);
  assert.equal(isValidationTrace(trace(samples.slice(0, 2499), false)), false);
  const dense = trace(Array.from({ length: 9998 }, (_, i) => {
    const sample = head(1 + i / 100, 0, 0);
    for (const key of Object.keys(sample.values)) sample.values[key] = -999999.999;
    return sample;
  }));
  assert.ok(Buffer.byteLength(JSON.stringify(dense)) < traceBodyLimit);
});

test('characterisation separates cadence, pose age, ACK outcomes, jitter and preview recovery', () => {
  const summary = summarizeValidationTrace(trace([
    event('motion_send', 5, { poseAgeMs: 4 }), event('motion_send', 25, { poseAgeMs: 8 }),
    event('motion_send', 45), event('motion_send', 65),
    event('motion_reply', 10, { sendSequence: 1, durationMs: 5 }, 'ack'),
    event('motion_reply', 40, { sendSequence: 2, durationMs: 15 }, 'ack'),
    event('motion_reply', 50, { sendSequence: 2, durationMs: 25 }, 'ack'),
    event('motion_reply', 65, { sendSequence: 3, durationMs: 20 }, 'timeout'),
    event('motion_reply', 75, { sendSequence: 90, durationMs: 10 }, 'timeout'),
    head(40, 100, 50), head(10, 100, 50), head(20, -2, -1), head(30, 2, 1),
    event('sync_mark', 15, { number: 1 }), event('sync_mark', 35, { number: 2 }),
    ...[0, 25, 75].map(ms => event('hevc_frame', ms, { keyframe: 0 })),
    event('camera_connection', 32, undefined, 'preview_interrupted'),
    event('camera_connection', 70, undefined, 'preview_live'),
    event('utterance_ended', 100), event('recognition_received', 120),
    event('camera_plan_result', 156, { durationMs: 26 }, 'camera_plan'),
  ]), [1, 2]);
  assert.equal(summary.headMotion.cadenceHz, 100);
  assert.deepEqual(summary.headMotion.poseAgeMs, { count: 2, medianMs: 6, p95Ms: 7.8, maxMs: 8 });
  assert.deepEqual(summary.headMotion.stationaryJitter.yaw, { rawRmsDeg: 2, filteredRmsDeg: 1, attenuationPercent: 50 });
  assert.equal(summary.ucd2Velocity.cadenceHz, 50);
  assert.deepEqual(summary.ucd2Velocity.ackRtt, { count: 2, medianMs: 10, p95Ms: 14.5, p99Ms: 14.9, maxMs: 15 });
  assert.equal(summary.ucd2Velocity.timeouts, 1);
  assert.equal(summary.ucd2Velocity.missingReplies, 1);
  assert.equal(summary.hevcViewfinderInput.fps, 26.7);
  assert.deepEqual(summary.hevcViewfinderInput.interFrame, { count: 2, medianMs: 37.5, p95Ms: 48.8, maxMs: 50 });
  assert.equal(summary.hevcViewfinderInput.previewRecovery.medianMs, 38);
  assert.equal(summary.turns[0].recognitionMs, 20);
  assert.equal(summary.turns[0].planMs, 26);
  assert.equal(summary.timeline.some(item => item.kind === 'head_pose'), false);
});

test('legacy probes and unconfirmed replies do not imply FPS, command cadence or timeouts', () => {
  const summary = summarizeValidationTrace(trace([
    event('motion_send', 5), event('motion_send', 165),
    event('motion_reply', 75, { sendSequence: 1, durationMs: 70 }, 'unconfirmed'),
    event('viewfinder_frame', 8), event('viewfinder_frame', 188),
  ], false));
  assert.equal(summary.fullRate, false);
  assert.equal(summary.hevcViewfinderInput.fps, null);
  assert.equal(summary.ucd2Velocity.cadenceHz, null);
  assert.equal(summary.ucd2Velocity.timeouts, 0);
  assert.equal(summary.ucd2Velocity.legacyUnconfirmed, 1);
  assert.equal(summary.headMotion.stationaryJitter, null);
});

test('retains recovered and open interruptions and correlates only observed evidence', () => {
  const sample = trace([
    event('camera_connection', 1, undefined, 'connected'),
    event('camera_connection', 5, undefined, 'preview_live'),
    event('camera_connection', 10, undefined, 'preview_interrupted'),
    event('camera_connection', 12, undefined, 'preview_interrupted'),
    // Two replies for the same command, plus an unmatched ACK.
    event('motion_send', 9), event('motion_reply', 16, { sendSequence: 5, durationMs: 7 }, 'ack'),
    event('motion_reply', 18, { sendSequence: 5, durationMs: 9 }, 'ack'),
    event('motion_reply', 19, { sendSequence: 99, durationMs: 2 }, 'ack'),
    event('hevc_frame', 11, { keyframe: 1 }), event('hevc_frame', 15, { keyframe: 0 }),
    event('viewfinder_frame', 17, undefined, 'enqueue_only'),
    event('camera_connection', 24, undefined, 'preview_live'),
    event('viewfinder_frame', 25, undefined, 'display_probe'),
    event('camera_connection', 90, undefined, 'preview_interrupted'),
    event('camera_connection', 135, undefined, 'disconnected'),
  ]);
  sample.omitted = 3;
  const { previewOutput, hevcViewfinderInput } = summarizeValidationTrace(sample);
  assert.equal(hevcViewfinderInput.previewRecovery.count, 1);
  assert.equal(hevcViewfinderInput.previewRecovery.medianMs, 14);
  assert.equal(previewOutput.omittedEvents, 3);
  assert.equal(previewOutput.displayProbes, 1);
  assert.equal(previewOutput.enqueueOnlyProbes, 1);
  assert.deepEqual(previewOutput.interruptions, [
    { startMs: 10, liveReportedAtMs: 24, timeToStopMs: null, controlStateAtStart: 'connected',
      controlTransitions: [], enqueuedHevcArrivals: 2, independentHevcArrivals: 1, displayProbes: 0,
      enqueueOnlyProbes: 1, acknowledgedMotionReplies: 1 },
    { startMs: 90, liveReportedAtMs: null, timeToStopMs: 110, controlStateAtStart: 'connected',
      controlTransitions: [{ atMs: 135, stage: 'disconnected' }], enqueuedHevcArrivals: 0,
      independentHevcArrivals: 0, displayProbes: 0, enqueueOnlyProbes: 0, acknowledgedMotionReplies: 0 },
  ]);
});

test('only measured render differences spanning the same speech onset confirm a visible edit', () => {
  const observed = trace([
    event('utterance_ended', 10), event('recognition_received', 20),
    event('utterance_ended', 50), event('recognition_received', 70),
    event('exposure_request', 71, undefined, 'relative_ev'),
    event('exposure_readback', 72, { durationMs: 60 }, 'confirmed_ev'),
    event('camera_plan_result', 75, { durationMs: 20 }, 'look_plan'),
    event('feedback_requested', 78, undefined, 'spoken_and_visible'),
    event('audio_playback_started', 80, undefined, 'bluetooth_route'),
    event('viewfinder_frame', 85, undefined, 'display_probe'),
    event('preview_edit_verified', 90, { meanRgbChange: 1, durationMs: 80 }, 'render_difference'),
    event('preview_edit_verified', 95, { meanRgbChange: 1 }, 'render_difference'),
    event('preview_edit_verified', 100, { meanRgbChange: 0, durationMs: 50 }, 'render_difference'),
  ]);
  const [superseded, current] = summarizeValidationTrace(observed).turns;
  assert.equal(superseded.renderVerificationMs, null);
  assert.equal(current.renderVerificationMs, null);
  assert.equal(current.planMs, null);
  assert.equal(current.cameraEvReadbackMs, null);
  assert.equal(current.audioPlaybackStartMs, 30);
  const verified = trace([...observed.events.slice(1, -1),
    event('camera_plan_result', 105, { durationMs: 25 }, 'look_plan'),
    event('exposure_readback', 110, { durationMs: 39 }, 'confirmed_ev'),
    event('preview_edit_verified', 121.25, { meanRgbChange: 1, durationMs: 71.25 }, 'render_difference'),
  ]);
  const turn = summarizeValidationTrace(verified).turns[1];
  assert.equal(turn.planOutcome, 'look_plan');
  assert.equal(turn.cameraEvReadbackMs, 60);
  assert.equal(turn.renderVerificationMs, 71.3);
});

test('backdated speech ends pair with the recognition that logged them', () => {
  const { turns } = summarizeValidationTrace(trace([
    event('utterance_ended', 5), event('recognition_received', 30),
    event('utterance_ended', 25), event('recognition_received', 60),
    // A further recognized utterance was missing its speech endpoint.
    event('recognition_received', 70),
    event('preview_edit_verified', 80, { meanRgbChange: 1, durationMs: 55 }, 'render_difference'),
  ]));
  assert.deepEqual(turns.map(turn => turn.recognitionMs), [25, 35]);
  assert.deepEqual(turns.map(turn => turn.renderVerificationMs), [null, null]);
});
