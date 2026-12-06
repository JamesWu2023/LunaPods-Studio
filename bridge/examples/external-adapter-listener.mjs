import dgram from "node:dgram";

const port = Number(process.argv[2] ?? 43154);
const socket = dgram.createSocket("udp4");

socket.on("message", (payload, remote) => {
  try {
    const message = JSON.parse(payload.toString("utf8"));
    console.log(new Date().toISOString(), `${remote.address}:${remote.port}`, message);
  } catch (error) {
    console.error("Invalid adapter packet:", error.message);
  }
});

socket.bind(port, "127.0.0.1", () => {
  console.log(`External adapter example listening on udp://127.0.0.1:${port}`);
});
