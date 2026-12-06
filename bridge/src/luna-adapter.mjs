import net from "node:net";
import {
  buildGimbalCommand,
  buildReadCommand,
  buildStreamHello,
  decodePtzLimitState,
  encodeGimbalRecenterBody,
  encodeGimbalVelocityBody,
  quantizeGimbalAxes,
  UCD2_NOTIFICATION,
  UCD2_READ_COMMAND,
  UCD2_RESPONSE_COMMAND,
  Ucd2Decoder,
} from "./ucd2.mjs";

const delay = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

function successfulResponse(frame) {
  return frame?.command === UCD2_RESPONSE_COMMAND && frame.checksumValid;
}

export class LunaUcd2Session {
  constructor({
    host = "192.168.42.1",
    port = 6666,
    requestTimeoutMs = 750,
    connectTimeoutMs = 3000,
  } = {}) {
    this.host = host;
    this.port = port;
    this.requestTimeoutMs = requestTimeoutMs;
    this.connectTimeoutMs = connectTimeoutMs;
    this.socket = null;
    this.decoder = new Ucd2Decoder();
    this.pending = new Map();
    this.sequence = 0x24;
    this.requestId = 100;
    this.keepalive = null;
    this.connected = false;
    this.onUnsolicited = null;
  }

  nextSequence() {
    const value = this.sequence & 0xff;
    this.sequence = (this.sequence + 1) & 0xff;
    return value;
  }

  async connect() {
    if (this.connected) return;
    await new Promise((resolve, reject) => {
      const socket = net.createConnection({ host: this.host, port: this.port });
      const connectTimer = setTimeout(() => {
        socket.destroy();
        reject(new Error(`Luna connect timeout after ${this.connectTimeoutMs} ms`));
      }, this.connectTimeoutMs);
      this.socket = socket;
      socket.setNoDelay(true);
      socket.once("connect", () => {
        clearTimeout(connectTimer);
        this.connected = true;
        socket.write(buildStreamHello(this.nextSequence()));
        this.keepalive = setInterval(() => {
          if (this.connected) socket.write(buildStreamHello(this.nextSequence()));
        }, 3000);
        resolve();
      });
      socket.once("error", (error) => {
        clearTimeout(connectTimer);
        reject(error);
      });
      socket.on("data", (chunk) => this.handleData(chunk));
      socket.on("close", () => this.handleClose());
    });
  }

  handleData(chunk) {
    for (const frame of this.decoder.push(chunk)) {
      const pending = this.pending.get(frame.requestId);
      if (pending) {
        clearTimeout(pending.timer);
        this.pending.delete(frame.requestId);
        pending.resolve(frame);
      } else {
        this.onUnsolicited?.(frame);
      }
    }
  }

  handleClose() {
    this.connected = false;
    clearInterval(this.keepalive);
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(new Error("Luna control socket closed"));
    }
    this.pending.clear();
  }

  request(buildFrame) {
    if (!this.connected || !this.socket) throw new Error("Luna session is not connected");
    const requestId = this.requestId++ & 0xffff;
    const frame = buildFrame({ sequence: this.nextSequence(), requestId });
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(requestId);
        reject(new Error(`Luna request ${requestId} timed out`));
      }, this.requestTimeoutMs);
      this.pending.set(requestId, { resolve, reject, timer });
      this.socket.write(frame, (error) => {
        if (!error) return;
        clearTimeout(timer);
        this.pending.delete(requestId);
        reject(error);
      });
    });
  }

  sendRead(command, body = Buffer.alloc(0)) {
    return this.request(({ sequence, requestId }) =>
      buildReadCommand({ sequence, command, requestId, body }),
    );
  }

  sendGimbal(body) {
    return this.request(({ sequence, requestId }) =>
      buildGimbalCommand({ sequence, requestId, body }),
    );
  }

  close() {
    clearInterval(this.keepalive);
    this.connected = false;
    this.socket?.destroy();
    this.socket = null;
    this.handleClose();
  }
}

export class LunaUcd2Adapter {
  constructor({
    host = "192.168.42.1",
    port = 6666,
    maxCommand = 20,
    updateHz = 25,
    requestTimeoutMs = 750,
    sessionFactory = (options) => new LunaUcd2Session(options),
  } = {}) {
    if (!Number.isInteger(maxCommand) || maxCommand < 1 || maxCommand > 20) {
      throw new Error("Luna maxCommand must be an integer from 1 to 20");
    }
    if (!Number.isFinite(updateHz) || updateHz < 5 || updateHz > 30) {
      throw new Error("Luna updateHz must be from 5 to 30");
    }

    this.name = `luna-ucd2://${host}:${port}`;
    this.host = host;
    this.port = port;
    this.maxCommand = maxCommand;
    this.minimumIntervalMs = 1000 / updateHz;
    this.session = sessionFactory({ host, port, requestTimeoutMs });
    this.session.onUnsolicited = (frame) => this.handleUnsolicited(frame);
    this.connected = false;
    this.lastSentAtMs = 0;
    this.lastAxes = { horizontal: 0, vertical: 0 };
    this.blockedSign = { horizontal: 0, vertical: 0 };
    this.limits = { panLimitActive: false, tiltLimitActive: false };
    this.recenterUntilMs = 0;
    this.acknowledgedCommands = 0;
    this.limitStops = 0;
    this.emergencyStop = null;
  }

  async connect() {
    await this.session.connect();
    await delay(200);
    const response = await this.session.sendRead(UCD2_READ_COMMAND.getCurrentCaptureStatus);
    if (!successfulResponse(response)) throw new Error("Luna UCD2 handshake validation failed");
    this.connected = true;
  }

  async sendBody(body) {
    const response = await this.session.sendGimbal(body);
    if (!successfulResponse(response)) throw new Error("Luna rejected the gimbal command");
    this.acknowledgedCommands += 1;
    this.lastSentAtMs = performance.now();
  }

  async bestEffortStop() {
    if (!this.connected) return;
    try {
      await this.sendBody(encodeGimbalVelocityBody(0, 0, this.maxCommand));
    } catch {
      // The socket may already be unavailable. Closing it below invalidates the
      // previous velocity command and prevents a reconnect from resuming it.
    }
    this.lastAxes = { horizontal: 0, vertical: 0 };
  }

  handleUnsolicited(frame) {
    if (frame.command !== UCD2_NOTIFICATION.ptzState || !frame.checksumValid) return;
    let state;
    try {
      state = decodePtzLimitState(frame.body ?? Buffer.alloc(0));
    } catch {
      return;
    }

    if (state.panLimitActive && !this.limits.panLimitActive) {
      this.blockedSign.horizontal = Math.sign(this.lastAxes.horizontal);
    }
    if (state.tiltLimitActive && !this.limits.tiltLimitActive) {
      this.blockedSign.vertical = Math.sign(this.lastAxes.vertical);
    }
    if (!state.panLimitActive) this.blockedSign.horizontal = 0;
    if (!state.tiltLimitActive) this.blockedSign.vertical = 0;
    this.limits = {
      panLimitActive: state.panLimitActive,
      tiltLimitActive: state.tiltLimitActive,
    };

    if (state.panLimitActive || state.tiltLimitActive) {
      this.limitStops += 1;
      if (!this.emergencyStop) {
        this.emergencyStop = this.bestEffortStop().finally(() => {
          this.emergencyStop = null;
        });
      }
    }
  }

  async setVelocity(pan, tilt) {
    if (!this.connected) throw new Error("Luna adapter is not connected");
    let axes = quantizeGimbalAxes(pan, tilt, this.maxCommand);

    if (Date.now() < this.recenterUntilMs) {
      axes = { horizontal: 0, vertical: 0 };
    }
    if (
      this.limits.panLimitActive &&
      Math.sign(axes.horizontal) === this.blockedSign.horizontal
    ) {
      axes.horizontal = 0;
    }
    if (
      this.limits.tiltLimitActive &&
      Math.sign(axes.vertical) === this.blockedSign.vertical
    ) {
      axes.vertical = 0;
    }

    const stopped = axes.horizontal === 0 && axes.vertical === 0;
    const wasStopped = this.lastAxes.horizontal === 0 && this.lastAxes.vertical === 0;
    const elapsedMs = performance.now() - this.lastSentAtMs;
    if (stopped && wasStopped) return;
    if (!stopped && elapsedMs < this.minimumIntervalMs) return;

    try {
      await this.sendBody(
        encodeGimbalVelocityBody(
          axes.horizontal / this.maxCommand,
          axes.vertical / this.maxCommand,
          this.maxCommand,
        ),
      );
      this.lastAxes = axes;
    } catch (error) {
      await this.bestEffortStop();
      throw error;
    }
  }

  async recenter() {
    if (!this.connected) throw new Error("Luna adapter is not connected");
    await this.bestEffortStop();
    const response = await this.session.sendGimbal(encodeGimbalRecenterBody());
    if (!successfulResponse(response)) throw new Error("Luna rejected the recenter command");
    this.acknowledgedCommands += 1;
    this.recenterUntilMs = Date.now() + 2000;
  }

  feedback() {
    return null;
  }

  controllerConfiguration() {
    // Community on-device tuning measured roughly 35 deg/s at command 20.
    // Keep the target envelope conservative until absolute-angle telemetry is
    // available and can replace this open-loop estimate.
    return {
      panLimitDeg: 100,
      tiltDownLimitDeg: -50,
      tiltUpLimitDeg: 50,
      maxPanRateDegPerSec: 35,
      maxTiltRateDegPerSec: 35,
    };
  }

  status() {
    return {
      connected: this.connected,
      host: this.host,
      port: this.port,
      commandRange: [-this.maxCommand, this.maxCommand],
      acknowledgedCommands: this.acknowledgedCommands,
      limits: { ...this.limits },
      blockedSign: { ...this.blockedSign },
      limitStops: this.limitStops,
      angleFeedback: false,
    };
  }

  async close() {
    await this.bestEffortStop();
    this.connected = false;
    this.session.close();
  }
}
