import dgram from "node:dgram";

const host = process.argv[2] ?? "127.0.0.1";
const port = Number(process.argv[3] ?? 4242);
const socket = dgram.createSocket("udp4");
const startedAtMs = Date.now();

const timer = setInterval(() => {
  const seconds = (Date.now() - startedAtMs) / 1000;
  const values = [0, 0, 0, Math.sin(seconds * 0.8) * 30, Math.sin(seconds * 0.55) * 12, 0];
  const packet = Buffer.alloc(48);
  values.forEach((value, index) => packet.writeDoubleLE(value, index * 8));
  socket.send(packet, port, host);
}, 20);

console.log(`Sending SmoothTrack/OpenTrack-compatible UDP poses to ${host}:${port}`);

function shutdown() {
  clearInterval(timer);
  socket.close();
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
