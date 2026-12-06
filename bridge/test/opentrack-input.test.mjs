import test from "node:test";
import assert from "node:assert/strict";
import {
  decodeOpenTrackPacket,
  OpenTrackPoseCalibrator,
  OPENTRACK_PACKET_BYTES,
} from "../src/opentrack-input.mjs";

function packetOf(values) {
  const packet = Buffer.alloc(OPENTRACK_PACKET_BYTES);
  values.forEach((value, index) => packet.writeDoubleLE(value, index * 8));
  return packet;
}

test("decodes OpenTrack's XYZ yaw pitch roll double layout", () => {
  assert.deepEqual(
    decodeOpenTrackPacket(packetOf([1, 2, 3, 14.5, -8.25, 2.5])),
    { x: 1, y: 2, z: 3, yawDeg: 14.5, pitchDeg: -8.25, rollDeg: 2.5 },
  );
});

test("rejects malformed and non-finite packets", () => {
  assert.throws(() => decodeOpenTrackPacket(Buffer.alloc(47)), /exactly 48 bytes/);
  assert.throws(() => decodeOpenTrackPacket(packetOf([0, 0, 0, Number.NaN, 0, 0])), /non-finite/);
});

test("auto-centers, scales, inverts, wraps and recenters poses", () => {
  const calibrator = new OpenTrackPoseCalibrator({
    yawScale: 2,
    pitchScale: 0.5,
    invertPitch: true,
  });
  const centered = calibrator.accept({ yawDeg: 179, pitchDeg: 10, rollDeg: 3 }, 1000);
  assert.equal(centered.yawDeg, 0);
  assert.equal(centered.pitchDeg, 0);

  const moved = calibrator.accept({ yawDeg: -179, pitchDeg: 14, rollDeg: 5 }, 1020);
  assert.equal(moved.yawDeg, 4);
  assert.equal(moved.pitchDeg, -2);
  assert.equal(moved.rollDeg, 2);

  calibrator.recenter();
  const recentered = calibrator.accept({ yawDeg: -179, pitchDeg: 14, rollDeg: 5 }, 1040);
  assert.equal(recentered.yawDeg, 0);
  assert.equal(recentered.pitchDeg, 0);
  assert.equal(recentered.rollDeg, 0);
});
