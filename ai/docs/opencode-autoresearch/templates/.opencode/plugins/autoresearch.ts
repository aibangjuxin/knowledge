/**
 * autoresearch 插件骨架（OpenCode）
 * ---------------------------------------------------------------------------
 * 这份文件是"骨架 + 契约"，不是成品。AI 照着下面的契约补完即可。
 *
 * 承载的六条不变量（见迁移文档 §1.2）：
 *   I1 指标机器可读，判定不由 LLM 决定      → parseMetrics + decide()
 *   I2 每次尝试只有 keep / discard 两种归宿  → decide() + appendLog()
 *   I3 工作区永远从上一个已采纳状态出发    → saveAttempt() + discardCode()
 *   I4 续跑是 harness 原生边界              → session.idle → session.prompt()
 *   I5 中断即暂停，绝不自动重启             → readState().paused
 *   I6 压缩后从文件重建状态                 → experimental.session.compacting
 *
 * 依赖：@opencode-ai/plugin（OpenCode 会自动提供）
 * 用法：把本文件放到项目的 .opencode/plugins/ 下，/reload 生效。
 */

import type { Plugin } from "@opencode-ai/plugin"
import { tool } from "@opencode-ai/plugin/tool"
import * as fs from "node:fs"
import * as path from "node:path"
import { execFile } from "node:child_process"
import { promisify } from "node:util"

const exec = promisify(execFile)

const AUTO_DIR = ".auto"
const METRIC_RE = /^METRIC\s+([\w.µ]+)=(\S+)\s*$/gm
const DENIED_METRIC_NAMES = new Set(["__proto__", "constructor", "prototype"])
const ATTEMPT_REF_PREFIX = "refs/autoresearch/attempts"
const CODE_EXCLUDES = [
  ":(exclude,glob)**/.auto",
  ":(exclude,glob)**/.auto/**",
  ":(exclude,glob)**/autoresearch.*",
  ":(exclude,glob)**/autoresearch.*/**",
]
const CLEAN_EXCLUDES = [
  "-e", ".auto", "-e", "**/.auto/**",
  "-e", "autoresearch.*", "-e", "**/autoresearch.*/**",
]

// ── 会话状态（落文件，跨重启保留） ────────────────────────────────────────────
interface SessionState {
  metricName: string
  metricUnit: string
  direction: "lower" | "higher"
  minDeltaPercent: number
  maxIterations: number
  failureStreakLimit: number
  paused: boolean
  runs: number
  consecutiveFailures: number
  baseline: number | null
  best: number | null
}

const DEFAULT_STATE: SessionState = {
  metricName: "metric",
  metricUnit: "",
  direction: "lower",
  minDeltaPercent: 0,
  maxIterations: 20,
  failureStreakLimit: 5,
  paused: false,
  runs: 0,
  consecutiveFailures: 0,
  baseline: null,
  best: null,
}

interface RunEntry {
  run: number
  status: "keep" | "discard" | "crash" | "checks_failed"
  metric: number | null
  commit: string | null
  attempt: string | null
  description: string
  hypothesis?: string
  timestamp: number
  durationMs: number
}

const autoPath = (dir: string, file: string) => path.join(dir, AUTO_DIR, file)

const readState = (dir: string): SessionState => {
  try {
    return { ...DEFAULT_STATE, ...JSON.parse(fs.readFileSync(autoPath(dir, "state.json"), "utf-8")) }
  } catch {
    return { ...DEFAULT_STATE }
  }
}

const writeState = (dir: string, state: SessionState) => {
  fs.mkdirSync(autoPath(dir, ""), { recursive: true })
  fs.writeFileSync(autoPath(dir, "state.json"), JSON.stringify(state, null, 2) + "\n")
}

/** 确保 .auto/ 不进 git（用 .git/info/exclude，不污染 .gitignore） */
const ensureAutoExcluded = (dir: string) => {
  try {
    const excludePath = path.join(dir, ".git", "info", "exclude")
    fs.mkdirSync(path.dirname(excludePath), { recursive: true })
    const current = fs.existsSync(excludePath) ? fs.readFileSync(excludePath, "utf-8") : ""
    if (!current.split("\n").some((l) => l.trim() === ".auto/")) {
      fs.appendFileSync(excludePath, "\n# pi-autoresearch local session files\n.auto/\n")
    }
  } catch {
    /* 非 git 目录，忽略 */
  }
}

const readRuns = (dir: string): RunEntry[] => {
  try {
    return fs
      .readFileSync(autoPath(dir, "log.jsonl"), "utf-8")
      .split("\n")
      .filter(Boolean)
      .map((l) => {
        try {
          return JSON.parse(l) as RunEntry
        } catch {
          return null
        }
      })
      .filter((x): x is RunEntry => x !== null)
  } catch {
    return []
  }
}

const appendRun = (dir: string, entry: RunEntry) => {
  fs.mkdirSync(autoPath(dir, ""), { recursive: true })
  fs.appendFileSync(autoPath(dir, "log.jsonl"), JSON.stringify(entry) + "\n")
}

// ── 指标解析（I1） ───────────────────────────────────────────────────────────
function parseMetrics(output: string): Map<string, number> {
  const metrics = new Map<string, number>()
  METRIC_RE.lastIndex = 0
  let m: RegExpExecArray | null
  while ((m = METRIC_RE.exec(output)) !== null) {
    const name = m[1]
    if (DENIED_METRIC_NAMES.has(name)) continue
    const value = Number(m[2])
    if (Number.isFinite(value)) metrics.set(name, value)
  }
  return metrics
}

// ── 判定（I1 / I2） ──────────────────────────────────────────────────────────
type Verdict = { status: RunEntry["status"]; reason: string }

function decide(
  state: SessionState,
  metric: number,
  previous: RunEntry[],
): Verdict {
  const best =
    state.best ??
    previous.find((r) => r.status === "keep" && r.metric !== null)?.metric ??
    null

  // 第一个成功运行 = baseline
  if (best === null) return { status: "keep", reason: "首次成功运行，建立 baseline" }

  const better = state.direction === "lower" ? metric < best : metric > best
  if (!better) {
    const pct = best === 0 ? 0 : ((metric - best) / Math.abs(best)) * 100
    return {
      status: "discard",
      reason: `${state.metricName} ${metric} 未超过最好成绩 ${best} (${pct.toFixed(1)}%)`,
    }
  }

  // 噪声护栏：改进太小就当作噪声
  if (state.minDeltaPercent > 0 && best !== 0) {
    const pct = ((best - metric) / Math.abs(best)) * 100
    if (pct < state.minDeltaPercent) {
      return {
        status: "discard",
        reason: `改进 ${pct.toFixed(2)}% 小于噪声阈值 ${state.minDeltaPercent}%`,
      }
    }
  }

  return { status: "keep", reason: `改善到 ${metric}（原 ${best}）` }
}

// ── git 账本（I3） ───────────────────────────────────────────────────────────
async function git(dir: string, args: string[]) {
  try {
    const { stdout } = await exec("git", args, { cwd: dir, timeout: 10000 })
    return { code: 0, stdout }
  } catch (e: unknown) {
    const err = e as { code?: number; stdout?: string; stderr?: string }
    return { code: err.code ?? 1, stdout: err.stdout ?? "", stderr: err.stderr ?? "" }
  }
}

/** keep：只提交纯代码（排除 .auto/） */
async function commitKept(dir: string, message: string): Promise<string | null> {
  const add = await git(dir, ["add", "-A", "--", ".", ...CODE_EXCLUDES])
  if (add.code !== 0) return null
  const diff = await git(dir, ["diff", "--cached", "--quiet", "--", ".", ...CODE_EXCLUDES])
  if (diff.code === 0) return null // 没有变化，不提交
  const msg = await git(dir, ["commit", "-m", message])
  if (msg.code !== 0) return null
  const sha = await git(dir, ["rev-parse", "--short=7", "HEAD"])
  return sha.stdout.trim()
}

/** discard/crash：先归档尝试，再回滚工作区（I3） */
async function saveAttemptAndRevert(dir: string, run: number, status: string): Promise<string | null> {
  const add = await git(dir, ["add", "-A", "--", ".", ...CODE_EXCLUDES])
  if (add.code !== 0) return null
  const diff = await git(dir, ["diff", "--cached", "--quiet", "--", ".", ...CODE_EXCLUDES])
  if (diff.code !== 0) {
    const tree = await git(dir, ["write-tree"])
    if (tree.code === 0) {
      const commit = await git(dir, [
        "commit-tree", tree.stdout.trim(), "-p", "HEAD",
        "-m", `autoresearch #${run} ${status} (not kept)`,
      ])
      if (commit.code === 0) {
        await git(dir, ["update-ref", `${ATTEMPT_REF_PREFIX}/${run}`, commit.stdout.trim()])
        return commit.stdout.trim().slice(0, 7)
      }
    }
  }
  // 回滚工作区（.auto/ 保留）
  await git(dir, ["reset", "-q", "HEAD", "--", ".", ...CODE_EXCLUDES])
  await git(dir, ["checkout", "--", ".", ...CODE_EXCLUDES])
  await git(dir, ["clean", "-fdq", ...CLEAN_EXCLUDES])
  return null
}

// ── 插件主体 ─────────────────────────────────────────────────────────────────
export const AutoresearchPlugin: Plugin = async ({ client, directory, worktree }) => {
  const dir = worktree || directory

  return {
    // ① 裁判工具：experiment_set + experiment
    tool: {
      experiment_set: tool({
        description:
          "配置本会话的指标。必须在一轮实验之前调用一次。" +
          "metric_name 是基准脚本输出 METRIC 行的名字；direction 是 lower 还是 higher 更好。" +
          "这会写入 .auto/state.json 与 .auto/log.jsonl。",
        args: {
          metric_name: tool.schema.string().describe("主指标名，例如 total_ms"),
          metric_unit: tool.schema.string().optional().describe("单位，例如 ms / kb / s"),
          direction: tool.schema
            .enum(["lower", "higher"])
            .optional()
            .describe("lower = 越小越好，higher = 越大越好"),
          min_delta_percent: tool.schema
            .number()
            .optional()
            .describe("噪声护栏：小于这个百分比的改进视为噪声并丢弃"),
        },
        async execute(args, ctx) {
          ensureAutoExcluded(dir)
          const state = readState(dir)
          state.metricName = args.metric_name
          state.metricUnit = args.metric_unit ?? ""
          state.direction = args.direction ?? "lower"
          if (args.min_delta_percent !== undefined) state.minDeltaPercent = args.min_delta_percent
          writeState(dir, state)
          return `✅ 指标已配置：${state.metricName} (${state.metricUnit || "unitless"}, ${state.direction} 更好)`
        },
      }),

      experiment: tool({
        description:
          "跑一次实验并记账。这是唯一的裁判入口——不要用普通 shell 手工跑基准再自己下结论。" +
          "它会：运行 .auto/measure.sh、解析 METRIC 行、按 baseline/best 判定 keep 或 discard、" +
          "keep 时只提交纯代码，discard 时把尝试存档到 refs/autoresearch/attempts/<N> 并回滚工作区，" +
          "然后把结果追加到 .auto/log.jsonl。",
        args: {
          description: tool.schema.string().describe("这一轮尝试了什么（会写进 commit message）"),
          hypothesis: tool.schema
            .string()
            .optional()
            .describe("为什么你认为这次改动会改善指标（在看到结果之前写）"),
          command: tool.schema
            .string()
            .optional()
            .describe("要跑的命令，默认 ./.auto/measure.sh"),
        },
        async execute(args, ctx) {
          const state = readState(dir)
          ensureAutoExcluded(dir)

          // 防绕过：measure.sh 存在时只准跑它
          const measure = autoPath(dir, "measure.sh")
          const hasMeasure = fs.existsSync(measure)
          const command = args.command?.trim() || (hasMeasure ? "./.auto/measure.sh" : "")
          if (!command) {
            return "❌ 没有可运行的命令，也没有 .auto/measure.sh。提供一个 command 或创建基准脚本。"
          }
          if (hasMeasure && command !== "./.auto/measure.sh" && !command.endsWith("measure.sh")) {
            return `❌ .auto/measure.sh 存在 — 必须跑它，不能跑自定义命令（防止绕过裁判）。`
          }

          const started = Date.now()
          let output = ""
          let exitCode = 0
          try {
            const r = await exec("bash", ["-c", command], {
              cwd: dir,
              timeout: 10 * 60 * 1000,
              maxBuffer: 16 * 1024 * 1024,
            })
            output = r.stdout
          } catch (e: unknown) {
            const err = e as { code?: number; stdout?: string; stderr?: string }
            exitCode = err.code ?? 1
            output = `${err.stdout ?? ""}${err.stderr ?? ""}`
          }
          const durationMs = Date.now() - started

          const metrics = parseMetrics(output)
          const metric = metrics.get(state.metricName)

          // 格式闸门：缺必需指标 → 不落日志、不动 git（I1）
          if (exitCode === 0 && metric === undefined) {
            return (
              `❌ 基准输出格式不对：命令退出 0 但没有 METRIC ${state.metricName}=<number> 行。` +
              `未落日志、未改动 git。请修正 .auto/measure.sh 的输出格式后重跑。\n\n` +
              output.split("\n").slice(-20).join("\n")
            )
          }

          const previous = readRuns(dir)
          const run = previous.length + 1

          let status: RunEntry["status"]
          let reason: string
          if (exitCode !== 0) {
            status = "crash"
            reason = `基准失败（exit ${exitCode}）`
          } else {
            const verdict = decide(state, metric as number, previous)
            status = verdict.status
            reason = verdict.reason
          }

          // 记账：keep 提交；其余归档 + 回滚（I2 / I3）
          let commit: string | null = null
          let attempt: string | null = null
          if (status === "keep") {
            const msg = `${args.description}\n\nResult: ${JSON.stringify({
              status,
              [state.metricName]: metric,
            })}`
            commit = await commitKept(dir, msg)
          } else {
            attempt = await saveAttemptAndRevert(dir, run, status)
          }

          // 状态推进
          state.runs = run
          state.consecutiveFailures = status === "keep" ? 0 : state.consecutiveFailures + 1
          if (status === "keep" && metric !== undefined) {
            if (state.baseline === null) state.baseline = metric
            const better =
              state.best === null ||
              (state.direction === "lower" ? metric < state.best : metric > state.best)
            if (better) state.best = metric
          }
          writeState(dir, state)

          // 无条件落日志（I2：失败也要记）
          appendRun(dir, {
            run,
            status,
            metric: metric ?? null,
            commit,
            attempt,
            description: args.description,
            hypothesis: args.hypothesis,
            timestamp: Date.now(),
            durationMs,
          })

          const badge = status === "keep" ? "✅ KEEP" : status === "discard" ? "– DISCARD" : "💥 CRASH"
          const lines = [
            `${badge} #${run}: ${args.description}`,
            `Reason: ${reason}`,
            state.baseline !== null ? `Baseline ${state.metricName}: ${state.baseline}` : "",
            state.best !== null ? `Best: ${state.best}` : "",
            attempt ? `Attempt saved: git cherry-pick -n ${attempt}` : "",
            `(${run} runs, ${state.consecutiveFailures} consecutive failures)`,
          ].filter(Boolean)
          return lines.join("\n")
        },
      }),
    },

    // ② 续跑边界（I4）：这一轮结束了 → 判断要不要再来一轮
    event: async ({ event }) => {
      if (event.type !== "session.idle") return
      if (!("sessionID" in event)) return

      const state = readState(dir)
      if (state.paused) return                       // I5：暂停就不续
      if (state.runs >= state.maxIterations) return // 预算用完
      if (state.consecutiveFailures > state.failureStreakLimit) return

      // 闸门：只有"本轮真的落过实验"才续跑，避免用户闲聊也触发循环
      const runs = readRuns(dir)
      if (runs.length === 0) return
      const last = runs[runs.length - 1]
      if (last.run !== state.runs) return

      try {
        await client.session.prompt({
          sessionID: event.sessionID,
          agent: "autoresearch",
          parts: [
            {
              type: "text",
              text:
                "继续 autoresearch 循环。读 .auto/log.jsonl 尾部：上一轮是 " +
                `${last.status}` +
                "。先写下这一轮的新 hypothesis，再改一处代码，然后调用 experiment 工具。" +
                "不要重复已经失败且没有新想法的尝试。",
            },
          ],
        })
      } catch {
        // 续跑失败不应该把会话搞崩；下一轮 idle 会再试，或由人工/定时器兜底
      }
    },

    // ③ 确定性压缩（I6）：摘要从文件合成，不依赖幸存下来的对话
    "experimental.session.compacting": async (_input, output) => {
      const state = readState(dir)
      const runs = readRuns(dir).slice(-10)
      let prompt = ""
      try {
        prompt = fs.readFileSync(autoPath(dir, "prompt.md"), "utf-8")
      } catch {
        prompt = "(没有 .auto/prompt.md)"
      }
      const summary = [
        "# Autoresearch 会话状态（确定性重建）",
        "",
        "## 目标与约束（来自 .auto/prompt.md）",
        prompt,
        "",
        "## 最近实验（来自 .auto/log.jsonl）",
        ...runs.map(
          (r) =>
            `- #${r.run} ${r.status} metric=${r.metric ?? "n/a"} ${r.description}` +
            (r.hypothesis ? ` | hypothesis: ${r.hypothesis}` : ""),
        ),
        "",
        `## 预算`,
        `runs=${state.runs}/${state.maxIterations}, baseline=${state.baseline}, best=${state.best}, ` +
          `consecutiveFailures=${state.consecutiveFailures}`,
      ].join("\n")
      output.context.push(summary)
    },

    // ④ 无人值守免审批（护栏）
    "permission.ask": async (input, output) => {
      // 只放行实验必需的 shell / edit；其余保持 OpenCode 默认（会问人）
      if (input.action === "shell" || input.action === "edit") {
        output.status = "allow"
      }
    },
  }
}
