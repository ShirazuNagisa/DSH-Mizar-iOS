#!/usr/bin/env node
/**
 * Start and watch Xcode Cloud builds from the command line.
 *
 * The workspace rule is that the whole UI suite runs in Xcode Cloud, not on
 * this Mac: 152 XCTest methods take 45-60 minutes serially, and running them
 * here also means booting simulators next to everything else. This script is
 * the hand-off. The snapshot lane never needs it -- a pull request starts that
 * workflow on its own.
 *
 * Usage
 *   node scripts/xcode-cloud.mjs doctor
 *   node scripts/xcode-cloud.mjs setup [--dry-run]
 *   node scripts/xcode-cloud.mjs workflows
 *   node scripts/xcode-cloud.mjs ui [--branch main] [--clean] [--no-wait]
 *   node scripts/xcode-cloud.mjs run <workflow name or id> [same flags]
 *   node scripts/xcode-cloud.mjs status [--workflow ios-ui]
 *   node scripts/xcode-cloud.mjs watch <buildRunId> [--timeout minutes]
 *   node scripts/xcode-cloud.mjs issues <buildRunId>
 *
 * Credentials (an App Store Connect API key with Xcode Cloud access):
 *   ASC_ISSUER_ID   Users and Access > Integrations > App Store Connect API
 *   ASC_KEY_ID      the key's ID
 *   ASC_KEY_PATH    default: ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
 *
 * They are read from the environment first, then from
 *   ${XDG_CONFIG_HOME:-$HOME/.config}/dsh-mizar/xcode-cloud.env
 * (KEY=VALUE lines, chmod 600). The .p8 itself is never read from the repo and
 * must never be committed -- see the workspace credential rule.
 *
 * Exit codes, because "it worked" has to be an exit code:
 *   0  build succeeded (or was started with --no-wait)
 *   1  API/credential/usage error
 *   2  refused to start: local HEAD is not what origin/<branch> points at
 *   3  build failed or errored
 *   4  build was cancelled or skipped
 *   5  timed out waiting
 */

import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const API = 'https://api.appstoreconnect.apple.com'
const BUNDLE_ID = process.env.MIZAR_BUNDLE_ID || 'me.shirazu.dshmizar'
const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const CONFIG_PATH =
  process.env.MIZAR_ASC_ENV ||
  path.join(process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), 'dsh-mizar', 'xcode-cloud.env')

const EXIT = { ok: 0, bad: 1, stale: 2, failed: 3, cancelled: 4, timeout: 5 }

class UsageError extends Error {}
class ApiError extends Error {
  constructor(status, message, body) {
    super(`${status} ${message}`)
    this.status = status
    this.body = body
  }
}

// ---------------------------------------------------------------- credentials

function readConfigFile() {
  const out = {}
  if (!fs.existsSync(CONFIG_PATH)) return out
  const mode = fs.statSync(CONFIG_PATH).mode & 0o777
  if (mode & 0o077) {
    out.__warnMode = `config is ${mode.toString(8)}; run: chmod 600 ${CONFIG_PATH}`
  }
  for (const raw of fs.readFileSync(CONFIG_PATH, 'utf8').split('\n')) {
    const line = raw.trim()
    if (!line || line.startsWith('#')) continue
    const eq = line.indexOf('=')
    if (eq < 0) continue
    out[line.slice(0, eq).trim()] = line.slice(eq + 1).trim().replace(/^["']|["']$/g, '')
  }
  return out
}

function credentials() {
  const file = readConfigFile()
  const pick = (name) => process.env[name] || file[name] || ''
  const issuerId = pick('ASC_ISSUER_ID')
  const keyId = pick('ASC_KEY_ID')
  const keyPath =
    pick('ASC_KEY_PATH') ||
    (keyId ? path.join(os.homedir(), '.appstoreconnect', 'private_keys', `AuthKey_${keyId}.p8`) : '')
  return { issuerId, keyId, keyPath, warnings: [file.__warnMode].filter(Boolean) }
}

function missingCredentials(creds) {
  const missing = []
  if (!creds.issuerId) missing.push('ASC_ISSUER_ID')
  if (!creds.keyId) missing.push('ASC_KEY_ID')
  if (!creds.keyPath || !fs.existsSync(creds.keyPath)) missing.push(`ASC_KEY_PATH (${creds.keyPath || 'unset'})`)
  return missing
}

function mintToken({ issuerId, keyId, keyPath }) {
  const now = Math.floor(Date.now() / 1000)
  const header = { alg: 'ES256', kid: keyId, typ: 'JWT' }
  const payload = { iss: issuerId, iat: now, exp: now + 900, aud: 'appstoreconnect-v1' }
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url')
  const signingInput = `${b64(header)}.${b64(payload)}`
  // ieee-p1363: App Store Connect wants the raw r||s pair, not DER.
  const signature = crypto.sign('sha256', Buffer.from(signingInput), {
    key: fs.readFileSync(keyPath),
    dsaEncoding: 'ieee-p1363',
  })
  return `${signingInput}.${signature.toString('base64url')}`
}

let cachedAuth = null

/**
 * A token that stays valid for the whole run.
 *
 * A UI build takes 45-60 minutes and the tokens Apple accepts for most calls
 * live 20 minutes, so a single token minted at the start expires mid-watch (seen
 * on 2026-12-11: the watcher died at 15 minutes with a 401 while the build kept
 * going). Re-mint every ten minutes and also on a 401.
 */
function authToken() {
  if (!cachedAuth || Date.now() - cachedAuth.at > 10 * 60 * 1000) {
    cachedAuth = { at: Date.now(), token: tokenOrExplain() }
  }
  return cachedAuth.token
}

/** Mint a token, or fail with the same actionable list `doctor` prints. */
function tokenOrExplain() {
  const creds = credentials()
  const missing = missingCredentials(creds)
  if (missing.length) {
    throw new UsageError(
      `missing ${missing.join(', ')}. Run 'node scripts/xcode-cloud.mjs doctor' for how to set them.`,
    )
  }
  return mintToken(creds)
}

// ----------------------------------------------------------------------- api

async function api(pathname, { method = 'GET', body, retried = false } = {}) {
  const res = await fetch(`${API}${pathname}`, {
    method,
    headers: {
      Authorization: `Bearer ${authToken()}`,
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: body ? JSON.stringify(body) : undefined,
  })
  const text = await res.text()
  let json = null
  try {
    json = text ? JSON.parse(text) : null
  } catch {
    /* non-JSON error page */
  }
  if (!res.ok) {
    if (res.status === 401 && !retried) {
      cachedAuth = null
      return api(pathname, { method, body, retried: true })
    }
    const detail = json?.errors?.map((e) => `${e.title}: ${e.detail}`).join('; ') || text.slice(0, 400)
    throw new ApiError(res.status, detail, json)
  }
  return json
}

async function paginate(pathname) {
  const items = []
  let next = pathname
  while (next) {
    const page = await api(next)
    items.push(...(page.data || []))
    const link = page.links?.next || null
    next = link ? link.replace(API, '') : null
  }
  return items
}

async function resolveProduct(token) {
  const json = await api('/v1/ciProducts?include=app&limit=200')
  const apps = new Map((json.included || []).filter((i) => i.type === 'apps').map((a) => [a.id, a]))
  const products = json.data || []
  for (const product of products) {
    const app = apps.get(product.relationships?.app?.data?.id)
    if (app?.attributes?.bundleId === BUNDLE_ID) return { product, app }
  }
  if (products.length === 1) {
    const product = products[0]
    return { product, app: apps.get(product.relationships?.app?.data?.id) || null }
  }
  throw new ApiError(
    0,
    `no ciProduct for ${BUNDLE_ID}; enable Xcode Cloud for the app in App Store Connect first`,
  )
}

async function resolveWorkflow(token, productId, wanted) {
  const workflows = await paginate(`/v1/ciProducts/${productId}/workflows?limit=200`)
  if (!workflows.length) throw new ApiError(0, 'the product has no workflows yet')
  const byName = workflows.find((w) => (w.attributes?.name || '').toLowerCase() === wanted.toLowerCase())
  if (byName) return byName
  const byId = workflows.find((w) => w.id === wanted)
  if (byId) return byId
  throw new UsageError(
    `no workflow named '${wanted}'. Available:\n` +
      workflows.map((w) => `  ${w.attributes?.name}  (${w.id})`).join('\n'),
  )
}

async function repositoryIdOf(token, workflowId) {
  const json = await api(`/v1/ciWorkflows/${workflowId}?include=repository`)
  const repo = (json.included || []).find((i) => i.type === 'scmRepositories')
  const id = repo?.id || json.data?.relationships?.repository?.data?.id
  if (!id) throw new ApiError(0, `workflow ${workflowId} has no source repository`)
  return id
}

async function gitReferenceId(token, repoId, branch) {
  const refs = await paginate(`/v1/scmRepositories/${repoId}/gitReferences?limit=200`)
  const ref = refs.find((r) => r.attributes?.kind === 'BRANCH' && r.attributes?.name === branch)
  if (!ref) {
    const branches = refs.filter((r) => r.attributes?.kind === 'BRANCH').map((r) => r.attributes.name)
    throw new UsageError(
      `branch '${branch}' is not on the Xcode Cloud repository. Known branches: ${branches.join(', ') || 'none'}`,
    )
  }
  return ref
}

// ---------------------------------------------------------------------- git

function git(args) {
  return execFileSync('git', args, { cwd: REPO, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim()
}

function localState(branch) {
  let head = ''
  try {
    head = git(['rev-parse', 'HEAD'])
  } catch {
    /* not a git checkout */
  }
  let remote = ''
  try {
    remote = git(['rev-parse', '--verify', `origin/${branch}`])
  } catch {
    /* no such remote ref */
  }
  let dirty = ''
  try {
    dirty = git(['status', '--porcelain'])
  } catch {
    /* ignore */
  }
  let current = ''
  try {
    current = git(['rev-parse', '--abbrev-ref', 'HEAD'])
  } catch {
    /* ignore */
  }
  return { head, remote, dirty, current }
}

// -------------------------------------------------------------------- output

function log(line) {
  console.log(line)
}

function printIssues(issues) {
  if (!issues.length) {
    log('  (no issue details were returned; open the build in App Store Connect)')
    return
  }
  for (const issue of issues.slice(0, 25)) {
    const a = issue.attributes || {}
    const where = [a.filePath, a.lineNumber].filter(Boolean).join(':')
    log(`  - [${a.issueType || 'issue'}] ${(a.message || '').split('\n')[0]}${where ? ` (${where})` : ''}`)
  }
  if (issues.length > 25) log(`  ... and ${issues.length - 25} more`)
}

async function collectIssues(token, buildRunId) {
  const actions = await paginate(`/v1/ciBuildRuns/${buildRunId}/actions?limit=50`)
  const out = []
  for (const action of actions) {
    if (action.attributes?.completionStatus === 'SUCCEEDED') continue
    const issues = await paginate(`/v1/ciBuildActions/${action.id}/issues?limit=200`)
    out.push(...issues)
  }
  return out
}

// ------------------------------------------------------------------- actions

/** What the two lanes are supposed to look like. `setup` builds them from this. */
const WANTED_WORKFLOWS = [
  {
    name: 'ios-build',
    description:
      'Builds the app on Xcode 27 for every pull request to main. Pixel snapshots are not compared here: the same view renders differently on another machine (measured 2026-12-11), so they stay in the local pre-merge gate.',
    scheme: 'DSH-Mizar',
    actionType: 'BUILD',
    clean: true,
    pullRequest: true,
  },
  {
    name: 'ios-ui',
    description:
      'Whole UI suite (DSH-MizarUITests). No start conditions on purpose: scripts/xcode-cloud.mjs ui starts it. Keep "ui" in the name -- ci_scripts/ci_pre_xcodebuild.sh starts the fixture hosts when CI_WORKFLOW contains it.',
    scheme: 'DSH-Mizar-CloudUI',
    clean: false,
    pullRequest: false,
  },
]

const TEST_DESTINATION = {
  deviceTypeName: 'iPhone 18 Pro',
  deviceTypeIdentifier: 'com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro',
  runtimeName: 'Latest from Selected Xcode',
  runtimeIdentifier: 'default',
  kind: 'SIMULATOR',
}

/**
 * Reuse the environment and repository of an existing workflow so a rebuild
 * does not silently move to a different Xcode. With no workflow to copy from,
 * fall back to the product's primary repository and the "Latest Release"
 * Xcode/macOS pair the API exposes.
 */
async function environmentFor(token, productId, existing) {
  const current = existing[0]
  if (current) {
    const json = await api(`/v1/ciWorkflows/${current.id}?include=repository,xcodeVersion,macOsVersion`)
    const rel = json.data?.relationships || {}
    const repository = rel.repository?.data?.id
    const xcodeVersion = rel.xcodeVersion?.data?.id
    const macOsVersion = rel.macOsVersion?.data?.id
    if (repository && xcodeVersion && macOsVersion) return { repository, xcodeVersion, macOsVersion, copiedFrom: current.attributes?.name }
  }
  const repos = await paginate(`/v1/ciProducts/${productId}/primaryRepositories?limit=10`)
  const xcodes = await api('/v1/ciXcodeVersions?limit=50')
  const latestXcode = (xcodes.data || []).find((v) => (v.attributes?.name || '') === 'Latest Release')
  if (!repos.length) throw new ApiError(0, 'the product has no primary repository yet; connect the repo in Xcode Cloud first')
  if (!latestXcode) throw new ApiError(0, 'no ciXcodeVersion named "Latest Release"; list /v1/ciXcodeVersions and pick one')
  const macos = await paginate(`/v1/ciXcodeVersions/${latestXcode.id}/macOsVersions?limit=50`)
  const latestMac = macos.find((v) => (v.attributes?.name || '') === 'Latest Release') || macos[0]
  if (!latestMac) throw new ApiError(0, 'the selected Xcode has no macOS version')
  return { repository: repos[0].id, xcodeVersion: latestXcode.id, macOsVersion: latestMac.id, copiedFrom: null }
}

function workflowBody(wanted, env, productId) {
  const action = {
    name: wanted.actionType === 'BUILD' ? 'Build - iOS' : 'Test - iOS',
    actionType: wanted.actionType || 'TEST',
    scheme: wanted.scheme,
    platform: 'IOS',
    isRequiredToPass: true,
  }
  if (action.actionType !== 'BUILD') {
    action.testConfiguration = {
      kind: 'USE_SCHEME_SETTINGS',
      testPlanName: '',
      testDestinations: [TEST_DESTINATION],
    }
  }
  const attributes = {
    name: wanted.name,
    description: wanted.description,
    actions: [action],
    isEnabled: true,
    clean: wanted.clean,
    containerFilePath: 'DSH-Mizar.xcodeproj',
    manualBranchStartCondition: { source: { isAllMatch: true, patterns: [] } },
  }
  if (wanted.pullRequest) {
    attributes.pullRequestStartCondition = {
      source: { isAllMatch: true, patterns: [] },
      destination: { isAllMatch: false, patterns: [{ pattern: 'main', isPrefix: false }] },
      autoCancel: true,
    }
    delete attributes.manualBranchStartCondition
  }
  return {
    data: {
      type: 'ciWorkflows',
      attributes,
      relationships: {
        product: { data: { type: 'ciProducts', id: productId } },
        repository: { data: { type: 'scmRepositories', id: env.repository } },
        xcodeVersion: { data: { type: 'ciXcodeVersions', id: env.xcodeVersion } },
        macOsVersion: { data: { type: 'ciMacOsVersions', id: env.macOsVersion } },
      },
    },
  }
}

function describeWorkflow(w) {
  const a = w.attributes || {}
  const action = (a.actions || [])[0] || {}
  const trigger = a.pullRequestStartCondition
    ? `PR -> ${(a.pullRequestStartCondition.destination?.patterns || []).map((p) => p.pattern).join(',') || 'any'}`
    : a.branchStartCondition
      ? 'branch changes'
      : a.scheduledStartCondition
        ? 'schedule'
        : 'manual only'
  return `${a.name}: ${trigger} · scheme ${action.scheme} · clean ${a.clean} · ${a.isEnabled ? 'enabled' : 'disabled'}`
}

async function cmdSetup(flags) {
  const { product } = await resolveProduct(token)
  let workflows = await paginate(`/v1/ciProducts/${product.id}/workflows?limit=200`)
  const env = await environmentFor(token, product.id, workflows)
  if (env.copiedFrom) log(`environment: copied from '${env.copiedFrom}'`)
  else log('environment: Latest Release Xcode + macOS, product primary repository')

  for (const wanted of WANTED_WORKFLOWS) {
    const existing = workflows.find((w) => (w.attributes?.name || '') === wanted.name)
    if (existing) {
      log(`exists  ${describeWorkflow(existing)}`)
      const scheme = (existing.attributes?.actions || [])[0]?.scheme
      if (scheme !== wanted.scheme) {
        log(`warn: ${wanted.name} runs scheme '${scheme}', expected '${wanted.scheme}'`)
      }
      continue
    }
    if (flags['dry-run']) {
      log(`would create ${wanted.name} (scheme ${wanted.scheme})`)
      continue
    }
    const created = await api('/v1/ciWorkflows', { method: 'POST', body: workflowBody(wanted, env, product.id) })
    log(`created ${describeWorkflow(created.data)}`)
    workflows = await paginate(`/v1/ciProducts/${product.id}/workflows?limit=200`)
  }
  return EXIT.ok
}

async function cmdDoctor() {
  const creds = credentials()
  log(`config: ${fs.existsSync(CONFIG_PATH) ? CONFIG_PATH : `${CONFIG_PATH} (missing)`}`)
  for (const warning of creds.warnings) log(`warn: ${warning}`)

  const missing = missingCredentials(creds)
  if (missing.length) {
    log(`missing: ${missing.join(', ')}`)
    log('')
    log('Get them from App Store Connect > Users and Access > Integrations >')
    log('App Store Connect API. The key needs Xcode Cloud access (Admin or App')
    log('Manager). Then either export the three variables or write:')
    log(`  mkdir -p ${path.dirname(CONFIG_PATH)}  # chmod 600 the file`)
    log('  ASC_ISSUER_ID=... ASC_KEY_ID=... ASC_KEY_PATH=...')
    return EXIT.bad
  }

  const token = mintToken(creds)
  log(`creds: key ${creds.keyId}, token minted (15 min)`)
  const { product, app } = await resolveProduct(token)
  log(`product: ${app?.attributes?.name || product.id} (${BUNDLE_ID}) id=${product.id}`)
  const workflows = await paginate(`/v1/ciProducts/${product.id}/workflows?limit=200`)
  if (!workflows.length) {
    log('workflows: none — create them in Xcode (Integrate > Xcode Cloud > Manage Workflows)')
    return EXIT.bad
  }
  for (const w of workflows) {
    log(`workflow: ${w.attributes?.name}  id=${w.id}  enabled=${w.attributes?.isEnabled}`)
  }
  const ui = workflows.find((w) => /ui/i.test(w.attributes?.name || ''))
  if (!ui) log('warn: no workflow name contains "ui"; the local hook keys its mock-host start on that')
  return EXIT.ok
}

async function cmdWorkflows() {
  const { product } = await resolveProduct(token)
  const workflows = await paginate(`/v1/ciProducts/${product.id}/workflows?limit=200`)
  for (const w of workflows) {
    log(`${w.attributes?.name}\t${w.id}\t${w.attributes?.isEnabled ? 'enabled' : 'disabled'}`)
  }
  return EXIT.ok
}

async function cmdStatus(flags, positional) {
  const { product } = await resolveProduct(token)
  const id = positional[0]
  if (id) {
    const run = await api(`/v1/ciBuildRuns/${id}`)
    printRun(run.data)
    return EXIT.ok
  }
  const wanted = flags.workflow || 'ios-ui'
  const workflow = await resolveWorkflow(token, product.id, wanted)
  let runs = []
  try {
    const page = await api(`/v1/ciBuildRuns?filter[workflow]=${workflow.id}&sort=-number&limit=1`)
    runs = page.data || []
  } catch {
    // Older API surfaces do not filter build runs by workflow; the product
    // listing always works, so degrade instead of failing a read-only command.
    const page = await api(`/v1/ciProducts/${product.id}/buildRuns?sort=-number&limit=5`)
    runs = page.data || []
  }
  const run = runs[0]
  if (!run) {
    log(`${wanted}: no builds yet`)
    return EXIT.ok
  }
  printRun(run, workflow)
  return EXIT.ok
}

function printRun(run, workflow) {
  const a = run.attributes || {}
  const commit = a.sourceCommit ? ` commit=${(a.sourceCommit.commitSha || '').slice(0, 10)}` : ''
  log(
    `${workflow ? `${workflow.attributes?.name} ` : ''}#${a.number ?? '?'} ${a.executionProgress || '?'}/${
      a.completionStatus || '-'
    }${commit}`,
  )
  if (a.startURL) log(`  ${a.startURL}`)
  if (a.finishedDate) log(`  finished ${a.finishedDate}`)
}

async function cmdWatch(flags, positional) {
  const id = positional[0]
  if (!id) throw new UsageError('watch needs a build run id')
  const timeoutMs = Number(flags.timeout || 150) * 60 * 1000
  const startedAt = Date.now()
  let last = ''
  const minutes = () => String(Math.floor((Date.now() - startedAt) / 60000)).padStart(2, '0')
  for (;;) {
    const a = (await api(`/v1/ciBuildRuns/${id}`)).data.attributes || {}
    const line = `${a.executionProgress || '?'}/${a.completionStatus || '-'}`
    if (line !== last) {
      log(`  [${minutes()}m] ${line}`)
      last = line
    }
    if (a.executionProgress === 'COMPLETE') {
      log(`finished: ${a.completionStatus}`)
      if (a.completionStatus === 'SUCCEEDED') return EXIT.ok
      if (a.completionStatus === 'CANCELED' || a.completionStatus === 'SKIPPED') return EXIT.cancelled
      printIssues(await collectIssues(id).catch(() => []))
      return EXIT.failed
    }
    if (Date.now() - startedAt > timeoutMs) {
      log(`still running after ${flags.timeout || 150} min; check the build in App Store Connect`)
      return EXIT.timeout
    }
    await new Promise((resolve) => setTimeout(resolve, 20000))
  }
}

async function cmdIssues(id) {
  if (!id) throw new UsageError('issues needs a build run id')
  const issues = await collectIssues(token, id)
  printIssues(issues)
  return EXIT.ok
}

async function cmdRun(flags, positional) {
  const wanted = positional[0] || (flags.ui ? 'ios-ui' : '')
  if (!wanted) throw new UsageError('run needs a workflow name or id (or use `ui`)')

  const branch = flags.branch || git(['rev-parse', '--abbrev-ref', 'HEAD'])
  const state = localState(branch)

  if (state.dirty && !flags['allow-dirty']) {
    log(`warn: ${state.dirty.split('\n').length} uncommitted file(s); Xcode Cloud builds the commit, not the worktree`)
  }
  if (!state.remote) {
    throw new UsageError(
      `origin/${branch} does not exist. Xcode Cloud builds the remote ref, so push first:\n  git push -u origin ${branch}`,
    )
  }
  if (state.head && state.current === branch && state.head !== state.remote) {
    if (!flags['allow-stale']) {
      log(`refusing to start: local HEAD ${state.head.slice(0, 10)} != origin/${branch} ${state.remote.slice(0, 10)}`)
      log('Xcode Cloud would build the pushed commit, not this worktree. Push first, or pass --allow-stale.')
      return EXIT.stale
    }
    log(`warn: --allow-stale; cloud will build origin/${branch} ${state.remote.slice(0, 10)}`)
  }

  const { product, app } = await resolveProduct(token)
  const workflow = await resolveWorkflow(token, product.id, wanted)
  const repoId = await repositoryIdOf(token, workflow.id)
  const ref = await gitReferenceId(token, repoId, branch)

  const created = await api('/v1/ciBuildRuns', {
    method: 'POST',
    body: {
      data: {
        type: 'ciBuildRuns',
        attributes: flags.clean ? { clean: true } : {},
        relationships: {
          workflow: { data: { type: 'ciWorkflows', id: workflow.id } },
          sourceBranchOrTag: { data: { type: 'scmGitReferences', id: ref.id } },
        },
      },
    },
  })

  const run = created.data
  const number = run.attributes?.number ?? '?'
  const built = run.attributes?.sourceCommit?.commitSha || ref.attributes?.name
  log(`${app?.attributes?.name || BUNDLE_ID} · ${workflow.attributes?.name} · build #${number}`)
  log(`  ref ${branch} @ ${String(built).slice(0, 10)}  (local HEAD ${state.head.slice(0, 10)})`)
  log(`  run ${run.id}`)
  log(`  appstoreconnect.apple.com/ci/products/${product.id}/runs/${run.id}`)

  if (flags['no-wait']) return EXIT.ok

  const timeoutMs = Number(flags.timeout || 90) * 60 * 1000
  const startedAt = Date.now()
  let last = ''
  for (;;) {
    const current = (await api(`/v1/ciBuildRuns/${run.id}`)).data
    const a = current.attributes || {}
    const stateLine = `${a.executionProgress || '?'}/${a.completionStatus || '-'}`
    if (stateLine !== last) {
      const mins = Math.floor((Date.now() - startedAt) / 60000)
      log(`  [${String(mins).padStart(2, '0')}m] ${stateLine}`)
      last = stateLine
    }
    if (a.executionProgress === 'COMPLETE') {
      const status = a.completionStatus
      log(`  ${workflow.attributes?.name} finished: ${status}`)
      if (status === 'SUCCEEDED') return EXIT.ok
      const issues = await collectIssues(token, run.id).catch(() => [])
      printIssues(issues)
      return status === 'CANCELED' || status === 'SKIPPED' ? EXIT.cancelled : EXIT.failed
    }
    if (Date.now() - startedAt > timeoutMs) {
      log(`  still running after ${flags.timeout || 90} min; check ` + `appstoreconnect.apple.com/ci/products/${product.id}/runs/${run.id}`)
      return EXIT.timeout
    }
    await new Promise((r) => setTimeout(r, 20000))
  }
}

// ---------------------------------------------------------------------- main

function parseFlags(argv) {
  const flags = {}
  const positional = []
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === '--branch' || arg === '--timeout' || arg === '--workflow') {
      flags[arg.slice(2)] = argv[i + 1]
      i += 1
    } else if (arg.startsWith('--')) {
      flags[arg.slice(2)] = true
    } else {
      positional.push(arg)
    }
  }
  return { flags, positional }
}

async function main() {
  const { flags, positional } = parseFlags(process.argv.slice(2))
  const command = positional.shift() || 'doctor'

  if (command === 'doctor') return cmdDoctor()
  if (command === 'setup') return cmdSetup(flags)
  if (command === 'workflows') return cmdWorkflows()
  if (command === 'status') return cmdStatus(flags, positional)
  if (command === 'ui') return cmdRun({ ...flags, ui: true }, ['ios-ui'])
  if (command === 'run') return cmdRun(flags, positional)
  if (command === 'watch') return cmdWatch(flags, positional)
  if (command === 'issues') return cmdIssues(positional[0])

  log('usage: xcode-cloud.mjs doctor | setup [--dry-run] | workflows')
  log('                            ui [--branch B] [--clean] [--no-wait]')
  log('                            run <workflow> [...] | status [id] | watch <id> | issues <id>')
  return EXIT.bad
}

main()
  .then((code) => process.exit(code))
  .catch((error) => {
    if (error instanceof UsageError) {
      console.error(`xcode-cloud: ${error.message}`)
      process.exit(EXIT.bad)
    }
    if (error instanceof ApiError) {
      console.error(`xcode-cloud: API ${error.message}`)
      if (error.status === 401 || error.status === 403) {
        console.error('xcode-cloud: check that the key has Xcode Cloud access and the issuer ID is the right one')
      }
      process.exit(EXIT.bad)
    }
    console.error(`xcode-cloud: ${error.stack || error.message}`)
    process.exit(EXIT.bad)
  })
