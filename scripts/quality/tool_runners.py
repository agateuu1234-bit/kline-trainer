"""Fail-closed subprocess wrappers and output parsers for static quality tools."""

from __future__ import annotations

import json
import os
import re
import subprocess
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

_METRIC_RULES = frozenset(
    {
        "C901",
        "PLR0911",
        "PLR0912",
        "PLR0913",
        "PLR0915",
        "cyclomatic_complexity",
        "function_body_length",
        "type_body_length",
        "file_length",
        "nesting",
        "function_parameter_count",
    }
)
_RUFF_METRIC_RE = re.compile(r"\((\d+)\s*>\s*\d+\)")
_SWIFTLINT_METRIC_RE = re.compile(r"\bcurrently\b[^0-9]*(\d+)")
_LIZARD_ZERO_RE = re.compile(r"^0 files? analyzed\.", re.MULTILINE)
_LIZARD_ANALYZED_RE = re.compile(r"^\d+\s+files?\s+analyzed\.$")
_LIZARD_DUP_LOC_RE = re.compile(r"^(.+?):(\d+)\s*~\s*(\d+)$")
_VULTURE_RE = re.compile(r"^(.+?):(\d+):\s+(.*?)\s+\((\d+)%\s+confidence\)$")
_VULTURE_SYM_RE = re.compile(r"'([^']+)'")


class ToolExecutionError(RuntimeError):
    """Raised when a quality tool is missing, crashes, or returns malformed output."""


@dataclass(frozen=True)
class ToolBins:
    """Resolved binary paths for quality tools."""

    ruff: str | None = None
    vulture: str | None = None
    lizard: str | None = None
    complexipy: str | None = None
    swiftlint: str | None = None
    shellcheck: str | None = None


@dataclass(frozen=True)
class LintDiagnostic:
    """Normalized lint diagnostic from Ruff, SwiftLint, or ShellCheck."""

    tool: str
    path: str
    line: int
    column: int | None
    rule: str
    severity: str
    message: str
    metric_value: int | None = None


@dataclass(frozen=True)
class FunctionMetric:
    """Function complexity/size metric from Lizard or Complexipy."""

    path: str
    name: str
    start_line: int
    end_line: int
    nloc: int
    ccn: int
    param_count: int
    length: int
    cogc: int | None = None
    nesting: int | None = None


@dataclass(frozen=True)
class DuplicateBlock:
    """A duplicate code block reported by Lizard -Eduplicate."""

    locations: tuple[tuple[str, int, int], ...]


@dataclass(frozen=True)
class VultureFinding:
    """Normalized dead-code finding from Vulture."""

    path: str
    line: int
    kind: str
    symbol: str
    confidence: int
    message: str


def normalize_rel_path(path_str: str, root_dir: Path) -> str:
    """Resolve symlinks (e.g. macOS /var -> /private/var) to a POSIX relative path."""
    real_root = os.path.realpath(root_dir)
    if os.path.isabs(path_str):
        candidate = os.path.realpath(path_str)
    else:
        candidate = os.path.realpath(os.path.join(real_root, path_str))
    rel = os.path.relpath(candidate, real_root)
    return PurePosixPath(Path(rel).as_posix()).as_posix()


def extract_metric_value(rule: str, message: str) -> int | None:
    """Extract numeric threshold metric from Ruff or SwiftLint diagnostic messages."""
    if rule not in _METRIC_RULES:
        return None
    m_ruff = _RUFF_METRIC_RE.search(message)
    if m_ruff:
        return int(m_ruff.group(1))
    m_swift = _SWIFTLINT_METRIC_RE.search(message)
    if m_swift:
        return int(m_swift.group(1))
    return None


def _run_tool_cmd(
    cmd: list[str],
    root_dir: Path,
    valid_rcs: tuple[int, ...],
    tool_name: str,
) -> subprocess.CompletedProcess[str]:
    try:
        proc = subprocess.run(
            cmd,
            cwd=root_dir,
            check=False,
            capture_output=True,
            text=True,
        )
    except OSError as exc:
        raise ToolExecutionError(f"failed to execute {tool_name} ({cmd[0]}): {exc}") from exc
    if proc.returncode not in valid_rcs:
        raise ToolExecutionError(
            f"{tool_name} failed (rc={proc.returncode}): {proc.stderr.strip()}"
        )
    return proc


def _load_json_list(raw: str, tool_name: str) -> list[dict]:
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ToolExecutionError(f"{tool_name} produced invalid JSON: {exc}") from exc
    if not isinstance(data, list):
        raise ToolExecutionError(f"{tool_name} JSON root is not a list")
    return data


def run_ruff(
    bin_path: str,
    config_path: Path,
    files: list[str],
    root_dir: Path,
) -> list[LintDiagnostic]:
    """Run Ruff JSON check on a list of relative file paths."""
    if not files:
        return []
    cmd = [
        bin_path,
        "check",
        "--no-cache",
        "--config",
        str(config_path),
        "--output-format",
        "json",
        "--",
        *files,
    ]
    proc = _run_tool_cmd(cmd, root_dir, (0, 1), "ruff")
    items = _load_json_list(proc.stdout, "ruff")
    out: list[LintDiagnostic] = []
    for item in items:
        code = str(item.get("code") or "")
        msg = str(item.get("message") or "")
        loc = item.get("location") or {}
        out.append(
            LintDiagnostic(
                tool="ruff",
                path=normalize_rel_path(str(item["filename"]), root_dir),
                line=int(loc.get("row", 1)),
                column=loc.get("column"),
                rule=code,
                severity=str(item.get("severity") or "error").lower(),
                message=msg,
                metric_value=extract_metric_value(code, msg),
            )
        )
    return out


def run_swiftlint(
    bin_path: str,
    config_path: Path,
    files: list[str],
    root_dir: Path,
) -> list[LintDiagnostic]:
    """Run SwiftLint JSON reporter on a list of relative Swift file paths."""
    if not files:
        return []
    cmd = [
        bin_path,
        "lint",
        "--no-cache",
        "--config",
        str(config_path),
        "--reporter",
        "json",
        *files,
    ]
    proc = _run_tool_cmd(cmd, root_dir, (0, 2), "swiftlint")
    items = _load_json_list(proc.stdout, "swiftlint")
    out: list[LintDiagnostic] = []
    for item in items:
        rule = str(item.get("rule_id") or "")
        reason = str(item.get("reason") or "")
        out.append(
            LintDiagnostic(
                tool="swiftlint",
                path=normalize_rel_path(str(item["file"]), root_dir),
                line=int(item.get("line") or 1),
                column=item.get("character"),
                rule=rule,
                severity=str(item.get("severity") or "Warning").lower(),
                message=reason,
                metric_value=extract_metric_value(rule, reason),
            )
        )
    return out


def run_shellcheck(
    bin_path: str,
    files: list[str],
    root_dir: Path,
) -> list[LintDiagnostic]:
    """Run ShellCheck JSON output on a list of relative shell script paths."""
    if not files:
        return []
    cmd = [bin_path, "-f", "json", "--", *files]
    proc = _run_tool_cmd(cmd, root_dir, (0, 1), "shellcheck")
    items = _load_json_list(proc.stdout, "shellcheck")
    out: list[LintDiagnostic] = []
    for item in items:
        code = f"SC{item['code']}"
        out.append(
            LintDiagnostic(
                tool="shellcheck",
                path=normalize_rel_path(str(item["file"]), root_dir),
                line=int(item.get("line") or 1),
                column=item.get("column"),
                rule=code,
                severity=str(item.get("level") or "warning").lower(),
                message=str(item.get("message") or ""),
                metric_value=None,
            )
        )
    return out


def _parse_lizard_func_line(line: str, root_dir: Path) -> FunctionMetric:
    parts = line.split(None, 7)
    if len(parts) != 8:
        raise ToolExecutionError(f"unexpected lizard function line: {line!r}")
    name, span, raw_path = parts[7].rsplit("@", 2)
    start_s, end_s = span.split("-", 1)
    return FunctionMetric(
        path=normalize_rel_path(raw_path, root_dir),
        name=name,
        start_line=int(start_s),
        end_line=int(end_s),
        nloc=int(parts[0]),
        ccn=int(parts[1]),
        param_count=int(parts[3]),
        length=int(parts[4]),
        cogc=int(parts[5]),
        nesting=int(parts[6]),
    )


def _parse_lizard_functions(lines: list[str], root_dir: Path) -> list[FunctionMetric]:
    funcs: list[FunctionMetric] = []
    in_table = False
    for line in lines:
        stripped = line.strip()
        if not in_table:
            if stripped.startswith("---") and funcs == []:
                in_table = True
            continue
        if _LIZARD_ANALYZED_RE.match(stripped):
            break
        if stripped:
            funcs.append(_parse_lizard_func_line(stripped, root_dir))
    return funcs


def _parse_single_dup_block(chunk: str, root_dir: Path) -> DuplicateBlock | None:
    locs: list[tuple[str, int, int]] = []
    for raw_line in chunk.splitlines():
        stripped = raw_line.strip()
        if stripped.startswith("^^^"):
            break
        match = _LIZARD_DUP_LOC_RE.match(stripped)
        if match:
            locs.append(
                (
                    normalize_rel_path(match.group(1), root_dir),
                    int(match.group(2)),
                    int(match.group(3)),
                )
            )
    return DuplicateBlock(locations=tuple(locs)) if locs else None


def _parse_lizard_duplicates(lines: list[str], root_dir: Path) -> list[DuplicateBlock]:
    text = "\n".join(lines)
    if "\nDuplicates\n" not in text:
        return []
    dup_section = text.split("\nDuplicates\n", 1)[1]
    blocks: list[DuplicateBlock] = []
    for chunk in dup_section.split("Duplicate block:")[1:]:
        parsed = _parse_single_dup_block(chunk, root_dir)
        if parsed is not None:
            blocks.append(parsed)
    return blocks


def run_lizard(
    bin_path: str,
    lang: str,
    files: list[str],
    root_dir: Path,
) -> tuple[list[FunctionMetric], list[DuplicateBlock]]:
    """Run Lizard with CCN, nesting, cognitive complexity, and duplicate detection."""
    if not files:
        return ([], [])
    cmd = [
        bin_path,
        "-l",
        lang,
        "-C",
        "10",
        "-L",
        "100",
        "-a",
        "6",
        "-Ecognitive",
        "-ENS",
        "-Eduplicate",
        *files,
    ]
    proc = _run_tool_cmd(cmd, root_dir, (0, 1), f"lizard ({lang})")
    if proc.stderr.strip():
        raise ToolExecutionError(f"lizard ({lang}) emitted stderr: {proc.stderr.strip()}")
    if _LIZARD_ZERO_RE.search(proc.stdout):
        raise ToolExecutionError(f"lizard ({lang}) analyzed 0 files")
    lines = proc.stdout.splitlines()
    return _parse_lizard_functions(lines, root_dir), _parse_lizard_duplicates(lines, root_dir)


def run_complexipy(
    bin_path: str,
    files: list[str],
    root_dir: Path,
    cache_dir: Path,
    out_json: Path,
) -> list[FunctionMetric]:
    """Run Complexipy cognitive complexity check and normalize JSON output."""
    if not files:
        return []
    cache_dir.mkdir(parents=True, exist_ok=True)
    out_json.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        bin_path,
        "--ignore-complexity",
        "--max-complexity-allowed",
        "15",
        "--cache-dir",
        str(cache_dir),
        "--output-format",
        "json",
        "--output",
        str(out_json),
        "-q",
        *files,
    ]
    _run_tool_cmd(cmd, root_dir, (0,), "complexipy")
    if not out_json.is_file():
        raise ToolExecutionError(f"complexipy did not create output file: {out_json}")
    items = _load_json_list(out_json.read_text(encoding="utf-8"), "complexipy")
    out: list[FunctionMetric] = []
    for item in items:
        start_line = int(item.get("line_start") or 1)
        end_line = int(item.get("line_end") or start_line)
        out.append(
            FunctionMetric(
                path=normalize_rel_path(str(item["path"]), root_dir),
                name=str(item["function_name"]),
                start_line=start_line,
                end_line=end_line,
                nloc=max(1, end_line - start_line + 1),
                ccn=0,
                param_count=0,
                length=max(1, end_line - start_line + 1),
                cogc=int(item.get("complexity") or 0),
                nesting=None,
            )
        )
    return out


def run_vulture(
    bin_path: str,
    files: list[str],
    root_dir: Path,
) -> list[VultureFinding]:
    """Run Vulture dead-code check on Python files."""
    if not files:
        return []
    cmd = [bin_path, "--min-confidence", "80", "--", *files]
    proc = _run_tool_cmd(cmd, root_dir, (0, 3), "vulture")
    findings: list[VultureFinding] = []
    for raw_line in proc.stdout.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        m = _VULTURE_RE.match(line)
        if not m:
            raise ToolExecutionError(f"unexpected vulture output line: {line!r}")
        msg = m.group(3)
        sym_m = _VULTURE_SYM_RE.search(msg)
        symbol = sym_m.group(1) if sym_m else ""
        kind = msg.split("'")[0].strip()
        findings.append(
            VultureFinding(
                path=normalize_rel_path(m.group(1), root_dir),
                line=int(m.group(2)),
                kind=kind,
                symbol=symbol,
                confidence=int(m.group(4)),
                message=msg,
            )
        )
    return findings
