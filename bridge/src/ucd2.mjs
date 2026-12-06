const MAGIC = Buffer.from("UCD2", "ascii");
const VERSION = 0x01;
const FLAGS = 0x0c;

export const UCD2_TYPE = Object.freeze({
  media: 0x01,
  file: 0x04,
  stream: 0x05,
});

export const UCD2_READ_COMMAND = Object.freeze({
  getOptions: 8,
  getPhotographyOptions: 10,
  getCurrentCaptureStatus: 15,
});

export const UCD2_CONTROL_COMMAND = Object.freeze({
  gimbalControl: 226,
});

export const UCD2_RESPONSE_COMMAND = 200;

export const UCD2_NOTIFICATION = Object.freeze({
  ptzState: 8302,
});

const CRC_TABLE = new Uint32Array(256);
for (let index = 0; index < CRC_TABLE.length; index += 1) {
  let current = (index << 24) >>> 0;
  for (let bit = 0; bit < 8; bit += 1) {
    current = current & 0x80000000
      ? (((current << 1) >>> 0) ^ 0x04c11db7) >>> 0
      : (current << 1) >>> 0;
  }
  CRC_TABLE[index] = current;
}

export function lunaChecksum(bytes) {
  let checksum = 0xffffffff;
  for (const byte of bytes) {
    checksum = (checksum ^ byte) >>> 0;
    for (let round = 0; round < 4; round += 1) {
      checksum = (((checksum << 8) >>> 0) ^ CRC_TABLE[checksum >>> 24]) >>> 0;
    }
  }
  return checksum >>> 0;
}

function header(type, sequence) {
  const value = Buffer.alloc(8);
  MAGIC.copy(value, 0);
  value[4] = VERSION;
  value[5] = FLAGS;
  value[6] = type;
  value[7] = sequence & 0xff;
  return value;
}

export function buildStreamHello(sequence) {
  // Luna's stream authorization uses a fixed four-byte trailer observed on
  // the official control channel; it is not recalculated when seq changes.
  return Buffer.concat([
    header(UCD2_TYPE.stream, sequence),
    Buffer.alloc(4),
    Buffer.from([0xf6, 0xcc, 0x4f, 0x09]),
  ]);
}

function buildFileCommand({ sequence, command, requestId, body }) {
  if (!Buffer.isBuffer(body)) throw new Error("body must be a Buffer");

  const envelope = Buffer.alloc(9);
  envelope.writeUInt16LE(command, 0);
  envelope[2] = 0x02;
  envelope.writeUInt16LE(requestId, 3);
  envelope.writeUInt32LE(0x8000, 5);
  const content = Buffer.concat([envelope, body]);
  const length = Buffer.alloc(4);
  length.writeUInt32LE(content.length, 0);
  const withoutChecksum = Buffer.concat([
    header(UCD2_TYPE.file, sequence),
    length,
    content,
  ]);
  const checksum = Buffer.alloc(4);
  checksum.writeUInt32LE(lunaChecksum(withoutChecksum), 0);
  return Buffer.concat([withoutChecksum, checksum]);
}

export function buildReadCommand({ sequence, command, requestId, body = Buffer.alloc(0) }) {
  if (!Object.values(UCD2_READ_COMMAND).includes(command)) {
    throw new Error(`command ${command} is not in the read-only allowlist`);
  }
  return buildFileCommand({ sequence, command, requestId, body });
}

export function buildPreviewRequest({ sequence, requestId, open }) {
  const body = open ? Buffer.from([0x10, 1, 0x20, 0x80, 0xf7, 2, 0x38, 0x2b, 0x50, 0x0e, 0x60, 1]) : Buffer.alloc(0);
  return buildFileCommand({ sequence, requestId, command: open ? 1 : 2, body });
}

export function buildGimbalCommand({ sequence, requestId, body }) {
  return buildFileCommand({
    sequence,
    command: UCD2_CONTROL_COMMAND.gimbalControl,
    requestId,
    body,
  });
}

function encodeVarint(value) {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new Error("varint value must be a non-negative safe integer");
  }
  const result = [];
  let remaining = value;
  do {
    let byte = remaining % 128;
    remaining = Math.floor(remaining / 128);
    if (remaining > 0) byte |= 0x80;
    result.push(byte);
  } while (remaining > 0);
  return Buffer.from(result);
}

function encodeSint32(value) {
  if (!Number.isInteger(value) || value < -0x80000000 || value > 0x7fffffff) {
    throw new Error("sint32 value is out of range");
  }
  const zigzag = value >= 0 ? value * 2 : -value * 2 - 1;
  return encodeVarint(zigzag);
}

export function quantizeGimbalAxes(pan, tilt, maxCommand = 20) {
  if (!Number.isFinite(pan) || !Number.isFinite(tilt)) {
    throw new Error("gimbal axes must be finite numbers");
  }
  if (!Number.isInteger(maxCommand) || maxCommand < 1 || maxCommand > 20) {
    throw new Error("maxCommand must be an integer from 1 to 20");
  }
  const clamp = (value) => Math.max(-1, Math.min(1, value));
  return {
    horizontal: Math.round(clamp(pan) * maxCommand),
    vertical: Math.round(clamp(tilt) * maxCommand),
  };
}

export function encodeGimbalVelocityBody(pan, tilt, maxCommand = 20) {
  const axes = quantizeGimbalAxes(pan, tilt, maxCommand);
  const nested = [];
  if (axes.vertical !== 0) nested.push(Buffer.from([0x08]), encodeSint32(axes.vertical));
  if (axes.horizontal !== 0) nested.push(Buffer.from([0x10]), encodeSint32(axes.horizontal));
  const nestedBody = Buffer.concat(nested);
  return Buffer.concat([
    Buffer.from([0x08, 0x01, 0x12]),
    encodeVarint(nestedBody.length),
    nestedBody,
  ]);
}

export function encodeGimbalRecenterBody() {
  return Buffer.from([0x08, 0x02]);
}

export class Ucd2Decoder {
  #buffer = Buffer.alloc(0);

  push(chunk) {
    this.#buffer = Buffer.concat([this.#buffer, chunk]);
    const frames = [];

    while (this.#buffer.length >= 12) {
      const start = this.#buffer.indexOf(MAGIC);
      if (start < 0) {
        this.#buffer = this.#buffer.subarray(Math.max(0, this.#buffer.length - 3));
        break;
      }
      if (start > 0) this.#buffer = this.#buffer.subarray(start);
      if (this.#buffer.length < 12) break;

      const declaredLength = this.#buffer.readUInt32LE(8);
      if (declaredLength > 16 * 1024 * 1024) {
        this.#buffer = this.#buffer.subarray(4);
        continue;
      }
      const totalLength = 12 + declaredLength + 4;
      if (this.#buffer.length < totalLength) break;

      const bytes = this.#buffer.subarray(0, totalLength);
      const type = bytes[6];
      const content = bytes.subarray(12, 12 + declaredLength);
      const expectedChecksum = bytes.readUInt32LE(totalLength - 4);
      const actualChecksum = lunaChecksum(bytes.subarray(0, totalLength - 4));
      const frame = {
        type,
        sequence: bytes[7],
        declaredLength,
        checksumValid: type === UCD2_TYPE.stream || expectedChecksum === actualChecksum,
        content,
      };

      if (type === UCD2_TYPE.file && content.length >= 9) {
        frame.command = content.readUInt16LE(0);
        frame.requestId = content.readUInt16LE(3);
        frame.body = content.subarray(9);
      }
      frames.push(frame);
      this.#buffer = this.#buffer.subarray(totalLength);
    }

    return frames;
  }
}

export function decodeProtobufWire(bytes) {
  if (!Buffer.isBuffer(bytes)) throw new Error("bytes must be a Buffer");

  const records = [];
  let offset = 0;

  const readVarint = () => {
    let value = 0n;
    let shift = 0n;
    const start = offset;
    while (offset < bytes.length && offset - start < 10) {
      const byte = bytes[offset++];
      value |= BigInt(byte & 0x7f) << shift;
      if ((byte & 0x80) === 0) return value;
      shift += 7n;
    }
    throw new Error("truncated or oversized protobuf varint");
  };

  while (offset < bytes.length) {
    const key = readVarint();
    const field = Number(key >> 3n);
    const wire = Number(key & 0x07n);
    if (field < 1) throw new Error("invalid protobuf field number");

    if (wire === 0) {
      records.push({ field, wire, value: readVarint().toString() });
      continue;
    }
    if (wire === 1) {
      if (offset + 8 > bytes.length) throw new Error("truncated protobuf fixed64");
      records.push({ field, wire, hex: bytes.subarray(offset, offset + 8).toString("hex") });
      offset += 8;
      continue;
    }
    if (wire === 2) {
      const length = Number(readVarint());
      if (!Number.isSafeInteger(length) || offset + length > bytes.length) {
        throw new Error("invalid protobuf length-delimited field");
      }
      records.push({
        field,
        wire,
        bytes: length,
        hex: bytes.subarray(offset, offset + length).toString("hex"),
      });
      offset += length;
      continue;
    }
    if (wire === 5) {
      if (offset + 4 > bytes.length) throw new Error("truncated protobuf fixed32");
      records.push({ field, wire, hex: bytes.subarray(offset, offset + 4).toString("hex") });
      offset += 4;
      continue;
    }
    throw new Error(`unsupported protobuf wire type ${wire}`);
  }

  return records;
}

export function decodePtzLimitState(body) {
  const fields = decodeProtobufWire(body);
  const valueOf = (number) => fields.find((field) => field.field === number)?.value ?? "0";
  return {
    tiltLimitActive: valueOf(2) !== "0",
    panLimitActive: valueOf(3) !== "0",
    fields,
  };
}
