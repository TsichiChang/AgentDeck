import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { EventEmitter, once } from 'node:events'
import { existsSync } from 'node:fs'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { createConnection } from 'node:net'
import { PassThrough } from 'node:stream'
import { createInterface } from 'node:readline'
import { test } from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { HARNESSES, SCAN_HARNESSES, serve } from '../../Vendor/agent-monitor/src/host.js'
import { sendOnce } from '../../Vendor/agent-monitor/src/transport.js'
import { apply as observeDSH } from '../../Vendor/agent-monitor/src/adapters/dsh.js'

// This test process writes only to the private sockets created below.
delete process.env.AGENT_MONITOR_DISABLED

const root = fileURLToPath(new URL('../../Vendor/agent-monitor/', import.meta.url))
const source = { harness: 'claude', adapter_id: 'test-watch', source_kind: 'poller' }

async function startMonitor(t, mode, claudeScript) {
  const home = await mkdtemp('/tmp/agent-deck-monitor-')
  const path = home + '/ingest.sock'
  if (claudeScript) await writeFile(home + '/claude', claudeScript, { mode: 0o700 })
  const args = mode === 'serve'
    ? ['bin/agent-monitor.js', 'serve']
    : ['agentdeck-monitor-host.mjs', 'daemon', '--socket', path,
      '--harnesses', claudeScript ? 'claude' : 'none', '--scan-interval-ms', '100']
  const child = spawn(process.execPath, args, {
    cwd: root,
    env: { HOME: home, PATH: home + ':/bin:/usr/bin', AGENT_MONITOR_SOCKET: mode === 'serve' ? path : undefined },
  })
  const exit = once(child, 'close')
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL')
    await exit
    await rm(home, { recursive: true, force: true })
  })
  let errors = ''
  child.stderr.on('data', chunk => { errors += chunk })
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
  async function next() {
    const { done, value } = await lines.next()
    assert(!done, 'Monitor exited early: ' + errors)
    return JSON.parse(value).sessions
  }
  assert.deepEqual(await next(), [])
  return {
    home, path, next,
    async stop() {
      if (mode === 'serve') child.kill('SIGTERM')
      else child.stdin.end()
      assert.deepEqual(await exit, [0, null], errors)
      assert(!existsSync(path))
    },
  }
}

for (const [profile, harness] of [['web', 'dsh'], ['desktop', 'dsh-desktop']]) {
  test('DSH ' + profile + ' reports without scanning', { timeout: 5000 }, async t => {
    assert(HARNESSES.includes(harness))
    assert(!SCAN_HARNESSES.includes(harness))
    const monitor = await startMonitor(t, 'daemon')
    const bus = new EventEmitter()
    const session = { id: 'session', header: { cwd: '/project' } }
    const previous = process.env.AGENT_MONITOR_SOCKET
    let dispose
    let stopReads
    const read = Promise.withResolvers()
    try {
      process.env.AGENT_MONITOR_SOCKET = monitor.path
      observeDSH({
        profileContext: { name: profile },
        inject(_, start) {
          start({
            sessionStatus: { async *follow() { yield await read.promise } },
            effect(start) { stopReads = start() },
          })
        },
        agents: { list: () => [{ id: session.id, session, status: 'running' }] },
        typertGateway: { getPendingRemoteEvents: () => [{ agentId: session.id, event: 'user-questions/request' }] },
        on: (name, fn) => bus.on(name, fn),
        effect(start) { dispose = start() },
      })
      const [waiting] = await monitor.next()
      assert.equal(waiting.session_id, harness + ':session')
      assert.equal(waiting.aggregated_state, 'waiting_input')
      assert.equal(waiting.root_reason, 'user_question')
      bus.emit('session/event', session, { type: 'turn/end', data: { turn: 1, reason: { kind: 'completed' } } })
      const [done] = await monitor.next()
      assert.equal(done.aggregated_state, 'finished')
      assert.equal(done.instances[0].lifecycle, 'alive')
      read.resolve({ type: 'changed', state: { sessionId: 'session', readTurn: 1, completedTurn: 1 } })
      const [acknowledged] = await monitor.next()
      assert.equal(acknowledged.instances[0].metadata.completion_read, true)
      assert.equal(acknowledged.instances[0].state_since, done.instances[0].state_since)
      const fork = { id: 'fork', header: { cwd: '/project', isSeeded: true } }
      const nested = { id: 'nested', header: { isSeeded: true, parentSession: fork.id } }
      const worker = { id: 'worker', header: { isSeeded: true, origin: 'subagent', parentSession: nested.id } }
      for (const child of [fork, nested, worker]) {
        bus.emit('agent/created', { agent: { id: child.id, session: child, status: 'idle' } })
      }
      let rows
      do { rows = await monitor.next() } while (!rows.some(row => row.instances.length === 2))
      const find = id => rows.find(row => row.session_id === harness + ':' + id)
      assert.equal(rows.length, 3)
      assert.equal(find('session').aggregated_state, 'finished')
      assert.equal(find('fork').aggregated_state, 'idle')
      assert.equal(find('fork').instances[0].role, 'fork')
      const tree = find('nested').instances
      assert.equal(tree.find(i => i.instance_id === harness + ':nested').forked_from, harness + ':fork')
      assert.equal(tree.find(i => i.instance_id === harness + ':worker').parent_instance_id, harness + ':nested')
    } finally {
      if (previous === undefined) delete process.env.AGENT_MONITOR_SOCKET
      else process.env.AGENT_MONITOR_SOCKET = previous
      stopReads?.()
      await dispose?.()
    }
    await monitor.stop()
  })
}

for (const mode of ['serve', 'daemon']) {
  test(mode + ' publishes a scan together and keeps live turn transitions separate', { timeout: 5000 }, async t => {
    const monitor = await startMonitor(t, mode)
    const batch = { sync_id: 'batch', reason: 'bootstrap', scope: 'full' }
    const rows = Array.from({ length: 24 }, (_, i) => ({
      type: 'state.snapshot', instance_id: 'claude:' + i,
      payload: { primary_state: 'idle', lifecycle: 'alive', sync_id: batch.sync_id },
    }))
    await sendOnce(source, [
      { type: 'adapter.sync_start', payload: batch },
      ...rows,
      { type: 'adapter.sync_end', payload: { ...batch, snapshot_count: rows.length } },
    ], { path: monitor.path, timeoutMs: 200 })
    assert.equal((await monitor.next()).length, rows.length)

    await sendOnce({ ...source, source_kind: 'hook', adapter_id: 'test-hook' }, [
      { type: 'turn.started', instance_id: 'claude:0', payload: {} },
      { type: 'turn.ended', instance_id: 'claude:0', payload: {} },
    ], { path: monitor.path, timeoutMs: 200 })
    assert.equal((await monitor.next())[0].aggregated_state, 'working')
    assert.equal((await monitor.next())[0].aggregated_state, 'finished')
    await monitor.stop()
  })
}

test('serve displays a confirmed session before sync_end or a timer tick', { timeout: 3000 }, async t => {
  t.mock.timers.enable({ apis: ['setInterval'] })
  const home = await mkdtemp('/tmp/agent-slow-scan-')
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
  assert.deepEqual(JSON.parse((await lines.next()).value).sessions, [])
  const socket = createConnection(path)
  t.after(() => socket.destroy())
  const batch = { sync_id: 'slow', reason: 'bootstrap', scope: 'full' }
  const frames = [
    { type: 'adapter.sync_start', payload: batch },
    { type: 'state.snapshot', instance_id: 'claude:first',
      payload: { primary_state: 'idle', lifecycle: 'alive', sync_id: batch.sync_id } },
  ]
  for (const frame of frames) {
    socket.write(JSON.stringify({
      ...source, ...frame, protocol_version: '1.0', event_id: frame.type, occurred_at: new Date().toISOString(),
    }) + '\n')
  }
  const { sessions } = JSON.parse((await lines.next()).value)
  assert.equal(sessions[0].root_instance_id, 'claude:first')
})

test('embedded watcher retries startup and a failed scan without clearing live sessions', { timeout: 5000 }, async t => {
  const rows = status => JSON.stringify(['one', 'two'].map(sessionId => ({ kind: 'interactive', sessionId, status })))
  const monitor = await startMonitor(t, 'daemon', `#!/bin/sh
if [ ! -e "$HOME/started" ]; then touch "$HOME/started"; exit 1; fi
if [ ! -e "$HOME/working" ]; then touch "$HOME/working"; echo '${rows('busy')}'; exit; fi
if [ ! -e "$HOME/gap" ]; then touch "$HOME/gap"; echo 'incomplete listing'; exit; fi
echo '${rows('waiting')}'
`)
  assert.deepEqual((await monitor.next()).map(row => row.aggregated_state), ['working', 'working'])
  assert.deepEqual((await monitor.next()).map(row => row.aggregated_state), ['waiting_input', 'waiting_input'])
  await monitor.stop()
})

test('a blocked consumer receives only the latest snapshot on drain', { timeout: 5000 }, async t => {
  const home = await mkdtemp('/tmp/agent-deck-output-')
  const path = home + '/ingest.sock'
  const parentInput = new PassThrough()
  const output = new EventEmitter()
  const seen = []
  const ready = Promise.withResolvers()
  output.write = line => {
    seen.push(JSON.parse(line).sessions)
    ready.resolve()
    return false
  }
  const serving = serve({ path, parentInput, output })
  t.after(async () => {
    parentInput.end()
    await serving
    await rm(home, { recursive: true, force: true })
  })
  await Promise.race([ready.promise, serving])
  const socket = createConnection(path)
  const closed = once(socket, 'close')
  const lines = ['turn.started', 'turn.ended'].map(type => JSON.stringify({
    ...source, protocol_version: '1.0', event_id: type, type, instance_id: 'claude:1',
    occurred_at: new Date().toISOString(), payload: {},
  }))
  socket.end(lines.join('\n') + '\n')
  await closed
  assert.deepEqual(seen, [[]])
  output.emit('drain')
  assert.equal(seen.length, 2)
  assert.equal(seen[1][0].aggregated_state, 'finished')
  parentInput.end()
  await serving
  assert.equal(output.listenerCount('drain'), 0)
  assert(!existsSync(path))
})

test('parent EOF cancels an in-flight CLI scan', { timeout: 5000 }, async t => {
  const monitor = await startMonitor(t, 'daemon', '#!/bin/sh\necho $$ > "$HOME/pid"\nexec /bin/sleep 6\n')
  const pidFile = monitor.home + '/pid'
  let pid
  while (!pid) {
    await delay(10, undefined, { signal: t.signal })
    if (existsSync(pidFile)) pid = Number(await readFile(pidFile, 'utf8'))
  }
  await monitor.stop()
  assert.throws(() => process.kill(pid, 0), { code: 'ESRCH' })
})

test('a second embedded monitor reports an occupied socket and leaves its owner running', { timeout: 5000 }, async t => {
  const owner = await startMonitor(t, 'daemon')
  const other = spawn(process.execPath, [
    'agentdeck-monitor-host.mjs', 'daemon', '--socket', owner.path, '--harnesses', 'none',
  ], { cwd: root, env: { HOME: owner.home }, timeout: 2500 })
  let error = ''
  other.stderr.on('data', chunk => { error += chunk })
  assert.deepEqual(await once(other, 'close'), [75, null])
  assert.equal(JSON.parse(error).agentdeck_error, 'EADDRINUSE')
  await sendOnce(source, [{ type: 'turn.started', instance_id: 'claude:alive', payload: {} }], { path: owner.path })
  assert.equal((await owner.next())[0].aggregated_state, 'working')
  await owner.stop()
})

test('CLI scan groups its snapshots and watch still reports initial failures', { timeout: 5000 }, async t => {
  const monitor = await startMonitor(t, 'serve')
  const rows = ['a', 'b', 'c'].map(sessionId => ({ kind: 'interactive', sessionId, status: 'busy' }))
  const command = monitor.home + '/claude'
  const env = { HOME: monitor.home, PATH: monitor.home + ':/bin:/usr/bin', AGENT_MONITOR_SOCKET: monitor.path }
  await writeFile(command, `#!/bin/sh\necho '${JSON.stringify(rows)}'\n`, { mode: 0o700 })
  const run = async action => {
    const child = spawn(process.execPath, ['bin/agent-monitor.js', action, 'claude'], { cwd: root, env, timeout: 2500 })
    let error = ''
    child.stderr.on('data', chunk => { error += chunk })
    return { exit: await once(child, 'close'), error }
  }
  const scan = await run('scan')
  assert.deepEqual(scan.exit, [0, null], scan.error)
  assert.equal((await monitor.next()).length, 3)
  await writeFile(command, '#!/bin/sh\nexit 1\n')
  const watch = await run('watch')
  assert.deepEqual(watch.exit, [1, null])
  assert.match(watch.error, /Cannot read claude/)
  await monitor.stop()
})

test('an already closed parent cannot leave an orphaned listener', { timeout: 3000 }, async t => {
  const home = await mkdtemp('/tmp/agent-deck-closed-')
  const path = home + '/ingest.sock'
  const parentInput = new PassThrough()
  parentInput.resume()
  const closed = once(parentInput, 'close')
  parentInput.end()
  await closed
  const output = new PassThrough()
  const serving = serve({ path, parentInput, output })
  t.after(async () => {
    parentInput.emit('close')
    await serving
    await rm(home, { recursive: true, force: true })
  })
  const stopped = await Promise.race([serving.then(() => true), delay(500, false, { ref: false })])
  assert.equal(stopped, true)
  assert(!existsSync(path))
  assert.equal(output.readableLength, 0)
})

test('daemon accepts --no-t3-acp and AGENTDECK_T3_ACP_SCAN=0 to disable T3 ACP scanning cleanly', { timeout: 5000 }, async t => {
  for (const variant of [
    { extraArgs: ['--no-t3-acp'], extraEnv: {} },
    { extraArgs: [], extraEnv: { AGENTDECK_T3_ACP_SCAN: '0' } },
  ]) {
    const home = await mkdtemp('/tmp/agent-deck-t3-gate-')
    const path = home + '/ingest.sock'
    const child = spawn(process.execPath, [
      'agentdeck-monitor-host.mjs', 'daemon', '--socket', path,
      '--harnesses', 'agy', '--scan-interval-ms', '200', ...variant.extraArgs,
    ], {
      cwd: root,
      env: { HOME: home, PATH: '/bin:/usr/bin', T3CODE_HOME: home + '/t3', ...variant.extraEnv },
    })
    const exit = once(child, 'close')
    let stderr = ''
    child.stderr.on('data', chunk => { stderr += chunk })
    t.after(async () => {
      if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL')
      await exit
      await rm(home, { recursive: true, force: true })
    })
    const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
    const first = await lines.next()
    assert(!first.done, 'Daemon exited early: ' + stderr)
    assert.deepEqual(JSON.parse(first.value).sessions, [])
    child.stdin.end()
    assert.deepEqual(await exit, [0, null], stderr)
  }
})

test('setup-rpc redacts DSH profile secrets across inspect, plan and apply', { timeout: 5000 }, async t => {
  const home = await mkdtemp('/tmp/agent-deck-rpc-')
  t.after(() => rm(home, { recursive: true, force: true }))
  const dshDir = home + '/.dsh/profiles/web'
  const { mkdir } = await import('node:fs/promises')
  await mkdir(dshDir, { recursive: true })
  await writeFile(dshDir + '/cordis.patch.yml', '- id: auth\n  token: "SUPER_SECRET_TOKEN"\n', { mode: 0o600 })

  const callRpc = async request => {
    const child = spawn(process.execPath, ['agentdeck-monitor-host.mjs', 'setup-rpc'], {
      cwd: root,
      env: { HOME: home, PATH: '/bin:/usr/bin' },
    })
    let out = ''
    let err = ''
    child.stdout.on('data', c => { out += c })
    child.stderr.on('data', c => { err += c })
    child.stdin.end(JSON.stringify(request))
    const [code] = await once(child, 'close')
    assert.equal(code, 0, err)
    assert.doesNotMatch(out, /SUPER_SECRET_TOKEN/)
    return JSON.parse(out)
  }

  const base = { homeDir: home, repoDir: root, pathEnv: '', isolateEnv: true, harnesses: ['dsh'] }
  const plan = await callRpc({ ...base, action: 'plan-setup' })
  assert.equal(plan.hasChanges, true)
  assert.equal(plan.files[0].content, undefined)
  const applied = await callRpc({ ...base, action: 'apply-setup' })
  assert.equal(applied.inspection.harnesses[0].status, 'installed')
  const removed = await callRpc({ ...base, action: 'apply-uninstall' })
  assert.equal(removed.inspection.harnesses[0].status, 'not_installed')
  assert.match(await readFile(dshDir + '/cordis.patch.yml', 'utf8'), /SUPER_SECRET_TOKEN/)
})
