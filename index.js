/**
 * Attention Notifier — Host half.
 *
 * Registers the `attention` session projection that folds the durable log into a
 * tiny per-session state the Client uses to decide notifications:
 *
 *   waiting-approval  an `approval/asked` without its `approval/decided` pair
 *   waiting-answer    an `ask_user_question` still awaiting the user's answer
 *                     (timed or blocking schema), or `turn/end` with
 *                     `reason.kind === 'blocked'` (agent parked on the user)
 *   running           an open turn (`turn/start` not yet closed)
 *   idle              turn closed; `lastEnd.kind` tells `completed` from other ends
 *
 * Event vocabulary is the canonical SessionEventMap shipped with dsh
 * (verified against @deepseek-ai/dsh-user-approval, dsh-agent-loop append site,
 * and dsh-session known-event-types):
 *   turn/start {turn} / turn/end {turn, reason:{kind}}
 *   approval/asked {id, toolName, callId?, reason?} / approval/decided {id, outcome}
 *
 * The fold itself lives in ./fold.js (zero imports, unit-tested by test/fold.test.js).
 * The Config gates what the wire view exposes, so turning a kind off means the
 * Client never sees it. User-tunable in the profile's cordis.patch.yml row.
 *
 * @module @local/dsh-attention-notifier
 */
// Dual schema layers (verified against v44.0.0 app.asar, e.g. dsh-session's
// turnBoundaryProjectionDefinition): projection stateSchema/viewSchema are
// zod, while plugin Config is schemastery (cordis config layer).
import schemastery from '@deepseek-ai/schemastery'
import { z } from 'zod'
import { applyAttentionEvent, attentionView, initialAttentionState } from './fold.js'
import { createWindowsNotifier } from './windows-native.js'

const approvalItem = z.object({
  id: z.string(),
  toolName: z.string(),
}).strict()

const questionItem = z.object({
  callId: z.string(),
}).strict()

const stateSchema = z.object({
  openTurn: z.boolean(),
  pendingApprovals: z.array(approvalItem),
  openQuestions: z.array(questionItem),
  lastEnd: z.object({
    turn: z.number().int().nonnegative(),
    kind: z.string(),
  }).nullable(),
}).strict()

const viewSchema = z.object({
  phase: z.enum(['idle', 'running', 'waiting-approval', 'waiting-answer']),
  openApprovals: z.number().int().nonnegative(),
  lastEnd: z.object({ turn: z.number(), kind: z.string() }).nullable(),
}).strict()

/**
 * Build the projection definition gated by the plugin config.
 * @param config - resolved row config from cordis.patch.yml
 */
export function makeAttentionProjection(config) {
  return {
    key: 'attention',
    stateSchema,
    init: () => initialAttentionState(),
    /** Pure, synchronous fold. Returns the same reference for ignored events. */
    apply: (state, event) => applyAttentionEvent(state, event),
    wire: { viewSchema, view: state => attentionView(state, config) },
    stateVersion: 2,
  }
}

export const inject = ['sessionProjections']

export const Config = schemastery.object({
  notifyApproval: schemastery.boolean().default(true),
  notifyQuestion: schemastery.boolean().default(true),
  notifyCompletion: schemastery.boolean().default(true),
  notifyFailedTurn: schemastery.boolean().default(true),
  windowsNative: schemastery.boolean().default(true),
})

function isZhLocale() {
  try {
    const lang = process.env.LANG || Intl.DateTimeFormat().resolvedOptions().locale || ''
    return /^zh\b/i.test(lang)
  } catch {
    return false
  }
}

function resolveSessionTitle(ctx, session, id, zh) {
  try {
    const titleState = ctx.sessionProjections.stateOf(session, 'title')
    if (typeof titleState === 'string' && titleState.trim()) return titleState.trim()
    if (titleState && typeof titleState.title === 'string' && titleState.title.trim()) return titleState.title.trim()
  } catch {}
  return (zh ? '会话 ' : 'session ') + id.slice(0, 6)
}

function attachWindowsHostNotifier(ctx, config) {
  if (process.platform !== 'win32' || config.windowsNative === false) return
  let resetOnForeground = () => {}
  const notifier = createWindowsNotifier({ onForeground: () => resetOnForeground() })
  if (!notifier.enabled) return

  const zh = isZhLocale()
  const TEXT = {
    approval: zh ? '等待你的批准' : 'Needs your approval',
    answer: zh ? '需要你回答问题' : 'Your answer is needed',
    completed: zh ? '任务已完成' : 'Task completed',
    doneTitle: 'DeepSeek Harness',
    completedMany: zh ? (n => `${n} 个任务已完成`) : (n => `${n} tasks completed`),
  }

  const DEDUPE_MS = 2000
  const BURST_WINDOW_MS = 10000
  const AGGREGATE_AFTER = 4
  const BOOT_GRACE_MS = 15000

  const last = new Map()         // sessionId -> { phase, lastEndTurn }
  const bootSeeded = new Set()   // first sighting per session only seeds state
  const fired = new Map()        // dedupeKey -> timestamp
  const completions = []
  const bootAt = Date.now()
  let prevWaitingTotal = 0
  let pulseCount = 0
  let ackedWaiting = false       // cleared on foreground focus until a new event arrives
  let lastBadge = { count: 0, kind: 'done' }

  resetOnForeground = () => {
    pulseCount = 0
    ackedWaiting = true
    prevWaitingTotal = 0
    lastBadge = { count: 0, kind: 'done' }
  }

  const oncePer = (key) => {
    const now = Date.now()
    if (now - (fired.get(key) ?? 0) < DEDUPE_MS) return false
    fired.set(key, now)
    return true
  }

  const syncBadge = () => {
    let waitingApproval = 0
    let waitingAnswer = 0
    for (const s of last.values()) {
      if (s.phase === 'waiting-approval') waitingApproval += 1
      else if (s.phase === 'waiting-answer') waitingAnswer += 1
    }
    const waiting = waitingApproval + waitingAnswer
    if (waiting === 0) ackedWaiting = false
    if (!ackedWaiting && waiting > 0 && prevWaitingTotal === 0) {
      notifier.flash(true)
    }
    prevWaitingTotal = waiting
    if (!ackedWaiting && waiting > 0) {
      pulseCount = 0
      const kind = waitingApproval > 0 ? 'alert' : 'answer'
      if (lastBadge.count !== waiting || lastBadge.kind !== kind) {
        lastBadge = { count: waiting, kind }
        notifier.setBadge(waiting, kind)
      }
    } else if (pulseCount > 0) {
      if (lastBadge.count !== pulseCount || lastBadge.kind !== 'done') {
        lastBadge = { count: pulseCount, kind: 'done' }
        notifier.setBadge(pulseCount, 'done')
      }
    } else if (lastBadge.count > 0) {
      lastBadge = { count: 0, kind: 'done' }
      notifier.clearBadge()
    }
  }

  if (typeof ctx.sessionProjections.onChanged !== 'function') {
    notifier.dispose()
    return
  }

  const unsubscribe = ctx.sessionProjections.onChanged((session, key, value) => {
    if (key !== 'attention' || !value || typeof value !== 'object') return
    const id = String(session?.header?.id ?? session?.id ?? '')
    if (!id) return
    const phase = value.phase ?? 'idle'
    const lastEndTurn = value.lastEnd?.turn ?? null
    const prev = last.get(id)
    last.set(id, { phase, lastEndTurn })

    const now = Date.now()
    if (now - bootAt < BOOT_GRACE_MS || !bootSeeded.has(id)) {
      bootSeeded.add(id)
      syncBadge()
      return
    }

    while (completions.length && now - completions[0] > BURST_WINDOW_MS) completions.shift()
    const title = resolveSessionTitle(ctx, session, id, zh)

    if (phase === 'waiting-approval') {
      if (!prev || prev.phase !== 'waiting-approval') {
        ackedWaiting = false
        if (oncePer(`${id}:approval`)) {
          notifier.toast(TEXT.approval, title, `dsh-${id}-approval`, true)
        }
      }
    } else if (phase === 'waiting-answer') {
      if (!prev || prev.phase !== 'waiting-answer') {
        ackedWaiting = false
        if (oncePer(`${id}:answer`)) {
          notifier.toast(TEXT.answer, title, `dsh-${id}-answer`, true)
        }
      }
    } else if (value.lastEnd && value.lastEnd.turn !== (prev?.lastEndTurn ?? null)) {
      const kind = value.lastEnd.kind
      if (kind === 'completed') {
        if (prev && prev.phase === 'running' && oncePer(`${id}:done`)) {
          completions.push(now)
          pulseCount += 1
          if (completions.length > AGGREGATE_AFTER) {
            if (oncePer('aggregate:done')) {
              notifier.toast(TEXT.doneTitle, TEXT.completedMany(completions.length), 'dsh-aggregate', true)
            }
          } else {
            notifier.toast(TEXT.completed, title, `dsh-${id}-done`, true)
          }
        }
      } else if (kind !== 'blocked' && oncePer(`${id}:end-${kind}`)) {
        notifier.toast(`Turn ended: ${kind}`, title, `dsh-${id}-end`, true)
      }
    }

    syncBadge()
  })

  // Also clear persistent completion badge count when a session restarts running.
  ctx.effect(() => () => {
    try { unsubscribe?.() } catch {}
    notifier.dispose()
  }, 'dsh-attention-notifier: windows native host notifier')
}

export function apply(ctx, config) {
  ctx.sessionProjections.register(makeAttentionProjection(config))
  attachWindowsHostNotifier(ctx, config)
}
