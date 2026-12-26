import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { test } from 'node:test'
import {
  createDarwinHarnessProbe,
  createFastAgyScanner,
  createFastClaudeScanner,
  createFastCodexScanner,
  summarizeHarnessLsof,
} from '../../Vendor/agent-monitor/agentdeck-fast-scanners.mjs'

test('createDarwinHarnessProbe coalesces concurrent callers and caches within ttlMs', async () => {
  let lsofCalls = 0
  let clock = 1000
  const probe = createDarwinHarnessProbe({
    ttlMs: 1500,
    now: () => clock,
    runLsof: async () => {
      lsofCalls += 1
      await new Promise(resolve => setTimeout(resolve, 15))
      return [
        'p101',
        'ccodex',
        'f12',
        'au',
        'G0x4003',
        'n/tmp/thread-writer-locks/abc.lock',
        'p202',
        'cantigravity',
        'n/Users/demo/.t3/userdata/providers/antigravity/p1/antigravity-acp/conversation_summaries.db',
      ].join('\n') + '\n'
    },
  })

  const [a, b, c] = await Promise.all([probe.query(), probe.query(), probe.queryStdout()])
  assert.equal(lsofCalls, 1)
  assert.equal(a.hasCodexProcess, true)
  assert.equal(a.hasClaudeProcess, false)
  assert.equal(b.agyPaths.length, 1)
  assert.match(c, /p101/)

  // Cache hit within TTL
  clock += 1000
  await probe.query()
  assert.equal(lsofCalls, 1)

  // Cache expires after TTL
  clock += 600
  await probe.query()
  assert.equal(lsofCalls, 2)
})

test('summarizeHarnessLsof distinguishes codex, claude, and antigravity/agy processes', () => {
  const summary = summarizeHarnessLsof([
    'p10', 'cclaude', 'n/Users/demo/.claude/sessions/10.json',
    'p20', 'ccodex-aarch64', 'n/Users/demo/.codex/thread-writer-locks/t1.lock',
    'p30', 'cagy', 'n/Users/demo/.gemini/antigravity-cli/conversation_summaries.db',
    'p40', 'cCodex (Aperitif Renderer)', 'n/Users/demo/.gemini/antigravity-cli/conversation_summaries.db',
  ].join('\n'))
  assert.equal(summary.hasClaudeProcess, true)
  assert.equal(summary.hasCodexProcess, true)
  assert.deepEqual(summary.agyPaths, ['/Users/demo/.gemini/antigravity-cli/conversation_summaries.db'])
})

test('createFastClaudeScanner skips idle CLI scans until process, file change, or backstop occurs', async t => {
  const dir = realpathSync(mkdtempSync('/tmp/ad-fast-claude-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const sessionsDir = join(dir, 'sessions')
  mkdirSync(sessionsDir, { recursive: true })

  let clock = 10_000
  let lsofStdout = ''
  let adapterCalls = 0
  let nextResult = { snapshots: [], scope: 'full' }

  const probe = createDarwinHarnessProbe({ ttlMs: 0, now: () => clock, runLsof: async () => lsofStdout })
  const scanner = createFastClaudeScanner({
    probe,
    configDir: dir,
    backstopMs: 60_000,
    now: () => clock,
    loadAdapter: async () => ({
      async scan() {
        adapterCalls += 1
        if (nextResult instanceof Error) throw nextResult
        return nextResult
      },
    }),
  })

  // 1. Initial bootstrap scan always runs
  assert.deepEqual(await scanner.scan({}), { snapshots: [], scope: 'full' })
  assert.equal(adapterCalls, 1)

  // 2. Idle + unchanged stamps + no claude process -> skipped
  clock += 5000
  assert.deepEqual(await scanner.scan({ previousSnapshots: [] }), { snapshots: [], scope: 'full' })
  assert.equal(adapterCalls, 1)

  // 3. A claude process appears -> runs immediately
  lsofStdout = 'p999\ncclaude\n'
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 2)
  lsofStdout = ''

  // 4. A session registration file appears in ~/.claude/sessions (e.g. version-named binary) -> runs immediately
  writeFileSync(join(sessionsDir, '1234.json'), '{}')
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 3)
  rmSync(join(sessionsDir, '1234.json'))

  // Re-establish clean empty baseline after removing session file
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 4)

  // 5. Idle again -> skipped
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 4)

  // 6. Backstop interval elapses -> runs safety scan
  clock += 60_000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 5)

  // 7. Failed scan is never cached as clean empty
  clock += 60_000
  nextResult = new Error('transient claude CLI error')
  await assert.rejects(() => scanner.scan({ previousSnapshots: [] }), /transient/)
  assert.equal(adapterCalls, 6)

  nextResult = { snapshots: [], scope: 'full' }
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 7)
})

test('createFastAgyScanner ignores T3 ACP handles and triggers on standalone ~/.gemini activity', async t => {
  const home = realpathSync(mkdtempSync('/tmp/ad-fast-agy-'))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  const agyCliDir = join(home, '.gemini', 'antigravity-cli')
  mkdirSync(agyCliDir, { recursive: true })
  writeFileSync(join(agyCliDir, 'conversation_summaries.db'), 'v1')

  let clock = 20_000
  let lsofStdout = [
    'p777',
    'cantigravity',
    `n${home}/.t3/userdata/providers/antigravity/p1/antigravity-acp/conversation_summaries.db`,
  ].join('\n')
  let adapterCalls = 0

  const probe = createDarwinHarnessProbe({ ttlMs: 0, now: () => clock, runLsof: async () => lsofStdout })
  const scanner = createFastAgyScanner({
    probe,
    home,
    backstopMs: 60_000,
    now: () => clock,
    loadAdapter: async () => ({
      async scan() {
        adapterCalls += 1
        return { snapshots: [], scope: 'full' }
      },
    }),
  })

  // 1. Initial scan runs
  await scanner.scan({})
  assert.equal(adapterCalls, 1)

  // 2. T3 ACP handle alone does NOT trigger standalone agy CLI spawn
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 1)

  // 3. Standalone ~/.gemini handle triggers immediately
  lsofStdout += `\nn${agyCliDir}/conversation_summaries.db\n`
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 2)

  // 4. WAL file update triggers even without lsof handle (e.g. IDE language server)
  lsofStdout = ''
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 2)

  writeFileSync(join(agyCliDir, 'conversation_summaries.db-wal'), 'updated-wal-bytes')
  clock += 5000
  await scanner.scan({ previousSnapshots: [] })
  assert.equal(adapterCalls, 3)
})

test('createFastCodexScanner resolves active writers from shared lsof probe without spawning lsof +d', async t => {
  const codexHome = realpathSync(mkdtempSync('/tmp/ad-fast-codex-'))
  t.after(() => rmSync(codexHome, { recursive: true, force: true }))
  const locksDir = join(codexHome, 'thread-writer-locks')
  mkdirSync(locksDir, { recursive: true })
  const threadId = '019a0000-1111-7222-8333-444455556666'
  const lockPath = join(locksDir, `${threadId}.lock`)
  writeFileSync(lockPath, '')

  const rolloutPath = join(codexHome, `rollout-${threadId}.jsonl`)
  writeFileSync(rolloutPath, [
    JSON.stringify({ timestamp: '2026-12-21T07:00:00.000Z', type: 'session_meta', payload: { id: threadId } }),
    JSON.stringify({ timestamp: '2026-12-21T07:00:02.000Z', type: 'event_msg', payload: { type: 'turn_started', turn_id: 't1', started_at: '2026-12-21T07:00:02.000Z' } }),
  ].join('\n') + '\n')

  const stateDb = new DatabaseSync(join(codexHome, 'state_5.sqlite'))
  stateDb.exec(`
    CREATE TABLE threads (
      id TEXT PRIMARY KEY, rollout_path TEXT, source TEXT, thread_source TEXT,
      cwd TEXT, model TEXT, cli_version TEXT, updated_at TEXT, history_mode TEXT, status TEXT
    );
    CREATE TABLE thread_spawn_edges (parent_thread_id TEXT, child_thread_id TEXT);
    INSERT INTO threads VALUES (
      '${threadId}', '${rolloutPath}', 'cli', 'cli', '/tmp/repo', 'gpt-5', '0.1.0',
      '2026-12-21T07:00:02.000Z', 'legacy', 'open'
    );
  `)
  stateDb.close()

  let lsofStdout = ''
  const probe = createDarwinHarnessProbe({ ttlMs: 0, runLsof: async () => lsofStdout })
  const scanner = createFastCodexScanner({ probe, home: codexHome })

  // No codex process -> empty full scan
  assert.deepEqual(await scanner.scan({}), { snapshots: [], scope: 'full' })

  // Active codex writer in shared lsof -> resolved accurately
  lsofStdout = [
    `p${process.pid}`,
    'ccodex',
    'f15',
    'au',
    'l ',
    'G0x4003;0x2',
    `n${lockPath}`,
  ].join('\n') + '\n'
  const active = await scanner.scan({})
  assert.equal(active.scope, 'full')
  assert.equal(active.snapshots.length, 1)
  assert.equal(active.snapshots[0].instance_id, `codex:${threadId}`)
  assert.equal(active.snapshots[0].payload.primary_state, 'working')
  assert.equal(active.snapshots[0].payload.process?.pid, process.pid)
})
