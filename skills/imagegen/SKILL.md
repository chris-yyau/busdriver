---
name: imagegen
description: >-
  Generate raster image assets from Claude Code by dispatching to a subscription
  CLI that owns an image tool — Codex (`image_gen`), Antigravity/Gemini
  (`generate_image`), or Grok (`image_gen`/`image_edit`). Use when a task needs
  actual pixels: logos, icons, hero art, textures, sprites, mockups, reference
  boards, or editing an existing image. Triggers include generate an image,
  make a logo, need a hero image, create an icon, design reference board,
  edit this image, compare image generators. NOT for charts, diagrams, or UI built in HTML/CSS/SVG —
  build those in code. Video is unavailable; see the Video section.
allowed-tools:
  - Bash(mkdir *)
  - Bash(file *)
---

# imagegen

Claude Code has no image tool. Three CLIs you already pay for do. This skill is
a **router** — it picks one, hands it an absolute output path, and gets a file
back. It deliberately carries **no prompt-craft**: each host ships its own and
theirs is better than a fourth copy (`~/.codex/skills/.system/imagegen/references/prompting.md`,
`~/.grok/bundled/skills/imagine/SKILL.md`).

**No CLI is pre-approved in `allowed-tools`.** These are general-purpose coding
agents; a `Bash(codex exec *)` grant would also pre-approve
`codex exec --dangerously-bypass-approvals-and-sandbox`. Every dispatch below
goes through the normal permission prompt, and the script gives every host its
sandbox flag. Do not add a wildcard grant for them or for the script, and do not drop the sandbox
flag to "make it work".

## Route

| Need | Provider |
|------|----------|
| Logo, icon, UI asset, **transparent background** | **codex** |
| Flat vector, fast, no frills | **agy** |
| Illustration, photo-real, or **editing an existing image** | **grok** |

Only Codex has a real transparency path (generate on a chroma key, then
`remove_chroma_key.py`). Only Grok has `image_edit`. Codex produced the cleanest
mark on an identical prompt — but it is the only route whose sandbox flag was
measured **not to hold at all**, so **when it doesn't matter, use `agy`**: it is
the script's default. Reach for **codex** when you specifically need transparency
or that mark quality, and accept what the next paragraph says.

None of the three confines *reads*, and grok's `--allow` adds auto-approval
without denying anything else — see Threat model for exactly what each flag buys.
`agy` and `grok` at least confine **writes** as documented; codex did not.

> ⚠️ **Choosing `codex` means choosing an unconfined agent.** On codex-cli 0.147.0,
> `codex exec -s workspace-write` was measured writing files **outside** the workdir it
> was given, so the `-s` flag is not a boundary — the route can write anywhere your user
> account can. The route is available, but not by default: pass `--codex-unconfined-ok`
> to accept that. The flag says *"I accept an unconfined agent"* — it is
> **not** a claim that you proved confinement, and nothing in this skill can check it
> for you. **`agy` confines writes as documented** and is the default — not a
> promise of full isolation (nothing here confines reads), just a flag that holds.
> Not re-measured since 0.147.0; until someone probes a newer codex-cli, assume it
> still holds.

**No model is pinned here, on purpose.** Each host's image tool picks its own model,
so updating the CLI is how you get the newest one. `agy models`, `grok models` and
`codex exec -m` list or set the *agent's* chat model, not the image model — don't
pass them expecting a different image.

## Commands (verified 2026-08-09)

Always pass an **absolute** `--out`. Codex and agy are told to write to a path you
chose, so their reply is only an echo — the file at that path is what counts, and
the script never parses what they say. Grok is different: `image_gen` writes into
its own session directory and *reports* the path, so there its reply is the only
way to find the file — and being a claim rather than proof, `grok_take` re-derives
and re-checks it before anything is copied.

**Never paste the brief into the command literal.** A brief containing a
backtick, `$(…)`, `$VAR`, or a quote is evaluated by *your* shell before the
provider ever starts. Write the brief to a file with the **Write** tool, then
pass its path — the script reads it into a variable, which is not re-evaluated,
so this is injection-free for any content (a heredoc is not: a line equal to the
delimiter ends it, and the rest parses as shell).

The script dispatches from a fresh temp directory outside any checkout — never from
the asset tree or a repository. See Threat model for why.

**Step 1 — write the brief with the Write tool**, to a scratch path *outside* the
asset tree (your scratchpad, not `assets/`): prompt text should never end up
beside a served or committed image.

**Step 2 — one Bash call** (allow two minutes; agy may take up to five):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/imagegen/scripts/generate.sh" --brief '/abs/scratch/brief.txt' --out '/abs/assets/hero.png' --provider agy
```

The plugin loader fills in the script's path. If you still see a variable there, a Bash call
will not have it either: replace the whole double-quoted path with the script's absolute path
in single quotes.

Keep the **single** quotes around every path. A path you did not choose may hold
`$( )` or a backtick, which your shell would run inside double quotes. (A path that
contains a single quote cannot be written this way; rename the file.)

| Option | Meaning |
|---|---|
| `--brief` | the file from step 1 |
| `--out` | absolute path of the image; an existing file is refused, never overwritten |
| `--provider` | `agy` (default), `codex`, `grok` or `grok-edit`: exactly one per call |
| `--src` | `grok-edit` only: absolute path of the PNG or JPEG to edit |
| `--codex-unconfined-ok` | `codex` only: accept an unconfined agent (see Route) |

The asset directory must be yours alone. The script refuses one that its mode bits open
to a group or to everyone, but it does not read ACLs. On an error it prints the reason and exits 1. If a checked image could not be
published, it is kept and its path is printed.

## Compare providers

When the Route table doesn't settle it, or the user asks to compare, run the script
**once per provider** — same `--brief`, a different `--out` each time
(`hero-agy.png`, `hero-grok.png`, `hero-codex.png`). Each run keeps every guard
above; do not make one call loop over providers.

- Default set is **agy + grok**. Add codex only if the user accepts an unconfined
  agent (`--codex-unconfined-ok`, see Route).
- One provider failing (grok's 402 balance error, a dispatch timeout) does not
  stop the others — report it and compare what landed.
- Use the path in each run's last line (`published: …`), not the `--out` you asked
  for — the extension may have changed. `Read` every image, then say which you'd
  pick and why. Leave the losers in place; deleting them is the user's call.

## Threat model — what the flags do and don't confine

Each command runs a **general-purpose coding agent**, not an image endpoint. Be
precise about what the sandbox flags buy:

| | Confines |
|---|---|
| codex `-s workspace-write` | **nothing that was measurable.** On codex-cli 0.147.0 both `-s workspace-write` and `-s read-only` wrote a file outside the workdir they were given, and `-s read-only` wrote inside it as well. The cause is not established — deleting the `[projects."/"] trust_level = "trusted"` entry did not restore confinement, and codex adds a trust entry for a directory it is run in. Probe it (write, then check the filesystem) before treating any `-s` value as a boundary |
| agy `--sandbox` | terminal execution; `--add-dir` *adds* a writable dir, it does not revoke access to the cwd |
| grok `--sandbox workspace` | writes, to cwd + temp + `~/.grok` |
| grok `--permission-mode default --allow image_gen` | **the default decision for tools this command did not name.** `--allow` adds auto-approval, it does not deny anything else, and pinning the mode only overrides the *default* — per-tool allow rules already configured in `~/.grok/config.toml` still load and still apply. So this narrows what the flags themselves grant; it does not audit your config. Read-only tools and read-only shell run regardless |

Grok still comes out tightest on writes: it needs no shell to save, so nothing
in these commands grants it one. Never substitute `--always-approve` (auto-approves
*every* tool — a general-purpose agent with shell on your machine) and never
re-add a `Bash(cp *)` grant to "help it save" — it does not need to save, and
that rule would reach every path the write sandbox allows, including `~/.grok`.
If your `~/.grok/config.toml` carries broad allow rules, these commands inherit
them; that file is operator-owned and worth reading once.

**No profile confines reads, and none can confine network** — the image tool
is a cloud API call, so egress is inherent to the feature. Treat every dispatch
as "this agent can read what it can reach and talk to a server." Beyond grok's
allow-list, the remaining controls are procedural. The script does 2 and 3 and part of 4;
the rest is yours:

1. **The brief is always Claude-authored.** Never place scraped copy, issue
   bodies, page content, or raw user text in the brief. Summarize it yourself.
2. **The script dispatches from an empty `mktemp -d`**, never a checkout holding secrets,
   `.env` files, or customer data, and never the asset directory itself. For
   codex and agy — which do save the file themselves — an empty cwd is what
   keeps their write scope free of anything of yours to overwrite.
3. **`--disable-web-search` on grok** removes its web fetch tool (the script passes it); the brief
   already carries any facts, so nothing is lost.
4. **Verify the output** (below) — a wrong or fabricated file is the failure
   mode you will actually hit.

Dropping a sandbox flag to "make it work" is not a fix; it removes the one
write confinement you have.

## Why the script's verification is not optional

The reply is not evidence. Verification happens on a copy that the script takes once the
provider has exited, out of the fresh working directory (codex, agy) or grok's own
session output, *before* anything is published to `--out`. Those directories were empty
moments earlier, so a file existing there at all is evidence this dispatch
produced it. Verifying the `--out` path instead would prove nothing when something already
lived at that path: a provider that fails without writing leaves the old file
passing the check, and you ship the previous asset as the new one.

What it catches: a missing file, text or SVG dressed as an image, a symlink, a
type that contradicts the extension, a placeholder-sized image. What it cannot
catch: a truncated body, or a perfectly valid image of the wrong thing. **Look
at the result** — `Read` the published file — before wiring it into a build.

This is not ceremony. Both failures below were observed:

- **The agent will claim success it didn't achieve.** With shell denied, Grok
  could not copy the generated file, so it hand-wrote an SVG, named it `.png`,
  and replied with the path as if it had worked.
- **The extension lies, and inconsistently.** `image_edit` asked for
  `sb-edit.png` returned a JPEG; the *same* agy prompt returned PNG on one run
  and JPEG on the next. So the script reads the real type from `file` and
  publishes under it — ask for `hero.png` and you may get `hero.jpg`, with a
  printed note. **Read the final path from the last line, `published: …`; don't
  assume the `--out` path.**

## Gotchas

- **codex hangs without `</dev/null`** — it waits on stdin, so the script redirects it.
- **codex outside a git repo** fails with `Not inside a trusted directory`, so the script passes `--skip-git-repo-check`.
- **codex saves to `$CODEX_HOME/generated_images/` first.** The script's prompt tells it to copy the file into the working directory.
- **agy needs `toolPermission` looser than `strict`** in `~/.gemini/antigravity-cli/settings.json`; under `strict` the image tool is auto-denied in headless mode ("a tool required the `command` permission"). The script always passes `--sandbox`.
- **Don't deny shell to codex or agy.** Both save by copying a file; block that and you get the fabrication above, not a clean failure — their sandbox flag is the control, not a tool denylist. Grok is the exception: it never needs shell, which is why the script grants it none.
- **Grok has a spendable balance.** When it runs out the CLI prints `API error (status 402 …): Grok Build usage balance exhausted` on **stderr** and stdout is empty — so a dispatch that swallows stderr looks like a silent no-op. Route to codex/agy; only `image_edit` has no substitute.
- **Two minutes per image, one dispatch per image.** Each command carries a single `--out`, so an 8-section page is 8 dispatches and ~15 minutes. Budget for it up front; there is no batch form.
- **Quoting:** the brief file is mandatory, not stylistic — it is the only form that survives a brief containing quotes, backticks, or `$`. Do not "simplify" it back into the command literal or a heredoc.

## Wiring

This skill is the transport, not the art direction. The brief comes from the
caller — `impeccable:impeccable` for UI/UX work, or the user's own description.
Write the brief first, then dispatch each image through the script.

## Video

**Not available.** agy has no video tool; Codex's `imagegen` is raster-only;
Grok has `image_to_video` / `reference_to_video` but the call fails on this
account:

> Zero Data Retention teams must provide output.upload_url for video generation.

The tool exposes no `upload_url` parameter, so unblocking it means disabling ZDR
for the Grok team — a retention-policy change, not a wiring change. Don't do
that for b-roll. For website motion, write the CSS/Motion transitions directly —
the model covers that, and CSS/Motion beats a generated mp4 for UI. If real video
is ever needed, call Veo through a third-party inference CLI, which bills per call.
