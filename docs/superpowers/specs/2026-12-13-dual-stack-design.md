# Dual-stack DynDNS (A + AAAA) — short design

Date: 2026-12-13
Status: implemented (v2.1)

## Intent & why

`dyndns.sh` should keep **both** address families of a record current in a
single run: the A record (IPv4) and — when the machine has a public IPv6
address — the AAAA record, same name and TTL. This removes the need to run
the script twice with different `-T` values.

## Goals

- One run updates/creates A and AAAA for the same record name.
- Missing address for a family → info line, skip that family (no failure).
- Missing address for the **mandatory** family → error + exit 1 (old behavior).
- Any API failure → error + exit 1.
- Same env vars and flags; `-T` keeps a meaning (below).

## Non-goals / anti-goals

- No other record types (CNAME, MX, …) — DynDNS needs A/AAAA only.
- No multiple-IP handling (one value per family, like v1/v2 today).
- No new CLI flags.

## Approaches considered

1. **Symmetric dual-stack (picked)** — `-T` sets which family is mandatory;
   the other family is updated whenever its address is available.
   Trade-off: `-T AAAA` also sets A, which differs from v2.0 semantics but
   is predictable ("the script keeps both records current").
2. *A-primary + AAAA bonus* — literal reading: only default/A runs add AAAA;
   `-T AAAA` stays exclusive. Rejected: asymmetric, surprising.
3. *New flags `-4`/`-6`* — more CLI surface, no benefit over option 1.

## Decided

- `-T A` (default): A mandatory, AAAA best-effort. `-T AAAA`: AAAA mandatory,
  A best-effort. `-T` anything else: error (unchanged).
- AAAA record is **created** if missing (same create-if-missing rule as A).
- Both families share one `GET /zones/{id}/rrsets?name=` call (rate limits).
- Same TTL for both families (`record_ttl`, default 60).
- Version bump to v2.1; README updated.

## Constraints

- POSIX sh, only `curl` + `jq` (unchanged).
- New Hetzner Cloud DNS API semantics (async actions, polling) unchanged.

## Left to the builder

- Exact log-line wording; order of IPv4/IPv6 fetch; internal function shape.
