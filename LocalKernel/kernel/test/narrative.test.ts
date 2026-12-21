/**
 * On-device narrative.v1: the same wire the phone renders, spoken in the
 * hello's language, and still there after a restart.
 */

import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { describe, expect, it } from 'vitest'
import type { ServerFrame } from '../src/protocol/frames.ts'
import { SessionStore } from '../src/core/session-store.ts'
import type { StoredNarrative } from '../src/core/narrative.ts'
import { harness, helloFrameText, scriptedEngine, type Harness } from './helpers/harness.ts'
import { NodeHost } from './helpers/node-host.ts'

function eventsOf(frames: readonly ServerFrame[], name: string): Record<string, unknown>[] {
  const out: Record<string, unknown>[] = []
  for (const frame of frames) {
    if (frame.type !== 'event' || frame.event !== name) continue
    if (typeof frame.data !== 'object' || frame.data === null) continue
    out.push(frame.data as Record<string, unknown>)
  }
  return out
}

function segmentOf(update: Record<string, unknown>): Record<string, unknown> {
  const segment = update['segment']
  if (typeof segment !== 'object' || segment === null) throw new Error('narrative.update has no segment')
  return segment as Record<string, unknown>
}

function itemsOf(segment: Record<string, unknown>): Record<string, unknown>[] {
  const items = segment['items']
  if (!Array.isArray(items)) return []
  return items.filter((item): item is Record<string, unknown> => typeof item === 'object' && item !== null)
}

/** Statuses of one row, in the order they were published. A flip stays one id. */
function statusTrail(updates: readonly Record<string, unknown>[], id: string): string[] {
  const trail: string[] = []
  for (const update of updates) {
    const matches = itemsOf(segmentOf(update)).filter((item) => item['id'] === id)
    expect(matches.length).toBeLessThanOrEqual(1)
    const status = matches[0]?.['status']
    if (typeof status === 'string' && trail[trail.length - 1] !== status) trail.push(status)
  }
  return trail
}

async function useLocale(h: Harness, locale: string): Promise<void> {
  const before = h.frames.filter((frame) => frame.type === 'welcome').length
  h.connection.send(helloFrameText({ locale }))
  await h.waitFor(
    () => h.frames.filter((frame) => frame.type === 'welcome').length > before,
    `${locale} welcome`,
  )
}

function plant(root: string, relative: string, text: string): void {
  const full = join(root, relative)
  mkdirSync(join(full, '..'), { recursive: true })
  writeFileSync(full, text)
}

describe('local narrative', () => {
  it('speaks Chinese, flips one read in place, and streams the answer', async () => {
    const h = await harness({
      engine: scriptedEngine([
        {
          deltas: [{ reasoning: '先看文件' }, { reasoning: '再看一遍' }, { reasoning: '够了' }],
          toolCalls: [{ callId: 'r1', name: 'read_file', arguments: '{"path":"AppModel.swift"}' }],
        },
        { deltas: [{ text: '已修好' }, { text: '了' }], text: '已修好了' },
      ]),
    })
    plant(h.host.root, 'Default workspace/AppModel.swift', 'struct App {}\n')
    await useLocale(h, 'zh')

    const created = (await h.call('session.create', {})) as { sessionId: string }
    await h.call('session.prompt', { sessionId: created.sessionId, text: '看一下这个文件' })
    await h.waitTurnDone(created.sessionId)

    const updates = eventsOf(h.frames, 'narrative.update')
    expect(updates.length).toBeGreaterThan(0)
    expect(segmentOf(updates[0] ?? {})).toMatchObject({
      phase: 'starting',
      focus: '正在理解你的请求…',
      segmentId: 'turn-1-seg-0',
    })

    const thinkingOn = updates.filter((update) => segmentOf(update)['thinking'] &&
      (segmentOf(update)['thinking'] as { active?: boolean }).active === true)
    expect(thinkingOn).toHaveLength(1)
    expect(statusTrail(updates, 'act-r1')).toEqual(['running', 'done'])

    const answers = eventsOf(h.frames, 'narrative.answer')
    expect(answers.map((answer) => answer['delta'])).toEqual(['已修好', '了', ''])
    expect(answers.map((answer) => answer['full'])).toEqual([false, false, false])
    expect(answers.map((answer) => answer['final'])).toEqual([false, false, true])

    const snapshot = (await h.call('session.narrative', { sessionId: created.sessionId })) as {
      revision: number
      segments: { segmentId: string; phase: string; summary: string; focus: string; items: Record<string, unknown>[]; thinking: { active: boolean } }[]
      activeAnswer: unknown
      provenance: unknown
    }
    expect(snapshot.provenance).toBeNull()
    expect(snapshot.activeAnswer).toBeNull()
    expect(snapshot.revision).toBe(updates[updates.length - 1]?.['revision'])
    expect(snapshot.segments).toHaveLength(1)
    expect(snapshot.segments[0]).toMatchObject({
      phase: 'completed',
      summary: '已分析 AppModel.swift',
      focus: '已分析 AppModel.swift',
    })
    expect(snapshot.segments[0]?.thinking.active).toBe(false)
    expect(snapshot.segments[0]?.items[0]).toMatchObject({
      id: 'act-r1',
      kind: 'read',
      status: 'done',
      presentText: '正在分析 AppModel.swift',
      pastText: '已分析 AppModel.swift',
      target: 'AppModel.swift',
      fileExt: 'swift',
    })
    for (const update of updates) {
      const focus = String(segmentOf(update)['focus'])
      expect(focus).not.toMatch(/Reading|Thinking|Answered|Waiting|Understanding/)
    }

    const page = (await h.call('session.messages', { sessionId: created.sessionId, afterSeq: null })) as {
      narratives: { segmentId: string }[]
    }
    expect(page.narratives.map((segment) => segment.segmentId)).toEqual(['turn-1-seg-0'])
  })

  it('speaks English and replaces the answer when the deltas are not the text', async () => {
    const h = await harness({
      engine: scriptedEngine([
        {
          toolCalls: [{ callId: 'r1', name: 'read_file', arguments: '{"path":"AppModel.swift"}' }],
        },
        { deltas: [{ text: 'Hello' }], text: 'Hello, world' },
      ]),
    })
    plant(h.host.root, 'Default workspace/AppModel.swift', 'struct App {}\n')

    const created = (await h.call('session.create', {})) as { sessionId: string }
    await h.call('session.prompt', { sessionId: created.sessionId, text: 'read it' })
    await h.waitTurnDone(created.sessionId)

    const updates = eventsOf(h.frames, 'narrative.update')
    expect(segmentOf(updates[0] ?? {})['focus']).toBe('Understanding your request…')
    expect(statusTrail(updates, 'act-r1')).toEqual(['running', 'done'])
    const answers = eventsOf(h.frames, 'narrative.answer')
    expect(answers).toEqual([
      expect.objectContaining({ delta: 'Hello, world', full: true, final: true }),
    ])

    const snapshot = (await h.call('session.narrative', { sessionId: created.sessionId })) as {
      segments: { summary: string; focus: string }[]
      provenance: unknown
    }
    expect(snapshot.segments[0]).toMatchObject({
      summary: 'Read AppModel.swift',
      focus: 'Read AppModel.swift',
    })
    expect(snapshot.provenance).toBeNull()
    for (const update of updates) {
      expect(String(segmentOf(update)['focus'])).not.toMatch(/[\u4e00-\u9fff]/)
    }
  })

  it('marks a failed read and a rejected write without growing a second row', async () => {
    const h = await harness({
      engine: scriptedEngine([
        {
          toolCalls: [
            { callId: 'r1', name: 'read_file', arguments: '{"path":"missing.swift"}' },
            { callId: 'w1', name: 'write_file', arguments: '{"path":"x.md","content":"no"}' },
          ],
        },
        { text: '停在这里' },
      ]),
    })
    await useLocale(h, 'zh')
    const created = (await h.call('session.create', {})) as { sessionId: string }
    await h.call('session.permission.set', { sessionId: created.sessionId, preset: 'read-only' })

    const answering = (async () => {
      const deadline = Date.now() + 8_000
      while (Date.now() < deadline) {
        const requestId = eventsOf(h.frames, 'approval.request')[0]?.['requestId']
        if (typeof requestId === 'string') {
          await h.call('approval.answer', { requestId, outcome: 'rejected' })
          return
        }
        await new Promise((resolve) => setTimeout(resolve, 10))
      }
      throw new Error('no approval.request arrived')
    })()

    await h.call('session.prompt', { sessionId: created.sessionId, text: '改一下' })
    await h.waitTurnDone(created.sessionId)
    await answering

    const updates = eventsOf(h.frames, 'narrative.update')
    expect(statusTrail(updates, 'act-r1')).toEqual(['running', 'failed'])
    expect(statusTrail(updates, 'act-w1')).toEqual(['running', 'rejected'])
    expect(updates.some((update) => segmentOf(update)['phase'] === 'waiting_approval')).toBe(true)
    expect(updates.some((update) => segmentOf(update)['focus'] === '正在等待你的操作确认')).toBe(true)

    const snapshot = (await h.call('session.narrative', { sessionId: created.sessionId })) as {
      segments: { items: Record<string, unknown>[] }[]
    }
    const items = snapshot.segments[0]?.items ?? []
    expect(items.find((item) => item['id'] === 'act-r1')).toMatchObject({
      status: 'failed',
      pastText: '未能分析 missing.swift',
    })
    expect(items.find((item) => item['id'] === 'act-w1')).toMatchObject({
      status: 'rejected',
      pastText: '已拒绝修改 x.md',
    })
  }, 15_000)

  it('waits on a question in the same row, then flips it when the answer arrives', async () => {
    const h = await harness({
      engine: scriptedEngine([
        {
          toolCalls: [
            {
              callId: 'q1',
              name: 'ask_user_question',
              arguments: JSON.stringify({
                questions: [{ question: '继续吗', options: [{ label: '好' }] }],
              }),
            },
          ],
        },
        { text: '好' },
      ]),
    })
    await useLocale(h, 'zh')
    const created = (await h.call('session.create', {})) as { sessionId: string }

    const answering = (async () => {
      const deadline = Date.now() + 8_000
      while (Date.now() < deadline) {
        const request = eventsOf(h.frames, 'question.request')[0]
        const callId = request?.['callId']
        if (typeof callId === 'string') {
          await h.call('question.answer', { callId, answers: [{ id: 'q1', selected: ['好'] }] })
          return
        }
        await new Promise((resolve) => setTimeout(resolve, 10))
      }
      throw new Error('no question.request arrived')
    })()

    await h.call('session.prompt', { sessionId: created.sessionId, text: '问我' })
    await h.waitTurnDone(created.sessionId)
    await answering

    const updates = eventsOf(h.frames, 'narrative.update')
    expect(updates.some((update) => segmentOf(update)['phase'] === 'waiting_user')).toBe(true)
    expect(updates.some((update) => segmentOf(update)['focus'] === '正在等待你的回答')).toBe(true)
    expect(statusTrail(updates, 'act-q1')).toEqual(['running', 'done'])

    const snapshot = (await h.call('session.narrative', { sessionId: created.sessionId })) as {
      segments: { items: Record<string, unknown>[] }[]
    }
    expect(snapshot.segments[0]?.items[0]).toMatchObject({
      id: 'act-q1',
      status: 'done',
      pastText: '已收到你的回答',
    })
  }, 15_000)

  it('settles a live segment as interrupted when a restart finds the turn open', async () => {
    const root = mkdtempSync(join(tmpdir(), 'mizar-narrative-'))
    try {
      const host = new NodeHost(root)
      const store = new SessionStore(host, '.mizar', `${host.home}/Default workspace`)
      await store.load()
      const session = await store.create({})
      const turn = store.allocateTurn(session.sessionId)
      await store.beginTurn(session.sessionId, turn)
      await store.append(session.sessionId, 'turn/start', { turn })
      const narrative: StoredNarrative = {
        revision: 3,
        activeAnswer: {
          sessionId: session.sessionId,
          segmentId: 'turn-1-seg-0',
          turn: 1,
          delta: '半句',
          full: true,
          final: false,
        },
        segments: [
          {
            segmentId: 'turn-1-seg-done',
            turn: 1,
            anchorSeq: 1,
            phase: 'completed',
            focus: '已完成回复',
            summary: '已完成回复',
            startedAt: 1,
            endedAt: 2,
            thinking: null,
            items: [],
          },
          {
            segmentId: 'turn-1-seg-0',
            turn: 1,
            anchorSeq: 2,
            phase: 'running',
            focus: '正在查阅源代码',
            summary: null,
            startedAt: 3,
            endedAt: null,
            thinking: { active: true, startedAt: 3, elapsedMs: null },
            items: [
              {
                id: 'act-1',
                kind: 'read',
                status: 'running',
                presentText: '正在分析 AppModel.swift',
                pastText: '已分析 AppModel.swift',
                target: 'AppModel.swift',
                fileExt: 'swift',
                lineRange: null,
                addedLines: null,
                deletedLines: null,
                startedAt: 3,
                endedAt: null,
                longRunning: false,
                delegation: null,
                children: [],
              },
            ],
          },
        ],
      }
      await store.saveNarrative(session.sessionId, narrative)

      const reloaded = new SessionStore(host, '.mizar', `${host.home}/Default workspace`)
      await reloaded.load()
      const stored = reloaded.get(session.sessionId)?.narrative
      expect(stored?.revision).toBe(4)
      expect(stored?.activeAnswer).toBeNull()
      expect(stored?.segments[0]).toMatchObject({ segmentId: 'turn-1-seg-done', phase: 'completed', focus: '已完成回复' })
      expect(stored?.segments[1]).toMatchObject({
        phase: 'interrupted',
        focus: '已中止：尚未完成这一轮',
      })
      expect(stored?.segments[1]?.items[0]?.status).toBe('interrupted')
      expect(stored?.segments[1]?.thinking?.active).toBe(false)
      expect(reloaded.rowOf(session.sessionId)?.running).toBe(false)
    } finally {
      rmSync(root, { recursive: true, force: true })
    }
  })

  it('answers an unknown session with an empty narrative snapshot', async () => {
    const h = await harness()
    await expect(h.call('session.narrative', { sessionId: 'session-none' })).resolves.toEqual({
      sessionId: 'session-none',
      revision: 0,
      segments: [],
      activeAnswer: null,
      provenance: null,
    })
    const page = (await h.call('session.messages', { sessionId: 'session-none' })) as { narratives: unknown[] }
    expect(page.narratives).toEqual([])
  })
})
