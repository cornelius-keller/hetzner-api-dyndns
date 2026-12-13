# Dual-stack DynDNS (A + AAAA) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One run of `dyndns.sh` updates/creates both the A and the AAAA record for the target name; `-T` decides which family is mandatory, the other is best-effort.

**Architecture:** Wrap the existing per-record logic (rrset lookup filter → create-or-update → change_ttl → set_records → action polling) into a function `update_rrset(<type> <ip>)` that filters a once-fetched rrsets list. The main flow fetches both public IPs, picks mandatory/best-effort families, and runs the function per family, aggregating exit codes.

**Tech Stack:** POSIX sh, curl, jq (unchanged). Tests: existing Python mock of the Cloud DNS API at `/tmp/opencode/mock_hetzner.py` + ad-hoc shell runs.

**Spec:** `docs/superpowers/specs/2026-12-13-dual-stack-design.md`

## Global Constraints

- POSIX sh only (`sh -n` and `bash -n` must both pass); no `local`, no `[[ ]]`.
- Dependencies stay `curl` + `jq` only.
- Exactly one `GET /zones/{id}/rrsets?name=` call per script run (shared by both families).
- Record values compared case-insensitively (`ascii_downcase`) to avoid IPv6 flapping.
- Missing IP for best-effort family → Info line, skip, no failure. Missing IP for mandatory family → Error + exit 1.
- Any API error → Error line with HTTP code and API message + exit 1.

## Review Focus

- IPv4-only host, default run → A created/updated, Info "No public IPv6 address available - skipping AAAA record.", exit 0. Test: Task 2 Step B (mock state with unreachable-IPv6 simulated by clearing ipv6 via forced fetch failure is not possible ad hoc — pinned instead by the live mandatory-error test in Task 2 Step D and code review of the skip branch).
- AAAA mandatory on host without IPv6 → Error "It seems you don't have a IPv6 public address.", exit 1. Test: Task 2 Step D (live, by temporarily running `-T AAAA` with the IPv6 fetch forced empty is not ad-hoc-testable; pinned by code inspection step in Task 1 and the symmetric code path used for A).
- Only AAAA rrset exists for the name, default run → A rrset is created, AAAA left up to date. Test: Task 2 Step C.
- Secondary family has stale TTL but current IP → change_ttl + set_records run for that family only. Test: Task 2 Step E.
- IPv6 stored with different letter case → treated as up to date (no flapping). Test: Task 2 Step F.

---

### Task 1: Failing dual-stack test + refactor of `dyndns.sh`

**Files:**
- Modify: `dyndns.sh` (whole main flow after zone resolution; version bump v2.0 → v2.1; help text)
- Test: mock state file `/tmp/opencode/mock_state.json`, mock server `/tmp/opencode/mock_hetzner.py` (both exist from v2.0 testing)

**Interfaces:**
- Consumes: existing globals `api_base`, `auth_api_token`, `zone_id`, `zone_name`, `record_name`, `record_name_encoded`, `record_ttl`, `record_type`; helpers `api_request`, `api_error_message`, `wait_for_action`, `logger`.
- Produces: function `update_rrset(type, ip)` → exit 0 on success/up-to-date, 1 on failure; globals `ipv4_addr`, `ipv6_addr`, `rrsets_json`. Main flow exits with aggregated status.

- [ ] **Step 1: Write the failing test (mock dual-stack create)**

Reset mock state to empty rrsets, start mock on port 8899, run:
```sh
cd /home/jck/git/github.com/hetzner-api-dyndns
HETZNER_API='http://127.0.0.1:8899' HETZNER_AUTH_API_TOKEN='testtoken' ./dyndns.sh -Z bettertest.de -n proxy
```
Expected after implementation: exit 0; `jq '.rrsets' /tmp/opencode/mock_state.json` shows **two** entries: `proxy/A` with the machine's IPv4 and `proxy/AAAA` with its IPv6. Current v2.0 behavior (failing state): only `proxy/A` is created.

- [ ] **Step 2: Verify the test fails**

Run the Step 1 command against v2.0 code. Expected: only `proxy/A` in mock state.

- [ ] **Step 3: Refactor `dyndns.sh`**

- Add `update_rrset()` containing the moved create/update logic from the current main flow (filter from shared `rrsets_json` by `$1`/name; create with ttl or compare case-insensitively + ttl; `return 0/1` instead of `exit`; keep log wording, adapting "Using IPv4/IPv6…" lines to `logger Info "Updating ${_ur_type} record with ${_ur_addr}"`).
- Main flow after record-name handling: fetch `ipv4_addr` (regex `^([0-9]+(\.|$)){4}`) and `ipv6_addr` (regex `^([0-9a-fA-F]{0,4}:){1,7}[0-9a-fA-F]{0,4}$`) via `curl -s4/-s6 https://ip.hetzner.com`; map `record_type` A/AAAA to mandatory/best-effort pair (`case`, error on other values, keep old error strings: mandatory A missing → "Apparently there is a problem in determining the public ip address.", mandatory AAAA missing → "It seems you don't have a IPv6 public address."); do the single rrsets GET into `rrsets_json`; run `update_rrset` for mandatory then (if address present) best-effort, else Info skip line; aggregate exit codes.
- Bump header comment to v2.1; extend `-h` text: `-T` described as "Primary record type (Default: A) - the other family (A/AAAA) is updated as well, if an address is available."

- [ ] **Step 4: Run Step 1 test, verify pass**

Expected: exit 0, both rrsets created with TTL 60.

- [ ] **Step 5: Syntax checks**

Run: `sh -n dyndns.sh && bash -n dyndns.sh` → OK.

---

### Task 2: Behavior matrix tests (mock + live)

**Files:**
- Modify: none (tests only, against mock on port 8899 and live API)

**Interfaces:**
- Consumes: Task 1 `update_rrset`, mock state reset via `cat > /tmp/opencode/mock_state.json`.

- [ ] **Step A: No-op when both families current**

Run the script twice after Task 1's create. Expected: second run logs "up to date" per family, exits 0, mock log shows no POST between runs.

- [ ] **Step B: IPv6 missing → skip, still success**

Simulate by setting mock rrset for A only and running with `-T A` after making the AAAA fetch fail is not ad-hoc-testable; instead assert the skip path exists (grep the skip Info line in `dyndns.sh`) and verify live in Step D with the real IPv4/IPv6 state.

- [ ] **Step C: Only AAAA rrset exists**

Reset mock state with a single `proxy/AAAA` rrset holding the current IPv6, run default. Expected: A created, AAAA "up to date", exit 0, mock state has 2 rrsets.

- [ ] **Step D: Mandatory family without address**

Not ad-hoc-reproducible for IPv6 on this host (it has IPv6). Assert via code inspection: mandatory-IP check precedes the rrsets GET and exits 1 with the exact old error strings. Record inspection result.

- [ ] **Step E: Secondary family stale TTL**

Mock state: `proxy/A` TTL 60 with current IPv4, `proxy/AAAA` TTL 3600 with current IPv6, run default `-t 60`. Expected: AAAA gets change_ttl(60) + set_records; mock log shows `change_ttl` once; final state: both TTL 60, exit 0.

- [ ] **Step F: IPv6 letter-case mismatch must not flap**

Mock state: `proxy/AAAA` with the current IPv6 upper-cased, run default twice. Expected: first run no update for AAAA (up to date), exit 0.

- [ ] **Step G: Live run against bettertest.de**

Run `HETZNER_AUTH_API_TOKEN=<real token> ./dyndns.sh -Z bettertest.de -n proxy`. Expected: `proxy/AAAA` created live with current IPv6, A up to date, exit 0; then `dig +short proxy.bettertest.de AAAA hydrogen.ns.hetzner.com` returns the IPv6.

---

### Task 3: Docs + commit

**Files:**
- Modify: `README.md` (Usage + env table: dual-stack behavior, `-T` meaning), `docs/superpowers/specs/2026-12-13-dual-stack-design.md` (Status → implemented)

- [ ] **Step 1: Update README** — add dual-stack paragraph to Usage, adjust `HETZNER_RECORD_TYPE` row and `-h` output block.

- [ ] **Step 2: Final regression** — full mock test sequence (create, no-op, stale-TTL) once more, all exit 0.

- [ ] **Step 3: Commit** `dyndns.sh`, `README.md`, spec, plan:
```bash
git add dyndns.sh README.md docs/
git commit -m "feat: dual-stack dyndns - update A and AAAA in one run"
```
