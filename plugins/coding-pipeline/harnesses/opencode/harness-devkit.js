// harness-devkit.js
// OpenCode plugin: injects the devkit standards and the OpenCode tool mapping at
// session start, and bridges tool events to the same hooks/*.sh scripts Claude Code
// runs, with a Claude-shaped stdin payload. Installed as
// ~/.config/opencode/plugins/harness-devkit.js with devkit.json beside it.
//
// Fails open: a hook that cannot run, times out or crashes never blocks a tool call.
// Only an exit 2 from a PreToolUse script blocks, and it does so with the script's message.

import { spawn as nodeSpawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

const HOOK_TIMEOUT_MS = 5000;
const EXIT_BLOCK = 2;

// OpenCode tool name -> Claude Code tool name, so matchers and scripts see the names they were written for.
export const DEFAULT_TOOL_MAP = Object.freeze({
  bash: "Bash",
  read: "Read",
  edit: "Edit",
  write: "Write",
  multiedit: "MultiEdit",
  glob: "Glob",
  grep: "Grep",
  task: "Agent",
});

const toClaudeName = (ocName, toolMap) =>
  typeof ocName === "string" && Object.hasOwn(toolMap, ocName) ? toolMap[ocName] : ocName;

const list = (value) => (Array.isArray(value) ? value : []);

// toClaudePayload — the Claude Code PreToolUse/PostToolUse stdin shape the scripts read.
export function toClaudePayload(event, sessionId, cwd, toolMap = DEFAULT_TOOL_MAP) {
  return {
    tool_name: toClaudeName(event.tool, toolMap),
    tool_input: event.args ?? {},
    session_id: sessionId,
    cwd,
  };
}

// matches — Claude matcher syntax ("Write|Edit|MultiEdit"), applied to the mapped tool name.
export function matches(matcher, ocToolName, toolMap = DEFAULT_TOOL_MAP) {
  if (matcher === undefined || matcher === "" || matcher === "*") return true;
  return matcher.split("|").includes(toClaudeName(ocToolName, toolMap));
}

// defaultSpawn — runs argv with the payload on stdin; resolves {code, stdout, stderr}
// and rejects on spawn failure or timeout.
export function defaultSpawn(argv, { stdin, env, timeoutMs }) {
  return new Promise((resolve, reject) => {
    let timer;
    let settled = false;
    const finish = (settle, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      settle(value);
    };
    const child = nodeSpawn(argv[0], argv.slice(1), { env, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk) => { stdout += chunk; });
    child.stderr.on("data", (chunk) => { stderr += chunk; });
    timer = setTimeout(() => {
      child.kill("SIGKILL");
      finish(reject, new Error(`hook timed out after ${timeoutMs}ms`));
    }, timeoutMs);
    child.on("error", (err) => finish(reject, err));
    child.on("close", (code) => finish(resolve, { code, stdout, stderr }));
    // A script that exits before reading stdin raises EPIPE here; its exit code decides, so the error is not fatal.
    child.stdin.on("error", () => {});
    child.stdin.end(stdin);
  });
}

// runHook — runs one devkit hook script. The payload travels on stdin; argv carries only the script path.
export async function runHook(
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

const DEFAULT_CONFIG_PATH = join(dirname(fileURLToPath(import.meta.url)), "devkit.json");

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

// runEntries — runs every matching hook entry in order. With `blocking`, the first exit 2
// returns its message; otherwise all entries run and nothing is returned.
async function runEntries(entries, event, cwd, config, deps, blocking) {
  try {
    const payload = toClaudePayload(event, event.sessionID ?? "", cwd, deps.toolMap);
    for (const entry of list(entries)) {
      if (!matches(entry.matcher, event.tool, deps.toolMap)) continue;
      const result = await runGuarded(join(config.devkit_home, "hooks", entry.script), payload, config.devkit_home, deps);
      if (blocking && result?.code === EXIT_BLOCK) {
        return result.stdout.trim() || result.stderr.trim() || `blocked by ${entry.script}`;
      }
    }
    return null;
  } catch (err) {
    deps.warn(`harness-devkit: hook dispatch failed open: ${err.message}`);
    return null;
  }
}

export default {
  id: "harness-devkit",
  async setup(ctx, overrides = {}) {
    const deps = { ...defaultDeps, ...overrides };
    const config = loadConfig(deps.configPath, deps.warn);
    if (config === null) return;

    const bootstrap = readBootstrap(config.devkit_home, deps.warn);
    const cwd = ctx.directory ?? process.cwd();

    if (bootstrap !== "") {
      ctx.session.hook("context", (e) => {
        e.system.push({ type: "text", text: bootstrap });
      });
    }

    ctx.tool.hook("execute.before", async (e) => {
      const message = await runEntries(config.hooks.PreToolUse, e, cwd, config, deps, true);
      if (message !== null) throw new Error(message);
    });

    ctx.tool.hook("execute.after", async (e) => {
      await runEntries(config.hooks.PostToolUse, e, cwd, config, deps, false);
    });
  },
};
