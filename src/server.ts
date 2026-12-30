/**
 * Two HTTP surfaces owned by the plugin:
 *
 * 1. Settings routes on the DSH web server (`/selection-assistant/*`), called by
 *    the browser settings page over same-origin fetch.
 * 2. A loopback action server (`127.0.0.1:<random port>`) called by the helper
 *    process with a per-launch bearer token; it streams model output as SSE.
 */
import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import { randomBytes, timingSafeEqual } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { once } from 'node:events'
import type { PermissionScope, ProviderOption, RouteError, Settings, StateDto } from './contract.js'
import { PREVIEW_TEXT, ROUTE_PREFIX, type HelperKind } from './contract.js'
import type { HelperManager } from './helper.js'
import type {
  AskRequest,
  FollowUpCompressionRequest,
  FollowUpRequest,
  FollowUpTurn,
  LlmBridge,
  VisionQuestionRequest,
} from './llm.js'
import type { PluginLogger } from './log.js'
import type { SettingsStore } from './settings.js'

/** Largest JSON body accepted on either surface. */
const MAX_BODY_BYTES = 1024 * 1024

/** Screenshot uploads are base64 JSON; allow a larger one-shot body. */
const MAX_VISION_BODY_BYTES = 20 * 1024 * 1024

/** Largest selection text forwarded to the model. */
const MAX_SELECTION_CHARS = 20_000

/** Sanitize the follow-up dialog history sent by the helper. */
function parseFollowUpHistory(raw: unknown): FollowUpTurn[] {
  if (!Array.isArray(raw)) return []
  const turns: FollowUpTurn[] = []
  for (const entry of raw.slice(-40)) {
    if (typeof entry !== 'object' || entry === null) continue
    const role = (entry as { role?: unknown }).role
    const content = (entry as { content?: unknown }).content
    if ((role === 'user' || role === 'assistant') && typeof content === 'string' && content.trim() !== '') {
      turns.push({ role, content: content.slice(0, 24_000) })
    }
  }
  return turns
}

/** Structural web-server registration used by the settings surface. */
export interface WebServerLike {
  register(route: {
    kind: 'exact' | 'prefix'
    path: string
    handler: (req: IncomingMessage, res: ServerResponse) => void | Promise<void>
  }): () => void
}

/** Everything the HTTP surfaces read from the plugin instance. */
export interface ServerDeps {
  dataDir: string
  logPath: string
  pluginLogPath: string
  version: string
  settings: SettingsStore
  llm: LlmBridge
  helper: HelperManager
  logger: PluginLogger
  helperPath: () => string
  helperKind: () => HelperKind
  platformSupported: () => boolean
  platformReason: () => string
  /** Open the OS permission pane; macOS only, throws elsewhere. */
  openPermissions: () => Promise<void>
  /** Open the macOS Input Monitoring pane (27.3 event-tap path). */
  openInputMonitoring: () => Promise<void>
  onSettingsSaved: (next: Settings) => void
}

/** One helper-reported status frame. */
interface StatusFrame {
  state?: unknown
  message?: unknown
  permissions?: { accessibility?: unknown; inputMonitoring?: unknown; scope?: unknown }
}

/** Write one JSON response. */
function sendJson(res: ServerResponse, status: number, body: unknown): void {
  if (res.headersSent) return
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  })
  res.end(JSON.stringify(body))
}

/** Write one structured failure. */
function fail(res: ServerResponse, status: number, code: string, message: string): void {
  const body: { ok: false; error: RouteError } = { ok: false, error: { code, message } }
  sendJson(res, status, body)
}

/** Read a JSON request body with a byte cap. */
async function readJsonBody(req: IncomingMessage, maxBytes: number = MAX_BODY_BYTES): Promise<unknown> {
  const chunks: Buffer[] = []
  let total = 0
  for await (const chunk of req) {
    const buffer = typeof chunk === 'string' ? Buffer.from(chunk) : (chunk as Buffer)
    total += buffer.length
    if (total > maxBytes) throw new Error(`请求体超过 ${String(Math.round(maxBytes / 1024 / 1024))} MB 上限。`)
    chunks.push(buffer)
  }
  if (chunks.length === 0) return undefined
  const text = Buffer.concat(chunks).toString('utf8').trim()
  if (text === '') return undefined
  return JSON.parse(text)
}

/** Compare the bearer token without leaking length or content through timing. */
function tokenMatches(header: string | undefined, token: string): boolean {
  if (header === undefined) return false
  const prefix = 'Bearer '
  if (!header.startsWith(prefix)) return false
  const provided = Buffer.from(header.slice(prefix.length), 'utf8')
  const expected = Buffer.from(token, 'utf8')
  return provided.length === expected.length && timingSafeEqual(provided, expected)
}

/** Write one SSE frame and respect backpressure. */
async function writeEvent(res: ServerResponse, event: string, data: unknown): Promise<void> {
  const frame = `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`
  if (!res.write(frame)) await once(res, 'drain')
}

/** Current plugin state for the settings page. */
export function buildState(deps: ServerDeps): StateDto {
  const settings = deps.settings.get()
  const helper = deps.helper.getStatus()
  const defaults = deps.llm.defaults()
  return {
    settings,
    helper,
    platform: {
      os: process.platform,
      arch: process.arch,
      helper: deps.helperPath(),
      helperKind: deps.helperKind(),
      supported: deps.platformSupported(),
      reason: deps.platformReason(),
      permissions: deps.helper.getPermissions(),
    },
    defaults,
    paths: { dataDir: deps.dataDir, log: deps.logPath },
    version: deps.version,
  }
}

/** Tail of a text file, or an empty string when unreadable. */
function tailFile(path: string, maxLines: number): string {
  try {
    if (!existsSync(path)) return ''
    const text = readFileSync(path, 'utf8')
    const lines = text.split(/\r?\n/)
    return lines.slice(Math.max(0, lines.length - maxLines)).join('\n')
  } catch {
    return ''
  }
}

/**
 * Build the `/selection-assistant` prefix handler used by the settings page.
 * @param deps - plugin instance state.
 * @returns A web-server compatible handler.
 */
export function createSettingsHandler(deps: ServerDeps): (req: IncomingMessage, res: ServerResponse) => Promise<void> {
  return async (req, res) => {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1')
    const path = url.pathname
    const method = req.method ?? 'GET'
    try {
      if (path === `${ROUTE_PREFIX}/state`) {
        if (method !== 'GET') return fail(res, 405, 'method-not-allowed', '该路由只支持 GET。')
        return sendJson(res, 200, { ok: true, state: buildState(deps) })
      }
      if (path === `${ROUTE_PREFIX}/models`) {
        if (method !== 'GET') return fail(res, 405, 'method-not-allowed', '该路由只支持 GET。')
        const providers: ProviderOption[] = await deps.llm.providers()
        return sendJson(res, 200, { ok: true, providers, defaults: deps.llm.defaults() })
      }
      if (path === `${ROUTE_PREFIX}/settings`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        const body = await readJsonBody(req)
        const patch = (body as { patch?: unknown } | undefined)?.patch
        if (typeof patch !== 'object' || patch === null || Array.isArray(patch)) {
          return fail(res, 400, 'bad-request', '请求体必须是 { "patch": { ... } }。')
        }
        const next = deps.settings.patch(patch as Parameters<SettingsStore['patch']>[0])
        deps.onSettingsSaved(next)
        deps.logger.info('settings saved from the settings page')
        return sendJson(res, 200, { ok: true, state: buildState(deps) })
      }
      if (path === `${ROUTE_PREFIX}/test`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        const body = (await readJsonBody(req)) as { provider?: unknown; model?: unknown; text?: unknown } | undefined
        const provider = typeof body?.provider === 'string' ? body.provider : ''
        const model = typeof body?.model === 'string' ? body.model : ''
        const sample = typeof body?.text === 'string' && body.text.trim() !== '' ? body.text : PREVIEW_TEXT
        const settings = deps.settings.get()
        const controller = new AbortController()
        res.on('close', () => controller.abort())
        const timeout = setTimeout(() => controller.abort(), 90_000)
        timeout.unref?.()
        try {
          const text = await deps.llm.complete(sample, settings, provider, model, controller.signal)
          return sendJson(res, 200, { ok: true, text, provider: provider || settings.model.provider, model: model || settings.model.model })
        } finally {
          clearTimeout(timeout)
        }
      }
      if (path === `${ROUTE_PREFIX}/helper/restart`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        await deps.helper.restart()
        return sendJson(res, 200, { ok: true, state: buildState(deps) })
      }
      if (path === `${ROUTE_PREFIX}/helper/open-permissions`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        try {
          await deps.openPermissions()
        } catch (error) {
          return fail(res, 409, 'open-permissions-failed', error instanceof Error ? error.message : '无法打开系统设置。')
        }
        return sendJson(res, 200, { ok: true })
      }
      if (path === `${ROUTE_PREFIX}/helper/open-input-monitoring`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        try {
          await deps.openInputMonitoring()
        } catch (error) {
          return fail(res, 409, 'open-input-monitoring-failed', error instanceof Error ? error.message : '无法打开输入监控设置。')
        }
        return sendJson(res, 200, { ok: true })
      }
      if (path === `${ROUTE_PREFIX}/helper/request-accessibility`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        try {
          deps.helper.requestAccessibility()
        } catch (error) {
          return fail(res, 409, 'request-accessibility-failed', error instanceof Error ? error.message : '无法请求辅助功能授权。')
        }
        return sendJson(res, 200, { ok: true })
      }
      if (path === `${ROUTE_PREFIX}/helper/preview`) {
        if (method !== 'POST') return fail(res, 405, 'method-not-allowed', '该路由只支持 POST。')
        const body = (await readJsonBody(req)) as { text?: unknown } | undefined
        const sample = typeof body?.text === 'string' && body.text.trim() !== '' ? body.text : PREVIEW_TEXT
        try {
          deps.helper.preview(sample)
        } catch (error) {
          return fail(res, 409, 'helper-not-running', error instanceof Error ? error.message : '助手进程未在运行。')
        }
        return sendJson(res, 200, { ok: true })
      }
      if (path === `${ROUTE_PREFIX}/logs`) {
        if (method !== 'GET') return fail(res, 405, 'method-not-allowed', '该路由只支持 GET。')
        const requested = Number(url.searchParams.get('lines') ?? '200')
        const lines = Number.isFinite(requested) ? Math.min(1000, Math.max(20, Math.trunc(requested))) : 200
        const helperText = tailFile(deps.logPath, lines)
        const pluginText = tailFile(deps.pluginLogPath, Math.max(20, Math.trunc(lines / 2)))
        const text = `===== plugin.log =====\n${pluginText}\n\n===== helper.log =====\n${helperText}`
        return sendJson(res, 200, { ok: true, path: deps.logPath, text })
      }
      return fail(res, 404, 'unknown-route', `未知路由 ${path}`)
    } catch (error) {
      deps.logger.error(`settings route failed: ${path}: ${error instanceof Error ? error.message : String(error)}`)
      if (!res.headersSent) return fail(res, 500, 'internal', error instanceof Error ? error.message : '内部错误。')
    }
  }
}

/** Loopback HTTP server the helper calls. */
export class ActionServer {
  /** Random bearer token regenerated on every plugin start. */
  readonly token = randomBytes(32).toString('hex')

  private server: Server | undefined
  private port = 0
  private closed = false

  /**
   * @param deps - plugin instance state.
   */
  constructor(private readonly deps: ServerDeps) {}

  /** Endpoint descriptor for the helper config, once listening. */
  get endpoint(): { url: string; token: string } | undefined {
    if (this.server === undefined || this.port === 0) return undefined
    return { url: `http://127.0.0.1:${String(this.port)}`, token: this.token }
  }

  /** Bind an ephemeral loopback port. */
  async start(): Promise<void> {
    if (this.server !== undefined || this.closed) return
    const server = createServer((req, res) => {
      void this.handle(req, res)
    })
    server.on('error', error => {
      this.deps.logger.error(`action server error: ${error.message}`)
    })
    await new Promise<void>((resolveListen, rejectListen) => {
      server.once('error', rejectListen)
      server.listen(0, '127.0.0.1', () => {
        server.off('error', rejectListen)
        resolveListen()
      })
    })
    const address = server.address()
    this.port = typeof address === 'object' && address !== null ? address.port : 0
    this.server = server
    this.deps.logger.info(`action server listening on 127.0.0.1:${String(this.port)}`)
    // Disposal may have raced the asynchronous listen; never leave a listener behind.
    if (this.closed) await this.close()
  }

  /** Close the server and drop every in-flight request. */
  async close(): Promise<void> {
    this.closed = true
    const server = this.server
    this.server = undefined
    this.port = 0
    if (server === undefined) return
    await new Promise<void>(resolveClose => {
      server.close(() => {
        resolveClose()
      })
      server.closeAllConnections()
    })
  }

  /** Route one helper request. */
  private async handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1')
    try {
      if (url.pathname === '/v1/health' && req.method === 'GET') {
        return sendJson(res, 200, { ok: true })
      }
      if (!tokenMatches(req.headers.authorization, this.token)) {
        return fail(res, 401, 'unauthorized', '助手 token 无效。')
      }
      if (url.pathname === '/v1/status' && req.method === 'POST') {
        const body = (await readJsonBody(req)) as StatusFrame | undefined
        const permissions = body?.permissions
        const accessibility = permissions?.accessibility
        if (typeof accessibility === 'boolean') this.deps.helper.setAccessibility(accessibility)
        if (typeof permissions?.inputMonitoring === 'boolean') {
          this.deps.helper.setInputMonitoring(permissions.inputMonitoring)
        }
        if (permissions?.scope === 'none' || permissions?.scope === 'some' || permissions?.scope === 'all') {
          this.deps.helper.setPermissionScope(permissions.scope as PermissionScope)
        }
        // A macOS helper only reports ready after its event tap is installed, so
        // readiness implies the Accessibility grant even if the frame omits it.
        if (body?.state === 'ready' && process.platform === 'darwin' && typeof accessibility !== 'boolean') {
          this.deps.helper.setAccessibility(true)
        }
        if (body?.state === 'ready') this.deps.helper.markReady()
        else if (body?.state === 'error') this.deps.helper.markError(typeof body.message === 'string' ? body.message : '助手报告错误。')
        return sendJson(res, 200, { ok: true })
      }
      if (url.pathname === '/v1/log' && req.method === 'POST') {
        const body = (await readJsonBody(req)) as { level?: unknown; message?: unknown } | undefined
        const level = body?.level === 'error' || body?.level === 'warn' || body?.level === 'debug' ? body.level : 'info'
        this.deps.logger.log(level, `[helper] ${typeof body?.message === 'string' ? body.message : ''}`)
        return sendJson(res, 200, { ok: true })
      }
      if (url.pathname === '/v1/action' && req.method === 'POST') {
        return await this.streamAction(req, res)
      }
      if (url.pathname === '/v1/compress' && req.method === 'POST') {
        return await this.streamCompress(req, res)
      }
      if (url.pathname === '/v1/vision' && req.method === 'POST') {
        return await this.streamVision(req, res)
      }
      if (url.pathname === '/v1/ask' && req.method === 'POST') {
        return await this.streamAsk(req, res)
      }
      return fail(res, 404, 'unknown-route', `未知路由 ${url.pathname}`)
    } catch (error) {
      this.deps.logger.error(`action server request failed: ${error instanceof Error ? error.message : String(error)}`)
      if (!res.headersSent) fail(res, 500, 'internal', error instanceof Error ? error.message : '内部错误。')
      else res.end()
    }
  }

  /** Stream one action's model output as server-sent events. */
  private async streamAction(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const body = (await readJsonBody(req)) as
      | { actionId?: unknown; text?: unknown; requestId?: unknown; followUp?: unknown }
      | undefined
    const actionId = typeof body?.actionId === 'string' ? body.actionId : ''
    const text = typeof body?.text === 'string' ? body.text : ''
    const rawFollowUp =
      typeof body?.followUp === 'object' && body.followUp !== null && !Array.isArray(body.followUp)
        ? (body.followUp as Record<string, unknown>)
        : undefined
    const question = typeof rawFollowUp?.question === 'string' ? rawFollowUp.question.trim() : ''
    const isFollowUp = rawFollowUp !== undefined
    if (isFollowUp) {
      if (question === '') return fail(res, 400, 'bad-request', '追问内容不能为空。')
      if (text.trim() === '') return fail(res, 400, 'bad-request', '缺少 text。')
    } else if (actionId === '' || text.trim() === '') {
      return fail(res, 400, 'bad-request', '缺少 actionId 或 text。')
    }
    if (text.length > MAX_SELECTION_CHARS) {
      return fail(res, 413, 'too-long', `选中文本超过 ${String(MAX_SELECTION_CHARS)} 字上限。`)
    }
    const settings = this.deps.settings.get()
    const action = settings.actions.find(entry => entry.id === actionId)
    if (actionId !== '' && action === undefined) {
      return fail(res, 404, 'unknown-action', `动作 ${actionId} 不存在。`)
    }
    if (!isFollowUp && action === undefined) {
      return fail(res, 404, 'unknown-action', `动作 ${actionId} 不存在。`)
    }
    if (!isFollowUp && action !== undefined && action.kind !== 'llm') {
      return fail(res, 400, 'local-action', `动作 ${actionId} 在助手端本地执行，不需要模型。`)
    }
    const followUp: FollowUpRequest | undefined = isFollowUp
      ? {
          question,
          answer: typeof rawFollowUp?.answer === 'string' ? rawFollowUp.answer.slice(0, 48_000) : '',
          label: typeof rawFollowUp?.label === 'string' ? rawFollowUp.label.slice(0, 80) : '',
          summary: typeof rawFollowUp?.summary === 'string' ? rawFollowUp.summary.slice(0, 24_000) : '',
          history: parseFollowUpHistory(rawFollowUp?.history),
        }
      : undefined
    const controller = new AbortController()
    const abort = (): void => controller.abort()
    res.on('close', abort)
    req.on('close', abort)
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-store',
      Connection: 'keep-alive',
    })
    res.flushHeaders?.()
    try {
      const presetLabel = settings.language.ui === 'en' ? 'Follow up' : '追问'
      const actionLabel =
        action === undefined
          ? ''
          : settings.language.ui === 'en'
            ? action.labelEn || action.labelZh
            : action.labelZh || action.labelEn
      const label = isFollowUp ? followUp?.label || actionLabel || presetLabel : actionLabel
      await writeEvent(res, 'meta', {
        provider: '',
        model: '',
        label,
        requestId: typeof body?.requestId === 'string' ? body.requestId : '',
      })
      let provider = ''
      let model = ''
      const stream =
        followUp !== undefined
          ? this.deps.llm.runFollowUp(action, text, followUp, settings, controller.signal)
          : this.deps.llm.runAction(action as NonNullable<typeof action>, text, settings, controller.signal)
      for await (const chunk of stream) {
        if (controller.signal.aborted) break
        if (chunk.type === 'meta') {
          provider = chunk.provider
          model = chunk.model
          await writeEvent(res, 'meta', { provider, model, label })
          continue
        }
        if (chunk.type === 'delta') {
          await writeEvent(res, 'delta', { text: chunk.text })
          continue
        }
        await writeEvent(res, 'done', { reason: chunk.reason })
        res.end()
        return
      }
      if (!res.writableEnded) {
        await writeEvent(res, 'done', { reason: 'aborted' })
        res.end()
      }
    } catch (error) {
      // LlmError and LanguageOverlapError carry a machine code; the helper turns
      // this SSE error frame into the result-window message. A language overlap
      // is thrown by the prompt builder before any model call is started.
      const code = (error as { code?: unknown }).code
      const message = error instanceof Error ? error.message : '模型调用失败。'
      this.deps.logger.error(`action ${actionId || 'follow-up'} failed: ${message}`)
      if (!res.writableEnded) {
        try {
          await writeEvent(res, 'error', { code: typeof code === 'string' ? code : 'llm-failed', message })
        } catch {
          // Client already went away.
        }
        res.end()
      }
    }
  }

  /** Stream compression of older follow-up turns into a rolling summary. */
  private async streamCompress(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const body = (await readJsonBody(req)) as
      | { actionId?: unknown; text?: unknown; requestId?: unknown; summary?: unknown; history?: unknown }
      | undefined
    const actionId = typeof body?.actionId === 'string' ? body.actionId : ''
    const text = typeof body?.text === 'string' ? body.text : ''
    if (text.length > MAX_SELECTION_CHARS) {
      return fail(res, 413, 'too-long', `选中文本超过 ${String(MAX_SELECTION_CHARS)} 字上限。`)
    }
    const summary = typeof body?.summary === 'string' ? body.summary.slice(0, 24_000) : ''
    const history = parseFollowUpHistory(body?.history)
    if (summary.trim() === '' && history.length === 0) {
      return fail(res, 400, 'bad-request', '缺少可压缩的上下文。')
    }
    const settings = this.deps.settings.get()
    const action = settings.actions.find(entry => entry.id === actionId)
    if (actionId !== '' && action === undefined) {
      return fail(res, 404, 'unknown-action', `动作 ${actionId} 不存在。`)
    }
    const request: FollowUpCompressionRequest = { summary, history }
    const controller = new AbortController()
    const abort = (): void => controller.abort()
    res.on('close', abort)
    req.on('close', abort)
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-store',
      Connection: 'keep-alive',
    })
    res.flushHeaders?.()
    try {
      const label = settings.language.ui === 'en' ? 'Compressing context' : '压缩上下文'
      await writeEvent(res, 'meta', {
        provider: '',
        model: '',
        label,
        requestId: typeof body?.requestId === 'string' ? body.requestId : '',
      })
      let provider = ''
      let model = ''
      for await (const chunk of this.deps.llm.compressFollowUp(
        action,
        text,
        request,
        settings,
        controller.signal,
      )) {
        if (controller.signal.aborted) break
        if (chunk.type === 'meta') {
          provider = chunk.provider
          model = chunk.model
          await writeEvent(res, 'meta', { provider, model, label })
          continue
        }
        if (chunk.type === 'delta') {
          await writeEvent(res, 'delta', { text: chunk.text })
          continue
        }
        await writeEvent(res, 'done', { reason: chunk.reason })
        res.end()
        return
      }
      if (!res.writableEnded) {
        await writeEvent(res, 'done', { reason: 'aborted' })
        res.end()
      }
    } catch (error) {
      const code = (error as { code?: unknown }).code
      const message = error instanceof Error ? error.message : '模型调用失败。'
      this.deps.logger.error(`compress ${actionId || 'follow-up'} failed: ${message}`)
      if (!res.writableEnded) {
        try {
          await writeEvent(res, 'error', { code: typeof code === 'string' ? code : 'llm-failed', message })
        } catch {
          // Client already went away.
        }
        res.end()
      }
    }
  }

  /** Stream one screenshot question as SSE. The image is uploaded once per call. */
  private async streamVision(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const body = (await readJsonBody(req, MAX_VISION_BODY_BYTES)) as
      | {
          prompt?: unknown
          images?: unknown
          image?: { data?: unknown; mediaType?: unknown; name?: unknown }
          text?: unknown
          answer?: unknown
          label?: unknown
          history?: unknown
          summary?: unknown
          requestId?: unknown
        }
      | undefined
    const prompt = typeof body?.prompt === 'string' ? body.prompt.trim() : ''
    if (prompt === '') return fail(res, 400, 'bad-request', '缺少 prompt。')
    const allowedMediaTypes = ['image/png', 'image/jpeg', 'image/webp', 'image/gif'] as const
    const rawImages: unknown[] = Array.isArray(body?.images)
      ? body.images
      : typeof body?.image === 'object' && body.image !== null
        ? [body.image]
        : []
    if (rawImages.length === 0) return fail(res, 400, 'bad-request', '缺少有效的图片。')
    if (rawImages.length > 4) return fail(res, 400, 'bad-request', '单条消息最多支持 4 张图片。')
    const images: VisionQuestionRequest['images'] = []
    let totalImageBytes = 0
    for (const raw of rawImages) {
      const entry = (typeof raw === 'object' && raw !== null ? raw : {}) as {
        data?: unknown
        mediaType?: unknown
        name?: unknown
      }
      const rawData = typeof entry.data === 'string' ? entry.data : ''
      const mediaType = typeof entry.mediaType === 'string' ? entry.mediaType : ''
      if (rawData === '' || !(allowedMediaTypes as readonly string[]).includes(mediaType)) {
        return fail(res, 400, 'bad-request', '缺少有效的图片。')
      }
      const imageBytes = Buffer.from(rawData, 'base64')
      if (imageBytes.length === 0) return fail(res, 400, 'bad-request', '图片为空。')
      totalImageBytes += imageBytes.length
      if (totalImageBytes > 12 * 1024 * 1024) {
        return fail(res, 413, 'too-large', '图片总大小超过 12 MB 上限。')
      }
      images.push({
        data: new Uint8Array(imageBytes),
        mediaType: mediaType as VisionQuestionRequest['images'][number]['mediaType'],
        ...(typeof entry.name === 'string' && entry.name !== '' ? { name: entry.name.slice(0, 120) } : {}),
      })
    }
    const settings = this.deps.settings.get()
    const request: VisionQuestionRequest = {
      prompt,
      images,
      text: typeof body?.text === 'string' ? body.text.slice(0, 20_000) : '',
      answer: typeof body?.answer === 'string' ? body.answer.slice(0, 48_000) : '',
      label: typeof body?.label === 'string' ? body.label.slice(0, 80) : '',
      history: parseFollowUpHistory(body?.history),
      summary: typeof body?.summary === 'string' ? body.summary.slice(0, 12_000) : '',
    }
    const controller = new AbortController()
    const abort = (): void => controller.abort()
    res.on('close', abort)
    req.on('close', abort)
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-store',
      Connection: 'keep-alive',
    })
    res.flushHeaders?.()
    try {
      const label =
        typeof body?.label === 'string' && body.label.trim() !== ''
          ? body.label.trim().slice(0, 80)
          : settings.language.ui === 'en'
            ? 'Screenshot Q&A'
            : '截图提问'
      await writeEvent(res, 'meta', {
        provider: '',
        model: '',
        label,
        requestId: typeof body?.requestId === 'string' ? body.requestId : '',
      })
      let provider = ''
      let model = ''
      for await (const chunk of this.deps.llm.runVisionQuestion(undefined, request, settings, controller.signal)) {
        if (controller.signal.aborted) break
        if (chunk.type === 'meta') {
          provider = chunk.provider
          model = chunk.model
          await writeEvent(res, 'meta', { provider, model, label })
          continue
        }
        if (chunk.type === 'delta') {
          await writeEvent(res, 'delta', { text: chunk.text })
          continue
        }
        await writeEvent(res, 'done', { reason: chunk.reason })
        res.end()
        return
      }
      if (!res.writableEnded) {
        await writeEvent(res, 'done', { reason: 'aborted' })
        res.end()
      }
    } catch (error) {
      const code = (error as { code?: unknown }).code
      const message = error instanceof Error ? error.message : '模型调用失败。'
      this.deps.logger.error(`vision failed: ${message}`)
      if (!res.writableEnded) {
        try {
          await writeEvent(res, 'error', { code: typeof code === 'string' ? code : 'llm-failed', message })
        } catch {
          // Client already went away.
        }
        res.end()
      }
    }
  }

  /** Stream one general Ask turn (quick answer or web query with citations). */
  private async streamAsk(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const body = (await readJsonBody(req)) as
      | {
          prompt?: unknown
          text?: unknown
          history?: unknown
          summary?: unknown
          actionId?: unknown
          label?: unknown
          requestId?: unknown
        }
      | undefined
    const prompt = typeof body?.prompt === 'string' ? body.prompt.trim() : ''
    if (prompt === '') return fail(res, 400, 'bad-request', '缺少 prompt。')
    const text = typeof body?.text === 'string' ? body.text : ''
    if (text.length > MAX_SELECTION_CHARS) {
      return fail(res, 413, 'too-long', `选中文本超过 ${String(MAX_SELECTION_CHARS)} 字上限。`)
    }
    const actionId = typeof body?.actionId === 'string' ? body.actionId : ''
    const settings = this.deps.settings.get()
    const action = settings.actions.find(entry => entry.id === actionId)
    if (actionId !== '' && action === undefined) {
      return fail(res, 404, 'unknown-action', `动作 ${actionId} 不存在。`)
    }
    const request: AskRequest = {
      prompt,
      text,
      history: parseFollowUpHistory(body?.history),
      summary: typeof body?.summary === 'string' ? body.summary.slice(0, 12_000) : '',
    }
    const controller = new AbortController()
    const abort = (): void => controller.abort()
    res.on('close', abort)
    req.on('close', abort)
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-store',
      Connection: 'keep-alive',
    })
    res.flushHeaders?.()
    try {
      const actionLabel =
        action === undefined
          ? ''
          : settings.language.ui === 'en'
            ? action.labelEn || action.labelZh
            : action.labelZh || action.labelEn
      const label =
        typeof body?.label === 'string' && body.label.trim() !== ''
          ? body.label.trim().slice(0, 80)
          : actionLabel || (settings.language.ui === 'en' ? 'Ask' : '提问')
      await writeEvent(res, 'meta', {
        provider: '',
        model: '',
        label,
        requestId: typeof body?.requestId === 'string' ? body.requestId : '',
      })
      let provider = ''
      let model = ''
      for await (const chunk of this.deps.llm.runAsk(action, request, settings, controller.signal)) {
        if (controller.signal.aborted) break
        if (chunk.type === 'meta') {
          provider = chunk.provider
          model = chunk.model
          await writeEvent(res, 'meta', { provider, model, label })
          continue
        }
        if (chunk.type === 'delta') {
          await writeEvent(res, 'delta', { text: chunk.text })
          continue
        }
        await writeEvent(res, 'done', { reason: chunk.reason })
        res.end()
        return
      }
      if (!res.writableEnded) {
        await writeEvent(res, 'done', { reason: 'aborted' })
        res.end()
      }
    } catch (error) {
      const code = (error as { code?: unknown }).code
      const message = error instanceof Error ? error.message : '模型调用失败。'
      this.deps.logger.error(`ask ${actionId || 'general'} failed: ${message}`)
      if (!res.writableEnded) {
        try {
          await writeEvent(res, 'error', { code: typeof code === 'string' ? code : 'llm-failed', message })
        } catch {
          // Client already went away.
        }
        res.end()
      }
    }
  }
}

/** Read one route path from the plugin settings surface for diagnostics. */
export function settingsRoutePaths(): string[] {
  return [
    `${ROUTE_PREFIX}/state`,
    `${ROUTE_PREFIX}/settings`,
    `${ROUTE_PREFIX}/models`,
    `${ROUTE_PREFIX}/test`,
    `${ROUTE_PREFIX}/helper/restart`,
    `${ROUTE_PREFIX}/helper/open-permissions`,
    `${ROUTE_PREFIX}/helper/open-input-monitoring`,
    `${ROUTE_PREFIX}/helper/request-accessibility`,
    `${ROUTE_PREFIX}/helper/preview`,
    `${ROUTE_PREFIX}/logs`,
  ]
}
