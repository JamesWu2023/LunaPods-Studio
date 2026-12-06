import { spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { isAbsolute, join } from 'node:path';
import { createInterface } from 'node:readline';

export async function configuredWorkstation(root) {
  let config;
  try {
    config = JSON.parse(await readFile(join(root, 'workstation-models.json'), 'utf8'));
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
  if (![config.python, config.worker].every(p => typeof p === 'string' && isAbsolute(p)))
    throw new Error('Invalid local workstation model configuration');
  return supervise(config);
}

// One gateway owns one process and one active edit. The worker has no listening socket.
export function supervise({python, worker}) {
  let child, ready = false, stopped = false, pending, retry, boot, watchdog;
  let delay = 2000, generation = 0, phase = 'starting';
  let idleRefreshes = 0, warmup = null;
  const status = () => ({ready, phase, generation, idleRefreshes, warmup});
  function finish(error, value) {
    if (!pending) return;
    const active = pending;
    pending = undefined;
    clearTimeout(active.timer);
    if (error) active.reject(error); else active.resolve(value);
  }
  function launch() {
    if (stopped) return;
    ready = false; phase = 'starting'; generation++; idleRefreshes = 0; warmup = null;
    const current = spawn(python, ['-B', '-u', worker], {
      windowsHide:true, stdio:['pipe','pipe','inherit'],
      env:{...process.env, PYTHONUTF8:'1', PYTHONDONTWRITEBYTECODE:'1', HF_HUB_OFFLINE:'1'}
    });
    child = current;
    boot = setTimeout(() => current.kill(), 200000);
    const lines = createInterface({input:current.stdout, crlfDelay:Infinity});
    const touch = () => {
      clearTimeout(watchdog);
      watchdog = setTimeout(() => current.kill(), 100000);
    };
    lines.on('line', line => {
      if (current !== child || stopped) return;
      let m;
      try { m = JSON.parse(line); } catch { current.kill(); return; }
      if (m.ready === true) {
        warmup = m.warmup ?? null; clearTimeout(boot); ready = true; phase = 'ready'; delay = 2000; touch();
      } else if (m.heartbeat) {
        if (Number.isInteger(m.idleRefreshes)) idleRefreshes = m.idleRefreshes;
        if (ready) touch();
      } else if (pending && pending.id === m.id) {
        touch();
        if (m.error) finish(new Error(m.error)); else finish(null,m.result);
      }
    });
    const lost = () => {
      if (current !== child) return;
      child = undefined; ready = false; phase = stopped ? 'closed' : 'recovering';
      clearTimeout(boot); clearTimeout(watchdog); lines.close();
      finish(new Error('model_unavailable'));
      if (!stopped) {
        retry = setTimeout(launch,delay);
        delay = Math.min(60000,delay*2);
      }
    };
    current.stdin.on('error', () => current.kill());
    current.once('error',lost); current.once('exit',lost);
  }
  let id = 0;
  launch();
  return {
    status,
    edit(body, kind = 'edit') {
      if (!ready) throw new Error('warming');
      if (pending) throw new Error('busy');
      const request = {id:++id, kind, body};
      return new Promise((resolve,reject) => {
        pending = {id,resolve,reject,timer:setTimeout(() => {
          finish(new Error('model_timeout')); child?.kill();
        },14000)};
        child.stdin.write(JSON.stringify(request)+'\n');
      });
    },
    close() {
      stopped = true;ready=false;phase='closed';
      clearTimeout(retry); clearTimeout(boot); clearTimeout(watchdog);
      finish(new Error('gateway_closed'));
      child?.stdin.end();
    },
  };
}
