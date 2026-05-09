# zoho-books-agent-kit

A drop-in **agent skill** for working with the [Zoho Books v3
API](https://www.zoho.com/books/api/v3/introduction/#overview) —
OAuth lifecycle, idempotent posting, banking-module gotchas, and a
minimal Python client + CLI you can grow.

The bulk of the kit is a single file: [`SKILL.md`](./SKILL.md). It's
written for AI coding agents (Claude Code, Codex, Cursor, etc.) so
they stop hand-rolling `curl` calls and instead follow patterns that
actually work against a live Zoho org.

## What's in `SKILL.md`

- **Setup** — Self Client OAuth app, data-center suffix table, grant
  exchange, org id discovery
- **Auth lifecycle** — refresh margins, persistence, what to do when
  the refresh response omits a new refresh token
- **Call discipline** — why you should never one-shot `curl` past day
  one; the `JSONString=` form-field footgun; snapshot-once read
  patterns; per-org daily rate limit
- **`reference_number` idempotency pattern** — and why the
  server-side filter on it is unreliable
- **Banking module empirical map** — categorize-vs-match, the
  cross-currency `currency_id` footgun (silent wrong-amount on the
  source side), owner draws, why `/journals` rejects cross-currency
  entries, unmatch-before-delete
- **Decision tree** — "I want to make a Zoho API call" → which verb
- **Appendix A** — minimal `ZohoBooks` Python client (single file)
- **Appendix B** — minimal `zb` CLI shim (Click)

The patterns are empirical, gathered from posting against a live
org. Trust them over the public docs where they disagree.

## Install

```bash
git clone https://github.com/kalyan02/zoho-books-agent-kit.git
cd zoho-books-agent-kit
make help
```

The Makefile supports both **copy** and **symlink** installs, at
either user-scope or project-scope.

| Target | What it does |
|---|---|
| `make install` | Copy `SKILL.md` to `~/.claude/skills/zoho-books/` |
| `make link` | Symlink there instead (auto-updates on `git pull`) |
| `make install-project DEST=<path>` | Copy to `<path>/.claude/skills/zoho-books/` |
| `make link-project DEST=<path>` | Symlink to `<path>/.claude/skills/zoho-books/` |
| `make uninstall` | Remove the user-level install |
| `make show-path` | Print the absolute path of `SKILL.md` (for non-Claude agents) |

### Claude Code (user-scope, recommended)

```bash
make link        # symlink — updates as you `git pull`
# or
make install     # copy — frozen at install time
```

Claude Code auto-loads any skill at `~/.claude/skills/<name>/SKILL.md`
that has valid frontmatter. The `description:` field is what the
agent uses to decide when to load it, so the skill activates whenever
you touch Zoho Books.

### Claude Code (project-scope)

If you only want this skill active inside one project:

```bash
make link-project DEST=/path/to/your/project
```

This puts a symlink at `<project>/.claude/skills/zoho-books/SKILL.md`.
Project skills take precedence over user-scope ones for that project.

### Other agents (Codex, Cursor, custom)

Skills are a Claude Code convention; other agents don't auto-load
`SKILL.md` files. Two reasonable patterns:

**Reference it from your project's `AGENTS.md` / agent briefing:**

```markdown
For Zoho Books work, follow the kit at:
$(make show-path)
```

**Or paste it inline** as a section of your project doc — it's MIT,
fork freely.

## Prerequisites

The skill assumes you can:

- Register an OAuth Self Client at <https://api-console.zoho.com>
- Generate a grant token with scope `ZohoBooks.fullaccess.all` (or
  tighter)
- Store a refresh token somewhere safer than a `.env` (1Password,
  `pass`, macOS Keychain — pick your poison)

The Python client in Appendix A needs `httpx`; the CLI shim in
Appendix B also needs `click`. Both are stdlib-light enough to run
under `uv run --script` with PEP 723 inline metadata if you want
zero install.

## What this kit is *not*

- **Not a complete Python SDK.** The official Zoho SDKs exist if you
  want batteries-included. This kit is a *skill* — it teaches an
  agent how to drive the API correctly, with a starter client small
  enough to read in one sitting.
- **Not authoritative.** The empirical findings are accurate as of
  the date of the latest commit; Zoho changes endpoint behavior
  occasionally. PRs welcome when something drifts.
- **Not a chart-of-accounts opinion.** The kit is mechanically about
  *how* to talk to the API. What you post, and how your books are
  organized, is your accountant's job.

## License

MIT. See [`LICENSE`](./LICENSE).

## Contributing

Found a Zoho endpoint that behaves differently? Open a PR with the
empirical observation — request shape, response, what worked, what
didn't. The point of this kit is that the next person doesn't have
to re-discover what you just discovered.
