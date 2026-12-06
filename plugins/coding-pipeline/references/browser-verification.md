# Browser verification and debugging

Drive a running page to verify a behaviour, and inspect its console, network, performance and
memory to debug one. This file covers the interactive tools only. The **test sensor** is
Playwright: specs in the repo, run in CI, falsified per the Coder's Phase 3 (see
`frontend-hardening-reference.md` § 9). Nothing here replaces a spec.

The tools are **optional**. The devkit never installs them, the project never depends on them, and
a check that needs one and cannot run is reported as UNMEASURED, never as passed.

## Tools and pins

Flags below were checked against `--help` of these exact versions on 2026-12-06. Upgrading a pin is
a `/deps` change, not a side effect of a debugging session.

| Tool | Use it for | Pin | Install (operator, once) |
|---|---|---|---|
| `playwright-cli` | drive and verify: open, snapshot, click, fill, console, requests, screenshot, tracing | `@playwright/cli` 0.1.25 | `npm install -g @playwright/cli@0.1.25` |
| `chrome-devtools` (the CLI inside `chrome-devtools-mcp`) | debug: console messages, network requests, performance traces, heap snapshots, Lighthouse | `chrome-devtools-mcp` 1.15.0 | `npm install -g chrome-devtools-mcp@1.15.0` |

Do not use `chrome-devtools-cli` (bin `chrome-mcp-cli`): it is a third-party wrapper and is
deprecated upstream.

## Safe defaults

Every run keeps these. Relaxing one is a decision to write into the run's notes, with its reason.

- **Isolated profile.** `playwright-cli open` with no `--persistent` or `--profile` uses an
  in-memory profile. `chrome-devtools-mcp` takes `--isolated`, which uses a temporary user-data-dir
  removed on close. Never attach to a browser that holds real sessions (`--autoConnect`,
  `--browserUrl`, a `--userDataDir` you did not create for the run).
- **Headless.** Headless is the default in `playwright-cli`; `--headed` is for a human watching.
  For `chrome-devtools-mcp` pass `--headless`.
- **Telemetry off.** `chrome-devtools-mcp --no-usage-statistics --no-performance-crux` (or
  `CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS=1`). `--no-performance-crux` stops trace URLs being sent
  to the CrUX API. `playwright-cli` 0.1.25 ships no telemetry switch; run it against local or named
  staging targets only.
- **No script evaluation unless the run needs it.** `chrome-devtools-mcp --no-javascript-evaluation`
  disables the `evaluate_script` entry points. It is not a JavaScript sandbox: page scripts still run.
- **Targets.** `localhost` or a named staging URL only. Never production with real accounts, and
  never a host the user did not name (`tool-scans.md`).
- **Tokens stay out of URLs.** Do not type a token into a URL bar or a query string. When sharing
  network output, add `--redactNetworkHeaders` and redact any token that survives in a quoted URL.
- **Network filters.** `chrome-devtools-mcp --allowedUrlPattern`
  (Chrome 149+) and `--blockedUrlPattern` limit navigations and subresource requests. They are not a security boundary: page scripts and permitted interactions still reach other origins. Use exact
  hosts; patterns with regexp groups are rejected.
- **Small output.** `--screenshotMaxWidth` and `--screenshotMaxHeight` keep image tokens down.

## Verify with playwright-cli

1. `playwright-cli open <url>` — one browser session per run; name it with `-s=<session>` when two runs overlap.
2. `playwright-cli snapshot` — the element refs for the steps that follow.
3. `playwright-cli fill <ref> <text>`, `click <ref>`, `goto <url>` — drive the flow the Tasks row names.
4. Check the outcome the row names: `find <text>` or the snapshot for the rendered state, `console`
   for errors, `requests` (then `request <index>`) for the calls made.
5. `playwright-cli close` when done. A session that outlives its run leaves state for the next one.

## Debug with the chrome-devtools CLI

Start a daemon per run with `chrome-devtools start --sessionId <uuid>` and pass the same ID to every
command; `chrome-devtools stop --sessionId <uuid>` at the end.

- **Console:** `list_pages`, then `list_console_messages <pageId>` (`--types` narrows the kinds); `get_console_message <pageId> <msgid>` for one entry with its stack.
- **Network:** `list_network_requests <pageId>`, then `get_network_request <pageId> --reqid <n>` for the headers and bodies of one request.
- **Performance:** `performance_start_trace`, reproduce the slow step, `performance_stop_trace`, then `performance_analyze_insight <pageId> <insightSetId> <insightName>` for the insight the trace reports. `lighthouse_audit` gives a page-level score, not a root cause.
- **Memory:** `take_heapsnapshot <pageId> <file>` before and after the repeated action, then `compare_heapsnapshots <base> <current>`. `get_heapsnapshot_retainers <file> <nodeId>` names what keeps a leaked object alive. Snapshot files go under `$TMPDIR`.

## Findings become Playwright specs

A bug reproduced or a behaviour confirmed in a browser session is written up as a Playwright spec in
the repo's own suite, named with the Test Case row it proves. Assert the observable result (the
rendered text, the state, the request the page made), not the console output or a screenshot. Then
falsify the spec like any other test.

`playwright-cli recording-stop` prints the recorded actions as Playwright code and `generate-locator`
gives a locator for one element. Both are starting points: review the code, add the assertion,
and never commit a raw recording.

Debugging scripts, traces, heap snapshots and screenshots stay under `$TMPDIR`, not in the repo.
