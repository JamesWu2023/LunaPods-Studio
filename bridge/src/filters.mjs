export function clamp(value, minimum, maximum) {
  return Math.min(maximum, Math.max(minimum, value));
}

export function normalizeDegrees(value) {
  let result = value % 360;
  if (result > 180) result -= 360;
  if (result <= -180) result += 360;
  return result;
}

export function shortestAngleError(target, current) {
  return normalizeDegrees(target - current);
}

export function applyDeadband(value, deadband) {
  const magnitude = Math.abs(value);
  if (magnitude <= deadband) return 0;
  return Math.sign(value) * (magnitude - deadband);
}

export class SlewLimiter {
  #value = 0;

  reset(value = 0) {
    this.#value = value;
  }

  update(target, maxChange) {
    const delta = clamp(target - this.#value, -maxChange, maxChange);
    this.#value += delta;
    return this.#value;
  }
}

export class OneEuroFilter {
  #initialized = false;
  #value = 0;
  #derivative = 0;

  constructor({ minCutoff = 1.2, beta = 0.025, derivativeCutoff = 1.0 } = {}) {
    this.minCutoff = minCutoff;
    this.beta = beta;
    this.derivativeCutoff = derivativeCutoff;
  }

  reset(value = 0) {
    this.#initialized = true;
    this.#value = value;
    this.#derivative = 0;
  }

  update(value, dtSeconds) {
    const dt = clamp(dtSeconds, 1 / 240, 0.25);
    if (!this.#initialized) {
      this.reset(value);
      return value;
    }

    const rawDerivative = (value - this.#value) / dt;
    const derivativeAlpha = this.#alpha(this.derivativeCutoff, dt);
    this.#derivative += derivativeAlpha * (rawDerivative - this.#derivative);

    const cutoff = this.minCutoff + this.beta * Math.abs(this.#derivative);
    const alpha = this.#alpha(cutoff, dt);
    this.#value += alpha * (value - this.#value);
    return this.#value;
  }

  #alpha(cutoff, dt) {
    const tau = 1 / (2 * Math.PI * cutoff);
    return 1 / (1 + tau / dt);
  }
}
