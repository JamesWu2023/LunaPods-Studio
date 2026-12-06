import test from "node:test";
import assert from "node:assert/strict";
import { GimbalController } from "../src/controller.mjs";

test("moves toward a fresh head pose and respects command bounds", () => {
  const controller = new GimbalController({ derivativeGain: 0 });
  const pose = { yawDeg: 45, pitchDeg: -20, receivedAtMs: 1000 };
  for (let index = 0; index < 100; index += 1) {
    const result = controller.update({
      nowMs: 1000 + index * 20,
      dtSeconds: 0.02,
      pose: { ...pose, receivedAtMs: 1000 + index * 20 },
      feedback: null,
    });
    assert.ok(result.pan >= -1 && result.pan <= 1);
    assert.ok(result.tilt >= -1 && result.tilt <= 1);
  }
  assert.ok(controller.estimatedYawDeg > 35);
  assert.ok(controller.estimatedPitchDeg < -12);
});

test("ramps to zero when pose becomes stale", () => {
  const controller = new GimbalController({ derivativeGain: 0, staleAfterMs: 100 });
  controller.update({
    nowMs: 1000,
    dtSeconds: 0.02,
    pose: { yawDeg: 50, pitchDeg: 0, receivedAtMs: 1000 },
    feedback: null,
  });
  let result;
  for (let index = 0; index < 20; index += 1) {
    result = controller.update({
      nowMs: 1200 + index * 20,
      dtSeconds: 0.02,
      pose: { yawDeg: 50, pitchDeg: 0, receivedAtMs: 1000 },
      feedback: null,
    });
  }
  assert.equal(result.reason, "stale");
  assert.equal(result.pan, 0);
  assert.equal(result.tilt, 0);
});

test("uses adapter feedback when available", () => {
  const controller = new GimbalController({ derivativeGain: 0 });
  const result = controller.update({
    nowMs: 1000,
    dtSeconds: 0.02,
    pose: { yawDeg: 30, pitchDeg: 10, receivedAtMs: 1000 },
    feedback: { yawDeg: 30, pitchDeg: 10 },
  });
  assert.equal(result.pan, 0);
  assert.equal(result.tilt, 0);
});
