import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, realpathSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { test } from 'node:test'
import { createT3AgyScanner } from '../../Vendor/agent-monitor/agentdeck-t3-agy.mjs'

function fixture(t) {
  const base = realpathSync(mkdtempSync('/tmp/ad-acp-'))
  const root = join(base, 'profile-1', 'antigravity-acp')
  mkdirSync(root, { recursive: true })
  const summary = join(root, 'conversation_summaries.db')
  const db = new DatabaseSync(summary)
  t.after(() => { db.close(); rmSync(base, { recursive: true, force: true }) })
  db.exec(`
    CREATE TABLE conversation_summaries (
      conversation_id TEXT PRIMARY KEY, parent_conversation_id TEXT, status TEXT,
      not_fully_idle INTEGER, killed INTEGER, last_modified_time TEXT,
      last_user_input_time TEXT, last_user_input_step_index INTEGER, step_count INTEGER
    );
    INSERT INTO conversation_summaries VALUES
      ('main', '', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, '2026-12-20T10:00:00Z', NULL, 0, 1),
      ('old', '', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, '2026-10-01T01:00:00Z', NULL, 0, 1),
      ('child', 'main', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, '2026-12-20T10:00:02Z', NULL, 0, 1),
      ('past', 'main', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '2026-12-20T09:00:00Z', NULL, 0, 1);
  `)
  const opened = id => 'n' + join(root, 'conversations', id + '.db')
  let files = []
  const scanner = createT3AgyScanner({ providersDir: base, listFiles: async () => files.join('\n') })
  return { db, scanner, opened, summary: 'n' + summary, setFiles: args => { files = args } }
}

test('T3 ACP requires the same Antigravity process to hold the index and conversation', async t => {
  const { scanner, opened, summary, setFiles, db } = fixture(t)
  setFiles(['p12', 'cantigravity', summary, 'p13', 'cantigravity', opened('main')])
  assert.deepEqual(await scanner.scan({}), { snapshots: [], scope: 'full' })
  setFiles(['p12', 'cother', summary, opened('main')])
  assert.deepEqual(await scanner.scan({}), { snapshots: [], scope: 'full' })
  setFiles(['p12', 'cantigravity', opened('main'), summary, opened('child'), opened('past'), opened('main')])
  const { snapshots: rows, scope } = await scanner.scan({})
  assert.equal(scope, 'full')
  assert.deepEqual(rows.map(row => row.instance_id).sort(), ['agy:child', 'agy:main'])
  assert.ok(rows.every(row => row.payload.primary_state === 'working'))
  assert.equal(rows.find(row => row.instance_id === 'agy:child').payload.topology.parent_instance_id, 'agy:main')
  db.exec("UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_IDLE', not_fully_idle=0")
  const idle = await scanner.scan({})
  assert.equal(idle.scope, 'full')
  assert.deepEqual(idle.snapshots.map(row => row.payload.primary_state), ['idle'])
  setFiles([])
  assert.deepEqual(await scanner.scan({}), { snapshots: [], scope: 'full' })
})

test('an ACP writer without an index row cannot invalidate confirmed conversations', async t => {
  const { scanner, opened, summary, setFiles } = fixture(t)
  setFiles(['p12', 'cagy', summary, opened('new'), opened('main')])
  let incomplete = false
  const { snapshots: rows, scope } = await scanner.scan({ onIncomplete: () => { incomplete = true } })
  assert.equal(incomplete, true)
  assert.equal(scope, 'partial')
  assert.deepEqual(rows.map(row => row.instance_id), ['agy:main'])
})
