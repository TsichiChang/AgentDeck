import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { mkdtemp, readFile, rm } from 'node:fs/promises'
import { createConnection } from 'node:net'
import { PassThrough } from 'node:stream'
import { createInterface } from 'node:readline'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { MonitorCore } from '../../Vendor/agent-monitor/src/core.js'
import { executeSetupRpc, serve } from '../../Vendor/agent-monitor/src/host.js'
import {
  callerFingerprintAsync,
  fingerprintAsync,
  probeProcessAsync,
} from '../../Vendor/agent-monitor/src/process.js'

delete process.env.AGENT_MONITOR_DISABLED

const vendorRoot = fileURLToPath(new URL('../../Vendor/agent-monitor/', import.meta.url))
const require = createRequire(new URL('../../Vendor/agent-monitor/package.json', import.meta.url))
const Ajv2020 = require('ajv/dist/2020')
const addFormats = require('ajv-formats')

async function compileSetupRpcValidators() {
  const ajv = new Ajv2020({ strict: true, allErrors: true })
  addFormats(ajv)
  const commonSchema = JSON.parse(
    await readFile(new URL('../../Vendor/agent-monitor/schemas/v1/common.schema.json', import.meta.url), 'utf8'),
  )
  const setupRpcSchema = JSON.parse(
    await readFile(new URL('../../Vendor/agent-monitor/schemas/v1/setup-rpc.schema.json', import.meta.url), 'utf8'),
  )
  ajv.addSchema(commonSchema)
  ajv.addSchema(setupRpcSchema)
  const id = setupRpcSchema.$id
  return {
    request: ajv.getSchema(`${id}#/$defs/SetupRpcRequest`),
    inspection: ajv.getSchema(`${id}#/$defs/SetupInspectionResponse`),
    plan: ajv.getSchema(`${id}#/$defs/SetupPlanResponse`),
    apply: ajv.getSchema(`${id}#/$defs/SetupApplyResponse`),
  }
}

test('setup-rpc.schema.json validates live inspect, plan, apply, and uninstall responses', { timeout: 5000 }, async t => {
  const validators = await compileSetupRpcValidators()
  const home = await mkdtemp('/tmp/agent-deck-schema-rpc-')
  t.after(() => rm(home, { recursive: true, force: true }))

  const base = {
    homeDir: home,
    repoDir: vendorRoot,
    nodePath: process.execPath,
    pathEnv: '',
    harnesses: ['claude', 'dsh', 'dsh-desktop'],
    runtime: 'node',
    sync: false,
    isolateEnv: true,
  }

  for (const action of ['inspect', 'plan-setup', 'apply-setup', 'plan-uninstall', 'apply-uninstall']) {
    const req = { ...base, action }
    assert.equal(validators.request(req), true, JSON.stringify(validators.request.errors))
  }

  const inspection = await executeSetupRpc({ ...base, action: 'inspect' })
  assert.equal(validators.inspection(inspection), true, JSON.stringify(validators.inspection.errors))

  const setupPlan = await executeSetupRpc({ ...base, action: 'plan-setup' })
  assert.equal(validators.plan(setupPlan), true, JSON.stringify(validators.plan.errors))

  const applied = await executeSetupRpc({ ...base, action: 'apply-setup' })
  assert.equal(validators.apply(applied), true, JSON.stringify(validators.apply.errors))

  const uninstallPlan = await executeSetupRpc({ ...base, action: 'plan-uninstall' })
  assert.equal(validators.plan(uninstallPlan), true, JSON.stringify(validators.plan.errors))

  const uninstalled = await executeSetupRpc({ ...base, action: 'apply-uninstall' })
  assert.equal(validators.apply(uninstalled), true, JSON.stringify(validators.apply.errors))

  // Schema rejects malformed payloads
  assert.equal(validators.request({ action: 'unknown-action' }), false)
  assert.equal(validators.inspection({ ...inspection, harnesses: [{ harness: 'INVALID!' }] }), false)
})

test('async process helpers identify live process and detect mismatched or nonexistent PIDs', { timeout: 5000 }, async () => {
  const fp = await fingerprintAsync(process.pid, false)
  assert.ok(fp, 'Expected fingerprint for current node process')
  assert.equal(fp.pid, process.pid)
  assert.equal(fp.shared, false)

  assert.equal(await probeProcessAsync(fp), true)
  assert.equal(await probeProcessAsync({ pid: process.pid, started_at: '2000-01-01T00:00:00.000Z' }), false)
  assert.equal(await probeProcessAsync({ pid: 999999999, started_at: fp.started_at }), false)

  const caller = await callerFingerprintAsync(process.ppid, true)
  assert.ok(caller, 'Expected caller fingerprint for parent process')
  assert.equal(caller.shared, true)
})

test('MonitorCore handles async probe promises with deduplication and triggers onChange on process_lost', async () => {
  let now = Date.parse('2026-12-25T00:00:00.000Z')
  let probeCalls = 0
  let changes = 0
  const pending = Promise.withResolvers()
  const core = new MonitorCore({
    now: () => now,
    probe: () => {
      probeCalls++
      return pending.promise
    },
    onChange: () => { changes++ },
    probeIntervalMs: 1000,
  })

  const sharedProcess = { pid: 4242, started_at: '2026-12-25T00:00:00.000Z', shared: true }
  for (const id of ['claude:a', 'claude:b']) {
    core.ingest({
      protocol_version: '1.0',
      event_id: `ev-${id}`,
      adapter_id: 'hook-1',
      harness: 'claude',
      source_kind: 'hook',
      occurred_at: new Date(now).toISOString(),
      type: 'turn.started',
      instance_id: id,
      payload: { process: sharedProcess },
    }, 'conn-1')
  }

  now += 1500
  const changesBeforeTick = changes
  core.tick()
  assert.equal(probeCalls, 1, 'Shared PID must deduplicate concurrent async probes')

  pending.resolve(false)
  await new Promise(resolve => setImmediate(resolve))

  const snap = core.snapshot()
  assert.equal(snap.sessions.length, 2)
  assert.ok(snap.sessions.every(s => s.aggregated_state === 'stale' && s.root_reason === 'process_lost'))
  assert.ok(changes > changesBeforeTick, 'Async process_lost must invoke onChange')
})

test('serve pauses its 100ms tick timer when idle and resumes on first ingested frame', { timeout: 5000 }, async t => {
  let activeIntervals = 0
  let createdIntervals = 0
  const originalSetInterval = globalThis.setInterval
  const originalClearInterval = globalThis.clearInterval
  globalThis.setInterval = (...args) => {
    activeIntervals++
    createdIntervals++
    return originalSetInterval(...args)
  }
  globalThis.clearInterval = id => {
    if (id !== undefined) activeIntervals = Math.max(0, activeIntervals - 1)
    return originalClearInterval(id)
  }
  t.after(() => {
    globalThis.setInterval = originalSetInterval
    globalThis.clearInterval = originalClearInterval
  })

  const home = await mkdtemp('/tmp/agent-deck-idle-tick-')
  const path = home + '/ingest.sock'
  const parentInput = new PassThrough()
  const output = new PassThrough()
  const lines = createInterface({ input: output })[Symbol.asyncIterator]()
  const serving = serve({ path, parentInput, output })
  t.after(async () => {
    parentInput.end()
    await serving
    output.end()
    await rm(home, { recursive: true, force: true })
  })

  // Initial empty snapshot should NOT arm the 100ms tick interval.
  assert.deepEqual(JSON.parse((await lines.next()).value).sessions, [])
  assert.equal(createdIntervals, 0, 'Idle monitor with 0 instances must not arm 100ms tick timer')
  assert.equal(activeIntervals, 0)

  // Ingesting a live instance arms the tick timer.
  const socket = createConnection(path)
  t.after(() => socket.destroy())
  socket.write(JSON.stringify({
    protocol_version: '1.0',
    event_id: 'idle-wake-1',
    adapter_id: 'test-hook',
    harness: 'claude',
    source_kind: 'hook',
    occurred_at: new Date().toISOString(),
    type: 'turn.started',
    instance_id: 'claude:wake',
    payload: {},
  }) + '\n')

  const next = JSON.parse((await lines.next()).value)
  assert.equal(next.sessions.length, 1)
  assert.equal(activeIntervals, 1, 'Live instance must arm the tick timer')

  parentInput.end()
  await serving
  assert.equal(activeIntervals, 0, 'Shutdown must clear the tick timer')
})
