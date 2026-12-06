import { LunaUcd2Adapter } from "../src/luna-adapter.mjs";

function option(name, fallback) {
  const index = process.argv.indexOf(`--${name}`);
  return index >= 0 && process.argv[index + 1] ? process.argv[index + 1] : fallback;
}

const execute = process.argv.includes("--execute");
const host = option("host", "192.168.42.1");
const port = Number(option("port", "6666"));
const direction = option("direction", "up").toLowerCase();
const directionsOption = option("directions", "");
const value = Number(option("value", "10"));
const durationMs = Number(option("duration", "200"));
const pauseMs = Number(option("pause", "800"));

const directionAxes = {
  up: { pan: 0, tilt: 1 },
  down: { pan: 0, tilt: -1 },
  right: { pan: 1, tilt: 0 },
  left: { pan: -1, tilt: 0 },
};
const directions = directionsOption
  ? directionsOption.split(",").map((item) => item.trim().toLowerCase()).filter(Boolean)
  : [direction];

if (directions.length < 1 || directions.length > 4 || directions.some((item) => !directionAxes[item])) {
  throw new Error("directions must contain 1 to 4 values from up, down, left, right");
}
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("invalid port");
if (!Number.isInteger(value) || value < 1 || value > 20) {
  throw new Error("value must be an integer from 1 to 20");
}
if (!Number.isInteger(durationMs) || durationMs < 100 || durationMs > 500) {
  throw new Error("duration must be an integer from 100 to 500 ms");
}
if (!Number.isInteger(pauseMs) || pauseMs < 500 || pauseMs > 3000) {
  throw new Error("pause must be an integer from 500 to 3000 ms");
}

console.log("Luna bounded gimbal protocol probe");
console.log(`Target: ${host}:${port}`);
console.log(`Motion sequence: ${directions.join(" -> ")}`);
console.log(`Per motion: command ${value}/20, ${durationMs} ms maximum; pause ${pauseMs} ms`);
console.log("Stop frame: always sent after the bounded interval and again on close");

if (!execute) {
  console.log("Verdict: dry_run_only (add --execute to move the gimbal)");
  process.exit(0);
}

const adapter = new LunaUcd2Adapter({ host, port, maxCommand: value, updateHz: 25 });
const startedAt = performance.now();
let verdict = "not_started";

try {
  await adapter.connect();
  for (let index = 0; index < directions.length; index += 1) {
    const currentDirection = directions[index];
    const axes = directionAxes[currentDirection];
    console.log(`Sending: ${currentDirection}`);
    const deadline = performance.now() + durationMs;
    while (performance.now() < deadline) {
      const tickStartedAt = performance.now();
      await adapter.setVelocity(axes.pan, axes.tilt);
      const remaining = Math.max(0, 40 - (performance.now() - tickStartedAt));
      await new Promise((resolve) => setTimeout(resolve, remaining));
    }
    await adapter.setVelocity(0, 0);
    if (index + 1 < directions.length) {
      await new Promise((resolve) => setTimeout(resolve, pauseMs));
    }
  }
  verdict = "gimbal_sequence_acknowledged_and_stopped";
} catch (error) {
  verdict = `failed: ${error.message}`;
  process.exitCode = 1;
} finally {
  await adapter.close();
}

const status = adapter.status();
console.log(`Verdict: ${verdict}`);
console.log(`Elapsed: ${Math.round(performance.now() - startedAt)} ms`);
console.log(`Acknowledged command frames: ${status.acknowledgedCommands}`);
console.log(`PTZ limit stops: ${status.limitStops}`);
