import net from 'node:net';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { spawnSync } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { buildPreviewRequest, buildReadCommand, buildStreamHello, UCD2_READ_COMMAND, UCD2_RESPONSE_COMMAND, UCD2_TYPE, Ucd2Decoder } from '../src/ucd2.mjs';
import { planCameraShot } from '../camera-planner.mjs';

const [, , scenarioPath, seconds = '26'] = process.argv;
const windowMs = Number(seconds) * 1000;
if (!Number.isFinite(windowMs) || windowMs < 5000 || windowMs > 120000) throw new Error('Sample duration must be 5 to 120 seconds.');
const socket = net.createConnection({ host: '192.168.42.1', port: 6666 });
const decoder = new Ucd2Decoder();
let nextRequest = 100, sequence = 0x24, streamStarted = false, closed = false, errorName;
let bytes = 0, frames = 0, lastFrame, gaps = [], sampleJPEG;
let invalidVideo = 0;
const media = [];
const acknowledgements = new Map();
const request = (packet, timeout = 1800) => new Promise((resolve) => {
  if (closed || socket.destroyed) { resolve(null); return; }
  const requestId = nextRequest++;
  const sent = performance.now();
  const timer = setTimeout(() => { acknowledgements.delete(requestId); resolve(null); }, timeout);
  acknowledgements.set(requestId, (frame) => {
    clearTimeout(timer);
    acknowledgements.delete(requestId);
    resolve(frame?.command === UCD2_RESPONSE_COMMAND && frame.checksumValid ? Math.round(performance.now() - sent) : null);
  });
  socket.write(packet({ sequence: sequence++, requestId }));
});
const captureStatus = () => request((packet) => buildReadCommand({ ...packet, command: UCD2_READ_COMMAND.getCurrentCaptureStatus }));
socket.on('error', (error) => { errorName = error.code });
socket.on('close', () => {
  closed = true;
  for (const complete of acknowledgements.values()) complete(null);
});
socket.on('data', (chunk) => {
  for (const frame of decoder.push(chunk)) {
    if (frame.requestId !== undefined) acknowledgements.get(frame.requestId)?.(frame);
    if (frame.type !== UCD2_TYPE.media || frame.content.length <= 9 || frame.content[0] !== 0x20) continue;
    if (!frame.checksumValid) { invalidVideo++; continue; }
    const now = performance.now();
    if (lastFrame !== undefined) gaps.push(now - lastFrame);
    lastFrame = now;
    const video = frame.content.subarray(9);
    bytes += video.length;
    frames++;
    if (scenarioPath && frames <= 80) media.push(video);
  }
});
const percentile = (values, p) => {
  const sorted = values.filter(Number.isFinite).sort((a, b) => a - b);
  return sorted.length ? Math.round(sorted[Math.ceil(sorted.length * p) - 1]) : null;
};
async function sample(ms) {
  bytes = 0; frames = 0; lastFrame = undefined; gaps = []; invalidVideo = 0;
  const begin = performance.now();
  const replies = [];
  while (!closed && performance.now() - begin < ms) {
    const tick = performance.now();
    replies.push(await captureStatus());
    await delay(Math.max(0, 1000 - (performance.now() - tick)));
  }
  const seconds = (performance.now() - begin) / 1000;
  return { seconds: Number(seconds.toFixed(1)), frames, averageMbps: Number((bytes * 8e-6 / seconds).toFixed(2)),
    framesPerSecond: Number((frames / seconds).toFixed(1)), frameGapP95ms: percentile(gaps, 0.95), maxFrameGapMs: percentile(gaps, 1),
    badVideoPackets: invalidVideo, replies: replies.length, lostReplies: replies.filter((x) => x === null).length,
    replyP50ms: percentile(replies, 0.5), replyP95ms: percentile(replies, 0.95), disconnected: closed, error: errorName };
}

try {
  await once(socket, 'connect', { signal: AbortSignal.timeout(4000) });
  socket.setNoDelay(true);
  socket.write(buildStreamHello(sequence++));
  await delay(250);
  console.log(JSON.stringify({ withoutRequestedPreview: await sample(7000) }));
  if (closed) throw new Error('Camera closed the TCP session before the video test.');
  streamStarted = true;
  const startReplyMs = await request((packet) => buildPreviewRequest({ ...packet, open: true }), 4000);
  const withPreview = await sample(windowMs);
  console.log(JSON.stringify({ startReplyMs, withPreview }));
  if (media.length > 0 && withPreview.frames > 0) {
    const clip = Buffer.concat(media);
    for (const codec of ['hevc', 'h264']) {
      const decode = spawnSync('ffmpeg', ['-hide_banner', '-v', 'error', '-f', codec, '-i', 'pipe:0', '-frames:v', '1',
        '-vf', 'scale=720:-2', '-f', 'image2pipe', '-vcodec', 'mjpeg', 'pipe:1'], { input: clip, maxBuffer: 300000, timeout: 4500, windowsHide: true });
      if (decode.stdout?.[0] === 255 && decode.stdout?.[1] === 216) { sampleJPEG = decode.stdout; break; }
    }
  }
} catch (error) {
  console.error(errorName ?? error.message);
  process.exitCode = 1;
} finally {
  if (streamStarted && !closed) await request((packet) => buildPreviewRequest({ ...packet, open: false }), 2000);
  socket.destroy();
}
if (sampleJPEG && scenarioPath) {
  const scenario = JSON.parse(await readFile(scenarioPath, 'utf8'));
  const start = performance.now();
  const plan = await planCameraShot({ ...scenario, frame: sampleJPEG });
  console.log(JSON.stringify({ frameBytes: sampleJPEG.length, milliseconds: Math.round(performance.now() - start), plan }));
} else if (scenarioPath) {
  console.log(JSON.stringify({ plan: null, reason: 'No independently decodable live frame was received.' }));
}
