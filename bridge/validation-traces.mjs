import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, unlink, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

export const traceBodyLimit = 4_000_000;

const kinds = new Set(`recording_started sync_mark recording_stopped tracking_selection framing_requested tracking_state
tracking_decision viewfinder_frame camera_connection tracking_reply motion_send motion_reply utterance_ended
recognition_received voice_route camera_plan_request camera_plan_result exposure_request exposure_write exposure_write_ack exposure_readback
preview_edit_verified feedback_requested audio_playback_started head_pose hevc_frame`.split(/\s+/));
const pattern = /^[a-zA-Z0-9_]{1,35}$/;
const record = (value) => value != null && typeof value === 'object' && !Array.isArray(value);
const only = (value, ...keys) => Object.keys(value).every((key) => keys.includes(key));

const headFields = ['rawYawDeg', 'rawPitchDeg', 'rawYawRate', 'rawPitchRate',
  'filteredYawDeg', 'filteredPitchDeg', 'filteredYawRate', 'filteredPitchRate'];

function numericTelemetry({ kind, stage, values }) {
  if (kind === 'head_pose') {
    return stage === undefined && record(values) && only(values, ...headFields) &&
      headFields.every(key => Number.isFinite(values[key]) && Math.abs(values[key]) <= 1_000_000);
  }
  if (kind === 'hevc_frame') {
    return stage === undefined && record(values) && only(values, 'keyframe') &&
      (values.keyframe === 0 || values.keyframe === 1);
  }
  return true;
}

export function isValidationTrace(trace) {
  if (!record(trace) || !only(trace, 'version', 'id', 'build', 'startedAt', 'events', 'omitted') || trace.version !== 1 ||
      typeof trace.id !== 'string' || !/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(trace.id) ||
      typeof trace.build !== 'string' || !/^[0-9]{1,12}$/.test(trace.build) ||
      typeof trace.startedAt !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(trace.startedAt) ||
      !Number.isSafeInteger(trace.omitted) || trace.omitted < 0 || !Array.isArray(trace.events) ||
      trace.events.length < 2 || trace.events.length > (trace.events[0]?.stage === 'characterisation' ? 10_000 : 2500) || trace.events[0]?.kind !== 'recording_started' ||
      trace.events.at(-1)?.kind !== 'recording_stopped') return false;
  return trace.events.every((event, sequence) => record(event) &&
    only(event, 'kind', 'sequence', 'elapsedMs', 'stage', 'values') && event.sequence === sequence &&
    kinds.has(event.kind) && Number.isFinite(event.elapsedMs) && event.elapsedMs >= 0 && numericTelemetry(event) &&
    (event.stage === undefined || (typeof event.stage === 'string' && pattern.test(event.stage))) &&
    (event.values === undefined || (record(event.values) && Object.keys(event.values).length <= 12 &&
      Object.entries(event.values).every(([key, value]) => pattern.test(key) && Number.isFinite(value)))));
}

export function validationArchive(directory) {
  const pending = new Map();
  return async (bytes) => {
    let trace;
    try { trace = JSON.parse(bytes); } catch { return { status: 400, error: 'invalid_trace' }; }
    if (!isValidationTrace(trace)) return { status: 400, error: 'invalid_trace' };
    const id = trace.id.toLowerCase();
    const previous = pending.get(id);
    const next = (async () => {
      if (previous) await previous.catch(() => {});
      await mkdir(directory, { recursive: true });
      const path = join(directory, `${id}.json`);
      const existing = await readFile(path).catch((error) => {
        if (error.code === 'ENOENT') return null;
        throw error;
      });
      if (existing && !existing.equals(bytes)) return { status: 409, error: 'trace_id_conflict' };
      if (!existing) {
        const staged = join(directory, `${randomUUID()}.partial`);
        try {
          await writeFile(staged, bytes, { flag: 'wx', mode: 0o600 });
          await rename(staged, path);
        } finally {
          await unlink(staged).catch(() => {});
        }
      }
      return { status: 201, id: trace.id, acceptedEvents: trace.events.length };
    })();
    pending.set(id, next);
    try {
      return await next;
    } finally {
      if (pending.get(id) === next) pending.delete(id);
    }
  };
}
