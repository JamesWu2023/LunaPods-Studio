import net from "node:net";
import { encodeMessage } from "../src/protocol.mjs";

const host = process.argv[2] ?? "127.0.0.1";
const port = Number(process.argv[3] ?? 43152);
const socket = net.createConnection({ host, port });
socket.setNoDelay(true);

let sequence = 0;
let timer;
socket.on("connect", () => {
  console.log(`Connected to ${host}:${port}. Press Ctrl+C to stop.`);
  socket.write(encodeMessage({ v: 1, type: "hello", client: "pose simulator" }));
  const startedAt = performance.now();
  timer = setInterval(() => {
    const elapsed = (performance.now() - startedAt) / 1000;
    socket.write(
      encodeMessage({
        v: 1,
        type: "pose",
        seq: sequence++,
        sentAtMs: Date.now(),
        yawDeg: Math.sin(elapsed * 0.75) * 80,
        pitchDeg: Math.sin(elapsed * 1.1) * 28,
        rollDeg: Math.sin(elapsed * 0.5) * 8,
      }),
    );
  }, 20);
});

socket.on("error", (error) => {
  console.error(error.message);
  process.exitCode = 1;
});

function stop() {
  clearInterval(timer);
  socket.write(encodeMessage({ v: 1, type: "stop" }), () => socket.end());
}

process.on("SIGINT", stop);
process.on("SIGTERM", stop);
