import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { realpath } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join, relative } from 'node:path'
import { promisify } from 'node:util'

const runCommand = promisify(execFile)

// A T3 ACP process uses its own data directory. The ordinary agy CLI does
// not list its conversations, and a saved RUNNING row alone can be obsolete.
async function listAgyFiles(signal) {
  try {
    const { stdout } = await runCommand('/usr/sbin/lsof', [
      '-w', '-nP', '-F', 'pcn', '-a', '-u', String(process.getuid()), '-c', '/^(antigravity|agy)$/',
    ], { signal, timeout: 4000, maxBuffer: 8 * 1024 * 1024, env: { LC_ALL: 'C', PATH: '/usr/sbin:/usr/bin:/bin' } })
    return stdout
  } catch (error) {
    if (error.code === 1 && !error.killed && !error.stderr) return error.stdout
    throw new Error('Cannot inspect Antigravity processes')
  }
}

function openConversations(files, base) {
  const profiles = new Map()
  for (const group of files.split(/^p\d+\n/m).slice(1)) {
    if (!/^c(?:antigravity|agy)\n/.test(group)) continue
    const indexed = new Set()
    const opened = new Map()
    for (const line of group.split('\n')) {
      if (!line.startsWith('n/')) continue
      const path = relative(base, line.slice(1))
      const match = /^([\w-]+)\/antigravity-acp\/(?:conversation_summaries\.db|conversations\/([\w-]+)\.db)$/.exec(path)
      if (!match) continue
      const [, profile, id] = match
      const root = join(base, profile, 'antigravity-acp')
      if (!id) indexed.add(root)
      else {
        if (!opened.has(root)) opened.set(root, new Set())
        opened.get(root).add(id)
      }
    }
    for (const [root, ids] of opened) {
      if (!indexed.has(root)) continue
      if (!profiles.has(root)) profiles.set(root, new Set())
      for (const id of ids) profiles.get(root).add(id)
    }
  }
  return profiles
}

export function createT3AgyScanner({
  providersDir = join(process.env.T3CODE_HOME || join(homedir(), '.t3'), 'userdata/providers/antigravity'),
  listFiles = listAgyFiles,
} = {}) {
  return {
    harness: 'agy',
    profile: providersDir,
    async scan({ signal, onIncomplete } = {}) {
      if (!existsSync(providersDir)) return { snapshots: [], scope: 'full' }
      const scannedAt = new Date().toISOString()
      const base = await realpath(providersDir)
      const profiles = openConversations(await listFiles(signal), base)
      if (!profiles.size) return { snapshots: [], scope: 'full' }
      const { readAgyConversationSnapshots } = await import('./src/host.js')
      const snapshots = []
      let incomplete = false
      const markIncomplete = () => {
        incomplete = true
        onIncomplete?.()
      }
      for (const [root, ids] of profiles) {
        let rows
        try {
          rows = await readAgyConversationSnapshots(root, ids, scannedAt, markIncomplete)
        } catch (error) {
          if (!onIncomplete) throw error
          markIncomplete()
          continue
        }
        if (rows.size !== ids.size) markIncomplete()
        for (const snapshot of rows.values()) {
          // ACP retains handles to completed subagents after their turn ends.
          const { lifecycle, topology, primary_state } = snapshot.payload
          if (lifecycle !== 'alive' || (topology?.parent_instance_id && primary_state !== 'working')) continue
          snapshots.push(snapshot)
        }
      }
      return { snapshots, scope: incomplete ? 'partial' : 'full' }
    },
  }
}
