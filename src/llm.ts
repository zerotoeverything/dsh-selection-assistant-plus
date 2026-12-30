/**
 * Bridge from the selection assistant to the DSH `llm` service.
 *
 * The plugin never owns provider credentials or HTTP clients: it asks the host
 * for its configured default model (the desktop profile points that at DeepSeek)
 * and streams through `ctx.llm.prepareCall()/stream()`. A per-action model
 * override wins over the global selection, which wins over the host default.
 */
import type { ActionSettings, ModelOption, ProviderOption, Settings } from './contract.js'
import { SYSTEM_PROMPTS, SYSTEM_PROMPTS_EN, defaultPrompt } from './contract.js'
import { languageLabel, resolveTranslationTarget } from './lang.js'

/** One streamed chunk exposed to the SSE server. */
export type RunChunk =
  | { type: 'meta'; provider: string; model: string }
  | { type: 'delta'; text: string }
  | { type: 'done'; reason: 'stop' | 'max-tokens' | 'aborted' | 'tool-calls' }

/** One completed turn in a follow-up conversation. */
export interface FollowUpTurn {
  role: 'user' | 'assistant'
  content: string
}

/** Context for a follow-up question asked from a result window or the toolbar. */
export interface FollowUpRequest {
  /** The new question or prompt entered in the follow-up dialog. */
  question: string
  /** Full output of the original action, when the follow-up starts from a result window. */
  answer?: string
  /** Label of the original action, used only in the prompt context. */
  label?: string
  /** Earlier follow-up turns in the same dialog, oldest first. */
  history?: FollowUpTurn[]
  /** Rolling summary that replaces turns older than the recent history window. */
  summary?: string
}

/** Input for compressing older follow-up turns into a rolling summary. */
export interface FollowUpCompressionRequest {
  /** Existing rolling summary, if any. */
  summary?: string
  /** Older turns to fold into the summary. */
  history?: FollowUpTurn[]
}

/** Failure with a machine code and a user-facing Chinese message. */
export class LlmError extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message)
    this.name = 'LlmError'
  }
}

/** Structural view of one provider model from the llm service. */
interface LlmModelInfoLike {
  id: string
  name?: string
}

/** Structural view of one provider from the llm service. */
interface LlmProviderInfoLike {
  id: string
  name?: string
}

/** Structural view of `ctx.llm` (the plugin imports no DSH package). */
export interface LlmServiceLike {
  listProviders(): LlmProviderInfoLike[]
  listModels(provider: string): Promise<LlmModelInfoLike[]>
  resolveModelInfo?(
    provider: string,
    model: string,
    signal?: AbortSignal,
  ): Promise<{
    reasoning?: { efforts?: Array<{ id: string; name?: string }>; defaultEffort?: string }
    inputModalities?: readonly string[]
  }>
  prepareCall?(
    config: { provider: string; model: string; reasoningEffort?: string; maxTokens?: number; temperature?: number },
    signal?: AbortSignal,
  ): Promise<{
    config: { provider: string; model: string; reasoningEffort?: string; maxTokens?: number; temperature?: number }
    stream(options: Record<string, unknown>): AsyncIterable<unknown>
  }>
  stream(options: Record<string, unknown>): AsyncIterable<unknown>
}

/** Structural view of `ctx.agentDefaultModel`. */
export interface DefaultModelServiceLike {
  currentSelection(): { provider: string; model: string; reasoningEffort?: string }
}

/** Structural view of the host `ctx.attachments` service (images only). */
export interface ImageAttachmentServiceLike {
  saveImage(input: { data: Uint8Array; mediaType: string; name?: string }): Promise<unknown>
}

/** Structural view of the host `ctx.web` service used for web queries. */
export interface WebSearchSourceLike {
  url: string
  title?: string
  snippet?: string
  summary?: string
  publishedAt?: string
}

export interface WebServiceLike {
  search(
    request: { query: string; maxResults?: number; llmProvider?: string },
    signal?: AbortSignal,
  ): Promise<{ content?: string; sources: readonly WebSearchSourceLike[]; truncated: boolean }>
  fetch(
    request: { url: string },
    signal?: AbortSignal,
  ): Promise<{
    url: string
    statusCode: number
    body: { kind: 'html' | 'text'; content: string }
    truncated: boolean
  }>
}

/** One question in the general "Ask" dialog. */
export interface AskRequest {
  prompt: string
  /** Optional selected text, when the dialog was opened with a selection. */
  text?: string
  history?: FollowUpTurn[]
  summary?: string
}

/** One encoded image sent with a vision request. */
export interface VisionImageInput {
  data: Uint8Array
  mediaType: 'image/png' | 'image/jpeg' | 'image/webp' | 'image/gif'
  name?: string
}

/** One screenshot/image question, with optional dialog context. */
export interface VisionQuestionRequest {
  prompt: string
  images: VisionImageInput[]
  /** Original selected text, when the dialog belongs to a text action. */
  text?: string
  /** Original action answer, when the dialog belongs to a text action. */
  answer?: string
  label?: string
  history?: FollowUpTurn[]
  summary?: string
}

/** What the settings page needs to know about available routes. */
export interface LlmDefaults {
  provider: string
  model: string
  reasoningEffort: string
}

/** Hard output cap for one assistant action; scaled with the selection length. */
const MAX_OUTPUT_TOKENS = 65_536

/** Output token budget: generous enough to keep the output proportionate to the selection. */
function maxTokensForText(text: string): number {
  return Math.min(MAX_OUTPUT_TOKENS, Math.max(16_384, text.length * 4))
}

/** Provider catalog cache lifetime. */
const PROVIDER_CACHE_MS = 60_000

/** Replace every occurrence of a placeholder. */
function replaceAll(haystack: string, needle: string, value: string): string {
  return haystack.split(needle).join(value)
}

/** Direct translation prompt used when the local detector resolved the target. */
function directTranslatePrompt(locale: 'zh' | 'en', targetLabel: string): string {
  if (locale === 'en') {
    return `Translate the following text into ${targetLabel}. Translate the full text completely: do not omit, summarize, or compress content, and keep the output proportionate to the original. Preserve paragraphs, lists, and formatting. Output only the translation.\n\n{{text}}`
  }
  return `把下面的文本翻译成${targetLabel}。完整翻译原文，不要省略、总结或压缩内容，输出篇幅应与原文相称；保留段落、列表和格式结构。只输出译文。\n\n{{text}}`
}

/**
 * Build the system and user messages for one action.
 * Translate actions first pick the target language from the selection so a
 * selection already written in the only configured target fails locally instead
 * of spending a model call.
 * @param action - configured action.
 * @param settings - current settings (language codes and UI locale).
 * @param text - the captured selection.
 * @returns Prompt pair ready for the llm service.
 */
export function buildActionPrompt(
  action: ActionSettings,
  settings: Settings,
  text: string,
): { system: string; user: string } {
  const locale = settings.language.ui
  const preset = action.preset
  const systemDefaults = locale === 'en' ? SYSTEM_PROMPTS_EN : SYSTEM_PROMPTS
  const system = action.systemPrompt.trim() !== '' ? action.systemPrompt : systemDefaults[preset]
  // Translation rule: Chinese -> English, non-Chinese -> Chinese.
  const translateTarget = 'zh'
  const translateFallback = 'en'
  const fallbackLabel = languageLabel(preset === 'translate' ? translateFallback : settings.language.fallback, locale)
  let targetLabel = languageLabel(preset === 'translate' ? translateTarget : settings.language.target, locale)
  let knownSource = false
  if (preset === 'translate') {
    const resolution = resolveTranslationTarget(text, translateTarget, translateFallback)
    targetLabel = languageLabel(resolution.target, locale)
    knownSource = resolution.source.language !== 'unknown'
  }
  const customPrompt = action.prompt.trim() !== ''
  const template = customPrompt
    ? action.prompt
    : knownSource
      ? directTranslatePrompt(locale, targetLabel)
      : defaultPrompt(preset, locale, targetLabel, fallbackLabel)
  let user = template
  user = replaceAll(user, '{{target}}', targetLabel)
  user = replaceAll(user, '{{fallback}}', fallbackLabel)
  user = replaceAll(user, '{{text}}', text)
  if (!template.includes('{{text}}')) user = `${template.trimEnd()}\n\n${text}`
  return { system, user }
}

/** System prompts used for follow-ups; the original action prompt is too narrow. */
const FOLLOWUP_SYSTEM_PROMPTS: Record<'zh' | 'en', string> = {
  zh: '你是划词助手的追问助手。用户此前选中了一段文字，并可能已经通过某个动作得到过回答；现在用户会继续追问或给出新的提示词。请结合选中的原文、已有回答和对话历史直接回答，保持上下文一致，不要重复粘贴已有回答。公式必须用 LaTeX 书写，并放在美元符号定界符内：行内公式用单个美元符号包裹（$...$），独立成行的公式用两个美元符号包裹（$$...$$）；不要把公式放进代码块。',
  en: 'You are the follow-up assistant of a text-selection helper. The user previously selected some text and may already have received an answer from an action. Now the user asks a follow-up question or gives a new prompt. Answer directly using the selected text, the previous answer, and the conversation history; stay consistent with the context and do not repeat the whole previous answer. Write every formula in LaTeX inside dollar-sign delimiters: inline formulas in single dollar signs ($...$), standalone formulas in double dollar signs ($$...$$); do not put formulas in code blocks.',
}

/** Context caps keep follow-up prompts bounded even after long conversations. */
const FOLLOWUP_LIMITS = {
  selection: 20_000,
  answer: 24_000,
  summary: 6_000,
  history: 24_000,
  question: 8_000,
} as const

/** System prompt used when older follow-up turns are compressed into a summary. */
const COMPRESSION_SYSTEM_PROMPTS: Record<'zh' | 'en', string> = {
  zh: '你是对话上下文压缩器。请把已有摘要和需要压缩的较早对话合并成一段简洁、可继续追问的上下文摘要。保留用户的目标与约束、关键事实/数据/结论、重要公式与符号定义、尚未解决的问题；删除寒暄、重复和无用细节；不要编造，不要回答最后的问题，也不要输出对话原文。只输出摘要正文。',
  en: 'You compress conversation context. Merge the existing summary and the older conversation into one concise summary that still supports follow-up questions. Keep the user’s goals and constraints, key facts/data/conclusions, important formulas and symbol definitions, and unresolved questions. Drop greetings, repetition, and irrelevant detail. Do not invent facts, do not answer the latest question, and do not output the original conversation. Output only the summary text.',
}

/** System prompt for screenshot/image questions. */
const VISION_SYSTEM_PROMPTS: Record<'zh' | 'en', string> = {
  zh: '你是划词助手的图片/截图助手。用户会提供一张或多张图片（可能是最近的系统截图、剪贴板贴图或对话中粘贴的图片），以及问题、提示词或此前的文字上下文。请结合可见图片内容和已有上下文回答或执行用户要求；只依据能确认的信息，无法确认时直接说明；需要时用 Markdown 组织答案，公式用 LaTeX（行内 $...$，独立 $$...$$）。',
  en: 'You are the image/screenshot assistant of a text-selection helper. The user provides one or more images (a recent system screenshot, a pasted image, or images attached earlier in the dialog) plus a question, instruction, or earlier text context. Answer using what is visible in the images and the provided context; state when something cannot be confirmed. Use Markdown when helpful, and write formulas in LaTeX (inline $...$, standalone $$...$$).',
}

/** System prompts for the general Ask dialog (no web retrieval). */
const ASK_SYSTEM_PROMPTS: Record<'zh' | 'en', string> = {
  zh: '你是划词助手里的通用 AI 助手。用户可能选中了一段文字，也可能没有选中任何内容；请直接、准确地回答用户的问题或按提示词完成任务。如果提供了选中文字或对话历史，请把它们作为上下文。需要时用 Markdown 组织答案，公式用 LaTeX（行内 $...$，独立 $$...$$）。',
  en: 'You are the general AI assistant inside a text-selection helper. The user may or may not have selected text; answer the question or follow the prompt directly and accurately. Use any selected text or conversation history as context. Use Markdown when helpful and write formulas in LaTeX (inline $...$, standalone $$...$$).',
}

/** System prompt for Ask with web retrieval; citations are mandatory. */
const ASK_WEB_SYSTEM_PROMPTS: Record<'zh' | 'en', string> = {
  zh: '你是划词助手的联网查询助手。你会收到用户问题以及来自网页搜索/抓取的参考资料。请基于这些资料回答并整理信息，不要编造事实；每个关键结论后用 [1]、[2] 等标注来源；回答末尾用“参考链接”列出对应的 Markdown 链接。如果资料不足，请明确说明。',
  en: 'You are the web-query assistant of a text-selection helper. You receive the user question and reference material gathered from web search/fetches. Answer from that material and do not invent facts. Cite sources with [1], [2] after key claims, and end with a “References” list of Markdown links. State clearly when the material is insufficient.',
}

/** Tiny classifier prompt: does this question need web retrieval? */
const ASK_ROUTER_SYSTEM_PROMPTS: Record<'zh' | 'en', string> = {
  zh: '你负责判断回答用户的问题是否需要联网查询最新或外部信息。需要联网时只输出 SEARCH，否则只输出 ANSWER。不要输出其他内容。',
  en: 'Decide whether answering the user question requires web retrieval for current or external information. Output only SEARCH when web search is needed; otherwise output only ANSWER. No other text.',
}

function htmlToReadableText(html: string): string {
  return html
    .replace(/<script[\s\S]*?<\/script>/gi, ' ')
    .replace(/<style[\s\S]*?<\/style>/gi, ' ')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&nbsp;/gi, ' ')
    .replace(/&amp;/gi, '&')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&#39;/gi, "'")
    .replace(/\s+/g, ' ')
    .trim()
}

function appendDialogContext(
  parts: string[],
  text: string,
  history: FollowUpTurn[],
  summary: string,
  english: boolean,
): void {
  const selectedText = text.trim()
  if (selectedText !== '') {
    parts.push(english ? 'Selected text:' : '选中的文字：')
    parts.push(clipFollowUpContext(selectedText, FOLLOWUP_LIMITS.selection, english))
  }
  const summaryText = summary.trim()
  if (summaryText !== '') {
    parts.push(english ? 'Earlier conversation summary:' : '较早对话的摘要：')
    parts.push(clipFollowUpContext(summaryText, FOLLOWUP_LIMITS.summary, english))
  }
  if (history.length > 0) {
    let remaining = FOLLOWUP_LIMITS.history
    const kept: string[] = []
    for (let index = history.length - 1; index >= 0; index -= 1) {
      if (remaining <= 0) break
      const turn = history[index]
      if (turn === undefined) continue
      const content = clipFollowUpContext(turn.content, Math.min(remaining, 8_000), english)
      remaining -= content.length
      const role = turn.role === 'user' ? (english ? 'User' : '用户') : (english ? 'Assistant' : '助手')
      kept.push(`${role}: ${content}`)
    }
    kept.reverse()
    parts.push(english ? 'Earlier conversation:' : '之前的对话：')
    parts.push(kept.join('\n\n'))
  }
}

/** Build the user prompt for a general Ask turn. */
export function buildAskPrompt(
  request: AskRequest,
  settings: Settings,
): { system: string; user: string } {
  const english = settings.language.ui === 'en'
  const parts: string[] = []
  appendDialogContext(parts, request.text ?? '', request.history ?? [], request.summary ?? '', english)
  parts.push(english ? 'User question / prompt:' : '用户的问题或提示词：')
  parts.push(clipFollowUpContext(request.prompt, FOLLOWUP_LIMITS.question, english))
  return { system: ASK_SYSTEM_PROMPTS[english ? 'en' : 'zh'], user: parts.join('\n\n') }
}

/** Truncate one context block with a visible marker. */
function clipFollowUpContext(text: string, max: number, english: boolean): string {
  if (text.length <= max) return text
  return `${text.slice(0, max)}${english ? '\n…[truncated]' : '\n…（已截断）'}`
}

/**
 * Build the system and user messages for one follow-up turn. The original
 * selection, the previous action's answer and the dialog history are folded
 * into the user message so the existing single-message chat interface keeps
 * working across all providers.
 */
export function buildFollowUpPrompt(
  text: string,
  followUp: FollowUpRequest,
  settings: Settings,
): { system: string; user: string } {
  const english = settings.language.ui === 'en'
  const system = FOLLOWUP_SYSTEM_PROMPTS[english ? 'en' : 'zh']
  const parts: string[] = []
  parts.push(english ? 'Selected text:' : '选中的文字：')
  parts.push(clipFollowUpContext(text, FOLLOWUP_LIMITS.selection, english))

  const answer = followUp.answer?.trim() ?? ''
  if (answer !== '') {
    const label = followUp.label?.trim() || (english ? 'previous action' : '之前的动作')
    parts.push(english ? `Previous answer (from “${label}”):` : `之前的回答（来自“${label}”）：`)
    parts.push(clipFollowUpContext(answer, FOLLOWUP_LIMITS.answer, english))
  }

  const summary = followUp.summary?.trim() ?? ''
  if (summary !== '') {
    parts.push(english ? 'Earlier conversation summary:' : '较早对话的摘要：')
    parts.push(clipFollowUpContext(summary, FOLLOWUP_LIMITS.summary, english))
  }

  const history = (followUp.history ?? []).filter(turn => turn.content.trim() !== '')
  if (history.length > 0) {
    // Keep the most recent turns that fit the context budget.
    let remaining = FOLLOWUP_LIMITS.history
    const kept: string[] = []
    for (let index = history.length - 1; index >= 0; index -= 1) {
      if (remaining <= 0) break
      const turn = history[index]
      if (turn === undefined) continue
      const content = clipFollowUpContext(turn.content, Math.min(remaining, 8_000), english)
      remaining -= content.length
      const role = turn.role === 'user' ? (english ? 'User' : '用户') : (english ? 'Assistant' : '助手')
      kept.push(`${role}: ${content}`)
    }
    kept.reverse()
    parts.push(english ? 'Earlier follow-up conversation:' : '之前的追问对话：')
    parts.push(kept.join('\n\n'))
  }

  parts.push(english ? 'User follow-up:' : '用户追问：')
  parts.push(clipFollowUpContext(followUp.question, FOLLOWUP_LIMITS.question, english))
  return { system, user: parts.join('\n\n') }
}

/**
 * Build the prompt that folds older follow-up turns into a rolling summary.
 * The selection is included only as background; recent turns stay outside this
 * request and are sent verbatim with the next follow-up.
 */
export function buildFollowUpCompressionPrompt(
  text: string,
  request: FollowUpCompressionRequest,
  settings: Settings,
): { system: string; user: string } {
  const english = settings.language.ui === 'en'
  const system = COMPRESSION_SYSTEM_PROMPTS[english ? 'en' : 'zh']
  const parts: string[] = []
  if (text.trim() !== '') {
    parts.push(english ? 'Selected text (background only):' : '原始选中文字（仅作背景）：')
    parts.push(clipFollowUpContext(text, 8_000, english))
  }

  const summary = request.summary?.trim() ?? ''
  if (summary !== '') {
    parts.push(english ? 'Existing summary:' : '已有摘要：')
    parts.push(clipFollowUpContext(summary, FOLLOWUP_LIMITS.summary, english))
  }

  const history = (request.history ?? []).filter(turn => turn.content.trim() !== '')
  if (history.length > 0) {
    const lines: string[] = []
    let remaining = 48_000
    for (const turn of history) {
      if (remaining <= 0) break
      const content = clipFollowUpContext(turn.content, Math.min(remaining, 8_000), english)
      remaining -= content.length
      const role = turn.role === 'user' ? (english ? 'User' : '用户') : (english ? 'Assistant' : '助手')
      lines.push(`${role}: ${content}`)
    }
    parts.push(english ? 'Older conversation to compress:' : '需要压缩的较早对话：')
    parts.push(lines.join('\n\n'))
  }

  parts.push(
    english
      ? 'Merge the existing summary (if any) and the older conversation above. Output only the updated summary, keeping facts, constraints, formulas, and open questions.'
      : '请合并已有摘要（如有）和上面的较早对话，只输出更新后的摘要正文，保留关键事实、约束、公式和未解决问题。',
  )
  return { system, user: parts.join('\n\n') }
}

/** Build the prompt for a screenshot question (the image itself is a separate content block). */
export function buildVisionPrompt(
  request: VisionQuestionRequest,
  settings: Settings,
): { system: string; user: string } {
  const english = settings.language.ui === 'en'
  const system = VISION_SYSTEM_PROMPTS[english ? 'en' : 'zh']
  const parts: string[] = []
  const selectedText = request.text?.trim() ?? ''
  if (selectedText !== '') {
    parts.push(english ? 'Selected text:' : '选中的文字：')
    parts.push(clipFollowUpContext(selectedText, FOLLOWUP_LIMITS.selection, english))
  }
  const answer = request.answer?.trim() ?? ''
  if (answer !== '') {
    const label = request.label?.trim() || (english ? 'previous action' : '之前的动作')
    parts.push(english ? `Previous answer (from “${label}”):` : `之前的回答（来自“${label}”）：`)
    parts.push(clipFollowUpContext(answer, FOLLOWUP_LIMITS.answer, english))
  }
  const summary = request.summary?.trim() ?? ''
  if (summary !== '') {
    parts.push(english ? 'Earlier conversation summary:' : '较早对话的摘要：')
    parts.push(clipFollowUpContext(summary, FOLLOWUP_LIMITS.summary, english))
  }
  const history = (request.history ?? []).filter(turn => turn.content.trim() !== '')
  if (history.length > 0) {
    let remaining = FOLLOWUP_LIMITS.history
    const kept: string[] = []
    for (let index = history.length - 1; index >= 0; index -= 1) {
      if (remaining <= 0) break
      const turn = history[index]
      if (turn === undefined) continue
      const content = clipFollowUpContext(turn.content, Math.min(remaining, 8_000), english)
      remaining -= content.length
      const role = turn.role === 'user' ? (english ? 'User' : '用户') : (english ? 'Assistant' : '助手')
      kept.push(`${role}: ${content}`)
    }
    kept.reverse()
    parts.push(english ? 'Earlier screenshot conversation:' : '此前的截图对话：')
    parts.push(kept.join('\n\n'))
  }
  parts.push(english ? 'User question / instruction about the image(s):' : '用户针对图片/截图的问题或提示词：')
  parts.push(clipFollowUpContext(request.prompt, FOLLOWUP_LIMITS.question, english))
  return { system, user: parts.join('\n\n') }
}

/** Short user-facing label of one action in the configured UI language. */
export function actionLabel(action: ActionSettings, settings: Settings): string {
  return settings.language.ui === 'en' ? action.labelEn || action.labelZh : action.labelZh || action.labelEn
}

/** Route source for follow-ups: the originating action, or a global-model fallback. */
function followUpRouteSource(action: ActionSettings | undefined): ActionSettings {
  return action ?? {
    id: '__followup',
    kind: 'llm',
    preset: 'custom',
    labelZh: '追问',
    labelEn: 'Follow up',
    icon: 'sparkle',
    enabled: true,
    order: 0,
    systemPrompt: '',
    prompt: '',
    searchUrl: '',
    model: { provider: '', model: '' },
  }
}

function toWebLlmError(error: unknown, fallback: string): LlmError {
  if (error instanceof LlmError) return error
  const code = (error as { code?: unknown }).code
  const message = error instanceof Error && error.message !== '' ? error.message : fallback
  return new LlmError(typeof code === 'string' && code !== '' ? code : 'web-failed', message)
}

/**
 * Turn one llm service stream chunk into what the SSE layer needs.
 * Exported for the host verification script.
 */
export function interpretChunk(chunk: unknown): RunChunk | undefined {
  if (typeof chunk !== 'object' || chunk === null) return undefined
  const value = chunk as { type?: unknown; text?: unknown; reason?: { kind?: unknown } }
  if (value.type === 'text-delta' && typeof value.text === 'string') return { type: 'delta', text: value.text }
  if (value.type === 'finish') {
    const kind = value.reason?.kind
    if (kind === 'stop' || kind === 'max-tokens' || kind === 'aborted' || kind === 'tool-calls') {
      return { type: 'done', reason: kind }
    }
    if (kind === 'error') {
      const failure = (value.reason as { failure?: { code?: unknown; message?: unknown } }).failure
      throw new LlmError(
        typeof failure?.code === 'string' ? failure.code : 'llm-failed',
        typeof failure?.message === 'string' ? failure.message : '模型调用失败。',
      )
    }
    return { type: 'done', reason: 'stop' }
  }
  return undefined
}

/** Model bridge bound to one plugin context. */
export class LlmBridge {
  private providersCache: { at: number; value: ProviderOption[] } | undefined

  /**
   * @param getService - returns the live `ctx.llm` service or undefined.
   * @param getDefaultModel - returns the live `ctx.agentDefaultModel` service or undefined.
   */
  constructor(
    private readonly getService: () => LlmServiceLike | undefined,
    private readonly getDefaultModel: () => DefaultModelServiceLike | undefined,
    private readonly getAttachments: () => ImageAttachmentServiceLike | undefined = () => undefined,
    private readonly getWeb: () => WebServiceLike | undefined = () => undefined,
  ) {}

  /** The host default route, or empty strings when no service reports one. */
  defaults(): LlmDefaults {
    try {
      const selection = this.getDefaultModel()?.currentSelection()
      if (selection !== undefined && selection.provider !== '') {
        return {
          provider: selection.provider,
          model: selection.model,
          reasoningEffort: selection.reasoningEffort ?? '',
        }
      }
    } catch {
      // A profile without a default model simply runs on explicit settings.
    }
    return { provider: '', model: '', reasoningEffort: '' }
  }

  /** Resolve the route for one action: action override, then global, then host default. */
  resolveRoute(action: ActionSettings, settings: Settings): { provider: string; model: string; reasoningEffort: string } {
    const defaults = this.defaults()
    const provider = action.model.provider || settings.model.provider || defaults.provider
    const model = action.model.model || settings.model.model || defaults.model
    const reasoningEffort = settings.model.reasoningEffort || (provider === defaults.provider && model === defaults.model ? defaults.reasoningEffort : '')
    if (provider === '' || model === '') {
      throw new LlmError('no-model', '没有可用的模型：请在设置里选择服务与模型，或先在 DSH 中配置默认模型。')
    }
    return { provider, model, reasoningEffort }
  }

  /**
   * Run one action and stream its chunks.
   * @param action - configured action.
   * @param text - captured selection.
   * @param settings - current settings.
   * @param signal - cancellation from the closed result window.
   */
  async *runAction(
    action: ActionSettings,
    text: string,
    settings: Settings,
    signal: AbortSignal,
  ): AsyncIterable<RunChunk> {
    const service = this.getService()
    if (service === undefined) {
      throw new LlmError('no-llm-service', '当前 profile 没有 LLM 服务，无法调用 DeepSeek。')
    }
    const route = this.resolveRoute(action, settings)
    const { system, user } = buildActionPrompt(action, settings, text)
    yield* this.streamChat(service, route, system, user, settings, signal, text)
  }

  /**
   * Answer one follow-up question in the context of the selected text and the
   * original action's answer. A search/copy action has no prompt of its own, so
   * it only contributes its model override; the follow-up system prompt is
   * always used instead of the action's narrow preset prompt.
   */
  async *runFollowUp(
    action: ActionSettings | undefined,
    text: string,
    followUp: FollowUpRequest,
    settings: Settings,
    signal: AbortSignal,
  ): AsyncIterable<RunChunk> {
    const service = this.getService()
    if (service === undefined) {
      throw new LlmError('no-llm-service', '当前 profile 没有 LLM 服务，无法调用 DeepSeek。')
    }
    const route = this.resolveRoute(followUpRouteSource(action), settings)
    const { system, user } = buildFollowUpPrompt(text, followUp, settings)
    yield* this.streamChat(service, route, system, user, settings, signal, user)
  }

  /**
   * Compress older follow-up turns into a rolling summary. Used automatically
   * by the helper before a follow-up would exceed the context/body budget.
   */
  async *compressFollowUp(
    action: ActionSettings | undefined,
    text: string,
    request: FollowUpCompressionRequest,
    settings: Settings,
    signal: AbortSignal,
  ): AsyncIterable<RunChunk> {
    const service = this.getService()
    if (service === undefined) {
      throw new LlmError('no-llm-service', '当前 profile 没有 LLM 服务，无法调用 DeepSeek。')
    }
    const route = this.resolveRoute(followUpRouteSource(action), settings)
    const { system, user } = buildFollowUpCompressionPrompt(text, request, settings)
    yield* this.streamChat(service, route, system, user, settings, signal, user, 4_096)
  }

  /**
   * General Ask dialog: quick answer with optional selection/history, or web
   * retrieval (search + page extracts) with mandatory source citations.
   */
  async *runAsk(
    action: ActionSettings | undefined,
    request: AskRequest,
    settings: Settings,
    signal: AbortSignal,
  ): AsyncIterable<RunChunk> {
    const service = this.getService()
    if (service === undefined) {
      throw new LlmError('no-llm-service', '当前 profile 没有 LLM 服务，无法调用 DeepSeek。')
    }
    const route = this.resolveRoute(followUpRouteSource(action), settings)
    const english = settings.language.ui === 'en'
    const web = this.getWeb()
    const requiresWeb =
      web !== undefined && (await this.decideWebSearch(service, route, request, settings, signal))
    let system = ''
    let user = ''
    let usedWeb = false
    let webNotice = ''
    if (requiresWeb && web !== undefined) {
      let search: Awaited<ReturnType<WebServiceLike['search']>> | undefined
      try {
        search = await web.search({ query: request.prompt, maxResults: 5, llmProvider: route.provider }, signal)
      } catch (error) {
        if (signal.aborted) throw error
        webNotice = english
          ? '_Web search failed; answering without web sources._\n\n'
          : '_联网搜索失败，以下回答未使用网页来源。_\n\n'
      }
      if (search !== undefined) {
        const sources = search.sources.slice(0, 5).map((source, index) => ({
          index: index + 1,
          title: source.title?.trim() || source.url,
          url: source.url,
          snippet: [source.snippet, source.summary]
            .filter(value => typeof value === 'string' && value.trim() !== '')
            .join('\n')
            .slice(0, 1_500),
          extract: '',
        }))
        if (sources.length === 0 && (search.content ?? '').trim() === '') {
          webNotice = english
            ? '_No web results were found; answering from the prompt alone._\n\n'
            : '_没有检索到相关网页结果，以下回答未使用网页来源。_\n\n'
        } else {
          const fetchExtract = async (url: string): Promise<string> => {
            let localSignal = signal
            if (typeof AbortSignal.any === 'function' && typeof AbortSignal.timeout === 'function') {
              localSignal = AbortSignal.any([signal, AbortSignal.timeout(6_000)])
            }
            try {
              const result = await web.fetch({ url }, localSignal)
              if (result.statusCode < 200 || result.statusCode >= 300) return ''
              const content = result.body.kind === 'html' ? htmlToReadableText(result.body.content) : result.body.content
              return content.slice(0, 3_500)
            } catch {
              if (signal.aborted) throw signal.reason ?? new Error('aborted')
              return ''
            }
          }
          const extracted = await Promise.all(sources.slice(0, 3).map(source => fetchExtract(source.url)))
          for (const [index, extract] of extracted.entries()) {
            const source = sources[index]
            if (source !== undefined) source.extract = extract
          }
          const parts: string[] = []
          appendDialogContext(parts, request.text ?? '', request.history ?? [], request.summary ?? '', english)
          parts.push(english ? 'User question / prompt:' : '用户的问题或提示词：')
          parts.push(clipFollowUpContext(request.prompt, FOLLOWUP_LIMITS.question, english))
          if ((search.content ?? '').trim() !== '') {
            parts.push(english ? 'Search summary:' : '搜索摘要：')
            parts.push(clipFollowUpContext(search.content ?? '', 5_000, english))
          }
          if (sources.length > 0) {
            parts.push(english ? 'Reference material (cite with [n]):' : '参考资料（引用时使用 [n]）：')
            parts.push(
              sources
                .map(source => {
                  const lines = [`[${source.index}] ${source.title}`, `URL: ${source.url}`]
                  if (source.snippet !== '') lines.push(english ? `Snippet: ${source.snippet}` : `摘要：${source.snippet}`)
                  if (source.extract !== '') lines.push(english ? `Excerpt: ${source.extract}` : `正文摘录：${source.extract}`)
                  return lines.join('\n')
                })
                .join('\n\n'),
            )
          }
          parts.push(
            english
              ? 'Answer the question using the material above; cite sources with [n] and end with a References section.'
              : '请基于以上资料回答，使用 [n] 标注来源，并在末尾列出“参考链接”。',
          )
          system = ASK_WEB_SYSTEM_PROMPTS[english ? 'en' : 'zh']
          user = parts.join('\n\n')
          usedWeb = true
        }
      }
    }
    if (!usedWeb) {
      const prompt = buildAskPrompt(request, settings)
      const customSystem = action?.systemPrompt.trim() ?? ''
      system = customSystem !== '' ? customSystem : prompt.system
      user = prompt.user
    }
    if (webNotice !== '') yield { type: 'delta', text: webNotice }
    yield* this.streamChat(service, route, system, user, settings, signal, user, 16_384)
  }

  /** Let the model decide from the user prompt whether web retrieval is needed. */
  private async decideWebSearch(
    service: LlmServiceLike,
    route: { provider: string; model: string; reasoningEffort: string },
    request: AskRequest,
    settings: Settings,
    signal: AbortSignal,
  ): Promise<boolean> {
    if (/https?:\/\//i.test(request.prompt)) return true
    const english = settings.language.ui === 'en'
    const parts: string[] = []
    appendDialogContext(parts, request.text ?? '', request.history ?? [], request.summary ?? '', english)
    parts.push(english ? 'User question / prompt:' : '用户的问题或提示词：')
    parts.push(clipFollowUpContext(request.prompt, 2_000, english))
    let output = ''
    try {
      for await (const chunk of this.streamChat(
        service,
        route,
        ASK_ROUTER_SYSTEM_PROMPTS[english ? 'en' : 'zh'],
        parts.join('\n\n'),
        settings,
        signal,
        '',
        8,
      )) {
        if (chunk.type === 'delta') output += chunk.text
      }
    } catch (error) {
      if (signal.aborted) throw error
      return false
    }
    return /\bSEARCH\b/i.test(output) || /(^|\s)搜索(\s|$)/.test(output)
  }

  /**
   * Answer a question about a screenshot. The image is handed to the host
   * attachment service so the llm adapter can reference it; the plugin itself
   * never writes the screenshot or the conversation to disk.
   */
  async *runVisionQuestion(
    action: ActionSettings | undefined,
    request: VisionQuestionRequest,
    settings: Settings,
    signal: AbortSignal,
  ): AsyncIterable<RunChunk> {
    const service = this.getService()
    if (service === undefined) {
      throw new LlmError('no-llm-service', '当前 profile 没有 LLM 服务，无法调用 DeepSeek。')
    }
    const attachments = this.getAttachments()
    if (attachments === undefined) {
      throw new LlmError('no-attachments', '当前 profile 没有附件服务，无法发送截图。')
    }
    if (request.images.length === 0) throw new LlmError('no-image', '缺少可发送的图片。')
    if (request.images.length > 4) throw new LlmError('too-many-images', '单条消息最多支持 4 张图片。')
    const route = this.resolveRoute(followUpRouteSource(action), settings)
    if (service.resolveModelInfo !== undefined) {
      try {
        const info = await service.resolveModelInfo(route.provider, route.model, signal)
        if (info.inputModalities !== undefined && !info.inputModalities.includes('image')) {
          throw new LlmError('no-vision', '当前模型不支持图片输入，请在 DSH 设置里选择支持视觉的模型。')
        }
      } catch (error) {
        if (error instanceof LlmError) throw error
        // Model metadata is advisory; let the provider validate the call.
      }
    }
    const imageAttachments: unknown[] = []
    for (const image of request.images) {
      try {
        imageAttachments.push(
          await attachments.saveImage({
            data: image.data,
            mediaType: image.mediaType,
            ...(image.name !== undefined && image.name !== '' ? { name: image.name } : {}),
          }),
        )
      } catch (error) {
        throw new LlmError(
          'image-rejected',
          error instanceof Error && error.message !== '' ? error.message : '图片无法发送。',
        )
      }
    }
    const { system, user } = buildVisionPrompt(request, settings)
    yield* this.streamChat(service, route, system, user, settings, signal, user, undefined, imageAttachments)
  }

  /** Shared streaming path for actions and follow-ups. */
  private async *streamChat(
    service: LlmServiceLike,
    route: { provider: string; model: string; reasoningEffort: string },
    system: string,
    user: string,
    settings: Settings,
    signal: AbortSignal,
    budgetText: string,
    maxTokensOverride?: number,
    imageAttachments?: unknown[],
  ): AsyncIterable<RunChunk> {
    const content: Array<Record<string, unknown>> = [{ type: 'text', text: user }]
    if (imageAttachments !== undefined) {
      for (const attachment of imageAttachments) {
        content.push({ type: 'image', attachment })
      }
    }
    const request = {
      role: 'user',
      content,
    }
    const callConfig: {
      provider: string
      model: string
      reasoningEffort?: string
      maxTokens: number
      temperature?: number
    } = {
      provider: route.provider,
      model: route.model,
      maxTokens: maxTokensOverride ?? maxTokensForText(budgetText),
      ...(route.reasoningEffort !== '' ? { reasoningEffort: route.reasoningEffort } : {}),
      ...(settings.model.temperature === null ? {} : { temperature: settings.model.temperature }),
    }
    yield { type: 'meta', provider: route.provider, model: route.model }
    signal.throwIfAborted()
    let call: { config: typeof callConfig; stream(options: Record<string, unknown>): AsyncIterable<unknown> }
    try {
      call =
        service.prepareCall === undefined
          ? { config: callConfig, stream: options => service.stream(options) }
          : await service.prepareCall(callConfig, signal)
    } catch (error) {
      throw toLlmError(error)
    }
    const options: Record<string, unknown> = {
      ...call.config,
      messages: [request],
      signal,
      ...(system.trim() !== '' ? { system } : {}),
    }
    try {
      for await (const chunk of call.stream(options)) {
        const interpreted = interpretChunk(chunk)
        if (interpreted === undefined) continue
        if (interpreted.type === 'done' && interpreted.reason === 'max-tokens') {
          const notice = settings.language.ui === 'en'
            ? '\n\n[Output reached the length limit and may be truncated.]'
            : '\n\n（输出达到长度上限，内容可能被截断。）'
          yield { type: 'delta', text: notice }
        }
        yield interpreted
        if (interpreted.type === 'done') return
      }
    } catch (error) {
      if (signal.aborted) {
        yield { type: 'done', reason: 'aborted' }
        return
      }
      throw toLlmError(error)
    }
    yield { type: 'done', reason: 'stop' }
  }

  /** Collect one non-streaming completion (settings page "测试" button). */
  async complete(text: string, settings: Settings, provider: string, model: string, signal: AbortSignal): Promise<string> {
    const action = settings.actions.find(entry => entry.id === 'translate') ?? settings.actions[0]
    if (action === undefined) throw new LlmError('no-action', '没有可用的动作。')
    const effective = sanitizeRouteOverride(settings, action, provider, model)
    let output = ''
    for await (const chunk of this.runAction(effective, text, settings, signal)) {
      if (chunk.type === 'delta') output += chunk.text
    }
    return output
  }

  /** List providers and models with reasoning metadata, cached briefly. */
  async providers(): Promise<ProviderOption[]> {
    const cached = this.providersCache
    if (cached !== undefined && Date.now() - cached.at < PROVIDER_CACHE_MS) return cached.value
    const service = this.getService()
    if (service === undefined) return []
    let providers: LlmProviderInfoLike[] = []
    try {
      providers = service.listProviders()
    } catch {
      return []
    }
    const result: ProviderOption[] = []
    for (const provider of providers) {
      const models: ModelOption[] = []
      try {
        const listed = await service.listModels(provider.id)
        for (const model of listed.slice(0, 60)) {
          let reasoningEfforts: Array<{ id: string; name: string }> = []
          let defaultReasoningEffort = ''
          if (service.resolveModelInfo !== undefined) {
            try {
              const resolved = await service.resolveModelInfo(provider.id, model.id, AbortSignal.timeout(4000))
              reasoningEfforts = (resolved.reasoning?.efforts ?? []).map(effort => ({
                id: effort.id,
                name: effort.name ?? effort.id,
              }))
              defaultReasoningEffort = resolved.reasoning?.defaultEffort ?? ''
            } catch {
              // Metadata is advisory; a model still lists without it.
            }
          }
          models.push({
            id: model.id,
            name: model.name ?? model.id,
            reasoningEfforts,
            defaultReasoningEffort,
          })
        }
      } catch {
        // A provider that cannot list models is still selectable by hand.
      }
      result.push({ provider: provider.id, name: provider.name ?? provider.id, models })
    }
    result.sort((left, right) => {
      const leftDeepSeek = left.provider.includes('deepseek') ? 0 : 1
      const rightDeepSeek = right.provider.includes('deepseek') ? 0 : 1
      return leftDeepSeek - rightDeepSeek || left.provider.localeCompare(right.provider)
    })
    this.providersCache = { at: Date.now(), value: result }
    return result
  }

  /** Drop the cached provider catalog (after settings that might change routes). */
  invalidate(): void {
    this.providersCache = undefined
  }
}

/** Copy one action with a route override for the test call. */
function sanitizeRouteOverride(settings: Settings, action: ActionSettings, provider: string, model: string): ActionSettings {
  if (provider === '' && model === '') return action
  return {
    ...action,
    model: {
      provider: provider !== '' ? provider : action.model.provider,
      model: model !== '' ? model : action.model.model,
    },
  }
}

/** Normalize an unknown thrown value into an LlmError with a Chinese message. */
export function toLlmError(error: unknown): LlmError {
  if (error instanceof LlmError) return error
  const value = error as { code?: unknown; message?: unknown; status?: unknown }
  const code = typeof value?.code === 'string' ? value.code : 'llm-failed'
  const message = typeof value?.message === 'string' && value.message !== '' ? value.message : '模型调用失败。'
  const friendly: Record<string, string> = {
    MODEL_UNSUPPORTED: '所选模型不受该服务支持，请重新选择模型。',
    MISSING_CREDENTIAL: 'DeepSeek 凭据缺失，请先在 DSH 中登录或配置 API Key。',
    INVALID_CREDENTIAL: 'DeepSeek 凭据无效，请重新登录或更新 API Key。',
    AUTH: '模型服务拒绝鉴权，请检查 DSH 的模型配置。',
    CLIENT_UPGRADE_REQUIRED: '当前客户端版本不支持所选模型，请升级 DSH。',
  }
  return new LlmError(code, friendly[code] ?? `模型调用失败：${message}`)
}
