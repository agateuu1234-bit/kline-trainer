#!/usr/bin/env bash
set -euo pipefail

DEFAULT_REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_ROOT="${QUALITY_REPO_ROOT:-$DEFAULT_REPO_ROOT}"
VENV_DIR="${QUALITY_VENV:-$REPO_ROOT/.venv}"

RUN_PYTHON=0
RUN_SWIFT=0
RUN_SHELL=0
JSON_DIR=""
INCREMENTAL=0
BASE_REF="origin/main"
HEAD_REF=""
ENFORCE_MODE="observe"
HAS_BASE_ARG=0
HAS_ENFORCE_ARG=0

usage() {
    cat <<'EOF'
Usage: quality-check.sh [--all] [--python] [--swift] [--shell] [--json-dir <dir>]
                        [--incremental] [--base <ref>] [--head <ref>] [--enforce-mode <observe|lint>]
Engineering-quality runner (full-repository observation by default, or Git-aware incremental).
Exit codes:
  0  Clean code, observation findings, or lint mode with zero blocking candidates.
  1  Incremental lint enforcement mode detected blocking candidates.
  2  Tool execution, Git context, or configuration/CLI failure.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --all)
            RUN_PYTHON=1
            RUN_SWIFT=1
            RUN_SHELL=1
            shift
            ;;
        --python)
            RUN_PYTHON=1
            shift
            ;;
        --swift)
            RUN_SWIFT=1
            shift
            ;;
        --shell)
            RUN_SHELL=1
            shift
            ;;
        --json-dir)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: --json-dir requires a path" >&2
                exit 2
            fi
            JSON_DIR="$2"
            shift 2
            ;;
        --incremental)
            INCREMENTAL=1
            shift
            ;;
        --base)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: --base requires a ref" >&2
                exit 2
            fi
            BASE_REF="$2"
            HAS_BASE_ARG=1
            shift 2
            ;;
        --head)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: --head requires a ref" >&2
                exit 2
            fi
            HEAD_REF="$2"
            shift 2
            ;;
        --enforce-mode)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: --enforce-mode requires observe or lint" >&2
                exit 2
            fi
            case "$2" in
                observe|lint) ENFORCE_MODE="$2" ;;
                *)
                    echo "ERROR: invalid --enforce-mode: $2 (expected observe or lint)" >&2
                    exit 2
                    ;;
            esac
            HAS_ENFORCE_ARG=1
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ "$INCREMENTAL" -eq 0 ] && { [ "$HAS_BASE_ARG" -eq 1 ] || [ -n "$HEAD_REF" ] || [ "$HAS_ENFORCE_ARG" -eq 1 ]; }; then
    echo "ERROR: --base, --head, and --enforce-mode require --incremental" >&2
    exit 2
fi

if [ "$RUN_PYTHON" -eq 0 ] && [ "$RUN_SWIFT" -eq 0 ] && [ "$RUN_SHELL" -eq 0 ]; then
    RUN_PYTHON=1
    RUN_SWIFT=1
    RUN_SHELL=1
fi

TMP_JSON_DIR=""
if [ -z "$JSON_DIR" ]; then
    TMP_JSON_DIR="$(mktemp -d)"
    JSON_DIR="$TMP_JSON_DIR"
else
    mkdir -p "$JSON_DIR"
fi
cleanup() {
    if [ -n "$TMP_JSON_DIR" ] && [ -d "$TMP_JSON_DIR" ]; then
        rm -rf "$TMP_JSON_DIR"
    fi
}
trap cleanup EXIT

resolve_python_bin() {
    if [ -n "${QUALITY_PYTHON_BIN:-}" ]; then
        printf '%s\n' "$QUALITY_PYTHON_BIN"
        return 0
    fi
    if [ -x "$VENV_DIR/bin/python" ]; then
        printf '%s\n' "$VENV_DIR/bin/python"
        return 0
    fi
    if [ -x "$VENV_DIR/bin/python3" ]; then
        printf '%s\n' "$VENV_DIR/bin/python3"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        command -v python3
        return 0
    fi
    echo "ERROR: required python3 interpreter not found" >&2
    return 2
}

opt_py_tool() {
    local override="$1"
    local name="$2"
    if [ -n "$override" ]; then
        printf '%s\n' "$override"
        return 0
    fi
    if [ -x "$VENV_DIR/bin/$name" ]; then
        printf '%s\n' "$VENV_DIR/bin/$name"
        return 0
    fi
    command -v "$name" || true
}

if [ "$INCREMENTAL" -eq 1 ]; then
    PYTHON_BIN="$(resolve_python_bin)"
    RUFF_BIN="$(opt_py_tool "${QUALITY_RUFF_BIN:-}" ruff)"
    VULTURE_BIN="$(opt_py_tool "${QUALITY_VULTURE_BIN:-}" vulture)"
    LIZARD_BIN="$(opt_py_tool "${QUALITY_LIZARD_BIN:-}" lizard)"
    COMPLEXIPY_BIN="$(opt_py_tool "${QUALITY_COMPLEXIPY_BIN:-}" complexipy)"
    SWIFTLINT_BIN="${QUALITY_SWIFTLINT_BIN:-$(command -v swiftlint || true)}"
    SHELLCHECK_BIN="${QUALITY_SHELLCHECK_BIN:-$(command -v shellcheck || true)}"

    INC_ARGS=(
        "$DEFAULT_REPO_ROOT/scripts/quality/incremental.py"
        --repo-root "$REPO_ROOT"
        --base "$BASE_REF"
        --json-dir "$JSON_DIR"
        --enforce-mode "$ENFORCE_MODE"
        --ruff-bin "$RUFF_BIN"
        --vulture-bin "$VULTURE_BIN"
        --lizard-bin "$LIZARD_BIN"
        --complexipy-bin "$COMPLEXIPY_BIN"
        --swiftlint-bin "$SWIFTLINT_BIN"
        --shellcheck-bin "$SHELLCHECK_BIN"
    )
    if [ "$RUN_PYTHON" -eq 1 ]; then
        INC_ARGS+=(--python)
    fi
    if [ "$RUN_SWIFT" -eq 1 ]; then
        INC_ARGS+=(--swift)
    fi
    if [ "$RUN_SHELL" -eq 1 ]; then
        INC_ARGS+=(--shell)
    fi
    if [ -n "$HEAD_REF" ]; then
        INC_ARGS+=(--head "$HEAD_REF")
    fi

    rc=0
    "$PYTHON_BIN" "${INC_ARGS[@]}" || rc=$?
    exit "$rc"
fi

resolve_py_tool() {
    local name="$1"
    if [ -x "$VENV_DIR/bin/$name" ]; then
        printf '%s\n' "$VENV_DIR/bin/$name"
        return 0
    fi
    if command -v "$name" >/dev/null 2>&1; then
        command -v "$name"
        return 0
    fi
    echo "ERROR: required Python quality tool not found: $name (checked $VENV_DIR/bin and PATH)" >&2
    return 1
}

require_dir() {
    local rel="$1"
    if [ ! -d "$REPO_ROOT/$rel" ]; then
        echo "ERROR: required target directory missing: $REPO_ROOT/$rel" >&2
        exit 1
    fi
}

require_file() {
    local rel="$1"
    if [ ! -f "$REPO_ROOT/$rel" ]; then
        echo "ERROR: required file missing: $REPO_ROOT/$rel" >&2
        exit 1
    fi
}

run_ruff_scope() {
    local scope="$1" out_json="$2"
    shift 2
    local err_file="$JSON_DIR/ruff_${scope}.err"
    local rc=0
    "$RUFF_BIN" check --no-cache --config "$REPO_ROOT/ruff.toml" --output-format json "$@" > "$out_json" 2> "$err_file" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        echo "ERROR: ruff failed in scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit "$rc"
    fi
    python3 -c 'import json, sys; data = json.load(open(sys.argv[1], encoding="utf-8")); assert isinstance(data, list)' "$out_json"
}

run_vulture_scope() {
    local scope="$1" out_txt="$2"
    shift 2
    local err_file="$JSON_DIR/vulture_${scope}.err"
    local rc=0
    "$VULTURE_BIN" --min-confidence 80 "$@" > "$out_txt" 2> "$err_file" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then
        echo "ERROR: vulture failed in scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit "$rc"
    fi
}

run_lizard_scope() {
    local lang="$1" scope="$2" out_txt="$3"
    shift 3
    local err_file="$JSON_DIR/lizard_${lang}_${scope}.err"
    local rc=0
    "$LIZARD_BIN" -l "$lang" -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate "$@" > "$out_txt" 2> "$err_file" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        echo "ERROR: lizard failed in $lang scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit "$rc"
    fi
    if [ -s "$err_file" ]; then
        echo "ERROR: lizard emitted stderr in $lang scope '$scope':" >&2
        cat "$err_file" >&2
        exit 1
    fi
    if grep -qE '^0 file analyzed\.' "$out_txt"; then
        echo "ERROR: lizard analyzed 0 files in $lang scope '$scope'" >&2
        exit 1
    fi
}

run_complexipy_scope() {
    local scope="$1" out_json="$2"
    shift 2
    local err_file="$JSON_DIR/complexipy_${scope}.err"
    local rc=0
    "$COMPLEXIPY_BIN" --ignore-complexity --max-complexity-allowed 15 --cache-dir "$JSON_DIR/complexipy_cache" --output-format json --output "$out_json" -q "$@" > /dev/null 2> "$err_file" || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "ERROR: complexipy failed in scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit "$rc"
    fi
    python3 -c 'import json, sys; data = json.load(open(sys.argv[1], encoding="utf-8")); assert isinstance(data, list)' "$out_json"
}

run_swiftlint_scope() {
    local scope="$1" out_json="$2"
    shift 2
    local err_file="$JSON_DIR/swiftlint_${scope}.err"
    local rc=0
    "$SWIFTLINT_BIN" lint --no-cache --config "$REPO_ROOT/.swiftlint.yml" --reporter json "$@" > "$out_json" 2> "$err_file" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
        echo "ERROR: swiftlint failed in scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit "$rc"
    fi
    if ! python3 -c 'import json, sys; data = json.load(open(sys.argv[1], encoding="utf-8")); assert isinstance(data, list)' "$out_json" 2>/dev/null; then
        echo "ERROR: swiftlint produced invalid JSON in scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit 1
    fi
}

run_shellcheck_scope() {
    local scope="$1" out_json="$2"
    shift 2
    local err_file="$JSON_DIR/shellcheck_${scope}.err"
    local rc=0
    "$SHELLCHECK_BIN" -f json "$@" > "$out_json" 2> "$err_file" || rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        echo "ERROR: shellcheck failed in scope '$scope' (rc=$rc):" >&2
        cat "$err_file" >&2
        exit "$rc"
    fi
    python3 -c 'import json, sys; data = json.load(open(sys.argv[1], encoding="utf-8")); assert isinstance(data, list)' "$out_json"
}

echo "=== Engineering-Quality Observation Check ==="
echo "Repo root: $REPO_ROOT"

if [ "$RUN_PYTHON" -eq 1 ]; then
    RUFF_BIN="$(resolve_py_tool ruff)"
    VULTURE_BIN="$(resolve_py_tool vulture)"
    LIZARD_BIN="$(resolve_py_tool lizard)"
    COMPLEXIPY_BIN="$(resolve_py_tool complexipy)"

    require_file "ruff.toml"
    require_dir "backend/app"
    require_dir "backend/tests"
    require_dir "backend/scripts"

    echo "Tools (Python): $("$RUFF_BIN" --version) | $("$VULTURE_BIN" --version) | lizard $("$LIZARD_BIN" --version) | $("$COMPLEXIPY_BIN" --version)"

    PY_PROD=()
    while IFS= read -r f; do PY_PROD+=("$f"); done < <(find "$REPO_ROOT/backend" -maxdepth 1 -name '*.py' | sort)
    PY_PROD+=("$REPO_ROOT/backend/app")
    if [ "${#PY_PROD[@]}" -le 1 ]; then
        echo "ERROR: no backend/*.py files found in Python production scope" >&2
        exit 1
    fi

    PY_TESTS=("$REPO_ROOT/backend/tests")
    if [ -d "$REPO_ROOT/tests" ]; then
        while IFS= read -r f; do PY_TESTS+=("$f"); done < <(find "$REPO_ROOT/tests" -name '*.py' | sort)
    fi

    PY_SCRIPTS=("$REPO_ROOT/backend/scripts")
    for extra in scripts tools .github/scripts; do
        if [ -d "$REPO_ROOT/$extra" ]; then
            while IFS= read -r f; do PY_SCRIPTS+=("$f"); done < <(find "$REPO_ROOT/$extra" -name '*.py' | sort)
        fi
    done

    run_ruff_scope "production" "$JSON_DIR/ruff_production.json" "${PY_PROD[@]}"
    run_ruff_scope "tests" "$JSON_DIR/ruff_tests.json" "${PY_TESTS[@]}"
    run_ruff_scope "scripts" "$JSON_DIR/ruff_scripts.json" "${PY_SCRIPTS[@]}"

    # Vulture runs on production + scripts only (test_* and pytest fixtures are dynamic entrypoints).
    run_vulture_scope "production" "$JSON_DIR/vulture_production.txt" "${PY_PROD[@]}"
    run_vulture_scope "scripts" "$JSON_DIR/vulture_scripts.txt" "${PY_SCRIPTS[@]}"

    run_lizard_scope "python" "production" "$JSON_DIR/lizard_python_production.txt" "${PY_PROD[@]}"
    run_lizard_scope "python" "tests" "$JSON_DIR/lizard_python_tests.txt" "${PY_TESTS[@]}"
    run_lizard_scope "python" "scripts" "$JSON_DIR/lizard_python_scripts.txt" "${PY_SCRIPTS[@]}"

    run_complexipy_scope "production" "$JSON_DIR/complexipy_production.json" "${PY_PROD[@]}"
    run_complexipy_scope "tests" "$JSON_DIR/complexipy_tests.json" "${PY_TESTS[@]}"
    run_complexipy_scope "scripts" "$JSON_DIR/complexipy_scripts.json" "${PY_SCRIPTS[@]}"
fi

if [ "$RUN_SWIFT" -eq 1 ]; then
    SWIFTLINT_BIN="${QUALITY_SWIFTLINT_BIN:-$(command -v swiftlint || true)}"
    if [ -z "$SWIFTLINT_BIN" ] || [ ! -x "$SWIFTLINT_BIN" ]; then
        echo "ERROR: swiftlint binary not found (checked QUALITY_SWIFTLINT_BIN and PATH)" >&2
        exit 1
    fi
    LIZARD_BIN="$(resolve_py_tool lizard)"

    require_file ".swiftlint.yml"
    require_dir "ios/Contracts/Sources"
    require_dir "ios/Contracts/Tests"
    require_dir "ios/KlineTrainer/KlineTrainer"

    echo "Tools (Swift): swiftlint $("$SWIFTLINT_BIN" version) | lizard $("$LIZARD_BIN" --version)"

    SW_PROD=("$REPO_ROOT/ios/Contracts/Sources" "$REPO_ROOT/ios/KlineTrainer/KlineTrainer")
    SW_TESTS=("$REPO_ROOT/ios/Contracts/Tests")

    run_swiftlint_scope "production" "$JSON_DIR/swiftlint_production.json" "${SW_PROD[@]}"
    run_swiftlint_scope "tests" "$JSON_DIR/swiftlint_tests.json" "${SW_TESTS[@]}"

    run_lizard_scope "swift" "production" "$JSON_DIR/lizard_swift_production.txt" "${SW_PROD[@]}"
    run_lizard_scope "swift" "tests" "$JSON_DIR/lizard_swift_tests.txt" "${SW_TESTS[@]}"
fi

if [ "$RUN_SHELL" -eq 1 ]; then
    SHELLCHECK_BIN="${QUALITY_SHELLCHECK_BIN:-$(command -v shellcheck || true)}"
    if [ -z "$SHELLCHECK_BIN" ] || [ ! -x "$SHELLCHECK_BIN" ]; then
        echo "ERROR: shellcheck binary not found (checked QUALITY_SHELLCHECK_BIN and PATH)" >&2
        exit 1
    fi

    echo "Tools (Shell): $("$SHELLCHECK_BIN" --version | awk '/^version:/{print "shellcheck " $2}')"

    SH_OPS=()
    for d in scripts backend/sql .claude/hooks; do
        if [ -d "$REPO_ROOT/$d" ]; then
            while IFS= read -r f; do SH_OPS+=("$f"); done < <(find "$REPO_ROOT/$d" -name '*.sh' | sort)
        fi
    done
    if [ -d "$REPO_ROOT/.github/scripts" ]; then
        while IFS= read -r f; do
            case "$(basename "$f")" in
                *.test.sh) ;;
                *) SH_OPS+=("$f") ;;
            esac
        done < <(find "$REPO_ROOT/.github/scripts" -maxdepth 1 -name '*.sh' | sort)
    fi
    if [ "${#SH_OPS[@]}" -eq 0 ]; then
        echo "ERROR: no operational shell scripts found" >&2
        exit 1
    fi

    SH_TESTS=()
    if [ -d "$REPO_ROOT/tests" ]; then
        while IFS= read -r f; do SH_TESTS+=("$f"); done < <(find "$REPO_ROOT/tests" -name '*.sh' | sort)
    fi
    if [ -f "$REPO_ROOT/.github/scripts/catalyst-gate.test.sh" ]; then
        SH_TESTS+=("$REPO_ROOT/.github/scripts/catalyst-gate.test.sh")
    fi

    run_shellcheck_scope "operational" "$JSON_DIR/shellcheck_operational.json" "${SH_OPS[@]}"
    if [ "${#SH_TESTS[@]}" -gt 0 ]; then
        run_shellcheck_scope "tests" "$JSON_DIR/shellcheck_tests.json" "${SH_TESTS[@]}"
    else
        echo "[]" > "$JSON_DIR/shellcheck_tests.json"
    fi
fi

python3 - "$JSON_DIR" "$RUN_PYTHON" "$RUN_SWIFT" "$RUN_SHELL" <<'PY'
import json
import pathlib
import re
import sys

jdir = pathlib.Path(sys.argv[1])
run_py, run_sw, run_sh = sys.argv[2] == "1", sys.argv[3] == "1", sys.argv[4] == "1"

summary = {}

def parse_lizard_txt(path: pathlib.Path) -> dict:
    text = path.read_text(encoding="utf-8", errors="replace")
    warnings = 0
    in_warn = False
    for line in text.splitlines():
        if line.startswith("!!!! Warnings"):
            in_warn = True
            continue
        if in_warn and line.startswith("===="):
            if warnings > 0 or line.startswith("=========================================================================================="):
                in_warn = False
            continue
        if in_warn and re.match(r"^\s*\d+\s+\d+\s+\d+", line):
            warnings += 1
        elif in_warn and ": warning:" in line:
            warnings += 1
    m_dup = re.search(r"Total duplicate rate:\s*([0-9.]+%)", text)
    m_tot = re.search(
        r"Total nloc[^\n]*\n-+\n\s*(\d+)\s+[0-9.]+\s+[0-9.]+\s+[0-9.]+\s+[0-9.]+\s+(\d+)\s+(\d+)",
        text,
    )
    return {
        "nloc": int(m_tot.group(1)) if m_tot else None,
        "functions": int(m_tot.group(2)) if m_tot else None,
        "warning_count": int(m_tot.group(3)) if m_tot else warnings,
        "duplicate_rate": m_dup.group(1) if m_dup else None,
    }

if run_py:
    ruff_prod = json.loads((jdir / "ruff_production.json").read_text(encoding="utf-8"))
    ruff_tests = json.loads((jdir / "ruff_tests.json").read_text(encoding="utf-8"))
    ruff_scripts = json.loads((jdir / "ruff_scripts.json").read_text(encoding="utf-8"))
    vult_prod = [ln for ln in (jdir / "vulture_production.txt").read_text(encoding="utf-8").splitlines() if ln.strip()]
    vult_scripts = [ln for ln in (jdir / "vulture_scripts.txt").read_text(encoding="utf-8").splitlines() if ln.strip()]
    cpx_prod = json.loads((jdir / "complexipy_production.json").read_text(encoding="utf-8"))
    cpx_tests = json.loads((jdir / "complexipy_tests.json").read_text(encoding="utf-8"))
    cpx_scripts = json.loads((jdir / "complexipy_scripts.json").read_text(encoding="utf-8"))
    summary["python"] = {
        "ruff": {
            "production_findings": len(ruff_prod),
            "tests_findings": len(ruff_tests),
            "scripts_findings": len(ruff_scripts),
        },
        "vulture": {
            "production_findings": len(vult_prod),
            "scripts_findings": len(vult_scripts),
        },
        "lizard": {
            "production": parse_lizard_txt(jdir / "lizard_python_production.txt"),
            "tests": parse_lizard_txt(jdir / "lizard_python_tests.txt"),
            "scripts": parse_lizard_txt(jdir / "lizard_python_scripts.txt"),
        },
        "complexipy": {
            "production_gt15": sum(1 for x in cpx_prod if x.get("complexity", 0) > 15),
            "tests_gt15": sum(1 for x in cpx_tests if x.get("complexity", 0) > 15),
            "scripts_gt15": sum(1 for x in cpx_scripts if x.get("complexity", 0) > 15),
        },
    }

if run_sw:
    sw_prod = json.loads((jdir / "swiftlint_production.json").read_text(encoding="utf-8"))
    sw_tests = json.loads((jdir / "swiftlint_tests.json").read_text(encoding="utf-8"))
    summary["swift"] = {
        "swiftlint": {
            "production_findings": len(sw_prod),
            "tests_findings": len(sw_tests),
        },
        "lizard": {
            "production": parse_lizard_txt(jdir / "lizard_swift_production.txt"),
            "tests": parse_lizard_txt(jdir / "lizard_swift_tests.txt"),
        },
    }

if run_sh:
    sh_ops = json.loads((jdir / "shellcheck_operational.json").read_text(encoding="utf-8"))
    sh_tests = json.loads((jdir / "shellcheck_tests.json").read_text(encoding="utf-8"))
    summary["shell"] = {
        "shellcheck": {
            "operational_findings": len(sh_ops),
            "tests_findings": len(sh_tests),
        }
    }

(jdir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
print("")
print("=== Observation Summary (exit 0; non-blocking) ===")
print(json.dumps(summary, indent=2))
PY
