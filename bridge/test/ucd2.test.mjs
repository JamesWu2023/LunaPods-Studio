import test from "node:test";
import assert from "node:assert/strict";
import {
  buildGimbalCommand,
  buildReadCommand,
  buildStreamHello,
  decodeProtobufWire,
  decodePtzLimitState,
  encodeGimbalRecenterBody,
  encodeGimbalVelocityBody,
  UCD2_READ_COMMAND,
  Ucd2Decoder,
} from "../src/ucd2.mjs";

test("builds the fixed Luna stream authorization frame", () => {
  const frame = buildStreamHello(0x24);
  assert.equal(frame.length, 16);
  assert.equal(frame.subarray(0, 4).toString("ascii"), "UCD2");
  assert.equal(frame[6], 5);
  assert.equal(frame[7], 0x24);
  assert.equal(frame.subarray(12).toString("hex"), "f6cc4f09");
});

test("read-only allowlist rejects a mutating command", () => {
  assert.throws(
    () => buildReadCommand({ sequence: 1, command: 7, requestId: 1 }),
    /read-only allowlist/,
  );
});

test("decodes a fragmented FILE frame and validates its checksum", () => {
  const frame = buildReadCommand({
    sequence: 0x25,
    command: UCD2_READ_COMMAND.getCurrentCaptureStatus,
    requestId: 100,
  });
  const decoder = new Ucd2Decoder();
  assert.deepEqual(decoder.push(frame.subarray(0, 7)), []);
  const decoded = decoder.push(frame.subarray(7));
  assert.equal(decoded.length, 1);
  assert.equal(decoded[0].command, UCD2_READ_COMMAND.getCurrentCaptureStatus);
  assert.equal(decoded[0].requestId, 100);
  assert.equal(decoded[0].body.length, 0);
  assert.equal(decoded[0].checksumValid, true);
});

test("marks a corrupted FILE checksum invalid", () => {
  const frame = buildReadCommand({
    sequence: 1,
    command: UCD2_READ_COMMAND.getCurrentCaptureStatus,
    requestId: 2,
  });
  frame[15] ^= 0xff;
  const decoded = new Ucd2Decoder().push(frame);
  assert.equal(decoded[0].checksumValid, false);
});

test("encodes the community-verified Luna gimbal payloads", () => {
  assert.equal(encodeGimbalVelocityBody(0, 1).toString("hex"), "080112020828");
  assert.equal(encodeGimbalVelocityBody(0, -1).toString("hex"), "080112020827");
  assert.equal(encodeGimbalVelocityBody(1, 0).toString("hex"), "080112021028");
  assert.equal(encodeGimbalVelocityBody(-1, 0).toString("hex"), "080112021027");
  assert.equal(encodeGimbalVelocityBody(0, 0).toString("hex"), "08011200");
  assert.equal(encodeGimbalRecenterBody().toString("hex"), "0802");
});

test("wraps gimbal control in command 226", () => {
  const frame = buildGimbalCommand({
    sequence: 0x25,
    requestId: 100,
    body: encodeGimbalVelocityBody(0, 1),
  });
  const decoded = new Ucd2Decoder().push(frame);
  assert.equal(decoded[0].command, 226);
  assert.equal(decoded[0].requestId, 100);
  assert.equal(decoded[0].body.toString("hex"), "080112020828");
  assert.equal(decoded[0].checksumValid, true);
});

test("decodes PTZ axis-limit notifications", () => {
  const body = Buffer.from("080010011800200028003000380040004800", "hex");
  assert.deepEqual(decodeProtobufWire(body).slice(0, 3), [
    { field: 1, wire: 0, value: "0" },
    { field: 2, wire: 0, value: "1" },
    { field: 3, wire: 0, value: "0" },
  ]);
  const state = decodePtzLimitState(body);
  assert.equal(state.tiltLimitActive, true);
  assert.equal(state.panLimitActive, false);
});

test("rejects truncated protobuf fields", () => {
  assert.throws(() => decodeProtobufWire(Buffer.from([0x0a, 0x04, 0x01])), /invalid protobuf/);
});
