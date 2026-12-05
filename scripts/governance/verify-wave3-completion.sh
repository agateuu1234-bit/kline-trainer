#!/usr/bin/env bash
# verify-wave3-completion.sh — Wave 3 13c 收尾 doc grep gate（fail-closed）
# 健壮性（codex:adversarial-review R2 High/Med）：状态谓词**只解析 WAVE3-STATUS 注释块**，块内
#   anchored 全行精确匹配 + 拒重复 key——杜绝散文重复掩盖被改的块值（旧版搜整文档 = fail-open）。
# 谓词 1：residual A/B/C/D 标 CLOSED（块内全行；D=CLOSED residual-D 2026-06-16：本 PR 接真 verifier，runner↔真 verifier 经正/反向 E2E 覆盖）
# 谓词 2：ship 门 PR11-R1 标 OPEN、W1-R2 标 CLOSED 2026-12-05（块内全行）；W3-11-R1 已 CLOSED #117（bounce live 接线）；13a-R2 已 RESOLVED（不再标 OPEN）
# 结构守卫（R3-Med）：WAVE3-STATUS 须恰 1 开标记 + 其后有闭合 -->（拒未闭合注释吞后文）
# 谓词 3：高层状态 store-ready=NO + formal-closure=PENDING + feature-completeness=COMPLETE
#         + runtime-matrix=PARTIAL + freeze-tag=NOT-TAGGED（块内全行；feature-complete 合法 claim，但无误 claim 上架/已关闭）
# 谓词 3b：矩阵 runbook 含 §C fixture 启动机制
# 谓词 3c：矩阵 runbook 列 §三.3 三连合取其余硬门（Wave 2 减速/帧预算 + Wave 2 手势 + Instruments 帧预算）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DOC="$ROOT/docs/governance/2026-06-14-wave3-completion.md"
MATRIX="$ROOT/docs/acceptance/2026-06-14-wave3-runtime-matrix.md"

fail() { echo "[verify-wave3-completion] FAIL: $1" >&2; exit 1; }

[ -f "$DOC" ] || fail "completion doc 缺失：$DOC"
[ -f "$MATRIX" ] || fail "运行时矩阵 runbook 缺失：$MATRIX"

# WAVE3-STATUS 块须恰 1 个开标记 + 其后有闭合 `-->`（codex R3-Med：未闭合注释会把后文吞进 comment，
# 旧 awk 跑到 EOF 仍非空 → 假 PASS）。先验证结构良好再提取。
OPEN_N=$(grep -Fc "<!-- WAVE3-STATUS" "$DOC" || true)
[ "$OPEN_N" = "1" ] || fail "WAVE3-STATUS 开标记须恰 1 个（实测 ${OPEN_N}）"
awk '/<!-- WAVE3-STATUS/{o=1; next} o&&/^-->/{print "OK"; exit}' "$DOC" | grep -Fxq "OK" \
  || fail "WAVE3-STATUS 块未闭合（开标记后无 -->，markdown 会把后文吞进注释，fail-closed）"

# 仅提取 WAVE3-STATUS 注释块内容（`<!-- WAVE3-STATUS` 行之后、首个 `-->` 行之前）。
BLOCK=$(awk '/<!-- WAVE3-STATUS/{f=1; next} /^-->/{if(f) exit} f' "$DOC")
[ -n "$BLOCK" ] || fail "WAVE3-STATUS 机器块缺失或为空（fail-closed）"

# 块内 require：key 恰出现 1 次（拒重复）+ 该行值与期望完全相等（anchored 全行）。
require_kv() {
  local key="$1" expected="$2" n
  n=$(printf '%s\n' "$BLOCK" | grep -Ec "^${key}: " || true)
  [ "$n" = "1" ] || fail "WAVE3-STATUS 块中 key『${key}』出现 ${n} 次（须恰 1 次，拒重复/缺失）"
  printf '%s\n' "$BLOCK" | grep -Fxq "${key}: ${expected}" \
    || fail "WAVE3-STATUS 块『${key}』值非期望『${expected}』"
}

# 谓词 1：residual A/B/C = CLOSED；D = CLOSED（residual-D 2026-06-16：§D smoke 接真 DefaultTrainingSetDataVerifier，runner↔真 verifier 经正/反向 E2E 覆盖）
require_kv "residual-A-cache-touch-on-use" "CLOSED 13a #108"
require_kv "residual-B-unified-toast-layer" "CLOSED 13a #108"
require_kv "residual-C-fixture-provisioning" "CLOSED 13b #109"
require_kv "residual-D-e2e-smoke" "CLOSED residual-D 2026-06-16"

# 谓词 2：ship 门 PR11-R1 = OPEN；W1-R2 = CLOSED 2026-12-05；W3-11-R1 = CLOSED #117（bounce live 接线）；13a-R2 = RESOLVED
require_kv "residual-W3-11-R1-bounce-live-wiring" "CLOSED W3-11-R1 #117"
require_kv "known-defect-13a-R2-cross-lease-cache-deletion" "CLOSED 13a-R2 2026-06-15"
require_kv "ship-gate-PR11-R1-prod-backend-url" "OPEN"
require_kv "ship-gate-W1-R2-sample-data" "CLOSED 2026-12-05"

# 谓词 3：高层状态（feature-complete 合法；无 store-ready / 正式关闭 误 claim）
require_kv "store-ready" "NO"
require_kv "formal-closure" "PENDING-runtime-matrix-device-record"
require_kv "feature-completeness" "COMPLETE"
require_kv "runtime-matrix" "PARTIAL"
require_kv "freeze-tag" "NOT-TAGGED"

# 谓词 3b：矩阵 runbook 须含 §C fixture 启动机制
grep -Fq "KLINE_SEED_FIXTURE=1" "$MATRIX" || fail "矩阵 runbook 缺 §C fixture 启动机制 KLINE_SEED_FIXTURE=1"

# 谓词 3c：矩阵 runbook 须列 §三.3 三连合取其余硬门指针（防关闭路径塌缩，per review M1 + R2-Med）
grep -Fq "2026-06-14-wave3-pr12-frame-budget.md" "$MATRIX" || fail "矩阵缺 Instruments 帧预算 runbook 指针（§三.3 合取项 ③）"
grep -Fq "2026-06-07-c8b-runtime-acceptance.md" "$MATRIX" || fail "矩阵缺 Wave 2 减速/帧预算 runbook 指针（§三.3 合取项 ②a）"
grep -Fq "2026-06-07-u2-gesture-runtime-acceptance.md" "$MATRIX" || fail "矩阵缺 Wave 2 手势 runbook 指针（§三.3 合取项 ②b）"

# 谓词 3d：矩阵 runbook 须列 顺位 2 竖屏/窗口 runbook（codex R7-High：该 runbook 自声明 Wave 3 矩阵项 + 顺位 13 blocker，不可漏）
grep -Fq "2026-06-10-wave3-orientation-runtime-acceptance.md" "$MATRIX" || fail "矩阵缺 顺位 2 竖屏/iPad 窗口 runbook 指针（Wave 3 矩阵项 + 顺位 13 blocker，R7-High）"

echo "[verify-wave3-completion] PASS：A/B/C/D CLOSED + W3-11-R1 CLOSED #117 + W1-R2 CLOSED 2026-12-05 + PR11-R1 OPEN + 13a-R2 RESOLVED + WAVE3-STATUS 块诚实（feature-completeness=COMPLETE / store-ready=NO / closure·matrix·freeze pending）+ 矩阵 fixture 机制 + §三.3 三连合取（c8b/u2-gesture/帧预算）+ 顺位 2 orientation 指针就位"
