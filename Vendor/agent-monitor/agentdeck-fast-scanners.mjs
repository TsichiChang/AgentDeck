import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { readdir, realpath, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join, sep } from 'node:path'
import { promisify } from 'node:util'
import { parseLsofWriters } from './src/adapters/codex/scan.js'
import { profileDirectory } from './src/adapters/shared.js'

const runCommand = promisify(execFile)

// POSIX ERE matching only the native harness processes whose open FDs matter on Darwin:
// - `codex` / `codex-*` (CLI, T3 `codex app-server`, Codex Desktop `CodexCLI.app/.../codex`)
// - `antigravity` / `agy` (CLI & T3 ACP servers)
// - `claude` / `claude-*` (interactive & background Claude Code)
// Deliberately excludes Electron helpers like `Codex (Aperitif Renderer)` whose
// hundreds of graphics/IPC FDs otherwise bloat `lsof`.
const DARWIN_HARNESS_LSOF_PATTERN = '/^(codex($|[-._])|antigravity$|agy$|claude($|[-._]))/i'
const AGY_DATA_DIR_NAMES = ['antigravity-cli', 'antigravity', 'antigravity-ide']
const AGY_STAMP_ENTRIES = ['conversation_summaries.db', 'conversation_summaries.db-wal', 'conversations', 'daemon']
const CLAUDE_STAMP_ENTRIES = ['sessions', 'session-env', 'projects', 'teams', 'tasks', 'history.jsonl']
const DEFAULT_IDLE_BACKSTOP_MS = 60_000

async function runDarwinHarnessLsof(signal) {
  try {
    const { stdout } = await runCommand('/usr/sbin/lsof', [
      '-w', '-nP', '-a', '-u', String(process.getuid()),
      '-c', DARWIN_HARNESS_LSOF_PATTERN,
      '-F', 'pcafnlG',
    ], {
      signal,
      timeout: 4000,
      maxBuffer: 8 * 1024 * 1024,
      env: { LC_ALL: 'C', PATH: '/usr/sbin:/usr/bin:/bin' },
    })
    return stdout
  } catch (error) {
    // Darwin lsof exits with status 1 when zero matching processes exist or when
    // an unowned/exiting process cannot be inspected while still printing matches.
    if (error?.code === 1 && !error.killed && typeof error.stdout === 'string' && !error.stderr) {
      return error.stdout
    }
    throw error
  }
}

export function summarizeHarnessLsof(stdout) {
  let hasClaudeProcess = false
  let hasCodexProcess = false
  const agyPaths = []
  let currentCommand = ''

  for (const line of stdout.split(/\r?\n/)) {
    if (!line) continue
    const tag = line[0]
    const value = line.slice(1)
    if (tag === 'p') {
      currentCommand = ''
    } else if (tag === 'c') {
      currentCommand = value
      if (/^claude(?:$|[-._])/i.test(value)) hasClaudeProcess = true
      else if (/^codex(?:$|[-._])/i.test(value)) hasCodexProcess = true
    } else if (tag === 'n' && value.startsWith('/') && (currentCommand === 'antigravity' || currentCommand === 'agy')) {
      agyPaths.push(value)
    }
  }

  return { stdout, hasClaudeProcess, hasCodexProcess, agyPaths }
}

/**
 * Coalesces concurrent Darwin `lsof` scans across watchers (`codex`, `claude`, `agy`, `t3-agy`)
 * into a single filtered `lsof` invocation per scan window (~20 ms vs ~425 ms across 4 scanners).
 */
export function createDarwinHarnessProbe({
  ttlMs = 1500,
  now = Date.now,
  runLsof = runDarwinHarnessLsof,
} = {}) {
  let inFlight = null
  let cached = null

  async function query(signal) {
    const currentNow = now()
    if (cached && currentNow - cached.capturedAt < ttlMs) {
      return cached.value
    }
    if (!inFlight) {
      inFlight = (async () => {
        const stdout = await runLsof(signal)
        const value = summarizeHarnessLsof(stdout)
        cached = { value, capturedAt: now() }
        return value
      })().finally(() => {
        inFlight = null
      })
    }
    return inFlight
  }

  return {
    query,
    async queryStdout(signal) {
      return (await query(signal)).stdout
    },
  }
}

async function computePathStamps(paths) {
  const parts = await Promise.all(paths.map(async path => {
    try {
      const info = await stat(path)
      return `${path}:${Math.trunc(info.mtimeMs)}:${info.size}`
    } catch {
      return `${path}:missing`
    }
  }))
  return parts.join('|')
}

async function hasAnySessionEntries(sessionsDir) {
  try {
    const entries = await readdir(sessionsDir)
    return entries.some(name => !name.startsWith('.'))
  } catch {
    return false
  }
}

async function resolveRealPaths(paths) {
  const resolved = []
  for (const path of paths) {
    try {
      resolved.push(await realpath(path))
    } catch {
      // Directory does not exist yet.
    }
  }
  return resolved
}

function pathWithinAnyRoot(filePath, roots) {
  for (const root of roots) {
    if (filePath === root || filePath.startsWith(root + sep)) return true
  }
  return false
}

/**
 * Fast Codex scanner that reuses the shared Darwin `lsof` snapshot instead of running
 * an unfiltered full-system `lsof +d` across every process on the machine (~200 ms -> ~0 ms incremental).
 */
export function createFastCodexScanner({
  probe,
  home = profileDirectory('codex'),
  loadAdapter = () => import('./src/adapters/codex.js'),
} = {}) {
  let adapterPromise

  async function listWritersFromProbe(codexHome, signal) {
    const locksDir = join(codexHome, 'thread-writer-locks')
    try {
      const realLocksDir = await realpath(locksDir)
      const entries = await readdir(realLocksDir, { withFileTypes: true })
      const validLockFiles = new Set()
      for (const entry of entries) {
        if (entry.isFile() && !entry.name.startsWith('.') && entry.name.endsWith('.lock')) {
          validLockFiles.add(entry.name)
        }
      }
      if (validLockFiles.size === 0) return new Map()
      const snapshot = await probe.query(signal)
      if (!snapshot.hasCodexProcess) return new Map()
      return parseLsofWriters(snapshot.stdout, realLocksDir, validLockFiles)
    } catch {
      throw new Error(`Cannot read Codex writer locks in ${locksDir}`)
    }
  }

  return {
    harness: 'codex',
    async scan(options = {}) {
      adapterPromise ??= loadAdapter()
      const adapter = await adapterPromise
      return adapter.scan({
        ...options,
        home,
        listWriters: listWritersFromProbe,
      })
    },
  }
}

/**
 * Fast Claude scanner that skips spawning `claude agents --json --all` (~100 ms CPU)
 * when the previous scan succeeded with 0 sessions, no `claude` process is running,
 * `~/.claude/sessions` is empty, and watched Claude state timestamps are unchanged
 * (with a periodic safety backstop).
 */
export function createFastClaudeScanner({
  probe,
  configDir = profileDirectory('claude'),
  backstopMs = DEFAULT_IDLE_BACKSTOP_MS,
  now = Date.now,
  loadAdapter = () => import('./src/adapters/claude.js'),
} = {}) {
  let adapterPromise
  let lastCleanEmptyStamp = null
  let lastFullScanAt = 0

  const watchedPaths = [configDir, ...CLAUDE_STAMP_ENTRIES.map(name => join(configDir, name))]
  const sessionsDir = join(configDir, 'sessions')

  return {
    harness: 'claude',
    async scan(options = {}) {
      const hasPrevious = Array.isArray(options.previousSnapshots) && options.previousSnapshots.length > 0
      const currentNow = now()
      const canPreflight = !hasPrevious
        && lastCleanEmptyStamp !== null
        && existsSync(configDir)
        && (currentNow - lastFullScanAt) < backstopMs

      if (canPreflight) {
        try {
          const [snapshot, hasSessions, stamp] = await Promise.all([
            probe.query(options.signal),
            hasAnySessionEntries(sessionsDir),
            computePathStamps(watchedPaths),
          ])
          if (!snapshot.hasClaudeProcess && !hasSessions && stamp === lastCleanEmptyStamp) {
            return { snapshots: [], scope: 'full' }
          }
        } catch {
          // Fall through to full CLI scan if lightweight preflight fails.
        }
      }

      adapterPromise ??= loadAdapter()
      const adapter = await adapterPromise
      try {
        const result = await adapter.scan(options)
        const rows = Array.isArray(result) ? result : (result?.snapshots ?? [])
        lastFullScanAt = now()
        if (rows.length === 0 && existsSync(configDir)) {
          lastCleanEmptyStamp = await computePathStamps(watchedPaths)
        } else {
          lastCleanEmptyStamp = null
        }
        return result
      } catch (error) {
        lastCleanEmptyStamp = null
        throw error
      }
    },
  }
}

/**
 * Fast standalone AGY scanner that skips spawning `agy conversations list --limit 0` (~114 ms CPU)
 * when the previous scan succeeded with 0 sessions, no `antigravity`/`agy` process holds any
 * handle under `~/.gemini/antigravity*`, and none of the watched DB/WAL/directory timestamps changed
 * (with a periodic safety backstop).
 */
export function createFastAgyScanner({
  probe,
  home = profileDirectory('agy'),
  backstopMs = DEFAULT_IDLE_BACKSTOP_MS,
  now = Date.now,
  loadAdapter = () => import('./src/adapters/agy.js'),
} = {}) {
  let adapterPromise
  let lastCleanEmptyStamp = null
  let lastFullScanAt = 0

  const geminiDir = join(home, '.gemini')
  const candidateRoots = AGY_DATA_DIR_NAMES.map(name => join(geminiDir, name))
  const watchedPaths = [
    geminiDir,
    ...candidateRoots.flatMap(root => [root, ...AGY_STAMP_ENTRIES.map(name => join(root, name))]),
  ]

  return {
    harness: 'agy',
    async scan(options = {}) {
      const hasPrevious = Array.isArray(options.previousSnapshots) && options.previousSnapshots.length > 0
      const currentNow = now()
      const canPreflight = !hasPrevious
        && lastCleanEmptyStamp !== null
        && (currentNow - lastFullScanAt) < backstopMs

      if (canPreflight) {
        try {
          const [snapshot, realRoots, stamp] = await Promise.all([
            probe.query(options.signal),
            resolveRealPaths(candidateRoots),
            computePathStamps(watchedPaths),
          ])
          const hasStandaloneAgyOpen = realRoots.length > 0
            && snapshot.agyPaths.some(path => pathWithinAnyRoot(path, realRoots))
          if (!hasStandaloneAgyOpen && stamp === lastCleanEmptyStamp) {
            return { snapshots: [], scope: 'full' }
          }
        } catch {
          // Fall through to full CLI scan if lightweight preflight fails.
        }
      }

      adapterPromise ??= loadAdapter()
      const adapter = await adapterPromise
      try {
        const result = await adapter.scan(options)
        const rows = Array.isArray(result) ? result : (result?.snapshots ?? [])
        lastFullScanAt = now()
        if (rows.length === 0) {
          lastCleanEmptyStamp = await computePathStamps(watchedPaths)
        } else {
          lastCleanEmptyStamp = null
        }
        return result
      } catch (error) {
        lastCleanEmptyStamp = null
        throw error
      }
    },
  }
}

export function buildDarwinHostScanners({
  harnesses,
  t3AcpScan,
  scanIntervalMs = 5000,
  createT3AgyScanner,
  providersDir = join(process.env.T3CODE_HOME || join(homedir(), '.t3'), 'userdata/providers/antigravity'),
} = {}) {
  const ttlMs = Math.min(1500, Math.max(50, Math.floor(scanIntervalMs / 2)))
  const probe = createDarwinHarnessProbe({ ttlMs })
  const remainingHarnesses = []
  const scanners = []

  for (const harness of new Set(harnesses)) {
    if (harness === 'codex') {
      scanners.push(createFastCodexScanner({ probe }))
    } else if (harness === 'claude') {
      scanners.push(createFastClaudeScanner({ probe }))
    } else if (harness === 'agy') {
      scanners.push(createFastAgyScanner({ probe }))
      if (t3AcpScan && createT3AgyScanner) {
        scanners.push(createT3AgyScanner({
          providersDir,
          listFiles: signal => probe.queryStdout(signal),
        }))
      }
    } else {
      remainingHarnesses.push(harness)
    }
  }

  return { harnesses: remainingHarnesses, scanners, probe }
}
