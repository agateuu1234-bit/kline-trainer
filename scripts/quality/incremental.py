"""Git-aware incremental quality check orchestrator for K-Line Trainer."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

_SCRIPT_REPO_ROOT = Path(__file__).resolve().parents[2]
if str(_SCRIPT_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_REPO_ROOT))

from scripts.quality.diff_analyzer import (  # noqa: E402
    QualityFinding,
    classify_complexity_deltas,
    classify_duplication,
    classify_lint_diagnostics,
    classify_vulture,
)
from scripts.quality.git_diff import (  # noqa: E402
    ChangedFile,
    FileDiffHunks,
    GitContext,
    GitContextError,
    collect_changed_files,
    list_scope_files_at_rev,
    materialize_files_from_rev,
    parse_diff_hunks,
    resolve_git_context,
)
from scripts.quality.structural import (  # noqa: E402
    analyze_file_sizes,
    analyze_python_coupling,
)
from scripts.quality.tool_runners import (  # noqa: E402
    FunctionMetric,
    LintDiagnostic,
    ToolBins,
    ToolExecutionError,
    run_complexipy,
    run_lizard,
    run_ruff,
    run_shellcheck,
    run_swiftlint,
    run_vulture,
)


@dataclass
class _AnalysisAccumulator:
    blocking: list[QualityFinding] = field(default_factory=list)
    advisory: list[QualityFinding] = field(default_factory=list)
    false_positives: list[QualityFinding] = field(default_factory=list)
    pre_existing: int = 0


@dataclass(frozen=True)
class _RunContext:
    repo_root: Path
    base_root: Path
    head_root: Path
    tmp_dir: Path
    bins: ToolBins
    hunks_by_path: dict[str, FileDiffHunks]


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Incremental Git-aware quality check runner.")
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--head", default=None)
    parser.add_argument("--python", action="store_true")
    parser.add_argument("--swift", action="store_true")
    parser.add_argument("--shell", action="store_true")
    parser.add_argument("--json-dir", type=Path, default=None)
    parser.add_argument("--enforce-mode", choices=("observe", "lint"), default="observe")
    parser.add_argument("--ruff-bin", default=None)
    parser.add_argument("--vulture-bin", default=None)
    parser.add_argument("--lizard-bin", default=None)
    parser.add_argument("--complexipy-bin", default=None)
    parser.add_argument("--swiftlint-bin", default=None)
    parser.add_argument("--shellcheck-bin", default=None)
    return parser


def _require_bin(bin_path: str | None, name: str) -> str:
    candidate = (bin_path or "").strip()
    if not candidate:
        raise ToolExecutionError(f"required tool binary missing for {name}")
    resolved = shutil.which(candidate) if "/" not in candidate else candidate
    if not resolved or not os.path.isfile(resolved) or not os.access(resolved, os.X_OK):
        raise ToolExecutionError(f"tool binary not executable for {name}: {candidate}")
    return resolved


def _require_config(repo_root: Path, filename: str) -> Path:
    cfg = repo_root / filename
    if not cfg.is_file():
        raise ToolExecutionError(f"required config file not found: {cfg}")
    return cfg


def _count_raw_changed_files(repo_root: Path, ctx: GitContext) -> int:
    diff_range = [ctx.effective_base, ctx.head_ref] if ctx.head_ref else [ctx.effective_base]
    proc = subprocess.run(
        ["git", "-c", "core.quotePath=false", "diff", "--name-only", "-z", *diff_range],
        cwd=repo_root,
        check=False,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise GitContextError(proc.stderr.strip() or "git diff --name-only failed")
    paths = {p for p in proc.stdout.split("\0") if p}
    if ctx.head_ref is None:
        untracked = subprocess.run(
            [
                "git",
                "-c",
                "core.quotePath=false",
                "ls-files",
                "--others",
                "--exclude-standard",
                "-z",
            ],
            cwd=repo_root,
            check=False,
            capture_output=True,
            text=True,
        )
        if untracked.returncode == 0:
            paths.update(p for p in untracked.stdout.split("\0") if p)
    return len(paths)


def _group_by_file(items: list) -> dict[str, list]:
    grouped: dict[str, list] = {}
    for item in items:
        grouped.setdefault(item.path, []).append(item)
    return grouped


def _lizard_target_paths(
    active_paths: list[str],
    scope_files: list[str],
    prod_changed: bool,
) -> list[str]:
    extras = set(scope_files) if prod_changed else set()
    return sorted(set(active_paths) | extras)


def _run_lint_and_complexity_for_files(
    files: list[ChangedFile],
    hunks_by_path: dict[str, FileDiffHunks],
    base_diags: list[LintDiagnostic],
    head_diags: list[LintDiagnostic],
    metrics: tuple[
        list[FunctionMetric],
        list[FunctionMetric],
        list[FunctionMetric],
        list[FunctionMetric],
    ],
    acc: _AnalysisAccumulator,
) -> None:
    base_diag_map = _group_by_file(base_diags)
    head_diag_map = _group_by_file(head_diags)
    base_liz_map = _group_by_file(metrics[0])
    head_liz_map = _group_by_file(metrics[1])
    base_cpx_map = _group_by_file(metrics[2])
    head_cpx_map = _group_by_file(metrics[3])

    for ch in files:
        if ch.status == "D":
            continue
        old_key = ch.old_path or ch.path
        hunks = hunks_by_path.get(ch.path)
        blk, adv, pre_lint = classify_lint_diagnostics(
            ch,
            hunks,
            base_diag_map.get(old_key, []),
            head_diag_map.get(ch.path, []),
        )
        comp_adv, pre_comp = classify_complexity_deltas(
            ch,
            hunks,
            base_liz_map.get(old_key, []),
            head_liz_map.get(ch.path, []),
            base_cpx_map.get(old_key, []),
            head_cpx_map.get(ch.path, []),
        )
        acc.blocking.extend(blk)
        acc.advisory.extend(adv)
        acc.advisory.extend(comp_adv)
        acc.pre_existing += pre_lint + pre_comp


def _run_python_production_checks(
    active: list[ChangedFile],
    scope_files: tuple[list[str], list[str]],
    run_ctx: _RunContext,
    acc: _AnalysisAccumulator,
) -> None:
    base_prod_files, head_prod_files = scope_files
    vulture_bin = _require_bin(run_ctx.bins.vulture, "vulture")
    base_vul = run_vulture(vulture_bin, base_prod_files, run_ctx.base_root)
    head_vul = run_vulture(vulture_bin, head_prod_files, run_ctx.head_root)
    head_lines = {
        ch.path: (run_ctx.head_root / ch.path)
        .read_text(encoding="utf-8", errors="replace")
        .splitlines()
        for ch in active
        if ch.scope == "production"
    }
    changed_by_path = {ch.path: ch for ch in active}
    vul_adv, vul_fps, pre_vul = classify_vulture(
        changed_by_path, run_ctx.hunks_by_path, base_vul, head_vul, head_lines
    )
    acc.advisory.extend(vul_adv)
    acc.false_positives.extend(vul_fps)
    acc.pre_existing += pre_vul

    coup_adv, pre_coup = analyze_python_coupling(
        active,
        run_ctx.base_root,
        run_ctx.head_root,
        base_prod_files,
        head_prod_files,
    )
    acc.advisory.extend(coup_adv)
    acc.pre_existing += pre_coup


@dataclass(frozen=True)
class _LangTargets:
    active: list[ChangedFile]
    base_active_paths: list[str]
    head_active_paths: list[str]
    base_liz_paths: list[str]
    head_liz_paths: list[str]
    prod_changed: bool
    changed_by_path: dict[str, ChangedFile]


def _prepare_lang_targets(
    changed: list[ChangedFile],
    scope_files: tuple[list[str], list[str]],
) -> _LangTargets | None:
    active = [ch for ch in changed if ch.status != "D"]
    if not active:
        return None
    base_active = [ch.old_path or ch.path for ch in active if ch.status != "A"]
    head_active = [ch.path for ch in active]
    prod_changed = any(ch.scope == "production" for ch in active)
    base_prod, head_prod = scope_files
    return _LangTargets(
        active=active,
        base_active_paths=base_active,
        head_active_paths=head_active,
        base_liz_paths=_lizard_target_paths(base_active, base_prod, prod_changed),
        head_liz_paths=_lizard_target_paths(head_active, head_prod, prod_changed),
        prod_changed=prod_changed,
        changed_by_path={ch.path: ch for ch in active},
    )


def _run_python_analysis(
    py_changed: list[ChangedFile],
    scope_files: tuple[list[str], list[str]],
    run_ctx: _RunContext,
    acc: _AnalysisAccumulator,
) -> None:
    targets = _prepare_lang_targets(py_changed, scope_files)
    if targets is None:
        return

    ruff_bin = _require_bin(run_ctx.bins.ruff, "ruff")
    lizard_bin = _require_bin(run_ctx.bins.lizard, "lizard")
    cpx_bin = _require_bin(run_ctx.bins.complexipy, "complexipy")
    ruff_cfg = _require_config(run_ctx.repo_root, "ruff.toml")

    base_ruff = run_ruff(ruff_bin, ruff_cfg, targets.base_active_paths, run_ctx.base_root)
    head_ruff = run_ruff(ruff_bin, ruff_cfg, targets.head_active_paths, run_ctx.head_root)
    base_liz_fns, base_blocks = run_lizard(
        lizard_bin, "python", targets.base_liz_paths, run_ctx.base_root
    )
    head_liz_fns, head_blocks = run_lizard(
        lizard_bin, "python", targets.head_liz_paths, run_ctx.head_root
    )

    cpx_cache = run_ctx.tmp_dir / "cpx_cache"
    base_cpx = run_complexipy(
        cpx_bin,
        targets.base_active_paths,
        run_ctx.base_root,
        cpx_cache / "base",
        run_ctx.tmp_dir / "base_cpx.json",
    )
    head_cpx = run_complexipy(
        cpx_bin,
        targets.head_active_paths,
        run_ctx.head_root,
        cpx_cache / "head",
        run_ctx.tmp_dir / "head_cpx.json",
    )

    _run_lint_and_complexity_for_files(
        targets.active,
        run_ctx.hunks_by_path,
        base_ruff,
        head_ruff,
        (base_liz_fns, head_liz_fns, base_cpx, head_cpx),
        acc,
    )

    dup_adv, pre_dup = classify_duplication(
        targets.changed_by_path, run_ctx.hunks_by_path, base_blocks, head_blocks
    )
    acc.advisory.extend(dup_adv)
    acc.pre_existing += pre_dup

    if targets.prod_changed:
        _run_python_production_checks(targets.active, scope_files, run_ctx, acc)


def _run_swift_analysis(
    swift_changed: list[ChangedFile],
    scope_files: tuple[list[str], list[str]],
    run_ctx: _RunContext,
    acc: _AnalysisAccumulator,
) -> None:
    targets = _prepare_lang_targets(swift_changed, scope_files)
    if targets is None:
        return

    swiftlint_bin = _require_bin(run_ctx.bins.swiftlint, "swiftlint")
    lizard_bin = _require_bin(run_ctx.bins.lizard, "lizard")
    swift_cfg = _require_config(run_ctx.repo_root, ".swiftlint.yml")

    base_sl = run_swiftlint(swiftlint_bin, swift_cfg, targets.base_active_paths, run_ctx.base_root)
    head_sl = run_swiftlint(swiftlint_bin, swift_cfg, targets.head_active_paths, run_ctx.head_root)
    base_liz_fns, base_blocks = run_lizard(
        lizard_bin, "swift", targets.base_liz_paths, run_ctx.base_root
    )
    head_liz_fns, head_blocks = run_lizard(
        lizard_bin, "swift", targets.head_liz_paths, run_ctx.head_root
    )

    _run_lint_and_complexity_for_files(
        targets.active,
        run_ctx.hunks_by_path,
        base_sl,
        head_sl,
        (base_liz_fns, head_liz_fns, [], []),
        acc,
    )

    dup_adv, pre_dup = classify_duplication(
        targets.changed_by_path, run_ctx.hunks_by_path, base_blocks, head_blocks
    )
    acc.advisory.extend(dup_adv)
    acc.pre_existing += pre_dup


def _run_shell_analysis(
    shell_changed: list[ChangedFile],
    run_ctx: _RunContext,
    acc: _AnalysisAccumulator,
) -> None:
    active = [ch for ch in shell_changed if ch.status != "D"]
    if not active:
        return

    sc_bin = _require_bin(run_ctx.bins.shellcheck, "shellcheck")
    head_paths = [ch.path for ch in active]
    base_paths = [ch.old_path or ch.path for ch in active if ch.status != "A"]

    base_diags = run_shellcheck(sc_bin, base_paths, run_ctx.base_root)
    head_diags = run_shellcheck(sc_bin, head_paths, run_ctx.head_root)
    _run_lint_and_complexity_for_files(
        active,
        run_ctx.hunks_by_path,
        base_diags,
        head_diags,
        ([], [], [], []),
        acc,
    )


def _collect_eco_prod_scope(
    repo_root: Path,
    ctx: GitContext,
    active: list[ChangedFile],
    eco: str,
) -> tuple[list[str], list[str]]:
    if not any(ch.ecosystem == eco and ch.scope == "production" for ch in active):
        return ([], [])
    b_prod = list_scope_files_at_rev(repo_root, ctx.effective_base, eco, "production")
    h_prod = list_scope_files_at_rev(repo_root, ctx.head_ref, eco, "production")
    return (b_prod, h_prod)


def _collect_paths_to_materialize(
    repo_root: Path,
    ctx: GitContext,
    selected: list[ChangedFile],
    enabled: set[str],
) -> tuple[list[str], list[str], dict[str, tuple[list[str], list[str]]]]:
    active = [ch for ch in selected if ch.status != "D"]
    base_paths = [ch.old_path or ch.path for ch in active if ch.status != "A"]
    head_paths = [ch.path for ch in active]

    scope_map: dict[str, tuple[list[str], list[str]]] = {"python": ([], []), "swift": ([], [])}
    for eco in ("python", "swift"):
        if eco not in enabled:
            continue
        b_prod, h_prod = _collect_eco_prod_scope(repo_root, ctx, active, eco)
        scope_map[eco] = (b_prod, h_prod)
        base_paths.extend(b_prod)
        head_paths.extend(h_prod)
    return (base_paths, head_paths, scope_map)


def _format_finding_line(item: dict[str, object]) -> str:
    loc = f"{item['path']}:{item['line']}" if item.get("line") else str(item["path"])
    return (
        f"- `{item['rule']}` ({item['tool']}, {item['change_kind']}) "
        f"`{loc}`: {item['message']}"
    )


def _render_markdown(summary: dict[str, object]) -> str:
    counts = summary["counts"]
    assert isinstance(counts, dict)
    analyzed = summary["analyzed_files"]
    assert isinstance(analyzed, list)
    lines = [
        "### Incremental Quality Summary",
        "",
        f"- **Enforce mode**: `{summary['enforce_mode']}`",
        (
            f"- **Git range**: `{summary['base_ref']}` -> "
            f"`{summary['head_ref'] or 'WORKING_TREE'}` "
            f"(effective base `{str(summary['effective_base'])[:12]}`, "
            f"prospective merge: `{summary['is_prospective_merge']}`)"
        ),
        (
            f"- **Changed files**: {summary['changed_files_total']} total, "
            f"{len(analyzed)} in selected quality scopes"
        ),
        "",
        "| Bucket | Count |",
        "| --- | ---: |",
        f"| Blocking candidates | {counts['blocking_candidates']} |",
        f"| Advisory findings | {counts['advisory_findings']} |",
        f"| Unchanged pre-existing debt (suppressed) | {counts['pre_existing_debt']} |",
        f"| False positives filtered | {counts['false_positives_filtered']} |",
        "",
        f"Duration: `{summary['duration_seconds']}s`",
    ]
    for label, key in (
        ("Blocking Candidates", "blocking_candidates"),
        ("Advisory Findings", "advisory_findings"),
    ):
        items = summary[key]
        assert isinstance(items, list)
        if not items:
            continue
        lines.extend(["", f"#### {label} ({len(items)})", ""])
        for item in items[:25]:
            lines.append(_format_finding_line(item))
        if len(items) > 25:
            lines.append(f"- ... and {len(items) - 25} more (see `incremental_summary.json`)")
    return "\n".join(lines) + "\n"


def _write_outputs(json_dir: Path | None, summary: dict[str, object]) -> None:
    md_text = _render_markdown(summary)
    if json_dir is not None:
        json_dir.mkdir(parents=True, exist_ok=True)
        (json_dir / "incremental_summary.json").write_text(
            json.dumps(summary, indent=2) + "\n", encoding="utf-8"
        )
        (json_dir / "incremental_summary.md").write_text(md_text, encoding="utf-8")


def _sort_findings(findings: list[QualityFinding]) -> list[dict[str, object]]:
    ordered = sorted(findings, key=lambda f: (f.path, f.line or 0, f.rule, f.tool))
    return [f.to_dict() for f in ordered]


def _execute_selected_checks(
    args: argparse.Namespace,
    ctx: GitContext,
    selected: list[ChangedFile],
    enabled: set[str],
    acc: _AnalysisAccumulator,
) -> None:
    repo_root = args.repo_root.resolve()
    hunks_by_path = parse_diff_hunks(repo_root, ctx, selected)
    base_paths, head_paths, scope_map = _collect_paths_to_materialize(
        repo_root, ctx, selected, enabled
    )
    bins = ToolBins(
        ruff=args.ruff_bin,
        vulture=args.vulture_bin,
        lizard=args.lizard_bin,
        complexipy=args.complexipy_bin,
        swiftlint=args.swiftlint_bin,
        shellcheck=args.shellcheck_bin,
    )
    with tempfile.TemporaryDirectory(prefix="kline-quality-") as tmp:
        tmp_dir = Path(tmp)
        base_root = tmp_dir / "base"
        base_root.mkdir(parents=True, exist_ok=True)
        materialize_files_from_rev(repo_root, ctx.effective_base, base_paths, base_root)

        if ctx.head_ref is not None:
            head_root = tmp_dir / "head"
            head_root.mkdir(parents=True, exist_ok=True)
            materialize_files_from_rev(repo_root, ctx.head_ref, head_paths, head_root)
        else:
            head_root = repo_root

        run_ctx = _RunContext(repo_root, base_root, head_root, tmp_dir, bins, hunks_by_path)
        by_eco: dict[str, list[ChangedFile]] = {"python": [], "swift": [], "shell": []}
        for ch in selected:
            by_eco[ch.ecosystem].append(ch)

        _run_python_analysis(by_eco["python"], scope_map["python"], run_ctx, acc)
        _run_swift_analysis(by_eco["swift"], scope_map["swift"], run_ctx, acc)
        _run_shell_analysis(by_eco["shell"], run_ctx, acc)
        acc.advisory.extend(analyze_file_sizes(selected, base_root, head_root))


def _build_summary(
    args: argparse.Namespace,
    ctx: GitContext,
    raw_total: int,
    selected: list[ChangedFile],
    acc: _AnalysisAccumulator,
    duration_seconds: float,
) -> dict[str, object]:
    return {
        "mode": "incremental",
        "enforce_mode": args.enforce_mode,
        "base_ref": ctx.base_ref,
        "head_ref": ctx.head_ref,
        "effective_base": ctx.effective_base,
        "is_prospective_merge": ctx.is_prospective_merge,
        "changed_files_total": raw_total,
        "analyzed_files": [
            {
                "path": ch.path,
                "status": ch.status,
                "old_path": ch.old_path,
                "ecosystem": ch.ecosystem,
                "scope": ch.scope,
            }
            for ch in selected
        ],
        "counts": {
            "blocking_candidates": len(acc.blocking),
            "advisory_findings": len(acc.advisory),
            "pre_existing_debt": acc.pre_existing,
            "false_positives_filtered": len(acc.false_positives),
        },
        "blocking_candidates": _sort_findings(acc.blocking),
        "advisory_findings": _sort_findings(acc.advisory),
        "false_positives_filtered": _sort_findings(acc.false_positives),
        "duration_seconds": duration_seconds,
    }


def _run_analysis(args: argparse.Namespace) -> tuple[dict[str, object], int]:
    started = time.monotonic()
    repo_root = args.repo_root.resolve()
    flags = (("python", args.python), ("swift", args.swift), ("shell", args.shell))
    enabled = {eco for eco, flag in flags if flag} or {"python", "swift", "shell"}

    ctx = resolve_git_context(repo_root, args.base, args.head)
    raw_total = _count_raw_changed_files(repo_root, ctx)
    selected = [ch for ch in collect_changed_files(repo_root, ctx) if ch.ecosystem in enabled]

    acc = _AnalysisAccumulator()
    if selected:
        _execute_selected_checks(args, ctx, selected, enabled, acc)

    summary = _build_summary(
        args, ctx, raw_total, selected, acc, round(time.monotonic() - started, 3)
    )
    _write_outputs(args.json_dir, summary)
    exit_code = 1 if (args.enforce_mode == "lint" and acc.blocking) else 0
    return (summary, exit_code)


def main(argv: list[str] | None = None) -> int:
    """CLI entrypoint returning 0 (clean/observe), 1 (blocking lint), or 2 (error)."""
    parser = _build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return 2 if exc.code != 0 else 0

    try:
        summary, exit_code = _run_analysis(args)
    except (GitContextError, ToolExecutionError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    counts = summary["counts"]
    assert isinstance(counts, dict)
    print(
        f"Incremental quality check ({summary['enforce_mode']}): "
        f"blocking={counts['blocking_candidates']} "
        f"advisory={counts['advisory_findings']} "
        f"pre_existing={counts['pre_existing_debt']} "
        f"fp_filtered={counts['false_positives_filtered']} "
        f"({summary['duration_seconds']}s)"
    )
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
