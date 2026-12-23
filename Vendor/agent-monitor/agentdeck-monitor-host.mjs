#!/usr/bin/env node

import { HARNESSES, SCAN_HARNESSES } from './src/setup/constants.js'
import { serve } from './src/serve.js'

const SUPPORTED_SCAN_HARNESSES = new Set(SCAN_HARNESSES)

function parseDaemonArgs(args) {
  let path
  let scanIntervalMs
  let harnesses = [...SUPPORTED_SCAN_HARNESSES]

  for (let i = 0; i < args.length; i++) {
    const arg = args[i]
    if (arg === '--socket' && i + 1 < args.length) {
      path = args[++i]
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

  return { path, scanIntervalMs, harnesses }
}

async function runDaemon(args) {
  try {
    const options = parseDaemonArgs(args)
    if (options.harnesses.includes('agy')) {
      const { createT3AgyScanner } = await import('./agentdeck-t3-agy.mjs')
      options.scanners = [createT3AgyScanner()]
    }
    await serve({ ...options, parentInput: process.stdin })
  } catch (error) {
    const code = error?.code ?? 'LISTEN_FAILED'
    process.stderr.write(
      `${JSON.stringify({ agentdeck_error: code, message: error?.message ?? String(error) })}\n`,
    )
    process.exitCode = code === 'EADDRINUSE' ? 75 : 1
    return
  }
  // A slow external CLI scan must not outlive the parent pipe.
  process.exit(0)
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
  const { applyPlan, inspectAll, planSetup, planUninstall } = await import('./src/setup/index.js')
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
