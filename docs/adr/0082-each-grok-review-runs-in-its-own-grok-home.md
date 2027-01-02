# ADR 0082 — Each grok review runs in its own grok home

**Status:** Accepted (2027-01-01, #1228, approved by the maintainer).
**Relates:** ADR 0056 (grok's login is renewed outside the sandbox), #1227 (temp roots denied).

## Context

grok's sandbox always lets grok read its own `$GROK_HOME`. Reviews ran with `GROK_HOME=~/.grok`, so a review could
list, read and search `~/.grok/sessions`: every earlier grok conversation, for every project. grok's web tools stay
open, so a hostile document under review could ask for that text and send it out. A deny entry for the sessions
directory is no answer: grok needs that directory itself, and with it denied grok runs blind.

Measured 2027-01-01 with grok 1.0.116, on macOS and Linux, under `busdriver-grok-review`:

| Set-up | Signed in | `~/.grok/sessions` | Files in the checkout |
|---|---|---|---|
| `GROK_HOME=~/.grok` | yes | list, read and search all work | readable |
| New home, `GROK_AUTH_PATH=~/.grok/auth.json` | no, the sandbox denies the file | | |
| New home, `read_only = [".../auth.json"]` in the profile | no, grok takes folders only | | |
| New home, hard link to `auth.json` | yes | list, read and search all denied | readable |

A new home under `~/.grok` is as closed as one beside it: the rest of `~/.grok`, other reviews' homes included, is
denied.

## Decision

Every review gets its own home, `~/.grok/busdriver-homes/run.<deadline>.XXXXXX` (mode 700), made by
`scripts/lib/grok-review-home.sh` outside the sandbox and deleted when the review ends. Both launch arms
(`dispatch.sh` and `execute_review`) use it.

- **The profile is validated on the copy.** `sandbox.toml` is copied and the preflight checks the copy, so the file
  checked is the file grok loads.
- **Any failed step refuses the dispatch** (`review-home`). There is no way back to `GROK_HOME=~/.grok`. A
  `dispatch.sh` that meets an older `resolve-cli.sh` refuses as well (`plugin-mismatch`), and so does
  an older `dispatch.sh` that meets this `resolve-cli.sh`.
- **The login is a hard link.** That needs one filesystem, which a directory under `~/.grok` guarantees. A missing
  `auth.json` is accepted, because a model with its own API key needs none (#970).
- **Settings and policy are copied:** `config.toml`, `AGENTS.md`, the managed, requirements and team files, the
  agent id and the experiments opt-out. Without `config.toml` the default model and the Claude compatibility
  switches would change.
- **Hooks, skills, plugins, `~/.grok/rules`, MCP credentials and folder trust are not copied.** Other
  global hooks of the operator, such as a notifier, no longer run for a review, and a checkout the operator trusts is treated like any other. The optional
  memory hook had delivered nothing since grok 1.0.116; until #1732 decides how it comes back, neither
  arm fetches its pages.
- **The transcript, grok's session directory `sessions/<project>/<id>`, is moved to `~/.grok/sessions`** afterwards,
  so `grok --resume` still finds it. One that cannot be moved is kept beside the
  homes as `kept.*`, without the login, and the message says where.

## Consequences

- grok renews a login at start-up, before its sandbox applies, once it has expired or has under 5 minutes left. On
  Linux that replaces the link in the private home and leaves the operator's file with the old login. So both arms set
  `GROK_AUTH_EARLY_INVALIDATION_SECS=0`, and the auth check (ADR 0056) makes sure that the login outlives the review.
  Where that check does not apply, the clean-up detects a renewal and says so; it never copies the login back.
- A dispatch killed with its parent leaves its home, link included. The name holds its deadline: the time budget and a
  day. After that, any review that ends closes it like any other: transcript moved, the rest deleted. Each review
  removes its own link to the login first, then stops the rest of its clean-up after ten seconds, plus the time to end
  what it started; what is left waits for a later review. In a blueprint review the messages are in `grok-raw.txt`, with the rest of its output.
- A review still reads the checkout, and can still send what it reads out through grok's web tools.
- Routing does not test whether the private home can be made, as it does not test the login (ADR 0056). A host where it
  cannot refuses the review with the reason (`review-home`), and the review does not move on to the route's next CLI.
- A login helper that `config.toml` names (`auth_provider`) is out of reach when it sits under `~/.grok`, and that
  review fails. Put it where the sandbox lets grok read, such as `/usr/local/bin`.
- Not measured: whether a review on Linux can read `/dev/shm` and `/run/user/<uid>` (#1740).

## Revisit when

grok can deny its own session history to its tools, or can take a login from outside `$GROK_HOME` under a sandbox.
