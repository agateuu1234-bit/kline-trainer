from __future__ import annotations

import errno
import json
import os
import pwd
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest


REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "docs" / "runbooks" / "2026-08-24-qmt-nas-expose.sh"

SAFE_SERVE_JSON = json.dumps(
    {
        "TCP": {"443": {"HTTPS": True}},
        "Web": {
            "fnos.tail9dc815.ts.net:443": {
                "Handlers": {"/": {"Proxy": "http://127.0.0.1:8010"}}
            }
        },
    }
)

UNSAFE_FUNNEL_JSON = json.dumps(
    {
        "TCP": {"443": {"HTTPS": True}},
        "Web": {
            "fnos.tail9dc815.ts.net:443": {
                "Handlers": {"/": {"Proxy": "http://127.0.0.1:8010"}}
            }
        },
        "AllowFunnel": {"fnos.tail9dc815.ts.net:443": True},
    }
)


def _system_which(name: str) -> str:
    sys_path = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    found = shutil.which(name, path=sys_path)
    assert found, f"required system binary missing: {name}"
    return found


def _proc_stat_fields(pid: int) -> tuple[str, str] | None:
    """Return (state_char, starttime) for Linux /proc/<pid>/stat, or None."""
    try:
        raw = Path(f"/proc/{pid}/stat").read_text(encoding="ascii", errors="replace")
    except OSError:
        return None
    idx = raw.rfind(")")
    if idx < 0:
        return None
    rest = raw[idx + 2 :].split()
    if len(rest) < 20:
        return None
    return rest[0], rest[19]


def _wait_until(pred, timeout: float = 10.0, interval: float = 0.02, desc: str = "condition"):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        last = pred()
        if last:
            return last
        time.sleep(interval)
    raise AssertionError(f"Timed out after {timeout}s waiting for {desc}; last={last!r}")


def _send_signal_verified(pid: int, starttime: str, sig: int) -> None:
    """Send signal only if (pid, starttime) still matches, preferring pidfd."""
    info = _proc_stat_fields(pid)
    if info is None or info[1] != starttime:
        return
    if hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal"):
        try:
            pidfd = os.pidfd_open(pid, 0)
        except OSError:
            pidfd = -1
        if pidfd >= 0:
            try:
                info2 = _proc_stat_fields(pid)
                if info2 is not None and info2[1] == starttime:
                    signal.pidfd_send_signal(pidfd, sig)
                return
            except OSError:
                return
            finally:
                os.close(pidfd)
    try:
        info2 = _proc_stat_fields(pid)
        if info2 is not None and info2[1] == starttime:
            os.kill(pid, sig)
    except OSError:
        pass


def _wait_pid_gone(pid: int, starttime: str, timeout: float = 8.0) -> None:
    def gone() -> bool:
        info = _proc_stat_fields(pid)
        return info is None or info[1] != starttime or info[0] in ("Z", "X")

    _wait_until(gone, timeout=timeout, desc=f"pid {pid} ({starttime}) exit")


def _replace_exact_line(text: str, pattern: str, replacement: str) -> str:
    new_text, count = re.subn(pattern, replacement, text, flags=re.MULTILINE)
    assert count == 1, f"Expected exact-once match for {pattern!r}, got {count}"
    return new_text


def _patch_script_for_test(src_path: Path, dst_path: Path, base_dir: Path) -> None:
    text = src_path.read_text(encoding="utf-8")
    text = _replace_exact_line(text, r"^LOG=.*$", f"LOG={base_dir / 'expose.log'}")
    text = _replace_exact_line(text, r"^LOCKFILE=.*$", f"LOCKFILE={base_dir / 'expose.lock'}")
    text = _replace_exact_line(text, r"^LOCK_WAIT=120$", "LOCK_WAIT=2")
    text = _replace_exact_line(text, r"^POLL=5$", "POLL=1")
    text = _replace_exact_line(
        text,
        r"^BOOT_GUARD_FILE=/etc/cron\.d/kline-trainer-boot-guard$",
        f"BOOT_GUARD_FILE={base_dir / 'boot-guard'}",
    )
    if re.search(r"^CLOSE_LOOP_FAIL_LIMIT=120$", text, flags=re.MULTILINE):
        text = _replace_exact_line(
            text, r"^CLOSE_LOOP_FAIL_LIMIT=120$", "CLOSE_LOOP_FAIL_LIMIT=2"
        )
    else:
        text, n = re.subn(r"\bclose_loop 120\b", "close_loop 2", text)
        assert n >= 1, "Expected CLOSE_LOOP_FAIL_LIMIT=120 or legacy close_loop 120"
    dst_path.write_text(text, encoding="utf-8")
    dst_path.chmod(0o755)


def _write_exec_script(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


class ExposeTestEnv:
    def __init__(self, base_dir: Path):
        self.base_dir = base_dir
        self.base_dir.mkdir(parents=True, exist_ok=True)
        self.bin_dir = base_dir / "bin"
        self.ctrl_dir = base_dir / "ctrl"
        self.bin_dir.mkdir(exist_ok=True)
        self.ctrl_dir.mkdir(exist_ok=True)

        self.script = base_dir / "expose.sh"
        self.state_dir = base_dir / ".expose-state"
        self.state_file = self.state_dir / "deadline"
        self.verified_open_file = self.state_dir / "verified_open"
        self.log_file = base_dir / "expose.log"
        self.lock_file = base_dir / "expose.lock"
        self.boot_guard = base_dir / "boot-guard"
        self.serve_state = self.ctrl_dir / "serve_state.json"

        src = Path(os.environ.get("EXPOSE_TEST_SCRIPT_OVERRIDE") or str(SCRIPT_PATH))
        _patch_script_for_test(src, self.script, base_dir)

        user = pwd.getpwuid(os.getuid()).pw_name
        self.boot_guard.write_text(
            "PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin\n"
            f"@reboot {user} {self.script} boot-close >>{self.log_file} 2>&1\n",
            encoding="utf-8",
        )
        self.boot_guard.chmod(0o644)

        self._install_stubs()
        self._tracked_children: list[subprocess.Popen] = []

    def _install_stubs(self) -> None:
        real_stat = _system_which("stat")
        real_flock = _system_which("flock")
        real_mv = _system_which("mv")
        real_nohup = _system_which("nohup")
        real_sleep = _system_which("sleep")

        _write_exec_script(
            self.bin_dir / "docker",
            f"""#!/usr/bin/env python3
import os, pathlib, sys, time

ctrl = pathlib.Path({str(self.ctrl_dir)!r})
serve_file = pathlib.Path({str(self.serve_state)!r})
safe_json = {SAFE_SERVE_JSON!r}

args = sys.argv[1:]
# Expected: exec -i tailscale tailscale <subcmd...>
if len(args) >= 4 and args[0] == "exec" and args[3] == "tailscale":
    sub = args[4:]
else:
    sub = args

if sub[:1] == ["version"]:
    sys.exit(0)

if sub[:2] == ["serve", "--bg"]:
    if (ctrl / "fail_serve_bg_after_write").exists():
        serve_file.write_text(safe_json, encoding="utf-8")
        print("SERVE_BG_FORCED_FAIL", file=sys.stderr)
        sys.exit(1)
    serve_file.write_text(safe_json, encoding="utf-8")
    print("Serve started")
    sys.exit(0)

if sub[:2] == ["serve", "status"]:
    is_json = sub[:3] == ["serve", "status", "--json"]
    if is_json:
        gate = ctrl / "gate_serve_status"
        if gate.exists():
            (ctrl / "reached_serve_status").write_text(
                f"{{os.getpid()}} {{os.getppid()}}\\n", encoding="utf-8"
            )
            while gate.exists():
                time.sleep(0.02)
    if (ctrl / "fail_serve_status").exists():
        print("SERVE_STATUS_FAIL", file=sys.stderr)
        sys.exit(1)
    err_ov = ctrl / "serve_status_stderr_override"
    if err_ov.exists():
        sys.stderr.write(err_ov.read_text(encoding="utf-8"))
    ov = ctrl / "serve_status_override"
    if ov.exists():
        sys.stdout.write(ov.read_text(encoding="utf-8"))
        sys.exit(0)
    if serve_file.exists():
        sys.stdout.write(serve_file.read_text(encoding="utf-8"))
        sys.exit(0)
    print("No serve config")
    sys.exit(0)

if sub[:2] == ["serve", "reset"]:
    with (ctrl / "serve_reset_calls").open("a", encoding="utf-8") as f:
        f.write(f"{{os.getpid()}} {{os.getppid()}}\\n")
    gate = ctrl / "gate_serve_reset"
    if gate.exists():
        (ctrl / "reached_serve_reset").write_text(
            f"{{os.getpid()}} {{os.getppid()}}\\n", encoding="utf-8"
        )
        while gate.exists():
            time.sleep(0.02)
    if (ctrl / "fail_serve_reset").exists():
        print("SERVE_RESET_FAIL", file=sys.stderr)
        sys.exit(1)
    targets = [serve_file]
    if not (ctrl / "preserve_status_override_on_reset").exists():
        targets.append(ctrl / "serve_status_override")
    for p in targets:
        try:
            p.unlink()
        except FileNotFoundError:
            pass
    sys.exit(0)

print(f"unexpected docker args: {{args}}", file=sys.stderr)
sys.exit(2)
""",
        )

        _write_exec_script(
            self.bin_dir / "stat",
            f"""#!/usr/bin/env python3
import os, pathlib, sys, time

ctrl = pathlib.Path({str(self.ctrl_dir)!r})
boot_guard = str(pathlib.Path({str(self.boot_guard)!r}))
args = sys.argv[1:]
target = args[-1] if args else ""

if target == boot_guard or os.path.abspath(target) == boot_guard:
    gate = ctrl / "gate_boot_guard_stat"
    if gate.exists():
        (ctrl / "reached_boot_guard_stat").write_text(
            f"{{os.getpid()}} {{os.getppid()}}\\n", encoding="utf-8"
        )
        while gate.exists():
            time.sleep(0.02)
    if "%U %A" in args:
        ov = ctrl / "stat_override"
        if ov.exists():
            sys.stdout.write(ov.read_text(encoding="utf-8"))
        else:
            sys.stdout.write("root -rw-r--r--\\n")
        sys.exit(0)

os.execv({real_stat!r}, [{real_stat!r}] + args)
""",
        )

        _write_exec_script(
            self.bin_dir / "flock",
            f"""#!/usr/bin/env python3
import fcntl, json, os, pathlib, sys, time

ctrl = pathlib.Path({str(self.ctrl_dir)!r})
args = sys.argv[1:]
ppid = os.getppid()
try:
    raw = pathlib.Path(f"/proc/{{ppid}}/cmdline").read_bytes()
    cmdline = [x.decode("utf-8", "replace") for x in raw.split(b"\\x00") if x]
except OSError:
    cmdline = []

event = {{"ppid": ppid, "pid": os.getpid(), "cmdline": cmdline, "argv": args, "ts": time.time()}}
with (ctrl / "flock_events.lock").open("a+") as lf:
    fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
    with (ctrl / "flock_events.jsonl").open("a", encoding="utf-8") as ef:
        ef.write(json.dumps(event) + "\\n")

# Match both descriptor-mode (cmdline has close-loop) and legacy re-exec (argv has close-loop)
is_close_loop = ("close-loop" in cmdline) or ("close-loop" in args)

if is_close_loop:
    gate = ctrl / "gate_close_loop_before_lock"
    if gate.exists():
        info = json.dumps({{"ppid": ppid, "pid": os.getpid(), "cmdline": cmdline, "argv": args}})
        (ctrl / "reached_close_loop_before_lock").write_text(info + "\\n", encoding="utf-8")
        with (ctrl / "reached_close_loop_history.jsonl").open("a", encoding="utf-8") as hf:
            hf.write(info + "\\n")
        while gate.exists():
            time.sleep(0.02)

    per_gate = ctrl / "gate_close_loop_per_attempt"
    if per_gate.exists():
        with (ctrl / "close_loop_seq.lock").open("a+") as sf:
            fcntl.flock(sf.fileno(), fcntl.LOCK_EX)
            seq_file = ctrl / "close_loop_seq"
            cur = int(seq_file.read_text().strip()) if seq_file.exists() else 0
            nxt = cur + 1
            seq_file.write_text(str(nxt), encoding="utf-8")
        info = json.dumps({{"attempt": nxt, "ppid": ppid, "pid": os.getpid(), "cmdline": cmdline}})
        (ctrl / f"reached_close_loop_{{nxt}}").write_text(info + "\\n", encoding="utf-8")
        rel = ctrl / f"release_close_loop_{{nxt}}"
        while not rel.exists():
            time.sleep(0.02)

os.execv({real_flock!r}, [{real_flock!r}] + args)
""",
        )

        _write_exec_script(
            self.bin_dir / "mv",
            f"""#!/usr/bin/env python3
import os, pathlib, sys, time

ctrl = pathlib.Path({str(self.ctrl_dir)!r})
state_file = str(pathlib.Path({str(self.state_file)!r}))
args = sys.argv[1:]
non_flags = [a for a in args if not a.startswith("-")]
dest = os.path.abspath(non_flags[-1]) if non_flags else ""

if dest == state_file:
    gate = ctrl / "gate_state_commit"
    if gate.exists():
        (ctrl / "reached_state_commit").write_text(
            f"{{os.getpid()}} {{os.getppid()}}\\n", encoding="utf-8"
        )
        while gate.exists():
            time.sleep(0.02)
    if (ctrl / "fail_mv_state").exists():
        print("MV_STATE_FORCED_FAIL", file=sys.stderr)
        sys.exit(1)

os.execv({real_mv!r}, [{real_mv!r}] + args)
""",
        )

        _write_exec_script(
            self.bin_dir / "nohup",
            f"""#!/usr/bin/env python3
import os, pathlib, sys, time

ctrl = pathlib.Path({str(self.ctrl_dir)!r})
args = sys.argv[1:]
joined = " ".join(args)
is_emergency = "EMERGENCY" in joined

if (ctrl / "fail_nohup").exists():
    if not (is_emergency and (ctrl / "fail_nohup_watchdog_only").exists()):
        print("NOHUP_FORCED_FAIL", file=sys.stderr)
        sys.exit(1)

if is_emergency:
    gate = ctrl / "gate_nohup_retry"
    if gate.exists():
        (ctrl / "reached_nohup_retry").write_text(
            f"{{os.getpid()}} {{os.getpgrp()}}\\n", encoding="utf-8"
        )
        while gate.exists():
            time.sleep(0.02)

os.execv({real_nohup!r}, [{real_nohup!r}] + args)
""",
        )

        _write_exec_script(
            self.bin_dir / "sleep",
            f"""#!/usr/bin/env python3
import os, pathlib, sys, time

ctrl = pathlib.Path({str(self.ctrl_dir)!r})
args = sys.argv[1:]
gate = ctrl / "gate_cand_handshake"
if gate.exists():
    exclude_tok = gate.read_text(encoding="utf-8").strip()
    ppid = os.getppid()
    try:
        raw = pathlib.Path(f"/proc/{{ppid}}/cmdline").read_bytes()
        parts = [x.decode("utf-8", "replace") for x in raw.split(b"\\x00") if x]
        cmdline = "\\n".join(parts)
    except OSError:
        parts = []
        cmdline = ""
    if "MYTOK=" in cmdline and (not exclude_tok or exclude_tok not in parts):
        (ctrl / "reached_cand_handshake").write_text(
            f"{{os.getpid()}} {{ppid}}\\n", encoding="utf-8"
        )
        while gate.exists():
            time.sleep(0.02)

os.execv({real_sleep!r}, [{real_sleep!r}] + args)
""",
        )

    def env(self, extra: dict[str, str] | None = None) -> dict[str, str]:
        e = os.environ.copy()
        e["PATH"] = f"{self.bin_dir}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        if extra:
            e.update(extra)
        return e

    def run(
        self,
        *args: str,
        extra_env: dict[str, str] | None = None,
        timeout: float = 15.0,
        start_new_session: bool = False,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["/bin/sh", str(self.script), *args],
            cwd=str(self.base_dir),
            env=self.env(extra_env),
            capture_output=True,
            text=True,
            timeout=timeout,
            start_new_session=start_new_session,
        )

    def popen(
        self,
        *args: str,
        extra_env: dict[str, str] | None = None,
        start_new_session: bool = False,
    ) -> subprocess.Popen[str]:
        p = subprocess.Popen(
            ["/bin/sh", str(self.script), *args],
            cwd=str(self.base_dir),
            env=self.env(extra_env),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=start_new_session,
        )
        self._tracked_children.append(p)
        return p

    def read_state(self) -> tuple[int, str]:
        line = self.state_file.read_text(encoding="utf-8").strip()
        d_s, tok = line.split(" ", 1)
        return int(d_s), tok

    def find_pidfile(self, tok: str) -> Path:
        per_tok = self.state_dir / f"pid.{tok}"
        if per_tok.exists():
            return per_tok
        legacy = self.state_dir / "watchdog.pid"
        if legacy.exists():
            return legacy
        raise AssertionError(f"No pidfile found for token {tok}")

    def read_pid_meta(self, tok: str) -> tuple[int, str, str]:
        pf = self.find_pidfile(tok)
        parts = pf.read_text(encoding="utf-8").strip().split()
        assert len(parts) == 3, f"Unexpected pidfile format in {pf}: {parts!r}"
        return int(parts[0]), parts[1], parts[2]

    def read_log(self) -> str:
        if not self.log_file.exists():
            return ""
        return self.log_file.read_text(encoding="utf-8", errors="replace")

    def read_flock_events(self) -> list[dict]:
        p = self.ctrl_dir / "flock_events.jsonl"
        if not p.exists():
            return []
        return [json.loads(line) for line in p.read_text(encoding="utf-8").splitlines() if line.strip()]

    def cleanup(self) -> None:
        # Unblock any lingering gates so stubbed workers can observe termination cleanly.
        for g in (
            "gate_close_loop_before_lock",
            "gate_serve_status",
            "gate_serve_reset",
            "gate_boot_guard_stat",
            "gate_state_commit",
            "gate_nohup_retry",
            "gate_cand_handshake",
            "gate_close_loop_per_attempt",
        ):
            try:
                (self.ctrl_dir / g).unlink()
            except FileNotFoundError:
                pass
        for i in range(1, 20):
            (self.ctrl_dir / f"release_close_loop_{i}").touch()

        for p in self._tracked_children:
            if p.poll() is None:
                p.kill()
            try:
                p.wait(timeout=2)
            except Exception:
                pass

        # Clean up any tracked watchdog pidfiles.
        if self.state_dir.exists():
            for pf in list(self.state_dir.glob("pid.*")) + list(self.state_dir.glob("watchdog.pid")):
                try:
                    parts = pf.read_text(encoding="utf-8").strip().split()
                    if len(parts) >= 3:
                        _send_signal_verified(int(parts[0]), parts[2], signal.SIGKILL)
                except Exception:
                    pass

        # Scan /proc for detached EMERGENCY loops anchored to this base_dir's script path.
        script_str = str(self.script)
        base_str = str(self.base_dir)
        for proc_dir in Path("/proc").iterdir():
            if not proc_dir.name.isdigit():
                continue
            pid = int(proc_dir.name)
            if pid == os.getpid():
                continue
            try:
                raw = (proc_dir / "cmdline").read_bytes()
            except OSError:
                continue
            if script_str.encode() in raw or base_str.encode() in raw:
                info = _proc_stat_fields(pid)
                if info is not None:
                    _send_signal_verified(pid, info[1], signal.SIGKILL)


@pytest.fixture
def expose_env(tmp_path: Path):
    if sys.platform != "linux":
        pytest.skip("requires Linux util-linux flock, dash, and /proc")
    assert os.path.realpath("/bin/sh").endswith("/dash"), (
        f"expected /bin/sh -> dash, got {os.path.realpath('/bin/sh')}"
    )
    assert shutil.which("flock"), "flock binary required on Linux"
    assert Path("/proc/self/stat").is_file(), "/proc filesystem required on Linux"

    envs: list[ExposeTestEnv] = []

    def factory(name: str = "main") -> ExposeTestEnv:
        env_obj = ExposeTestEnv(tmp_path / name)
        envs.append(env_obj)
        return env_obj

    default_env = factory("main")
    default_env.new_env = factory  # type: ignore[attr-defined]
    try:
        yield default_env
    finally:
        for e in envs:
            e.cleanup()


def test_expose_script_posix_sh_syntax():
    res = subprocess.run(["/bin/sh", "-n", str(SCRIPT_PATH)], capture_output=True, text=True)
    assert res.returncode == 0, res.stderr
    dash = shutil.which("dash")
    if dash:
        res_dash = subprocess.run([dash, "-n", str(SCRIPT_PATH)], capture_output=True, text=True)
        assert res_dash.returncode == 0, res_dash.stderr


def test_close_loop_fail_limit_default_is_120():
    src = Path(os.environ.get("EXPOSE_TEST_SCRIPT_OVERRIDE") or str(SCRIPT_PATH))
    text = src.read_text(encoding="utf-8")
    assert re.search(r"^CLOSE_LOOP_FAIL_LIMIT=120$", text, flags=re.MULTILINE)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_open_releases_flock_and_watchdog_has_no_lock_fd_or_env(expose_env: ExposeTestEnv):
    res = expose_env.run("open", "300")
    assert res.returncode == 0, res.stdout + res.stderr
    assert "EXPOSE_OK" in res.stdout

    _, tok = expose_env.read_state()
    wd_pid, _, _ = expose_env.read_pid_meta(tok)

    failures: list[str] = []

    flock_probe = subprocess.run(
        [_system_which("flock"), "-n", str(expose_env.lock_file), "true"],
        capture_output=True,
        text=True,
    )
    if flock_probe.returncode != 0:
        failures.append(f"flock -n exited {flock_probe.returncode}: {flock_probe.stderr}")

    lock_real = os.path.realpath(expose_env.lock_file)
    fd_matches: list[str] = []
    for fd_entry in Path(f"/proc/{wd_pid}/fd").iterdir():
        try:
            target = os.readlink(fd_entry)
        except OSError:
            continue
        if target == str(expose_env.lock_file) or target == lock_real:
            fd_matches.append(f"{fd_entry.name}->{target}")
    if fd_matches:
        failures.append(f"watchdog holds lockfile fd(s): {fd_matches}")

    env_bytes = Path(f"/proc/{wd_pid}/environ").read_bytes()
    if b"EXPOSE_LOCK_HELD" in env_bytes:
        failures.append("watchdog inherited EXPOSE_LOCK_HELD")

    assert not failures, "; ".join(failures)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_close_succeeds_during_active_open_window(expose_env: ExposeTestEnv):
    res_open = expose_env.run("open", "300")
    assert res_open.returncode == 0, res_open.stdout + res_open.stderr
    _, tok = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok)

    res_close = expose_env.run("close")
    assert res_close.returncode == 0, res_close.stdout + res_close.stderr
    assert "CLOSE_OK" in res_close.stdout
    assert not expose_env.serve_state.exists()
    assert not expose_env.state_file.exists()
    _wait_pid_gone(wd_pid, wd_st)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_renew_succeeds_during_active_open_window(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    d1, tok1 = expose_env.read_state()
    pid1, _, st1 = expose_env.read_pid_meta(tok1)

    res_renew = expose_env.run("renew", "600")
    assert res_renew.returncode == 0, res_renew.stdout + res_renew.stderr
    assert "RENEW_OK" in res_renew.stdout

    d2, tok2 = expose_env.read_state()
    pid2, _, st2 = expose_env.read_pid_meta(tok2)
    assert tok2 == tok1
    assert d2 > d1
    assert (pid2, st2) == (pid1, st1)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_boot_close_succeeds_during_active_open_window(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    res_boot = expose_env.run("boot-close")
    assert res_boot.returncode == 0, res_boot.stdout + res_boot.stderr
    assert not expose_env.serve_state.exists()
    assert not expose_env.state_file.exists()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_open_failure_releases_lock_and_watchdog_closes_endpoint(expose_env: ExposeTestEnv):
    (expose_env.ctrl_dir / "gate_close_loop_before_lock").touch()
    (expose_env.ctrl_dir / "fail_serve_bg_after_write").touch()

    res = expose_env.run("open", "300")
    assert res.returncode == 1
    assert expose_env.serve_state.exists()

    _wait_until(lambda: (expose_env.ctrl_dir / "reached_close_loop_before_lock").exists(), desc="watchdog reached flock gate")

    probe = subprocess.run([_system_which("flock"), "-n", str(expose_env.lock_file), "true"])
    assert probe.returncode == 0

    _, tok = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok)
    (expose_env.ctrl_dir / "gate_close_loop_before_lock").unlink()

    _wait_until(lambda: not expose_env.serve_state.exists(), desc="watchdog closes endpoint")
    _wait_pid_gone(wd_pid, wd_st)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_arm_failure_without_healthy_predecessor_closes_open_endpoint(expose_env: ExposeTestEnv):
    expose_env.serve_state.write_text(SAFE_SERVE_JSON, encoding="utf-8")
    (expose_env.ctrl_dir / "fail_nohup").touch()

    res = expose_env.run("open", "300")
    assert res.returncode == 1
    assert not expose_env.serve_state.exists()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_arm_write_state_failure_without_predecessor_closes_open_endpoint(expose_env: ExposeTestEnv):
    expose_env.serve_state.write_text(SAFE_SERVE_JSON, encoding="utf-8")
    (expose_env.ctrl_dir / "fail_mv_state").touch()

    res = expose_env.run("open", "300")
    assert res.returncode == 1
    assert not expose_env.serve_state.exists()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_arm_close_give_up_spawns_background_retry_until_closed(expose_env: ExposeTestEnv):
    expose_env.serve_state.write_text(SAFE_SERVE_JSON, encoding="utf-8")
    (expose_env.ctrl_dir / "fail_nohup").touch()
    (expose_env.ctrl_dir / "fail_nohup_watchdog_only").touch()
    (expose_env.ctrl_dir / "fail_serve_reset").touch()
    (expose_env.ctrl_dir / "gate_nohup_retry").touch()

    pyhook_dir = expose_env.base_dir / "pyhook_prehup"
    pyhook_dir.mkdir()
    prefork_gate = expose_env.ctrl_dir / "prefork_vo_gate"
    prefork_reached = expose_env.ctrl_dir / "prefork_vo_reached"
    prefork_gate.touch()
    (pyhook_dir / "sitecustomize.py").write_text(
        """import os, pathlib, time
_orig_replace = os.replace
def _hook_replace(src, dst, *args, **kwargs):
    state_dir = os.environ.get("EXPOSE_TEST_PREFORK_STATEDIR")
    gate = os.environ.get("EXPOSE_TEST_PREFORK_GATE")
    reached = os.environ.get("EXPOSE_TEST_PREFORK_REACHED")
    if (
        state_dir
        and gate
        and reached
        and os.path.dirname(str(dst)) == state_dir
        and os.path.basename(str(dst)).startswith("req.")
        and os.path.exists(gate)
    ):
        pathlib.Path(reached).write_text(f"{os.getpid()} {os.getpgrp()}\\n", encoding="utf-8")
        while os.path.exists(gate):
            time.sleep(0.02)
    return _orig_replace(src, dst, *args, **kwargs)
os.replace = _hook_replace
""",
        encoding="utf-8",
    )
    existing_pp = os.environ.get("PYTHONPATH", "")
    p = expose_env.popen(
        "open",
        "300",
        extra_env={
            "PYTHONPATH": f"{pyhook_dir}:{existing_pp}" if existing_pp else str(pyhook_dir),
            "EXPOSE_TEST_PREFORK_STATEDIR": str(expose_env.state_dir),
            "EXPOSE_TEST_PREFORK_GATE": str(prefork_gate),
            "EXPOSE_TEST_PREFORK_REACHED": str(prefork_reached),
        },
        start_new_session=True,
    )
    # 1. Send SIGHUP while still inside spawn_emergency_close_retry() before nohup fork
    _wait_until(lambda: prefork_reached.exists(), desc="spawn_emergency_close_retry paused before fork")
    os.killpg(p.pid, signal.SIGHUP)
    time.sleep(0.1)
    assert p.poll() is None, "parent died from SIGHUP before nohup fork"
    prefork_gate.unlink()

    out, err = p.communicate(timeout=15)
    assert p.returncode == 1, out + err
    assert "ARM_CLOSE_RETRY_BG" in expose_env.log_file.read_text(encoding="utf-8")

    # 2. Send a second SIGHUP while paused inside nohup stub before /usr/bin/nohup
    info = _wait_until(
        lambda: (expose_env.ctrl_dir / "reached_nohup_retry").read_text(encoding="utf-8")
        if (expose_env.ctrl_dir / "reached_nohup_retry").exists()
        else None,
        desc="EMERGENCY reached pre-nohup gate",
    )
    retry_pid = int(info.strip().split()[0])
    pgid = int(info.strip().split()[1])
    os.killpg(pgid, signal.SIGHUP)
    time.sleep(0.1)
    assert Path(f"/proc/{retry_pid}").exists(), "retry process died from pre-nohup SIGHUP"

    (expose_env.ctrl_dir / "gate_nohup_retry").unlink()
    (expose_env.ctrl_dir / "fail_serve_reset").unlink()
    _wait_until(lambda: not expose_env.serve_state.exists(), desc="EMERGENCY closes Serve")


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_open_watchdog_lost_give_up_spawns_background_retry_until_closed(expose_env: ExposeTestEnv):
    (expose_env.ctrl_dir / "gate_serve_status").touch()
    (expose_env.ctrl_dir / "fail_serve_reset").touch()

    p = expose_env.popen("open", "300", start_new_session=True)
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_serve_status").exists(), desc="open reached serve status gate")

    _, tok = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok)
    _send_signal_verified(wd_pid, wd_st, signal.SIGKILL)
    _wait_pid_gone(wd_pid, wd_st)

    # Send SIGHUP while open is still paused at status gate (after watchdog died, before WATCHDOG_LOST -> retry)
    os.killpg(p.pid, signal.SIGHUP)
    time.sleep(0.1)
    assert p.poll() is None, "open died from SIGHUP at serve status gate"

    (expose_env.ctrl_dir / "gate_serve_status").unlink()
    out, err = p.communicate(timeout=15)
    assert p.returncode == 1, out + err
    assert "WATCHDOG_LOST" in out
    assert "ARM_CLOSE_RETRY_BG" in expose_env.log_file.read_text(encoding="utf-8")

    (expose_env.ctrl_dir / "fail_serve_reset").unlink()
    _wait_until(lambda: not expose_env.serve_state.exists(), desc="EMERGENCY after WATCHDOG_LOST closes Serve")

    # Closed stdout pipe (SIGPIPE) + SIGHUP after watchdog death must STILL reach WATCHDOG_LOST -> retry -> close
    env_pipe = expose_env.new_env("closed_pipe")  # type: ignore[attr-defined]
    (env_pipe.ctrl_dir / "gate_serve_status").touch()
    (env_pipe.ctrl_dir / "fail_serve_reset").touch()
    p_pipe = env_pipe.popen("open", "300", start_new_session=True)
    _wait_until(lambda: (env_pipe.ctrl_dir / "reached_serve_status").exists(), desc="closed_pipe reached serve status gate")
    _, tok_pipe = env_pipe.read_state()
    wpid_p, _, wst_p = env_pipe.read_pid_meta(tok_pipe)
    _send_signal_verified(wpid_p, wst_p, signal.SIGKILL)
    _wait_pid_gone(wpid_p, wst_p)
    assert p_pipe.stdout is not None
    p_pipe.stdout.close()
    os.killpg(p_pipe.pid, signal.SIGHUP)
    time.sleep(0.1)
    assert p_pipe.poll() is None, "open died from SIGPIPE+SIGHUP before gate release"
    (env_pipe.ctrl_dir / "gate_serve_status").unlink()
    assert p_pipe.wait(timeout=15) == 1
    assert "ARM_CLOSE_RETRY_BG" in env_pipe.read_log()
    (env_pipe.ctrl_dir / "fail_serve_reset").unlink()
    _wait_until(lambda: not env_pipe.serve_state.exists(), desc="closed_pipe EMERGENCY closes Serve")
    env_pipe.cleanup()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_renew_unsafe_serve_give_up_spawns_retry_with_live_watchdog(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    _, tok1 = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok1)

    (expose_env.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
    (expose_env.ctrl_dir / "fail_serve_reset").touch()
    (expose_env.ctrl_dir / "fail_mv_state").touch()
    (expose_env.ctrl_dir / "gate_close_loop_per_attempt").touch()

    res_renew = expose_env.run("renew", "600")
    assert res_renew.returncode == 1
    assert "RENEW_REFUSED" in res_renew.stdout
    assert "ARM_CLOSE_RETRY_BG" in expose_env.log_file.read_text(encoding="utf-8")

    _wait_until(lambda: (expose_env.ctrl_dir / "reached_close_loop_1").exists(), desc="EMERGENCY attempt 1")
    (expose_env.ctrl_dir / "release_close_loop_1").touch()
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc="EMERGENCY did not retire")
    assert _proc_stat_fields(wd_pid) is not None and _proc_stat_fields(wd_pid)[1] == wd_st
    assert "EMERGENCY_SUPERSEDED" not in expose_env.log_file.read_text(encoding="utf-8")

    (expose_env.ctrl_dir / "gate_close_loop_per_attempt").unlink()
    (expose_env.ctrl_dir / "fail_serve_reset").unlink()
    (expose_env.ctrl_dir / "release_close_loop_2").touch()
    _wait_until(lambda: not expose_env.serve_state.exists(), desc="EMERGENCY closes Serve on recovery")


def _active_ack_path(env: ExposeTestEnv) -> Path:
    reqs = sorted(env.state_dir.glob("req.*"))
    assert len(reqs) == 1, f"Expected 1 pending req.<nonce>, got {reqs!r}"
    nonce = reqs[0].name.split(".", 1)[1]
    return env.state_dir / f"ack.{nonce}"


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_emergency_retry_unreadable_verified_open_baseline_never_retires_early(expose_env: ExposeTestEnv):
    # Subcase (a): one-shot PermissionError(EACCES) while reading ack.<nonce> -> does NOT retire early
    env_a = expose_env.new_env("sub_a")  # type: ignore[attr-defined]
    assert env_a.run("open", "300").returncode == 0
    old_vo_a = env_a.verified_open_file.read_bytes()

    pyhook_dir = env_a.base_dir / "pyhook"
    pyhook_dir.mkdir()
    flag_file = env_a.ctrl_dir / "eacces_once.flag"
    flag_file.touch()
    (pyhook_dir / "sitecustomize.py").write_text(
        """import errno, os
_orig_open = os.open
def _hook_open(path, *args, **kwargs):
    state_dir = os.environ.get("EXPOSE_TEST_EACCES_STATEDIR")
    flag = os.environ.get("EXPOSE_TEST_EACCES_ONCE_FLAG")
    if (
        state_dir
        and flag
        and os.path.dirname(str(path)) == state_dir
        and os.path.basename(str(path)).startswith("ack.")
    ):
        try:
            os.unlink(flag)
            raise PermissionError(errno.EACCES, "injected EACCES", path)
        except FileNotFoundError:
            pass
    return _orig_open(path, *args, **kwargs)
os.open = _hook_open
""",
        encoding="utf-8",
    )
    (env_a.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
    (env_a.ctrl_dir / "fail_serve_reset").touch()
    (env_a.ctrl_dir / "fail_mv_state").touch()
    (env_a.ctrl_dir / "gate_close_loop_per_attempt").touch()
    existing_pp = os.environ.get("PYTHONPATH", "")
    res_a = env_a.run(
        "renew",
        "600",
        extra_env={
            "PYTHONPATH": f"{pyhook_dir}:{existing_pp}" if existing_pp else str(pyhook_dir),
            "EXPOSE_TEST_EACCES_STATEDIR": str(env_a.state_dir),
            "EXPOSE_TEST_EACCES_ONCE_FLAG": str(flag_file),
        },
    )
    assert res_a.returncode == 1
    _wait_until(lambda: (env_a.ctrl_dir / "reached_close_loop_1").exists(), desc="subcase a attempt 1")
    ack_a = _active_ack_path(env_a)
    ack_a.write_bytes(old_vo_a)
    log_pos_a = env_a.log_file.stat().st_size
    (env_a.ctrl_dir / "release_close_loop_1").touch()
    _wait_until(lambda: not flag_file.exists(), desc="subcase a EACCES hook triggered on attempt 1")
    ack_a.unlink(missing_ok=True)
    _wait_until(lambda: (env_a.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc="subcase a attempt 2")
    tail_a = env_a.log_file.read_bytes()[log_pos_a:].decode("utf-8", "replace")
    assert "CLOSE_RETRY" in tail_a
    assert "EMERGENCY_SUPERSEDED" not in tail_a
    (env_a.ctrl_dir / "gate_close_loop_per_attempt").unlink()
    (env_a.ctrl_dir / "fail_serve_reset").unlink()
    (env_a.ctrl_dir / "release_close_loop_2").touch()
    _wait_until(lambda: not env_a.serve_state.exists(), desc="subcase a closes Serve")
    env_a.cleanup()

    # Subcase (b): dangling symlink on ack.<nonce> -> write old stamp to symlink target -> rejected (O_NOFOLLOW)
    env_b = expose_env.new_env("sub_b")  # type: ignore[attr-defined]
    assert env_b.run("open", "300").returncode == 0
    old_vo_b = env_b.verified_open_file.read_bytes()
    (env_b.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
    (env_b.ctrl_dir / "fail_serve_reset").touch()
    (env_b.ctrl_dir / "fail_mv_state").touch()
    (env_b.ctrl_dir / "gate_close_loop_per_attempt").touch()
    assert env_b.run("renew", "600").returncode == 1
    _wait_until(lambda: (env_b.ctrl_dir / "reached_close_loop_1").exists(), desc="subcase b attempt 1")
    ack_b = _active_ack_path(env_b)
    dangling_target = env_b.base_dir / "dangling_vo_target"
    os.symlink(str(dangling_target), str(ack_b))
    dangling_target.write_bytes(old_vo_b)
    log_pos_b = env_b.log_file.stat().st_size
    (env_b.ctrl_dir / "release_close_loop_1").touch()
    _wait_until(lambda: (env_b.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc="subcase b attempt 2")
    tail_b = env_b.log_file.read_bytes()[log_pos_b:].decode("utf-8", "replace")
    assert "CLOSE_RETRY" in tail_b
    assert "EMERGENCY_SUPERSEDED" not in tail_b
    (env_b.ctrl_dir / "gate_close_loop_per_attempt").unlink()
    (env_b.ctrl_dir / "fail_serve_reset").unlink()
    (env_b.ctrl_dir / "release_close_loop_2").touch()
    _wait_until(lambda: not env_b.serve_state.exists(), desc="subcase b closes Serve")
    env_b.cleanup()

    # Subcase (c): fresh isolated env & gated EMERGENCY per malformed payload on ack.<nonce>
    for idx, suffix_fn in enumerate(
        [
            lambda tok: f"garbage {tok}\n".encode("ascii"),
            lambda tok: f"99999999999999999999-999 {tok}\r\n".encode("ascii"),
            lambda tok: f"99999999999999999999-999 {tok}\r".encode("ascii"),
        ]
    ):
        env_c = expose_env.new_env(f"sub_c_{idx}")  # type: ignore[attr-defined]
        assert env_c.run("open", "300").returncode == 0
        _, tok1 = env_c.read_state()
        (env_c.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
        (env_c.ctrl_dir / "fail_serve_reset").touch()
        (env_c.ctrl_dir / "fail_mv_state").touch()
        (env_c.ctrl_dir / "gate_close_loop_per_attempt").touch()
        assert env_c.run("renew", "600").returncode == 1
        _wait_until(lambda ec=env_c: (ec.ctrl_dir / "reached_close_loop_1").exists(), desc=f"subcase c_{idx} attempt 1")
        _active_ack_path(env_c).write_bytes(suffix_fn(tok1))
        log_pos_c = env_c.log_file.stat().st_size
        (env_c.ctrl_dir / "release_close_loop_1").touch()
        _wait_until(lambda ec=env_c: (ec.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc=f"subcase c_{idx} attempt 2")
        tail_c = env_c.log_file.read_bytes()[log_pos_c:].decode("utf-8", "replace")
        assert "CLOSE_RETRY" in tail_c, f"payload {idx} failed to log CLOSE_RETRY"
        assert "EMERGENCY_SUPERSEDED" not in tail_c
        (env_c.ctrl_dir / "gate_close_loop_per_attempt").unlink()
        (env_c.ctrl_dir / "fail_serve_reset").unlink()
        (env_c.ctrl_dir / "release_close_loop_2").touch()
        _wait_until(lambda ec=env_c: not ec.serve_state.exists(), desc=f"subcase c_{idx} closes Serve")
        env_c.cleanup()

    # Subcase (d): ABSENT ack.<nonce> + deleted/restored $VERIFIED_OPEN must NOT retire EMERGENCY
    env_d = expose_env.new_env("sub_d")  # type: ignore[attr-defined]
    assert env_d.run("open", "300").returncode == 0
    old_vo_d = env_d.verified_open_file.read_bytes()
    env_d.verified_open_file.unlink()
    (env_d.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
    (env_d.ctrl_dir / "fail_serve_reset").touch()
    (env_d.ctrl_dir / "fail_mv_state").touch()
    (env_d.ctrl_dir / "gate_close_loop_per_attempt").touch()
    assert env_d.run("renew", "600").returncode == 1
    _wait_until(lambda: (env_d.ctrl_dir / "reached_close_loop_1").exists(), desc="subcase d attempt 1")
    assert not _active_ack_path(env_d).exists()
    env_d.verified_open_file.write_bytes(old_vo_d)
    log_pos_d = env_d.log_file.stat().st_size
    (env_d.ctrl_dir / "release_close_loop_1").touch()
    _wait_until(lambda: (env_d.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc="subcase d attempt 2")
    tail_d = env_d.log_file.read_bytes()[log_pos_d:].decode("utf-8", "replace")
    assert "CLOSE_RETRY" in tail_d
    assert "EMERGENCY_SUPERSEDED" not in tail_d
    (env_d.ctrl_dir / "gate_close_loop_per_attempt").unlink()
    (env_d.ctrl_dir / "fail_serve_reset").unlink()
    (env_d.ctrl_dir / "release_close_loop_2").touch()
    _wait_until(lambda: not env_d.serve_state.exists(), desc="subcase d closes Serve")
    env_d.cleanup()

    # Subcase (e1): rollback vo_2 -> vo_1 on $VERIFIED_OPEN never retires EMERGENCY
    # Subcase (e2): rollback vo_1 BEFORE failed renew -> restore pre-existing vo_2 AFTER failed renew never retires EMERGENCY
    for tag, pre_rollback in (("e1", False), ("e2", True)):
        env_e = expose_env.new_env(f"sub_{tag}")  # type: ignore[attr-defined]
        assert env_e.run("open", "300").returncode == 0
        _, tok_e1 = env_e.read_state()
        vo_1 = env_e.verified_open_file.read_bytes()
        assert env_e.run("open", "300").returncode == 0  # reuses tok_e1 and writes vo_2
        _, tok_e2 = env_e.read_state()
        assert tok_e2 == tok_e1
        vo_2 = env_e.verified_open_file.read_bytes()
        assert vo_2 != vo_1
        if pre_rollback:
            env_e.verified_open_file.write_bytes(vo_1)
        (env_e.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
        (env_e.ctrl_dir / "fail_serve_reset").touch()
        (env_e.ctrl_dir / "fail_mv_state").touch()
        (env_e.ctrl_dir / "gate_close_loop_per_attempt").touch()
        assert env_e.run("renew", "600").returncode == 1
        _wait_until(lambda ee=env_e: (ee.ctrl_dir / "reached_close_loop_1").exists(), desc=f"subcase {tag} attempt 1")
        env_e.verified_open_file.write_bytes(vo_2 if pre_rollback else vo_1)
        log_pos_e = env_e.log_file.stat().st_size
        (env_e.ctrl_dir / "release_close_loop_1").touch()
        _wait_until(lambda ee=env_e: (ee.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc=f"subcase {tag} attempt 2")
        tail_e = env_e.log_file.read_bytes()[log_pos_e:].decode("utf-8", "replace")
        assert "CLOSE_RETRY" in tail_e
        assert "EMERGENCY_SUPERSEDED" not in tail_e
        (env_e.ctrl_dir / "gate_close_loop_per_attempt").unlink()
        (env_e.ctrl_dir / "fail_serve_reset").unlink()
        (env_e.ctrl_dir / "release_close_loop_2").touch()
        _wait_until(lambda ee=env_e: not ee.serve_state.exists(), desc=f"subcase {tag} closes Serve")
        env_e.cleanup()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_manual_close_give_up_followed_by_queued_renew_still_closes(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    (expose_env.ctrl_dir / "fail_serve_reset").touch()
    (expose_env.ctrl_dir / "gate_serve_reset").touch()

    p_close = expose_env.popen("close")
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_serve_reset").exists(), desc="close holding lock in serve reset")

    p_renew = expose_env.popen("renew", "600")
    _wait_until(
        lambda: any("renew" in e["cmdline"] for e in expose_env.read_flock_events()),
        desc="renew queued at flock behind close",
    )

    (expose_env.ctrl_dir / "gate_close_loop_before_lock").touch()
    (expose_env.ctrl_dir / "gate_serve_reset").unlink()

    c_out, c_err = p_close.communicate(timeout=15)
    assert p_close.returncode == 1, c_out + c_err

    r_out, r_err = p_renew.communicate(timeout=15)
    assert p_renew.returncode == 0, r_out + r_err
    assert "RENEW_OK" in r_out

    (expose_env.ctrl_dir / "fail_serve_reset").unlink()
    (expose_env.ctrl_dir / "gate_close_loop_before_lock").unlink()
    _wait_until(lambda: not expose_env.serve_state.exists(), desc="EMERGENCY closes Serve despite queued renew")


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_close_loop_serializes_through_flock_not_bypassing(expose_env: ExposeTestEnv):
    import fcntl

    assert expose_env.run("open", "300").returncode == 0
    _, tok = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok)

    with expose_env.lock_file.open("a+") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            expose_env.state_file.write_text(f"{int(time.time()) - 1} {tok}\n", encoding="utf-8")
            _wait_until(
                lambda: "WATCHDOG_KEEPS_TRYING" in expose_env.read_log()
                and "rc=99" in expose_env.read_log(),
                desc="watchdog logged lock timeout rc=99",
            )
            assert not (expose_env.ctrl_dir / "serve_reset_calls").exists()
            assert _proc_stat_fields(wd_pid)[1] == wd_st
        finally:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)

    _wait_until(lambda: not expose_env.serve_state.exists(), desc="watchdog closes Serve after lock release")
    _wait_pid_gone(wd_pid, wd_st)
    assert not expose_env.state_file.exists()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_state_lost_retries_after_lock_timeout(expose_env: ExposeTestEnv):
    import fcntl

    assert expose_env.run("open", "300").returncode == 0
    _, tok = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok)

    with expose_env.lock_file.open("a+") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            expose_env.state_file.unlink()
            _wait_until(
                lambda: "WATCHDOG_KEEPS_TRYING" in expose_env.read_log()
                and "rc=99" in expose_env.read_log(),
                desc="watchdog logged rc=99 on state lost",
            )
            assert not (expose_env.ctrl_dir / "serve_reset_calls").exists()
            assert _proc_stat_fields(wd_pid)[1] == wd_st
        finally:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)

    _wait_until(lambda: not expose_env.serve_state.exists(), desc="watchdog closes Serve after state lost")
    _wait_pid_gone(wd_pid, wd_st)


def _assert_malformed_state_fails_closed(
    expose_env: ExposeTestEnv, payloads: list[bytes]
) -> None:
    for idx, payload in enumerate(payloads):
        sub = expose_env.new_env(f"mal_{idx}")  # type: ignore[attr-defined]
        assert sub.run("open", "300").returncode == 0
        _, tok = sub.read_state()
        rendered = payload.replace(b"<MYTOK>", tok.encode("ascii")).replace(
            b"<FUTURE>", str(int(time.time()) + 300).encode("ascii")
        )

        (sub.ctrl_dir / "gate_close_loop_before_lock").touch()
        sub.state_file.write_bytes(rendered)

        res_status = sub.run("status")
        assert res_status.returncode == 0, res_status.stdout + res_status.stderr
        assert "WATCHDOG_STATE_MALFORMED" in res_status.stdout
        assert "WATCHDOG_OWNERSHIP_LOST" in res_status.stdout
        assert res_status.stderr.strip() == ""

        info_text = _wait_until(
            lambda s=sub: (s.ctrl_dir / "reached_close_loop_before_lock").read_text(encoding="utf-8")
            if (s.ctrl_dir / "reached_close_loop_before_lock").exists()
            else None,
            desc="watchdog reached gated close-loop",
        )
        info = json.loads(info_text)
        assert "state-lost" in info["cmdline"], f"expected state-lost, got {info['cmdline']}"
        assert "superseded" not in info["cmdline"]

        (sub.ctrl_dir / "gate_close_loop_before_lock").unlink()
        _wait_until(
            lambda s=sub: (not s.serve_state.exists()) and (not s.state_file.exists()),
            desc="malformed state closes Serve and removes state",
        )
        assert not sub.state_file.exists()
        sub.cleanup()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_malformed_state_deadline_only_fails_closed(expose_env: ExposeTestEnv):
    _assert_malformed_state_fails_closed(expose_env, [b"1234567890\n"])


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_malformed_state_nonnumeric_deadline_fails_closed(expose_env: ExposeTestEnv):
    _assert_malformed_state_fails_closed(expose_env, [b"notanumber <MYTOK>\n"])


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_malformed_state_overflow_deadline_fails_closed(expose_env: ExposeTestEnv):
    _assert_malformed_state_fails_closed(
        expose_env,
        [b"9000000000000000000 <MYTOK>\n", b"99999999999999999999999999999 <MYTOK>\n"],
    )


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_malformed_state_extra_record_fails_closed(expose_env: ExposeTestEnv):
    _assert_malformed_state_fails_closed(expose_env, [b"<FUTURE> <MYTOK>\nextra-line"])


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_malformed_state_trailing_nul_fails_closed(expose_env: ExposeTestEnv):
    _assert_malformed_state_fails_closed(
        expose_env, [b"<FUTURE> <MYTOK>\n\x00", b"<FUTURE> <MYTOK>\x00\n"]
    )


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_revalidates_renew_under_lock_without_closing(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    _, tok1 = expose_env.read_state()
    wd_pid, _, wd_st = expose_env.read_pid_meta(tok1)

    (expose_env.ctrl_dir / "gate_serve_status").touch()
    p_renew = expose_env.popen("renew", "600")
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_serve_status").exists(), desc="renew holds lock at serve status")

    expose_env.state_file.write_text(f"{int(time.time()) - 1} {tok1}\n", encoding="utf-8")
    _wait_until(
        lambda: any("close-loop" in e["cmdline"] and tok1 in e["cmdline"] for e in expose_env.read_flock_events()),
        desc="watchdog close-loop queued at lock behind renew",
    )

    (expose_env.ctrl_dir / "gate_serve_status").unlink()
    out, err = p_renew.communicate(timeout=15)
    assert p_renew.returncode == 0, out + err
    assert "RENEW_OK" in out

    _wait_until(
        lambda: "WATCHDOG_RENEWED_WHILE_WAITING" in expose_env.read_log(),
        desc="watchdog logged WATCHDOG_RENEWED_WHILE_WAITING",
    )
    assert not (expose_env.ctrl_dir / "serve_reset_calls").exists()
    assert expose_env.serve_state.exists()
    assert _proc_stat_fields(wd_pid)[1] == wd_st


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_watchdog_revalidates_reopen_under_lock_without_clobbering_new_generation(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    _, tok1 = expose_env.read_state()
    wd1_pid, _, wd1_st = expose_env.read_pid_meta(tok1)

    (expose_env.ctrl_dir / "gate_boot_guard_stat").touch()
    p_open2 = expose_env.popen("open", "300")
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_boot_guard_stat").exists(), desc="gen-2 open holds lock before commit")

    (expose_env.state_dir / f"adopted.{tok1}").unlink()
    expose_env.state_file.write_text(f"{int(time.time()) - 1} {tok1}\n", encoding="utf-8")
    _wait_until(
        lambda: any(
            "close-loop" in e["cmdline"] and tok1 in e["cmdline"] and "expired" in e["cmdline"]
            for e in expose_env.read_flock_events()
        ),
        desc="gen-1 expired request waiting at flock behind gen-2",
    )

    (expose_env.ctrl_dir / "gate_boot_guard_stat").unlink()
    out, err = p_open2.communicate(timeout=15)
    assert p_open2.returncode == 0, out + err
    assert "EXPOSE_OK" in out

    _, tok2 = expose_env.read_state()
    assert tok2 != tok1
    wd2_pid, _, wd2_st = expose_env.read_pid_meta(tok2)

    _wait_until(
        lambda: "WATCHDOG_SUPERSEDED" in expose_env.read_log(),
        desc="gen-1 logged WATCHDOG_SUPERSEDED",
    )
    _wait_pid_gone(wd1_pid, wd1_st)
    assert not (expose_env.ctrl_dir / "serve_reset_calls").exists()
    assert (expose_env.state_dir / f"pid.{tok2}").exists()
    assert _proc_stat_fields(wd2_pid)[1] == wd2_st


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_interrupted_reopen_between_registration_and_commit_preserves_gen1(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    _, tok1 = expose_env.read_state()
    wd1_pid, _, wd1_st = expose_env.read_pid_meta(tok1)

    (expose_env.state_dir / f"adopted.{tok1}").unlink()
    (expose_env.ctrl_dir / "gate_state_commit").touch()
    p_open2 = expose_env.popen("open", "300", start_new_session=True)
    mv_info = _wait_until(
        lambda: (expose_env.ctrl_dir / "reached_state_commit").read_text(encoding="utf-8")
        if (expose_env.ctrl_dir / "reached_state_commit").exists()
        else None,
        desc="gen-2 reached mv commit gate",
    )
    mv_pid = int(mv_info.strip().split()[0])
    mv_st = _proc_stat_fields(mv_pid)[1]
    open2_st = _proc_stat_fields(p_open2.pid)[1]

    # Kill both gen-2 open and its gated mv child without letting commit rename execute.
    _send_signal_verified(mv_pid, mv_st, signal.SIGKILL)
    _send_signal_verified(p_open2.pid, open2_st, signal.SIGKILL)
    p_open2.wait(timeout=5)
    (expose_env.ctrl_dir / "gate_state_commit").unlink()

    _, cur_tok = expose_env.read_state()
    assert cur_tok == tok1
    assert (expose_env.state_dir / f"pid.{tok1}").exists()

    (expose_env.state_dir / f"adopted.{tok1}").touch()
    res_renew = expose_env.run("renew", "600")
    assert res_renew.returncode == 0, res_renew.stdout + res_renew.stderr
    assert "RENEW_OK" in res_renew.stdout

    # Candidate tok2 sees STATE != tok2 under handshake lock and cleans up its files.
    _wait_until(
        lambda: len(list(expose_env.state_dir.glob("pid.*"))) == 1,
        desc="uncommitted candidate cleaned up its pidfile",
    )
    assert (expose_env.state_dir / f"pid.{tok1}").exists()
    assert _proc_stat_fields(wd1_pid)[1] == wd1_st


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_interrupted_reopen_after_commit_before_adoption_fails_closed(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    _, tok1 = expose_env.read_state()

    (expose_env.state_dir / f"adopted.{tok1}").unlink()
    (expose_env.ctrl_dir / "gate_state_commit").touch()
    (expose_env.ctrl_dir / "gate_cand_handshake").write_text(tok1, encoding="utf-8")

    p_open2 = expose_env.popen("open", "300", start_new_session=True)
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_cand_handshake").exists(), desc="candidate parked at handshake")
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_state_commit").exists(), desc="gen-2 open paused at state commit")

    open2_st = _proc_stat_fields(p_open2.pid)[1]
    (expose_env.ctrl_dir / "gate_state_commit").unlink()

    _wait_until(
        lambda: expose_env.state_file.exists() and expose_env.read_state()[1] != tok1,
        desc="STATE committed to tok2",
    )
    _, tok2 = expose_env.read_state()

    # Kill gen-2 open before releasing candidate handshake gate so adopted.<tok2> stays absent.
    _send_signal_verified(p_open2.pid, open2_st, signal.SIGKILL)
    p_open2.wait(timeout=5)
    assert not (expose_env.state_dir / f"adopted.{tok2}").exists()

    _wait_until(
        lambda: "WATCHDOG_SUCCESSOR_DEAD_CLOSING" in expose_env.read_log(),
        desc="gen-1 detected unadopted successor and logged WATCHDOG_SUCCESSOR_DEAD_CLOSING",
    )
    _wait_until(
        lambda: (not expose_env.serve_state.exists()) and (not expose_env.state_file.exists()),
        desc="gen-1 closed Serve and removed state",
    )
    assert not expose_env.state_file.exists()
    (expose_env.ctrl_dir / "gate_cand_handshake").unlink()

    # Verify proc_starttime rejects zombie ('Z') PIDs via `status`.
    z_proc = subprocess.Popen(["/bin/sleep", "60"])
    try:
        z_info = _wait_until(lambda: _proc_stat_fields(z_proc.pid), desc="sleep stat exists")
        z_st = z_info[1]
        z_proc.terminate()
        _wait_until(
            lambda: (_proc_stat_fields(z_proc.pid) or ("", ""))[0] == "Z",
            desc="sleep turned zombie Z",
        )
        z_tok = "9999999-zombietok"
        expose_env.state_dir.mkdir(exist_ok=True)
        expose_env.state_file.write_text(f"{int(time.time()) + 300} {z_tok}\n", encoding="utf-8")
        (expose_env.state_dir / f"pid.{z_tok}").write_text(
            f"{z_proc.pid} {z_tok} {z_st}\n", encoding="utf-8"
        )
        (expose_env.state_dir / f"heartbeat.{z_tok}").write_text(f"{int(time.time())}\n", encoding="utf-8")
        (expose_env.state_dir / f"adopted.{z_tok}").touch()

        st_res = expose_env.run("status")
        assert st_res.returncode == 0
        assert "WATCHDOG_OWNERSHIP_LOST" in st_res.stdout
    finally:
        z_proc.wait(timeout=5)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_concurrent_mutating_commands_and_env_bypass_blocked_with_99(expose_env: ExposeTestEnv):
    import fcntl

    with expose_env.lock_file.open("a+") as lf:
        fcntl.flock(lf.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            cmds: list[tuple[tuple[str, ...], dict[str, str] | None]] = [
                (("open", "300"), None),
                (("renew", "300"), None),
                (("close",), None),
                (("close-loop", "10"), None),
                (("boot-close",), None),
                (("close",), {"EXPOSE_LOCK_HELD": "1"}),
            ]
            for args, extra_env in cmds:
                res = expose_env.run(*args, extra_env=extra_env)
                assert res.returncode == 99, f"cmd={args} extra={extra_env} rc={res.returncode} out={res.stdout}"
                assert "LOCK_TIMEOUT" in res.stdout
        finally:
            fcntl.flock(lf.fileno(), fcntl.LOCK_UN)


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_targeted_sigterm_prevents_overlap_until_inflight_exits(expose_env: ExposeTestEnv):
    assert expose_env.run("open", "300").returncode == 0
    (expose_env.ctrl_dir / "gate_serve_reset").touch()
    p_close = expose_env.popen("close")
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_serve_reset").exists(), desc="close reached serve reset gate")

    p_close.terminate()
    p_close.wait(timeout=5)

    probe = subprocess.run([_system_which("flock"), "-n", str(expose_env.lock_file), "true"])
    assert probe.returncode == 1
    res_open = expose_env.run("open", "300")
    assert res_open.returncode == 99
    assert "LOCK_TIMEOUT" in res_open.stdout

    (expose_env.ctrl_dir / "gate_serve_reset").unlink()
    _wait_until(
        lambda: subprocess.run([_system_which("flock"), "-n", str(expose_env.lock_file), "true"]).returncode == 0,
        desc="lock released once orphaned serve reset child exited",
    )


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_close_rejects_contradictory_rc0_serve_status_output(expose_env: ExposeTestEnv):
    # Subcase (a): rc=0 stderr="No serve config\n" alongside active stdout
    assert expose_env.run("open", "300").returncode == 0
    (expose_env.ctrl_dir / "preserve_status_override_on_reset").touch()
    (expose_env.ctrl_dir / "serve_status_override").write_text(SAFE_SERVE_JSON, encoding="utf-8")
    (expose_env.ctrl_dir / "serve_status_stderr_override").write_text("No serve config\n", encoding="utf-8")

    res_a = expose_env.run("close")
    assert res_a.returncode == 1
    assert "CLOSE_FAILED" in res_a.stdout
    assert "CLOSE_RETRY" in expose_env.read_log()
    assert "CLOSE_CONFIRMED" not in expose_env.read_log()
    assert expose_env.state_file.exists()

    (expose_env.ctrl_dir / "serve_status_stderr_override").unlink()
    (expose_env.ctrl_dir / "serve_status_override").unlink()
    (expose_env.ctrl_dir / "preserve_status_override_on_reset").unlink()
    _wait_until(
        lambda: (not expose_env.serve_state.exists()) and (not expose_env.state_file.exists()),
        timeout=20.0,
        desc="contradictory stderr cleared and EMERGENCY closed Serve",
    )

    # Subcase (b): rc=0 combined stdout "No serve config\n<active route>\n"
    env_b = expose_env.new_env("contradict_b")  # type: ignore[attr-defined]
    assert env_b.run("open", "300").returncode == 0
    (env_b.ctrl_dir / "preserve_status_override_on_reset").touch()
    (env_b.ctrl_dir / "serve_status_override").write_text(
        "No serve config\nhttps://fnos.tail9dc815.ts.net -> http://127.0.0.1:8010\n",
        encoding="utf-8",
    )

    res_b = env_b.run("close")
    assert res_b.returncode == 1
    assert "CLOSE_FAILED" in res_b.stdout
    assert "CLOSE_RETRY" in env_b.read_log()
    assert "CLOSE_CONFIRMED" not in env_b.read_log()
    assert env_b.state_file.exists()

    (env_b.ctrl_dir / "serve_status_override").unlink()
    (env_b.ctrl_dir / "preserve_status_override_on_reset").unlink()
    _wait_until(
        lambda: (not env_b.serve_state.exists()) and (not env_b.state_file.exists()),
        timeout=20.0,
        desc="contradictory multiline stdout cleared and EMERGENCY closed Serve",
    )
    env_b.cleanup()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_boot_guard_rejects_missing_trailing_newline(expose_env: ExposeTestEnv):
    original = expose_env.boot_guard.read_bytes()
    assert original.endswith(b"\n")
    expose_env.boot_guard.write_bytes(original[:-1])

    res_guard = expose_env.run("boot-guard-status")
    assert res_guard.returncode == 1
    assert "BOOT_GUARD_MISSING" in res_guard.stdout

    res_open = expose_env.run("open", "300")
    assert res_open.returncode == 1
    assert "REFUSING_TO_OPEN" in res_open.stdout

    expose_env.boot_guard.write_bytes(original)
    res_ok = expose_env.run("boot-guard-status")
    assert res_ok.returncode == 0
    assert "BOOT_GUARD_OK" in res_ok.stdout


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_fifo_on_verified_open_and_ack_never_blocks_lock(expose_env: ExposeTestEnv):
    # 1. FIFO on $VERIFIED_OPEN must not block write_verified_open inside `open 300`.
    expose_env.state_dir.mkdir(exist_ok=True)
    os.mkfifo(str(expose_env.verified_open_file))
    res_open = expose_env.run("open", "300", timeout=8.0)
    assert res_open.returncode == 0, res_open.stdout + res_open.stderr
    assert "EXPOSE_OK" in res_open.stdout
    assert expose_env.verified_open_file.is_file() and not expose_env.verified_open_file.is_fifo()

    # 2. FIFO on ack.<nonce> must not block EMERGENCY close-loop and must never retire it early.
    (expose_env.ctrl_dir / "serve_status_override").write_text(UNSAFE_FUNNEL_JSON, encoding="utf-8")
    (expose_env.ctrl_dir / "fail_serve_reset").touch()
    (expose_env.ctrl_dir / "fail_mv_state").touch()
    (expose_env.ctrl_dir / "gate_close_loop_per_attempt").touch()
    assert expose_env.run("renew", "600").returncode == 1
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_close_loop_1").exists(), desc="fifo attempt 1")
    ack_p = _active_ack_path(expose_env)
    os.mkfifo(str(ack_p))
    log_pos = expose_env.log_file.stat().st_size
    (expose_env.ctrl_dir / "release_close_loop_1").touch()
    _wait_until(lambda: (expose_env.ctrl_dir / "reached_close_loop_2").exists(), timeout=20.0, desc="fifo attempt 2")
    tail = expose_env.log_file.read_bytes()[log_pos:].decode("utf-8", "replace")
    assert "CLOSE_RETRY" in tail
    assert "EMERGENCY_SUPERSEDED" not in tail
    (expose_env.ctrl_dir / "gate_close_loop_per_attempt").unlink()
    (expose_env.ctrl_dir / "fail_serve_reset").unlink()
    (expose_env.ctrl_dir / "release_close_loop_2").touch()
    _wait_until(lambda: not expose_env.serve_state.exists(), desc="fifo test EMERGENCY closed Serve")

    # 3. Positive path + multi-open refresh + directory at $VERIFIED_OPEN:
    #    a directory at $VERIFIED_OPEN must NOT prevent ack.<nonce> updates, and
    #    req.<nonce> must stay eligible across multiple subsequent `open` generations.
    env_pos = expose_env.new_env("pos_ack")  # type: ignore[attr-defined]
    (env_pos.ctrl_dir / "fail_nohup").touch()
    (env_pos.ctrl_dir / "fail_nohup_watchdog_only").touch()
    (env_pos.ctrl_dir / "fail_serve_reset").touch()
    (env_pos.ctrl_dir / "gate_close_loop_before_lock").touch()
    env_pos.serve_state.write_text(SAFE_SERVE_JSON, encoding="utf-8")
    assert env_pos.run("open", "300").returncode == 1
    ack_pos = _active_ack_path(env_pos)
    (env_pos.ctrl_dir / "fail_nohup").unlink()
    (env_pos.ctrl_dir / "fail_nohup_watchdog_only").unlink()
    (env_pos.ctrl_dir / "fail_serve_reset").unlink()

    env_pos.verified_open_file.mkdir(exist_ok=True)
    res_pos_1 = env_pos.run("open", "300")
    assert res_pos_1.returncode == 0, res_pos_1.stdout + res_pos_1.stderr
    assert "EXPOSE_OK" in res_pos_1.stdout
    _, tok_pos_1 = env_pos.read_state()
    (env_pos.state_dir / f"adopted.{tok_pos_1}").unlink()

    res_pos_2 = env_pos.run("open", "300")
    assert res_pos_2.returncode == 0, res_pos_2.stdout + res_pos_2.stderr
    assert "EXPOSE_OK" in res_pos_2.stdout
    _, tok_pos_2 = env_pos.read_state()
    assert tok_pos_2 != tok_pos_1
    assert ack_pos.is_file()
    assert tok_pos_2 in ack_pos.read_text(encoding="ascii")
    assert list(env_pos.state_dir.glob("req.*")), "req.<nonce> should stay until EMERGENCY consumes it"

    (env_pos.ctrl_dir / "gate_close_loop_before_lock").unlink()
    _wait_until(lambda: "EMERGENCY_SUPERSEDED" in env_pos.read_log(), desc="subsequent opens retired EMERGENCY")
    assert not ack_pos.exists()
    assert not list(env_pos.state_dir.glob("req.*"))
    assert env_pos.serve_state.exists(), "superseded EMERGENCY must not close new verified open"
    env_pos.cleanup()


@pytest.mark.skipif(sys.platform != "linux", reason="requires Linux util-linux flock, dash, and /proc")
def test_selftest_passes_on_linux_without_skipping(tmp_path: Path):
    src = Path(os.environ.get("EXPOSE_TEST_SCRIPT_OVERRIDE") or str(SCRIPT_PATH))
    temp_copy = tmp_path / "expose-selftest.sh"
    shutil.copy2(src, temp_copy)
    temp_copy.chmod(0o755)
    res = subprocess.run(
        ["/bin/sh", str(temp_copy), "selftest"],
        cwd=str(REPO_ROOT / "backend"),
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert res.returncode == 0, res.stdout + res.stderr
    assert "SELFTEST_PASS" in res.stdout
    assert "  skip  " not in res.stdout
    assert res.stdout.count("  pass  ") >= 16
