/**
 * Zero-patch Windows native notification helper (Node host side).
 *
 * Spawns a single hidden PowerShell worker speaking JSON lines over stdin to
 * deliver native Windows Toast notifications (click launches dsh://open to
 * focus the window), taskbar flashing (FlashWindowEx), and taskbar overlay
 * digit badges (ITaskbarList3::SetOverlayIcon) — with zero app.asar patches
 * and no manual .cmd step required after installation.
 *
 * Non-Windows platforms get a no-op stub.
 */
import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const HELPER_PATH = join(dirname(fileURLToPath(import.meta.url)), 'windows-helper.ps1')

function createNoopNotifier() {
  return {
    enabled: false,
    toast() {},
    flash() {},
    setBadge() {},
    clearBadge() {},
    dispose() {},
  }
}

export function createWindowsNotifier(options = {}) {
  if (process.platform !== 'win32' || !existsSync(HELPER_PATH)) {
    return createNoopNotifier()
  }

  const onForeground = typeof options.onForeground === 'function' ? options.onForeground : null
  let child = null
  let disposed = false
  let restartAttempts = 0
  let stdoutBuf = ''
  const MAX_RESTARTS = 3

  function ensureChild() {
    if (disposed) return null
    if (child && child.exitCode === null && !child.killed) return child
    if (restartAttempts >= MAX_RESTARTS) return null
    restartAttempts += 1
    try {
      const proc = spawn(
        'powershell.exe',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', HELPER_PATH],
        {
          stdio: ['pipe', 'pipe', 'pipe'],
          windowsHide: true,
        },
      )
      proc.stdout?.on('data', (chunk) => {
        stdoutBuf += chunk.toString('utf8')
        let nl
        while ((nl = stdoutBuf.indexOf('\n')) !== -1) {
          const line = stdoutBuf.slice(0, nl).trim()
          stdoutBuf = stdoutBuf.slice(nl + 1)
          if (!line) continue
          try {
            const evt = JSON.parse(line)
            if (evt && evt.event === 'foreground' && onForeground) onForeground()
          } catch {}
        }
      })
      proc.stderr?.on('data', (chunk) => {
        const msg = chunk.toString('utf8').trim()
        if (msg) console.warn('[attention-notifier:win]', msg)
      })
      proc.on('error', (error) => {
        console.warn('[attention-notifier:win] helper error:', error.message)
      })
      proc.on('exit', () => {
        if (child === proc) child = null
      })
      // Reset restart counter once the worker survives briefly.
      setTimeout(() => {
        if (child === proc && proc.exitCode === null) restartAttempts = 0
      }, 10000).unref?.()
      proc.unref?.()
      child = proc
      return proc
    } catch (error) {
      console.warn('[attention-notifier:win] spawn failed:', error.message)
      return null
    }
  }

  function send(payload) {
    const proc = ensureChild()
    if (!proc || !proc.stdin || proc.stdin.destroyed) return
    try {
      proc.stdin.write(JSON.stringify(payload) + '\n')
    } catch (error) {
      console.warn('[attention-notifier:win] write failed:', error.message)
    }
  }

  return {
    enabled: true,
    toast(title, body, tag, onlyWhenBackground = true) {
      send({ op: 'toast', title: String(title || 'DeepSeek Harness'), body: String(body || ''), tag: String(tag || ''), onlyWhenBackground: Boolean(onlyWhenBackground) })
    },
    flash(on) {
      send({ op: 'flash', on: Boolean(on) })
    },
    setBadge(count, kind) {
      send({ op: 'badge', count: Number(count) || 0, kind: kind || 'done' })
    },
    clearBadge() {
      send({ op: 'clearBadge' })
    },
    dispose() {
      if (disposed) return
      disposed = true
      const proc = child
      child = null
      if (!proc) return
      try {
        if (proc.stdin && !proc.stdin.destroyed) {
          proc.stdin.write('{"op":"quit"}\n')
          proc.stdin.end()
        }
      } catch {}
      setTimeout(() => {
        try {
          if (proc.exitCode === null && !proc.killed) proc.kill()
        } catch {}
      }, 500).unref?.()
    },
  }
}
