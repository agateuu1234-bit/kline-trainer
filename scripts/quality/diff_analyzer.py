"""Diff-aware classification of static analysis findings against base/head snapshots."""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass

from scripts.quality.git_diff import ChangedFile, FileDiffHunks
from scripts.quality.tool_runners import (
    DuplicateBlock,
    FunctionMetric,
    LintDiagnostic,
    VultureFinding,
)

_PY_BLOCKING_EXACT = frozenset(
    {
        "E711",
        "E712",
        "E713",
        "E714",
        "E721",
        "E722",
        "E999",
        "B006",
        "B007",
        "B008",
        "B011",
        "B015",
        "B018",
        "B023",
        "B033",
        "B904",
        "B905",
    }
)
_SWIFT_PROD_BLOCKING = frozenset(
    {
        "force_cast",
        "force_try",
        "unused_closure_parameter",
        "unused_optional_binding",
        "unused_control_flow_label",
        "unused_setter_value",
        "duplicate_imports",
        "identical_operands",
        "unneeded_break_in_switch",
        "void_return",
    }
)
_SWIFT_TEST_BLOCKING = frozenset(
    {
        "unused_closure_parameter",
        "unused_optional_binding",
        "unused_control_flow_label",
        "unused_setter_value",
        "duplicate_imports",
        "identical_operands",
    }
)
_EXIT_PROTOCOL_PARAMS = frozenset({"exc_type", "exc_val", "exc_value", "exc_tb", "tb"})


@dataclass(frozen=True)
class QualityFinding:
    """Normalized incremental quality finding or filtered false positive."""

    category: str
    tool: str
    ecosystem: str
    scope: str
    path: str
    line: int | None
    rule: str
    message: str
    change_kind: str
    severity: str
    detail: dict[str, object]

    def to_dict(self) -> dict[str, object]:
        """Serialize finding to JSON-compatible dictionary."""
        return {
            "category": self.category,
            "tool": self.tool,
            "ecosystem": self.ecosystem,
            "scope": self.scope,
            "path": self.path,
            "line": self.line,
            "rule": self.rule,
            "message": self.message,
            "change_kind": self.change_kind,
            "severity": self.severity,
            "detail": self.detail,
        }


def is_blocking_candidate(diag: LintDiagnostic, ecosystem: str, scope: str) -> bool:
    """Apply the deterministic blocking-candidate policy for --enforce-mode lint."""
    if ecosystem == "python":
        return diag.rule.startswith("F") or diag.rule in _PY_BLOCKING_EXACT
    if ecosystem == "swift":
        allow = _SWIFT_TEST_BLOCKING if scope == "tests" else _SWIFT_PROD_BLOCKING
        return diag.rule in allow
    if ecosystem == "shell":
        return diag.severity in ("error", "warning")
    return False


def _to_lint_finding(
    changed: ChangedFile,
    diag: LintDiagnostic,
    change_kind: str,
    detail: dict[str, object] | None = None,
) -> QualityFinding:
    return QualityFinding(
        category="lint",
        tool=diag.tool,
        ecosystem=changed.ecosystem,
        scope=changed.scope,
        path=changed.path,
        line=diag.line,
        rule=diag.rule,
        message=diag.message,
        change_kind=change_kind,
        severity=diag.severity,
        detail=detail or {},
    )


def _find_enclosing_hunk(line: int, hunks: FileDiffHunks):
    for hunk in hunks.hunks:
        if hunk.new_count > 0 and hunk.new_start <= line < hunk.new_start + hunk.new_count:
            return hunk
    return None


def _pop_unchanged_match(
    diag: LintDiagnostic,
    base_line: int,
    base_by_key: dict[tuple[str, int], list[tuple[int, LintDiagnostic]]],
    consumed: set[int],
) -> tuple[bool, LintDiagnostic | None]:
    for idx, base_d in base_by_key.get((diag.rule, base_line), []):
        if idx not in consumed:
            consumed.add(idx)
            return (True, base_d)
    return (False, None)


def _metric_worsened(base_val: int | None, head_val: int | None) -> bool:
    return base_val is not None and head_val is not None and head_val > base_val


def _pop_hunk_match(
    diag: LintDiagnostic,
    hunks: FileDiffHunks,
    base_by_rule: dict[str, list[tuple[int, LintDiagnostic]]],
    consumed: set[int],
) -> tuple[str, LintDiagnostic | None]:
    enclosing = _find_enclosing_hunk(diag.line, hunks)
    if enclosing is None:
        return ("new", None)
    old_end = enclosing.old_start + enclosing.old_count
    for idx, base_d in base_by_rule.get(diag.rule, []):
        if idx in consumed or not (enclosing.old_start <= base_d.line < old_end):
            continue
        if base_d.message == diag.message:
            consumed.add(idx)
            return ("pre_existing", base_d)
        if _metric_worsened(base_d.metric_value, diag.metric_value):
            consumed.add(idx)
            return ("worsened", base_d)
    return ("new", None)


def _record_lint(
    changed: ChangedFile,
    diag: LintDiagnostic,
    change_kind: str,
    buckets: tuple[list[QualityFinding], list[QualityFinding]],
    detail: dict[str, object] | None = None,
) -> None:
    blocking, advisory = buckets
    finding = _to_lint_finding(changed, diag, change_kind, detail)
    target = blocking if is_blocking_candidate(diag, changed.ecosystem, changed.scope) else advisory
    target.append(finding)


def _classify_modified_diag(
    changed: ChangedFile,
    diag: LintDiagnostic,
    hunks: FileDiffHunks,
    base_indexes: tuple[
        dict[tuple[str, int], list[tuple[int, LintDiagnostic]]],
        dict[str, list[tuple[int, LintDiagnostic]]],
        set[int],
    ],
    buckets: tuple[list[QualityFinding], list[QualityFinding]],
) -> int:
    base_by_key, base_by_rule, consumed = base_indexes
    base_line = hunks.head_to_base_line(diag.line)
    if base_line is not None:
        matched, base_d = _pop_unchanged_match(diag, base_line, base_by_key, consumed)
        if not matched:
            _record_lint(changed, diag, "outside_changed_lines", buckets)
            return 0
        if base_d is not None and _metric_worsened(base_d.metric_value, diag.metric_value):
            detail = {"base_value": base_d.metric_value, "head_value": diag.metric_value}
            _record_lint(changed, diag, "worsened", buckets, detail)
            return 0
        return 1

    status, base_d = _pop_hunk_match(diag, hunks, base_by_rule, consumed)
    if status == "pre_existing":
        return 1
    if status == "worsened" and base_d is not None:
        detail = {"base_value": base_d.metric_value, "head_value": diag.metric_value}
        _record_lint(changed, diag, "worsened", buckets, detail)
        return 0
    _record_lint(changed, diag, "changed_line", buckets)
    return 0


def classify_lint_diagnostics(
    changed: ChangedFile,
    hunks: FileDiffHunks | None,
    base_diags: list[LintDiagnostic],
    head_diags: list[LintDiagnostic],
) -> tuple[list[QualityFinding], list[QualityFinding], int]:
    """Classify head lint diagnostics into (blocking, advisory, pre_existing)."""
    blocking: list[QualityFinding] = []
    advisory: list[QualityFinding] = []
    buckets = (blocking, advisory)
    if changed.status == "A" or hunks is None:
        for diag in head_diags:
            _record_lint(changed, diag, "new_file", buckets)
        return (blocking, advisory, 0)

    base_by_key: dict[tuple[str, int], list[tuple[int, LintDiagnostic]]] = defaultdict(list)
    base_by_rule: dict[str, list[tuple[int, LintDiagnostic]]] = defaultdict(list)
    for idx, base_d in enumerate(base_diags):
        base_by_key[(base_d.rule, base_d.line)].append((idx, base_d))
        base_by_rule[base_d.rule].append((idx, base_d))

    consumed: set[int] = set()
    ordered_head = sorted(head_diags, key=lambda d: hunks.head_to_base_line(d.line) is None)
    pre_existing = 0
    indexes = (base_by_key, base_by_rule, consumed)
    for diag in ordered_head:
        pre_existing += _classify_modified_diag(changed, diag, hunks, indexes, buckets)
    return (blocking, advisory, pre_existing)


def _lizard_exceeded(fn: FunctionMetric) -> dict[str, int]:
    exceeded: dict[str, int] = {}
    if fn.ccn > 10:
        exceeded["ccn"] = fn.ccn
    if fn.length > 100:
        exceeded["length"] = fn.length
    if fn.param_count > 6:
        exceeded["param_count"] = fn.param_count
    if fn.cogc is not None and fn.cogc > 15:
        exceeded["cogc"] = fn.cogc
    if fn.nesting is not None and fn.nesting > 3:
        exceeded["nesting"] = fn.nesting
    return exceeded


def _lizard_worsened_deltas(base_fn: FunctionMetric, head_fn: FunctionMetric) -> dict[str, str]:
    deltas: dict[str, str] = {}
    pairs = [
        ("ccn", base_fn.ccn, head_fn.ccn, 10),
        ("length", base_fn.length, head_fn.length, 100),
        ("param_count", base_fn.param_count, head_fn.param_count, 6),
        ("cogc", base_fn.cogc or 0, head_fn.cogc or 0, 15),
        ("nesting", base_fn.nesting or 0, head_fn.nesting or 0, 3),
    ]
    for label, old_v, new_v, limit in pairs:
        if new_v > limit and new_v > old_v:
            deltas[label] = f"{old_v}->{new_v}"
    return deltas


def _match_base_function(
    head_fn: FunctionMetric,
    base_by_name: dict[str, list[FunctionMetric]],
    hunks: FileDiffHunks | None,
) -> FunctionMetric | None:
    candidates = base_by_name.get(head_fn.name)
    if not candidates:
        return None
    mapped = hunks.head_to_base_line(head_fn.start_line) if hunks else None
    target_line = mapped if mapped is not None else head_fn.start_line
    best_idx = min(
        range(len(candidates)), key=lambda i: abs(candidates[i].start_line - target_line)
    )
    return candidates.pop(best_idx)


def _make_complexity_finding(
    changed: ChangedFile,
    tool: str,
    fn: FunctionMetric,
    change_kind: str,
    msg: str,
    detail: dict[str, object],
) -> QualityFinding:
    rule = "complexity_threshold" if tool == "lizard" else "cognitive_complexity"
    return QualityFinding(
        category="complexity",
        tool=tool,
        ecosystem=changed.ecosystem,
        scope=changed.scope,
        path=changed.path,
        line=fn.start_line,
        rule=rule,
        message=msg,
        change_kind=change_kind,
        severity="warning",
        detail=detail,
    )


def _classify_single_lizard_fn(
    changed: ChangedFile,
    fn: FunctionMetric,
    hunks: FileDiffHunks | None,
    base_by_name: dict[str, list[FunctionMetric]],
) -> tuple[QualityFinding | None, int]:
    exceeded = _lizard_exceeded(fn)
    if changed.status == "A" or hunks is None:
        if not exceeded:
            return (None, 0)
        msg = f"{fn.name} exceeds threshold ({exceeded})"
        return (_make_complexity_finding(changed, "lizard", fn, "new_file", msg, dict(exceeded)), 0)

    base_fn = _match_base_function(fn, base_by_name, hunks)
    if base_fn is None:
        if not exceeded:
            return (None, 0)
        msg = f"new function {fn.name} exceeds threshold ({exceeded})"
        return (
            _make_complexity_finding(changed, "lizard", fn, "new_function", msg, dict(exceeded)),
            0,
        )

    deltas = _lizard_worsened_deltas(base_fn, fn)
    if deltas:
        msg = f"{fn.name} complexity worsened ({deltas})"
        return (_make_complexity_finding(changed, "lizard", fn, "worsened", msg, dict(deltas)), 0)
    return (None, 1 if exceeded else 0)


def _classify_single_cpx_fn(
    changed: ChangedFile,
    fn: FunctionMetric,
    hunks: FileDiffHunks | None,
    base_by_name: dict[str, list[FunctionMetric]],
) -> tuple[QualityFinding | None, int]:
    cogc = fn.cogc or 0
    if cogc <= 15:
        return (None, 0)
    if changed.status == "A" or hunks is None:
        msg = f"{fn.name} cognitive complexity {cogc} > 15"
        return (
            _make_complexity_finding(changed, "complexipy", fn, "new_file", msg, {"cogc": cogc}),
            0,
        )

    base_fn = _match_base_function(fn, base_by_name, hunks)
    if base_fn is None:
        msg = f"new function {fn.name} cognitive complexity {cogc} > 15"
        return (
            _make_complexity_finding(
                changed, "complexipy", fn, "new_function", msg, {"cogc": cogc}
            ),
            0,
        )

    base_cogc = base_fn.cogc or 0
    if cogc > base_cogc:
        msg = f"{fn.name} cognitive complexity worsened ({base_cogc}->{cogc})"
        detail: dict[str, object] = {"base_cogc": base_cogc, "head_cogc": cogc}
        return (_make_complexity_finding(changed, "complexipy", fn, "worsened", msg, detail), 0)
    return (None, 1)


def classify_complexity_deltas(
    changed: ChangedFile,
    hunks: FileDiffHunks | None,
    base_lizard: list[FunctionMetric],
    head_lizard: list[FunctionMetric],
    base_cpx: list[FunctionMetric],
    head_cpx: list[FunctionMetric],
) -> tuple[list[QualityFinding], int]:
    """Classify Lizard and Complexipy metric findings into (advisory, pre_existing)."""
    base_liz_map: dict[str, list[FunctionMetric]] = defaultdict(list)
    for fn in base_lizard:
        base_liz_map[fn.name].append(fn)
    base_cpx_map: dict[str, list[FunctionMetric]] = defaultdict(list)
    for fn in base_cpx:
        base_cpx_map[fn.name].append(fn)

    findings: list[QualityFinding] = []
    pre_existing = 0
    for fn in head_lizard:
        finding, pre = _classify_single_lizard_fn(changed, fn, hunks, base_liz_map)
        pre_existing += pre
        if finding is not None:
            findings.append(finding)
    for fn in head_cpx:
        finding, pre = _classify_single_cpx_fn(changed, fn, hunks, base_cpx_map)
        pre_existing += pre
        if finding is not None:
            findings.append(finding)
    return (findings, pre_existing)


def _location_base_span(
    path: str,
    start: int,
    end: int,
    ch: ChangedFile | None,
    hunks: FileDiffHunks | None,
) -> tuple[str, int, int] | None:
    if ch is None or hunks is None:
        return (path, start, end)
    if any(start <= ln <= end for ln in hunks.changed_head_lines):
        return None
    base_s = hunks.head_to_base_line(start)
    base_e = hunks.head_to_base_line(end)
    if base_s is None or base_e is None:
        return None
    return (ch.old_path or path, base_s, base_e)


def _block_base_signature(
    block: DuplicateBlock,
    changed_by_path: dict[str, ChangedFile],
    hunks_by_path: dict[str, FileDiffHunks],
) -> tuple[tuple[str, int, int], ...] | None:
    sig: list[tuple[str, int, int]] = []
    for path, start, end in block.locations:
        span = _location_base_span(
            path, start, end, changed_by_path.get(path), hunks_by_path.get(path)
        )
        if span is None:
            return None
        sig.append(span)
    return tuple(sorted(sig))


def _make_dup_finding(block: DuplicateBlock, primary: ChangedFile) -> QualityFinding:
    loc_desc = ", ".join(f"{p}:{s}-{e}" for p, s, e in block.locations)
    first_p, first_s, _ = next(loc for loc in block.locations if loc[0] == primary.path)
    return QualityFinding(
        category="duplication",
        tool="lizard",
        ecosystem=primary.ecosystem,
        scope=primary.scope,
        path=first_p,
        line=first_s,
        rule="duplicate_block",
        message=f"Duplicate block across: {loc_desc}",
        change_kind="new_block",
        severity="warning",
        detail={"locations": [list(loc) for loc in block.locations]},
    )


def classify_duplication(
    changed_by_path: dict[str, ChangedFile],
    hunks_by_path: dict[str, FileDiffHunks],
    base_blocks: list[DuplicateBlock],
    head_blocks: list[DuplicateBlock],
) -> tuple[list[QualityFinding], int]:
    """Classify Lizard duplicate blocks affecting changed files vs unchanged base duplicates."""
    base_sigs = {tuple(sorted(b.locations)) for b in base_blocks}
    findings: list[QualityFinding] = []
    pre_existing = 0

    for block in head_blocks:
        touched = [changed_by_path[p] for p, _, _ in block.locations if p in changed_by_path]
        if not touched:
            continue
        has_added = any(ch.status == "A" for ch in touched)
        sig = None if has_added else _block_base_signature(block, changed_by_path, hunks_by_path)
        if sig is not None and sig in base_sigs:
            pre_existing += 1
        else:
            findings.append(_make_dup_finding(block, touched[0]))
    return (findings, pre_existing)


def _is_exit_protocol_fp(finding: VultureFinding, file_lines: list[str]) -> bool:
    if finding.symbol not in _EXIT_PROTOCOL_PARAMS:
        return False
    start_idx = max(0, finding.line - 3)
    end_idx = min(len(file_lines), finding.line)
    return "def __exit__(" in "\n".join(file_lines[start_idx:end_idx])


def _vulture_matches_base(
    finding: VultureFinding,
    hunks: FileDiffHunks | None,
    base_by_key: set[tuple[str, int, str, str]],
    base_by_sym: dict[tuple[str, str, str], list[int]],
    old_path: str,
) -> bool:
    if hunks is None:
        return False
    base_line = hunks.head_to_base_line(finding.line)
    if base_line is not None:
        return (old_path, base_line, finding.kind, finding.symbol) in base_by_key
    enclosing = _find_enclosing_hunk(finding.line, hunks)
    if enclosing is None:
        return False
    old_end = enclosing.old_start + enclosing.old_count
    lines = base_by_sym.get((old_path, finding.kind, finding.symbol), [])
    return any(enclosing.old_start <= ln < old_end for ln in lines)


def _classify_single_vulture(
    vf: VultureFinding,
    ch: ChangedFile,
    hunks: FileDiffHunks | None,
    base_by_key: set[tuple[str, int, str, str]],
    base_by_sym: dict[tuple[str, str, str], list[int]],
) -> QualityFinding | None:
    old_path = ch.old_path or ch.path
    if ch.status != "A" and _vulture_matches_base(vf, hunks, base_by_key, base_by_sym, old_path):
        return None
    change_kind = "new_file" if ch.status == "A" else "new_or_exposed"
    if hunks is not None and hunks.head_to_base_line(vf.line) is not None:
        change_kind = "outside_changed_lines"
    return QualityFinding(
        category="dead_code",
        tool="vulture",
        ecosystem=ch.ecosystem,
        scope=ch.scope,
        path=ch.path,
        line=vf.line,
        rule=vf.kind.replace(" ", "_"),
        message=f"{vf.message} ({vf.confidence}% confidence)",
        change_kind=change_kind,
        severity="warning",
        detail={"confidence": vf.confidence, "symbol": vf.symbol},
    )


def classify_vulture(
    changed_by_path: dict[str, ChangedFile],
    hunks_by_path: dict[str, FileDiffHunks],
    base_findings: list[VultureFinding],
    head_findings: list[VultureFinding],
    head_lines_by_path: dict[str, list[str]],
) -> tuple[list[QualityFinding], list[QualityFinding], int]:
    """Classify Vulture dead-code findings and filter deterministic __exit__ false positives."""
    base_by_key = {(f.path, f.line, f.kind, f.symbol) for f in base_findings}
    base_by_sym: dict[tuple[str, str, str], list[int]] = defaultdict(list)
    for bf in base_findings:
        base_by_sym[(bf.path, bf.kind, bf.symbol)].append(bf.line)

    advisory: list[QualityFinding] = []
    false_positives: list[QualityFinding] = []
    pre_existing = 0

    for vf in head_findings:
        ch = changed_by_path.get(vf.path)
        if ch is None or ch.status == "D":
            continue
        if _is_exit_protocol_fp(vf, head_lines_by_path.get(vf.path, [])):
            false_positives.append(
                QualityFinding(
                    category="dead_code",
                    tool="vulture",
                    ecosystem=ch.ecosystem,
                    scope=ch.scope,
                    path=ch.path,
                    line=vf.line,
                    rule="exit_protocol_param",
                    message=vf.message,
                    change_kind="false_positive_filtered",
                    severity="info",
                    detail={"reason": "python_context_manager_exit_protocol"},
                )
            )
            continue
        finding = _classify_single_vulture(
            vf, ch, hunks_by_path.get(ch.path), base_by_key, base_by_sym
        )
        if finding is None:
            pre_existing += 1
        else:
            advisory.append(finding)
    return (advisory, false_positives, pre_existing)
