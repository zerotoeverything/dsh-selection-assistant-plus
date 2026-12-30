import assert from 'node:assert/strict'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  ActionServer,
  LlmBridge,
  SettingsStore,
  buildAskPrompt,
  buildVisionPrompt,
  createDefaultSettings,
  sanitizeSettings,
} from '../lib/index.js'

// --- Settings: default Ask action and legacy copy migration ---
const defaults = createDefaultSettings()
const defaultAsk = defaults.actions.find(action => action.id === 'ask')
assert.ok(defaultAsk, 'default settings should include ask')
assert.equal(defaultAsk.kind, 'llm')
assert.equal(defaultAsk.labelZh, '提问')
assert.equal(defaultAsk.icon, 'ask')
assert.ok(!defaults.actions.some(action => action.id === 'copy' && action.kind === 'copy'))

const legacy = createDefaultSettings()
legacy.actions = legacy.actions.map(action =>
  action.id === 'ask'
    ? {
        ...action,
        id: 'copy',
        kind: 'copy',
        preset: 'custom',
        labelZh: '复制',
        labelEn: 'Copy',
        icon: 'copy',
        order: 55,
        model: { provider: 'old-provider', model: 'old-model' },
      }
    : action,
)
const migrated = sanitizeSettings(legacy)
const migratedAsk = migrated.actions.find(action => action.id === 'ask')
assert.ok(migratedAsk)
assert.equal(migratedAsk.kind, 'llm')
assert.equal(migratedAsk.preset, 'ask')
assert.equal(migratedAsk.order, 55)
assert.equal(migratedAsk.model.provider, 'old-provider')
assert.ok(!migrated.actions.some(action => action.id === 'copy'))

// --- Prompt composition with selection/answer/history/summary ---
const settings = createDefaultSettings()
const askPrompt = buildAskPrompt(
  {
    prompt: '解释这个公式',
    text: '选中文字 E=mc^2',
    history: [
      { role: 'user', content: '旧问' },
      { role: 'assistant', content: '旧答' },
    ],
    summary: '摘要',
  },
  settings,
)
assert.match(askPrompt.system, /通用 AI 助手/)
assert.match(askPrompt.user, /选中文字 E=mc\^2/)
assert.match(askPrompt.user, /旧问/)
assert.match(askPrompt.user, /旧答/)
assert.match(askPrompt.user, /摘要/)
assert.match(askPrompt.user, /解释这个公式/)

const visionPrompt = buildVisionPrompt(
  {
    prompt: '结合原文解释这两张图',
    images: [],
    text: '原始选区文字',
    answer: '原始回答',
    label: '解释',
    summary: '摘要A',
    history: [{ role: 'user', content: '旧问' }, { role: 'assistant', content: '旧答' }],
  },
  settings,
)
assert.match(visionPrompt.system, /图片\/截图助手/)
assert.match(visionPrompt.user, /原始选区文字/)
assert.match(visionPrompt.user, /原始回答/)
assert.match(visionPrompt.user, /摘要A/)
assert.match(visionPrompt.user, /旧问/)
assert.match(visionPrompt.user, /结合原文解释这两张图/)

// --- LlmBridge Ask: quick answer, auto web search, forced URL, fallback ---
let routerDecision = 'ANSWER'
let webFail = false
let webEmpty = false
const calls = []
const webCalls = []
const service = {
  listProviders() {
    return []
  },
  async listModels() {
    return []
  },
  async resolveModelInfo() {
    return { inputModalities: ['text', 'image'] }
  },
  stream(options) {
    calls.push(options)
    const isRouter = options.maxTokens === 8
    return (async function* () {
      yield { type: 'text-delta', text: isRouter ? routerDecision : '最终回答' }
      yield { type: 'finish', reason: { kind: 'stop' } }
    })()
  },
}
const defaultModel = () => ({ currentSelection: () => ({ provider: 'p', model: 'm' }) })
const saved = []
const attachments = {
  async saveImage(input) {
    saved.push(input)
    return {
      attachmentId: `att-${saved.length}`,
      mediaType: input.mediaType,
      bytes: input.data.length,
      width: 10,
      height: 10,
    }
  },
}
const web = {
  async search(request) {
    webCalls.push({ kind: 'search', ...request })
    if (webFail) throw new Error('search down')
    if (webEmpty) return { content: '', sources: [], truncated: false }
    return {
      content: '搜索摘要内容',
      sources: [
        { url: 'https://a.example/1', title: 'A', snippet: 'A snippet' },
        { url: 'https://b.example/2', title: 'B' },
        { url: 'https://c.example/3', title: 'C' },
        { url: 'https://d.example/4', title: 'D' },
      ],
      truncated: false,
    }
  },
  async fetch(request) {
    webCalls.push({ kind: 'fetch', url: request.url })
    return {
      url: request.url,
      statusCode: 200,
      body: { kind: 'html', content: `<html><body><script>bad()</script><p>Page text ${request.url}</p></body></html>` },
      truncated: false,
    }
  },
}
const controller = new AbortController()
const bridgeWithWeb = new LlmBridge(() => service, defaultModel, () => attachments, () => web)
const bridgeNoWeb = new LlmBridge(() => service, defaultModel, () => attachments, () => undefined)

async function collect(bridge, request) {
  let output = ''
  for await (const chunk of bridge.runAsk(undefined, request, settings, controller.signal)) {
    if (chunk.type === 'delta') output += chunk.text
  }
  return output
}

// Local answer: router + answer, no web calls.
routerDecision = 'ANSWER'
webCalls.length = 0
calls.length = 0
assert.equal(await collect(bridgeWithWeb, { prompt: '什么是哈希表？' }), '最终回答')
assert.equal(calls.length, 2)
assert.equal(calls[0].maxTokens, 8)
assert.equal(calls[1].maxTokens, 16384)
assert.equal(webCalls.length, 0)

// Web decision: 1 search + at most 3 fetches + one answer call.
routerDecision = 'SEARCH'
webCalls.length = 0
calls.length = 0
assert.equal(await collect(bridgeWithWeb, { prompt: '今天有什么新闻？' }), '最终回答')
assert.equal(calls.length, 2)
assert.equal(webCalls.filter(call => call.kind === 'search').length, 1)
assert.equal(webCalls.filter(call => call.kind === 'fetch').length, 3)
assert.equal(webCalls[0].maxResults, 5)
assert.equal(webCalls[0].llmProvider, 'p')
const webPrompt = JSON.stringify(calls[1].messages)
assert.match(webPrompt, /参考资料/)
assert.match(webPrompt, /参考链接/)
assert.match(webPrompt, /Page text https:\/\/a\.example\/1/)
assert.ok(!webPrompt.includes('bad()'), 'script content should be stripped')

// URL in the prompt forces web retrieval without a router call.
routerDecision = 'ANSWER'
webCalls.length = 0
calls.length = 0
assert.equal(await collect(bridgeWithWeb, { prompt: '总结 https://example.com/x 的内容' }), '最终回答')
assert.equal(calls.length, 1)
assert.equal(calls[0].maxTokens, 16384)
assert.equal(webCalls.filter(call => call.kind === 'search').length, 1)

// Search failure falls back to a plain answer with a notice.
routerDecision = 'SEARCH'
webFail = true
calls.length = 0
const failed = await collect(bridgeWithWeb, { prompt: '查一下天气' })
assert.match(failed, /联网搜索失败/)
assert.match(failed, /最终回答/)
assert.equal(calls.length, 2)
webFail = false

// No result falls back too.
webEmpty = true
const empty = await collect(bridgeWithWeb, { prompt: '查一下天气' })
assert.match(empty, /没有检索到相关网页结果/)
assert.match(empty, /最终回答/)
webEmpty = false

// Without a web service: plain answer only, no router call.
calls.length = 0
assert.equal(await collect(bridgeNoWeb, { prompt: '什么是哈希表？' }), '最终回答')
assert.equal(calls.length, 1)

// Multi-image vision prompt and attachments.
calls.length = 0
saved.length = 0
const png = Buffer.from('fake-png').toString('base64')
let visionOutput = ''
for await (const chunk of bridgeWithWeb.runVisionQuestion(
  undefined,
  {
    prompt: '比较两张图',
    images: [
      { data: new Uint8Array(Buffer.from('fake-png')), mediaType: 'image/png', name: 'one.png' },
      { data: new Uint8Array(Buffer.from('fake-png')), mediaType: 'image/png', name: 'two.png' },
    ],
    text: '原文',
    answer: '原回答',
    label: '解释',
  },
  settings,
  controller.signal,
)) {
  if (chunk.type === 'delta') visionOutput += chunk.text
}
assert.equal(visionOutput, '最终回答')
assert.equal(saved.length, 2)
const visionCall = calls.at(-1)
const visionContent = visionCall.messages[0].content
assert.equal(visionContent.filter(block => block.type === 'image').length, 2)
assert.match(visionContent[0].text, /比较两张图/)
assert.match(visionContent[0].text, /原文/)

// --- ActionServer routes ---
const dataDir = mkdtempSync(join(tmpdir(), 'plus-host-test-'))
const store = new SettingsStore(dataDir)
const logger = { info() {}, warn() {}, error() {}, debug() {}, log() {} }
const helperStub = {
  setAccessibility() {},
  setInputMonitoring() {},
  setPermissionScope() {},
  markReady() {},
  markError() {},
  preview() {},
}
const server = new ActionServer({
  dataDir,
  logPath: join(dataDir, 'helper.log'),
  pluginLogPath: join(dataDir, 'plugin.log'),
  version: '0.3.1-test',
  settings: store,
  llm: bridgeWithWeb,
  helper: helperStub,
  logger,
  helperPath: () => '',
  helperKind: () => 'swift',
  platformSupported: () => true,
  platformReason: () => '',
  openPermissions: async () => {},
  openInputMonitoring: async () => {},
  onSettingsSaved: () => {},
})
await server.start()
const endpoint = server.endpoint
assert.ok(endpoint)
const headers = {
  Authorization: `Bearer ${endpoint.token}`,
  'Content-Type': 'application/json',
}
async function post(path, body, withToken = true) {
  return fetch(endpoint.url + path, {
    method: 'POST',
    headers: withToken ? headers : { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
}

// /v1/ask SSE with optional selection text.
routerDecision = 'ANSWER'
calls.length = 0
const askResponse = await post('/v1/ask', {
  prompt: '  总结这段  ',
  text: '选区上下文',
  history: [{ role: 'user', content: '旧问' }, { role: 'assistant', content: '旧答' }],
  summary: '旧摘要',
  label: '提问',
  actionId: 'ask',
})
assert.equal(askResponse.status, 200)
const askBody = await askResponse.text()
assert.match(askBody, /event: meta/)
assert.match(askBody, /event: delta/)
assert.match(askBody, /最终回答/)
assert.match(askBody, /event: done/)
assert.match(askBody, /提问/)
const askCallPrompt = JSON.stringify(calls[1].messages)
assert.match(askCallPrompt, /选区上下文/)
assert.match(askCallPrompt, /旧摘要/)
assert.match(askCallPrompt, /总结这段/)

// Validation and auth.
assert.equal((await post('/v1/ask', { prompt: '   ' })).status, 400)
assert.equal((await post('/v1/ask', { prompt: 'x', actionId: 'missing' })).status, 404)
assert.equal((await post('/v1/ask', { prompt: 'x', text: 'a'.repeat(20_001) })).status, 413)
assert.equal((await post('/v1/ask', { prompt: 'x' }, false)).status, 401)

// /v1/compress allows an empty selection (Ask dialog).
routerDecision = 'ANSWER'
const compressResponse = await post('/v1/compress', {
  actionId: 'ask',
  text: '',
  summary: '',
  history: [{ role: 'user', content: '一段较早的提问' }, { role: 'assistant', content: '一段较早的回答' }],
})
assert.equal(compressResponse.status, 200)
const compressBody = await compressResponse.text()
assert.match(compressBody, /event: done/)
assert.match(compressBody, /最终回答/)

// /v1/vision accepts multiple images and context, rejects too many.
calls.length = 0
saved.length = 0
const visionResponse = await post('/v1/vision', {
  prompt: '结合原文解释这两张图',
  images: [
    { data: png, mediaType: 'image/png', name: 'a.png' },
    { data: png, mediaType: 'image/png', name: 'b.png' },
  ],
  text: '原始选区文字',
  answer: '原始回答',
  label: '解释',
  history: [{ role: 'user', content: '旧问' }],
  summary: '摘要',
})
assert.equal(visionResponse.status, 200)
const visionBody = await visionResponse.text()
assert.match(visionBody, /event: done/)
assert.match(visionBody, /最终回答/)
assert.equal(saved.length, 2)
assert.equal(calls.at(-1).messages[0].content.filter(block => block.type === 'image').length, 2)
assert.match(JSON.stringify(calls.at(-1).messages), /原始选区文字/)
assert.match(JSON.stringify(calls.at(-1).messages), /原始回答/)
assert.match(JSON.stringify(calls.at(-1).messages), /摘要/)

const tooMany = await post('/v1/vision', {
  prompt: 'x',
  images: Array.from({ length: 5 }, () => ({ data: png, mediaType: 'image/png' })),
})
assert.equal(tooMany.status, 400)
const badType = await post('/v1/vision', {
  prompt: 'x',
  images: [{ data: png, mediaType: 'text/plain' }],
})
assert.equal(badType.status, 400)

await server.close()
rmSync(dataDir, { recursive: true, force: true })
console.log('plus host test: PASS')
