# NAS `expose.sh` Watchdog `flock` & Concurrency Fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix `docs/runbooks/2026-08-24-qmt-nas-expose.sh` so `open` immediately releases the `flock` mutex upon return, the watchdog inherits neither the lock fd nor any lock bypass marker, per-token registration/heartbeat/adoption files eliminate unguarded handoff & shared-PID overwrite gaps, single-open byte-aware NUL-safe state validation (with explicit space-separator & `<=18`-digit checks) fails closed across all production readers and every no-owner / `arm()` failure path (with pre-fork `SIGHUP`-immune detached `EMERGENCY` retries gated by a `verified_open` stamp so retries never abandon a failed `renew`), watchdog-initiated closures revalidate live adopted ownership under the mutex before resetting Serve, and `selftest` + Linux CI tests verify real `dash` + `util-linux flock` behavior without touching `/etc/cron.d` or NAS state.

**Architecture:**
1. **Direct descriptor-mode `flock` (no env bypass):** Replace the `EXPOSE_LOCK_HELD=1 flock ... "$SELF" "$@"` re-exec wrapper (`:409-426`) with `exec 9>>"$LOCKFILE"; flock -w "$LOCK_WAIT" -E 99 9`, owned directly by the mutating shell and its synchronous in-flight child (`timeout`/`docker`). Remove `EXPOSE_LOCK_HELD=1` bypass completely.
2. **Per-token watchdog files, `verified_open` handoff stamp, and pre-fork `SIGHUP`-immune fail-closed closure:**
   - Add top-level `CLOSE_LOOP_FAIL_LIMIT=120` (patched to `2` in tests).
   - `proc_starttime()` strips `(comm)` (`sub(/^.*\) /, "")`), rejects `Z`/`X` states, and returns `$20` (kernel starttime).
   - Eliminate shared `$PIDFILE` (`watchdog.pid`) completely. All per-generation metadata files are scoped strictly by `<tok>`:
     - `pidfile_for() { printf '%s/pid.%s' "$STATE_DIR" "$1"; }` -> `"<PID> <tok> <starttime>"` (atomic write via `.tmp.$$` + `mv -f`)
     - `hbfile_for() { printf '%s/heartbeat.%s' "$STATE_DIR" "$1"; }` -> `"<epoch>"` (atomic write via `.tmp.$$` + `mv -f`)
     - `adoptfile_for() { printf '%s/adopted.%s' "$STATE_DIR" "$1"; }` -> created ONLY after candidate observes `read_wd_state` matching `_t = "$MYTOK"`
     - `VERIFIED_OPEN="$STATE_DIR/verified_open"` -> atomically updated (`"$(new_token) $_ST"`) ONLY at the end of `open` (`:525`) AFTER both `serve_json_is_expected` AND `watchdog_owns_state` pass.
   - Add `watchdog_owns_token "$_want_tok"` checking `read_state_snapshot`, `$_ST = "$_want_tok"`, matching non-zombie `(PID, starttime, _ST)` in `pid.<_ST>`, fresh `heartbeat.<_ST>`, AND `[ -f "$STATE_DIR/adopted.<_ST>" ]`. `watchdog_owns_state()` delegates to `read_state_snapshot && watchdog_owns_token "$_ST"`.
   - Add `read_verified_open_baseline()`, `spawn_emergency_close_retry()`, and `fail_closed_without_watchdog()`:
     - `read_verified_open_baseline()` uses `python3` (already required at `:143`), `os.lstat`, `stat.S_ISREG`, `O_NOFOLLOW`, **binary read** (`"rb"`) `<= 128` bytes, exact LF (`b"\n"`) check, ASCII strict decode, and `re.fullmatch(r"[0-9]+-[0-9]+ [0-9]+-[0-9]+", body, flags=re.ASCII)` so symlinks (including dangling symlinks), lookup failures (`EACCES`, `ENOTDIR`, `EIO`), CRLF/bare-CR terminators, and malformed records (e.g. `"garbage tok1\n"`, extra spaces/lines/NULs) are rejected as `"UNREADABLE"`, returning `"ABSENT"` ONLY when `lstat` raises `FileNotFoundError` inside an existing parent directory:
       ```sh
       read_verified_open_baseline() {
           python3 -c '
       import os, re, stat, sys
       p = sys.argv[1]
       try:
           st = os.lstat(p)
       except FileNotFoundError:
           print("ABSENT" if os.path.isdir(os.path.dirname(p) or ".") else "UNREADABLE")
           sys.exit(0)
       except Exception:
           print("UNREADABLE")
           sys.exit(0)
       if not stat.S_ISREG(st.st_mode):
           print("UNREADABLE")
           sys.exit(0)
       try:
           fd = os.open(p, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
           with os.fdopen(fd, "rb") as f:
               raw = f.read(129)
           if len(raw) > 128 or not raw.endswith(b"\n"):
               print("UNREADABLE")
           else:
               body = raw[:-1].decode("ascii", "strict")
               print(body if re.fullmatch(r"[0-9]+-[0-9]+ [0-9]+-[0-9]+", body, flags=re.ASCII) else "UNREADABLE")
       except Exception:
           print("UNREADABLE")
       ' "$VERIFIED_OPEN" 2>/dev/null || printf '%s\n' "UNREADABLE"
       }
       ```
     - `spawn_emergency_close_retry()` sets `_prev_vo=$(read_verified_open_baseline)` (fallback `"UNREADABLE"` if empty) and launches the detached `EMERGENCY` retry worker inside a pre-fork `trap '' HUP` wrapper (so `SIG_IGN` for `SIGHUP` is inherited across both `fork()` and `exec()`, eliminating any pre-`nohup` HUP race without mutating the parent shell's `HUP` disposition):
       `( trap '' HUP; ( exec 9>&-; unset EXPOSE_LOCK_HELD; exec nohup sh -c 'trap "" HUP; SELF="$1"; POLL="$2"; PREV_VO="$3"; while : ; do "$SELF" close-loop 30 EMERGENCY "$PREV_VO"; _rc=$?; [ "$_rc" -eq 0 ] || [ "$_rc" -eq 10 ] && exit 0; sleep "$POLL"; done' _ "$SELF" "$POLL" "$_prev_vo" ) </dev/null >/dev/null 2>&1 & )`
     - `fail_closed_without_watchdog()` runs `close_loop "$CLOSE_LOOP_FAIL_LIMIT"` synchronously first; if it returns non-zero, it calls `spawn_emergency_close_retry` and returns `1`.
   - Route **ALL** no-owner bounded-close fallbacks through `fail_closed_without_watchdog()` / `spawn_emergency_close_retry()`:
     - `expire_to_watchdog()` (`:337`) -> `fail_closed_without_watchdog`
     - `open` `WATCHDOG_LOST` (`:518`) -> `fail_closed_without_watchdog`
     - `renew` all 5 failure branches (`:567, :573, :581, :592, :598`) -> in unsafe-Serve branches (`:567, :573`), also best-effort expire `$STATE` (`write_state "$(now)" "$_tok" || true`) before calling `fail_closed_without_watchdog`
     - `close` (`:606`) -> run `close_loop "$CLOSE_LOOP_FAIL_LIMIT"`; if it fails, best-effort expire `$STATE` (`if read_state_snapshot && watchdog_owns_token "$_ST"; then write_state "$(now)" "$_ST" || true; fi`) AND **always** call `spawn_emergency_close_retry` before exiting `1` (so a queued `renew` extending `tok1` cannot cancel a failed manual `close`).
   - `arm()`:
     - **Reuse path**: if `watchdog_owns_state` already holds (`_reuse_tok=$_ST`), run `write_state "$(( $(now) + _secs ))" "$_reuse_tok"` AND `watchdog_owns_token "$_reuse_tok"`; if either fails, fall through to fresh candidate spawn.
     - **Fresh spawn**: spawn candidate inside `( trap '' HUP; ( exec 9>&-; unset EXPOSE_LOCK_HELD; exec nohup sh -c '...' _ ... ) </dev/null >/dev/null 2>&1 & )`. Candidate writes directly to `pid.<tok2>` and `heartbeat.<tok2>` and waits in a **lock-serialized startup handshake** (`flock -n 8` + `$STATE` check before abandoning).
     - **Candidate registration failure**: if `! watchdog_owns_state`, call `fail_closed_without_watchdog`, then return `1` (otherwise preserve healthy predecessor and return `1`).
     - **`write_state` failure branch**: explicitly check `if ! write_state "$(( $(now) + _secs ))" "$_tok"; then`; if `! watchdog_owns_state`, call `fail_closed_without_watchdog`, then return `1` (otherwise preserve healthy predecessor and return `1`).
     - **Candidate-specific post-commit adoption check**: poll up to 5s checking **`watchdog_owns_token "$_tok"`** (strictly matching candidate `$_tok`, never accepting a recovered predecessor!). If it fails, call `fail_closed_without_watchdog` (unless `watchdog_owns_state` holds for a valid adopted owner), then return `1`.
   - `cleanup_pidfile()` (`trap cleanup_pidfile EXIT`) deletes ONLY its own generation's `pid.<MYTOK>`, `pid.<MYTOK>.tmp.$$`, `heartbeat.<MYTOK>`, `heartbeat.<MYTOK>.tmp.$$`, and `adopted.<MYTOK>`.
   - **Heartbeat isolation in `close_loop()`:** `close_loop <limit> [<hb_tok>]` refreshes `heartbeat.<_hb_tok>` **ONLY** when explicitly passed `$_hb_tok` by the requesting watchdog (`close-loop <lim> <wd_tok> <reason>`); it NEVER refreshes a heartbeat for a token read from `$STATE`.
3. **Single-open byte-aware NUL-safe state validation (`read_state_snapshot` / `read_wd_state`):**
   Ordered exact checks in both `read_state_snapshot()` and watchdog `read_wd_state()`:
   1. `_snap=$(LC_ALL=C tr '\0' '\1' < "$STATE" 2>/dev/null && printf 'X') || return 1`
   2. Require exact trailing `"${_nl}X"` and strip it: `case "$_snap" in *"${_nl}X") _snap=${_snap%"${_nl}X"} ;; *) return 1 ;; esac`
   3. **Require space separator BEFORE splitting** (so `"1234567890"` cannot become both `_d` and `_t`): `case "$_snap" in *" "*) ;; *) return 1 ;; esac`
   4. Split `_d=${_snap%% *}` and `_t=${_snap#* }`.
   5. Validate `_d`: `case "$_d" in ''|*[!0-9]*|0?*) return 1 ;; esac`, `[ "${#_d}" -le 18 ]`, and `[ "$_d" -ge 0 ] 2>/dev/null`.
   6. Validate `_t`: `case "$_t" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac` (blocks `\1`/NUL, second space, newlines, tabs, control bytes).
   Routes **ALL** production `$STATE` readers through `read_state_snapshot()`: `watchdog_owns_state()`, `close_loop()`, `expire_to_watchdog()`, `status`, `renew`, `arm()`, and `close-loop`. Raw `state_deadline()` / `state_token()` remain used ONLY by `selftest`'s R10 `cut` trap check (`:666, :669, :681`).
4. **Under-lock revalidation in `close-loop <lim> [<wd_tok> <reason>]`:**
   - Without `<wd_tok>`: runs `close_loop "$_lim"`.
   - With `_wd_tok = "EMERGENCY"` (`<reason>` holds `_prev_vo`): under fd `9` `flock`, if `$_prev_vo` is empty, `"ABSENT"`, or `"UNREADABLE"`, **NEVER** exit `10` (keep retrying until Serve is confirmed `No serve config` — treating `ABSENT` as strictly non-retirable prevents a deleted-then-restored old `$VERIFIED_OPEN` from retiring retries while unsafe Serve remains open). Otherwise (`[ -n "$_prev_vo" ] && [ "$_prev_vo" != "ABSENT" ] && [ "$_prev_vo" != "UNREADABLE" ]`), read `_cur_vo=$(read_verified_open_baseline)`, split `_vo_tok=${_cur_vo#* }`, and retire (`exit 10`) **ONLY IF** `[ -n "$_cur_vo" ] && [ "$_cur_vo" != "ABSENT" ] && [ "$_cur_vo" != "UNREADABLE" ] && [ "$_cur_vo" != "$_prev_vo" ] && [ "$_vo_tok" != "$_cur_vo" ] && [ -n "$_vo_tok" ]` AND `watchdog_owns_token "$_vo_tok"` returns `0` (proving a *subsequent* `open` succeeded after the failure, so an unchanged prior watchdog with a future deadline after a failed `renew` can never retire `EMERGENCY`!). Otherwise run `close_loop "$_lim"`.
   - With watchdog `<wd_tok>`: under fd `9` `flock`, if `$STATE` has a newer token AND `watchdog_owns_state` passes (live non-zombie adopted successor), exit `10`; if newer token fails `watchdog_owns_state`, log `WATCHDOG_SUCCESSOR_DEAD_CLOSING` and enter `close_loop "$_lim" "$_wd_tok"`; if same token was renewed to future deadline, log `WATCHDOG_RENEWED_WHILE_WAITING` and exit `11`; if missing/malformed, verify `No serve config` -> exit `0` or enter `close_loop "$_lim" "$_wd_tok"`.

**Tech Stack:** POSIX `/bin/sh` (`dash` on Debian 12 bookworm), `util-linux` `flock` (descriptor mode), Linux `/proc/<pid>/stat`, `/proc/<pid>/fd`, `/proc/<pid>/environ`, `os.pidfd_open` / `signal.pidfd_send_signal`, Python 3.11 + `pytest`.

**Spec / Requirements Reference:**
- Defect record: `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md` (`:443`, `:474`, `:607`)
- Confirmed Track D task requirements (workflow/safety invariants & parallel track isolation)

**Workflow & Review Routing Classification:**
- **Workflow Routing V1.0.0:** **W2 (Standard)** — clear root cause and bounded scope on a security- and concurrency-critical operational script guarding a zero-auth Tailscale Serve endpoint (requires formal plan + Independent Plan Review + TDD/implementation + `verification-before-completion` + Independent Pre-PR Review).
- **Review Routing V1.7.1:** **L3 (Flagship)** for both Plan Review and Pre-PR Review (critical concurrency locking and security boundary of zero-auth network exposure).

## Global Constraints

- **POSIX `/bin/sh` (`dash`) compatibility:** Target runtime is fnOS Debian 12 bookworm (`dash` + `util-linux flock`); no bash-only syntax.
- **Direct lock ownership & lifetime:** Mutating commands directly hold fd `9` on `$LOCKFILE` across synchronous in-flight mutations (`timeout`/`docker`); if the shell receives `SIGTERM`, the lock remains held until the orphaned synchronous child finishes and releases immediately once that child exits. Watchdog closes fd `9` (`exec 9>&-`) before `exec` and `open` releases the lock on return.
- **No `EXPOSE_LOCK_HELD` env bypass:** Presetting `EXPOSE_LOCK_HELD=1` cannot skip `flock`.
- **Per-token registration, heartbeat isolation, candidate-specific adoption, `verified_open` gating & pre-fork `SIGHUP`-immune fail-closed closure:** Candidate writes only to `pid.<tok>` and `heartbeat.<tok>`; `arm()` commits `$STATE` atomically, explicitly checks `write_state` failure, verifies candidate-specific `watchdog_owns_token "$_tok"`, and calls `fail_closed_without_watchdog()` whenever `arm()` fails without a healthy predecessor; all no-owner bounded-close fallbacks (`expire_to_watchdog()`, `open` `WATCHDOG_LOST`, `renew` failure paths, and `close` without healthy watchdog) invoke `fail_closed_without_watchdog()` / `spawn_emergency_close_retry()` (with `trap '' HUP` installed *before* `fork()` + `nohup` + `exec 9>&-` + `unset EXPOSE_LOCK_HELD`). `EMERGENCY` retries retire (`10`) ONLY when a subsequent `verified_open` stamp + `watchdog_owns_token` proves a later `open` succeeded. `close_loop()` refreshes `heartbeat.<_hb_tok>` only when explicitly passed `$_hb_tok` (never a token read from `$STATE`).
- **Single-open byte-aware state validation:** All production readers use `read_state_snapshot()` / `read_wd_state()` (`LC_ALL=C tr '\0' '\1'`, exact single trailing newline, explicit space separator before split, `<= 18`-digit deadline, `[A-Za-z0-9._-]+` token); malformed state fails closed (`state-lost` in watchdog, `WATCHDOG_STATE_MALFORMED` in `status`).
- **Quiesced Locked Atomic Upgrade Cutover (legacy watchdog & queued wrapper hazard):** Replacing `expose.sh` in-place while a legacy watchdog (holding the inherited flock fd) or a queued legacy `flock` wrapper is active would cause `close-loop 0` to wait forever on the old lock (since the updated script removes `EXPOSE_LOCK_HELD=1`). Document this mandatory cutover procedure in **both** this plan and `docs/runbooks/2026-08-24-qmt-nas-expose.sh` header comments:
  1. Pause all human, cron, and automated callers of `expose.sh`.
  2. Verify via `ps`/`pgrep` that BOTH any legacy watchdog process (`.expose-state/watchdog.pid` / `sh -c ...`) AND all queued legacy `flock ... expose.sh` wrapper processes have drained and exited (terminating any stuck legacy watchdog and running `tailscale serve reset` until `No serve config` if needed).
  3. Stage the new script beside the target (`2026-08-24-qmt-nas-expose.sh.new`, `chmod +x`).
  4. Hold `/tmp/kline-trainer-expose.lock` via `flock -w 30 /tmp/kline-trainer-expose.lock sh -c '...'` **across BOTH** final verification (no legacy watchdog or wrapper process present + `No serve config`) **AND** atomic `mv -f 2026-08-24-qmt-nas-expose.sh.new 2026-08-24-qmt-nas-expose.sh`, then resume callers.
- **Zero-skip Linux CI & no live `/etc/cron.d` / NAS access:** Neither `selftest` nor pytest reads `/etc/cron.d/sysstat`, real Tailscale Serve, or runs `expose.sh` directly from its repo path. On Linux (`ubuntu-latest` CI and Debian 12 Docker), missing `flock` or `/proc` fails loudly (0 skips).
- **Parallel track isolation:** Touch ONLY `docs/superpowers/plans/2026-12-01-nas-expose-watchdog-flock.md`, `docs/runbooks/2026-08-24-qmt-nas-expose.sh`, and `backend/tests/test_nas_expose_watchdog_flock.py`.

## Review Focus

1. **Pre-fork `SIGHUP` protection & gated pre-`nohup` test:** `spawn_emergency_close_retry()` and `arm()` install `trap '' HUP` *before* `&` inside a subshell wrapper; `test_arm_close_give_up_spawns_background_retry_until_closed` gates the retry child inside `tmp_path/bin/nohup` *before* `/usr/bin/nohup` runs, sends `os.killpg(..., SIGHUP)` while paused there, then releases and confirms Serve closes.
2. **`verified_open` gating on failed `renew` (`EMERGENCY` vs live old watchdog):** `test_renew_unsafe_serve_give_up_spawns_retry_with_live_watchdog` keeps original watchdog `tok1` alive with future deadline `now + 300`, forces unsafe Serve + `serve reset` failure during `renew 600`, proves `EMERGENCY` retry does NOT retire for unchanged `tok1`, and closes Serve immediately when `docker` recovers.
3. **Gated malformed-state assertions (no `status` vs watchdog race):** Every malformed-state test arms `flock` pre-acquire gate (`gate_close_loop_before_lock`) *before* writing malformed `$STATE`, asserts `status` prints `WATCHDOG_STATE_MALFORMED` deterministically, asserts watchdog's gated cmdline explicitly requested `state-lost` (NOT `superseded`), then releases gate and verifies Serve closure.
4. **Strict post-commit crash test ordering & complete `arm()` fail-closed coverage:** `test_interrupted_reopen_after_commit_before_adoption_fails_closed` gates BOTH `gate_state_commit` and `gate_cand_handshake` until both are reached, releases ONLY commit, `SIGKILL`s gen-2 `open` while candidate stays parked unadopted, and verifies gen-1 `superseded` closes Serve; tests also cover `nohup` failure, `write_state` failure, `WATCHDOG_LOST`, and 19-digit `9000000000000000000` rejection.
5. **Quiesced caller-draining upgrade cutover & portable `selftest`:** `expose.sh` header comments carry the exact caller-paused, wrapper-drained, locked atomic cutover procedure; `selftest` explicitly redirects all 6 config lines (`LOG`, `LOCKFILE`, `LOCK_WAIT`, `CLOSE_LOOP_FAIL_LIMIT`, `POLL`, `BOOT_GUARD_FILE`), generates temp boot-guard + scoped `stat` stub, and fails on Linux if `flock` or `/proc` is absent.

---

### Task 1: Write deterministic TDD regression test suite (`backend/tests/test_nas_expose_watchdog_flock.py`)

**Files:**
- Create: `backend/tests/test_nas_expose_watchdog_flock.py`
- Reference: `docs/runbooks/2026-08-24-qmt-nas-expose.sh`

**Interfaces:**
- Produces: `backend/tests/test_nas_expose_watchdog_flock.py`, copying `docs/runbooks/2026-08-24-qmt-nas-expose.sh` (or optional test-only `EXPOSE_TEST_SCRIPT_OVERRIDE` `/tmp` copy for Stage 2 Red and mutation checks) to `tmp_path/expose.sh`, unconditionally replacing the 5 existing top-level lines (`LOG`, `LOCKFILE`, `LOCK_WAIT=2`, `POLL=1`, `BOOT_GUARD_FILE`, asserting exact-once matches), and replacing `CLOSE_LOOP_FAIL_LIMIT=120` -> `CLOSE_LOOP_FAIL_LIMIT=2` when present OR legacy `close_loop 120` -> `close_loop 2` when `CLOSE_LOOP_FAIL_LIMIT=120` is absent (while dedicated `test_close_loop_fail_limit_default_is_120` enforces the production default `CLOSE_LOOP_FAIL_LIMIT=120`).

- [ ] **Step 1: Write the failing test suite in `backend/tests/test_nas_expose_watchdog_flock.py`**

Include:
- `test_expose_script_posix_sh_syntax`: runs `/bin/sh -n` (and `/bin/dash -n` when present) on `docs/runbooks/2026-08-24-qmt-nas-expose.sh`.
- `test_close_loop_fail_limit_default_is_120`: asserts `CLOSE_LOOP_FAIL_LIMIT=120` is present in `docs/runbooks/2026-08-24-qmt-nas-expose.sh`.
- Linux-only behavioral suite (`@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")`):
  - Fixture asserts `os.path.realpath("/bin/sh").endswith("/dash")`, `shutil.which("flock")`, and `Path("/proc/self/stat").is_file()`; installs stateful `docker` stub (with barrier and fail-reset hooks), scoped `stat` stub (with optional gate hook on `boot-guard`), transparent `flock` observer/gate wrapper (records `/proc/$PPID/cmdline` before gating when armed, including per-attempt `gate_close_loop_per_attempt` with `reached_close_loop_<N>` / `release_close_loop_<N>`), optional `mv` gate (only when armed for `$STATE`), and optional `sleep` / `nohup` gate/fail wrapper; provides `os.pidfd_open` + `(PID, starttime)` + zombie (`Z`) aware wait & teardown helpers (including cleaning up any detached `EMERGENCY` loop).
  - `test_open_releases_flock_and_watchdog_has_no_lock_fd_or_env`: `open 300` -> `EXPOSE_OK`; collect all three checks into a `failures` list before asserting (so Stage 1 Red does not mask the 2nd/3rd observations): `flock -n <LOCKFILE> true` exits `0`; `/proc/<wdpid>/fd/*` has no fd resolving to `<LOCKFILE>`; `/proc/<wdpid>/environ` has no `EXPOSE_LOCK_HELD`.
  - `test_close_succeeds_during_active_open_window`: `open 300` then `close` -> rc `0`, `CLOSE_OK`, Serve closed, `$STATE` removed, watchdog exits.
  - `test_renew_succeeds_during_active_open_window`: `open 300` then `renew 600` -> rc `0`, `RENEW_OK`, deadline strictly increased, same watchdog PID & token.
  - `test_boot_close_succeeds_during_active_open_window`: `open 300` then `boot-close` -> rc `0`, Serve closed, `$STATE` removed.
  - `test_open_failure_releases_lock_and_watchdog_closes_endpoint`: arm `flock` pre-acquire gate on `close-loop` and make `docker serve --bg` write Serve state then exit `1`; `open 300` exits `1`; probe `flock -n` while watchdog is gated before lock acquisition (assert rc `0`); release `flock` gate -> watchdog closes Serve and exits.
  - `test_arm_failure_without_healthy_predecessor_closes_open_endpoint`: with Serve open and no healthy watchdog, configure `nohup` stub to exit `1`, run `open 300` -> `open` exits `1` AND synchronously closed Serve (`No serve config`).
  - `test_arm_write_state_failure_without_predecessor_closes_open_endpoint`: with Serve open and no healthy watchdog, configure `mv` stub to fail specifically when target is `$STATE` (`write_state` fails), run `open 300` -> `open` exits `1` AND synchronously closed Serve (`No serve config`).
  - `test_arm_close_give_up_spawns_background_retry_until_closed`: with Serve open and no healthy watchdog, configure `nohup` stub to fail `arm()`'s watchdog launch, gate the `EMERGENCY` retry child inside `tmp_path/bin/nohup` (`gate_nohup_retry` BEFORE `/usr/bin/nohup` runs), and configure `docker serve reset` to fail initially (`CLOSE_LOOP_FAIL_LIMIT=2` gives up); launch `open 300` in `start_new_session=True` -> exits `1` promptly, logs `ARM_CLOSE_RETRY_BG`; wait for `reached_nohup_retry` (proving retry child is paused *before* `nohup`), send `os.killpg(pgid, signal.SIGHUP)`, release `gate_nohup_retry`, and clear `docker serve reset` failure -> verify retry worker survived pre-`nohup` `SIGHUP`, closed Serve (`No serve config`), and exited cleanly.
  - `test_open_watchdog_lost_give_up_spawns_background_retry_until_closed`: gate `docker serve status --json` after `arm()` succeeds during `open 300`, kill the armed watchdog before releasing `serve status --json`, configure `docker serve reset` to fail initially; release `serve status --json` -> `open` hits `WATCHDOG_LOST`, logs `ARM_CLOSE_RETRY_BG`, exits `1`; send `SIGHUP` to calling session/process group; clear `docker serve reset` failure -> verify `EMERGENCY` retry worker survived `SIGHUP`, closed Serve (`No serve config`), and exited cleanly.
  - `test_renew_unsafe_serve_give_up_spawns_retry_with_live_watchdog`: `open 300` (original watchdog `tok1` alive with future deadline `now + 300`), mutate stub `docker` to return unsafe funnel JSON + fail `serve reset` initially + make `mv` on `$STATE` fail (so `tok1` keeps its future deadline `now + 300` and stays alive), run `renew 600` (fails `RENEW_REFUSED`, logs `ARM_CLOSE_RETRY_BG`, spawns `EMERGENCY` retry) -> wait for at least one `EMERGENCY` `close-loop` attempt while `tok1` is alive with future deadline (asserting `EMERGENCY` did NOT exit `10`!) -> clear `serve reset` failure -> verify `EMERGENCY` closes Serve (`No serve config`) and exits cleanly without waiting 300s.
  - `test_emergency_retry_unreadable_verified_open_baseline_never_retires_early`: exercises FOUR recovery/malformed/restoration subcases with `tok1` alive at `now + 300`, unsafe Serve, failing `serve reset`, and `mv` blocked on `$STATE`: (a) inject one-shot `PermissionError(EACCES)` during `read_verified_open_baseline()` followed by recovery returning the same old stamp; (b) replace `$VERIFIED_OPEN` with a **dangling symlink** pointing to a missing target during `renew 600` failure, then write the same old stamp to the symlink target path; (c) run each malformed payload (`b"garbage <tok1>\n"`, different-stamp CRLF `b"999999999-999 <tok1>\r\n"`, and different-stamp bare CR `b"999999999-999 <tok1>\r"`) in a **fresh isolated sub-environment with its own fresh gated `EMERGENCY` invocation** via per-attempt gating (`gate_close_loop_per_attempt` armed **BEFORE** failing `renew 600` with valid baseline `<vo1> <tok1>`): wait for `reached_close_loop_1`, overwrite `$VERIFIED_OPEN` with that payload, record `log_pos`, write `release_close_loop_1` while `serve reset` still fails, wait for `reached_close_loop_2` (proving Attempt 1 completed without exiting `10`), assert a fresh `CLOSE_RETRY` appeared after `log_pos` (and no `EMERGENCY_SUPERSEDED`), then disarm gate & clear `serve reset` failure and release `release_close_loop_2` -> Serve closes (`No serve config`) and `EMERGENCY` exits cleanly before full teardown; (d) **absent-baseline restoration**: in a fresh isolated sub-environment with `tok1` alive at `now + 300` and `gate_close_loop_per_attempt` armed, delete `$VERIFIED_OPEN` (`ABSENT`) right before failing `renew 600`, wait for `reached_close_loop_1`, restore the old valid `<vo1> <tok1>` record to `$VERIFIED_OPEN`, record `log_pos`, write `release_close_loop_1`, wait for `reached_close_loop_2`, assert a fresh `CLOSE_RETRY` appeared after `log_pos` (and no `EMERGENCY_SUPERSEDED`), then disarm gate, clear `serve reset` failure, release `release_close_loop_2` -> Serve closes (`No serve config`) and `EMERGENCY` exits cleanly.
  - `test_manual_close_give_up_followed_by_queued_renew_still_closes`: `open 300` (live `tok1` at `now + 300`), fail `serve reset` initially + gate `serve reset` so `close` holds fd `9`, queue `renew 600` waiting on fd `9` behind `close` (observed via `flock` observer), arm `gate_close_loop_before_lock` (gating BOTH watchdog `close-loop` and `EMERGENCY` `close-loop` before real `/usr/bin/flock`) BEFORE releasing `close`'s `serve reset` gate, release `serve reset` gate (still failing past `CLOSE_LOOP_FAIL_LIMIT=2`) -> `close` exits `1` and spawns `EMERGENCY` -> queued `renew 600` deterministically acquires fd `9` first, extends `tok1` to `now + 600`, and exits `0` (`RENEW_OK`) -> ONLY THEN release `gate_close_loop_before_lock` and clear `serve reset` failure -> verify `EMERGENCY` ignores the renewed future deadline and closes Serve (`No serve config`) immediately!
  - `test_watchdog_close_loop_serializes_through_flock_not_bypassing`: `open 300`, acquire `fcntl.flock(fd, LOCK_EX | LOCK_NB)` externally, expire `$STATE` (`now - 1` + token), wait until `WATCHDOG_KEEPS_TRYING` + `rc=99` appear in log -> assert `serve reset` count == `0` and watchdog alive -> release external lock -> watchdog closes Serve, removes `$STATE`, exits cleanly.
  - `test_watchdog_state_lost_retries_after_lock_timeout`: `open 300`, acquire `LOCK_EX | LOCK_NB` externally, delete `$STATE`, wait until `WATCHDOG_KEEPS_TRYING` + `rc=99` logged -> assert `serve reset` count == `0` and watchdog alive -> release lock -> watchdog closes Serve and exits cleanly.
  - Gated malformed-state & `status` tests (all arm `gate_close_loop_before_lock` BEFORE writing malformed `$STATE`, assert `status` outputs `WATCHDOG_STATE_MALFORMED` + `WATCHDOG_OWNERSHIP_LOST` with exit `0` and zero stderr arithmetic error, assert watchdog's gated cmdline explicitly passed `state-lost` NOT `superseded`, then release gate and assert Serve closes and `$STATE` removed):
    - `test_watchdog_malformed_state_deadline_only_fails_closed`: `"1234567890\n"`
    - `test_watchdog_malformed_state_nonnumeric_deadline_fails_closed`: `"notanumber <MYTOK>\n"`
    - `test_watchdog_malformed_state_overflow_deadline_fails_closed`: BOTH `"9000000000000000000 <MYTOK>\n"` (19-digit signed-64-bit) AND `"99999999999999999999999999999 <MYTOK>\n"` (>64-bit)
    - `test_watchdog_malformed_state_extra_record_fails_closed`: `"<future> <MYTOK>\nextra-line"`
    - `test_watchdog_malformed_state_trailing_nul_fails_closed`: BOTH `b"<future> <MYTOK>\n\x00"` AND `b"<future> <MYTOK>\x00\n"`
  - `test_watchdog_revalidates_renew_under_lock_without_closing`: `open 300` (`tok1`), gate `renew 600` inside `serve status --json` (holding fd `9`), arm `flock` observer for `close-loop` (`tok1`), expire `$STATE` (`now - 1` + `tok1`), wait until `flock` observer proves watchdog's `close-loop` reached the lock boundary, release `renew` barrier -> `RENEW_OK`, Serve remains open (`serve reset` count == `0`), `WATCHDOG_RENEWED_WHILE_WAITING` logged, watchdog stays alive.
  - `test_watchdog_revalidates_reopen_under_lock_without_clobbering_new_generation`: `open 300` (gen-1, `tok1`), gate gen-2 `open 300` BEFORE commit via `stat` barrier in `boot_guard_installed` (gen-2 holds fd `9`, has NOT touched `$STATE` yet), remove `adopted.<tok1>` and expire `$STATE` (`now - 1` + `tok1`), wait for `flock` observer to prove gen-1's **`expired`** request (`close-loop 0 tok1 expired`) is waiting at fd `9` behind gen-2, release gen-2 barrier -> gen-2 registers `pid.<tok2>`, commits `tok2`, writes `adopted.<tok2>`, prints `EXPOSE_OK`; gen-1 enters under lock, observes adopted `tok2`, logs `WATCHDOG_SUPERSEDED`, exits `10` without calling `serve reset` and without deleting `pid.<tok2>`.
  - `test_interrupted_reopen_between_registration_and_commit_preserves_gen1`: `open 300` (gen-1, `tok1`), remove `adopted.<tok1>` so gen-2 spawns a new candidate, arm `mv` barrier right before `write_state` commits `$STATE` (after candidate wrote `pid.<tok2>` and `heartbeat.<tok2>`), launch gen-2 `open 300`, wait until `mv` gate reached, **kill and reap BOTH gen-2 `open` AND the gated `mv` child without executing the rename**, assert `$STATE` still holds `tok1` and `pid.<tok1>` untouched, restore `adopted.<tok1>` before running `renew 600` -> `RENEW_OK`, candidate gen-2 exits cleanly after seeing `$STATE != tok2` under `flock -n 8` and cleans `pid.<tok2>`/`heartbeat.<tok2>`, gen-1 remains authoritative.
  - `test_interrupted_reopen_after_commit_before_adoption_fails_closed`: `open 300` (gen-1, `tok1`), remove `adopted.<tok1>`, arm BOTH `mv` commit gate (`gate_state_commit`) AND candidate `sleep` handshake gate (`gate_cand_handshake`), launch gen-2 `open 300`, wait until **BOTH** `reached_cand_handshake` (candidate wrote `pid.<tok2>` & `heartbeat.<tok2>`, saw `$STATE` on `tok1`, parked at `sleep`) AND `reached_state_commit` exist, release ONLY `gate_state_commit` (`$STATE = tok2`) while keeping `gate_cand_handshake` held, wait until `$STATE` contains `tok2`, then `SIGKILL` gen-2 `open` while candidate remains parked (alive, non-zombie, valid `pid.<tok2>`, fresh `heartbeat.<tok2>`, NO `adopted.<tok2>`). Keep `$STATE` on `tok2`; observe gen-1's **`superseded`** request (`close-loop 0 tok1 superseded`) execute under fd `9` -> assert `watchdog_owns_token(tok2)` / `watchdog_owns_state` fails due to missing `adopted.<tok2>`, gen-1 logs `WATCHDOG_SUCCESSOR_DEAD_CLOSING`, closes Serve (`No serve config`), and removes `$STATE`. Also verify zombie (`Z`) PID rejection in `proc_starttime()` via `status`.
  - `test_concurrent_mutating_commands_and_env_bypass_blocked_with_99`: acquire `LOCK_EX | LOCK_NB` externally -> `open 300`, `renew 300`, `close`, `close-loop 10`, `boot-close`, AND `EXPOSE_LOCK_HELD=1 expose.sh close` ALL exit `99` with `LOCK_TIMEOUT`.
  - `test_targeted_sigterm_prevents_overlap_until_inflight_exits`: start `close` holding fd `9` paused inside gated `docker serve reset`, send `SIGTERM` to `close` shell PID alone and wait for shell exit; assert while orphaned `serve reset` is still gated that `flock -n` STILL fails (rc `1`) and concurrent `open 300` exits `99` (`LOCK_TIMEOUT`); release `serve reset` barrier -> `flock -n` succeeds immediately once in-flight child exits.
  - `test_selftest_passes_on_linux_without_skipping`: run `/bin/sh <temp_copy> selftest` from `backend/` -> exits `0`, prints `SELFTEST_PASS`, includes all 4 perm `  pass  ` checks and all lock/watchdog `  pass  ` checks, and prints zero `  skip  ` lines.

- [ ] **Step 2: Stage 1 TDD Red verification in Debian 12 Docker from `backend/`**

- **Stage 1 Red (unmodified `docs/runbooks/2026-08-24-qmt-nas-expose.sh`):** Run `python3 -m pytest tests/test_nas_expose_watchdog_flock.py -k "open_releases_flock or close_succeeds or renew_succeeds or boot_close_succeeds or concurrent_mutating or close_loop_fail_limit" -v -rs` inside Debian container (`/bin/sh -> dash`). *(Excludes legacy `selftest` so `/etc/cron.d/sysstat` on the container is never probed.)* Expected: FAIL fast (no hang thanks to `LOCK_EX | LOCK_NB`) proving the original script reproduces the exact root defects (`flock -n` non-zero, lock fd in `/proc/<pid>/fd`, `EXPOSE_LOCK_HELD=1` in `/proc/<pid>/environ`, `close`/`renew`/`boot-close` rc `99` `LOCK_TIMEOUT`, and missing `CLOSE_LOOP_FAIL_LIMIT=120`).
- *(Note: Feature-specific Red / failure-mode proof for `spawn_emergency_close_retry`, `verified_open`, under-lock revalidation, and single-open state parsing runs in Task 3 Step 2 via targeted ablations on `/tmp` copies that preserve each test's prerequisites.)*

---

### Task 2: Implement descriptor-mode `flock`, per-token registration, `verified_open` gating, `SIGHUP`-immune fail-closed closure, and under-lock revalidation in `docs/runbooks/2026-08-24-qmt-nas-expose.sh`

**Files:**
- Modify: `docs/runbooks/2026-08-24-qmt-nas-expose.sh:1-46,70-128,290-427,516-617`

**Interfaces:**
- Documents quiesced caller-drained locked atomic upgrade cutover in header comments; adds `CLOSE_LOOP_FAIL_LIMIT=120` and `VERIFIED_OPEN`; replaces `PIDFILE`/`HEARTBEAT` globals with `pidfile_for`, `hbfile_for`, `adoptfile_for`; adds `read_state_snapshot()` setting `_SD` and `_ST`, zombie-rejecting `proc_starttime()`, `watchdog_owns_token()`, `spawn_emergency_close_retry()`, `fail_closed_without_watchdog()`, `close_loop <秒|0> [<hb_tok>]`, and extends `close-loop <秒|0> [<令牌> <原因>]` (exit `10` = valid adopted live successor superseded / emergency superseded after later `verified_open`, exit `11` = renewed to future deadline); replaces `EXPOSE_LOCK_HELD` re-exec wrapper with fd `9` `flock`.

- [ ] **Step 1: Document quiesced locked upgrade cutover, add `CLOSE_LOOP_FAIL_LIMIT` / `VERIFIED_OPEN` & per-token helpers, `proc_starttime()`, `read_state_snapshot()`, `watchdog_owns_token()`, and route all production readers (`:1-46, :70-128, :290-340, :516-601`)**

Keep `state_deadline()` / `state_token()` intact ONLY for `selftest` `cut 陷阱自检`. Add `CLOSE_LOOP_FAIL_LIMIT=120`, `VERIFIED_OPEN="$STATE_DIR/verified_open"`, `pidfile_for`, `hbfile_for`, `adoptfile_for`, and `pid_of <tok>` / `pid_token <tok>` / `pid_starttime <tok>`. Update `proc_starttime()` with `sub(/^.*\) /, ""); if ($1 == "Z" || $1 == "X") exit 1; print $20`. Add single-open byte-aware `read_state_snapshot()` (`LC_ALL=C tr '\0' '\1'`, exact trailing `"${_nl}X"`, explicit `case "$_snap" in *" "*)` check before splitting, `<= 18`-digit deadline, `[A-Za-z0-9._-]+` token). Add `watchdog_owns_token "$_want_tok"` and delegate `watchdog_owns_state()` to `read_state_snapshot && watchdog_owns_token "$_ST"`. Route `close_loop()`, `expire_to_watchdog()`, `status`, `renew`, `arm()`, and `close-loop` through `read_state_snapshot()` / `$_SD` / `$_ST`. In `close_loop <limit> [<hb_tok>]`, refresh `"$(hbfile_for "$_hb_tok")"` ONLY when `$_hb_tok` is non-empty (never using `$_tok0` from `$STATE`). At the end of `open` (`:525`, after `serve_json_is_expected` AND `watchdog_owns_state`), atomically write `"$(new_token) $_ST"` to `"$VERIFIED_OPEN"`.

- [ ] **Step 2: Replace the lock wrapper (`:409-426`) with direct fd `9` `flock` and remove `EXPOSE_LOCK_HELD` bypass**

Use `exec 9>>"$LOCKFILE"` + `flock -w "$LOCK_WAIT" -E 99 9`, exiting `99` (`LOCK_TIMEOUT`) on timeout or non-zero (`LOCK_ERROR`) on other lock errors.

- [ ] **Step 3: Implement `spawn_emergency_close_retry()`, `fail_closed_without_watchdog()`, staged adoption-verified & fail-closed `arm()` (`:349-407`), `cleanup_pidfile()`, and under-lock `close-loop` revalidation (`:613-617`)**

- Implement `read_verified_open_baseline()` (via `python3` errno check distinguishing `FileNotFoundError` in an existing parent dir from `PermissionError`/`OSError`/`UNREADABLE`), `spawn_emergency_close_retry()` (installing `trap '' HUP` before `&` inside a subshell wrapper, passing `"$_prev_vo"`, closing fd `9`, clearing `EXPOSE_LOCK_HELD`, invoking `nohup sh -c 'trap "" HUP; ...'`), and `fail_closed_without_watchdog()`. Route `expire_to_watchdog()`, `open` `WATCHDOG_LOST` (`:518`), `renew` failure paths (`:567,573,581,592,598`, with best-effort `write_state "$(now)" "$_tok" || true` on `:567,573`), and `close` (`:606`, best-effort expiring `$STATE` AND always calling `spawn_emergency_close_retry` on failure) through them.
- In `arm()`:
  - Reuse path: if `watchdog_owns_state` holds (`_reuse_tok=$_ST`), run `write_state ... "$_reuse_tok"` AND `watchdog_owns_token "$_reuse_tok"`; if either fails, fall through to fresh candidate spawn.
  - Spawn candidate via `( trap '' HUP; ( exec 9>&-; unset EXPOSE_LOCK_HELD; exec nohup sh -c '...' _ "$STATE" "$LOG" "$POLL" "$STATE_DIR" "$SELF" "$_tok" "$TS_CTR" "$LOCKFILE" ) </dev/null >/dev/null 2>&1 & )`. Candidate uses lock-serialized startup handshake (`flock -n 8` + `$STATE` check before abandoning), writes `adopted.<MYTOK>` upon seeing `$_t = "$MYTOK"`, cleans ONLY its own generation's files in `trap cleanup_pidfile EXIT`, validates `$STATE` via `read_wd_state()`, and routes expiry / missing-or-malformed state / token mismatch through `request_locked_close` -> `"$SELF" close-loop 0 "$MYTOK" "$reason"`.
  - Candidate registration failure: if `! watchdog_owns_state`, run `fail_closed_without_watchdog`, then return `1`.
  - Explicit `write_state` failure branch: `if ! write_state ... "$_tok"; then` -> if `! watchdog_owns_state`, run `fail_closed_without_watchdog`, then return `1`.
  - Candidate-specific adoption wait: poll up to 5s checking **`watchdog_owns_token "$_tok"`** (strictly matching `$_tok`). If it fails, run `fail_closed_without_watchdog` (unless `watchdog_owns_state` holds), then return `1`.
- In `close-loop`: under fd `9` `flock`, handle manual mode (no `<wd_tok>`), `EMERGENCY` mode (`_cur_vo=$(read_verified_open_baseline)`; `10` ONLY if `[ -n "$_prev_vo" ] && [ "$_prev_vo" != "ABSENT" ] && [ "$_prev_vo" != "UNREADABLE" ] && [ -n "$_cur_vo" ] && [ "$_cur_vo" != "ABSENT" ] && [ "$_cur_vo" != "UNREADABLE" ] && [ "$_cur_vo" != "$_prev_vo" ] && [ "$_vo_tok" != "$_cur_vo" ] && [ -n "$_vo_tok" ]` AND `watchdog_owns_token "$_vo_tok"`, else `close_loop "$_lim"`), and watchdog `<wd_tok>` mode (`10` if live adopted successor owns `$STATE`, `WATCHDOG_SUCCESSOR_DEAD_CLOSING` + `close_loop "$_lim" "$_wd_tok"` if successor fails `watchdog_owns_state`, `11` if renewed to future deadline, `0` if state lost & `No serve config`, else `close_loop "$_lim" "$_wd_tok"`).

- [ ] **Step 4: Run behavioral pytest tests in Debian Docker**

Run: `python3 -m pytest tests/test_nas_expose_watchdog_flock.py -v -rs -k "not selftest"`
Expected: All 28 behavioral non-selftest tests (plus `test_close_loop_fail_limit_default_is_120`) PASS with 0 skipped.

---

### Task 3: Make `selftest` portable & cron-isolated and add lock/watchdog isolation checks

**Files:**
- Modify: `docs/runbooks/2026-08-24-qmt-nas-expose.sh:688-715`

**Interfaces:**
- Replaces live `/etc/cron.d/sysstat` probe with isolated temp fixtures + scoped `stat` stub; appends lock-release and watchdog-isolation checks with hard Linux prerequisite checks.

- [ ] **Step 1: Replace `:688-713` and add lock/watchdog isolation self-check in `selftest`**

- Replace `守卫文件属主/权限判据自检` with `$_ptd=$(mktemp -d /tmp/kline-guard-perm-selftest.XXXXXX)`, `trap 'rm -rf "$_ptd"' EXIT`, 4 probe files inside `$_ptd`, and scoped `$_ptd/bin/stat` stub (`root 644` pass, `nobody 644` reject, `root 664` reject, `root 646` reject). Zero `/etc/cron.d` access, zero root assumptions.
- Add `互斥锁释放与看门狗隔离自检`: fails (never skips) on Linux if `flock` or `/proc/$$/stat` is absent (`skip` only on non-Linux); explicitly patches and `grep -q`-verifies all 6 config lines (`LOG`, `LOCKFILE`, `LOCK_WAIT=2`, `CLOSE_LOOP_FAIL_LIMIT=2`, `POLL=1`, `BOOT_GUARD_FILE`) in `$_td/expose-test.sh`, creates `$_td/boot-guard` with exact `boot_guard_content`, uses scoped `$_td/bin/stat` and `$_td/bin/docker` (column-0 `EOF` delimiters), verifies `EXPOSE_LOCK_HELD=1 $_td/expose-test.sh open 300` -> `flock -n "$_td/expose.lock" true` exits `0` -> `/proc/$_wdpid/fd` has no fd to `$_td/expose.lock` and `/proc/$_wdpid/environ` has no `EXPOSE_LOCK_HELD=` -> `$_td/expose-test.sh close` exits `0` (`CLOSE_OK`), with `(PID, non-zombie starttime)`-validated cleanup `trap`.

- [ ] **Step 2: Run full verification in Debian Docker and local macOS**

1. `/bin/dash -n docs/runbooks/2026-08-24-qmt-nas-expose.sh` and `sh -n docs/runbooks/2026-08-24-qmt-nas-expose.sh`.
2. In Debian Docker from `backend/`: `python3 -m pytest tests/test_nas_expose_watchdog_flock.py -v -rs` -> all 30 tests PASS, 0 skipped.
3. In Debian Docker: run copied `/tmp/expose-selftest.sh selftest` under `/bin/dash` as **both `root` and `nobody` (non-root)** -> `SELFTEST_PASS`, 0 skipped.
4. Targeted ablations on `/tmp` copies via `EXPOSE_TEST_SCRIPT_OVERRIDE` (without modifying repo, preserving each test's prerequisites):
   - Ablation 1 (lock-only copy: basic fd-9 `flock` + `exec 9>&-`, without `spawn_emergency_close_retry`/`verified_open`): `test_arm_close_give_up_spawns_background_retry_until_closed` fails asserting `ARM_CLOSE_RETRY_BG` / Serve closed.
   - Ablation 2 (remove `exec 9>&-` in `arm()`): `test_open_releases_flock_and_watchdog_has_no_lock_fd_or_env` and `test_close_succeeds_during_active_open_window` fail on `flock -n` / `/proc/<pid>/fd` / rc `99`.
   - Ablation 3 (remove under-lock revalidation in `close-loop`): `test_watchdog_revalidates_renew_under_lock_without_closing` and `test_watchdog_revalidates_reopen_under_lock_without_clobbering_new_generation` fail on unexpected `serve reset` / Serve closed.
   - Ablation 4 (revert `read_state_snapshot` + `read_wd_state` with direct superseded exit to `cut -f2`): `test_watchdog_malformed_state_deadline_only_fails_closed` fails on `WATCHDOG_STATE_MALFORMED` / `WATCHDOG_SUPERSEDED`.
   - Ablation 5 (weaken `read_verified_open_baseline` to text mode `"r"` by replacing `"rb"` -> `"r", encoding="ascii", errors="strict"`, `b"\n"` -> `"\n"`, and `raw[:-1].decode("ascii", "strict")` -> `raw[:-1]`): Python universal newlines normalizes CRLF -> LF, so `test_emergency_retry_unreadable_verified_open_baseline_never_retires_early` fails on the different-stamp CRLF subcase (`EMERGENCY` exits `10` instead of logging `CLOSE_RETRY` and closing Serve).
5. On macOS: run `pytest backend/tests/test_nas_expose_watchdog_flock.py backend/tests/test_deployment_source_texts.py backend/tests/test_frozen_contract_texts.py backend/tests/test_backend_tests_workflow_runs_on_every_pr.py -v` and confirm `git status` shows only the 3 allowed files and no `docs/runbooks/.expose-state`.

- [ ] **Step 3: Commit implementation and tests**

```bash
git add docs/runbooks/2026-08-24-qmt-nas-expose.sh backend/tests/test_nas_expose_watchdog_flock.py
git commit -m "fix(nas): use descriptor-mode flock, per-token adoption handoff, and SIGHUP-immune fail-closed closure"
```

---

## Independent Plan Review Record (`review-routing` §5)

```text
Review: Plan Review / docs/superpowers/plans/2026-12-01-nas-expose-watchdog-flock.md (Round 16)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (--tools read,grep,glob)
Runtime observed: provider=openai-codex, model=gpt-6.2-sol, effort=not independently observable (requested high), stopReason=stop, tools=[read, grep], exit=0
Reason: Security- and concurrency-critical lock + zero-auth Tailscale Serve guard script requiring highest review tier (L3)
Outcome: PASS
Rounds: 16 / 16 / 6 (user-authorized extension)
Failed invocations: none in Round 16 (earlier quota reset was authorized by user before resumption)
Fallback / escalation: none
Budget extensions: User-authorized extension past 6-round hard limit through Round 16 to resolve all concurrency/handshake/verification plan defects
Unresolved blockers: none
```
