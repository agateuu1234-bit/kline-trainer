"""Structural file-size and Python production AST coupling checks."""

from __future__ import annotations

import ast
from dataclasses import dataclass
from pathlib import Path

from scripts.quality.diff_analyzer import QualityFinding
from scripts.quality.git_diff import ChangedFile

_SIZE_THRESHOLDS: dict[tuple[str, str], tuple[int, int]] = {
    ("python", "production"): (500, 25),
    ("swift", "production"): (500, 25),
    ("python", "tests"): (1000, 50),
    ("swift", "tests"): (1000, 50),
    ("shell", "operational"): (400, 25),
}


@dataclass(frozen=True)
class _ModuleFacts:
    imports: frozenset[str]
    private_refs: frozenset[tuple[str, str]]


def _count_lines(path: Path) -> int:
    if not path.is_file():
        return 0
    return len(path.read_text(encoding="utf-8", errors="replace").splitlines())


def _file_size_finding(
    ch: ChangedFile,
    head_lines: int,
    base_lines: int,
    limits: tuple[int, int],
) -> QualityFinding | None:
    threshold, min_growth = limits
    if head_lines <= threshold:
        return None
    if ch.status == "A":
        return QualityFinding(
            category="structural",
            tool="structural",
            ecosystem=ch.ecosystem,
            scope=ch.scope,
            path=ch.path,
            line=1,
            rule="file_size_exceeded",
            message=f"New file has {head_lines} lines (> {threshold})",
            change_kind="new_file",
            severity="warning",
            detail={"head_lines": head_lines, "threshold": threshold},
        )
    growth = head_lines - base_lines
    if base_lines > threshold and growth < min_growth:
        return None
    return QualityFinding(
        category="structural",
        tool="structural",
        ecosystem=ch.ecosystem,
        scope=ch.scope,
        path=ch.path,
        line=1,
        rule="file_size_growth",
        message=(
            f"File grew from {base_lines} to {head_lines} lines "
            f"(+{growth}, threshold {threshold})"
        ),
        change_kind="worsened",
        severity="warning",
        detail={"base_lines": base_lines, "head_lines": head_lines, "growth": growth},
    )


def analyze_file_sizes(
    changed_files: list[ChangedFile],
    base_root: Path,
    head_root: Path,
) -> list[QualityFinding]:
    """Flag oversized new files and legacy oversized files that grow materially."""
    findings: list[QualityFinding] = []
    for ch in changed_files:
        if ch.status == "D":
            continue
        limits = _SIZE_THRESHOLDS.get((ch.ecosystem, ch.scope))
        if limits is None:
            continue
        head_lines = _count_lines(head_root / ch.path)
        base_lines = 0 if ch.status == "A" else _count_lines(base_root / (ch.old_path or ch.path))
        finding = _file_size_finding(ch, head_lines, base_lines, limits)
        if finding is not None:
            findings.append(finding)
    return findings


def _rel_to_module(rel_path: str) -> str:
    no_ext = rel_path.removesuffix(".py")
    if no_ext.startswith("backend/"):
        no_ext = no_ext[len("backend/") :]
    return no_ext.replace("/", ".").removesuffix(".__init__")


def _is_private_name(name: str) -> bool:
    return name.startswith("_") and not (name.startswith("__") and name.endswith("__"))


def _resolve_from_module_name(node: ast.ImportFrom, current_module: str) -> str:
    if node.level == 0:
        return node.module or ""
    base_parts = current_module.split(".")[:-1]
    up = node.level - 1
    prefix = base_parts[: len(base_parts) - up] if up <= len(base_parts) else []
    return ".".join([*prefix, node.module] if node.module else prefix)


def _resolve_target_module(
    mod_name: str,
    current_module: str,
    known_modules: set[str],
) -> str | None:
    if mod_name == current_module or mod_name not in known_modules:
        return None
    return mod_name


def _record_import_from(
    node: ast.ImportFrom,
    current_module: str,
    known_modules: set[str],
    imports: set[str],
    priv_refs: set[tuple[str, str]],
    alias_to_mod: dict[str, str],
) -> None:
    mod_name = _resolve_from_module_name(node, current_module)
    target = _resolve_target_module(mod_name, current_module, known_modules)
    if target is not None:
        imports.add(target)

    for alias in node.names:
        sub_name = f"{mod_name}.{alias.name}" if mod_name else alias.name
        sub_mod = _resolve_target_module(sub_name, current_module, known_modules)
        if sub_mod is not None:
            imports.add(sub_mod)
            alias_to_mod[alias.asname or alias.name] = sub_mod
        elif target is not None and _is_private_name(alias.name):
            priv_refs.add((target, alias.name))


def _record_import_aliases(
    node: ast.Import,
    current_module: str,
    known_modules: set[str],
    imports: set[str],
    alias_to_mod: dict[str, str],
) -> None:
    for alias in node.names:
        if alias.name in known_modules and alias.name != current_module:
            imports.add(alias.name)
            alias_to_mod[alias.asname or alias.name.split(".")[0]] = alias.name


def _collect_import_nodes(
    tree: ast.AST,
    current_module: str,
    known_modules: set[str],
) -> tuple[set[str], set[tuple[str, str]], dict[str, str]]:
    imports: set[str] = set()
    priv_refs: set[tuple[str, str]] = set()
    alias_to_mod: dict[str, str] = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            _record_import_aliases(node, current_module, known_modules, imports, alias_to_mod)
        elif isinstance(node, ast.ImportFrom):
            _record_import_from(
                node, current_module, known_modules, imports, priv_refs, alias_to_mod
            )
    return (imports, priv_refs, alias_to_mod)


def _collect_private_attrs(
    tree: ast.AST,
    current_module: str,
    alias_to_mod: dict[str, str],
) -> set[tuple[str, str]]:
    priv_refs: set[tuple[str, str]] = set()
    for node in ast.walk(tree):
        if not (isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name)):
            continue
        target_mod = alias_to_mod.get(node.value.id)
        if target_mod and target_mod != current_module and _is_private_name(node.attr):
            priv_refs.add((target_mod, node.attr))
    return priv_refs


def _extract_module_facts(
    file_path: Path,
    current_module: str,
    known_modules: set[str],
) -> _ModuleFacts:
    if not file_path.is_file():
        return _ModuleFacts(frozenset(), frozenset())
    try:
        tree = ast.parse(file_path.read_text(encoding="utf-8"), filename=str(file_path))
    except SyntaxError:
        return _ModuleFacts(frozenset(), frozenset())
    imports, priv_refs, alias_to_mod = _collect_import_nodes(tree, current_module, known_modules)
    priv_refs |= _collect_private_attrs(tree, current_module, alias_to_mod)
    return _ModuleFacts(frozenset(imports), frozenset(priv_refs))


def _tarjan_cycles(graph: dict[str, frozenset[str]]) -> list[frozenset[str]]:
    state = {"idx": 0}
    indices: dict[str, int] = {}
    lowlink: dict[str, int] = {}
    stack: list[str] = []
    on_stack: set[str] = set()
    cycles: list[frozenset[str]] = []

    def strongconnect(node: str) -> None:
        indices[node] = lowlink[node] = state["idx"]
        state["idx"] += 1
        stack.append(node)
        on_stack.add(node)
        for nxt in sorted(graph.get(node, ())):
            if nxt not in indices:
                strongconnect(nxt)
                lowlink[node] = min(lowlink[node], lowlink[nxt])
            elif nxt in on_stack:
                lowlink[node] = min(lowlink[node], indices[nxt])
        if lowlink[node] == indices[node]:
            scc = _pop_scc(stack, on_stack, node)
            if len(scc) > 1:
                cycles.append(frozenset(scc))

    for mod in sorted(graph):
        if mod not in indices:
            strongconnect(mod)
    return cycles


def _pop_scc(stack: list[str], on_stack: set[str], root: str) -> list[str]:
    scc: list[str] = []
    while stack:
        w = stack.pop()
        on_stack.remove(w)
        scc.append(w)
        if w == root:
            break
    return scc


def _build_facts_map(root: Path, prod_files: list[str]) -> dict[str, _ModuleFacts]:
    mod_by_path = {p: _rel_to_module(p) for p in prod_files}
    known_mods = set(mod_by_path.values())
    return {
        mod: _extract_module_facts(root / path, mod, known_mods)
        for path, mod in mod_by_path.items()
    }


def _collect_cycle_findings(
    base_facts: dict[str, _ModuleFacts],
    head_facts: dict[str, _ModuleFacts],
    changed_by_mod: dict[str, ChangedFile],
    rename_map: dict[str, str],
) -> tuple[list[QualityFinding], int]:
    raw_base_cycles = _tarjan_cycles({m: f.imports for m, f in base_facts.items()})
    base_cycles = {frozenset(rename_map.get(m, m) for m in scc) for scc in raw_base_cycles}
    head_cycles = _tarjan_cycles({m: f.imports for m, f in head_facts.items()})
    findings: list[QualityFinding] = []
    pre_existing = 0
    for scc in head_cycles:
        if scc in base_cycles:
            pre_existing += 1
            continue
        touched = sorted(m for m in scc if m in changed_by_mod)
        if not touched:
            continue
        ch = changed_by_mod[touched[0]]
        mods_str = " <-> ".join(sorted(scc))
        findings.append(
            QualityFinding(
                category="coupling",
                tool="ast_coupling",
                ecosystem="python",
                scope="production",
                path=ch.path,
                line=1,
                rule="new_import_cycle",
                message=f"Newly introduced import cycle: {mods_str}",
                change_kind="new_cycle",
                severity="warning",
                detail={"cycle_modules": sorted(scc)},
            )
        )
    return (findings, pre_existing)


def _collect_module_coupling(
    ch: ChangedFile,
    bf: _ModuleFacts,
    hf: _ModuleFacts,
    rename_map: dict[str, str],
) -> list[QualityFinding]:
    findings: list[QualityFinding] = []
    base_priv = {(rename_map.get(mod, mod), sym) for mod, sym in bf.private_refs}
    for target_mod, sym in sorted(hf.private_refs - base_priv):
        findings.append(
            QualityFinding(
                category="coupling",
                tool="ast_coupling",
                ecosystem="python",
                scope="production",
                path=ch.path,
                line=1,
                rule="new_private_coupling",
                message=f"New cross-module private coupling: {target_mod}.{sym}",
                change_kind="new_coupling",
                severity="warning",
                detail={"target_module": target_mod, "symbol": sym},
            )
        )
    if len(hf.imports) > 6 and (ch.status == "A" or len(hf.imports) > len(bf.imports)):
        findings.append(
            QualityFinding(
                category="coupling",
                tool="ast_coupling",
                ecosystem="python",
                scope="production",
                path=ch.path,
                line=1,
                rule="high_fan_out",
                message=f"Local production fan-out grew to {len(hf.imports)} (> 6)",
                change_kind="new_file" if ch.status == "A" else "worsened",
                severity="warning",
                detail={"base_fan_out": len(bf.imports), "head_fan_out": len(hf.imports)},
            )
        )
    return findings


def _build_rename_map(changed_prod: list[ChangedFile]) -> dict[str, str]:
    return {
        _rel_to_module(ch.old_path): _rel_to_module(ch.path)
        for ch in changed_prod
        if ch.old_path
    }


def analyze_python_coupling(
    changed_files: list[ChangedFile],
    base_root: Path,
    head_root: Path,
    base_prod_files: list[str],
    head_prod_files: list[str],
) -> tuple[list[QualityFinding], int]:
    """Detect new Python production import cycles, private coupling, and high fan-out."""
    changed_prod = [
        ch
        for ch in changed_files
        if ch.ecosystem == "python" and ch.scope == "production" and ch.status != "D"
    ]
    if not changed_prod:
        return ([], 0)

    base_facts = _build_facts_map(base_root, base_prod_files)
    head_facts = _build_facts_map(head_root, head_prod_files)
    rename_map = _build_rename_map(changed_prod)
    changed_by_mod = {_rel_to_module(ch.path): ch for ch in changed_prod}
    findings, pre_cycles = _collect_cycle_findings(
        base_facts, head_facts, changed_by_mod, rename_map
    )

    empty = _ModuleFacts(frozenset(), frozenset())
    for ch in changed_prod:
        hf = head_facts.get(_rel_to_module(ch.path), empty)
        bf = (
            empty
            if ch.status == "A"
            else base_facts.get(_rel_to_module(ch.old_path or ch.path), empty)
        )
        findings.extend(_collect_module_coupling(ch, bf, hf, rename_map))
    return (findings, pre_cycles)
