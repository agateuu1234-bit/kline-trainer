"""End-to-end tests for scripts/quality-check.sh --incremental."""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REAL_REPO_ROOT = Path(__file__).resolve().parents[2]
QUALITY_CHECK_SH = REAL_REPO_ROOT / "scripts" / "quality-check.sh"


def _tool_env(extra: dict[str, str] | None = None) -> dict[str, str]:
    env = os.environ.copy()
    venv_dir = REAL_REPO_ROOT / ".venv"
    if (venv_dir / "bin" / "ruff").exists():
        env["QUALITY_VENV"] = str(venv_dir)
    else:
        py_bin_dir = str(Path(sys.executable).resolve().parent)
        env["PATH"] = f"{py_bin_dir}{os.pathsep}{env.get('PATH', '')}"
    if extra:
        env.update(extra)
    return env


def _git(repo: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", "-C", str(repo), *args],
        text=True,
        capture_output=True,
        check=True,
    )
    return proc.stdout.strip()


def _init_repo(repo: Path) -> None:
    _git(repo, "init", "-b", "main")
    _git(repo, "config", "user.name", "Test User")
    _git(repo, "config", "user.email", "test@example.com")
    shutil.copy2(REAL_REPO_ROOT / "ruff.toml", repo / "ruff.toml")
    shutil.copy2(REAL_REPO_ROOT / ".swiftlint.yml", repo / ".swiftlint.yml")


def _write(repo: Path, rel_path: str, content: str, executable: bool = False) -> Path:
    target = repo / rel_path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content, encoding="utf-8")
    if executable:
        target.chmod(target.stat().st_mode | stat.S_IXUSR)
    return target


def _commit_all(repo: Path, message: str) -> str:
    _git(repo, "add", "-A")
    _git(repo, "commit", "-m", message)
    return _git(repo, "rev-parse", "HEAD")


def _create_base_repo(repo: Path, files: dict[str, str]) -> str:
    _init_repo(repo)
    for rel_path, content in files.items():
        _write(repo, rel_path, content, executable=rel_path.endswith(".sh"))
    sha = _commit_all(repo, "base")
    _git(repo, "update-ref", "refs/remotes/origin/main", sha)
    _git(repo, "checkout", "-b", "feature/test")
    return sha


def _run_incremental(
    repo: Path,
    json_dir: Path,
    *extra_args: str,
    extra_env: dict[str, str] | None = None,
) -> tuple[subprocess.CompletedProcess[str], dict | None]:
    env = _tool_env({"QUALITY_REPO_ROOT": str(repo), **(extra_env or {})})
    cmd = [
        "bash",
        str(QUALITY_CHECK_SH),
        "--incremental",
        "--base",
        "origin/main",
        "--json-dir",
        str(json_dir),
        *extra_args,
    ]
    proc = subprocess.run(cmd, cwd=repo, env=env, text=True, capture_output=True)
    summary_path = json_dir / "incremental_summary.json"
    summary = (
        json.loads(summary_path.read_text(encoding="utf-8"))
        if summary_path.exists()
        else None
    )
    return proc, summary


def _has_shellcheck() -> bool:
    return bool(os.environ.get("QUALITY_SHELLCHECK_BIN") or shutil.which("shellcheck"))


def _py_and_opt_shell_flags() -> tuple[str, ...]:
    return ("--python", "--shell") if _has_shellcheck() else ("--python",)


def _make_shim_script(directory: Path, name: str, body: str) -> Path:
    path = directory / name
    path.write_text(f"#!/usr/bin/env bash\n{body}\n", encoding="utf-8")
    path.chmod(0o755)
    return path


class IncrementalE2ETests(unittest.TestCase):
    def test_clean_changes_pass_observe_and_lint(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(
                repo,
                {
                    "backend/app.py": 'def greet(name: str) -> str:\n    return f"hi {name}"\n',
                    "scripts/hello.sh": '#!/usr/bin/env bash\nset -euo pipefail\necho "hello"\n',
                },
            )
            _write(
                repo,
                "backend/math_utils.py",
                "def add(a: int, b: int) -> int:\n    return a + b\n",
            )
            _write(
                repo,
                "scripts/hello.sh",
                '#!/usr/bin/env bash\nset -euo pipefail\necho "hello world"\n',
                executable=True,
            )
            _commit_all(repo, "clean changes")

            for mode in ("observe", "lint"):
                json_dir = root / f"out-{mode}"
                args = ("--head", "HEAD", *_py_and_opt_shell_flags(), "--enforce-mode", mode)
                proc, summary = _run_incremental(repo, json_dir, *args)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                assert summary is not None
                self.assertEqual(summary["counts"]["blocking_candidates"], 0)
                self.assertEqual(summary["counts"]["advisory_findings"], 0)
                self.assertTrue((json_dir / "incremental_summary.md").exists())

            # Working tree (no --head) also passes cleanly.
            _write(
                repo,
                "backend/math_utils.py",
                "def add(a: int, b: int) -> int:\n    return a + b + 0\n",
            )
            proc, summary = _run_incremental(
                repo, root / "out-wt", *_py_and_opt_shell_flags(), "--enforce-mode", "lint"
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            assert summary is not None
            self.assertEqual(summary["counts"]["blocking_candidates"], 0)

    def test_newly_introduced_violations_observe_vs_lint_enforce(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(
                repo,
                {
                    "backend/app.py": 'def ok() -> str:\n    return "ok"\n',
                    "scripts/run.sh": '#!/usr/bin/env bash\necho "start"\n',
                },
            )
            _write(
                repo,
                "backend/bad.py",
                "import os\n\n\ndef append_item(items=[]):\n    return items\n",
            )
            _write(
                repo,
                "scripts/run.sh",
                '#!/usr/bin/env bash\nUNUSED_SH="x"\necho $1\n',
                executable=True,
            )
            _commit_all(repo, "add violations")

            obs_proc, obs_summary = _run_incremental(
                repo,
                root / "obs",
                "--head",
                "HEAD",
                *_py_and_opt_shell_flags(),
                "--enforce-mode",
                "observe",
            )
            self.assertEqual(obs_proc.returncode, 0, obs_proc.stderr)
            assert obs_summary is not None
            blocking_rules = {f["rule"] for f in obs_summary["blocking_candidates"]}
            advisory_rules = {f["rule"] for f in obs_summary["advisory_findings"]}
            self.assertIn("F401", blocking_rules)
            self.assertIn("B006", blocking_rules)
            if _has_shellcheck():
                self.assertIn("SC2034", blocking_rules)
                self.assertIn("SC2086", advisory_rules)

            lint_proc, lint_summary = _run_incremental(
                repo,
                root / "lint",
                "--head",
                "HEAD",
                *_py_and_opt_shell_flags(),
                "--enforce-mode",
                "lint",
            )
            self.assertEqual(lint_proc.returncode, 1, lint_proc.stderr)
            assert lint_summary is not None
            expected_min = 3 if _has_shellcheck() else 2
            self.assertGreaterEqual(lint_summary["counts"]["blocking_candidates"], expected_min)

    def test_swiftlint_shim_advisory_vs_blocking_enforce(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"backend/app.py": "def ok() -> int:\n    return 1\n"})
            _write(
                repo,
                "ios/Contracts/Sources/Feature.swift",
                "struct Feature {\n    let x = Int(1)\n}\n",
            )
            _commit_all(repo, "add swift file")
            shim_dir = root / "shims"
            shim_dir.mkdir()
            swift_adv = _make_shim_script(
                shim_dir,
                "swiftlint_adv",
                (
                    'if [[ "$1" == "lint" ]]; then '
                    'printf \'[{"file":"ios/Contracts/Sources/Feature.swift",'
                    '"line":2,"character":1,'
                    '"severity":"Warning","rule_id":"force_unwrapping",'
                    '"reason":"Avoid force unwrap"}]\'; fi'
                ),
            )
            p_adv, s_adv = _run_incremental(
                repo,
                root / "swift-adv",
                "--head",
                "HEAD",
                "--swift",
                "--enforce-mode",
                "lint",
                extra_env={"QUALITY_SWIFTLINT_BIN": str(swift_adv)},
            )
            self.assertEqual(p_adv.returncode, 0, p_adv.stderr)
            assert s_adv is not None
            self.assertEqual(s_adv["counts"]["blocking_candidates"], 0)
            self.assertEqual(s_adv["counts"]["advisory_findings"], 1)

            swift_blk = _make_shim_script(
                shim_dir,
                "swiftlint_blk",
                (
                    'if [[ "$1" == "lint" ]]; then '
                    'printf \'[{"file":"ios/Contracts/Sources/Feature.swift",'
                    '"line":2,"character":1,'
                    '"severity":"Error","rule_id":"force_cast",'
                    '"reason":"Force cast should be avoided"}]\'; fi'
                ),
            )
            p_blk, s_blk = _run_incremental(
                repo,
                root / "swift-blk",
                "--head",
                "HEAD",
                "--swift",
                "--enforce-mode",
                "lint",
                extra_env={"QUALITY_SWIFTLINT_BIN": str(swift_blk)},
            )
            self.assertEqual(p_blk.returncode, 1, p_blk.stderr)
            assert s_blk is not None
            self.assertEqual(s_blk["counts"]["blocking_candidates"], 1)

    def test_shellcheck_shim_warning_vs_info_enforce(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"backend/app.py": "def ok() -> int:\n    return 1\n"})
            _write(repo, "scripts/added.sh", "#!/usr/bin/env bash\necho changed\n", executable=True)
            _commit_all(repo, "add shell script")
            shim_dir = root / "shims"
            shim_dir.mkdir()

            sc_info = _make_shim_script(
                shim_dir,
                "shellcheck_info",
                (
                    'printf \'[{"file":"scripts/added.sh","line":2,"column":6,'
                    '"level":"info","code":2086,"message":"Double quote"}]\''
                ),
            )
            p_info, s_info = _run_incremental(
                repo,
                root / "sc-info",
                "--head",
                "HEAD",
                "--shell",
                "--enforce-mode",
                "lint",
                extra_env={"QUALITY_SHELLCHECK_BIN": str(sc_info)},
            )
            self.assertEqual(p_info.returncode, 0, p_info.stderr)
            assert s_info is not None
            self.assertEqual(s_info["counts"]["blocking_candidates"], 0)
            self.assertEqual(s_info["counts"]["advisory_findings"], 1)

            sc_warn = _make_shim_script(
                shim_dir,
                "shellcheck_warn",
                (
                    'printf \'[{"file":"scripts/added.sh","line":2,"column":1,'
                    '"level":"warning","code":2034,"message":"Unused var"}]\''
                ),
            )
            p_warn, s_warn = _run_incremental(
                repo,
                root / "sc-warn",
                "--head",
                "HEAD",
                "--shell",
                "--enforce-mode",
                "lint",
                extra_env={"QUALITY_SHELLCHECK_BIN": str(sc_warn)},
            )
            self.assertEqual(p_warn.returncode, 1, p_warn.stderr)
            assert s_warn is not None
            self.assertEqual(s_warn["counts"]["blocking_candidates"], 1)

    def test_unchanged_legacy_debt_ignored_and_counted_as_pre_existing(self) -> None:
        legacy_py = (
            "import sys\n\n\n"
            "def legacy_fn(items=[]):\n"
            "    return items\n\n\n"
            "def _unused_legacy() -> int:\n"
            "    return 1\n\n\n"
            "def touched_fn() -> int:\n"
            "    return 1\n"
        )
        # Keep _unused_legacy untouched and only edit touched_fn:
        updated_py = legacy_py[:-10] + "return 2\n"
        legacy_sh = '#!/usr/bin/env bash\necho $1\necho "ok"\n'
        updated_sh = '#!/usr/bin/env bash\necho $1\necho "still ok"\n'

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"backend/mod.py": legacy_py, "scripts/legacy.sh": legacy_sh})
            _write(repo, "backend/mod.py", updated_py)
            _write(repo, "scripts/legacy.sh", updated_sh, executable=True)
            _commit_all(repo, "clean edit beside legacy debt")

            proc, summary = _run_incremental(
                repo,
                root / "out",
                "--head",
                "HEAD",
                *_py_and_opt_shell_flags(),
                "--enforce-mode",
                "lint",
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            assert summary is not None
            self.assertEqual(summary["counts"]["blocking_candidates"], 0)
            self.assertEqual(summary["counts"]["advisory_findings"], 0)
            self.assertGreater(summary["counts"]["pre_existing_debt"], 0)

    def test_worsened_complexity_in_existing_function_detected_as_advisory(self) -> None:
        base_lines = ["def evaluate(x: int) -> int:"]
        for i in range(1, 11):
            kw = "if" if i == 1 else "elif"
            base_lines.append(f"    {kw} x == {i}:")
            base_lines.append(f"        return {i * 10}")
        base_lines.append("    return 0")
        base_code = "\n".join(base_lines) + "\n"

        head_lines = base_lines[:-1] + [
            "    elif x == 11:",
            "        return 110",
            "    elif x == 12:",
            "        return 120",
            "    return 0",
        ]
        head_code = "\n".join(head_lines) + "\n"

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"backend/calc.py": base_code})
            _write(repo, "backend/calc.py", head_code)
            _commit_all(repo, "worsen evaluate complexity")

            proc, summary = _run_incremental(
                repo, root / "out", "--head", "HEAD", "--python", "--enforce-mode", "lint"
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            assert summary is not None
            self.assertEqual(summary["counts"]["blocking_candidates"], 0)
            comp_findings = [
                f
                for f in summary["advisory_findings"]
                if f["category"] == "complexity" and "evaluate" in f["message"]
            ]
            self.assertTrue(comp_findings, summary["advisory_findings"])

    def test_renamed_and_deleted_files_handled_cleanly(self) -> None:
        legacy_with_debt = 'import os\n\n\ndef value() -> str:\n    return "v"\n'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(
                repo,
                {
                    "backend/old_pure.py": legacy_with_debt,
                    "backend/old_mod.py": legacy_with_debt,
                    "backend/to_delete.py": "import sys\n",
                    "scripts/to_delete.sh": "#!/usr/bin/env bash\necho $MISSING\n",
                },
            )
            _git(repo, "mv", "backend/old_pure.py", "backend/new_pure.py")
            _git(repo, "mv", "backend/old_mod.py", "backend/new_mod.py")
            _write(
                repo,
                "backend/new_mod.py",
                legacy_with_debt + "\ndef added(xs=[]):\n    return xs\n",
            )
            _git(repo, "rm", "backend/to_delete.py", "scripts/to_delete.sh")
            _commit_all(repo, "rename pure, rename+violation, delete")

            proc, summary = _run_incremental(
                repo,
                root / "out",
                "--head",
                "HEAD",
                "--python",
                "--shell",
                "--enforce-mode",
                "lint",
            )
            self.assertEqual(proc.returncode, 1, proc.stderr)
            assert summary is not None
            blocking = summary["blocking_candidates"]
            self.assertEqual(len(blocking), 1, blocking)
            self.assertEqual(blocking[0]["path"], "backend/new_mod.py")
            self.assertEqual(blocking[0]["rule"], "B006")
            self.assertTrue(all(f["path"] != "backend/new_pure.py" for f in blocking))

    def test_diagnostics_outside_modified_lines_caused_by_changes(self) -> None:
        base_py_unused = "import json\n\n\ndef encode() -> str:\n    return json.dumps({})\n"
        head_py_unused = 'import json\n\n\ndef encode() -> str:\n    return "{}"\n'

        # Function starts on line 1; edit only near bottom crosses CCN > 10 on line 1.
        base_complex = ["def gate(n: int) -> int:"]
        for i in range(1, 10):
            kw = "if" if i == 1 else "elif"
            base_complex.append(f"    {kw} n == {i}:")
            base_complex.append(f"        return {i}")
        base_complex.append("    return 0")
        head_complex = base_complex[:-1] + [
            "    elif n == 10:",
            "        return 10",
            "    elif n == 11:",
            "        return 11",
            "    return 0",
        ]

        base_sh = '#!/usr/bin/env bash\nUNUSED_VAR="abc"\necho "body"\necho "$UNUSED_VAR"\n'
        head_sh = '#!/usr/bin/env bash\nUNUSED_VAR="abc"\necho "body"\necho "done"\n'

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(
                repo,
                {
                    "backend/unused_imp.py": base_py_unused,
                    "backend/gate_mod.py": "\n".join(base_complex) + "\n",
                    "scripts/unused.sh": base_sh,
                },
            )
            _write(repo, "backend/unused_imp.py", head_py_unused)
            _write(repo, "backend/gate_mod.py", "\n".join(head_complex) + "\n")
            _write(repo, "scripts/unused.sh", head_sh, executable=True)
            _commit_all(repo, "trigger diagnostics on untouched lines")

            proc, summary = _run_incremental(
                repo,
                root / "out",
                "--head",
                "HEAD",
                *_py_and_opt_shell_flags(),
                "--enforce-mode",
                "lint",
            )
            self.assertEqual(proc.returncode, 1, proc.stderr)
            assert summary is not None
            blocking_rules = {(f["path"], f["rule"]) for f in summary["blocking_candidates"]}
            self.assertIn(("backend/unused_imp.py", "F401"), blocking_rules)
            if _has_shellcheck():
                self.assertIn(("scripts/unused.sh", "SC2034"), blocking_rules)

            c901_or_lizard = [
                f
                for f in summary["advisory_findings"]
                if f["path"] == "backend/gate_mod.py"
                and (f["rule"] == "C901" or f["category"] == "complexity")
            ]
            self.assertTrue(c901_or_lizard, summary["advisory_findings"])

    def test_empty_and_irrelevant_changes_exit_zero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"README.md": "# Title\n"})

            # Empty diff (HEAD == origin/main)
            p_empty, s_empty = _run_incremental(
                repo,
                root / "empty",
                "--head",
                "HEAD",
                "--python",
                "--shell",
                "--enforce-mode",
                "lint",
            )
            self.assertEqual(p_empty.returncode, 0, p_empty.stderr)
            assert s_empty is not None
            self.assertEqual(s_empty["changed_files_total"], 0)
            self.assertEqual(s_empty["analyzed_files"], [])

            # Docs-only change
            _write(repo, "README.md", "# Title\n\nUpdated docs.\n")
            _commit_all(repo, "docs only")
            p_docs, s_docs = _run_incremental(
                repo,
                root / "docs",
                "--head",
                "HEAD",
                "--python",
                "--shell",
                "--enforce-mode",
                "lint",
            )
            self.assertEqual(p_docs.returncode, 0, p_docs.stderr)
            assert s_docs is not None
            self.assertEqual(s_docs["changed_files_total"], 1)
            self.assertEqual(s_docs["analyzed_files"], [])

    def test_tool_and_git_execution_failures_exit_two(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"backend/app.py": "def ok() -> int:\n    return 1\n"})
            _write(repo, "backend/app.py", "def ok() -> int:\n    return 2\n")
            _commit_all(repo, "modify python file")

            # Bad --base
            p_bad_base = subprocess.run(
                [
                    "bash",
                    str(QUALITY_CHECK_SH),
                    "--incremental",
                    "--base",
                    "refs/does-not-exist",
                    "--python",
                ],
                cwd=repo,
                env=_tool_env({"QUALITY_REPO_ROOT": str(repo)}),
                text=True,
                capture_output=True,
            )
            self.assertEqual(p_bad_base.returncode, 2, p_bad_base.stderr)

            # Invalid --enforce-mode
            p_bad_mode, _ = _run_incremental(repo, root / "bad-mode", "--enforce-mode", "strict")
            self.assertEqual(p_bad_mode.returncode, 2, p_bad_mode.stderr)

            # Missing tool binary
            p_missing, _ = _run_incremental(
                repo,
                root / "missing-bin",
                "--head",
                "HEAD",
                "--python",
                extra_env={"QUALITY_RUFF_BIN": str(root / "no-such-ruff")},
            )
            self.assertEqual(p_missing.returncode, 2, p_missing.stderr)

            # Crashing tool shim
            shim_dir = root / "shims"
            shim_dir.mkdir()
            bad_ruff = _make_shim_script(shim_dir, "ruff_crash", 'echo "boom" >&2\nexit 2')
            p_crash, _ = _run_incremental(
                repo,
                root / "crash-bin",
                "--head",
                "HEAD",
                "--python",
                extra_env={"QUALITY_RUFF_BIN": str(bad_ruff)},
            )
            self.assertEqual(p_crash.returncode, 2, p_crash.stderr)

    def test_real_swiftlint_incremental_when_available(self) -> None:
        swiftlint_bin = os.environ.get("QUALITY_SWIFTLINT_BIN") or shutil.which("swiftlint")
        if not swiftlint_bin:
            self.skipTest("swiftlint not installed in environment")

        legacy_swift = (
            "func legacyCast(_ v: Any) -> String {\n"
            "    return v as! String\n"
            "}\n\n"
            "func touchedClean() -> Int {\n"
            "    return 1\n"
            "}\n"
        )
        updated_swift = (
            "func legacyCast(_ v: Any) -> String {\n"
            "    return v as! String\n"
            "}\n\n"
            "func touchedClean() -> Int {\n"
            "    return 2\n"
            "}\n\n"
            "func newlyBroken(_ x: Any) -> Int {\n"
            "    return x as! Int\n"
            "}\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "repo"
            repo.mkdir()
            _create_base_repo(repo, {"ios/Contracts/Sources/Demo.swift": legacy_swift})
            _write(repo, "ios/Contracts/Sources/Demo.swift", updated_swift)
            _commit_all(repo, "add force_cast alongside legacy force_cast")

            proc, summary = _run_incremental(
                repo,
                root / "swift-real",
                "--head",
                "HEAD",
                "--swift",
                "--enforce-mode",
                "lint",
                extra_env={"QUALITY_SWIFTLINT_BIN": swiftlint_bin},
            )
            self.assertEqual(proc.returncode, 1, proc.stderr)
            assert summary is not None
            blocking = summary["blocking_candidates"]
            self.assertEqual(len(blocking), 1, blocking)
            self.assertEqual(blocking[0]["rule"], "force_cast")
            self.assertGreaterEqual(blocking[0]["line"], 9)
            self.assertGreaterEqual(summary["counts"]["pre_existing_debt"], 1)


if __name__ == "__main__":
    unittest.main()
