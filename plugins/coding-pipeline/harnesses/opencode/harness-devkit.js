// harness-devkit.js
// OpenCode plugin: injects the devkit standards and the OpenCode tool mapping at
// session start, and bridges tool events to the same hooks/*.sh scripts Claude Code
// runs, with a Claude-shaped stdin payload. Installed as
// ~/.config/opencode/plugins/harness-devkit.js with devkit.json beside it.
//
// Two host flavours are served. V2 (default export {id, setup}) registers session and tool
// hooks on the ctx it is given. V1 (named export HarnessDevkitPlugin) returns the server-style
// hook object: tool.execute.before/after and experimental.chat.messages.transform.
//
// Fails open: a hook that cannot run, times out or crashes never blocks a tool call.
// Only an exit 2 from a PreToolUse script blocks, and it does so with the script's message.

import { spawn as nodeSpawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

const HOOK_TIMEOUT_MS = 5000;
const EXIT_BLOCK = 2;
const CHILD_SESSION_CACHE_MAX = 512;

// OpenCode tool name -> Claude Code tool name, so matchers and scripts see the names they were written for.
// v1 names (bash, edit, task) and v2 names (shell, patch, subagent) map to the same Claude names.
const DEFAULT_TOOL_MAP = Object.freeze({
  bash: "Bash",
  read: "Read",
  edit: "Edit",
  write: "Write",
  multiedit: "MultiEdit",
  glob: "Glob",
  grep: "Grep",
  task: "Agent",
  shell: "Bash",
  patch: "Edit",
  subagent: "Agent",
});

const toClaudeName = (ocName, toolMap) =>
  typeof ocName === "string" && Object.hasOwn(toolMap, ocName) ? toolMap[ocName] : ocName;

// toClaudePayload — the Claude Code PreToolUse/PostToolUse stdin shape the scripts read.
// v2 hosts name the tool input `input`; v1 hosts name it `args`.
// OpenCode names the edited path `filePath`; the scripts read Claude's `file_path`.
function toClaudeInput(raw) {
  if (raw === null || typeof raw !== "object" || !Object.hasOwn(raw, "filePath")) return raw ?? {};
  const { filePath, ...rest } = raw;
  return { ...rest, file_path: filePath };
}

function toClaudePayload(event, sessionId, cwd, toolMap = DEFAULT_TOOL_MAP) {
  return {
    tool_name: toClaudeName(event.tool, toolMap),
    tool_input: toClaudeInput(event.input ?? event.args),
    session_id: sessionId,
    cwd,
  };
}

// matches — Claude matcher syntax ("Write|Edit|MultiEdit"), applied to the mapped tool name.
function matches(matcher, ocToolName, toolMap = DEFAULT_TOOL_MAP) {
  if (matcher === undefined || matcher === "" || matcher === "*") return true;
  return matcher.split("|").includes(toClaudeName(ocToolName, toolMap));
}

// OUTPUT_CAP_BYTES — buffered hook output per stream. The head is kept; the rest is dropped so a
// chatty hook cannot grow the plugin's heap without limit.
const OUTPUT_CAP_BYTES = 64 * 1024;

// capped — collects chunks up to OUTPUT_CAP_BYTES and reports the buffered head as text.
function capped() {
  const chunks = [];
  let size = 0;
  return {
    collect(chunk) {
      if (size >= OUTPUT_CAP_BYTES) return;
      const take = chunk.subarray(0, OUTPUT_CAP_BYTES - size);
      chunks.push(take);
      size += take.length;
    },
    text: () => Buffer.concat(chunks).toString("utf8"),
  };
}

// killGroup — SIGKILL the child's process group (the child is detached, so its pid is the group id).
// A group already gone is not an error: the child exited on its own.
function killGroup(child) {
  try {
    process.kill(-child.pid, "SIGKILL");
  } catch {
    try { child.kill("SIGKILL"); } catch { /* already exited */ }
  }
}

// defaultSpawn — runs argv with the payload on stdin; resolves {code, stdout, stderr}
// and rejects on spawn failure or timeout. The child leads its own process group so a
// timeout kills the hook's background children too, not only bash.
function defaultSpawn(argv, { stdin, env, timeoutMs }) {
  return new Promise((resolve, reject) => {
    let timer;
    let settled = false;
    const finish = (settle, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      settle(value);
    };
    const child = nodeSpawn(argv[0], argv.slice(1), { env, stdio: ["pipe", "pipe", "pipe"], detached: true });
    const out = capped();
    const err = capped();
    child.stdout.on("data", (chunk) => out.collect(chunk));
    child.stderr.on("data", (chunk) => err.collect(chunk));
    timer = setTimeout(() => {
      killGroup(child);
      finish(reject, new Error(`hook timed out after ${timeoutMs}ms`));
    }, timeoutMs);
    child.on("error", (e) => finish(reject, e));
    child.on("close", (code) => finish(resolve, { code, stdout: out.text(), stderr: err.text() }));
    // A script that exits before reading stdin raises EPIPE here; its exit code decides, so the error is not fatal.
    child.stdin.on("error", () => {});
    child.stdin.end(stdin);
  });
}

// runHook — runs one devkit hook script. The payload travels on stdin; argv carries only the script path.
async function runHook(
  scriptPath,
  payload,
  {
    timeoutMs = HOOK_TIMEOUT_MS,
    spawn = defaultSpawn,
    pluginRoot = dirname(dirname(scriptPath)),
  } = {},
) {
  const env = { ...process.env, CLAUDE_PLUGIN_ROOT: pluginRoot };
  const result = await spawn(["bash", scriptPath], { stdin: JSON.stringify(payload), env, timeoutMs });
  return { code: result.code, stdout: result.stdout ?? "", stderr: result.stderr ?? "" };
}

const list = (value) => (Array.isArray(value) ? value : []);

const DEFAULT_CONFIG_PATH =join(dirname(fileURLToPath(import.meta.url)), "devkit.json");

const defaultDeps = {
  spawn: defaultSpawn,
  warn: (message) => console.warn(message),
  configPath: DEFAULT_CONFIG_PATH,
  timeoutMs: HOOK_TIMEOUT_MS,
  toolMap: DEFAULT_TOOL_MAP,
};

// loadConfig — devkit.json written by the installer; unusable input disables the plugin (fail open).
function loadConfig(path, warn) {
  try {
    const parsed = JSON.parse(readFileSync(path, "utf8"));
    if (typeof parsed?.devkit_home !== "string" || !isAbsolute(parsed.devkit_home)) {
      throw new Error("devkit_home must be an absolute path");
    }
    return { devkit_home: parsed.devkit_home, hooks: parsed.hooks ?? {} };
  } catch (err) {
    warn(`harness-devkit: devkit.json unusable at ${path} (${err.message}); bootstrap and hooks disabled`);
    return null;
  }
}

// readBootstrap — the standards and the OpenCode tool mapping, injected into every model call.
function readBootstrap(devkitHome, warn) {
  const parts = [];
  for (const rel of ["STANDARDS.md", join("harnesses", "opencode", "tools.md")]) {
    try {
      parts.push(readFileSync(join(devkitHome, rel), "utf8"));
    } catch (err) {
      warn(`harness-devkit: bootstrap file ${rel} unreadable (${err.code ?? err.message}); skipped`);
    }
  }
  return parts.join("\n\n");
}

async function runGuarded(scriptPath, payload, pluginRoot, deps) {
  try {
    return await runHook(scriptPath, payload, { timeoutMs: deps.timeoutMs, spawn: deps.spawn, pluginRoot });
  } catch (err) {
    deps.warn(`harness-devkit: ${scriptPath} did not run, failing open: ${err.message}`);
    return null;
  }
}

// advisoryOf — the model-visible text a hook printed as {"hookSpecificOutput":{"additionalContext":"..."}}.
// Anything else on stdout (plain text, other JSON) is not an advisory.
function advisoryOf(stdout) {
  try {
    const text = JSON.parse(stdout)?.hookSpecificOutput?.additionalContext;
    return typeof text === "string" && text !== "" ? text : null;
  } catch {
    return null;
  }
}

// runEntries — runs every matching hook entry in order and collects their advisories. With
// `blocking`, the first exit 2 returns its message in `blocked`.
async function runEntries(entries, event, cwd, config, deps, blocking) {
  const advisories = [];
  try {
    const payload = toClaudePayload(event, event.sessionID ?? "", cwd, deps.toolMap);
    for (const entry of list(entries)) {
      if (!matches(entry.matcher, event.tool, deps.toolMap)) continue;
      const result = await runGuarded(join(config.devkit_home, "hooks", entry.script), payload, config.devkit_home, deps);
      if (blocking && result?.code === EXIT_BLOCK) {
        return { blocked: result.stdout.trim() || result.stderr.trim() || `blocked by ${entry.script}`, advisories };
      }
      const advisory = result?.code === 0 ? advisoryOf(result.stdout) : null;
      if (advisory !== null) advisories.push(advisory);
    }
  } catch (err) {
    deps.warn(`harness-devkit: hook dispatch failed open: ${err.message}`);
  }
  return { blocked: null, advisories };
}

// appendAdvisories — OpenCode has no additionalContext channel; the tool result text is what the
// model reads next, so advisories are appended to it. A sink without a text result is left alone.
// The text is model-visible, so it is stripped of control and bidi characters and capped in total.
const ADVISORY_CAP = 8192;
const CONTROL_CHARS = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g;
function appendAdvisories(sink, advisories) {
  if (advisories.length === 0 || sink === null || typeof sink !== "object" || typeof sink.output !== "string") return;
  let text = advisories.map((a) => a.replace(CONTROL_CHARS, "")).join("\n\n");
  if (text.length > ADVISORY_CAP) text = `${text.slice(0, ADVISORY_CAP)}\n[advisory truncated]`;
  sink.output = [sink.output, text].filter((part) => part !== "").join("\n\n");
}

// toolHooks — the PreToolUse/PostToolUse bridge, shared by the V2 setup and the V1 named export.
// `before` throws on exit 2, which is the documented block in both hosts. A PreToolUse advisory
// and the call's args are kept until the same call's `after`, which delivers it with the result.
function toolHooks(config, deps, cwd) {
  const pending = new Map();
  // Only a callID ties a `before` to its `after`; without one a pending entry could reach another call's result.
  return {
    before: async (event) => {
      const { blocked, advisories } = await runEntries(config.hooks.PreToolUse, event, cwd, config, deps, true);
      if (blocked !== null) throw new Error(blocked);
      if (event.callID === undefined) return;
      if (pending.size >= CHILD_SESSION_CACHE_MAX) pending.delete(pending.keys().next().value);
      pending.set(event.callID, { args: event.input ?? event.args, advisories });
    },
    after: async (event, sink) => {
      const before = event.callID === undefined ? undefined : pending.get(event.callID);
      pending.delete(event.callID);
      const args = event.input ?? event.args ?? before?.args;
      const { advisories } = await runEntries(config.hooks.PostToolUse, { ...event, args }, cwd, config, deps, false);
      appendAdvisories(sink, [...(before?.advisories ?? []), ...advisories]);
    },
  };
}

// bootstrapHook — the V2 session hook that appends the standards to `system`. A session whose
// record carries a parentID is a task subagent and gets no bootstrap (its controller workflow
// belongs to the parent). A failed lookup fails open: the bootstrap is injected.
function bootstrapHook(bootstrap, getSession, warn) {
  const childSessions = new Map();

  const remember = (sessionID, child) => {
    if (childSessions.size >= CHILD_SESSION_CACHE_MAX) childSessions.delete(childSessions.keys().next().value);
    childSessions.set(sessionID, child);
  };

  const isChild = async (sessionID) => {
    if (typeof getSession !== "function") return false;
    if (childSessions.has(sessionID)) return childSessions.get(sessionID);
    try {
      const session = await getSession({ sessionID });
      if (!session || typeof session !== "object" || session.id !== sessionID) {
        throw new Error("session lookup returned no usable record");
      }
      const child = typeof session.parentID === "string" && session.parentID.length > 0;
      remember(sessionID, child);
      return child;
    } catch (err) {
      warn(`harness-devkit: session lookup failed for ${sessionID}, treating it as top-level: ${err.message}`);
      return false;
    }
  };

  const inject = (event) => {
    if (!Array.isArray(event.system)) {
      warn("harness-devkit: session hook event has no system array; bootstrap skipped");
      return;
    }
    event.system.push({ type: "text", text: bootstrap });
  };

  return async (event) => {
    if (!event.sessionID || !(await isChild(event.sessionID))) inject(event);
  };
}

// internals — the helpers, reachable by tests through one frozen non-function object. A V1 loader
// calls each exported function as a plugin, so no helper may be exported as a function.
export const internals = Object.freeze({ toClaudePayload, matches, runHook, defaultSpawn, DEFAULT_TOOL_MAP });

export default {
  id: "harness-devkit",
  async setup(ctx, overrides = {}) {
    const deps = { ...defaultDeps, ...overrides };
    const config = loadConfig(deps.configPath, deps.warn);
    if (config === null) return;

    const bootstrap = readBootstrap(config.devkit_home, deps.warn);
    const cwd = ctx.directory ?? process.cwd();

    if (bootstrap !== "") {
      const inject = bootstrapHook(bootstrap, ctx.session.get, deps.warn);
      for (const name of ["context", "compaction", "generate"]) {
        ctx.session.hook(name, inject);
      }
    }

    const tools = toolHooks(config, deps, cwd);
    ctx.tool.hook("execute.before", tools.before);
    ctx.tool.hook("execute.after", tools.after);
  },
};

// HarnessDevkitPlugin — the V1 server-style export. V1 hosts discover it by name and receive
// the hook object back. V1 passes the tool input on `output.args` of the before hook and the
// tool result text on `output.output` of the after hook.
export const HarnessDevkitPlugin = async (ctx, overrides = {}) => {
  const deps = { ...defaultDeps, ...overrides };
  const config = loadConfig(deps.configPath, deps.warn);
  if (config === null) return {};

  const bootstrap = readBootstrap(config.devkit_home, deps.warn);
  const tools = toolHooks(config, deps, ctx.directory ?? process.cwd());

  return {
    "tool.execute.before": async (input, output) =>
      tools.before({ tool: input.tool, sessionID: input.sessionID, callID: input.callID, args: output?.args }),
    "tool.execute.after": async (input, output) =>
      tools.after({ tool: input.tool, sessionID: input.sessionID, callID: input.callID, args: input.args }, output),
    "experimental.chat.messages.transform": async (_input, output) => {
      if (bootstrap === "" || !output?.messages?.length) return;
      const firstUser = output.messages.find((m) => m.info?.role === "user");
      if (!firstUser || !firstUser.parts?.length) return;
      if (firstUser.parts.some((p) => p.type === "text" && p.text === bootstrap)) return;
      firstUser.parts.unshift({ type: "text", text: bootstrap });
    },
  };
};
