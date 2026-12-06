import { appendFile, stat } from 'node:fs/promises';

export function makeDPOLogger(path) {
  if (!path) return undefined;
  let pending = Promise.resolve();
  return ({ intent, language, chosen, rejected }) => {
    if (!['advice', 'exposure'].includes(intent) || !['en', 'zh'].includes(language)) return pending;
    // This is an anonymized schema-repair pair. No user words or model prose.
    const action = chosen?.actions?.[0];
    const winner = intent === 'advice' && chosen?.mode === 'advice' && chosen.actions?.length === 0
      ? { mode: 'advice', actions: [] }
      : intent === 'exposure' && chosen?.mode === 'apply' && chosen.actions?.length === 1 &&
        action?.tool === 'exposure' && Number.isFinite(action.value) && Math.abs(action.value) <= 1
        ? { mode: 'apply', actions: [{ tool: 'exposure', value: action.value }] } : null;
    if (!winner) return pending;
    const attempted = rejected?.actions?.[0];
    const loser = intent === 'exposure' && attempted?.tool === 'exposure' &&
      Number.isFinite(attempted.value) && Math.abs(attempted.value) <= 1
      ? { mode: 'apply', actions: [{ tool: 'exposure', value: attempted.value }] }
      : { result: 'schema_or_intent_rejected' };
    const line = JSON.stringify({ prompt: { intent, language }, chosen: winner,
      rejected: loser, source: 'schema_repair' }) + '\n';
    pending = pending.then(async () => {
      const size = await stat(path).then(file => file.size, error => {
        if (error.code === 'ENOENT') return 0;
        throw error;
      });
      if (size + Buffer.byteLength(line) <= 1_000_000) await appendFile(path, line, { mode: 0o600 });
    }).catch(() => {}); // Optional local logging must not fail a camera turn.
    return pending;
  };
}
