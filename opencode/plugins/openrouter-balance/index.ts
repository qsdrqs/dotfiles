// Publishes the OpenRouter account balance to OpenCode Quota's external source folder.
import { randomBytes } from "node:crypto"
import { mkdir, rename, writeFile } from "node:fs/promises"
import { homedir } from "node:os"
import { join } from "node:path"
import { Plugin } from "@opencode/plugin"

const API_URL = "https://openrouter.ai/api/v1/credits"
// Match OpenCode Quota's defaults for providers without their own floor (DeepSeek):
// a 5-minute poll interval, and 30 seconds after each model step ends.
const REFRESH_MS = 5 * 60_000
const TURN_REFRESH_MIN_MS = 30_000

type CreditsResponse = {
  data?: {
    total_credits?: unknown
    total_usage?: unknown
  }
}

function sourcesDir() {
  const stateHome = process.env.XDG_STATE_HOME?.trim() || join(homedir(), ".local", "state")
  return join(stateHome, "opencode", "opencode-quota", "sources")
}

async function fetchBalance(apiKey: string, signal: AbortSignal) {
  const response = await fetch(API_URL, {
    headers: { Authorization: `Bearer ${apiKey}` },
    signal,
  })
  if (!response.ok) throw new Error(`OpenRouter credits request failed with HTTP ${response.status}`)
  const body = (await response.json()) as CreditsResponse
  const totalCredits = body.data?.total_credits
  const totalUsage = body.data?.total_usage
  if (typeof totalCredits !== "number" || !Number.isFinite(totalCredits)) {
    throw new Error("OpenRouter credits response is missing total_credits")
  }
  if (typeof totalUsage !== "number" || !Number.isFinite(totalUsage)) {
    throw new Error("OpenRouter credits response is missing total_usage")
  }
  return totalCredits - totalUsage
}

function formatUsd(amount: number) {
  const sign = amount < 0 ? "-" : ""
  return `${sign}$${Math.abs(amount).toFixed(2)}`
}

async function publishBalance(balance: number) {
  const dir = sourcesDir()
  await mkdir(dir, { recursive: true, mode: 0o700 })
  const payload = {
    version: 1,
    label: "OpenRouter",
    updatedAt: new Date().toISOString(),
    accounts: [
      {
        id: "main",
        opencodeProviderId: "openrouter",
        rows: [
          {
            id: "balance",
            label: "Balance",
            type: "balance",
            value: `${formatUsd(balance)} left`,
          },
        ],
      },
    ],
  }
  const target = join(dir, "openrouter.json")
  const temp = join(dir, `openrouter.${process.pid}.${randomBytes(6).toString("hex")}.tmp`)
  await writeFile(temp, `${JSON.stringify(payload)}\n`, { mode: 0o600 })
  await rename(temp, target)
}

export default Plugin.define({
  id: "openrouter-balance",
  async setup(ctx) {
    const controller = new AbortController()
    let running = false
    let lastAttemptAt = 0

    const refresh = async (minIntervalMs = 0) => {
      if (running) return
      const now = Date.now()
      if (now - lastAttemptAt < minIntervalMs) return
      const apiKey = process.env.OPENROUTER_API_KEY?.trim()
      if (!apiKey) return
      lastAttemptAt = now
      running = true
      try {
        const balance = await fetchBalance(apiKey, controller.signal)
        await publishBalance(balance)
      } catch (error) {
        if (!controller.signal.aborted) {
          const message = error instanceof Error ? error.message : String(error)
          console.error(`[openrouter-balance] ${message}`)
        }
      } finally {
        running = false
      }
    }

    void refresh()
    const timer = setInterval(() => void refresh(), REFRESH_MS)
    const events = new AbortController()
    void (async () => {
      for await (const _event of ctx.event.subscribe({
        types: ["session.step.ended"],
        signal: events.signal,
      })) {
        void refresh(TURN_REFRESH_MIN_MS)
      }
    })().catch((error) => {
      if (!events.signal.aborted) {
        const message = error instanceof Error ? error.message : String(error)
        console.error(`[openrouter-balance] event subscription stopped: ${message}`)
      }
    })
    return () => {
      clearInterval(timer)
      events.abort()
      controller.abort()
    }
  },
})
