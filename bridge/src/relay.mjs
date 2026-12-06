import fs from "node:fs/promises";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { parseArguments } from "./arguments.mjs";
import { GimbalController } from "./controller.mjs";
import { loadAdapter } from "./adapters.mjs";
import { encodeMessage, LineDecoder } from "./protocol.mjs";
import { OpenTrackUdpInput } from "./opentrack-input.mjs";

const options = parseArguments(process.argv.slice(2));
const adapter = await loadAdapter(options);
await adapter.connect();

const controller = new GimbalController(adapter.controllerConfiguration?.() ?? {});
const state = {
  startedAtMs: Date.now(),
  enabled: true,
  adapter: adapter.name,
  client: null,
  latestPose: null,
  lastSequence: -1,
  invalidMessages: 0,
  command: { pan: 0, tilt: 0, reason: "waiting" },
  estimate: { yawDeg: 0, pitchDeg: 0 },
  error: null,
};

let activeSocket = null;
let tcpClient = null;
let openTrackClient = null;
let adapterBusy = false;
let lastTickNs = process.hrtime.bigint();

function snapshot() {
  const nowMs = Date.now();
  return {
    ...state,
    nowMs,
    uptimeSeconds: Math.round((nowMs - state.startedAtMs) / 1000),
    poseAgeMs: state.latestPose ? nowMs - state.latestPose.receivedAtMs : null,
    estimate: {
      yawDeg: controller.estimatedYawDeg,
      pitchDeg: controller.estimatedPitchDeg,
    },
    adapterStatus: adapter.status?.() ?? null,
  };
}

async function recenter() {
  openTrackInput?.recenter();
  controller.reset();
  state.latestPose = state.latestPose
    ? { ...state.latestPose, yawDeg: 0, pitchDeg: 0, rollDeg: 0 }
    : null;
  await adapter.recenter();
}

function refreshClient() {
  state.client = openTrackClient ?? tcpClient;
}

async function emergencyStop() {
  state.enabled = false;
  state.command = controller.stop();
  await adapter.setVelocity(0, 0, 0);
}

const poseServer = net.createServer((socket) => {
  if (activeSocket && activeSocket !== socket) activeSocket.destroy();
  activeSocket = socket;
  socket.setNoDelay(true);
  socket.setKeepAlive(true, 2_000);
  tcpClient = `${socket.remoteAddress}:${socket.remotePort}`;
  refreshClient();
  state.lastSequence = -1;
  const decoder = new LineDecoder();

  socket.write(encodeMessage({ v: 1, type: "ready", adapter: adapter.name }));
  socket.on("data", async (chunk) => {
    try {
      for (const message of decoder.push(chunk)) {
        if (message.type === "hello") {
          tcpClient = `${message.client} · ${socket.remoteAddress}`;
          refreshClient();
        } else if (message.type === "pose") {
          if (message.seq <= state.lastSequence) continue;
          state.lastSequence = message.seq;
          state.latestPose = { ...message, receivedAtMs: Date.now() };
        } else if (message.type === "recenter") {
          await recenter();
        } else if (message.type === "stop") {
          await emergencyStop();
        }
      }
    } catch (error) {
      state.invalidMessages += 1;
      state.error = `input: ${error.message}`;
    }
  });
  socket.on("error", (error) => {
    state.error = `client: ${error.message}`;
  });
  socket.on("close", () => {
    if (activeSocket === socket) {
      activeSocket = null;
      tcpClient = null;
      refreshClient();
    }
  });
});

poseServer.listen(options.posePort, options.host);

const openTrackInput = options.smoothTrackPort > 0
  ? new OpenTrackUdpInput({
      host: options.host,
      port: options.smoothTrackPort,
      yawScale: options.smoothTrackYawScale,
      pitchScale: options.smoothTrackPitchScale,
      invertYaw: options.smoothTrackInvertYaw,
      invertPitch: options.smoothTrackInvertPitch,
      onPose: (pose) => {
        state.latestPose = pose;
      },
      onClient: (client) => {
        openTrackClient = client;
        refreshClient();
      },
      onInvalid: (error) => {
        state.invalidMessages += 1;
        state.error = `OpenTrack input: ${error.message}`;
      },
      onError: (error) => {
        state.error = `OpenTrack UDP: ${error.message}`;
      },
    })
  : null;
await openTrackInput?.start();

const here = path.dirname(fileURLToPath(import.meta.url));
const dashboardHtml = await fs.readFile(path.join(here, "dashboard.html"), "utf8");

const dashboardServer = http.createServer(async (request, response) => {
  response.setHeader("Cache-Control", "no-store");
  if (request.method === "GET" && request.url === "/") {
    response.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
    response.end(dashboardHtml);
    return;
  }
  if (request.method === "GET" && request.url === "/api/state") {
    response.writeHead(200, { "Content-Type": "application/json; charset=utf-8" });
    response.end(JSON.stringify(snapshot()));
    return;
  }
  if (request.method === "POST" && request.url === "/api/recenter") {
    try {
      await recenter();
      response.writeHead(204).end();
    } catch (error) {
      response.writeHead(500).end(error.message);
    }
    return;
  }
  if (request.method === "POST" && request.url === "/api/stop") {
    try {
      await emergencyStop();
      response.writeHead(204).end();
    } catch (error) {
      response.writeHead(500).end(error.message);
    }
    return;
  }
  if (request.method === "POST" && request.url === "/api/start") {
    state.enabled = true;
    state.error = null;
    response.writeHead(204).end();
    return;
  }
  response.writeHead(404).end("Not found");
});

dashboardServer.listen(options.dashboardPort, options.host);

const tick = setInterval(async () => {
  if (adapterBusy) return;
  const nowNs = process.hrtime.bigint();
  const dtSeconds = Math.min(0.1, Number(nowNs - lastTickNs) / 1e9);
  lastTickNs = nowNs;
  const command = state.enabled
    ? controller.update({
        nowMs: Date.now(),
        dtSeconds,
        pose: state.latestPose,
        feedback: adapter.feedback?.() ?? null,
      })
    : controller.stop();
  state.command = command;

  adapterBusy = true;
  try {
    await adapter.setVelocity(command.pan, command.tilt, dtSeconds);
    state.error = null;
  } catch (error) {
    state.error = `adapter: ${error.message}`;
    state.enabled = false;
  } finally {
    adapterBusy = false;
  }
}, 20);

function localAddresses() {
  const addresses = [];
  for (const interfaces of Object.values(os.networkInterfaces())) {
    for (const item of interfaces ?? []) {
      if (item.family === "IPv4" && !item.internal) addresses.push(item.address);
    }
  }
  return addresses;
}

console.log(`LunaPods Bridge 0.5.0`);
console.log(`Adapter: ${adapter.name}`);
console.log(`Pose TCP: ${options.host}:${options.posePort}`);
if (openTrackInput) console.log(`OpenTrack UDP: ${options.host}:${options.smoothTrackPort}`);
console.log(`Dashboard: http://127.0.0.1:${options.dashboardPort}`);
for (const address of localAddresses()) {
  console.log(`iPhone target: ${address}:${options.posePort}`);
  if (openTrackInput) console.log(`OpenTrack target: ${address}:${options.smoothTrackPort}`);
}

async function shutdown() {
  clearInterval(tick);
  activeSocket?.destroy();
  poseServer.close();
  dashboardServer.close();
  try {
    await openTrackInput?.close();
    await adapter.setVelocity(0, 0, 0);
    await adapter.close();
  } finally {
    process.exit(0);
  }
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
