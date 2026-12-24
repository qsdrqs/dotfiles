// Shows Claude's progress updates as normal text with the built-in `claude-agent` provider.
//
// Some Claude models write their notes to the user between tool calls as `thinking` blocks, which OpenCode shows as
// reasoning: https://platform.claude.com/docs/en/build-with-claude/thinking/progress-updates
// Upstream issue: https://github.com/anomalyco/opencode/issues/55298

import { createHash } from "node:crypto"
import type { LanguageModelV3, LanguageModelV3Prompt, LanguageModelV3StreamPart } from "@ai-sdk/provider"
import { Plugin } from "@opencode/plugin"

const PROVIDER = "claude-agent"

// Measured over 40 sessions: updates ended within 21 ms of their block's start, and reasoning never within 100 ms.
const HOLD_MS = 100

type Storage = Parameters<Parameters<typeof Plugin.define>[0]["setup"]>[0]["storage"]

// The parts of the provider's model and of Claude Agent SDK messages used here. Neither is a public API.
type Message = {
  type: string
  parent_tool_use_id?: string | null
  event?: { type: string; index?: number; message?: { id: string } }
  narration_block_indexes?: number[]
}
type Request = { emit: (message: Message) => void }
type Run = (request: Request, signal: AbortSignal) => Promise<void>
type ClaudeModel = LanguageModelV3 & { dependencies?: { run?: Run } }

export default Plugin.define({
  id: "claude-progress-updates",
  async setup(ctx) {
    await ctx.aisdk.hook(
      "language",
      (event) => {
        const model: ClaudeModel = event.language ?? event.sdk.languageModel(event.model.modelID ?? event.model.id)
        const run = model.dependencies?.run
        if (run) event.language = withUpdates(model, run, ctx.storage)
      },
      { providerID: PROVIDER },
    )
  },
})

function withUpdates(model: ClaudeModel, run: Run, storage: Storage): LanguageModelV3 {
  return Object.create(model, {
    doStream: {
      value: async (options: Parameters<LanguageModelV3["doStream"]>[0]) => {
        const updates = new Set<string>()
        const request: LanguageModelV3 = Object.create(model, {
          dependencies: {
            value: { run: (input: Request, signal: AbortSignal) => run(findUpdates(input, updates), signal) },
          },
        })
        const result = await request.doStream({ ...options, prompt: await restoreUpdates(options.prompt, storage) })
        return { ...result, stream: showUpdates(result.stream, updates, storage) }
      },
    },
  })
}

// Collects the stream part IDs of progress updates. Claude Code sends a block's assistant message, which says whether
// it is an update, just before the event that ends the block.
function findUpdates(request: Request, updates: Set<string>): Request {
  let messageID = ""
  let block = ""
  return {
    ...request,
    emit(message) {
      if (message.parent_tool_use_id === null) {
        if (message.event?.type === "message_start") messageID = message.event.message!.id
        if (message.event?.type === "content_block_start") block = `${messageID}:${message.event.index}`
        if (message.narration_block_indexes?.length) updates.add(block)
      }
      request.emit(message)
    },
  }
}

// Holds the start of each reasoning block until it ends as an update or runs long enough to be real reasoning.
function showUpdates(
  source: ReadableStream<LanguageModelV3StreamPart>,
  updates: ReadonlySet<string>,
  storage: Storage,
): ReadableStream<LanguageModelV3StreamPart> {
  const reader = source.getReader()
  let held: LanguageModelV3StreamPart[] = []
  let timer: ReturnType<typeof setTimeout> | undefined
  return new ReadableStream({
    start(controller) {
      const release = () => {
        clearTimeout(timer)
        for (const part of held.splice(0)) controller.enqueue(part)
      }
      const pump = async () => {
        while (true) {
          const { done, value: part } = await reader.read()
          if (done) break
          if (part.type === "reasoning-start") {
            release()
            timer = setTimeout(release, HOLD_MS)
          } else if (held.length === 0) {
            controller.enqueue(part)
            continue
          }
          held.push(part)
          if (part.type !== "reasoning-end") continue
          clearTimeout(timer)
          if (updates.has(part.id)) held = await toText(held, storage)
          release()
        }
        release()
        controller.close()
      }
      pump().catch((error) => {
        clearTimeout(timer)
        controller.error(error)
      })
    },
    cancel(reason) {
      clearTimeout(timer)
      held = []
      return reader.cancel(reason)
    },
  })
}

async function toText(parts: LanguageModelV3StreamPart[], storage: Storage): Promise<LanguageModelV3StreamPart[]> {
  const text = parts.map((part) => (part.type === "reasoning-delta" ? part.delta : "")).join("")
  if (!text) return parts
  await storage.set(key(text), true)
  return parts.map((part) => {
    if (part.type === "reasoning-start") return { ...part, type: "text-start" }
    if (part.type === "reasoning-delta") return { ...part, type: "text-delta" }
    if (part.type !== "reasoning-end") return part
    const metadata = { ...part.providerMetadata?.[PROVIDER], update: true }
    return { ...part, type: "text-end", providerMetadata: { [PROVIDER]: metadata } }
  })
}

// The provider restarts Claude's session when the history's text differs from what Claude sent as text, so updates go
// back as reasoning. OpenCode drops the metadata of replies by another model, and those are looked up by their text.
async function restoreUpdates(prompt: LanguageModelV3Prompt, storage: Storage): Promise<LanguageModelV3Prompt> {
  return Promise.all(
    prompt.map(async (message) => {
      if (message.role !== "assistant") return message
      const content = message.content.map(async (part) => {
        if (part.type !== "text") return part
        const metadata = part.providerOptions?.[PROVIDER]
        const update = metadata ? metadata.update : await storage.get(key(part.text))
        return update ? { ...part, type: "reasoning" as const } : part
      })
      return { ...message, content: await Promise.all(content) }
    }),
  )
}

function key(text: string) {
  return `update/${createHash("sha256").update(text).digest("hex")}`
}
