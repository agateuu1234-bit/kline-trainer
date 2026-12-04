from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from scripts.quality.diff_analyzer import (
    classify_complexity_deltas,
    classify_duplication,
    classify_lint_diagnostics,
    classify_vulture,
    is_blocking_candidate,
)
from scripts.quality.git_diff import ChangedFile, DiffHunk, FileDiffHunks
from scripts.quality.structural import analyze_file_sizes, analyze_python_coupling
from scripts.quality.tool_runners import (
    DuplicateBlock,
    FunctionMetric,
    LintDiagnostic,
    VultureFinding,
)


class DiffAnalyzerTests(unittest.TestCase):
    def test_blocking_candidate_policy_python_swift_shell(self) -> None:
        blocking_cases = [
            (
                "python",
                "production",
                LintDiagnostic("ruff", "a.py", 1, 1, "F401", "error", "unused"),
            ),
            ("python", "tests", LintDiagnostic("ruff", "t.py", 1, 1, "F841", "error", "unused")),
            ("python", "scripts", LintDiagnostic("ruff", "s.py", 1, 1, "B006", "error", "mutable")),
            ("python", "production", LintDiagnostic("ruff", "a.py", 1, 1, "E711", "error", "None")),
            (
                "python",
                "production",
                LintDiagnostic("ruff", "a.py", 1, 1, "E999", "error", "Syntax"),
            ),
            (
                "swift",
                "production",
                LintDiagnostic("swiftlint", "A.swift", 1, 1, "force_try", "error", "try!"),
            ),
            (
                "swift",
                "production",
                LintDiagnostic("swiftlint", "A.swift", 1, 1, "force_cast", "error", "as!"),
            ),
            (
                "swift",
                "tests",
                LintDiagnostic(
                    "swiftlint", "T.swift", 1, 1, "unused_closure_parameter", "warning", "unused"
                ),
            ),
            (
                "shell",
                "operational",
                LintDiagnostic("shellcheck", "a.sh", 1, 1, "SC2086", "warning", "quote"),
            ),
            (
                "shell",
                "tests",
                LintDiagnostic("shellcheck", "t.sh", 1, 1, "SC2068", "error", "array"),
            ),
        ]
        advisory_cases = [
            (
                "python",
                "production",
                LintDiagnostic("ruff", "a.py", 1, 1, "C901", "error", "complex", 12),
            ),
            ("python", "production", LintDiagnostic("ruff", "a.py", 1, 1, "E501", "error", "long")),
            (
                "python",
                "production",
                LintDiagnostic("ruff", "a.py", 1, 1, "SIM102", "error", "sim"),
            ),
            (
                "python",
                "production",
                LintDiagnostic("ruff", "a.py", 1, 1, "B028", "error", "stacklevel"),
            ),
            (
                "swift",
                "production",
                LintDiagnostic("swiftlint", "A.swift", 1, 1, "force_unwrapping", "warning", "!"),
            ),
            (
                "swift",
                "production",
                LintDiagnostic(
                    "swiftlint", "A.swift", 1, 1, "cyclomatic_complexity", "warning", "12", 12
                ),
            ),
            (
                "swift",
                "tests",
                LintDiagnostic("swiftlint", "T.swift", 1, 1, "force_try", "error", "try!"),
            ),
            (
                "swift",
                "tests",
                LintDiagnostic("swiftlint", "T.swift", 1, 1, "force_cast", "error", "as!"),
            ),
            (
                "shell",
                "operational",
                LintDiagnostic("shellcheck", "a.sh", 1, 1, "SC2016", "info", "expr"),
            ),
            (
                "shell",
                "operational",
                LintDiagnostic("shellcheck", "a.sh", 1, 1, "SC2086", "style", "style"),
            ),
        ]
        for eco, scope, diag in blocking_cases:
            with self.subTest(blocking=(eco, scope, diag.rule)):
                self.assertTrue(is_blocking_candidate(diag, eco, scope))
        for eco, scope, diag in advisory_cases:
            with self.subTest(advisory=(eco, scope, diag.rule)):
                self.assertFalse(is_blocking_candidate(diag, eco, scope))

    def test_lint_added_modified_outside_lines_worsened_reindent(self) -> None:
        added = ChangedFile("backend/app/new.py", "A", None, "python", "production")
        b_add, a_add, pre_add = classify_lint_diagnostics(
            added,
            None,
            [],
            [
                LintDiagnostic("ruff", "backend/app/new.py", 1, 1, "F401", "error", "unused"),
                LintDiagnostic("ruff", "backend/app/new.py", 5, 1, "E501", "error", "long"),
            ],
        )
        self.assertEqual(len(b_add), 1)
        self.assertEqual(len(a_add), 1)
        self.assertEqual(pre_add, 0)

        renamed = ChangedFile(
            "backend/app/new_name.py", "R", "backend/app/old_name.py", "python", "production"
        )
        hunks = FileDiffHunks(
            path="backend/app/new_name.py",
            old_path="backend/app/old_name.py",
            changed_head_lines=frozenset({10}),
            hunks=(DiffHunk(old_start=10, old_count=1, new_start=10, new_count=1),),
        )
        base_diags = [
            # Unchanged legacy line 3 (not worsened)
            LintDiagnostic("ruff", "backend/app/new_name.py", 3, 1, "E501", "error", "long"),
            # Legacy C901 on line 5 that worsens 12 -> 14
            LintDiagnostic(
                "ruff",
                "backend/app/new_name.py",
                5,
                1,
                "C901",
                "error",
                "`fn` is too complex (12 > 10)",
                12,
            ),
            # Re-indented identical diagnostic on line 10
            LintDiagnostic(
                "ruff", "backend/app/new_name.py", 10, 5, "B006", "error", "mutable default"
            ),
        ]
        head_diags = [
            # F401 triggered on line 1 (outside modified line 10!)
            LintDiagnostic(
                "ruff", "backend/app/new_name.py", 1, 8, "F401", "error", "`os` imported"
            ),
            # Legacy E501 still on line 3 -> filtered
            LintDiagnostic("ruff", "backend/app/new_name.py", 3, 1, "E501", "error", "long"),
            # Worsened C901 on line 5 -> advisory worsened
            LintDiagnostic(
                "ruff",
                "backend/app/new_name.py",
                5,
                1,
                "C901",
                "error",
                "`fn` is too complex (14 > 10)",
                14,
            ),
            # Re-indented identical B006 on line 10 -> filtered
            LintDiagnostic(
                "ruff", "backend/app/new_name.py", 10, 9, "B006", "error", "mutable default"
            ),
            # Newly added F841 on line 10 -> blocking changed_line
            LintDiagnostic("ruff", "backend/app/new_name.py", 10, 9, "F841", "error", "unused var"),
        ]
        blk, adv, pre = classify_lint_diagnostics(renamed, hunks, base_diags, head_diags)
        self.assertEqual(pre, 2)
        self.assertEqual(
            [(f.rule, f.change_kind) for f in blk],
            [("F401", "outside_changed_lines"), ("F841", "changed_line")],
        )
        self.assertEqual([(f.rule, f.change_kind) for f in adv], [("C901", "worsened")])

    def test_complexity_deltas_new_worsened_and_unchanged_hotspot(self) -> None:
        mod = ChangedFile("backend/app/core.py", "M", None, "python", "production")
        hunks = FileDiffHunks(
            path="backend/app/core.py",
            old_path="backend/app/core.py",
            changed_head_lines=frozenset({20}),
            hunks=(DiffHunk(19, 0, 20, 1),),
        )
        base_liz = [
            FunctionMetric(
                "backend/app/core.py", "legacy_hot", 5, 25, 20, 12, 2, 21, cogc=14, nesting=2
            ),
            FunctionMetric(
                "backend/app/core.py", "unchanged_hot", 40, 80, 35, 20, 2, 41, cogc=25, nesting=4
            ),
        ]
        head_liz = [
            # Worsened CCN 12 -> 14 even though header line 5 wasn't changed
            FunctionMetric(
                "backend/app/core.py", "legacy_hot", 5, 26, 21, 14, 2, 22, cogc=17, nesting=2
            ),
            # Unchanged hotspot shifted down by 1 line (41..81)
            FunctionMetric(
                "backend/app/core.py", "unchanged_hot", 41, 81, 35, 20, 2, 41, cogc=25, nesting=4
            ),
            # Brand new complex function
            FunctionMetric(
                "backend/app/core.py", "added_fn", 90, 105, 14, 11, 2, 16, cogc=16, nesting=2
            ),
        ]
        base_cpx = [
            FunctionMetric("backend/app/core.py", "legacy_hot", 5, 25, 21, 0, 0, 21, cogc=16),
            FunctionMetric("backend/app/core.py", "unchanged_hot", 40, 80, 41, 0, 0, 41, cogc=28),
        ]
        head_cpx = [
            FunctionMetric("backend/app/core.py", "legacy_hot", 5, 26, 22, 0, 0, 22, cogc=19),
            FunctionMetric("backend/app/core.py", "unchanged_hot", 41, 81, 41, 0, 0, 41, cogc=28),
            FunctionMetric("backend/app/core.py", "added_fn", 90, 105, 16, 0, 0, 16, cogc=18),
        ]
        findings, pre = classify_complexity_deltas(
            mod, hunks, base_liz, head_liz, base_cpx, head_cpx
        )
        self.assertEqual(pre, 2)
        summary = sorted((f.tool, f.rule, f.change_kind) for f in findings)
        self.assertEqual(
            summary,
            [
                ("complexipy", "cognitive_complexity", "new_function"),
                ("complexipy", "cognitive_complexity", "worsened"),
                ("lizard", "complexity_threshold", "new_function"),
                ("lizard", "complexity_threshold", "worsened"),
            ],
        )

    def test_duplication_new_vs_pre_existing(self) -> None:
        mod = ChangedFile("backend/app/core.py", "M", None, "python", "production")
        changed_by_path = {mod.path: mod}
        hunks_by_path = {
            mod.path: FileDiffHunks(
                path=mod.path,
                old_path=mod.path,
                changed_head_lines=frozenset({50, 51}),
                hunks=(DiffHunk(50, 2, 50, 2),),
            )
        }
        base_blocks = [
            DuplicateBlock((("backend/app/core.py", 10, 20), ("backend/app/other.py", 10, 20))),
        ]
        head_blocks = [
            # Pre-existing untouched block
            DuplicateBlock((("backend/app/core.py", 10, 20), ("backend/app/other.py", 10, 20))),
            # Newly added block overlapping changed lines 50..51
            DuplicateBlock((("backend/app/core.py", 48, 60), ("backend/app/other.py", 30, 42))),
        ]
        findings, pre = classify_duplication(
            changed_by_path, hunks_by_path, base_blocks, head_blocks
        )
        self.assertEqual(pre, 1)
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].change_kind, "new_block")

    def test_vulture_new_vs_exit_protocol_false_positive(self) -> None:
        mod = ChangedFile("backend/qmt_staging.py", "M", None, "python", "production")
        changed_by_path = {mod.path: mod}
        hunks_by_path = {
            mod.path: FileDiffHunks(
                path=mod.path,
                old_path=mod.path,
                changed_head_lines=frozenset({10}),
                hunks=(DiffHunk(10, 1, 10, 1),),
            )
        }
        head_lines = {
            mod.path: [
                "class Session:",
                "    def __exit__(self, exc_type, exc_val, tb):",
                "        return False",
                "def dead_helper():",
                "    pass",
            ]
        }
        head_vf = [
            VultureFinding(mod.path, 2, "unused variable", "exc_type", 100, "unused 'exc_type'"),
            VultureFinding(mod.path, 2, "unused variable", "tb", 100, "unused 'tb'"),
            VultureFinding(
                mod.path, 4, "unused function", "dead_helper", 80, "unused 'dead_helper'"
            ),
        ]
        adv, fps, pre = classify_vulture(changed_by_path, hunks_by_path, [], head_vf, head_lines)
        self.assertEqual(pre, 0)
        self.assertEqual(len(fps), 2)
        self.assertEqual(len(adv), 1)
        self.assertEqual(adv[0].rule, "unused_function")

    def test_structural_file_size_and_python_ast_coupling(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base_root = Path(td) / "base"
            head_root = Path(td) / "head"
            (base_root / "backend" / "app").mkdir(parents=True)
            (head_root / "backend" / "app").mkdir(parents=True)

            # Base: legacy big file (510 lines), existing cycle c1 <-> c2, existing private ref
            (base_root / "backend" / "big.py").write_text("x = 1\n" * 510, encoding="utf-8")
            (base_root / "backend" / "c1.py").write_text("import c2\n", encoding="utf-8")
            (base_root / "backend" / "c2.py").write_text("import c1\n", encoding="utf-8")
            (base_root / "backend" / "a.py").write_text("x = 1\n", encoding="utf-8")
            (base_root / "backend" / "b.py").write_text("import a\n", encoding="utf-8")

            # big.py grows +30 -> flagged; a.py adds cycle a <-> b and b._secret
            (head_root / "backend" / "big.py").write_text("x = 1\n" * 540, encoding="utf-8")
            (head_root / "backend" / "c1.py").write_text("import c2\n", encoding="utf-8")
            (head_root / "backend" / "c2.py").write_text("import c1\n", encoding="utf-8")
            (head_root / "backend" / "a.py").write_text(
                "import b\ndef f():\n    return b._secret()\n", encoding="utf-8"
            )
            (head_root / "backend" / "b.py").write_text(
                "import a\ndef _secret(): return 1\n", encoding="utf-8"
            )

            changed = [
                ChangedFile("backend/big.py", "M", None, "python", "production"),
                ChangedFile("backend/a.py", "M", None, "python", "production"),
            ]
            size_findings = analyze_file_sizes(changed, base_root, head_root)
            self.assertEqual(
                [(f.path, f.rule) for f in size_findings],
                [("backend/big.py", "file_size_growth")],
            )

            prod_files = [
                "backend/a.py",
                "backend/b.py",
                "backend/big.py",
                "backend/c1.py",
                "backend/c2.py",
            ]
            coupling_findings, pre_cycles = analyze_python_coupling(
                changed, base_root, head_root, prod_files, prod_files
            )
            self.assertEqual(pre_cycles, 1)
            rules = sorted((f.rule, f.path) for f in coupling_findings)
            self.assertIn(("new_import_cycle", "backend/a.py"), rules)
            self.assertIn(("new_private_coupling", "backend/a.py"), rules)

    def test_lint_base_diagnostic_consumed_only_once(self) -> None:
        mod = ChangedFile("backend/app.py", "M", None, "python", "production")
        # Hunk spans old [4, 7) and new [5, 7); head line 4 is unchanged (4 -> 4).
        # Case 1: unchanged line 4 claims the single base diag via exact match, so line 5 is new.
        # Case 2: inside one hunk, one base diag cannot suppress two head diags.
        hunks = FileDiffHunks(
            path=mod.path,
            old_path=mod.path,
            changed_head_lines=frozenset({5, 6}),
            hunks=(DiffHunk(4, 3, 5, 2),),
        )
        base = [LintDiagnostic("ruff", mod.path, 4, 1, "F401", "error", "`os` imported but unused")]
        head = [
            LintDiagnostic("ruff", mod.path, 4, 1, "F401", "error", "`os` imported but unused"),
            LintDiagnostic("ruff", mod.path, 5, 1, "F401", "error", "`os` imported but unused"),
        ]
        blk, adv, pre = classify_lint_diagnostics(mod, hunks, base, head)
        self.assertEqual(pre, 1)
        self.assertEqual(len(blk), 1)
        self.assertEqual(blk[0].line, 5)
        self.assertEqual(adv, [])

        # Two in-hunk diags against one base diag also consume the base diag only once.
        head_both_in_hunk = [
            LintDiagnostic("ruff", mod.path, 5, 1, "F401", "error", "`os` imported but unused"),
            LintDiagnostic("ruff", mod.path, 6, 1, "F401", "error", "`os` imported but unused"),
        ]
        blk2, adv2, pre2 = classify_lint_diagnostics(mod, hunks, base, head_both_in_hunk)
        self.assertEqual(pre2, 1)
        self.assertEqual(len(blk2), 1)
        self.assertEqual(blk2[0].line, 6)
        self.assertEqual(adv2, [])

    def test_structural_coupling_renamed_module_no_false_positives(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base_root = Path(td) / "base"
            head_root = Path(td) / "head"
            (base_root / "backend").mkdir(parents=True)
            (head_root / "backend").mkdir(parents=True)

            (base_root / "backend" / "old_c1.py").write_text("import old_c2\n", encoding="utf-8")
            (base_root / "backend" / "old_c2.py").write_text("import old_c1\n", encoding="utf-8")
            (base_root / "backend" / "old_target.py").write_text(
                "def _secret():\n    return 1\n", encoding="utf-8"
            )
            (base_root / "backend" / "caller.py").write_text(
                "import old_target\ndef g():\n    return old_target._secret()\n", encoding="utf-8"
            )

            (head_root / "backend" / "new_c1.py").write_text("import old_c2\n", encoding="utf-8")
            (head_root / "backend" / "old_c2.py").write_text("import new_c1\n", encoding="utf-8")
            (head_root / "backend" / "new_target.py").write_text(
                "def _secret():\n    return 1\n", encoding="utf-8"
            )
            (head_root / "backend" / "caller.py").write_text(
                "import new_target\ndef g():\n    return new_target._secret()\n", encoding="utf-8"
            )

            changed = [
                ChangedFile("backend/new_c1.py", "R", "backend/old_c1.py", "python", "production"),
                ChangedFile("backend/old_c2.py", "M", None, "python", "production"),
                ChangedFile(
                    "backend/new_target.py", "R", "backend/old_target.py", "python", "production"
                ),
                ChangedFile("backend/caller.py", "M", None, "python", "production"),
            ]
            base_prod = [
                "backend/caller.py",
                "backend/old_c1.py",
                "backend/old_c2.py",
                "backend/old_target.py",
            ]
            head_prod = [
                "backend/caller.py",
                "backend/new_c1.py",
                "backend/new_target.py",
                "backend/old_c2.py",
            ]
            findings, pre_cycles = analyze_python_coupling(
                changed, base_root, head_root, base_prod, head_prod
            )
            self.assertEqual(findings, [])
            self.assertEqual(pre_cycles, 1)


if __name__ == "__main__":
    unittest.main()
