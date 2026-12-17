# Busdriver

Claude Code plugin: gate hooks (`hooks/`, `scripts/`), skills, agents, commands. No build step. Shell must also run on macOS bash 3.2.

- Gates fail closed: a gate that cannot resolve or verify its input blocks. It must also finish well inside its hook timeout, because a killed hook lets the command through.
- Never hand-write, edit or delete a `.local` marker or skip file to get past a gate. The block message or the owning skill names the sanctioned route: a script, or an operator action.
- Before re-adding or reversing anything, search `docs/adr/`: withdrawn tools, lanes and skills are recorded there with the reason.
- A fix ships with a test that fails without it: `tests/test-*.sh` (shell), `__tests__/` (JS), beside the skill (Python).
- Local `main` may lag, and nothing needs it current. Run `git fetch origin`, then start every branch and worktree from `origin/main` and compare against it. Read current code there too, not in a main checkout that is behind. Never ask the operator to fast-forward local `main`, at cleanup or otherwise; do it only when they ask (ADR 0050).
- Before finishing: `npm run validate`, plus the tests for what you touched; after editing `hooks/gate-scripts/`, `scripts/hooks/`, a `scripts/lib/` module listed in `LOCKED_FILES`, or a `package.json`, also `./scripts/gate-integrity.sh --check`.
