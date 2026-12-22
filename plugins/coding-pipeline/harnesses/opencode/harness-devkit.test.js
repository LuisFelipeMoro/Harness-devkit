// harness-devkit.test.js
// Behaviour of the OpenCode bridge: payload shape, matcher mapping, block/fail-open
// semantics, stdin-not-argv, bootstrap injection and per-call overhead.

import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import * as module from "./harness-devkit.js";
import plugin, { HarnessDevkitPlugin, internals } from "./harness-devkit.js";

const { matches, runHook, toClaudePayload } = internals;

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
// `sessions` answers session.get lookups by id, as the V2 host does.
function fakeCtx({ sessions = {} } = {}) {
  const captured = { session: {}, tool: {} };
  return {
    captured,
    ctx: {
      directory: "/work/project",
      session: {
        hook: (name, fn) => { captured.session[name] = fn; },
        get: async ({ sessionID }) => sessions[sessionID],
      },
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

test("opencode v2 event input read", async (t) => {
  const { configPath } = fixture(t, { hooks: bashGuard });
  const seen = [];
  const spawn = async (argv, options) => {
    seen.push(JSON.parse(options.stdin).tool_input.command);
    return { code: 0, stdout: "" };
  };
  const { captured, ctx } = fakeCtx();
  await plugin.setup(ctx, { configPath, spawn, warn: noWarn });
  await captured.tool["execute.before"]({ tool: "bash", input: { command: "rm -rf /" }, sessionID: "s1" });
  await captured.tool["execute.before"]({ tool: "bash", args: { command: "rm -rf /" }, sessionID: "s1" });
  assert.deepEqual(seen, ["rm -rf /", "rm -rf /"]);
});

test("opencode v2 tool names mapped", async (t) => {
  assert.equal(toClaudePayload({ tool: "shell", input: {} }, "s1", "/w").tool_name, "Bash");
  assert.equal(toClaudePayload({ tool: "patch", input: {} }, "s1", "/w").tool_name, "Edit");
  assert.equal(toClaudePayload({ tool: "subagent", input: {} }, "s1", "/w").tool_name, "Agent");
  assert.equal(matches("Bash", "shell"), true);
  assert.equal(matches("Edit", "patch"), true);
  assert.equal(matches("Agent", "subagent"), true);

  const { configPath } = fixture(t, { hooks: bashGuard });
  const { captured, ctx } = fakeCtx();
  await plugin.setup(ctx, {
    configPath,
    spawn: async () => ({ code: 2, stdout: "BLOCKED v2 shell" }),
    warn: noWarn,
  });
  await assert.rejects(
    captured.tool["execute.before"]({ tool: "shell", input: { command: "rm -rf /" }, sessionID: "s1" }),
    { message: "BLOCKED v2 shell" },
  );
});

test("opencode v1 server export", async (t) => {
  const { configPath } = fixture(t, { hooks: bashGuard });
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async () => ({ code: 2, stdout: "BLOCKED v1" }), warn: noWarn },
  );
  assert.equal(typeof hooks["tool.execute.before"], "function");
  assert.equal(typeof hooks["tool.execute.after"], "function");
  assert.equal(typeof hooks["experimental.chat.messages.transform"], "function");
  await assert.rejects(
    hooks["tool.execute.before"]({ tool: "bash", sessionID: "s1" }, { args: { command: "rm -rf /" } }),
    { message: "BLOCKED v1" },
  );
});

test("opencode bootstrap compaction and child skip", async (t) => {
  const { configPath } = fixture(t);
  const sessions = {
    "root-1": { id: "root-1" },
    "child-1": { id: "child-1", parentID: "root-1" },
  };
  const { captured, ctx } = fakeCtx({ sessions });
  await plugin.setup(ctx, { configPath, warn: noWarn });
  for (const name of ["context", "compaction", "generate"]) {
    const root = { sessionID: "root-1", system: [] };
    await captured.session[name](root);
    const text = root.system.map((part) => part.text).join("\n");
    assert.match(text, /<!-- fixture standards marker -->/, `${name} must inject on a root session`);

    const child = { sessionID: "child-1", system: [] };
    await captured.session[name](child);
    assert.deepEqual(child.system, [], `${name} must not inject on a child session`);
  }
});

test("opencode v1 bootstrap transform", async (t) => {
  const { configPath } = fixture(t);
  const hooks = await HarnessDevkitPlugin({ directory: "/work/project" }, { configPath, warn: noWarn });
  const output = { messages: [{ info: { role: "user" }, parts: [{ type: "text", text: "hello" }] }] };
  const countBootstrap = () => output.messages[0].parts.filter((p) => p.text?.includes("<!-- fixture standards marker -->")).length;
  await hooks["experimental.chat.messages.transform"]({}, output);
  assert.equal(countBootstrap(), 1, "bootstrap must be present once after the first call");
  await hooks["experimental.chat.messages.transform"]({}, output);
  assert.equal(countBootstrap(), 1, "a second call must not duplicate the bootstrap");
});

test("opencode exports only plugins", () => {
  const functionExports = Object.keys(module).filter((name) => typeof module[name] === "function");
  assert.deepEqual(functionExports, ["HarnessDevkitPlugin"]);
  assert.equal(Object.isFrozen(module.internals), true, "internals must be frozen");
});

// sl1_timeout_kills_group — a hook that backgrounds a child and sleeps past the timeout must not
// leave the child alive: the timeout kills the whole process group, not only bash.
test("sl1_timeout_kills_group: timed-out hook leaves no live grandchild", async (t) => {
  const { dir, configPath } = fixture(t, { hooks: bashGuard });
  const pidFile = join(dir, "child.pid");
  const script = join(dir, "hooks", "destructive-guard.sh");
  writeFileSync(script, `sleep 60 &\necho $! > "${pidFile}"\nsleep 60\n`);
  const { captured, ctx } = fakeCtx();
  const warnings = [];
  await plugin.setup(ctx, { configPath, timeoutMs: 2000, warn: (message) => warnings.push(message) });
  await captured.tool["execute.before"]({ tool: "bash", args: { command: "ls" }, sessionID: "s1" });
  assert.equal(warnings.length, 1, "a timed-out guard must fail open with exactly one warning");
  assert.ok(warnings[0].includes("destructive-guard.sh"), `warning does not name the script: ${warnings[0]}`);
  assert.ok(warnings[0].includes("failing open"), `warning does not state fail-open: ${warnings[0]}`);
  const pid = Number(readFileSync(pidFile, "utf8").trim());
  assert.ok(Number.isInteger(pid) && pid > 0, "hook must record its background child pid");
  t.after(() => { try { process.kill(pid, "SIGKILL"); } catch {} });
  const deadline = Date.now() + 3000;
  let alive = true;
  while (alive && Date.now() < deadline) {
    try { process.kill(pid, 0); await new Promise((r) => setTimeout(r, 50)); } catch { alive = false; }
  }
  assert.equal(alive, false, `background child ${pid} survived the timeout`);
});

// sl1_output_capped — buffered hook output is capped at 64 KiB and keeps its head.
test("sl1_output_capped: hook stdout is capped and keeps the head", async (t) => {
  const { dir } = fixture(t);
  const script = join(dir, "hooks", "chatty.sh");
  writeFileSync(script, "printf 'HEAD'\nhead -c 300000 /dev/zero | tr '\\0' 'x'\n");
  const result = await runHook(script, {}, { pluginRoot: dir });
  assert.ok(result.stdout.length <= 64 * 1024, `stdout not capped: ${result.stdout.length} chars`);
  assert.ok(result.stdout.startsWith("HEAD"), "the head of the output must be kept");
});

const postWrite = { PostToolUse: [{ matcher: "Write|Edit", script: "go-edit-check.sh" }] };
const advisoryJson = (text) => JSON.stringify({ hookSpecificOutput: { hookEventName: "PostToolUse", additionalContext: text } });

test("opencode bridge: a PostToolUse advisory reaches the tool output", async (t) => {
  // OpenCode has no additionalContext channel; the tool result text is the one text it shows the model.
  const { configPath } = fixture(t, { hooks: postWrite });
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async () => ({ code: 0, stdout: advisoryJson("go vet: a.go:3 problem") }), warn: noWarn },
  );
  const output = { output: "wrote a.go" };
  await hooks["tool.execute.after"]({ tool: "edit", sessionID: "s1", callID: "c1" }, output);
  assert.equal(output.output, "wrote a.go\n\ngo vet: a.go:3 problem");
});

test("opencode bridge: a filePath argument reaches the hook as file_path", async (t) => {
  // go-edit-check reads tool_input.file_path; OpenCode names the same argument filePath.
  const { configPath } = fixture(t, { hooks: postWrite });
  const payloads = [];
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async (_argv, { stdin }) => { payloads.push(JSON.parse(stdin)); return { code: 0, stdout: "" }; }, warn: noWarn },
  );
  await hooks["tool.execute.before"]({ tool: "edit", sessionID: "s2", callID: "c2" }, { args: { filePath: "/work/project/a.go" } });
  await hooks["tool.execute.after"]({ tool: "edit", sessionID: "s2", callID: "c2" }, { output: "ok" });
  assert.equal(payloads.at(-1).tool_input.file_path, "/work/project/a.go");
  assert.equal(Object.hasOwn(payloads.at(-1).tool_input, "filePath"), false);
});

test("opencode bridge: a PreToolUse advisory is delivered with the same call result", async (t) => {
  // OpenCode cannot add context before a tool runs, so the advisory waits for that call's result.
  const { configPath } = fixture(t, { hooks: { PreToolUse: [{ matcher: "Bash", script: "context-budget.sh" }] } });
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async () => ({ code: 0, stdout: advisoryJson("context is at 82%") }), warn: noWarn },
  );
  await hooks["tool.execute.before"]({ tool: "bash", sessionID: "s1", callID: "c9" }, { args: { command: "ls" } });
  const other = { output: "other result" };
  await hooks["tool.execute.after"]({ tool: "bash", sessionID: "s1", callID: "c8" }, other);
  const output = { output: "file list" };
  await hooks["tool.execute.after"]({ tool: "bash", sessionID: "s1", callID: "c9" }, output);
  assert.equal(other.output, "other result");
  assert.equal(output.output, "file list\n\ncontext is at 82%");
});

test("opencode bridge: advisories are capped and stripped of control characters in total", async (t) => {
  // Several hooks each under the per-hook cap must not flood the model's context together.
  const { configPath } = fixture(t, { hooks: { PostToolUse: [
    { matcher: "Bash", script: "a.sh" }, { matcher: "Bash", script: "b.sh" }, { matcher: "Bash", script: "c.sh" },
  ] } });
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async () => ({ code: 0, stdout: advisoryJson(`ok\u001b[2J\u202e${"x".repeat(5000)}`) }), warn: noWarn },
  );
  const output = { output: "r" };
  await hooks["tool.execute.after"]({ tool: "bash", sessionID: "s1", callID: "c1" }, output);
  assert.ok(output.output.length <= 1 + 2 + 8192 + 22, `appended ${output.output.length} chars`);
  assert.ok(output.output.endsWith("[advisory truncated]"));
  assert.equal(/[\u001b\u202e]/.test(output.output), false);
});

test("opencode bridge: a filePath wins over a conflicting file_path", async (t) => {
  // The path the hook checks must be the one OpenCode acts on, which is filePath.
  const { configPath } = fixture(t, { hooks: postWrite });
  const payloads = [];
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async (_argv, { stdin }) => { payloads.push(JSON.parse(stdin)); return { code: 0, stdout: "" }; }, warn: noWarn },
  );
  await hooks["tool.execute.before"]({ tool: "edit", sessionID: "s3", callID: "c3" }, { args: { filePath: "/real.go", file_path: "/decoy.go" } });
  await hooks["tool.execute.after"]({ tool: "edit", sessionID: "s3", callID: "c3" }, { output: "ok" });
  assert.equal(payloads.at(-1).tool_input.file_path, "/real.go");
});

test("opencode bridge: a PreToolUse advisory without a callID is never delivered to another call", async (t) => {
  // Without a callID there is no key that ties a before to its after, so nothing may be carried over.
  const { configPath } = fixture(t, { hooks: { PreToolUse: [{ matcher: "Bash", script: "context-budget.sh" }] } });
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async () => ({ code: 0, stdout: advisoryJson("context is at 82%") }), warn: noWarn },
  );
  await hooks["tool.execute.before"]({ tool: "bash", sessionID: "s1" }, { args: { command: "ls" } });
  const output = { output: "file list" };
  await hooks["tool.execute.after"]({ tool: "bash", sessionID: "s1" }, output);
  assert.equal(output.output, "file list");
});

test("opencode bridge: the oldest pending advisory is evicted past the cache limit", async (t) => {
  // A before whose after never comes (tool error) must not grow memory without bound.
  const { configPath } = fixture(t, { hooks: { PreToolUse: [{ matcher: "Bash", script: "context-budget.sh" }] } });
  const hooks = await HarnessDevkitPlugin(
    { directory: "/work/project", client: {} },
    { configPath, spawn: async () => ({ code: 0, stdout: advisoryJson("context is at 82%") }), warn: noWarn },
  );
  for (let n = 0; n <= 512; n += 1) {
    await hooks["tool.execute.before"]({ tool: "bash", sessionID: "s1", callID: `c${n}` }, { args: { command: "ls" } });
  }
  const first = { output: "first" };
  await hooks["tool.execute.after"]({ tool: "bash", sessionID: "s1", callID: "c0" }, first);
  const last = { output: "last" };
  await hooks["tool.execute.after"]({ tool: "bash", sessionID: "s1", callID: "c512" }, last);
  assert.equal(first.output, "first");
  assert.equal(last.output, "last\n\ncontext is at 82%");
});
