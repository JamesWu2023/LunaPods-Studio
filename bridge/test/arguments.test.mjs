import test from "node:test";
import assert from "node:assert/strict";
import { parseArguments } from "../src/arguments.mjs";

test("parses bridge options", () => {
  const options = parseArguments([
    "--pose-port", "5000",
    "--adapter", "luna-ucd2",
    "--luna-host", "192.168.42.1",
    "--luna-update-hz", "25",
    "--smoothtrack-port", "4242",
    "--smoothtrack-yaw-scale", "1.5",
    "--smoothtrack-invert-pitch",
  ]);
  assert.equal(options.posePort, 5000);
  assert.equal(options.adapter, "luna-ucd2");
  assert.equal(options.lunaHost, "192.168.42.1");
  assert.equal(options.lunaUpdateHz, 25);
  assert.equal(options.smoothTrackPort, 4242);
  assert.equal(options.smoothTrackYawScale, 1.5);
  assert.equal(options.smoothTrackInvertPitch, true);
});

test("rejects invalid ports and unknown flags", () => {
  assert.throws(() => parseArguments(["--pose-port", "70000"]), /posePort/);
  assert.throws(() => parseArguments(["--mystery"]), /unknown argument/);
  assert.throws(() => parseArguments(["--luna-max-command", "21"]), /lunaMaxCommand/);
  assert.throws(() => parseArguments(["--smoothtrack-port", "-1"]), /smoothTrackPort/);
  assert.throws(() => parseArguments(["--smoothtrack-yaw-scale", "8"]), /smoothTrackYawScale/);
});

test("accepts generic OpenTrack option aliases", () => {
  const options = parseArguments([
    "--opentrack-port", "4242",
    "--opentrack-yaw-scale", "1.4",
    "--opentrack-pitch-scale", "1.2",
    "--opentrack-invert-yaw",
    "--opentrack-invert-pitch",
  ]);
  assert.equal(options.smoothTrackPort, 4242);
  assert.equal(options.smoothTrackYawScale, 1.4);
  assert.equal(options.smoothTrackPitchScale, 1.2);
  assert.equal(options.smoothTrackInvertYaw, true);
  assert.equal(options.smoothTrackInvertPitch, true);
});
