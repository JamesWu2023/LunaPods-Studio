import dgram from "node:dgram";
import { shortestAngleError } from "./filters.mjs";

export const OPENTRACK_PACKET_BYTES = 6 * 8;

export function decodeOpenTrackPacket(packet) {
  if (!Buffer.isBuffer(packet) || packet.length !== OPENTRACK_PACKET_BYTES) {
    throw new Error(`OpenTrack UDP packet must be exactly ${OPENTRACK_PACKET_BYTES} bytes`);
  }

  const values = Array.from({ length: 6 }, (_, index) => packet.readDoubleLE(index * 8));
  if (!values.every(Number.isFinite)) {
    throw new Error("OpenTrack UDP packet contains a non-finite value");
  }

  const [x, y, z, yawDeg, pitchDeg, rollDeg] = values;
  return { x, y, z, yawDeg, pitchDeg, rollDeg };
}

export class OpenTrackPoseCalibrator {
  constructor({ yawScale = 1, pitchScale = 1, invertYaw = false, invertPitch = false } = {}) {
    this.yawScale = yawScale;
    this.pitchScale = pitchScale;
    this.invertYaw = invertYaw;
    this.invertPitch = invertPitch;
    this.sequence = 0;
    this.baseline = null;
    this.lastRawPose = null;
  }

  accept(rawPose, receivedAtMs = Date.now()) {
    this.lastRawPose = rawPose;
    if (!this.baseline) this.baseline = this.#rotationOf(rawPose);

    const yawSign = this.invertYaw ? -1 : 1;
    const pitchSign = this.invertPitch ? -1 : 1;
    const yawDeg = shortestAngleError(rawPose.yawDeg, this.baseline.yawDeg) * this.yawScale * yawSign;
    const pitchDeg = shortestAngleError(rawPose.pitchDeg, this.baseline.pitchDeg) * this.pitchScale * pitchSign;
    return {
      v: 1,
      type: "pose",
      seq: this.sequence++,
      sentAtMs: receivedAtMs,
      receivedAtMs,
      yawDeg: yawDeg || 0,
      pitchDeg: pitchDeg || 0,
      rollDeg: shortestAngleError(rawPose.rollDeg, this.baseline.rollDeg) || 0,
    };
  }

  recenter() {
    this.baseline = this.lastRawPose ? this.#rotationOf(this.lastRawPose) : null;
  }

  #rotationOf(pose) {
    return { yawDeg: pose.yawDeg, pitchDeg: pose.pitchDeg, rollDeg: pose.rollDeg };
  }
}

export class OpenTrackUdpInput {
  constructor({
    host = "0.0.0.0",
    port = 4242,
    yawScale = 1,
    pitchScale = 1,
    invertYaw = false,
    invertPitch = false,
    onPose = () => {},
    onClient = () => {},
    onInvalid = () => {},
    onError = () => {},
  } = {}) {
    this.host = host;
    this.port = port;
    this.onPose = onPose;
    this.onClient = onClient;
    this.onInvalid = onInvalid;
    this.onError = onError;
    this.calibrator = new OpenTrackPoseCalibrator({
      yawScale,
      pitchScale,
      invertYaw,
      invertPitch,
    });
    this.socket = dgram.createSocket("udp4");
    this.socket.on("message", (packet, remote) => this.#handlePacket(packet, remote));
  }

  start() {
    return new Promise((resolve, reject) => {
      const onStartupError = (error) => {
        this.socket.off("listening", onListening);
        reject(error);
      };
      const onListening = () => {
        this.socket.off("error", onStartupError);
        this.socket.on("error", this.onError);
        resolve();
      };
      this.socket.once("error", onStartupError);
      this.socket.once("listening", onListening);
      this.socket.bind(this.port, this.host);
    });
  }

  recenter() {
    this.calibrator.recenter();
  }

  close() {
    return new Promise((resolve) => this.socket.close(resolve));
  }

  #handlePacket(packet, remote) {
    try {
      const rawPose = decodeOpenTrackPacket(packet);
      const receivedAtMs = Date.now();
      this.onClient(`OpenTrack UDP · ${remote.address}:${remote.port}`);
      this.onPose(this.calibrator.accept(rawPose, receivedAtMs));
    } catch (error) {
      this.onInvalid(error);
    }
  }
}
