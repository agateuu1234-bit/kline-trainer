from __future__ import annotations

import os
import shutil
import tempfile
import unittest
from pathlib import Path

from scripts.quality.tool_runners import (
    DuplicateBlock,
    FunctionMetric,
    ToolExecutionError,
    extract_metric_value,
    normalize_rel_path,
    run_complexipy,
    run_lizard,
    run_ruff,
    run_shellcheck,
    run_swiftlint,
    run_vulture,
)

REPO_ROOT = Path(__file__).resolve().parents[2]


def _write_exe(path: Path, body: str) -> str:
    path.write_text(f"#!/usr/bin/env bash\n{body}\n", encoding="utf-8")
    path.chmod(0o755)
    return str(path)


class ToolRunnersTests(unittest.TestCase):
    def test_normalize_rel_path_resolves_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            real_root = base / "real_root"
            (real_root / "backend" / "app").mkdir(parents=True)
            target = real_root / "backend" / "app" / "mod.py"
            target.write_text("x = 1\n", encoding="utf-8")
            link_root = base / "link_root"
            link_root.symlink_to(real_root)

            self.assertEqual(
                normalize_rel_path(str(target), link_root),
                "backend/app/mod.py",
            )
            self.assertEqual(
                normalize_rel_path("backend/app/mod.py", real_root),
                "backend/app/mod.py",
            )

    def test_extract_metric_value_ruff_and_swiftlint(self) -> None:
        cases = [
            ("C901", "`fn` is too complex (14 > 10)", 14),
            ("PLR0911", "Too many return statements (7 > 6)", 7),
            ("PLR0912", "Too many branches (15 > 12)", 15),
            ("PLR0913", "Too many arguments in function definition (8 > 6)", 8),
            ("PLR0915", "Too many statements (55 > 50)", 55),
            (
                "cyclomatic_complexity",
                "Function should have complexity 10 or less; currently complexity is 14",
                14,
            ),
            (
                "function_body_length",
                "Function body should span 60 lines or less: currently spans 67 lines",
                67,
            ),
            (
                "type_body_length",
                "Class body should span 350 lines or less: currently spans 436 lines",
                436,
            ),
            (
                "file_length",
                "File should contain 1000 lines or less: currently contains 1872",
                1872,
            ),
            (
                "function_parameter_count",
                "Function should have 6 parameters or less: it currently has 7",
                7,
            ),
            (
                "nesting",
                "Functions should be nested to a maximum depth of 3 levels (currently nested 4)",
                4,
            ),
            ("F401", "`os` imported but unused", None),
            ("large_tuple", "Tuples should have at most 3 members", None),
        ]
        for rule, msg, want in cases:
            with self.subTest(rule=rule):
                self.assertEqual(extract_metric_value(rule, msg), want)

    def test_empty_file_lists_return_empty_without_subprocess(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            self.assertEqual(run_ruff("/nonexistent", root / "ruff.toml", [], root), [])
            self.assertEqual(run_swiftlint("/nonexistent", root / ".swiftlint.yml", [], root), [])
            self.assertEqual(run_shellcheck("/nonexistent", [], root), [])
            self.assertEqual(run_lizard("/nonexistent", "python", [], root), ([], []))
            self.assertEqual(
                run_complexipy("/nonexistent", [], root, root / "c", root / "o.json"),
                [],
            )
            self.assertEqual(run_vulture("/nonexistent", [], root), [])

    def test_lizard_parses_functions_and_duplicates_and_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "a.py").write_text("x = 1\n", encoding="utf-8")
            (root / "b.py").write_text("y = 2\n", encoding="utf-8")
            shim = _write_exe(
                root / "lizard_ok",
                """cat <<'OUT'
============================================================
  NLOC    CCN   token  PARAM  length  CogC   NS   location
------------------------------------------------------------
      12      5     40      2      14     6     2 alpha@1-14@a.py
       8      1     30      1       9     0     0 beta@1-9@b.py
2 files analyzed.
==============================================================
Duplicates
===================================
Duplicate block:
--------------------------
a.py:1 ~ 12
b.py:1 ~ 12
^^^^^^^^^^^^^^^^^^^^^^^^^^

Total duplicate rate: 50.00%
OUT
exit 1""",
            )
            funcs, dups = run_lizard(shim, "python", ["a.py", "b.py"], root)
            self.assertEqual(
                funcs,
                [
                    FunctionMetric("a.py", "alpha", 1, 14, 12, 5, 2, 14, cogc=6, nesting=2),
                    FunctionMetric("b.py", "beta", 1, 9, 8, 1, 1, 9, cogc=0, nesting=0),
                ],
            )
            self.assertEqual(
                dups,
                [DuplicateBlock(locations=(("a.py", 1, 12), ("b.py", 1, 12)))],
            )

            shim_zero = _write_exe(root / "lizard_zero", 'echo "0 file analyzed."; exit 0')
            with self.assertRaises(ToolExecutionError):
                run_lizard(shim_zero, "python", ["a.py"], root)

            shim_err = _write_exe(root / "lizard_stderr", 'echo "parse error" >&2; exit 0')
            with self.assertRaises(ToolExecutionError):
                run_lizard(shim_err, "python", ["a.py"], root)

            shim_rc = _write_exe(root / "lizard_rc", "exit 2")
            with self.assertRaises(ToolExecutionError):
                run_lizard(shim_rc, "python", ["a.py"], root)

    def test_complexipy_and_vulture_and_lint_runners_shims(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "mod.py").write_text("x = 1\n", encoding="utf-8")
            (root / "App.swift").write_text("struct A {}\n", encoding="utf-8")
            (root / "run.sh").write_text("#!/usr/bin/env bash\necho ok\n", encoding="utf-8")

            cpx_ok = _write_exe(
                root / "complexipy_ok",
                """out=""
while [ $# -gt 0 ]; do
  if [ "$1" = "--output" ]; then out="$2"; shift 2; continue; fi
  shift
done
echo '[{"function_name":"fn","complexity":17,"line_start":3,"line_end":20,"path":"mod.py"}]' \
  > "$out"
exit 0""",
            )
            cpx = run_complexipy(cpx_ok, ["mod.py"], root, root / "cache", root / "cpx.json")
            self.assertEqual(len(cpx), 1)
            self.assertEqual(cpx[0].cogc, 17)
            self.assertEqual(cpx[0].path, "mod.py")

            cpx_bad = _write_exe(root / "complexipy_bad", 'echo "boom" >&2; exit 1')
            with self.assertRaises(ToolExecutionError):
                run_complexipy(cpx_bad, ["mod.py"], root, root / "cache", root / "cpx2.json")

            vult_ok = _write_exe(
                root / "vulture_ok",
                """echo "mod.py:4: unused variable 'exc_type' (100% confidence)"
echo "mod.py:10: unused function 'dead' (80% confidence)"
exit 3""",
            )
            vf = run_vulture(vult_ok, ["mod.py"], root)
            self.assertEqual(len(vf), 2)
            self.assertEqual(
                (vf[0].path, vf[0].line, vf[0].symbol, vf[0].confidence),
                ("mod.py", 4, "exc_type", 100),
            )

            vult_bad = _write_exe(root / "vulture_bad", 'echo "syntax error" >&2; exit 1')
            with self.assertRaises(ToolExecutionError):
                run_vulture(vult_bad, ["mod.py"], root)

            ruff_bad = _write_exe(root / "ruff_bad", 'echo "bad config" >&2; exit 2')
            with self.assertRaises(ToolExecutionError):
                run_ruff(ruff_bad, root / "ruff.toml", ["mod.py"], root)

            sw_bad = _write_exe(root / "sw_bad", 'echo "NOT JSON"; exit 2')
            with self.assertRaises(ToolExecutionError):
                run_swiftlint(sw_bad, root / ".swiftlint.yml", ["App.swift"], root)

            sh_bad = _write_exe(root / "sh_bad", 'echo "open fail" >&2; exit 2')
            with self.assertRaises(ToolExecutionError):
                run_shellcheck(sh_bad, ["run.sh"], root)

    def test_real_python_tools_smoke(self) -> None:
        venv_bin = REPO_ROOT / ".venv" / "bin"

        def resolve(name: str) -> str | None:
            cand = venv_bin / name
            return str(cand) if cand.exists() else shutil.which(name)

        ruff_bin = resolve("ruff")
        vulture_bin = resolve("vulture")
        lizard_bin = resolve("lizard")
        cpx_bin = resolve("complexipy")
        self.assertIsNotNone(ruff_bin)
        self.assertIsNotNone(vulture_bin)
        self.assertIsNotNone(lizard_bin)
        self.assertIsNotNone(cpx_bin)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "empty.py").write_text("X = 1\n", encoding="utf-8")
            (root / "mod.py").write_text(
                "import os\n\ndef f(x):\n    if x:\n        return 1\n    return 0\n",
                encoding="utf-8",
            )
            diags = run_ruff(str(ruff_bin), REPO_ROOT / "ruff.toml", ["mod.py", "empty.py"], root)
            self.assertTrue(any(d.rule == "F401" and d.path == "mod.py" for d in diags))
            vf = run_vulture(str(vulture_bin), ["mod.py"], root)
            self.assertTrue(any(v.symbol == "os" and v.path == "mod.py" for v in vf))
            funcs, _ = run_lizard(str(lizard_bin), "python", ["empty.py", "mod.py"], root)
            self.assertEqual(len(funcs), 1)
            self.assertEqual(funcs[0].path, "mod.py")
            cpx = run_complexipy(
                str(cpx_bin), ["empty.py", "mod.py"], root, root / "cpx_c", root / "cpx.json"
            )
            self.assertEqual(len(cpx), 1)
            self.assertEqual(cpx[0].path, "mod.py")

    def test_real_shellcheck_smoke(self) -> None:
        sh_bin = os.environ.get("QUALITY_SHELLCHECK_BIN") or shutil.which("shellcheck")
        if not sh_bin:
            if os.uname().sysname == "Linux":
                self.fail("shellcheck must be available on Linux CI")
            self.skipTest("shellcheck not installed on this runner")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bad.sh").write_text("#!/usr/bin/env bash\necho $1\n", encoding="utf-8")
            sh_diags = run_shellcheck(str(sh_bin), ["bad.sh"], root)
            self.assertTrue(any(d.rule == "SC2086" and d.path == "bad.sh" for d in sh_diags))

    def test_real_swiftlint_smoke_when_present(self) -> None:
        sw_bin = os.environ.get("QUALITY_SWIFTLINT_BIN") or shutil.which("swiftlint")
        if not sw_bin:
            self.skipTest("swiftlint not installed on this platform")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "Bad.swift").write_text(
                "func f(x: Int?) -> Int { return x! }\n", encoding="utf-8"
            )
            diags = run_swiftlint(sw_bin, REPO_ROOT / ".swiftlint.yml", ["Bad.swift"], root)
            self.assertTrue(
                any(d.rule == "force_unwrapping" and d.path == "Bad.swift" for d in diags)
            )


if __name__ == "__main__":
    unittest.main()
