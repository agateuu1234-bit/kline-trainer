"""Git diff resolution, scope classification, and snapshot helpers."""

from __future__ import annotations

import io
import os
import posixpath
import re
import subprocess
import tarfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

EXCLUDED_DIRS = frozenset(
    {
        ".git",
        ".venv",
        ".worktrees",
        ".dev",
        ".superpowers",
        "artifacts",
        "docs",
        "fixtures",
        ".build",
        "DerivedData",
    }
)

_HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


class GitContextError(RuntimeError):
    """Raised when Git state or revisions cannot be resolved safely."""


@dataclass(frozen=True)
class GitContext:
    """Resolved Git base/head comparison context."""

    repo_root: Path
    base_ref: str
    head_ref: str | None
    effective_base: str
    is_prospective_merge: bool


@dataclass(frozen=True)
class ChangedFile:
    """A changed file mapped to a tracked quality ecosystem and scope."""

    path: str
    status: str
    old_path: str | None
    ecosystem: str
    scope: str


@dataclass(frozen=True)
class DiffHunk:
    """A single -U0 unified diff hunk."""

    old_start: int
    old_count: int
    new_start: int
    new_count: int


@dataclass(frozen=True)
class FileDiffHunks:
    """Changed line set and offset-mapping hunks for one modified/renamed file."""

    path: str
    old_path: str | None
    changed_head_lines: frozenset[int]
    hunks: tuple[DiffHunk, ...]

    def head_to_base_line(self, head_line: int) -> int | None:
        """Map an unchanged head line to its 1-based base line, or None if changed."""
        if head_line in self.changed_head_lines:
            return None
        offset = 0
        for hunk in self.hunks:
            if hunk.new_count == 0:
                if head_line <= hunk.new_start:
                    break
                offset += hunk.old_count
            elif head_line < hunk.new_start:
                break
            else:
                offset += hunk.old_count - hunk.new_count
        return head_line + offset


def _run_git(repo_root: Path, args: list[str], *, text: bool = True) -> subprocess.CompletedProcess:
    proc = subprocess.run(
        ["git", "-c", "core.quotePath=false", *args],
        cwd=repo_root,
        check=False,
        capture_output=True,
        text=text,
    )
    if proc.returncode != 0:
        err = proc.stderr if text else proc.stderr.decode("utf-8", errors="replace")
        raise GitContextError(f"git {' '.join(args)} failed (rc={proc.returncode}): {err.strip()}")
    return proc


def _verify_commit(repo_root: Path, ref: str) -> str:
    return _run_git(repo_root, ["rev-parse", "--verify", f"{ref}^{{commit}}"]).stdout.strip()


def _is_prospective_merge(repo_root: Path, target_rev: str, effective_base: str) -> bool:
    p1 = subprocess.run(
        ["git", "rev-parse", "--verify", "--quiet", f"{target_rev}^1"],
        cwd=repo_root,
        check=False,
        capture_output=True,
        text=True,
    )
    if p1.returncode != 0:
        return False
    p2 = subprocess.run(
        ["git", "rev-parse", "--verify", "--quiet", f"{target_rev}^2"],
        cwd=repo_root,
        check=False,
        capture_output=True,
        text=True,
    )
    return p2.returncode == 0 and p1.stdout.strip() == effective_base


def resolve_git_context(repo_root: Path, base_ref: str, head_ref: str | None) -> GitContext:
    """Resolve effective merge-base and prospective-merge state, failing closed on errors."""
    if not (repo_root / ".git").exists():
        raise GitContextError(f"not a git repository: {repo_root}")
    base_sha = _verify_commit(repo_root, base_ref)
    target_rev = _verify_commit(repo_root, head_ref if head_ref is not None else "HEAD")

    effective_base = _run_git(repo_root, ["merge-base", base_sha, target_rev]).stdout.strip()
    if not effective_base:
        raise GitContextError(f"empty merge-base for {base_ref} and {target_rev}")

    is_merge = _is_prospective_merge(repo_root, target_rev, effective_base)

    return GitContext(
        repo_root=repo_root,
        base_ref=base_ref,
        head_ref=head_ref,
        effective_base=effective_base,
        is_prospective_merge=is_merge,
    )


def _classify_python(norm: str, parts: tuple[str, ...]) -> tuple[str | None, str | None]:
    if len(parts) == 2 and parts[0] == "backend":
        return ("python", "production")
    if norm.startswith("backend/app/"):
        return ("python", "production")
    if norm.startswith(("backend/tests/", "tests/")):
        return ("python", "tests")
    if norm.startswith(("backend/scripts/", "scripts/", "tools/", ".github/scripts/")):
        return ("python", "scripts")
    return (None, None)


def _classify_swift(norm: str) -> tuple[str | None, str | None]:
    if norm.startswith(("ios/Contracts/Sources/", "ios/KlineTrainer/KlineTrainer/")):
        return ("swift", "production")
    if norm.startswith("ios/Contracts/Tests/"):
        return ("swift", "tests")
    return (None, None)


def _classify_shell(norm: str, parts: tuple[str, ...]) -> tuple[str | None, str | None]:
    if norm.startswith("tests/") or norm == ".github/scripts/catalyst-gate.test.sh":
        return ("shell", "tests")
    if len(parts) == 3 and parts[:2] == (".github", "scripts"):
        if parts[2].endswith(".test.sh"):
            return (None, None)
        return ("shell", "operational")
    if norm.startswith(("scripts/", "backend/sql/", ".claude/hooks/")):
        return ("shell", "operational")
    return (None, None)


def classify_path(rel_path: str) -> tuple[str | None, str | None]:
    """Map a repo-relative path to (ecosystem, scope), matching scripts/quality-check.sh."""
    cleaned = rel_path.removeprefix("./")
    norm = PurePosixPath(cleaned).as_posix()
    parts = PurePosixPath(norm).parts
    if any(seg in EXCLUDED_DIRS for seg in parts):
        return (None, None)
    if norm.endswith(".py"):
        return _classify_python(norm, parts)
    if norm.endswith(".swift"):
        return _classify_swift(norm)
    if norm.endswith(".sh"):
        return _classify_shell(norm, parts)
    return (None, None)


def _diff_range_args(ctx: GitContext) -> list[str]:
    if ctx.head_ref is not None:
        return [ctx.effective_base, ctx.head_ref]
    return [ctx.effective_base]


def _append_raw_change(
    raw_entries: list[tuple[str, str | None, str]],
    tokens: list[str],
    idx: int,
) -> int:
    status_tok = tokens[idx]
    code = status_tok[0]
    if code in ("R", "C"):
        if idx + 2 >= len(tokens):
            raise GitContextError(f"malformed git diff -z rename entry near {status_tok}")
        raw_entries.append((code, tokens[idx + 1], tokens[idx + 2]))
        return idx + 3
    if idx + 1 >= len(tokens):
        raise GitContextError(f"malformed git diff -z entry near {status_tok}")
    raw_entries.append((code, None, tokens[idx + 1]))
    return idx + 2


def _normalize_rename(
    old_path: str,
    new_path: str,
) -> ChangedFile | None:
    old_eco, old_scope = classify_path(old_path)
    new_eco, new_scope = classify_path(new_path)
    if old_eco is None and new_eco is not None and new_scope is not None:
        return ChangedFile(new_path, "A", None, new_eco, new_scope)
    if old_eco is not None and old_scope is not None and new_eco is None:
        return ChangedFile(old_path, "D", None, old_eco, old_scope)
    if new_eco is None or new_scope is None:
        return None
    if (old_eco, old_scope) != (new_eco, new_scope):
        return ChangedFile(new_path, "A", None, new_eco, new_scope)
    return ChangedFile(new_path, "R", old_path, new_eco, new_scope)


def _normalize_scope_transition(
    code: str,
    old_path: str | None,
    new_path: str,
) -> ChangedFile | None:
    if code == "R" and old_path is not None:
        return _normalize_rename(old_path, new_path)
    new_eco, new_scope = classify_path(new_path)
    if new_eco is None or new_scope is None:
        return None
    norm_status = "A" if code == "C" else ("M" if code == "T" else code)
    return ChangedFile(new_path, norm_status, None, new_eco, new_scope)


def _collect_untracked_files(repo_root: Path, seen_paths: set[str]) -> list[ChangedFile]:
    untracked = _run_git(
        repo_root, ["ls-files", "--others", "--exclude-standard", "-z"]
    ).stdout
    added: list[ChangedFile] = []
    for path in untracked.split("\0"):
        if not path or path in seen_paths:
            continue
        eco, scope = classify_path(path)
        if eco is not None and scope is not None:
            added.append(ChangedFile(path, "A", None, eco, scope))
            seen_paths.add(path)
    return added


def collect_changed_files(repo_root: Path, ctx: GitContext) -> list[ChangedFile]:
    """Collect changed files between effective_base and head_ref (or working tree)."""
    args = ["diff", "--find-renames", "--name-status", "-z", *_diff_range_args(ctx)]
    raw = _run_git(repo_root, args).stdout
    tokens = [tok for tok in raw.split("\0") if tok != ""]
    raw_entries: list[tuple[str, str | None, str]] = []
    idx = 0
    while idx < len(tokens):
        idx = _append_raw_change(raw_entries, tokens, idx)

    results: list[ChangedFile] = []
    seen_paths: set[str] = set()
    for code, old_path, new_path in raw_entries:
        entry = _normalize_scope_transition(code, old_path, new_path)
        if entry is not None:
            results.append(entry)
            seen_paths.add(entry.path)

    if ctx.head_ref is None:
        results.extend(_collect_untracked_files(repo_root, seen_paths))

    return sorted(results, key=lambda item: item.path)


def _strip_diff_prefix(raw_path: str) -> str:
    if raw_path.startswith(("a/", "b/")):
        return raw_path[2:]
    return raw_path


def _parse_hunk_header(line: str) -> DiffHunk | None:
    match = _HUNK_RE.match(line)
    if not match:
        return None
    return DiffHunk(
        old_start=int(match.group(1)),
        old_count=int(match.group(2) or "1"),
        new_start=int(match.group(3)),
        new_count=int(match.group(4) or "1"),
    )


def _parse_file_diff_block(lines: list[str]) -> tuple[str | None, str | None, list[DiffHunk]]:
    cur_old: str | None = None
    cur_new: str | None = None
    hunks: list[DiffHunk] = []
    for line in lines:
        if line.startswith("rename from "):
            cur_old = line[len("rename from ") :]
        elif line.startswith("rename to "):
            cur_new = line[len("rename to ") :]
        elif line.startswith("--- "):
            raw_old = line[4:]
            cur_old = None if raw_old == "/dev/null" else _strip_diff_prefix(raw_old)
        elif line.startswith("+++ "):
            cur_new = _strip_diff_prefix(line[4:])
        elif line.startswith("@@ "):
            hunk = _parse_hunk_header(line)
            if hunk is not None:
                hunks.append(hunk)
    return cur_old, cur_new, hunks


def _parse_hunks_output(diff_text: str) -> dict[str, tuple[str | None, list[DiffHunk]]]:
    blocks: list[list[str]] = []
    for line in diff_text.splitlines():
        if line.startswith("diff --git "):
            blocks.append([])
        elif blocks:
            blocks[-1].append(line)

    parsed: dict[str, tuple[str | None, list[DiffHunk]]] = {}
    for block in blocks:
        cur_old, cur_new, hunks = _parse_file_diff_block(block)
        if cur_new is not None and cur_new != "/dev/null":
            parsed[cur_new] = (cur_old, hunks)
    return parsed


def parse_diff_hunks(
    repo_root: Path,
    ctx: GitContext,
    changed_files: list[ChangedFile],
) -> dict[str, FileDiffHunks]:
    """Parse -U0 hunks for tracked modified/renamed files (skips untracked/added files)."""
    targets = [c for c in changed_files if c.status in ("M", "R")]
    if not targets:
        return {}
    path_args: list[str] = []
    for item in targets:
        if item.old_path:
            path_args.append(item.old_path)
        path_args.append(item.path)

    diff_text = _run_git(
        repo_root,
        ["diff", "-U0", "--find-renames", *_diff_range_args(ctx), "--", *path_args],
    ).stdout
    parsed = _parse_hunks_output(diff_text)

    result: dict[str, FileDiffHunks] = {}
    for item in targets:
        old_p, hunks = parsed.get(item.path, (item.old_path, []))
        changed_lines: set[int] = set()
        for hunk in hunks:
            if hunk.new_count > 0:
                changed_lines.update(range(hunk.new_start, hunk.new_start + hunk.new_count))
        result[item.path] = FileDiffHunks(
            path=item.path,
            old_path=old_p or item.old_path,
            changed_head_lines=frozenset(changed_lines),
            hunks=tuple(hunks),
        )
    return result


def _validate_tar_member(member: tarfile.TarInfo, dest_root: Path) -> Path:
    if member.islnk() or member.issym():
        raise GitContextError(f"refusing symlink/hardlink in git archive: {member.name}")
    norm_name = posixpath.normpath(member.name)
    if norm_name.startswith(("/", "..")) or ".." in Path(norm_name).parts:
        raise GitContextError(f"unsafe path in git archive: {member.name}")
    target = (dest_root / norm_name).resolve()
    root_resolved = dest_root.resolve()
    if target != root_resolved and root_resolved not in target.parents:
        raise GitContextError(f"path escapes destination root: {member.name}")
    return target


def _extract_tar_bytes(tar_bytes: bytes, dest_root: Path) -> None:
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:*") as tf:
        for member in tf.getmembers():
            target = _validate_tar_member(member, dest_root)
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            if not member.isfile():
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            src = tf.extractfile(member)
            if src is None:
                raise GitContextError(f"failed reading tar member: {member.name}")
            with src, open(target, "wb") as dst:
                dst.write(src.read())


def materialize_files_from_rev(
    repo_root: Path,
    rev: str,
    rel_paths: list[str],
    dest_root: Path,
) -> None:
    """Extract specified repository paths at rev into dest_root via git archive."""
    unique_paths = sorted(set(rel_paths))
    if not unique_paths:
        return
    dest_root.mkdir(parents=True, exist_ok=True)
    batch_size = 200
    for start in range(0, len(unique_paths), batch_size):
        batch = unique_paths[start : start + batch_size]
        proc = _run_git(
            repo_root, ["archive", "--format=tar", rev, "--", *batch], text=False
        )
        _extract_tar_bytes(proc.stdout, dest_root)


def list_scope_files_at_rev(
    repo_root: Path,
    rev: str | None,
    ecosystem: str,
    scope: str,
) -> list[str]:
    """List all repo-relative files belonging to (ecosystem, scope) at rev or working tree."""
    if rev is not None:
        raw = _run_git(repo_root, ["ls-tree", "-r", "--name-only", "-z", rev]).stdout
        candidates = [p for p in raw.split("\0") if p]
    else:
        raw = _run_git(
            repo_root, ["ls-files", "--cached", "--others", "--exclude-standard", "-z"]
        ).stdout
        candidates = [p for p in raw.split("\0") if p and os.path.isfile(repo_root / p)]

    return sorted(p for p in candidates if classify_path(p) == (ecosystem, scope))
