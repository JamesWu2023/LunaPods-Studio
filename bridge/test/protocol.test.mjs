import test from "node:test";
import assert from "node:assert/strict";
import { encodeMessage, LineDecoder, parseMessage } from "../src/protocol.mjs";

const pose = {
  v: 1,
  type: "pose",
  seq: 7,
  sentAtMs: 1234,
  yawDeg: 12.5,
  pitchDeg: -4,
  rollDeg: 1,
};

test("round trips a pose", () => {
  assert.deepEqual(parseMessage(encodeMessage(pose).trim()), pose);
});

test("decodes fragmented newline-delimited messages", () => {
  const decoder = new LineDecoder();
  assert.deepEqual(decoder.push(encodeMessage(pose).slice(0, 20)), []);
  const remainder = encodeMessage(pose).slice(20) + encodeMessage({ v: 1, type: "stop" });
  assert.deepEqual(decoder.push(remainder), [pose, { v: 1, type: "stop" }]);
});

test("rejects malformed and non-finite pose fields", () => {
  assert.throws(() => parseMessage('{"v":2,"type":"stop"}'), /version/);
  assert.throws(
    () => parseMessage('{"v":1,"type":"pose","seq":1,"sentAtMs":0,"yawDeg":"x","pitchDeg":0,"rollDeg":0}'),
    /yawDeg/,
  );
});
