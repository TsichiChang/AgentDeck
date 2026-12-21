#!/usr/bin/env node

import { hash } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'
import { MonitorCore } from './src/core.js'
import { probeProcess } from './src/process.js'
import { createPersistent, listen, socketPath } from './src/transport.js'
import { profileDirectory } from './src/adapters/profile.js'
import {
  applyPlan,
  checkRepoDependencies,
  HARNESSES,
  inspectAll,
  planSetup,
  planUninstall,
} from './src/setup/index.js'

const SUPPORTED_SCAN_HARNESSES = new Set(['claude', 'codex', 'agy'])

function parseDaemonArgs(args) {
  let customSocketPath
  let scanIntervalMs = 5000
  let harnesses = ['claude', 'codex', 'agy']

  for (let i = 0; i < args.length; i++) {
    const arg = args[i]
    if (arg === '--socket' && i + 1 < args.length) {
      customSocketPath = args[++i]
    } else if (arg === '--scan-interval-ms' && i + 1 < args.length) {
      const parsed = Number.parseInt(args[++i], 10)
      if (Number.isFinite(parsed) && parsed >= 100) scanIntervalMs = parsed
    } else if (arg === '--harnesses' && i + 1 < args.length) {
      const raw = args[++i].trim()
      if (!raw || raw === 'none') {
        harnesses = []
      } else {
        harnesses = raw
          .split(',')
          .map(s => s.trim())
          .filter(s => SUPPORTED_SCAN_HARNESSES.has(s))
      }
    }
  }

  return { customSocketPath, scanIntervalMs, harnesses }
}

async function startResilientWatcher(harness, { path, scanIntervalMs, signal, activeConnections }) {
  let adapter
  try {
    adapter = await import(`./src/adapters/${harness}.js`)
  } catch {
    return
  }

  let connection = null
  let current = undefined

  async function scanMessages() {
    const started = new Date().toISOString()
    const rows = await adapter.scan()
    return rows.map(message => ({ ...message, occurred_at: message.occurred_at ?? started }))
  }

  async function step() {
    if (signal.aborted) return
    try {
      const next = await scanMessages()
      if (signal.aborted) return
      current = next
      if (!connection) {
        const profileDir = profileDirectory(harness)
        const source = {
          harness,
          adapter_id: `${harness}-watch-${hash('sha256', profileDir).slice(0, 16)}`,
          source_kind: 'poller',
        }
        connection = createPersistent(source, {
          path,
          snapshots: () => current,
          canHeartbeat: () => current !== undefined,
        })
        activeConnections.add(connection)
      } else {
        connection.sync(current)
      }
    } catch (error) {
      if (!connection) {
        // Initial scan failed (CLI not installed or state DB not initialized yet):
        // do not open a persistent lease or emit a false empty full sync batch.
        return
      }
      const previous = current?.find(message => message.instance_id === error?.unreadableTurn)
      current = undefined
      if (previous) {
        const blind_spots = [...(previous.payload.blind_spots ?? []), 'turn_boundary']
        const payload = { ...previous.payload, confidence: 'inferred', blind_spots }
        connection.sync([{ ...previous, payload }], 'partial')
      }
    }
  }

  await step()
  while (!signal.aborted) {
    try {
      await delay(scanIntervalMs, undefined, { signal })
    } catch {
      break
    }
    await step()
  }
}

async function runDaemon(args) {
  const { customSocketPath, scanIntervalMs, harnesses } = parseDaemonArgs(args)
  if (customSocketPath) {
    process.env.AGENT_MONITOR_SOCKET = customSocketPath
  }
  const resolvedSocketPath = customSocketPath || socketPath()

  const core = new MonitorCore({ probe: probeProcess })
  let previous
  let blocked = false

  function publish() {
    if (blocked || previous === core.revision) return
    previous = core.revision
    if (!process.stdout.write(`${JSON.stringify(core.snapshot())}\n`)) {
      blocked = true
      process.stdout.once('drain', () => {
        blocked = false
        publish()
      })
    }
  }

  let endpoint
  try {
    endpoint = await listen(
      {
        ingest(frame, id) {
          core.ingest(frame, id)
          publish()
        },
        eof(id) {
          core.eof(id)
          publish()
        },
        record(counter) {
          core.record(counter)
        },
      },
      customSocketPath ? { path: customSocketPath } : {},
    )
  } catch (error) {
    const code = error?.code ?? 'LISTEN_FAILED'
    process.stderr.write(
      `${JSON.stringify({ agentdeck_error: code, message: error?.message ?? String(error) })}\n`,
    )
    process.exit(code === 'EADDRINUSE' ? 75 : 1)
  }

  const tickTimer = setInterval(() => {
    core.tick()
    publish()
  }, 100)

  const abortController = new AbortController()
  const activeConnections = new Set()

  let closing
  async function stop() {
    if (closing) return closing
    closing = (async () => {
      abortController.abort()
      clearInterval(tickTimer)
      if (activeConnections.size > 0) {
        await Promise.race([
          Promise.allSettled(Array.from(activeConnections, conn => conn.close())),
          delay(120),
        ])
      }
      await endpoint.close()
      process.exit(0)
    })()
    return closing
  }

  // Dual-layer teardown: explicit SIGTERM/SIGINT + parent stdin pipe EOF lifeline
  process.once('SIGINT', () => void stop())
  process.once('SIGTERM', () => void stop())
  process.stdout.once('error', () => void stop())
  process.stdin.resume()
  process.stdin.once('end', () => void stop())
  process.stdin.once('close', () => void stop())
  process.stdin.on('error', () => void stop())

  publish()

  for (const harness of harnesses) {
    void startResilientWatcher(harness, {
      path: resolvedSocketPath,
      scanIntervalMs,
      signal: abortController.signal,
      activeConnections,
    })
  }
}

async function readStdinText() {
  let raw = ''
  process.stdin.setEncoding('utf8')
  for await (const chunk of process.stdin) {
    raw += chunk
  }
  return raw
}

function buildSetupOptions(request) {
  const homeDir = request.homeDir || undefined
  const pathEnv = request.pathEnv ?? process.env.PATH ?? ''
  const repoDir = request.repoDir || undefined
  const nodePath = request.nodePath || process.execPath
  const bunPath = request.bunPath === undefined ? undefined : request.bunPath
  const harnesses = Array.isArray(request.harnesses) && request.harnesses.length > 0
    ? request.harnesses
    : HARNESSES
  const runtime = request.runtime || 'node'
  const sync = Boolean(request.sync)

  const env = request.isolateEnv
    ? {
      HOME: homeDir ?? process.env.HOME ?? '',
      PATH: pathEnv,
    }
    : {
      ...process.env,
      ...(homeDir ? { HOME: homeDir } : {}),
      PATH: pathEnv,
    }

  return {
    env,
    homeDir,
    pathEnv,
    repoDir,
    nodePath,
    bunPath,
    harnesses,
    runtime,
    sync,
  }
}

async function runSetupRpc() {
  const raw = await readStdinText()
  const request = raw.trim() ? JSON.parse(raw) : {}
  const options = buildSetupOptions(request)

  switch (request.action) {
    case 'inspect': {
      const report = await inspectAll(options)
      process.stdout.write(`${JSON.stringify(report)}\n`)
      return
    }
    case 'plan-setup': {
      const plan = await planSetup(options)
      process.stdout.write(`${JSON.stringify(plan)}\n`)
      return
    }
    case 'apply-setup': {
      const plan = await planSetup(options)
      const applied = await applyPlan(plan, { dryRun: false, homeDir: options.homeDir })
      const inspection = await inspectAll(options)
      process.stdout.write(`${JSON.stringify({ plan, applied, inspection })}\n`)
      return
    }
    case 'plan-uninstall': {
      const plan = await planUninstall(options)
      process.stdout.write(`${JSON.stringify(plan)}\n`)
      return
    }
    case 'apply-uninstall': {
      const plan = await planUninstall(options)
      const applied = await applyPlan(plan, { dryRun: false, homeDir: options.homeDir })
      const inspection = await inspectAll(options)
      process.stdout.write(`${JSON.stringify({ plan, applied, inspection })}\n`)
      return
    }
    default:
      throw new Error(`Unsupported setup-rpc action "${request.action}"`)
  }
}

const [mode, ...rest] = process.argv.slice(2)
try {
  if (mode === 'daemon') {
    await runDaemon(rest)
  } else if (mode === 'setup-rpc') {
    await runSetupRpc()
  } else {
    throw new Error('Usage: agentdeck-monitor-host.mjs <daemon|setup-rpc> [options]')
  }
} catch (error) {
  process.stderr.write(`${error?.message ?? String(error)}\n`)
  process.exitCode = 1
}
