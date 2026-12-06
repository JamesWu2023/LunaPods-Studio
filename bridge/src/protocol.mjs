const MAX_LINE_BYTES = 8 * 1024;

function finiteNumber(value, name) {
  if (typeof value !== "number" || !Number.isFinite(value)) {
    throw new Error(`${name} must be a finite number`);
  }
  return value;
}

export function encodeMessage(message) {
  return `${JSON.stringify(message)}\n`;
}

export function parseMessage(line) {
  if (Buffer.byteLength(line, "utf8") > MAX_LINE_BYTES) {
    throw new Error("message exceeds 8 KiB");
  }

  const value = JSON.parse(line);
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("message must be a JSON object");
  }
  if (value.v !== 1) throw new Error("unsupported protocol version");

  switch (value.type) {
    case "hello":
      return {
        v: 1,
        type: "hello",
        client: String(value.client || "unknown").slice(0, 80),
      };
    case "pose":
      return {
        v: 1,
        type: "pose",
        seq: Math.max(0, Math.trunc(finiteNumber(value.seq, "seq"))),
        sentAtMs: finiteNumber(value.sentAtMs, "sentAtMs"),
        yawDeg: finiteNumber(value.yawDeg, "yawDeg"),
        pitchDeg: finiteNumber(value.pitchDeg, "pitchDeg"),
        rollDeg: finiteNumber(value.rollDeg, "rollDeg"),
      };
    case "recenter":
    case "stop":
      return { v: 1, type: value.type };
    default:
      throw new Error(`unknown message type: ${String(value.type)}`);
  }
}

export class LineDecoder {
  #buffer = "";

  push(chunk) {
    this.#buffer += chunk.toString("utf8");
    if (Buffer.byteLength(this.#buffer, "utf8") > MAX_LINE_BYTES * 2) {
      this.#buffer = "";
      throw new Error("receive buffer limit exceeded");
    }

    const lines = this.#buffer.split("\n");
    this.#buffer = lines.pop() ?? "";
    return lines.filter(Boolean).map(parseMessage);
  }
}
