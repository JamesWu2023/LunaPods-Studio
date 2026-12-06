import dgram from "node:dgram";
import { LunaUcd2Adapter } from "./luna-adapter.mjs";

export class SimulatorAdapter {
  constructor({ maxPanRateDegPerSec = 120, maxTiltRateDegPerSec = 90 } = {}) {
    this.name = "simulator";
    this.maxPanRateDegPerSec = maxPanRateDegPerSec;
    this.maxTiltRateDegPerSec = maxTiltRateDegPerSec;
    this.state = { yawDeg: 0, pitchDeg: 0, pan: 0, tilt: 0 };
  }

  async connect() {}

  async setVelocity(pan, tilt, dtSeconds) {
    this.state.pan = pan;
    this.state.tilt = tilt;
    this.state.yawDeg = Math.max(
      -120,
      Math.min(120, this.state.yawDeg + pan * this.maxPanRateDegPerSec * dtSeconds),
    );
    this.state.pitchDeg = Math.max(
      -55,
      Math.min(50, this.state.pitchDeg + tilt * this.maxTiltRateDegPerSec * dtSeconds),
    );
  }

  async recenter() {
    this.state = { yawDeg: 0, pitchDeg: 0, pan: 0, tilt: 0 };
  }

  feedback() {
    return { yawDeg: this.state.yawDeg, pitchDeg: this.state.pitchDeg };
  }

  async close() {}
}

export class ExternalUdpAdapter {
  constructor({ host = "127.0.0.1", port = 43154 } = {}) {
    this.name = `external-udp://${host}:${port}`;
    this.host = host;
    this.port = port;
    this.socket = dgram.createSocket("udp4");
    this.sequence = 0;
  }

  async connect() {}

  async #send(message) {
    const payload = Buffer.from(JSON.stringify({ v: 1, ...message }), "utf8");
    await new Promise((resolve, reject) => {
      this.socket.send(payload, this.port, this.host, (error) =>
        error ? reject(error) : resolve(),
      );
    });
  }

  async setVelocity(pan, tilt) {
    await this.#send({
      type: "gimbal-velocity",
      seq: this.sequence++,
      sentAtMs: Date.now(),
      pan,
      tilt,
    });
  }

  async recenter() {
    await this.#send({ type: "recenter", sentAtMs: Date.now() });
  }

  feedback() {
    return null;
  }

  async close() {
    this.socket.close();
  }
}

export async function loadAdapter(options) {
  if (options.adapterModule) {
    const { pathToFileURL } = await import("node:url");
    const module = await import(pathToFileURL(options.adapterModule).href);
    if (typeof module.createAdapter !== "function") {
      throw new Error("adapter module must export createAdapter(options)");
    }
    return module.createAdapter(options);
  }

  if (options.adapter === "external-udp") {
    return new ExternalUdpAdapter({
      host: options.externalHost,
      port: options.externalPort,
    });
  }
  if (options.adapter === "luna-ucd2") {
    return new LunaUcd2Adapter({
      host: options.lunaHost,
      port: options.lunaPort,
      maxCommand: options.lunaMaxCommand,
      updateHz: options.lunaUpdateHz,
    });
  }
  if (options.adapter !== "simulator") {
    throw new Error(`unknown adapter: ${options.adapter}`);
  }
  return new SimulatorAdapter();
}
