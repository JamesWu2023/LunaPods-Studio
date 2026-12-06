import net from "node:net";
import test from "node:test";
import assert from "node:assert/strict";
import { LunaUcd2Session } from "../src/luna-adapter.mjs";
import {
  encodeGimbalVelocityBody,
  lunaChecksum,
  UCD2_READ_COMMAND,
  Ucd2Decoder,
} from "../src/ucd2.mjs";

function responseFrame(sequence, requestId) {
  const header = Buffer.from([0x55, 0x43, 0x44, 0x32, 0x01, 0x0c, 0x04, sequence]);
  const content = Buffer.alloc(9);
  content.writeUInt16LE(200, 0);
  content[2] = 0x02;
  content.writeUInt16LE(requestId, 3);
  content.writeUInt32LE(0x8000, 5);
  const length = Buffer.alloc(4);
  length.writeUInt32LE(content.length, 0);
  const raw = Buffer.concat([header, length, content]);
  const checksum = Buffer.alloc(4);
  checksum.writeUInt32LE(lunaChecksum(raw), 0);
  return Buffer.concat([raw, checksum]);
}

test("runs a correlated read and gimbal command over a real TCP stream", async () => {
  const receivedCommands = [];
  let responseSequence = 1;
  const server = net.createServer((socket) => {
    const decoder = new Ucd2Decoder();
    socket.on("data", (chunk) => {
      for (const frame of decoder.push(chunk)) {
        if (frame.command === undefined) continue;
        receivedCommands.push(frame.command);
        const response = responseFrame(responseSequence++, frame.requestId);
        socket.write(response.subarray(0, 7));
        socket.write(response.subarray(7));
      }
    });
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  const session = new LunaUcd2Session({
    host: "127.0.0.1",
    port: address.port,
    requestTimeoutMs: 500,
    connectTimeoutMs: 500,
  });

  try {
    await session.connect();
    const read = await session.sendRead(UCD2_READ_COMMAND.getCurrentCaptureStatus);
    const motion = await session.sendGimbal(encodeGimbalVelocityBody(0, 0));
    assert.equal(read.command, 200);
    assert.equal(motion.command, 200);
    assert.deepEqual(receivedCommands, [15, 226]);
  } finally {
    session.close();
    await new Promise((resolve) => server.close(resolve));
  }
});
