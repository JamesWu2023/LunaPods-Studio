import test from "node:test";
import assert from "node:assert/strict";
import { LunaUcd2Adapter } from "../src/luna-adapter.mjs";

const ok = { command: 200, checksumValid: true, body: Buffer.alloc(0) };

class FakeSession {
  constructor() {
    this.bodies = [];
    this.connected = false;
    this.closed = false;
    this.onUnsolicited = null;
  }

  async connect() {
    this.connected = true;
  }

  async sendRead() {
    return ok;
  }

  async sendGimbal(body) {
    this.bodies.push(Buffer.from(body));
    return ok;
  }

  close() {
    this.closed = true;
  }
}

test("connects, drives Luna with command-range payloads, and stops", async () => {
  const session = new FakeSession();
  const adapter = new LunaUcd2Adapter({
    updateHz: 30,
    sessionFactory: () => session,
  });
  await adapter.connect();
  await adapter.setVelocity(1, 0);
  await adapter.setVelocity(0, 0);
  assert.deepEqual(session.bodies.map((body) => body.toString("hex")), [
    "080112021028",
    "08011200",
  ]);
  assert.equal(adapter.status().acknowledgedCommands, 2);
  await adapter.close();
  assert.equal(session.closed, true);
  assert.equal(session.bodies.at(-1).toString("hex"), "08011200");
});

test("uses the verified recenter payload", async () => {
  const session = new FakeSession();
  const adapter = new LunaUcd2Adapter({ sessionFactory: () => session });
  await adapter.connect();
  await adapter.recenter();
  assert.equal(session.bodies.at(-1).toString("hex"), "0802");
  assert.equal(adapter.controllerConfiguration().maxPanRateDegPerSec, 35);
});

test("stops and blocks the direction that triggered a PTZ limit", async () => {
  const session = new FakeSession();
  const adapter = new LunaUcd2Adapter({
    updateHz: 30,
    sessionFactory: () => session,
  });
  await adapter.connect();
  await adapter.setVelocity(1, 0);
  session.onUnsolicited({
    command: 8302,
    checksumValid: true,
    body: Buffer.from("080010001801200028003000380040004800", "hex"),
  });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(session.bodies.at(-1).toString("hex"), "08011200");
  assert.equal(adapter.status().limits.panLimitActive, true);
  assert.equal(adapter.status().blockedSign.horizontal, 1);
  await adapter.setVelocity(1, 0);
  assert.equal(session.bodies.at(-1).toString("hex"), "08011200");
});
