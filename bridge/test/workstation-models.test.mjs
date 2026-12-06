import assert from 'node:assert/strict';
import {mkdtemp, rm, writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import test from 'node:test';
import {configuredWorkstation, supervise} from '../workstation-models.mjs';

test('gateway owns model readiness, single edit admission and worker crash recovery', async t => {
  const folder = await mkdtemp(join(tmpdir(),'luna-gateway-lifecycle-'));
  t.after(() => rm(folder,{recursive:true,force:true}));
  assert.equal(await configuredWorkstation(folder),null);
  const worker = join(folder,'fixture.py');
  await writeFile(worker,`import json,sys,time
print('{"ready":true}',flush=True)
for line in sys.stdin:
    q=json.loads(line)
    if q['body'].get('crash'):sys.exit(1)
    time.sleep(.1)
    print(json.dumps({'id':q['id'],'result':{'kind':q['kind']}}),flush=True)
`);
  const model = supervise({python:process.env.PYTHON || 'python',worker});
  t.after(() => model.close());
  async function waitFor(generation) {
    const end=Date.now()+8000;
    while (Date.now()<end) {
      if (model.status().ready && model.status().generation===generation) return;
      await delay(25);
    }
    throw Error('Worker did not become ready');
  }
  assert.throws(()=>model.edit({}),/warming/);
  await waitFor(1);
  const pending=model.edit({},'frame');
  assert.throws(()=>model.edit({}),/busy/);
  assert.deepEqual(await pending,{kind:'frame'});
  await assert.rejects(model.edit({crash:true}),/unavailable/);
  await waitFor(2);
  assert.deepEqual(await model.edit({}),{kind:'edit'});
  model.close();
  assert.equal(model.status().ready,false);
});
