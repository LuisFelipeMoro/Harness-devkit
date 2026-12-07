---
name: map
description: Write a read-only, file:line-cited map of the code a topic touches (blast radius, reuse, prior art, conventions, contracts, tests). Usage: /map <topic> [--print], e.g. "/map rate limiting on the public API".
---

**Input**: a topic or area (ask if missing); `--print` to print instead of writing.
**Output**: `docs/plans/{slug}/codebase-map.md`, or the map printed.
**Boundary**: read-only — no design, no plan, no code. Dispatches: one read-only `explorer` dispatch at tier `fast` (one per area if the topic spans independent areas).

## Steps

1. Derive `{slug}` from the topic (kebab-case, ≤ 5 words). If `docs/plans/{slug}/codebase-map.md` exists, say so and ask: refresh or keep.
2. Run `python3 scripts/symbol-index.py > docs/plans/{slug}/symbol-index.txt` (plugin-relative script, `scripts/symbol-index.py`) before dispatching. Exit 2 → the index is UNMEASURED: say so and continue without it. Then, at this step, read `references/map-procedure.md` (this skill's) and dispatch the mapper exactly as it says — `dispatch-subagent explorer fast`, file paths in the prompt (the index path included), never pasted contents.
3. Check the return before writing: all seven sections present, every entry has `file:line`, the blast-radius total line is stated. A section missing or uncited → one narrow re-dispatch for that section only.
4. Spot-check the blast radius yourself: run LSP find-references (or grep) on the two most-changed symbols and compare counts. A mismatch is corrected in the map and noted under the total line.
5. Write the file (or print with `--print`) using the output shape in `references/map-procedure.md`. Print the total line and the path.

Next: `/planning` for the same topic — it reuses this map instead of re-mapping. Claude asks first: run it now / you run it later / stop.
