# Non-Pipeline Tasks Catalog

> **Read this file** when the user's request doesn't match a Pipeline phase or Domain Supplement in `SKILL.md`. This catalog lists busdriver-owned tasks that enter at a specific point or run independently.
>
> **Skill auto-discovery:** Skills not listed here are still discoverable via the system-prompt skill registry — Claude sees every installed skill's name + description automatically. This catalog only adds value where (a) trigger keyword → skill mapping is non-obvious, or (b) curated multi-skill groupings beat picking single skills.
>
> **Scope (ADR 0048):** busdriver carries pipeline mechanics only — gates, cross-session state, external review/dispatch orchestration, and the workflow-discipline skills the phases invoke. Reference material (language patterns, framework guides) is left to the model. Third-party toolbox skills (web search, scraping, browser automation, docs lookup) are **personal skills**: installed per machine (e.g. `npx skills add <repo>`) and surfaced to Claude through `~/.claude/skills`. Rows marked *(personal)* route to such a skill **if installed**; if absent, use the model's built-in tools (WebSearch/WebFetch, MCPs).

## Routes

Use Skill tool unless marked "agent" (Agent tool) or "command" (`/name`). For every design row, read `DESIGN.md` (or a legacy `.impeccable.md`) first if present; its palette and type win over every design skill. For visual work, if the named plugin is absent, use `impeccable:impeccable`, then `document-skills:frontend-design`; Design Setup needs Impeccable. Some versions register `taste-skill:taste-skill` as `taste-skill:design-taste-frontend`.

| Task | Trigger keywords | Route(s) |
|------|-----------------|----------|
| **Authentication** | login, signup, OAuth | `security-review` |
| **Landing page** | landing page | `landing-page-design` *(personal; if absent, settle these in discovery)* first, for strategy, structure and copy (Part A only). Then `taste-skill:taste-skill` (separately installed plugin) for all visuals |
| **Other public pages** | marketing site, portfolio, product page | `taste-skill:taste-skill` for visuals |
| **UI/UX Design** | design, UI review, make it look better, styling, dashboard, app UI | Everything that is not a public page (app UI, dashboards, emails): `impeccable:impeccable` (separately installed plugin). |
| **Design Setup** | impeccable, design context, brand setup | `impeccable:impeccable` — `init` writes `PRODUCT.md`, `document` writes `DESIGN.md` |
| **Design Refinement** | polish, critique, audit UI, animate, make bolder/quieter | On a public page, use the visual route in its row above for everything except `audit`, `harden`, `optimize` and `extract`. Those four, and all other surfaces, use `impeccable:impeccable` with one of these verbs: `polish`, `critique`, `audit`, `harden`, `distill`, `clarify`, `colorize`, `bolder`, `quieter`, `delight`, `animate`, `overdrive`, `extract`, `typeset`, `layout`, `adapt`, `optimize`, `onboard`. If Impeccable is absent, do `audit`, `harden`, `optimize` and `extract` by hand |
| **Image assets** | generate an image, make a logo, hero image, icon, texture, sprite, mockup, reference board, edit this image | `busdriver:imagegen` (router → codex / agy / grok image tools). Video is unavailable — see the skill's Video section |
| **Skill Creation** | create/edit skill | `busdriver:writing-skills` |
| **Verification** | verify, build+lint+test | `/verify` command |
| **Repo pipeline setup** | test setup, scaffold tests, CI pipeline, Codecov, pinact, generate/refresh CLAUDE.md, code intelligence, codegraph, code graph, structural search | `helmet` *(personal)* — Phase A tests / B CI / C CLAUDE.md / D CodeGraph |
| **Deep Research** | research X thoroughly, cited reports | `deep-research` *(personal)* — multi-source synthesis over `tavily-cli` + Exa MCP + `firecrawl` |
| **Web Search / Extract / Crawl / Scrape** | news, current events, page extract, site crawl, scrape page, JS-rendered pages, watch for changes | `tavily-cli` *(personal)*, `firecrawl` *(personal)*; otherwise WebSearch/WebFetch |
| **Library / API Docs** | up-to-date library docs, framework API reference, package usage | `context7-cli` *(personal)* (ctx7 CLI); otherwise Context7 MCP / WebFetch |
| **Neural Search** | code/papers, company intel, people lookup, technical content | Exa MCP (`mcp__claude_ai_Exa__web_search_exa`, `mcp__claude_ai_Exa__web_fetch_exa`) |
| **Browser Automation** | open a website, fill a form, click, screenshot, QA a web app | `agent-browser` *(personal)*, Chrome MCP, Playwright MCP |
| **Skill Auditing** | audit skills, check compliance | `skill-comply` |
| **Multi-Service** | monorepo, microservices | `busdriver:dispatching-parallel-agents` |
| **Codex Adversarial** | adversarial review, challenge design | `/codex:adversarial-review` (official plugin) |
| **Codex Rescue** | delegate task to Codex | `/codex:rescue` (official plugin) |
| **Codex Goal Loop** | iterative Codex handover with declarative pass/fail verifiers (tests/lint/typecheck), result returns to CC. Foreground only — for fire-and-forget use TUI `codex` + `/goal` | `busdriver:codex-goal-handover` (verifier-led) |
| **External CLI** | send to codex/agy | `dispatch-cli` |
| **Council** | perspectives, group wisdom, tradeoffs, ambiguous decision, structured deliberation | `council` (5-voice: Architect + Skeptic + Pragmatist + Critic + Researcher) |
| **Scheduled Agents** | cron job, run on schedule | `CronCreate`/`CronList`/`CronDelete` |
| **Notes** | check notes health, refine | `/refine-notes` |
| **Draft Prose** | write a post, draft an essay, write the copy, rewrite this section, help me word this, write a README intro | `busdriver:writing-prose` (drafts via the write-blocked `agy-prose` dispatch lane, then runs `humanizer` *(personal)* over the draft). For de-slopping text you ALREADY have, use `humanizer` directly instead |
| **Humanize Writing** | remove AI tone, sounds AI-written, de-slop text, make it sound human | `humanizer` *(personal)* — detect+fix AI-writing tells |
| **Dual Review** | adversarial review, two reviewers | `/santa-loop` |
| **PR Grind** | grind PR, fix CI, address PR comments, PR feedback loop | `pr-grind` |
| **GateGuard** | force fact-gathering before edits/writes | `gateguard` + `scripts/hooks/gateguard-fact-force.js` (opt-in) |
| **Agent Self-Evaluation** | score agent output against a rubric, self-evaluate quality | `agent-self-evaluation` |
| **Continuous Learning** | extract patterns, session learning | `continuous-learning-v2` (instinct-based) |
| **Plan Stress-Test** | grill the plan, hostile interview | `grill-me` |
| **Cost Tracking** | local usage/cost tracking, spend log | `/cost-report` |

## Cross-Cutting Utilities

Available in any pipeline phase:

| Category | Route(s) |
|----------|----------|
| **Context/Session** | `/save-session`, `/resume-session`, `/sessions`, `strategic-compact` |
| **Web Research** | `tavily-cli` / `firecrawl` / `deep-research` *(personal)*, Exa MCP (`mcp__claude_ai_Exa__web_search_exa` — neural for code/papers/entities), WebSearch/WebFetch |
| **Browser Automation** | `agent-browser` *(personal)*, Playwright MCP, Chrome DevTools MCP |
| **Docs Lookup** | `context7-cli` *(personal)* |
| **Eval/Benchmark** | `eval-harness` |

## Learning System

**Trust gradient** (highest → lowest): `busdriver:reflect` (manual, user confirms) → Lesson capture (council/review delta) → `/learn`+`/learn-eval` (manual ECC patterns) → ECC v2 observer (automatic, requires `/promote`).

**ECC v2 observer** writes to `~/.claude/homunculus/projects/<hash>/instincts/personal/` with `source: session-observation`. Quarantine: `session-observation` requires `/promote` before loading; `distill`/`inherited` auto-load. `load-orchestrator.sh` loads instincts with confidence ≥ 0.7, max 20.

**Lesson capture:** Save when council/review produced a recommendation delta. Path: `~/.claude/notes/lesson-{council|review}-{date}-{slug}.md`. <150 words.

**Skills/Commands:** `busdriver:reflect`, `/instinct-status`, `/promote`, `/evolve`, `/projects`, `/learn`, `/learn-eval`.
