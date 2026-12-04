#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="$REPO_ROOT/scripts/quality-check.sh"
WORKFLOW="$REPO_ROOT/.github/workflows/quality-check.yml"

if [ ! -x "$RUNNER" ]; then
    echo "FAIL: runner missing or not executable: $RUNNER" >&2
    exit 1
fi

TMP_BASE="$(mktemp -d)"
trap 'rm -rf "$TMP_BASE"' EXIT

PASS=0
FAIL=0

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS  $label"
        PASS=$((PASS + 1))
    else
        echo "FAIL  $label (expected=$expected actual=$actual)" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_nonzero() {
    local label="$1" actual="$2"
    if [ "$actual" -ne 0 ]; then
        echo "PASS  $label (rc=$actual)"
        PASS=$((PASS + 1))
    else
        echo "FAIL  $label (expected non-zero, got 0)" >&2
        FAIL=$((FAIL + 1))
    fi
}

make_fixture_repo() {
    local dir="$1"
    mkdir -p "$dir/backend/app" "$dir/backend/tests" "$dir/backend/scripts" \
        "$dir/scripts" "$dir/tools" "$dir/.github/scripts" \
        "$dir/tests/scripts" "$dir/backend/sql" "$dir/.claude/hooks" \
        "$dir/ios/Contracts/Sources" "$dir/ios/Contracts/Tests" \
        "$dir/ios/KlineTrainer/KlineTrainer"
    cat <<'PY' > "$dir/backend/top.py"
def entry() -> int:
    return 1
PY
    cat <<'PY' > "$dir/backend/app/mod.py"
def ok() -> int:
    return 1
PY
    cat <<'PY' > "$dir/backend/tests/test_mod.py"
def test_ok():
    assert True
PY
    cat <<'PY' > "$dir/backend/scripts/helper.py"
def run() -> int:
    return 0
PY
    cat <<'SH' > "$dir/scripts/hello.sh"
#!/usr/bin/env bash
echo "ok"
SH
    cat <<'SW' > "$dir/ios/Contracts/Sources/Clean.swift"
struct Clean {
    func value() -> Int { 1 }
}
SW
    cat <<'SW' > "$dir/ios/Contracts/Tests/CleanTests.swift"
struct CleanTests {}
SW
    cat <<'SW' > "$dir/ios/KlineTrainer/KlineTrainer/App.swift"
struct AppEntry {}
SW
    cp "$REPO_ROOT/ruff.toml" "$dir/ruff.toml"
    cp "$REPO_ROOT/.swiftlint.yml" "$dir/.swiftlint.yml"
}

make_shim_bin() {
    local bin_dir="$1" mode="$2"
    mkdir -p "$bin_dir"

    cat <<SH > "$bin_dir/ruff"
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "ruff 0.17.6"; exit 0; fi
if [ "$mode" = "ruff_err" ]; then echo "ruff config error" >&2; exit 2; fi
if [ "$mode" = "dirty" ]; then
    echo '[{"code":"C901","filename":"backend/app/mod.py","location":{"row":1},"message":"too complex"}]'
    exit 1
fi
echo '[]'
exit 0
SH

    cat <<SH > "$bin_dir/vulture"
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "vulture 2.16"; exit 0; fi
if [ "$mode" = "vulture_err" ]; then echo "vulture fatal" >&2; exit 1; fi
if [ "$mode" = "dirty" ]; then
    echo "backend/app/mod.py:1: unused function 'dead' (90% confidence)"
    exit 3
fi
exit 0
SH

    cat <<SH > "$bin_dir/lizard"
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "1.26.1"; exit 0; fi
if [ "$mode" = "lizard_zero" ]; then
    echo "0 file analyzed."
    exit 0
fi
if [ "$mode" = "lizard_err" ]; then echo "lizard crash" >&2; exit 2; fi
if [ "$mode" = "dirty" ]; then
    echo "backend/app/mod.py:1: warning: ok has 12 CCN and 100 NLOC (10 params)"
    echo "1 file analyzed."
    echo "Total nloc   Avg.NLOC  AvgCCN  Avg.token  Avg.CogC   Fun Cnt  Warning cnt   Fun Rt   nloc Rt"
    echo "------------------------------------------------------------------------------------------"
    echo "       120      60.0    12.0      200.0      18.0        2            1      0.50    0.80"
    echo "Total duplicate rate: 5.00%"
    exit 1
fi
echo "1 file analyzed."
echo "Total nloc   Avg.NLOC  AvgCCN  Avg.token  Avg.CogC   Fun Cnt  Warning cnt   Fun Rt   nloc Rt"
echo "------------------------------------------------------------------------------------------"
echo "        10      10.0     1.0       20.0       0.0        1            0      0.00    0.00"
echo "Total duplicate rate: 0.00%"
exit 0
SH

    cat <<SH > "$bin_dir/complexipy"
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "complexipy 9.0.0"; exit 0; fi
if [ "$mode" = "complexipy_err" ]; then echo "complexipy failed" >&2; exit 1; fi
out_path=""
while [ \$# -gt 0 ]; do
    if [ "\$1" = "--output" ]; then
        out_path="\${2:-}"
        shift 2
        continue
    fi
    shift
done
if [ -n "\$out_path" ]; then
    if [ "$mode" = "dirty" ]; then
        echo '[{"file_name":"mod.py","function_name":"ok","complexity":18,"path":"backend/app/mod.py"}]' > "\$out_path"
    else
        echo '[{"file_name":"mod.py","function_name":"ok","complexity":2,"path":"backend/app/mod.py"}]' > "\$out_path"
    fi
fi
exit 0
SH

    cat <<SH > "$bin_dir/swiftlint"
#!/usr/bin/env bash
if [ "\${1:-}" = "version" ]; then echo "0.65.1"; exit 0; fi
if [ "$mode" = "swiftlint_err" ]; then echo "Could not read configuration" >&2; exit 134; fi
if [ "$mode" = "swiftlint_badjson" ]; then echo "NOT JSON"; exit 2; fi
if [ "$mode" = "dirty" ]; then
    echo '[{"rule_id":"cyclomatic_complexity","severity":"Error","file":"ios/Contracts/Sources/Clean.swift","line":1,"reason":"too complex"}]'
    exit 2
fi
echo '[]'
exit 0
SH

    cat <<SH > "$bin_dir/shellcheck"
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "version: 0.11.0"; exit 0; fi
if [ "$mode" = "shellcheck_err" ]; then echo "shellcheck open error" >&2; exit 2; fi
if [ "$mode" = "dirty" ]; then
    echo '[{"file":"scripts/hello.sh","line":2,"level":"warning","code":2086,"message":"Double quote"}]'
    exit 1
fi
echo '[]'
exit 0
SH

    chmod +x "$bin_dir"/*
}

run_with_shims() {
    local repo_dir="$1" bin_dir="$2" json_dir="$3"
    shift 3
    QUALITY_REPO_ROOT="$repo_dir" \
        QUALITY_VENV="$bin_dir/.." \
        QUALITY_SWIFTLINT_BIN="$bin_dir/swiftlint" \
        QUALITY_SHELLCHECK_BIN="$bin_dir/shellcheck" \
        "$RUNNER" --json-dir "$json_dir" "$@"
}

# 1. Clean repo -> exit 0
FIX_CLEAN="$TMP_BASE/repo_clean"
make_fixture_repo "$FIX_CLEAN"
mkdir -p "$TMP_BASE/venv_clean"
make_shim_bin "$TMP_BASE/venv_clean/bin" "clean"
set +e
run_with_shims "$FIX_CLEAN" "$TMP_BASE/venv_clean/bin" "$TMP_BASE/json_clean" --all > "$TMP_BASE/clean.out" 2>&1
rc=$?
set -e
assert_eq "clean run exits 0" "0" "$rc"
assert_eq "summary json created" "0" "$(test -s "$TMP_BASE/json_clean/summary.json" && echo 0 || echo 1)"

# 2. Dirty repo (all tools emit findings rc=1/2/3) -> exit 0 (observation mode)
FIX_DIRTY="$TMP_BASE/repo_dirty"
make_fixture_repo "$FIX_DIRTY"
mkdir -p "$TMP_BASE/venv_dirty"
make_shim_bin "$TMP_BASE/venv_dirty/bin" "dirty"
set +e
run_with_shims "$FIX_DIRTY" "$TMP_BASE/venv_dirty/bin" "$TMP_BASE/json_dirty" --all > "$TMP_BASE/dirty.out" 2>&1
rc=$?
set -e
assert_eq "observation findings exit 0" "0" "$rc"
python3 - "$TMP_BASE/json_dirty/summary.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert s["python"]["ruff"]["production_findings"] == 1, s
assert s["python"]["vulture"]["production_findings"] == 1, s
assert s["python"]["lizard"]["production"]["nloc"] == 120, s
assert s["python"]["lizard"]["production"]["warning_count"] == 1, s
assert s["swift"]["swiftlint"]["production_findings"] == 1, s
assert s["shell"]["shellcheck"]["operational_findings"] == 1, s
PY
assert_eq "dirty summary counts captured" "0" "$?"

# 3. Failure modes -> must exit non-zero
for err_mode in ruff_err vulture_err lizard_zero lizard_err complexipy_err swiftlint_err swiftlint_badjson shellcheck_err; do
    mkdir -p "$TMP_BASE/venv_${err_mode}"
    make_shim_bin "$TMP_BASE/venv_${err_mode}/bin" "$err_mode"
    set +e
    run_with_shims "$FIX_CLEAN" "$TMP_BASE/venv_${err_mode}/bin" "$TMP_BASE/json_${err_mode}" --all > "$TMP_BASE/${err_mode}.out" 2>&1
    rc=$?
    set -e
    assert_nonzero "tool failure exits non-zero ($err_mode)" "$rc"
done

# 4. Missing binary -> exit non-zero
set +e
QUALITY_REPO_ROOT="$FIX_CLEAN" \
    QUALITY_VENV="$TMP_BASE/venv_clean" \
    QUALITY_SWIFTLINT_BIN="/nonexistent/swiftlint" \
    QUALITY_SHELLCHECK_BIN="$TMP_BASE/venv_clean/bin/shellcheck" \
    "$RUNNER" --swift > "$TMP_BASE/missing_bin.out" 2>&1
rc=$?
set -e
assert_nonzero "missing swiftlint exits non-zero" "$rc"

# 5. Missing target path -> exit non-zero
FIX_MISSING="$TMP_BASE/repo_missing_target"
make_fixture_repo "$FIX_MISSING"
rm -rf "$FIX_MISSING/backend/app"
set +e
run_with_shims "$FIX_MISSING" "$TMP_BASE/venv_clean/bin" "$TMP_BASE/json_missing" --python > "$TMP_BASE/missing_target.out" 2>&1
rc=$?
set -e
assert_nonzero "missing target dir exits non-zero" "$rc"

# 6. Real-tool smoke test (uses installed Python/Shell tools when present; catches shim drift)
VENV_DIR_REAL="${QUALITY_VENV:-$REPO_ROOT/.venv}"
if [ -x "$VENV_DIR_REAL/bin/ruff" ] && command -v shellcheck >/dev/null 2>&1; then
    FIX_REAL="$TMP_BASE/repo_real"
    make_fixture_repo "$FIX_REAL"
    cat <<'PY' > "$FIX_REAL/backend/app/mod.py"
import os

def complex_fn(a, b, c, d, e, f, g):
    if a:
        if b:
            if c:
                if d:
                    return 1
    return 0
PY
    cat <<'SH' > "$FIX_REAL/scripts/hello.sh"
#!/usr/bin/env bash
echo $1
SH
    set +e
    QUALITY_REPO_ROOT="$FIX_REAL" QUALITY_VENV="$VENV_DIR_REAL" \
        "$RUNNER" --python --shell --json-dir "$TMP_BASE/json_real" > "$TMP_BASE/real.out" 2>&1
    rc=$?
    set -e
    assert_eq "real python+shell tools exit 0 in observation mode" "0" "$rc"
    python3 - "$TMP_BASE/json_real/summary.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert s["python"]["ruff"]["production_findings"] > 0, s
assert s["shell"]["shellcheck"]["operational_findings"] > 0, s
PY
    assert_eq "real-tool smoke captured findings" "0" "$?"
    assert_eq "no .ruff_cache left in repo" "0" "$(test ! -e "$FIX_REAL/.ruff_cache" && echo 0 || echo 1)"
    assert_eq "no .complexipy_cache left in repo" "0" "$(test ! -e "$FIX_REAL/.complexipy_cache" && echo 0 || echo 1)"
fi

# 7. Workflow YAML & repo pin checks
PY_YAML_BIN="$REPO_ROOT/.venv/bin/python"
if [ ! -x "$PY_YAML_BIN" ]; then
    PY_YAML_BIN="python3"
fi
"$PY_YAML_BIN" - "$REPO_ROOT" "$WORKFLOW" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
wf_path = pathlib.Path(sys.argv[2])
assert wf_path.is_file(), f"missing workflow: {wf_path}"
text = wf_path.read_text(encoding="utf-8")

try:
    import yaml  # optional in minimal CI env
    data = yaml.safe_load(text)
    on_sec = data.get("on") if "on" in data else data.get(True)
    assert isinstance(on_sec, dict), f"missing on section: {data.keys()}"
    for evt in ("pull_request", "push", "workflow_dispatch"):
        assert evt in on_sec, f"missing trigger {evt}"
    assert data.get("permissions") == {"contents": "read"}, data.get("permissions")
    jobs = data["jobs"]
    assert "python-and-shell-quality" in jobs
    assert "swift-quality" in jobs
    for jname, job in jobs.items():
        for step in job.get("steps", []):
            uses = step.get("uses")
            if uses:
                assert re.search(r"@[0-9a-f]{40}$", uses), f"{jname} unpinned uses: {uses}"
    for jname in ("python-and-shell-quality", "swift-quality"):
        steps = jobs[jname].get("steps", [])
        checkouts = [s for s in steps if str(s.get("uses", "")).startswith("actions/checkout@")]
        assert checkouts and checkouts[0].get("with", {}).get("fetch-depth") == 0, f"{jname} needs fetch-depth: 0"
        runs = "\n".join(str(s.get("run", "")) for s in steps)
        assert "requirements-quality.txt" in runs, f"{jname} must install requirements-quality.txt"
        assert "test_incremental_*.py" in runs, f"{jname} must run incremental unittest suite"
        assert "--incremental" in runs and "--enforce-mode observe" in runs, f"{jname} missing incremental observe step"
        for s in steps:
            run_body = str(s.get("run", ""))
            assert "${{" not in run_body, f"{jname} unsafe expression in run script: {s.get('name')}"
except ImportError:
    assert "permissions:\n  contents: read" in text
    assert "pull_request:" in text and "workflow_dispatch:" in text
    assert "python-and-shell-quality:" in text and "swift-quality:" in text
    assert text.count("fetch-depth: 0") >= 2
    assert text.count("requirements-quality.txt") >= 2
    assert text.count("test_incremental_*.py") >= 2
    assert text.count("--incremental") >= 2
    for m in re.findall(r"uses:\s*(\S+)", text):
        assert re.search(r"@[0-9a-f]{40}$", m), f"unpinned uses: {m}"

assert "requirements-quality.txt" in text
assert "bash tests/scripts/test-quality-check.sh" in text
assert "./scripts/quality-check.sh --python --shell" in text
assert "0.65.1/portable_swiftlint.zip" in text
assert "c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0" in text
assert "./scripts/quality-check.sh --swift" in text
assert "incremental_summary.md" in text
assert "QUALITY_SWIFTLINT_BIN: /tmp/swiftlint-bin/swiftlint" in text

reqs = (root / "requirements-quality.txt").read_text(encoding="utf-8")
for pin in ("ruff==0.17.6", "vulture==2.16", "lizard==1.26.1", "complexipy==9.0.0"):
    assert pin in reqs, f"missing pin {pin}"
PY
assert_eq "workflow YAML and pins valid" "0" "$?"

# 8. Incremental CLI contract checks
HELP_OUT="$("$RUNNER" --help 2>&1)"
for needle in "--incremental" "--base" "--head" "--enforce-mode" "0" "1" "2"; do
    if grep -qF -- "$needle" <<< "$HELP_OUT"; then
        rc=0
    else
        rc=1
    fi
    assert_eq "help documents $needle" "0" "$rc"
done

check_bad_cli() {
    local label="$1"
    shift
    set +e
    "$RUNNER" "$@" > "$TMP_BASE/bad_cli.out" 2>&1
    local rc=$?
    set -e
    assert_eq "invalid incremental args exit 2 ($label)" "2" "$rc"
}

check_bad_cli "base without incremental" --base origin/main
check_bad_cli "head without incremental" --head HEAD
check_bad_cli "enforce without incremental" --enforce-mode lint
check_bad_cli "missing --base arg" --incremental --base
check_bad_cli "missing --head arg" --incremental --head
check_bad_cli "missing --enforce-mode arg" --incremental --enforce-mode
check_bad_cli "invalid --enforce-mode" --incremental --enforce-mode bogus

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
