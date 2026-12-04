from __future__ import annotations

import subprocess
import tempfile
import unittest
from pathlib import Path

from scripts.quality.git_diff import (
    GitContextError,
    classify_path,
    collect_changed_files,
    list_scope_files_at_rev,
    materialize_files_from_rev,
    parse_diff_hunks,
    resolve_git_context,
)


def _git(repo: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", *args],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
    )
    return proc.stdout.strip()


def _init_repo(tmp: Path) -> Path:
    repo = tmp / "repo"
    repo.mkdir()
    _git(repo, "init", "-b", "main")
    _git(repo, "config", "user.email", "test@example.com")
    _git(repo, "config", "user.name", "Test User")
    (repo / "backend" / "app").mkdir(parents=True)
    (repo / "backend" / "app" / "core.py").write_text(
        "\n".join(f"line_{i} = {i}" for i in range(1, 16)) + "\n",
        encoding="utf-8",
    )
    (repo / "docs").mkdir()
    (repo / "docs" / "note.py").write_text("x = 1\n", encoding="utf-8")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-m", "init")
    return repo


class GitDiffTests(unittest.TestCase):
    def test_resolve_context_merge_base_when_main_advances(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = _init_repo(Path(td))
            base_sha = _git(repo, "rev-parse", "HEAD")
            _git(repo, "checkout", "-b", "feat")
            (repo / "backend" / "app" / "feat.py").write_text("x = 1\n", encoding="utf-8")
            _git(repo, "add", "backend/app/feat.py")
            _git(repo, "commit", "-m", "feat")
            feat_sha = _git(repo, "rev-parse", "HEAD")

            _git(repo, "checkout", "main")
            (repo / "backend" / "app" / "other.py").write_text("y = 2\n", encoding="utf-8")
            _git(repo, "add", "backend/app/other.py")
            _git(repo, "commit", "-m", "advance main")

            ctx = resolve_git_context(repo, "main", feat_sha)
            self.assertEqual(ctx.effective_base, base_sha)
            self.assertFalse(ctx.is_prospective_merge)

    def test_resolve_context_prospective_merge_commit(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = _init_repo(Path(td))
            init_sha = _git(repo, "rev-parse", "HEAD")
            _git(repo, "checkout", "-b", "feat")
            (repo / "backend" / "app" / "feat.py").write_text("x = 1\n", encoding="utf-8")
            _git(repo, "add", "backend/app/feat.py")
            _git(repo, "commit", "-m", "feat")

            _git(repo, "checkout", "main")
            (repo / "backend" / "app" / "main_only.py").write_text("m = 1\n", encoding="utf-8")
            _git(repo, "add", "backend/app/main_only.py")
            _git(repo, "commit", "-m", "main commit")
            main_sha = _git(repo, "rev-parse", "HEAD")

            _git(repo, "merge", "--no-ff", "feat", "-m", "merge feat")
            merge_sha = _git(repo, "rev-parse", "HEAD")

            ctx = resolve_git_context(repo, "HEAD^1", "HEAD")
            self.assertEqual(ctx.effective_base, main_sha)
            self.assertTrue(ctx.is_prospective_merge)

            ctx_sha = resolve_git_context(repo, "HEAD^1", merge_sha)
            self.assertEqual(ctx_sha.effective_base, main_sha)
            self.assertTrue(ctx_sha.is_prospective_merge)

            ctx_hist = resolve_git_context(repo, init_sha, merge_sha)
            self.assertEqual(ctx_hist.effective_base, init_sha)
            self.assertFalse(ctx_hist.is_prospective_merge)

    def test_resolve_context_invalid_ref_raises_git_context_error(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = _init_repo(Path(td))
            with self.assertRaises(GitContextError):
                resolve_git_context(repo, "nonexistent-ref", "HEAD")

    def test_classify_path_parity_and_exclusions(self) -> None:
        expected = {
            "backend/top.py": ("python", "production"),
            "backend/app/a.py": ("python", "production"),
            "backend/tests/t.py": ("python", "tests"),
            "tests/t.py": ("python", "tests"),
            "backend/scripts/s.py": ("python", "scripts"),
            "scripts/a.py": ("python", "scripts"),
            "tools/a.py": ("python", "scripts"),
            ".github/scripts/a.py": ("python", "scripts"),
            "ios/Contracts/Sources/A.swift": ("swift", "production"),
            "ios/KlineTrainer/KlineTrainer/A.swift": ("swift", "production"),
            "ios/Contracts/Tests/T.swift": ("swift", "tests"),
            "scripts/a.sh": ("shell", "operational"),
            "backend/sql/m/r.sh": ("shell", "operational"),
            ".claude/hooks/h.sh": ("shell", "operational"),
            ".github/scripts/a.sh": ("shell", "operational"),
            ".github/scripts/catalyst-gate.test.sh": ("shell", "tests"),
            "tests/s.sh": ("shell", "tests"),
            "docs/x.py": (None, None),
            "fixtures/x.py": (None, None),
            ".venv/x.py": (None, None),
            ".worktrees/x.py": (None, None),
            ".dev/x.py": (None, None),
            ".superpowers/x.py": (None, None),
            "artifacts/x.py": (None, None),
            ".build/A.swift": (None, None),
            "DerivedData/A.swift": (None, None),
            "README.md": (None, None),
        }
        for path, want in expected.items():
            with self.subTest(path=path):
                self.assertEqual(classify_path(path), want)

    def test_collect_changed_files_and_scope_crossing(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = _init_repo(Path(td))
            (repo / "backend" / "app" / "to_rename.py").write_text(
                "def keep_me():\n    return 42\n", encoding="utf-8"
            )
            (repo / "backend" / "app" / "to_delete.py").write_text("del_v = 1\n", encoding="utf-8")
            (repo / "backend" / "app" / "to_docs.py").write_text("doc_v = 1\n", encoding="utf-8")
            _git(repo, "add", "-A")
            _git(repo, "commit", "-m", "setup")

            _git(repo, "checkout", "-b", "feat")
            (repo / "backend" / "app" / "core.py").write_text("line_1 = 99\n", encoding="utf-8")
            _git(repo, "mv", "backend/app/to_rename.py", "backend/app/renamed.py")
            _git(repo, "rm", "backend/app/to_delete.py")
            _git(repo, "mv", "docs/note.py", "backend/app/promoted.py")
            _git(repo, "mv", "backend/app/to_docs.py", "docs/archived.py")
            (repo / "backend" / "app" / "untracked.py").write_text("u = 1\n", encoding="utf-8")
            (repo / "docs" / "ignored.py").write_text("z = 1\n", encoding="utf-8")

            ctx = resolve_git_context(repo, "main", None)
            changes = collect_changed_files(repo, ctx)
            by_path = {c.path: c for c in changes}

            self.assertEqual(by_path["backend/app/core.py"].status, "M")
            self.assertEqual(by_path["backend/app/renamed.py"].status, "R")
            self.assertEqual(by_path["backend/app/renamed.py"].old_path, "backend/app/to_rename.py")
            self.assertEqual(by_path["backend/app/to_delete.py"].status, "D")
            self.assertEqual(by_path["backend/app/promoted.py"].status, "A")
            self.assertIsNone(by_path["backend/app/promoted.py"].old_path)
            self.assertEqual(by_path["backend/app/to_docs.py"].status, "D")
            self.assertEqual(by_path["backend/app/untracked.py"].status, "A")
            self.assertNotIn("docs/ignored.py", by_path)
            self.assertNotIn("docs/archived.py", by_path)

    def test_parse_diff_hunks_and_head_to_base_line_and_untracked(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = _init_repo(Path(td))
            _git(repo, "checkout", "-b", "feat")
            # Original core.py has lines 1..15.
            # Delete lines 2..3 (-2), modify line 7, insert 2 lines after line 12 (+2).
            lines = [f"line_{i} = {i}" for i in range(1, 16)]
            # Build exact modified content:
            new_lines = [
                lines[0],          # new 1 <- old 1
                # old 2, 3 deleted
                lines[3],          # new 2 <- old 4
                lines[4],          # new 3 <- old 5
                lines[5],          # new 4 <- old 6
                "line_7 = 777",    # new 5 (modified old 7)
                lines[7],          # new 6 <- old 8
                lines[8],          # new 7 <- old 9
                lines[9],          # new 8 <- old 10
                lines[10],         # new 9 <- old 11
                lines[11],         # new 10 <- old 12
                "extra_a = 1",     # new 11 (inserted)
                "extra_b = 2",     # new 12 (inserted)
                lines[12],         # new 13 <- old 13
                lines[13],         # new 14 <- old 14
                lines[14],         # new 15 <- old 15
            ]
            (repo / "backend" / "app" / "core.py").write_text(
                "\n".join(new_lines) + "\n", encoding="utf-8"
            )
            # Also add an untracked file (absent from git diff)
            (repo / "backend" / "app" / "brand_new.py").write_text("a = 1\n", encoding="utf-8")

            ctx = resolve_git_context(repo, "main", None)
            changes = collect_changed_files(repo, ctx)
            hunks_map = parse_diff_hunks(repo, ctx, changes)

            core_hunks = hunks_map["backend/app/core.py"]
            self.assertEqual(core_hunks.head_to_base_line(1), 1)
            self.assertEqual(core_hunks.head_to_base_line(2), 4)
            self.assertIsNone(core_hunks.head_to_base_line(5))
            self.assertEqual(core_hunks.head_to_base_line(6), 8)
            self.assertEqual(core_hunks.head_to_base_line(10), 12)
            self.assertIsNone(core_hunks.head_to_base_line(11))
            self.assertIsNone(core_hunks.head_to_base_line(12))
            self.assertEqual(core_hunks.head_to_base_line(13), 13)
            self.assertEqual(core_hunks.head_to_base_line(15), 15)
            # Untracked file must not crash and has no hunks entry (treated as fully new)
            self.assertNotIn("backend/app/brand_new.py", hunks_map)
            self.assertEqual(_git(repo, "diff", "--cached", "--name-only"), "")

    def test_materialize_files_from_rev_and_list_scope_files(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = _init_repo(Path(td))
            _git(repo, "checkout", "-b", "feat")
            (repo / "backend" / "app" / "core.py").write_text("changed = 1\n", encoding="utf-8")
            _git(repo, "add", "backend/app/core.py")
            _git(repo, "commit", "-m", "change core")

            snap = Path(td) / "base_snap"
            snap.mkdir()
            materialize_files_from_rev(repo, "main", ["backend/app/core.py"], snap)
            content = (snap / "backend" / "app" / "core.py").read_text(encoding="utf-8")
            self.assertIn("line_1 = 1", content)

            prod_files = list_scope_files_at_rev(repo, "main", "python", "production")
            self.assertEqual(prod_files, ["backend/app/core.py"])

            head_prod = list_scope_files_at_rev(repo, None, "python", "production")
            self.assertEqual(head_prod, ["backend/app/core.py"])


if __name__ == "__main__":
    unittest.main()
