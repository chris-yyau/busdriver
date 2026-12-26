# UltraOracle over ego-browser (#1610)

Replaces the transport of `docs/specs/2026-11-01-ultraoracle-chrome-transport-design.md` ("the 2026-11-01 spec"). ADR 0069 will supersede ADR 0061. Issue #1610.

Amended after approval on 2026-12-26 with the final review's own small corrections: F4 and the `--session` alternative, the `handed` reason, `REF <id>`, the J-facts rule, and the recovery line. The ADR became 0069 because another branch holds 0068; where the shipped code differs from this text, ADR 0069 "Deviations from the spec" says so.

## Goal

The consult's bash core drives ChatGPT itself, one short `ego-browser` call per step, in the operator's ego lite browser. This replaces the guarded `claude -p --chrome` child. No model takes part in the transport. There is no Chrome fallback.

**Unchanged for every caller:** `ultra_oracle_consult`'s flags, status tokens and return codes; `--out` and its `.rc`, `.err`, `.hint` and `.dispatch.err` siblings, with `.rc` written last; the user-config keys; the skip file; the 120 s cap floor; the single deadline anchored at consult start; and the `cap + 90 s` caller bound. A finished consult is still archived, and nothing is ever sent twice.

## Evidence

| # | Measured |
|---|---|
| F1 | 18 of 18 background consults from 2026-12-19 to 2026-12-25 ended `submit-uncertain` (J-send `SENT`, J-id `NOID`), as did two foreground ones. A search on 2026-12-26 of the account's conversations updated since 2026-12-18, archived and not, found none with a `uora-<16 hex>.txt` attachment. The sends were held, not lost. What held them is not known: #1452's notice is the likely cause but was not seen. |
| F2 | Five trial consults through ego-browser 0.6.5.39 on 2026-12-26 were all answered by `gpt-6.3-astra-wm` at `ultra` effort. Four were captured and archived by the script. The first was abandoned because the script stopped on an empty `[role=dialog]` after the send. Prompts included 155 KB and Traditional Chinese, and three runs overlapped. No notice appeared. |
| F3 | After a send, the path is `/c/local-chatgpt%3A<uuid>` for about 0.5 s, then `/c/<uuid>`. The composer can keep the sentence after a send that went through, but the attachment chip is gone. |
| F4 | In the CLI's default mode, a script does not run in the CLI's process. It runs in one Node helper of the ego lite app that **all** sessions share (four concurrent scripts reported one pid). TERM, INT and KILL to the CLI all leave the script running. Killing the helper would stop every other session's scripts. `--session` mode differs: see Alternatives rejected. |
| F5 | Finishing a script's task space from another script makes its next page call throw (seen after about 15 s), and the page is gone. A task space outlives its script. |
| F6 | The script sees neither the caller's environment nor its working directory, and files it writes get mode 0644. The CLI exits 1 on a throw, and prints page titles on its last output line. |
| F7 | The trusted resolver finds `ego-browser` (`resolve-cli.sh --print-trusted-cli`), and the CLI works under `env -i` with the child environment used today. |
| F8 | Signed out, `https://chatgpt.com/` redirects to `/auth/login`. |
| F9 | Of the composer's four file inputs, exactly one is labelled "Attach files" (its `aria-label`, else the text of its first associated label). All four are inside the composer's form, and each has a non-empty id. |
| F10 | `page.evaluate` throws `PageEvaluationTimeoutError` after 15.0 s (measured with a 100 s promise) and reports `mayHaveLateEffects`: the abandoned call keeps running in the page. |
| F11 | A script on stdin is an ES module: `await import("node:fs")` works and `require` does not. A write with an explicit mode 0600 gets 0600. A script can finish its own task space. `task.newPage()` returns a usable page; the first page can refuse `goto` when a New Tab extension is active (citrolabs/ego-lite issue 914). |
| F12 | A task space and its page labels persist between scripts. `useTaskSpace(name)` in a later CLI call reached the same ChatGPT page, 20 s later too. A call that evaluates in an open page takes about 0.1 s; creating a space and loading ChatGPT took 1.7 s. `useTaskSpace` throws when the space is gone. |
| F13 | A 1440000-byte string of CJK, non-BMP and line-separator text came back from `page.evaluate` whole: same UTF-8 size and SHA-256 as computed in the page. |
| F14 | An attachment does not outlive its tab: issue #1610's two consults two minutes apart both uploaded, were held, and the second still got J-home `READY`, which refuses any chip. Only the sentence persists. |
| F15 | `listTaskSpaces()` reports each space's `ownership`. A new space is `agent`; after `handOff()` it was `agentDelegatedToUser`, with its page still open. `useTaskSpace` on that space ended the script although the call was in a `try`: the CLI printed "This is a hard stop" and "do not retry", and nothing after it ran. The installed guide (v2.3.1) says `finish({keep: []})` closes the agent's pages and hands a space that still holds the user's pages to the user, which it lists as `user`. |

Not measured: a start with ego lite closed; the operator using the same browser during a consult; how long `setInputFiles` can take; and what the composer looks like while the #1452 notice is showing (E30 recorded only its title, buttons and path). The notice press is therefore best effort, and a failed send records facts that settle it next time.

## Design

**Why the core drives.** A script lives in a process shared by all sessions and outlives its CLI (F4). A consult-long script would need its own stop signal, its own deadline, an event log and a second script to close it. With one short call per step (F12), the core holds all state and waiting. After a cancel, at most one short call can still be running.

### Files

| Path | Change |
|---|---|
| `scripts/hooks/ultra-oracle-child/` | Renamed `scripts/hooks/ultra-oracle-page/`, still pinned by `.gate-integrity.lock`. `guard.sh`, `instructions.txt` and `signatures.json` are deleted. The `j-*.js` snippets stay, with the changes below. New: `step.js`. |
| `scripts/lib/ultra-oracle-chrome.sh` | Renamed `ultra-oracle-ego.sh`. Keeps staging, the run dir, the record, the core and the signal traps. Loses guard, settings and instruction rendering, the `claude` probe and the Downloads handling. Gains `_uora_call` and the step sequence. |
| `scripts/lib/ultra-oracle-verdict.sh` | The stream audit, replay, classifier and precedence go. Keeps hints, acceptance and publication. |
| `scripts/lib/ultra-oracle.sh` | The source line, the entry-point name, the lock body, the recovery line, the comments. |
| `.github/workflows/tests.yml` | The "Lint UltraOracle Chrome transport" step's file list. |
| Wording only | `scripts/lib/ultra-oracle-config.sh`, `scripts/ultra-oracle-run.sh`, `run-retrieval-loop.sh`, `run-design-review-loop.sh` with `tests/test-blueprint-oracle-status-line.sh`, `commands/ultra-council.md`, the ultraoracle, brainstorming, council and blueprint-review skills, `docs/degraded-modes.md`. |
| ADRs | ADR 0069; a superseded note on ADR 0061 and on the 2026-11-01 spec. |

### One call

`_uora_call <op>` renders `<rd>/c/call.js` and runs `ego-browser nodejs < call.js` under `env -i` with today's child environment (`HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG` and the resolver's `PATH`), in its own process group, in the background, and waits for it. The limit is the least of 45 s, the time left in its step and the time left to the cutoff. `close` is exempt from the cutoff and has its own 10 s, cut only by the teardown's budget.

**Waiting.** Every wait in the core is a background `sleep` that it `wait`s on, so a signal interrupts it at once (bash 3.2 defers a trap until a foreground command returns), and it is cut to the time left before the cutoff. That includes the wait for the lock: the lock function runs in the core's own shell, returns its handle in `_UORA_LOCK_HANDLE` instead of on stdout, and sets it just before its `ln` (clearing it if the `ln` fails), so a signal between the two cannot strand the lock. The unlock checks the nonce, so an early handle is harmless. Only the teardown runs past the cutoff.

`step.js` defines `uoraStep(cfg, env)` and imports nothing. The rendered call is `const cfg = {…}` (built by jq: op, call number, tag, run dir, page label, and the snippet text with the real tag and conversation id in place of `__UORA_TAG__` and `__UORA_ID__`), the file's text, and `await uoraStep(cfg, {fs: await import("node:fs"), createTaskSpace, useTaskSpace, listTaskSpaces})`. The prompt text is never in it.

The call writes one result line to `<rd>/c/r.<n>` (0600, temp file then rename) as its last act. The core reads only that file. The CLI's output holds page titles and goes to `/dev/null`. A throw in any op, a page timeout (F10) included, is never caught and turned into a result. **No result file, or a line that is neither the op's own in the table nor a `STOPPED` or `HANDED` it may return, means the call is lost:** it may have taken effect.

**Per-call files** (`call.js`, `r.<n>`, `answer.<n>.json`) live in `<rd>/c/`, which the core creates and the cleanup removes. `step.js` never creates it, so a call that outlives the cleanup cannot leave a file. `record.json` is rewritten in `<rd>` after every call, so the sweep's age check still sees a live run.

**Operator control.** `eval`, `upload`, `get` and `close` first read this space's `ownership` from `listTaskSpaces()`. They go on only for `agent`; for any other listed value they return `HANDED` and touch nothing (F15), and a space that is not listed is a lost call. Outside the teardown, `HANDED` is never retried and ends the run as `error` / `handed`, except that from a `SENT` or lost J-send until an id is known it stays `submit-uncertain`. A `HANDED` J-send cannot be a send. The consult never takes a space back.

| Op | Does | Result line | Mutates |
|---|---|---|---|
| `ping` | nothing | `PONG` | no |
| `open` | finishes leftover agent-owned spaces named `uora <16 hex>` whose run dir is beside this one (failure ignored), creates `uora <tag>`, opens a new page, goes to `https://chatgpt.com/` (30 s limit), returns the page label. It checks the permit again before each finish and before the create | `PAGE <label>`, the label matching `^p[0-9]+$` | yes |
| `eval` | evaluates one snippet in that page | the snippet's own; for J-facts one JSON object, checked with jq | J-send, J-press, J-archive only |
| `upload` | evaluates J-input, which in one check requires ChatGPT's origin, the path `/` (`ERR signed-out` under `/auth`), the Pro button, J-home's composer rules and exactly one file input labelled "Attach files" inside that composer's form, with an id that is unique in the document and matches `^[A-Za-z0-9_:-]+$`, and returns `REF <id>`; then the permit is checked again and at once `setInputFiles('[id="…"]', [staged])`. No such input or several: `NOREF`. Any other failed check: J-home's `ERR` | `UPLOADED`, `NOREF` or `ERR <code>` | yes |
| `get` | evaluates J-get, writes the answer to `<rd>/c/answer.<n>.json` (0600, temp file then rename) before its result file | `SAVED <bytes> <sha256>` or `ERR <code> [<http>]` | no |
| `close` | reads the list first. Space not listed: `ABSENT`. `ownership` `user`: `CLOSED`, because a finish already closed the consult's page and the operator's own tab stays. `agent`: `finish({keep: []})`, then `CLOSED`. Anything else: `HANDED`, which does not confirm the close | `CLOSED`, `ABSENT` or `HANDED` | no |

**Permit.** The core creates `<rd>/permit` before the first call. A mutating call checks that it exists immediately before it acts, and returns `STOPPED` otherwise, which every mutating op can therefore return. The check is positive, so a cancelled consult, a cleaned run dir and an unreadable one all stop a call that starts late.

### Sequence

The core checks the cutoff (deadline minus 60 s, as today) before every call. Reaching it gives `timeout` / 124, whatever the step, unless an answer was already accepted (then the consult stays `ok`) or rejected (then that reason stands). Each step's result is appended to the step list in `record.json`, repeated results as a count.

1. **Before dispatch**, as today: arguments, skip file, platform, jq, staging, record. The trusted resolver must find `ego-browser` and `--version` (15 s limit) must report at least 0.6.5; otherwise `skipped:unavailable` / `browser-unavailable`.
2. **Lock**, under the new key `ego-lite`, held for the whole consult because ChatGPT shares one home draft across tabs. A session on an older version uses Chrome and the old key; an overlap during the upgrade is two independent consults.
3. **Browser.** If `pgrep -x "ego lite"` finds nothing, `open -g -a "ego lite"`. Then `ping` (10 s limit each, 1 s apart) until it answers. The start and the pings share 45 s; a failed or hung `open` ends the step at once. Otherwise `skipped:unavailable` / `browser-unavailable`.
4. **`open`.** Lost or failed: `error` / `child-died`.
5. **J-home** must return `READY`. `ERR signed-out` gives `skipped:unavailable` / `signed-out`; `pro` (published as `pro-unavailable`), `draft`, `not-home`, `origin` and `schema` give `error` as today; anything else `child-died`.
6. **`upload`.** Phase `submitting` is recorded before it. An `ERR` from its check gives step 5's status and reason, since nothing was uploaded. `NOREF` or any other failure: `error` / `upload`, with today's sentence about the English UI for `NOREF`. The page check inside this call replaces today's separate J-recheck.
7. **J-attached** every second for up to 60 s, until `ATTACHED`; `ERR`, a lost call or the end of the 60 s: `error` / `upload`. A failed upload shows as `PENDING` for ever, and E29 measured success within 5 s.
8. **J-send.** `ERR …`: `error` / `send`. `STOPPED` cannot be a send. **From a J-send that returned `SENT` or was lost until an id is known, every failure is `submit-uncertain`**, except `send-held` below and the cutoff. A `timeout` or a cancel in that stretch also carries the sentence about checking ChatGPT for an unarchived consult chat before retrying. A lost J-send still goes on to step 9, because the send may have worked.
9. **J-id** every second for up to 60 s, until `UORA_ID <id>`. The first `NOTICE` is answered with one **J-press** call; the core sets its "pressed" flag before making it, so there is never a second. A press extends the wait to at least 10 s after it. An `ERR` ends the step as `submit-uncertain`; lost J-id calls are tolerated. When the time is up: `error` / `send-held` if J-send returned `SENT`, no J-press was lost, and the final J-id call itself returned `HELD` or `NOTICE`; otherwise `submit-uncertain`.
10. **J-poll**, first after 15 s and then every 15 s, until `DONE`. `ERR timeout` is treated as `PENDING`, because a slow fetch while the answer is generating is not a failure (live r1). `PENDING` resets the error count. `ERR rate` (then wait 60 s), `server`, `network` and lost calls count; ten in a row end the run with the last of them (`child-died` if lost). Any other `ERR` ends it at once, with the reason as today and the HTTP code passed on to the hint.
11. **`get`**, at most three times, for `rate`, `server`, `timeout`, `network` and lost calls, 15 s apart (60 s after `rate`). If the last one fails with `ERR timeout`, the reason is `fetch-timeout`, as today. Only the file of the attempt that returned `SAVED` is accepted.
12. **Acceptance**, below. Then **J-archive** if the time allows; its failure is the `archive` notice on an `ok` consult.
13. **Teardown**, below, on every path from step 2 on.

**Teardown.** One order for every exit, normal, failed or cancelled. INT, TERM and HUP are ignored from its start, because a second one would skip the unlock under bash 3.2; it is bounded at 60 s, as divided below.

1. Remove the permit. A call that starts late now does nothing.
2. On a cancel, end the CLI's process group with KILL, because a child started while TERM is ignored ignores it too. A teardown call that reaches its limit is ended the same way. **Never signal ego lite or its Node helper.**
3. `close`, at most twice, if `open` was called. `CLOSED` and `ABSENT` confirm it; `HANDED` does not and ends the tries.
4. Only if an `upload`, J-send or J-press was lost and the close is not confirmed: wait up to 20 s for the result file of **every** such call, then, unless the close said `HANDED`, `close` twice more. Only those three calls touch the shared composer. The result file is written last, so a valid result line means that call is over.
5. Publish. A cancel instead prints its hint to stderr in blocking mode, and writes `.err` (`cancelled`) and `.hint` in background mode. An unconfirmed close adds the `tab-cleanup` notice, worded for ego lite.
6. Clean the run dir down to `record.json`.
7. Release the lock. **The one exception:** a call from step 4 still has no valid result and the close is still not confirmed. Then keep the lock and print the recovery line.

Steps 2 to 4 share a 50 s budget, and every close and wait in them is cut to what is left of it. Steps 5 to 7 are local and always run. The core never writes `.rc`: the background publisher writes it after the core has exited, as today, so it stays last and has one writer (1 for a cancel). A signal that also kills the publisher leaves no `.rc`, as today, and the caller's own bound covers it.

**Recovery line.** The lock body gains the core's own pid (the value it already writes to `core.pid`, passed in as an argument, because `$$` and `$PPID` are both wrong inside the lock function under bash 3.2) and the run tag. The line says: check that this pid is gone, delete that run's `permit`, close any `uora <tag>` space in ego lite, then remove the lock if it still names this pid and tag. The lock's age proves nothing.

### Snippets

F10 bounds every snippet: it must return within 12 s, and the core does the waiting.

- **J-home** keeps its 10 s wait. New: `ERR signed-out` when the path is under `/auth` (F8).
- **J-attached** makes one check per call.
- **J-send** is unchanged, except that a throw out of the click itself is `SENT`: a send may have happened, so J-id looks.
- **J-id** makes one check per call and never presses. `/c/<uuid>` gives `UORA_ID <id>`. On `/`: `NOTICE` if the notice is showing and may be pressed; else `HELD` if the consult's chip is still in the form; else `NOID`. Any other path, such as F3's interim one, is `NOID`.
- **J-press** (new) checks everything again and presses "Got it" in the same synchronous block, then returns `PRESSED`; otherwise `NOPRESS`.
- **The notice may be pressed** only if: exactly one visible dialog has text; that text contains "Pro consumes usage faster"; exactly one of its buttons reads "Got it" (the real one also has "Adjust effort"); and J-send's composer rules hold: one editor, one plain paragraph with exactly the consult's sentence, at least one chip, every chip the consult's, no progress bar. J-id and J-press share this block, and a test keeps the copies identical.
- **J-input** (new): the check and the input id for `upload`, above.
- **J-poll** makes one check per call.
- **J-facts** (new): the held-send facts below, as one JSON line.
- **J-get** returns `SAVED <bytes> <sha256>`, a newline and the JSON, instead of starting a download. `get` writes only what follows the newline, unchanged, and passes the header on as its result.
- **J-poll, J-get and J-archive** have a 12 s budget (was 38 s) in which the session request may take 3 s and later requests share the rest (was 10 s each). They take the id from J-id, checked against `^[0-9a-f-]{36}$`, in place of `__UORA_ID__`. They return `ERR binding` if the tab shows another conversation.

**Why the press is acceptable now.** The 2026-11-01 spec rejected it because the notice was thought to appear once per browser. F1 shows consults failing for a week. The operator approved pressing this one notice.

**Facts for a held send.** On `send-held` and `submit-uncertain` after step 9, one J-facts call, made only if time remains and never changing the decided status, records the number of visible dialogs with text, the chip count, whether the sentence is present, and the first dialog's `h1`, `h2` or `aria-label`, cut to 80 characters from `[A-Za-z0-9 ,.'?!-]`. They go to `record.json` only. The hint names that file and does not quote the title, because hints reach the arbiter's prompt.

### Reasons

New: `browser-unavailable`, `signed-out`, `send-held`, `handed`, `jq-missing`. Their hints: "ego lite is missing, older than 0.6.5, or did not answer; open it and re-run the consult." "Sign in to ChatGPT in ego lite and select Pro." "You took control of the consult's ego lite space; close it and re-run the consult." "UltraOracle needs /usr/bin/jq, which macOS 15 or later ships." (`jq-missing` is `skipped:unavailable`, as a missing jq is today.) A cancel's `.err` word is `cancelled`; its hint says the consult was stopped, plus the sentence about checking ChatGPT if J-send was dispatched and no id is known. The `send-held` hint says ChatGPT appears not to have taken the send, and still says to check ChatGPT for an unarchived consult chat before retrying. Gone: `claude-unavailable`, `extension-not-connected`, `tab-group`, `guard-denied`, `audit`, `download-missing`. A failure after an id is known names the unarchived chat, as today. The kept hints lose their mentions of Chrome.

### Acceptance

As in the 2026-11-01 spec §6, minus the search for the download: the answer file must be a regular file with the size and hash from J-get's header (`hash-mismatch` otherwise); then the exact key set, the tag, the conversation id from J-id, the Pro rule, the attachment name, the citation-markup cut and the verdict floor.

### Trust

`step.js` and the snippets are fixed and pinned, and a binary the trusted resolver accepts runs them under `env -i`. The shell library that renders the call is not pinned, as today's renderer is not. Page content can influence only closed-set result words, the answer text (which was always untrusted advice) and the dialog title. Without a model in the loop, page text has nothing to steer, which is what the guard existed to prevent. Accepted: a call runs with the operator's rights inside their browser, so `step.js` is as sensitive as a hook, hence the pin.

## Tests

- **Vitest, snippets:** the existing suite, updated. New: J-id's four results; J-press presses once on E30's exact dialog ("Adjust effort" and "Got it") and presses nothing for other text, two dialogs, two "Got it" buttons, no chip, a foreign chip, a progress bar, a second editor, a changed sentence or another path; an empty dialog is ignored; the id pin; J-input's checks, with an input outside the form refused; J-facts' title filter and 80-character cut; the shared blocks are identical; every request ends within 12 s of fake time; a duplicate or odd input id is `NOREF`.
- **Vitest, `step.js`** with a fake `env`: each op; every mutating op does nothing without a permit or with the run dir gone; a permit removed between `open`'s listing and its first finish; `close` for each ownership (`agent`, `user`, `agentDelegatedToUser`, not listed); every page op returns `HANDED` without calling `useTaskSpace` when the operator has control; an evaluate that throws writes no result; a `get` and a `close` that write after the cleanup leave nothing; the result file is written last, 0600; answer bytes unchanged for CJK and non-BMP text; other task spaces untouched.
- **Shell, one new `ego-flow` suite** with a fake `ego-browser` that rejects any argv but `nodejs` and `--version`, reads the op from the call and answers from a script. It covers: every outcome of every step; every rendered call holds the real tag and no `__UORA_` placeholder; publication order; TERM during the 60 s rate wait and a rate error just before the cutoff; the cutoff at each waiting step giving 124; at most one press; ten errors in a row and the reset; a cancel in both modes. It also covers a lost upload and a lost send with a close that works, and with one that fails (lock kept, recovery line printed, recorded pid equal to `core.pid`), and one where the operator has control (lock kept, `tab-cleanup` notice); a lost J-send followed by a lost J-press, with only one of the two results arriving (lock kept); `HANDED` at J-poll, which ends the run with no second call but the close; a TERM during the lock's `ln`; `.rc` written once, after the unlock, on a cancel of the core; a result that arrives during the teardown, and a second TERM in it (lock released, only `record.json` left); J-attached `PENDING` for ever; a rejected answer at the cutoff, which stays `error`; loading the library under `set -euo pipefail`; a lost `open` with no space and a lost J-archive with a failing close (lock released); a fake whose work outlives the CLI, as in F4, and finds no permit; the closed-browser start; no signal to anything but the CLI's group.
- **Isolation:** `uora_shims` installs the fake `ego-browser` and shims for `open` and `pgrep` in the same commit that switches the core, and the shared setup aborts if the resolved `ego-browser` is not the one in the suite's temp dir. Otherwise a suite could start a real consult.
- **Existing suites:** kept with edits: `lock`, `config`, `advisory`, `staging`, `note`, `background-nonblocking`, `lifecycle`, `sweep`, `test-ultra-oracle.sh`, `test-brainstorming-oracle-wrapper-root.sh`, `test-blueprint-arbiter-prompt-checkpoint.sh`. Deleted: `verdict` (it tests only the classifier; acceptance and publication move to `ego-flow`), `guard`, `guard-record`, `child-render`, `fake`, `launch`, `chrome-flow`, `chrome-phases`, `chrome-timing`, `tests/lib/fake-claude-chrome.sh`, and the stream, decision and signature fixtures. Rows in `shell-test-durations.tsv` and overrides in `run-shell-tests.sh` follow.
- The sweep suite's path list is widened, `docs/degraded-modes.md` first: no shipped file outside `docs/adr`, `docs/specs`, `docs/plans` and `CHANGELOG.md` describes UltraOracle as using Chrome or the extension.

**Live checklist before merge:** consults through `ultra_oracle_consult` itself: a blocking one; a background one; one cancelled before its send, after which ChatGPT must hold no such chat; one cancelled during the upload, after which a new ChatGPT home page must show no attachment (if it does, this is not merged until the teardown removes it); and one while a second ChatGPT home page is open in ego lite. Check once that the files a call writes are 0600. The closed-browser start is tested only when the operator has ego lite closed; otherwise the PR says it was not tested.

## Rollout

Breaking (`feat!`): UltraOracle now needs ego lite, signed in to ChatGPT with Pro selected and an English UI. A missing or old ego lite, one that does not answer, or a signed-out session gives `skipped:unavailable` with a hint, which every caller handles. Pro not selected or another UI language gives `error` with a hint, as today. It stays macOS only. Rollback is a revert.

Commits: this spec; the snippets, `step.js` and their tests; the core, the shell tests and the deletions; docs and ADR 0069.

Closes #1610 and #1192, #1202, #1311, #1312 (their code is deleted). #1304 is closed if the remaining suites finish inside the limit. #1198, #1203, #1207 and #1348 are updated with what remains.

## Alternatives rejected

- **Fix the Chrome path only.** The notice press could be added there, but F1's cause is unproven, and the guard, audit and extension would stay.
- **Keep Chrome as a fallback.** Two transports to maintain, and a fallback after an unclear send could send twice.
- **One script for the whole consult.** The first two review rounds of this spec designed it. Most of their findings came from stopping it (F4) and from telling its state from outside.
- **Look up the conversation after `NOID`.** Add it if `submit-uncertain` still occurs.
- **`--session` mode, where killing the CLI does stop the script** (raised by the final review, measured 2026-12-26). A page evaluation already handed to the page still took effect after the kill, so the permit, Teardown step 4, the kept lock and `submit-uncertain` would all stay. It would bound a lost script's life, at the price of a per-consult runtime to end. Left to a follow-up issue.
- **Fixing #1198's polling fully.** An earlier attempt did not converge. A fixed 15 s interval is about a quarter of today's rate.

<!-- design-review-coverage: FULL 3/3  -->

<!-- design-reviewed: PASS -->
