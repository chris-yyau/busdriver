# Litmus: Configuration and Review Features

> Loaded on demand by `litmus/SKILL.md` when you need a `LITMUS_*` variable or the rules of a review feature.

## Configuration (Environment Variables)

These govern both commit and PR review modes:
- `BUSDRIVER_REVIEW_CLI=auto` — choose review backend (auto/codex/agy/builtin/none). Per-role routing: `.claude/busdriver.json`
- `LITMUS_MODE=pr` — switches to PR deep review mode
- `LITMUS_PR_BASE=main` — override base branch (auto-prefixed to `origin/<branch>` if no `origin/` prefix; defaults to `origin/HEAD` or `origin/main`). It changes only what the review reads: the pre-PR gate checks against the default branch, and blocks a `gh pr create --base` that names another one (#1535)
- `LITMUS_PR_FAST=1` — skip the independent Claude Security/Bugs backstop (codex-only). Audited bypass: writes a distinct `PASS-FAST-<diff_hash>-<epoch>` marker logged as `pr-fast-bypass`; the gate honors it only via its explicit fast-bypass branch, never the normal backstop-gated path.
- **`PASS-EXCLUDED-<diff_hash>-<epoch>` marker (automatic, not an env var):** written by `run-review-loop.sh` when the entire `base...HEAD` diff is excluded from review (lockfile/rules/manifest-only PRs) — **no** reviewer ran because there was nothing reviewable. Logged `pr-excluded-only-autopass`. Accepted only via the same fast-bypass gate branch (diff_hash == current **and** within max-age), never the dual-artifact path. Distinct from `PASS-FAST`, which means the Codex lead ran but the backstop was skipped. Unblocks `gh pr create` for excluded-only branches (#226).
- `LITMUS_PR_BENCHMARK` — **planned follow-up, NOT yet wired** (deferred in ADR 0006; setting it currently has no effect). When built, it would be opt-in and strictly NON-GATING: `1` (= `agy,grok`) or a comma list to run those CLIs as benchmark observers, logging to `.claude/pr-review-benchmark.jsonl` to measure net-new true positives vs the Codex+Opus pair, never affecting the gate. See `references/pr-review-mode.md` → "Benchmark Mode" for the spec.
- `LITMUS_PR_BACKSTOP_MAX_AGE=3600` — freshness window (seconds) for the backstop verdict artifact; older artifacts are rejected (fail-closed).
- `LITMUS_PR_BACKSTOP_MAX_DIFF` — max diff size (bytes) fed to the backstop prompt; an oversize diff fails closed (split the PR) rather than silently truncating to a PASS.
- `LITMUS_PR_BACKSTOP_TIMEOUT=540` — wall-clock budget (seconds) for the WHOLE `--run-backstop` dispatch sequence: every `claude -p` attempt PLUS every backoff sleep. A wrapper is **mandatory**, not best-effort: `timeout` → `gtimeout` → a perl `fork`+`alarm` stand-in (macOS ships neither GNU binary), and if none of the three is on PATH the dispatch is **refused** rather than run unbounded. The wrapper escalates TERM → 5s grace → KILL (`-k`, and the equivalent in the perl arm), because a dispatch that ignores SIGTERM would otherwise outlive the budget and run until the caller's own `timeout` kills the whole call with no verdict; a force-kill surfaces as `137` on the coreutils arm and as `124` on the perl arm — both terminal, so the gate behaves identically and only the diagnostic number is platform-dependent. The perl arm additionally runs with `PERL5OPT`/`PERL5LIB`/`PERLLIB` stripped: they are repo-injectable and would otherwise load attacker code that could forge a clean dispatch envelope (#325 / ADR 0016). After the dispatch returns — on the normal path as well as the timeout one — the wrapper's process GROUP is reaped (TERM, 2s grace, KILL), because a descendant that outlives `claude` still holds the captured stdout and can keep writing to an inode the unlink cannot reclaim; a healthy dispatch leaves nothing alive, so the probe sends no signals and costs no time. A timeout is fail-closed (no artifact, gate stays blocked) and is **never retried** — re-running the same review on the same diff cannot succeed with less budget than the attempt that just ran out. **It used to bound one attempt**, so the sequence could reach `(LITMUS_PR_BACKSTOP_RETRIES + 1) × TIMEOUT` plus backoff — which overruns the caller's Bash `timeout` at *any* setting, since the multiplier does not shrink as the budget grows (#823). The default is 540, matching `LITMUS_TIMEOUT` — a budget, not a harness limit (see "There is no fixed 10-minute wall" in `long-reviews.md`). It is deliberately **not** clamped from above: raise it if a deep pass needs more, and raise the call's `timeout` to cover it plus the startup/diff/context phases that run before the dispatch. A malformed value (non-digits, `0`, or absurdly long) degrades to the default rather than aborting; it feeds `$(( ))` arithmetic and arrives from repo-injectable env, so it is validated digits-only first (#325 / ADR 0016).
- `LITMUS_CODEX_RETRIES=3` — maximum retry attempts before falling back to builtin. Default: `3` (backoff 30, 60, 120 seconds ≈ 3.5 min, which clears OpenAI's per-minute window). **All of these ladders are upper bounds:** the whole sequence — attempts plus sleeps — is capped at the duration its caller passes, so more retries buy more *chances*, not more wall-clock (see `long-reviews.md`). That cap is `LITMUS_TIMEOUT` on the litmus path (`run-review-loop.sh` passes it explicitly); blueprint-review calls `execute_review` without a duration and so rides its **1200s default** instead. **The most important review paths raise this to 5:** blueprint-review and litmus PR mode both export `LITMUS_CODEX_RETRIES=5` (backoff 30, 60, 120, 240, 480 — nominally ≈ 15.5 min, in practice truncated to the caller's duration: `LITMUS_TIMEOUT` for litmus PR mode, `execute_review`'s 1200s default for blueprint-review; rate-limited attempts fail fast so the budget still goes almost entirely to sleeping and outwaits the per-5min window) because those reviews are the gate of record and have no second provider. Raise for longer patience; lower for faster bail (e.g., `export LITMUS_CODEX_RETRIES=2`). Retries fire on genuine network / rate-limit / 5xx transients (the original EAGAIN failure mode is now bypassed via `--prompt-file` — see Review Protocol in `background.md`); a timeout is never retried.
- `LITMUS_CODEX_RETRY_DELAY=30` — base retry delay in seconds; each retry doubles it (exponential backoff). Default: `30`. At the default 3 retries the sequence is 30, 60, 120 seconds; on the 5-retry paths (blueprint / PR mode) it extends to 30, 60, 120, 240, 480. From retry 2 onward (t≥90s) the sequence clears OpenAI's per-minute window; by retry 4 (t≥450s, 5-retry paths) it clears the per-5min window. Lower for faster feedback in low-latency environments (e.g., `export LITMUS_CODEX_RETRY_DELAY=5`).
- `LITMUS_CODEX_EFFORT` — reasoning effort for the codex review (`minimal|low|medium|high|xhigh`). **Unset by default**, meaning the codex CLI's own configured effort applies; this skill deliberately does not restate what that default is, because a hardcoded claim about it drifts silently (#331 — check `~/.codex/config.toml` if you need to know). Set it to pin a tier for a run (e.g., `export LITMUS_CODEX_EFFORT=xhigh`); it then applies to **every** attempt, retries included. **PR mode and blueprint-review `unset` it** (`run-review-loop.sh`, `run-design-review-loop.sh`), so those paths follow the CLI config exactly as the pre-commit path does. That is an `unset`, not a deleted line, and the distinction is the whole point: an ambient value is repo-injectable via a committed `settings.json` `env` block (#325 / ADR 0016), so simply not setting it would let a reviewed fork export `minimal` and weaken the reviewer that gates it. Unsetting neutralizes the injection and leaves the tier to `~/.codex/config.toml`, which is operator-owned and outside the repo. **These two paths used to pin `xhigh`** on the argument that a gate of record should not inherit config drift; the pin then became the drifting end itself once the operator config moved off xhigh, and a 671-weighted-line PR diff burned the whole `LITMUS_TIMEOUT` budget twice at a tier nobody runs (#864). Pin a tier again by editing that line; the variable remains a normal override everywhere else (commit mode, ad-hoc runs). Replaces the retired `LITMUS_CODEX_HIGH_FROM` effort ladder, which downgraded reasoning on later retries — retries fire on rate-limits/5xx/timeouts, which less reasoning does not fix, so the ladder only weakened the attempt that finally succeeded.

## Enhanced Review Features

### Short-Circuit Gate (Commit Mode Only)

Small, low-risk commits can skip the Codex CLI review when ALL conditions hold:

- Weighted diff lines < `LITMUS_SHORTCIRCUIT_MAX_LINES` (default **10**)
- SAST findings = 0 (gitleaks, semgrep, shellcheck, trufflehog all clean)
- Markdown findings = 0
- No changed files match the sensitive-path pattern (workflows, secrets, crypto material, lockfiles, env files, IaC)

When all conditions pass, litmus emits `⚡ Short-circuit PASS`, logs the event to the review metrics + `.claude/bypass-log.jsonl` (as a distinct `short-circuit-pass` event, NOT a bypass), writes the commit marker, and exits 0 without dispatching Codex.

**Fail-closed:** Any condition failing falls through to normal review.

**Sensitive-path pattern** (hardcoded baseline, extensible):
- `.github/`, `.env*`, `Dockerfile*`, `docker-compose*`
- `*.key`, `*.pem`, `*.p12`
- Lockfiles: `package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `Cargo.lock`, `go.sum`, `uv.lock`, `Pipfile.lock`, `Gemfile.lock`, `composer.lock`
- `*.tf`, `migrations/`, `secrets/`

**Environment variables:**
- `LITMUS_SHORTCIRCUIT_DISABLED=1` — disable short-circuit entirely, always run Codex
- `LITMUS_SHORTCIRCUIT_MAX_LINES=10` — weighted-lines threshold (override for tighter/looser gate)
- `LITMUS_SHORTCIRCUIT_EXTRA_SENSITIVE=<regex>` — append project-specific sensitive paths (e.g., `auth/|db/|billing/`)

**When to tighten:** If you see false short-circuits on important small changes, lower the threshold to 5 or add paths to the sensitive pattern. **When to disable:** Compliance environments where every commit must have LLM review regardless of size.

### SAST Integration (Deterministic)

The review loop automatically runs available static analysis tools before the LLM review:

| Tool | What it catches | Install |
|------|----------------|---------|
| **Semgrep** | Security vulnerabilities, code patterns | `pip install semgrep` |
| **ShellCheck** | Shell script bugs, quoting issues | `brew install shellcheck` |
| **TruffleHog** | Leaked secrets and credentials | `brew install trufflehog` |

SAST findings are deterministic (not LLM-generated) and merge with LLM findings in the final output. Missing tools are skipped gracefully.

**Environment variables:**
- `LITMUS_SKIP_SAST=1` — skip all SAST scanning
- `LITMUS_SAST_TIMEOUT=30` — per-tool timeout in seconds (default: 30)
- `LITMUS_SHELLCHECK_ENABLE=check-extra-masked-returns,check-set-e-suppressed,quote-safe-variables,require-double-brackets` — ShellCheck optional checks to enable (default: curated list targeting audit gaps). Set to `all` to enable everything, or narrow to specific checks

### Smart Context (Cross-File)

The review loop automatically collects cross-file context:
- Extracts function names from changed hunks
- Finds callers of changed functions across the repo
- Traces importers of changed files
- Injects this context into the review prompt

This enables the LLM to catch broken contracts, renamed parameters, and cross-file bugs.

**Environment variables:**
- `LITMUS_SKIP_CONTEXT=1` — skip smart context collection
- `LITMUS_MAX_CONTEXT_LINES=50` — max context lines per function (validated numeric)
- `LITMUS_MAX_FUNCTIONS=10` — max functions to trace (validated numeric)
- `LITMUS_MAX_CONTEXT_DIFF_BYTES=262144` — skip enrichment (extraction + caller/importer grep) when the diff exceeds this many bytes (default: 256 KiB). Guards against the regex extractor stalling on huge single-file data diffs (minified JSON, NDJSON, lockfiles)
- `LITMUS_MAX_CONTEXT_LINE_BYTES=4000` — skip enrichment when any diff line is longer than this (default: 4000; long minified/data lines trigger pathological regex backtracking)
- `LITMUS_CONTEXT_TIMEOUT=15` — per-operation timeout (s) for extraction and caller/importer grep; fails open to empty context (default: 15)

### Docs Consistency

The review loop checks for doc/code mismatches:
- Finds README/docs files that reference changed code
- Injects relevant doc snippets into the review prompt
- LLM flags stale docs, wrong examples, missing documentation
- PR deep review includes a dedicated docs-consistency agent (6th agent)

**Environment variables:**
- `LITMUS_DOCS_CONTEXT=1` — enable docs context collection (default: off)
- `LITMUS_MAX_DOC_SNIPPETS=5` — max doc file snippets to include (validated numeric)
- `LITMUS_MAX_ENRICHMENT_LINES=100` — max lines of smart-context and docs-context injected into prompt (validated numeric)

### Metrics Persistence

Every litmus review automatically logs its outcome to `busdriver/review-metrics.jsonl` in the git common directory (`.git/` in the main checkout). All worktrees share it, so records outlive a removed worktree. Records from before this change stay in `.claude/review-metrics.jsonl`:

- Status (PASS/FAIL), issue count, severity breakdown (`high`/`medium`/`low`)
- Iteration number, review CLI used, review mode (commit/pr)
- Commit SHA, branch name, diff size

**Report dashboard:** `bash scripts/litmus-metrics-report.sh`

```bash
# View recent reviews
bash scripts/litmus-metrics-report.sh --recent 10

# Full dashboard (pass rate, severity distribution, avg iterations)
bash scripts/litmus-metrics-report.sh

# Raw JSONL data
bash scripts/litmus-metrics-report.sh --raw
```

**Environment variables:**
- `LITMUS_METRICS_FILE=path` — override metrics file location (default: `busdriver/review-metrics.jsonl` in the git common directory, or `review-metrics.jsonl` in a customized `BUSDRIVER_STATE_DIR`)

### Markdown Validation

When `.md` files are staged, the review loop runs:
- **markdownlint** (if installed) — lint violations
- **URL validation** (opt-in) — broken links

**Environment variables:**
- `LITMUS_SKIP_MARKDOWN=1` — skip markdown checks
- `LITMUS_CHECK_URLS=1` — enable URL validation (disabled by default — slow)
