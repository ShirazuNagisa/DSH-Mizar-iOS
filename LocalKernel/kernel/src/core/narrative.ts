/**
 * On-device narrative.v1 for one local turn.
 *
 * The phone renders this shape and nothing else: the same segment the desktop
 * pushes, built here by rules because a local agent has no judge model. Micro
 * lines name the file or page. The focus line names the stage and stays put
 * until the stage changes. The summary is one past-tense sentence.
 *
 * Language follows the hello `locale` (`zh` or `en`). A phrase is chosen once,
 * when the line is born, so a turn does not switch language halfway through a row.
 */

export type NarrativeLocale = 'zh' | 'en'

export type NarrativePhase =
  | 'starting'
  | 'running'
  | 'waiting_approval'
  | 'waiting_user'
  | 'completed'
  | 'interrupted'
  | 'stalled'

export type NarrativeActionKind =
  | 'read'
  | 'write'
  | 'edit'
  | 'search'
  | 'command'
  | 'browser'
  | 'remote'
  | 'subagent'
  | 'tool'
  | 'group'

export type NarrativeActionStatus = 'running' | 'done' | 'failed' | 'rejected' | 'interrupted'

export interface NarrativeThinking {
  active: boolean
  startedAt: number | null
  elapsedMs: number | null
}

export interface NarrativeAction {
  id: string
  kind: NarrativeActionKind
  status: NarrativeActionStatus
  presentText: string
  pastText: string
  target: string | null
  fileExt: string | null
  lineRange: string | null
  addedLines: number | null
  deletedLines: number | null
  startedAt: number | null
  endedAt: number | null
  longRunning: boolean
  delegation: null
  children: NarrativeAction[]
}

export interface TurnNarrativeSegment {
  segmentId: string
  turn: number | null
  anchorSeq: number | null
  phase: NarrativePhase
  focus: string
  summary: string | null
  startedAt: number
  endedAt: number | null
  thinking: NarrativeThinking | null
  items: NarrativeAction[]
}

export interface NarrativeAnswerWire {
  sessionId: string
  segmentId: string
  turn: number | null
  delta: string
  full: boolean
  final: boolean
}

/** What `session.narrative` and `session.messages` read back. */
export interface StoredNarrative {
  revision: number
  segments: TurnNarrativeSegment[]
  activeAnswer: NarrativeAnswerWire | null
}

type Stage = 'understand' | 'think' | 'read' | 'edit' | 'web' | 'approval' | 'question'

const FOCUS: Record<NarrativeLocale, Record<Stage, string>> = {
  zh: {
    understand: '正在理解你的请求…',
    think: '正在思考',
    read: '正在查阅源代码',
    edit: '正在修改文件',
    web: '正在查阅网页',
    approval: '正在等待你的操作确认',
    question: '正在等待你的回答',
  },
  en: {
    understand: 'Understanding your request…',
    think: 'Thinking',
    read: 'Reading the source',
    edit: 'Editing files',
    web: 'Reading a web page',
    approval: 'Waiting for your confirmation',
    question: 'Waiting for your answer',
  },
}

interface ToolPhrases {
  kind: NarrativeActionKind
  stage: Stage
  present: string
  past: string
  failed: string
  rejected: string
  target: string | null
  fileExt: string | null
  addedLines: number | null
  longRunning: boolean
}

/** `"zh"` and `"zh-Hans"` follow Chinese. Anything else, including a missing hello, is English. */
export function narrativeLocale(value: unknown): NarrativeLocale {
  if (typeof value !== 'string') return 'en'
  const code = value.trim().toLowerCase()
  if (code === 'zh' || code.startsWith('zh-') || code.startsWith('zh_')) return 'zh'
  return 'en'
}

/**
 * A turn the kernel restarted under. Settle it as interrupted in the language
 * the segment was already speaking, so a crash does not leave a live row.
 */
export function abandonNarrative(stored: StoredNarrative, endedAt: number): StoredNarrative {
  const segments = stored.segments.map((segment) => {
    if (segment.phase === 'completed' || segment.phase === 'interrupted' || segment.phase === 'stalled') {
      return segment
    }
    const locale = localeOf(segment)
    const items = segment.items.map((item) =>
      item.status === 'running' ? { ...item, status: 'interrupted' as const, endedAt } : item,
    )
    const summary = summarize(items, 'interrupted', locale)
    return {
      ...segment,
      phase: 'interrupted' as const,
      items,
      summary,
      focus: summary,
      endedAt,
      thinking: segment.thinking === null ? null : { ...segment.thinking, active: false },
    }
  })
  return { revision: stored.revision + 1, segments, activeAnswer: null }
}

/** One turn's segment. Mutations stay on this object; saves copy it. */
export class TurnNarrative {
  readonly #sessionId: string
  readonly #turn: number
  readonly #locale: () => NarrativeLocale
  readonly #now: () => number
  readonly #emit: (event: string, data: unknown) => void
  readonly #save: (narrative: StoredNarrative) => Promise<void>
  #stored: StoredNarrative
  #segment: TurnNarrativeSegment
  #stage: Stage = 'understand'
  #thinkingSince: number | null = null
  #phrases = new Map<string, ToolPhrases>()
  #answer = ''
  #answerFinal = false
  #tail: Promise<void> = Promise.resolve()
  #closed = false

  constructor(input: {
    sessionId: string
    turn: number
    locale: () => NarrativeLocale
    now: () => number
    prior: StoredNarrative | null
    emit: (event: string, data: unknown) => void
    save: (narrative: StoredNarrative) => Promise<void>
  }) {
    this.#sessionId = input.sessionId
    this.#turn = input.turn
    this.#locale = input.locale
    this.#now = input.now
    this.#emit = input.emit
    this.#save = input.save
    const prior = input.prior === null ? null : clone(input.prior)
    const now = input.now()
    this.#segment = {
      segmentId: `turn-${input.turn}-seg-0`,
      turn: input.turn,
      anchorSeq: null,
      phase: 'starting',
      focus: FOCUS[input.locale()].understand,
      summary: null,
      startedAt: now,
      endedAt: null,
      thinking: null,
      items: [],
    }
    this.#stored = {
      revision: prior?.revision ?? 0,
      segments: [...(prior?.segments ?? []), this.#segment],
      activeAnswer: null,
    }
  }

  /** The prompt just landed. `anchorSeq` is that user message's log position. */
  async open(anchorSeq: number | null): Promise<void> {
    this.#segment.anchorSeq = anchorSeq
    this.#publishSegment()
    await this.#drain()
  }

  /** The first reasoning token of a quiet gap. Later tokens do not move the row. */
  noteReasoning(): void {
    if (this.#closed || this.#thinkingSince !== null) return
    const now = this.#now()
    this.#thinkingSince = now
    this.#segment.thinking = { active: true, startedAt: now, elapsedMs: null }
    if (this.#segment.phase === 'starting') this.#segment.phase = 'running'
    if (this.#stage === 'understand') this.#moveStage('think')
    this.#publishSegment()
  }

  /**
   * The engine step returned.
   *
   * Thinking stops here. Text is the formal answer only when the step did not
   * call a tool: a step that continues into tools was talking to itself.
   */
  async finishStep(input: {
    elapsedMs: number
    deliver: boolean
    text: string
    deltas: readonly string[]
  }): Promise<void> {
    if (this.#closed) return
    if (this.#thinkingSince !== null) {
      this.#segment.thinking = {
        active: false,
        startedAt: this.#thinkingSince,
        elapsedMs: Math.max(0, input.elapsedMs),
      }
      this.#thinkingSince = null
      this.#publishSegment()
    }
    if (input.deliver) this.#deliverAnswer(input.text, input.deltas)
    await this.#drain()
  }

  /** A tool is about to run. The row shows the present-tense line immediately. */
  async beginTool(call: { callId: string; name: string }, args: Record<string, unknown> | null): Promise<void> {
    if (this.#closed) return
    const phrases = describeTool(call.name, args, this.#locale())
    this.#phrases.set(call.callId, phrases)
    const now = this.#now()
    this.#segment.items.push({
      id: `act-${call.callId}`,
      kind: phrases.kind,
      status: 'running',
      presentText: phrases.present,
      pastText: phrases.past,
      target: phrases.target,
      fileExt: phrases.fileExt,
      lineRange: null,
      addedLines: phrases.addedLines,
      deletedLines: null,
      startedAt: now,
      endedAt: null,
      longRunning: phrases.longRunning,
      delegation: null,
      children: [],
    })
    if (this.#segment.phase === 'starting') this.#segment.phase = 'running'
    this.#moveStage(phrases.stage)
    this.#publishSegment()
    await this.#drain()
  }

  /** The tool is blocked on the operator. The micro line stays; the focus changes. */
  async armWait(kind: 'approval' | 'question'): Promise<void> {
    if (this.#closed) return
    const stage: Stage = kind === 'approval' ? 'approval' : 'question'
    this.#moveStage(stage)
    this.#segment.phase = kind === 'approval' ? 'waiting_approval' : 'waiting_user'
    this.#publishSegment()
    await this.#drain()
  }

  /** The tool returned. One line flips in place; it does not grow a second row. */
  async finishTool(callId: string, outcome: NarrativeActionStatus): Promise<void> {
    if (this.#closed) return
    const item = this.#segment.items.find((candidate) => candidate.id === `act-${callId}`)
    const phrases = this.#phrases.get(callId)
    if (item === undefined) return
    item.status = outcome
    item.endedAt = this.#now()
    if (phrases !== undefined) {
      item.pastText = outcome === 'done' ? phrases.past : outcome === 'rejected' ? phrases.rejected : phrases.failed
    }
    if (this.#segment.phase === 'waiting_approval' || this.#segment.phase === 'waiting_user') {
      this.#segment.phase = 'running'
    }
    if (phrases !== undefined) this.#moveStage(phrases.stage)
    this.#publishSegment()
    await this.#drain()
  }

  /** A call that never started. One settled line, not a running line that flips. */
  async recordFailure(
    call: { callId: string; name: string },
    args: Record<string, unknown> | null,
    outcome: 'failed' | 'rejected' | 'interrupted',
  ): Promise<void> {
    if (this.#closed) return
    const phrases = describeTool(call.name, args, this.#locale())
    const now = this.#now()
    this.#segment.items.push({
      id: `act-${call.callId}`,
      kind: phrases.kind,
      status: outcome,
      presentText: phrases.present,
      pastText: outcome === 'rejected' ? phrases.rejected : phrases.failed,
      target: phrases.target,
      fileExt: phrases.fileExt,
      lineRange: null,
      addedLines: phrases.addedLines,
      deletedLines: null,
      startedAt: now,
      endedAt: now,
      longRunning: false,
      delegation: null,
      children: [],
    })
    if (this.#segment.phase === 'starting') this.#segment.phase = 'running'
    this.#publishSegment()
    await this.#drain()
  }

  /** The turn's `turn/end`. The focus becomes the past-tense summary. */
  async close(reason: 'completed' | 'interrupted' | 'stalled'): Promise<void> {
    if (this.#closed) return
    this.#closed = true
    const now = this.#now()
    for (const item of this.#segment.items) {
      if (item.status !== 'running') continue
      const phrases = this.#phrases.get(item.id.replace(/^act-/, ''))
      item.status = reason === 'interrupted' ? 'interrupted' : 'failed'
      item.endedAt = now
      if (phrases !== undefined) item.pastText = phrases.failed
    }
    if (this.#thinkingSince !== null) {
      this.#segment.thinking = {
        active: false,
        startedAt: this.#thinkingSince,
        elapsedMs: Math.max(0, now - this.#thinkingSince),
      }
      this.#thinkingSince = null
    }
    const summary = summarize(this.#segment.items, reason, this.#locale())
    this.#segment.phase = reason === 'completed' ? 'completed' : reason === 'interrupted' ? 'interrupted' : 'stalled'
    this.#segment.summary = summary
    this.#segment.focus = summary
    this.#segment.endedAt = now
    this.#stored.activeAnswer = null
    this.#publishSegment()
    await this.#drain()
  }

  #moveStage(stage: Stage): void {
    if (this.#stage === stage) return
    this.#stage = stage
    this.#segment.focus = FOCUS[this.#locale()][stage]
    if (this.#segment.phase === 'starting') this.#segment.phase = 'running'
  }

  #deliverAnswer(text: string, deltas: readonly string[]): void {
    const pieces = deltas.filter((piece) => piece !== '')
    if (text === '' && pieces.length === 0) return
    if (pieces.join('') !== text) {
      this.#emitAnswer(text, true, true)
      return
    }
    for (const piece of pieces) this.#emitAnswer(piece, false, false)
    this.#emitAnswer('', false, true)
  }

  #emitAnswer(delta: string, full: boolean, final: boolean): void {
    if (full) this.#answer = delta
    else this.#answer += delta
    this.#answerFinal = this.#answerFinal || final
    const event: NarrativeAnswerWire = {
      sessionId: this.#sessionId,
      segmentId: this.#segment.segmentId,
      turn: this.#turn,
      delta,
      full,
      final,
    }
    this.#stored.activeAnswer = this.#answerFinal
      ? null
      : {
          sessionId: this.#sessionId,
          segmentId: this.#segment.segmentId,
          turn: this.#turn,
          delta: this.#answer,
          full: true,
          final: false,
        }
    this.#touch('narrative.answer', event)
  }

  #publishSegment(): void {
    // Bump first so the event, the in-memory copy and the file agree.
    // A snapshot taken from the file must not lag the push the phone already applied.
    this.#stored.revision += 1
    this.#touch('narrative.update', {
      sessionId: this.#sessionId,
      revision: this.#stored.revision,
      segment: this.#segment,
    })
  }

  #touch(event: string, data: unknown): void {
    this.#emit(event, data)
    const copy = clone(this.#stored)
    this.#tail = this.#tail.then(() => this.#save(copy)).catch(() => undefined)
  }

  async #drain(): Promise<void> {
    await this.#tail
  }
}

function clone<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T
}

function localeOf(segment: TurnNarrativeSegment): NarrativeLocale {
  const sample = `${segment.focus}${segment.items.map((item) => item.presentText).join('')}`
  return /[\u4e00-\u9fff]/.test(sample) ? 'zh' : 'en'
}

function baseName(path: string): string {
  const parts = path.split(/[/\\]/)
  return parts[parts.length - 1] || path
}

function fileExtension(path: string): string | null {
  const base = baseName(path)
  const dot = base.lastIndexOf('.')
  if (dot <= 0 || dot === base.length - 1) return null
  return base.slice(dot + 1).toLowerCase()
}

function lineCount(content: string): number | null {
  if (content.length === 0) return null
  const pieces = content.split(/\r\n|\n|\r/)
  const count = content.endsWith('\n') || content.endsWith('\r') ? pieces.length - 1 : pieces.length
  return count > 0 ? count : null
}

function hostOf(url: string): string {
  const match = /^https?:\/\/([^/?#]+)/i.exec(url)
  return match?.[1] ?? url
}

function stringArg(args: Record<string, unknown> | null, key: string): string | null {
  if (args === null) return null
  const value = args[key]
  return typeof value === 'string' && value.trim() !== '' ? value : null
}

function describeTool(name: string, args: Record<string, unknown> | null, locale: NarrativeLocale): ToolPhrases {
  const zh = locale === 'zh'
  if (name === 'read_file') {
    const target = stringArg(args, 'path') ?? (zh ? '文件' : 'a file')
    return {
      kind: 'read',
      stage: 'read',
      present: zh ? `正在分析 ${target}` : `Reading ${target}`,
      past: zh ? `已分析 ${target}` : `Read ${target}`,
      failed: zh ? `未能分析 ${target}` : `Could not read ${target}`,
      rejected: zh ? `已拒绝分析 ${target}` : `Declined to read ${target}`,
      target,
      fileExt: fileExtension(target),
      addedLines: null,
      longRunning: false,
    }
  }
  if (name === 'list_dir') {
    const raw = stringArg(args, 'path') ?? '.'
    const target = raw === '.' ? (zh ? '工作区' : 'the workspace') : raw
    return {
      kind: 'search',
      stage: 'read',
      present: zh ? `正在查看 ${target}` : `Listing ${target}`,
      past: zh ? `已查看 ${target}` : `Listed ${target}`,
      failed: zh ? `未能查看 ${target}` : `Could not list ${target}`,
      rejected: zh ? `已拒绝查看 ${target}` : `Declined to list ${target}`,
      target,
      fileExt: null,
      addedLines: null,
      longRunning: false,
    }
  }
  if (name === 'write_file') {
    const target = stringArg(args, 'path') ?? (zh ? '文件' : 'a file')
    const content = stringArg(args, 'content')
    return {
      kind: 'write',
      stage: 'edit',
      present: zh ? `正在修改 ${target}` : `Editing ${target}`,
      past: zh ? `已写入 ${target}` : `Wrote ${target}`,
      failed: zh ? `未能写入 ${target}` : `Could not write ${target}`,
      rejected: zh ? `已拒绝修改 ${target}` : `Declined to edit ${target}`,
      target,
      fileExt: fileExtension(target),
      addedLines: content === null ? null : lineCount(content),
      longRunning: false,
    }
  }
  if (name === 'web_fetch') {
    const url = stringArg(args, 'url')
    const target = url === null ? (zh ? '网页' : 'a page') : hostOf(url)
    return {
      kind: 'browser',
      stage: 'web',
      present: zh ? `正在查阅 ${target}` : `Fetching ${target}`,
      past: zh ? `已查阅 ${target}` : `Fetched ${target}`,
      failed: zh ? `未能查阅 ${target}` : `Could not fetch ${target}`,
      rejected: zh ? `已拒绝查阅 ${target}` : `Declined to fetch ${target}`,
      target,
      fileExt: null,
      addedLines: null,
      longRunning: true,
    }
  }
  if (name === 'ask_user_question') {
    return {
      kind: 'tool',
      stage: 'question',
      present: zh ? '正在等待你的回答' : 'Waiting for your answer',
      past: zh ? '已收到你的回答' : 'Received your answer',
      failed: zh ? '未收到回答' : 'No answer arrived',
      rejected: zh ? '已拒绝回答' : 'Declined to answer',
      target: null,
      fileExt: null,
      addedLines: null,
      longRunning: true,
    }
  }
  return {
    kind: 'tool',
    stage: 'read',
    present: zh ? `正在使用 ${name}` : `Using ${name}`,
    past: zh ? `已完成 ${name}` : `Finished ${name}`,
    failed: zh ? `未能完成 ${name}` : `Could not finish ${name}`,
    rejected: zh ? `已拒绝 ${name}` : `Declined ${name}`,
    target: name,
    fileExt: null,
    addedLines: null,
    longRunning: false,
  }
}

function targetOf(items: readonly NarrativeAction[]): string {
  return items[0]?.target ?? ''
}

function summarize(
  items: readonly NarrativeAction[],
  reason: 'completed' | 'interrupted' | 'stalled',
  locale: NarrativeLocale,
): string {
  const zh = locale === 'zh'
  const done = items.filter((item) => item.status === 'done')
  const wrote = done.filter((item) => item.kind === 'write' || item.kind === 'edit')
  const reads = done.filter((item) => item.kind === 'read')
  const lists = done.filter((item) => item.kind === 'search')
  const lookups = [...reads, ...lists]
  const browsed = done.filter((item) => item.kind === 'browser')
  let body: string | null = null
  if (wrote.length > 0 && lookups.length > 0) {
    body = zh
      ? wrote.length === 1 && lookups.length === 1
        ? `已查阅 ${targetOf(lookups)} 并写入 ${targetOf(wrote)}`
        : `已查阅 ${lookups.length} 处并修改 ${wrote.length} 个文件`
      : wrote.length === 1 && lookups.length === 1
        ? `Read ${targetOf(lookups)} and wrote ${targetOf(wrote)}`
        : `Read ${lookups.length} places and edited ${wrote.length} files`
  } else if (wrote.length === 1) {
    body = zh ? `已写入 ${targetOf(wrote)}` : `Wrote ${targetOf(wrote)}`
  } else if (wrote.length > 1) {
    body = zh ? `已修改 ${wrote.length} 个文件` : `Edited ${wrote.length} files`
  } else if (lookups.length === 1 && reads.length === 1) {
    body = zh ? `已分析 ${targetOf(reads)}` : `Read ${targetOf(reads)}`
  } else if (lookups.length === 1) {
    body = zh ? `已查看 ${targetOf(lists)}` : `Listed ${targetOf(lists)}`
  } else if (lookups.length > 1) {
    body = zh ? `已查阅 ${lookups.length} 处` : `Read ${lookups.length} places`
  } else if (browsed.length > 0) {
    body = zh ? '已查阅网页' : 'Fetched a web page'
  } else if (done.length > 0) {
    body = zh ? '已完成这一步' : 'Finished this step'
  }

  if (reason === 'completed') return body ?? (zh ? '已完成回复' : 'Answered')
  if (reason === 'interrupted') {
    if (body === null) return zh ? '已中止：尚未完成这一轮' : 'Stopped before this turn finished'
    return zh ? `已中止：${body}，尚未完成` : `Stopped: ${body.charAt(0).toLowerCase()}${body.slice(1)}, and did not finish`
  }
  if (body === null) return zh ? '已停下：这一轮没有完成' : 'Stopped before this turn finished'
  return zh ? `已停下：${body}，尚未完成` : `Stopped: ${body.charAt(0).toLowerCase()}${body.slice(1)}, and did not finish`
}
