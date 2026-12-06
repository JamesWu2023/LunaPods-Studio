import test from "node:test";
import assert from "node:assert/strict";
import {
  applyDeadband,
  normalizeDegrees,
  OneEuroFilter,
  shortestAngleError,
  SlewLimiter,
} from "../src/filters.mjs";

test("normalizes and compares wrapped angles", () => {
  assert.equal(normalizeDegrees(190), -170);
  assert.equal(normalizeDegrees(-190), 170);
  assert.equal(shortestAngleError(-175, 175), 10);
});

test("deadband removes center noise without a discontinuous jump", () => {
  assert.equal(applyDeadband(0.9, 1), 0);
  assert.equal(applyDeadband(4, 1), 3);
  assert.equal(applyDeadband(-4, 1), -3);
});

test("slew limiter caps output acceleration", () => {
  const limiter = new SlewLimiter();
  assert.equal(limiter.update(1, 0.2), 0.2);
  assert.equal(limiter.update(1, 0.2), 0.4);
  assert.ok(Math.abs(limiter.update(-1, 0.1) - 0.3) < 1e-9);
});

test("one euro filter converges while smoothing a step", () => {
  const filter = new OneEuroFilter({ minCutoff: 1, beta: 0 });
  filter.reset(0);
  const first = filter.update(90, 0.02);
  assert.ok(first > 0 && first < 90);
  let value = first;
  for (let index = 0; index < 200; index += 1) value = filter.update(90, 0.02);
  assert.ok(value > 89.9);
});
