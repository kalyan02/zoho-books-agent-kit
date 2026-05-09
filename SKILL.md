---
name: zoho-books
description: Use when working with the Zoho Books v3 API — OAuth lifecycle, idempotent posting, banking-module gotchas (categorize/match, cross-currency transfers, unmatch-before-delete), rate-limit discipline. Triggers on requests like "post a journal to Zoho", "categorize this bank inbox item", "set up Zoho Books auth", or any code touching `zohoapis.com/books/v3`.
---

# Zoho Books — working skill

A self-contained briefing for an AI coding agent that has been asked to
help a user run their books in Zoho Books v3 via the API. The
guidance below is empirical — gathered from actually posting against
a live org — and supersedes whatever the public docs imply.

> **Drop-in path:** `~/.claude/skills/zoho-books/SKILL.md` (or
> `<project>/.claude/skills/zoho-books/SKILL.md` for per-project).
> Claude Code auto-loads skills with valid frontmatter from those
> directories.

---

## 1. Setup — once per org

### 1.1 Register a "Self Client" OAuth app

1. Go to <https://api-console.zoho.com> → **Add Client** → **Self Client**.
2. Note the `client-id` and `client-secret`.
3. Keep them in a secret store, **not** in the repo. Recommended:
   1Password (`op read`), `pass`, macOS Keychain, or env vars from a
   `.env` that is `.gitignore`d.

### 1.2 Pick the data center suffix

Zoho is regional. The DC suffix matches where the org was created:

| Region | Accounts host | API host |
|---|---|---|
| US | `accounts.zoho.com` | `www.zohoapis.com` |
| EU | `accounts.zoho.eu` | `www.zohoapis.eu` |
| India | `accounts.zoho.in` | `www.zohoapis.in` |
| AU | `accounts.zoho.com.au` | `www.zohoapis.com.au` |

If you call the wrong region you'll get an opaque 401/invalid-token —
the access token is region-bound.

### 1.3 Generate the grant token (authorization code)

In the API console, on the Self Client → **Generate Code** tab:

- **Scope:** `ZohoBooks.fullaccess.all`
  (or a tighter scope from <https://www.zoho.com/books/api/v3/oauth/#scopes>
  if you don't need writes)
- **Time Duration:** 10 minutes
- **Scope Description:** anything

Copy the code immediately — it expires in 10 minutes and is single-use.

### 1.4 Exchange grant → access + refresh

```bash
curl -s -X POST "https://accounts.zoho.com/oauth/v2/token" \
  -d "grant_type=authorization_code" \
  -d "client_id=$CLIENT_ID" \
  -d "client_secret=$CLIENT_SECRET" \
  -d "code=$GRANT_CODE"
```

Response contains `access_token` (1 hr lifetime) and `refresh_token`
(**lifetime is permanent until revoked** — protect it like a
password). Store the refresh token in your secret store; cache the
access token to disk with `chmod 600`.

### 1.5 Discover the org id

```bash
curl -s "https://www.zohoapis.com/books/v3/organizations" \
  -H "Authorization: Zoho-oauthtoken $ACCESS_TOKEN"
```

Pick the `organization_id` for the books you want to drive. Cache it
locally — every subsequent call needs `organization_id` either as a
query param or default header.

---

## 2. Auth lifecycle — what to actually do at runtime

```
load access_token from disk ──► expired? ──► refresh using refresh_token
        │                          │                    │
        └─ valid ──► use it        └─ no token? ──► fall back to secret store
                                                         │
                                                         └─ still nothing? ──► run grant exchange
```

Practical rules:

- **Refresh ~60s before expiry.** Zoho sometimes treats borderline
  tokens as invalid; a margin avoids a flaky 401.
- **Persist the refresh token in 1 place** (your secret store).
  Don't sprinkle copies in `.env` files and disk caches — it'll rot.
- **The refresh response sometimes omits `refresh_token`.** Carry the
  prior one over rather than overwriting with `None`.
- **Read-only commands with a fresh access token should make zero
  secret-store calls.** Lazy-fetch client-id/secret only on refresh.
- The token JSON file should be `chmod 600`.

---

## 3. Call discipline (the rule that prevents 80% of waste)

### 3.1 Never one-shot `curl` after the first day

The smell: typing `curl -H "Authorization: Zoho-oauthtoken …"` more
than once. Each one-shot rebuilds the auth header, hardcodes the org
id, and accrues nothing. Within a week you'll have rewritten the
same request shape 12 times.

**Fix:** put a thin client between yourself and the API. Either a
Python module (see Appendix) or four CLI verbs:

```
zb get    <path> [-q key=value ...]
zb post   <path> --body '<json>' [-q key=value ...]
zb put    <path> --body '<json>' [-q key=value ...]
zb delete <path> [-q key=value ...]
```

The client owns: auth header, org id, `JSONString=` body wrapping,
confirmation prompts on writes. **Every API call should reach it
through one of these verbs.** When a verb isn't enough, extend the
client — don't drop back to curl.

### 3.2 The `JSONString=` footgun

Most write endpoints accept the body as a form field named
`JSONString`, not as a raw JSON request body. So:

```python
client.post("/banktransactions", data={"JSONString": json.dumps(body)})
```

Not:

```python
client.post("/banktransactions", json=body)   # ← will silently fail
```

Wrap this in your client and forget about it.

### 3.3 Don't repeat reads

For idempotency checks across many posts, **snapshot once at the
top**, refer in-memory after that:

```python
state = {
    "expenses":     api.get("/expenses").get("expenses", []),
    "banktxns":     api.get("/banktransactions",
                            params={"account_id": ACCT}).get("banktransactions", []),
    "uncat":        api.get("/banktransactions",
                            params={"account_id": ACCT, "status": "uncategorized"}
                           ).get("banktransactions", []),
}
```

When you POST a new transaction, append the result to the cache so
later idempotency lookups in the same run see it.

### 3.4 Server-side filter reliability

| Filter on `/banktransactions` | Reliable? | Notes |
|---|---|---|
| `account_id` | yes | always scope |
| `status=uncategorized` | yes | inbox view |
| `status=categorized` | **no** | matched/manually-added rows are missing — omit and post-filter |
| `reference_number=X` | **no** | observed silent under-matches — fetch and filter client-side |
| `from_date` / `to_date` | not yet verified | scope by date for large windows |

When a filter is unreliable, **list and filter in Python.** Don't
spin on field shapes trying to make it work.

### 3.5 Rate limit awareness

Zoho Books v3 enforces a **per-org daily request limit** (commonly
1,000–2,500/day depending on plan). It's shared between:

- The Zoho web UI session
- Any MCP / integration server connected to the org
- Your scripts
- The bookkeeper's tooling, if any

A migration that posts 50–70 calls is fine once. The same pattern
weekly burns through headroom. Budget the daily count; the "use a
client not curl" + "preload once" patterns above keep you comfortably
under it.

If a script can plausibly trip the limit (>100 calls), add `429`
backoff and a max-call circuit breaker.

---

## 4. Idempotency — the `reference_number` pattern

Every write that you might re-run should set a deterministic
`reference_number`. Before posting:

```python
def find_by_reference(api, *, ref, kind):
    if kind == "expense":
        for e in api.get("/expenses")["expenses"]:
            if e["reference_number"] == ref:
                return e
    elif kind == "banktransaction":
        for acct in BANK_ACCT_IDS:
            r = api.get("/banktransactions",
                        params={"account_id": acct})
            for t in r["banktransactions"]:
                if t["reference_number"] == ref:
                    return t
    return None
```

If found → return existing, skip the post. If not → post.

A good `reference_number` shape: `<flow>-<YYYY-MM-DD>-<seq>` —
e.g. `salary-2026-04-30-01`, `equity-injection-2026-03-23-01`. Stable
under re-runs, human-readable in the Zoho UI.

**Server-side filter on `reference_number` is unreliable** — fetch
the list and filter in Python, do not rely on
`?reference_number=…`.

---

## 5. Banking module — empirical map

These are the patterns that actually work against a live org. The
public docs imply otherwise in places; trust this map over the docs.

### 5.1 Categorizing an inbox item — use create-and-match, not categorize

The clean two-step pattern is:

1. **Create** a real Zoho transaction (expense, deposit, transfer,
   etc.) via the dedicated endpoint for that transaction type.
2. **Match** the inbox item to the new transaction:
   `POST /banktransactions/uncategorized/{inbox_txn_id}/match`.

This works regardless of currency, source, or destination. Try it
before reaching for `/categorize`.

#### Why not `/categorize` directly?

`POST /banktransactions/uncategorized/{txn_id}/categorize` exists and
accepts a `transaction_type` field, but **its requirements are
under-documented** and many types reject valid account IDs with
confusing errors:

| `transaction_type` | result |
|---|---|
| `expense` | "Invalid value passed for Transaction Type" — not accepted at all |
| `customer_payment`, `vendor_payment` | "Invalid value passed for Transaction Type" |
| `deposit`, `owner_drawings`, `card_payment`, `transfer_fund` | URL accepted; field validation fails on body shape |
| `expense_refund` | URL accepted; "Internal Error" |

When fields are wrong, the error is one of:

- `1002 "Account does not exist."` (misleading — usually means a
  required field is missing or wrong, not that the account is missing)
- `108025 "Transaction is not associated to the specified bank."`
- `4 "Invalid value passed for account_id"`

If you see one of these, **switch to create-and-match** rather than
continuing to probe field shapes.

### 5.2 Match endpoint shape

```json
POST /banktransactions/uncategorized/<INBOX_TXN_ID>/match
{
  "transactions_to_be_matched": [
    {
      "transaction_id":   "<id of the posted txn>",
      "transaction_type": "expense" | "deposit" | "transfer_fund" | "owner_drawings" | "...",
      "amount":           <amount>,
      "debit_or_credit":  "debit" | "credit",
      "date":             "YYYY-MM-DD"
    }
  ]
}
```

`debit_or_credit` is **the inbox item's** perspective:

- `debit`  = money in (the bank account is debited)
- `credit` = money out (the bank account is credited)

### 5.3 Posting patterns by transaction kind

#### Expense (money out from a bank to an expense category)

```json
POST /expenses
{
  "account_id":              "<expense category id>",
  "paid_through_account_id": "<bank account id>",
  "date":                    "YYYY-MM-DD",
  "amount":                  100,
  "reference_number":        "<idempotency key>",
  "description":             "..."
}
```

Then match the inbox item with `transaction_type: "expense"`,
`debit_or_credit: "credit"`.

**Multi-currency works natively here** — `paid_through` bank in USD,
expense category in AED, Zoho handles the FX. No `exchange_rate`
required (Zoho applies its daily org rate; pass one explicitly to
override).

#### Deposit (money in — income, equity, owner contribution)

```json
POST /banktransactions
{
  "from_account_id":  "<source: Owner's Equity / income / etc.>",
  "to_account_id":    "<bank account id>",
  "transaction_type": "deposit",
  "amount":           <amount in to_account currency>,
  "date":             "YYYY-MM-DD",
  "exchange_rate":    <FX rate; required if cross-currency>,
  "reference_number": "<idempotency key>",
  "description":      "..."
}
```

Match with `transaction_type: "deposit"`, `debit_or_credit: "debit"`.

**Cross-currency:** `from_account_id` Owner's Equity (org base ccy) +
`to_account_id` USD bank works fine. `amount` is in the bank
(`to_account`) currency; `exchange_rate` is rate-to-base.

#### Transfer (between two bank accounts)

```json
POST /banktransactions
{
  "from_account_id":  "<source bank id>",
  "to_account_id":    "<destination bank id>",
  "transaction_type": "transfer_fund",
  "amount":           <from-side amount>,
  "currency_id":      "<source bank currency id>",
  "date":             "YYYY-MM-DD",
  "exchange_rate":    <rate; base-per-source for cross-currency>,
  "reference_number": "<idempotency key>",
  "description":      "..."
}
```

**Cross-currency footgun (load-bearing).** Without `currency_id`,
Zoho silently defaults `amount` to the org base currency, and the
journal moves the *wrong amount* on the source side. Symptom: the
ledger reflects e.g. 686.29 AED debited from a USD bank instead of
$187 USD. The source-side bank balance ends up off by the rate
factor. **Always pass `currency_id` explicitly on cross-currency
transfers.**

The single transfer creates one journal across both bank accounts.
**You may need to match each inbox leg separately** — the transfer
doesn't always auto-clear both inbox items. Match the source-side
inbox item first; check the destination-side; match it too if still
uncategorized.

#### Owner draw (DR Drawings / CR bank)

```json
POST /banktransactions
{
  "from_account_id":  "<bank id>",
  "to_account_id":    "<Drawings equity account id>",
  "transaction_type": "owner_drawings",
  "amount":           <amount in bank currency>,
  "currency_id":      "<bank currency id>",
  "exchange_rate":    <rate-to-base>,
  "date":             "YYYY-MM-DD",
  "reference_number": "<idempotency key>",
  "description":      "..."
}
```

Match with `transaction_type: "owner_drawings"`,
`debit_or_credit: "credit"`.

Note: the `/uncategorized/{txn}/categorize` endpoint with
`transaction_type: "owner_drawings"` and `from_account_id` in the
body is broken (returns `108025` "Transaction is not associated to
the specified bank") — use `POST /banktransactions` + match instead.

### 5.4 Manual journal entry — single-currency only

`POST /journals` is **the wrong tool for cross-currency entries**.
Posting `DR USD-bank / CR Owner's-Equity (AED)` returns:

```
{"code": 110814, "message": "Kindly select appropriate currency accounts."}
```

Use `POST /banktransactions` with `transaction_type: "deposit"` (or
`"transfer_fund"`) instead — that endpoint handles FX natively.

`POST /journals` is fine for single-currency entries (base-currency
adjustments, period-close G/L reclassifications inside the base
currency).

### 5.5 Undoing a match (when probing)

```bash
# Step 1: unmatch the inbox item from the posted txn
#   account_id is a *query param*, not a body field
zb post /banktransactions/<INBOX_TXN_ID>/unmatch -q account_id=<bank_acct_id>

# Step 2: delete the posted txn
zb delete /expenses/<EXPENSE_ID>
# or
zb delete /banktransactions/<TRANSACTION_ID>
```

Without unmatch first, DELETE returns:

```
{"code": 19015, "message": "Transaction(s) matched or categorized cannot be deleted."}
```

### 5.6 Listing endpoints — useful query params

```bash
# all txns for one account (categorized + uncategorized)
zb get /banktransactions -q account_id=<id>

# inbox view
zb get /banktransactions -q account_id=<id> -q status=uncategorized

# matched/manually-added view (status=categorized is broken; omit
# and post-filter client-side)
zb get /banktransactions -q account_id=<id>

# alternate inbox endpoint
zb get /banktransactions/uncategorized -q account_id=<id>

# all bank accounts with balances
zb get /bankaccounts

# single bank account detail
zb get /bankaccounts/<id>
```

Inbox count + book balance + bank-feed balance are all on
`/bankaccounts` — useful pre/post-migration diff.

---

## 6. Hard rules for write operations

Zoho is **shared state**. Any write (`POST`/`PUT`/`DELETE`) is
externally visible and persists. Always:

1. **Confirm with the user** before running a write. Don't post on
   your own initiative.
2. **Dry-run first** when possible (`--dry-run` / `DRY_RUN=1` in your
   client) — print what would be sent, don't send it.
3. **Use a deterministic `reference_number`** so re-runs are no-ops.
4. **Record the change.** A short append-only log of what was posted
   when (and why) is worth its weight when reconciling later. A
   `migrations/` folder with a `.md` (intent + outcome) and `.py`
   (idempotent implementation) per change is one good shape.
5. **Never skip confirmation prompts** with environment overrides
   "just for this once." That is how the wrong amount lands in
   prod.

---

## 7. Decision tree

> "I want to make a Zoho Books API call."

- Read-only? → `zb get …` (or `client.get(…)`)
- Write (create)? → `zb post …` — and add a helper to your client if
  it's part of a documented pattern (banking create-and-match, etc.)
- Update? → `zb put …`
- Delete? → `zb delete …` (matched/categorized? unmatch first)
- About to write `curl -H "Authorization: Zoho-oauthtoken …"`? → No,
  use one of the above
- Doesn't fit a verb cleanly? → Add a thin helper to the client so the
  next script doesn't have to ask the same question
- Cross-currency journal? → Don't use `/journals` — use
  `/banktransactions` with `transaction_type: deposit | transfer_fund`

---

## 8. References (live, not mirrored)

- API root: `https://www.zohoapis.com/books/v3` (swap `.com` for your
  region)
- Public API docs: <https://www.zoho.com/books/api/v3/introduction/#overview>
- OpenAPI spec: <https://www.zoho.com/books/api/v3/openapi-all.zip>
- OAuth scope reference: <https://www.zoho.com/books/api/v3/oauth/#scopes>
- API console: <https://api-console.zoho.com>

---

## Appendix A — Minimal Python client (starter)

A single-file starter you can drop in as `zoho_books.py` and grow.
Stores tokens in `./data/access-token.json` (gitignore it),
client-id/secret/refresh-token in env vars or a secret store of your
choosing.

```python
"""Minimal Zoho Books v3 client.

Env vars (or replace with your secret store of choice):
  ZB_CLIENT_ID
  ZB_CLIENT_SECRET
  ZB_REFRESH_TOKEN          # set after first grant exchange
  ZB_DC=com                 # com | eu | in | com.au

Usage:
  api = ZohoBooks.from_env()
  api.organizations()
  api.get("/expenses", params={"organization_id": ORG})
  api.post("/banktransactions", json_body={...},
           params={"organization_id": ORG})
"""
from __future__ import annotations

import json
import os
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Optional

import httpx

DC = os.environ.get("ZB_DC", "com")
ACCOUNTS = f"https://accounts.zoho.{DC}"
API_ROOT = f"https://www.zohoapis.{DC}/books/v3"
TOKEN_URL = f"{ACCOUNTS}/oauth/v2/token"
SCOPE = "ZohoBooks.fullaccess.all"

DATA_DIR = Path("./data")
TOKEN_FILE = DATA_DIR / "access-token.json"
EXPIRY_MARGIN_S = 60


@dataclass
class TokenBundle:
    access_token: str
    refresh_token: Optional[str]
    expires_at: float

    def is_expired(self) -> bool:
        return time.time() >= (self.expires_at - EXPIRY_MARGIN_S)


def _save(b: TokenBundle) -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    TOKEN_FILE.write_text(json.dumps({
        "access_token": b.access_token,
        "refresh_token": b.refresh_token,
        "expires_at": b.expires_at,
    }, indent=2) + "\n")
    try:
        os.chmod(TOKEN_FILE, 0o600)
    except OSError:
        pass


def _load() -> Optional[TokenBundle]:
    if not TOKEN_FILE.exists():
        return None
    d = json.loads(TOKEN_FILE.read_text())
    return TokenBundle(
        access_token=d["access_token"],
        refresh_token=d.get("refresh_token"),
        expires_at=float(d["expires_at"]),
    )


class ZohoBooks:
    def __init__(self, *, client_id: str, client_secret: str,
                 tokens: Optional[TokenBundle] = None,
                 timeout: float = 30.0):
        self.client_id = client_id
        self.client_secret = client_secret
        self.tokens = tokens
        self._http = httpx.Client(timeout=timeout)

    @classmethod
    def from_env(cls) -> "ZohoBooks":
        cid = os.environ["ZB_CLIENT_ID"]
        csec = os.environ["ZB_CLIENT_SECRET"]
        tokens = _load()
        if tokens is None and os.environ.get("ZB_REFRESH_TOKEN"):
            tokens = TokenBundle(
                access_token="",
                refresh_token=os.environ["ZB_REFRESH_TOKEN"],
                expires_at=0.0,
            )
        return cls(client_id=cid, client_secret=csec, tokens=tokens)

    # ---- token lifecycle ----
    def exchange_grant(self, code: str) -> TokenBundle:
        r = self._http.post(TOKEN_URL, params={
            "grant_type": "authorization_code",
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "code": code,
        })
        r.raise_for_status()
        p = r.json()
        if "access_token" not in p:
            raise RuntimeError(f"Token exchange failed: {p}")
        self.tokens = TokenBundle(
            access_token=p["access_token"],
            refresh_token=p.get("refresh_token"),
            expires_at=time.time() + int(p.get("expires_in", 3600)),
        )
        _save(self.tokens)
        return self.tokens

    def refresh(self) -> TokenBundle:
        if not self.tokens or not self.tokens.refresh_token:
            raise RuntimeError("No refresh token; run exchange_grant first.")
        r = self._http.post(TOKEN_URL, params={
            "grant_type": "refresh_token",
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "refresh_token": self.tokens.refresh_token,
        })
        r.raise_for_status()
        p = r.json()
        if "access_token" not in p:
            raise RuntimeError(f"Refresh failed: {p}")
        self.tokens = TokenBundle(
            access_token=p["access_token"],
            refresh_token=p.get("refresh_token") or self.tokens.refresh_token,
            expires_at=time.time() + int(p.get("expires_in", 3600)),
        )
        _save(self.tokens)
        return self.tokens

    def ensure_access_token(self) -> str:
        if not self.tokens:
            raise RuntimeError("No tokens; run exchange_grant first.")
        if not self.tokens.access_token or self.tokens.is_expired():
            self.refresh()
        return self.tokens.access_token

    # ---- HTTP ----
    def request(self, method: str, path: str, *,
                params: Optional[dict] = None,
                json_body: Any = None,
                **kwargs) -> httpx.Response:
        token = self.ensure_access_token()
        url = path if path.startswith("http") else f"{API_ROOT}{'' if path.startswith('/') else '/'}{path}"
        headers = kwargs.pop("headers", {}) or {}
        headers.setdefault("Authorization", f"Zoho-oauthtoken {token}")
        if json_body is not None and method.upper() in ("POST", "PUT"):
            kwargs.setdefault("data", {"JSONString": json.dumps(json_body)})
        return self._http.request(method, url, params=params,
                                  headers=headers, **kwargs)

    def get(self, path: str, **kw) -> Any:
        r = self.request("GET", path, **kw); r.raise_for_status(); return r.json()
    def post(self, path: str, **kw) -> Any:
        r = self.request("POST", path, **kw); r.raise_for_status(); return r.json()
    def put(self, path: str, **kw) -> Any:
        r = self.request("PUT", path, **kw); r.raise_for_status(); return r.json()
    def delete(self, path: str, **kw) -> Any:
        r = self.request("DELETE", path, **kw); r.raise_for_status(); return r.json()

    def organizations(self) -> dict:
        return self.get("/organizations")
```

## Appendix B — Minimal CLI shim (Click)

Add a CLI on top of the client so day-to-day calls become one line:

```python
#!/usr/bin/env python3
"""zb — generic Zoho Books CLI.

Usage:
  zb get    <path> [-q key=value ...]
  zb post   <path> --body '<json>' [-q key=value ...]
  zb put    <path> --body '<json>' [-q key=value ...]
  zb delete <path> [-q key=value ...]
  zb exchange-grant
  zb refresh
"""
import json
import os
import sys
import getpass
import click
from zoho_books import ZohoBooks, _load, TokenBundle  # adjust import


def _api() -> ZohoBooks:
    api = ZohoBooks.from_env()
    if "ZB_ORG_ID" not in os.environ:
        click.echo("warn: ZB_ORG_ID not set; pass -q organization_id=...", err=True)
    return api


def _kv(pairs):
    out = {}
    for p in pairs or []:
        k, _, v = p.partition("=")
        out[k] = v
    if "ZB_ORG_ID" in os.environ:
        out.setdefault("organization_id", os.environ["ZB_ORG_ID"])
    return out


@click.group()
def cli(): ...


@cli.command("exchange-grant")
def exchange_grant():
    code = getpass.getpass("Grant code: ").strip()
    api = ZohoBooks(client_id=os.environ["ZB_CLIENT_ID"],
                    client_secret=os.environ["ZB_CLIENT_SECRET"])
    bundle = api.exchange_grant(code)
    click.echo(f"Saved tokens. Refresh token: {bundle.refresh_token!r}")
    click.echo("→ store the refresh token in your secret store now.")


@cli.command("refresh")
def refresh_cmd():
    api = ZohoBooks.from_env()
    api.refresh()
    click.echo("Refreshed.")


@cli.command("get")
@click.argument("path")
@click.option("-q", "query", multiple=True)
def get_cmd(path, query):
    click.echo(json.dumps(_api().get(path, params=_kv(query)), indent=2))


def _write(method):
    @click.argument("path")
    @click.option("--body", required=method in ("post", "put"))
    @click.option("-q", "query", multiple=True)
    @click.option("--yes", is_flag=True, help="skip confirmation")
    def _cmd(path, body, query, yes):
        params = _kv(query)
        json_body = json.loads(body) if body else None
        click.echo(f"{method.upper()} {path}")
        click.echo(f"  params: {params}")
        if json_body is not None:
            click.echo(f"  body:   {json.dumps(json_body, indent=2)}")
        if not yes and not click.confirm("Proceed?", default=False):
            sys.exit(1)
        fn = getattr(_api(), method)
        click.echo(json.dumps(fn(path, params=params, json_body=json_body), indent=2))
    return _cmd

cli.command("post")(_write("post"))
cli.command("put")(_write("put"))
cli.command("delete")(_write("delete"))


if __name__ == "__main__":
    cli()
```

Symlink this onto your `PATH` as `zb`:

```bash
ln -s "$(pwd)/zb.py" ~/.local/bin/zb && chmod +x ~/.local/bin/zb
```

Now the patterns above (`zb get /banktransactions -q account_id=…`)
work verbatim.
