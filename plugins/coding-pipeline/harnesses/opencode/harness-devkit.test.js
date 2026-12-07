// harness-devkit.test.js
// Behaviour of the OpenCode bridge: payload shape, matcher mapping, block/fail-open
// semantics, stdin-not-argv, bootstrap injection and per-call overhead.

import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import plugin, { matches, runHook, toClaudePayload } from "./harness-devkit.js";

const noWarn = () => {};

// fixture — a devkit home with STANDARDS.md, the OpenCode tools.md and a devkit.json pointing at them.
function fixture(t, { hooks = {} } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "harness-devkit-opencode-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, "harnesses", "opencode"), { recursive: true });
  mkdirSync(join(dir, "hooks"), { recursive: true });
  writeFileSync(join(dir, "STANDARDS.md"), "<!-- fixture standards marker -->\n# Standards\n");
  writeFileSync(join(dir, "harnesses", "opencode", "tools.md"), "## OpenCode tool mapping\n\n| action | tool |\n");
  const configPath = join(dir, "devkit.json");
  writeFileSync(configPath, JSON.stringify({ devkit_home: dir, hooks }));
  return { dir, configPath };
}

// fakeCtx — captures the hooks the plugin registers so a test can invoke them directly.
function fakeCtx() {
  const captured = { session: {}, tool: {} };
  return {
    captured,
    ctx: {
      directory: "/work/project",
      session: { hook: (name, fn) => { captured.session[name] = fn; } },
      tool: { hook: (name, fn) => { captured.tool[name] = fn; } },
    },
  };
}

const bashGuard = { PreToolUse: [{ matcher: "Bash", script: "destructive-guard.sh" }] };

test("toClaudePayload maps bash args", () => {
  const payload = toClaudePayload({ tool: "bash", args: { command: "ls" } }, "sess-1", "/work/project");
  assert.deepEqual(payload, {
    tool_name: "Bash",
    tool_input: { command: "ls" },
    session_id: "sess-1",
    cwd: "/work/project",
  });
});

test("matches maps matcher tokens", () => {
  assert.equal(matches("Write|Edit|MultiEdit", "edit"), true);
  assert.equal(matches("Write|Edit|MultiEdit", "read"), false);
});

test("exit 2 blocks with script message", async (t) => {
  const { configPath } = fixture(t, { hooks: bashGuard });
  const { captured, ctx } = fakeCtx();
  await plugin.setup(ctx, {
    configPath,
    spawn: async () => ({ code: 2, stdout: "BLOCKED x" }),
    warn: noWarn,
  });
  await assert.rejects(
    captured.tool["execute.before"]({ tool: "bash", args: { command: "rm -rf /" }, sessionID: "s1" }),
    { message: "BLOCKED x" },
  );
});

test("crash fails open", async (t) => {
  const { configPath } = fixture(t, { hooks: bashGuard });
  const { captured, ctx } = fakeCtx();
  const warnings = [];
  await plugin.setup(ctx, {
    configPath,
    spawn: async () => { throw new Error("spawn failed"); },
    warn: (message) => warnings.push(message),
  });
  await captured.tool["execute.before"]({ tool: "bash", args: { command: "ls" }, sessionID: "s1" });
  assert.equal(warnings.length, 1);
});

test("payload goes to stdin not argv", async () => {
  const calls = [];
  const payload = { tool_name: "Bash", tool_input: { command: "echo $(id)" }, session_id: "s1", cwd: "/work/project" };
  await runHook("/fixture/devkit/hooks/destructive-guard.sh", payload, {
    spawn: async (argv, options) => {
      calls.push({ argv, stdin: options.stdin });
      return { code: 0, stdout: "" };
    },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].argv, ["bash", "/fixture/devkit/hooks/destructive-guard.sh"]);
  assert.equal(calls[0].stdin, JSON.stringify(payload));
});

test("bootstrap injected at session start", async (t) => {
  const { configPath } = fixture(t);
  const { captured, ctx } = fakeCtx();
  await plugin.setup(ctx, { configPath, warn: noWarn });
  const event = { system: [] };
  captured.session.context(event);
  const text = event.system.map((part) => part.text).join("\n");
  assert.match(text, /<!-- fixture standards marker -->/);
  assert.match(text, /## OpenCode tool mapping/);
});

test("bridge overhead under 50ms", async (t) => {
  const { dir } = fixture(t);
  const script = join(dir, "hooks", "noop.sh");
  writeFileSync(script, "exit 0\n");
  const payload = { tool_name: "Bash", tool_input: { command: "ls" }, session_id: "s1", cwd: dir };
  const samples = [];
  for (let i = 0; i < 20; i++) {
    const start = performance.now();
    await runHook(script, payload, { pluginRoot: dir });
    samples.push(performance.now() - start);
  }
  samples.sort((a, b) => a - b);
  const median = (samples[9] + samples[10]) / 2;
  assert.ok(median <= 50, `median bridge overhead ${median.toFixed(1)}ms exceeds 50ms`);
});

test("opencode bad config warns and disables", async (t) => {
  const { configPath } = fixture(t, { hooks: bashGuard });
  const cases = [
    "{ not valid json",
    JSON.stringify({ devkit_home: "relative/harness-devkit", hooks: bashGuard }),
  ];
  for (const badConfig of cases) {
    writeFileSync(configPath, badConfig);
    const { captured, ctx } = fakeCtx();
    const warnings = [];
    await plugin.setup(ctx, { configPath, warn: (message) => warnings.push(message) });
    assert.equal(warnings.length, 1, `expected one warning for ${badConfig}, got ${warnings.length}`);
    assert.ok(warnings[0].includes(configPath), `warning does not name ${configPath}: ${warnings[0]}`);
    assert.deepEqual(Object.keys(captured.tool), [], "no tool hook may be registered under a bad config");
    assert.deepEqual(Object.keys(captured.session), [], "no session hook may be registered under a bad config");
  }
});
