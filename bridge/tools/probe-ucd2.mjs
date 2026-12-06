import net from "node:net";
import {
  buildReadCommand,
  buildStreamHello,
  UCD2_READ_COMMAND,
  Ucd2Decoder,
} from "../src/ucd2.mjs";

function option(name, fallback) {
  const index = process.argv.indexOf(`--${name}`);
  return index >= 0 && process.argv[index + 1] ? process.argv[index + 1] : fallback;
}

const host = option("host", "192.168.42.1");
const port = Number(option("port", "6666"));
const timeoutMs = Number(option("timeout", "3000"));
const json = process.argv.includes("--json");

if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("invalid port");
if (!Number.isFinite(timeoutMs) || timeoutMs < 100 || timeoutMs > 30_000) {
  throw new Error("timeout must be between 100 and 30000 ms");
}

function connect() {
  return new Promise((resolve) => {
    const socket = net.createConnection({ host, port });
    const decoder = new Ucd2Decoder();
    const startedAt = performance.now();
    const requestId = 100;
    let connected = false;
    let settled = false;
    let unsolicitedFrames = 0;

    const finish = (result) => {
      if (settled) return;
      settled = true;
      clearTimeout(timeout);
      socket.destroy();
      resolve({
        host,
        port,
        elapsedMs: Math.round(performance.now() - startedAt),
        ...result,
      });
    };

    const timeout = setTimeout(() => {
      finish({
        verdict: connected ? "tcp_open_no_ucd2_reply" : "tcp_unreachable",
        tcpConnected: connected,
        ucd2Reply: false,
      });
    }, timeoutMs);

    socket.setNoDelay(true);
    socket.once("connect", () => {
      connected = true;
      socket.write(buildStreamHello(0x24));
      setTimeout(() => {
        if (settled) return;
        socket.write(
          buildReadCommand({
            sequence: 0x25,
            command: UCD2_READ_COMMAND.getCurrentCaptureStatus,
            requestId,
          }),
        );
      }, 250);
    });
    socket.on("data", (chunk) => {
      for (const frame of decoder.push(chunk)) {
        if (frame.requestId !== requestId) {
          unsolicitedFrames += 1;
          continue;
        }
        finish({
          verdict: "ucd2_read_only_handshake_ok",
          tcpConnected: true,
          ucd2Reply: true,
          response: {
            command: frame.command,
            requestId: frame.requestId,
            bodyBytes: frame.body?.length ?? 0,
            checksumValid: frame.checksumValid,
          },
          unsolicitedFrames,
        });
      }
    });
    socket.once("error", (error) => {
      finish({
        verdict: connected ? "ucd2_socket_error" : "tcp_unreachable",
        tcpConnected: connected,
        ucd2Reply: false,
        errorCode: error.code ?? "UNKNOWN",
      });
    });
  });
}

const result = await connect();
if (json) {
  console.log(JSON.stringify(result, null, 2));
} else {
  console.log("Luna UCD2 read-only probe");
  console.log(`Target: ${result.host}:${result.port}`);
  console.log(`Verdict: ${result.verdict}`);
  console.log(`Elapsed: ${result.elapsedMs} ms`);
  if (result.response) {
    console.log(`Response command: ${result.response.command}`);
    console.log(`Response body: ${result.response.bodyBytes} bytes`);
    console.log(`Checksum: ${result.response.checksumValid ? "valid" : "INVALID"}`);
  }
  if (result.errorCode) console.log(`Socket error: ${result.errorCode}`);
  if (result.verdict === "tcp_unreachable") {
    console.log("Connect the computer to the Luna Wi-Fi network, then retry.");
  }
}
