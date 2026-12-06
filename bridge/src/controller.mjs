import {
  applyDeadband,
  clamp,
  shortestAngleError,
  SlewLimiter,
} from "./filters.mjs";

const DEFAULTS = Object.freeze({
  panLimitDeg: 120,
  tiltDownLimitDeg: -55,
  tiltUpLimitDeg: 50,
  deadbandDeg: 1.25,
  proportionalGain: 0.055,
  derivativeGain: 0.004,
  maxPanRateDegPerSec: 120,
  maxTiltRateDegPerSec: 90,
  maxCommandChangePerSec: 5,
  staleAfterMs: 300,
});

export class GimbalController {
  constructor(configuration = {}) {
    this.configuration = { ...DEFAULTS, ...configuration };
    this.panLimiter = new SlewLimiter();
    this.tiltLimiter = new SlewLimiter();
    this.reset();
  }

  reset() {
    this.estimatedYawDeg = 0;
    this.estimatedPitchDeg = 0;
    this.lastYawError = 0;
    this.lastPitchError = 0;
    this.panLimiter.reset();
    this.tiltLimiter.reset();
  }

  stop() {
    this.panLimiter.reset();
    this.tiltLimiter.reset();
    return { pan: 0, tilt: 0, reason: "stopped" };
  }

  update({ nowMs, dtSeconds, pose, feedback }) {
    const config = this.configuration;
    const dt = clamp(dtSeconds, 1 / 240, 0.1);

    if (feedback) {
      this.estimatedYawDeg = feedback.yawDeg;
      this.estimatedPitchDeg = feedback.pitchDeg;
    }

    if (!pose || nowMs - pose.receivedAtMs > config.staleAfterMs) {
      const pan = this.panLimiter.update(0, config.maxCommandChangePerSec * dt);
      const tilt = this.tiltLimiter.update(0, config.maxCommandChangePerSec * dt);
      return { pan, tilt, reason: "stale" };
    }

    const targetYaw = clamp(pose.yawDeg, -config.panLimitDeg, config.panLimitDeg);
    const targetPitch = clamp(
      pose.pitchDeg,
      config.tiltDownLimitDeg,
      config.tiltUpLimitDeg,
    );
    const yawError = applyDeadband(
      shortestAngleError(targetYaw, this.estimatedYawDeg),
      config.deadbandDeg,
    );
    const pitchError = applyDeadband(
      targetPitch - this.estimatedPitchDeg,
      config.deadbandDeg,
    );

    const yawDerivative = (yawError - this.lastYawError) / dt;
    const pitchDerivative = (pitchError - this.lastPitchError) / dt;
    this.lastYawError = yawError;
    this.lastPitchError = pitchError;

    const requestedPan = clamp(
      config.proportionalGain * yawError + config.derivativeGain * yawDerivative,
      -1,
      1,
    );
    const requestedTilt = clamp(
      config.proportionalGain * pitchError + config.derivativeGain * pitchDerivative,
      -1,
      1,
    );
    const maxDelta = config.maxCommandChangePerSec * dt;
    const pan = this.panLimiter.update(requestedPan, maxDelta);
    const tilt = this.tiltLimiter.update(requestedTilt, maxDelta);

    // Until Luna attitude notifications are decoded, this command integration is
    // the best local estimate. A real adapter can replace it with feedback.
    if (!feedback) {
      this.estimatedYawDeg += pan * config.maxPanRateDegPerSec * dt;
      this.estimatedPitchDeg = clamp(
        this.estimatedPitchDeg + tilt * config.maxTiltRateDegPerSec * dt,
        config.tiltDownLimitDeg,
        config.tiltUpLimitDeg,
      );
    }

    return { pan, tilt, reason: "tracking", targetYaw, targetPitch };
  }
}

export { DEFAULTS as DEFAULT_CONTROLLER_CONFIGURATION };
