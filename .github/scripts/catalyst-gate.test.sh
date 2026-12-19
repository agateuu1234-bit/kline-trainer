#!/usr/bin/env bash
# 闸门脚本的单元测试。fixture 是真实抓取的 xcodebuild 日志裁剪件，或为隔离单条判据而手工构造的最小样本。
# 本仓的教训：一个没人测过的闸门，可以报绿半年而什么都不验证。所以闸门本身必须有测试。
#
# 教训 2（本文件曾踩过）：只断言退出码不够——一个 fixture 可能因为"错的"判据而拦截，
# 却看起来像是覆盖了它名义上要测的那条判据（比如 hollow-old-scheme.log 实际是被 G2 拦下的，
# 从未真正让 G6 开口）。所以每条负向用例都必须同时核对**判据专属的失败信息**，
# 而不能只看退出码是不是 1。

DIR="$(cd "$(dirname "$0")" && pwd)"
GATE="$DIR/catalyst-gate.sh"
FIX="$DIR/fixtures"

# 本脚本在 .github/scripts/ 下建一批临时夹具，命名统一带**自己的进程号** `-$$`。
# 正常跑完每处都会显式删掉；**被打断时会泄漏**，于是仓库里多出看不懂的隐藏文件。
#
# ⚠️ 归属只认 `-$$`（2026-10-14 codex 评审 medium）：此前是由**调用方**
#    （catalyst-gate-judgment-check.sh）按「本次运行期间新出现的隐藏条目」推断归属再 rm -rf
#    —— 那不是归属判据：并发跑的另一个测试台、或编辑器在这几分钟里新建的隐藏文件，
#    都会被误删。改成**谁造的谁清**，用进程号精确限定，调用方不再猜。
#    ⛔ 不要把这个 glob 放宽成 `.*`（那就退回成按「以点开头」猜归属了）。
cleanup_own_artifacts() {
    local p
    for p in "$DIR"/.*-$$ "$DIR"/.*-$$.py "$DIR"/.*-$$.txt; do
        [ -e "$p" ] || continue
        rm -rf "$p"
    done
}
trap cleanup_own_artifacts EXIT
trap 'cleanup_own_artifacts; exit 130' INT TERM HUP
PASSED=0; FAILED=0

expect() {  # expect <期望退出码> <fixture> <期望输出中必须出现的专属子串（通过用例传 ""）> <说明>
    local want="$1" fixture="$2" match="$3" desc="$4"
    local out
    out=$(bash "$GATE" "$FIX/$fixture" 2>&1)
    local got=$?
    if [ "$got" -ne "$want" ]; then
        echo "  FAIL — $desc (期望 exit=${want}，实得 exit=$got)"
        FAILED=$((FAILED + 1))
        return
    fi
    if [ -n "$match" ] && ! grep -qF -- "$match" <<<"$out"; then
        echo "  FAIL — $desc (退出码对，但输出里没有判据专属信息 \"$match\"——可能是别的判据碰巧也拦下了它)"
        FAILED=$((FAILED + 1))
        return
    fi
    echo "  ok   — $desc (exit=$got)"
    PASSED=$((PASSED + 1))
}

# F1（codex R6 finding，2026-07-15）：生产闸门已经不再对当前源码活推导 UIKit-gated
# 期望清单——改成读取签入仓库的基线文件 catalyst-uikit-baseline.txt（见 catalyst-gate.sh
# 里 UIKIT_EXPECTED_TESTS_SCRIPT 默认值改成 catalyst-uikit-baseline-reader.py）。这是为了
# 堵住循环论证：此前"期望清单"直接源于"被检查的同一份源码"，一个删掉 UIKit 测试的 PR
# 会让期望清单跟着缩水，闸门不再要求那些 passed 行，必需门照样绿。
#
# 但基线一旦签入仓库，就必须有人守着它别跟源码脱节——否则基线本身也会变成一份
# 手工维护、迟早腐烂的哨兵列表。本检测就是这道守护：在 xcodebuild 真跑之前，对当前
# checkout 的源码调用 uikit-expected-tests.py 做活推导，逐行跟基线文件精确比对
# （不是本文件之前那种 ">= 20" 的宽松下限——下限挡不住"删了几个但还没跌破 20"的情形，
# 而 20 这个数字本身也只是曾经的真实值打了折扣，跟着源码增删就会失去意义）。
# 不一致（新增/删除/改名任意一个）→ 自测本身 FAIL，报错提示如何重新生成基线并同步进
# 本次 PR（同步动作必须留在 diff 里被评审看见，不能悄悄发生）。
echo "UIKit-gated 期望测试清单基线一致性检测（F1）："
UIKIT_BASELINE_FILE="$DIR/catalyst-uikit-baseline.txt"
UIKIT_LIVE_DERIVED=$(python3 "$DIR/uikit-expected-tests.py" 2>&1)
UIKIT_LIVE_RC=$?
if [ "$UIKIT_LIVE_RC" -ne 0 ]; then
    echo "  FAIL — uikit-expected-tests.py 对当前源码非零退出（exit=${UIKIT_LIVE_RC}）：${UIKIT_LIVE_DERIVED}"
    FAILED=$((FAILED + 1))
elif [ ! -f "$UIKIT_BASELINE_FILE" ]; then
    echo "  FAIL — 基线文件不存在: $UIKIT_BASELINE_FILE"
    FAILED=$((FAILED + 1))
elif [ "$UIKIT_LIVE_DERIVED" != "$(cat "$UIKIT_BASELINE_FILE")" ]; then
    echo "  FAIL — 当前源码推导出的 UIKit-gated 测试清单与基线 catalyst-uikit-baseline.txt 不一致"
    echo "         若这是有意为之（新增/删除/改名了 UIKit-gated 测试），请重新生成基线并提交："
    echo "           python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt"
    diff <(printf '%s\n' "$UIKIT_LIVE_DERIVED") "$UIKIT_BASELINE_FILE" | head -20
    FAILED=$((FAILED + 1))
else
    UIKIT_LIVE_COUNT=$(printf '%s\n' "$UIKIT_LIVE_DERIVED" | grep -c '.')
    echo "  ok   — 当前源码推导出的 ${UIKIT_LIVE_COUNT} 个测试名与基线 catalyst-uikit-baseline.txt 完全一致"
    PASSED=$((PASSED + 1))
fi

# F5（codex R9 finding，2026-07-15）：基线文件内部不能有重复名——同名会让 G8 的一份
# 'passed' 结果顶替多个断言（见 catalyst-gate.sh 里 UIKIT_DUP_NAMES 检测）。这里只是
# 静态核对签入仓库的基线文件本身干不干净；catalyst-gate.sh 运行时会对任何来源的期望
# 清单（含基线文件）做同样检测，自动化回归见下方 fail-closed 区块。
UIKIT_BASELINE_DUPS="$(sort "$UIKIT_BASELINE_FILE" | uniq -d)"
if [ -n "$UIKIT_BASELINE_DUPS" ]; then
    echo "  FAIL — 基线文件 catalyst-uikit-baseline.txt 内部有重复名：$UIKIT_BASELINE_DUPS"
    FAILED=$((FAILED + 1))
else
    echo "  ok   — 基线文件内部无重复名"
    PASSED=$((PASSED + 1))
fi
echo

# F1 漂移双向检测自动化回归（codex R6 finding「关键不变量」，2026-07-15）：上面那条断言
# 只在真仓库里跑一次，本身没有测过"它真的会在基线漂移时报错"。用一棵隔离的临时源码树
# （不碰真仓库/真源码）证明：① 删掉一个 UIKit-gated @Test 而不同步改基线 → 检测到不一致
# 且点名少了哪一行；② 反向，新增一个 UIKit-gated @Test 而不同步改基线 → 同样检测到不
# 一致且点名多了哪一行。两个方向都必须被抓到，不能只测单向。
echo "F1 漂移双向检测（基线不同步必须被抓到，隔离 fixture 树）："
DRIFT_ROOT="$FIX/../.uikit-baseline-drift-fixture-$$"
rm -rf "$DRIFT_ROOT" 2>/dev/null || true
mkdir -p "$DRIFT_ROOT/.github/scripts" "$DRIFT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests"
cp "$DIR/uikit-expected-tests.py" "$DRIFT_ROOT/.github/scripts/uikit-expected-tests.py"
cat > "$DRIFT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/DriftFixtureTests.swift" <<'SWIFTEOF'
#if canImport(UIKit)
import Testing

struct DriftFixtureTests {
    @Test("drift fixture test A") func a() {}
    @Test("drift fixture test B") func b() {}
}
#endif
SWIFTEOF
DRIFT_BASELINE="$DRIFT_ROOT/baseline.txt"
python3 "$DRIFT_ROOT/.github/scripts/uikit-expected-tests.py" > "$DRIFT_BASELINE"
# 先确认基线刚生成时（同步状态）确实判一致——否则下面两个"不一致"用例的对照组都不成立。
DRIFT_LIVE=$(python3 "$DRIFT_ROOT/.github/scripts/uikit-expected-tests.py" 2>&1)
if [ "$DRIFT_LIVE" = "$(cat "$DRIFT_BASELINE")" ]; then
    echo "  ok   — 对照组：基线刚生成、源码未改动 → 判一致"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 对照组：基线刚生成就判不一致，比对逻辑本身有问题"
    FAILED=$((FAILED + 1))
fi

# ① 删掉一个测试，不改基线 → 必须判不一致，且 diff 点名被删的那一行。
sed -i.bak '/drift fixture test B/d' "$DRIFT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/DriftFixtureTests.swift"
DRIFT_LIVE_AFTER_DELETE=$(python3 "$DRIFT_ROOT/.github/scripts/uikit-expected-tests.py" 2>&1)
if [ "$DRIFT_LIVE_AFTER_DELETE" != "$(cat "$DRIFT_BASELINE")" ] \
    && ! printf '%s\n' "$DRIFT_LIVE_AFTER_DELETE" | grep -qF "drift fixture test B"; then
    echo "  ok   — 删测试不改基线 → 判不一致（少了 'drift fixture test B'，基线仍列着它）"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 删测试不改基线本该判不一致，实得 live=[$DRIFT_LIVE_AFTER_DELETE]"
    FAILED=$((FAILED + 1))
fi
mv "$DRIFT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/DriftFixtureTests.swift.bak" \
   "$DRIFT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/DriftFixtureTests.swift"

# ② 反向：新增一个测试，不改基线 → 必须判不一致，且新增的测试出现在活推导里、不在基线里。
cat >> "$DRIFT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/DriftFixtureTests.swift" <<'SWIFTEOF2'

#if canImport(UIKit)
struct DriftFixtureExtraTests {
    @Test("drift fixture test C (new, not in baseline)") func c() {}
}
#endif
SWIFTEOF2
DRIFT_LIVE_AFTER_ADD=$(python3 "$DRIFT_ROOT/.github/scripts/uikit-expected-tests.py" 2>&1)
if [ "$DRIFT_LIVE_AFTER_ADD" != "$(cat "$DRIFT_BASELINE")" ] \
    && printf '%s\n' "$DRIFT_LIVE_AFTER_ADD" | grep -qF "drift fixture test C (new, not in baseline)"; then
    echo "  ok   — 加测试不改基线 → 判不一致（活推导多出 'drift fixture test C'，基线里没有）"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 加测试不改基线本该判不一致，实得 live=[$DRIFT_LIVE_AFTER_ADD]"
    FAILED=$((FAILED + 1))
fi
rm -rf "$DRIFT_ROOT" 2>/dev/null || true
echo

# F2（codex R6 finding，2026-07-15）：uikit-expected-tests.py 的块识别/depth 计数正则此前
# 都是列首锚定（^#if/^#endif），缩进写法的 `#if canImport(UIKit)`（Swift 合法写法，本仓
# DecelerationAnimatorTests.swift 已有缩进的 `#if !canImport(UIKit)` 先例）整个块都不会
# 被发现——块内的 @Test 既不进期望清单，也不会被未归属检测兜住（块没被识别，扫描根本
# 没进去）。用隔离 fixture 树验证修复：缩进的 UIKit-gated 块里的测试必须出现在推导清单里。
echo "F2：缩进的 #if canImport(UIKit) 块必须被发现（隔离 fixture 树）："
INDENT_ROOT="$FIX/../.uikit-indented-block-fixture-$$"
rm -rf "$INDENT_ROOT" 2>/dev/null || true
mkdir -p "$INDENT_ROOT/.github/scripts" "$INDENT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests"
cp "$DIR/uikit-expected-tests.py" "$INDENT_ROOT/.github/scripts/uikit-expected-tests.py"
cat > "$INDENT_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/IndentedBlockFixtureTests.swift" <<'SWIFTEOF3'
enum Wrapper {
    #if canImport(UIKit)
    struct IndentedBlockFixtureTests {
        @Test("indented UIKit block test (F2 regression)") func indented() {}
    }
    #endif
}
SWIFTEOF3
out=$(python3 "$INDENT_ROOT/.github/scripts/uikit-expected-tests.py" 2>&1)
got=$?
if [ "$got" -eq 0 ] && grep -qF "indented UIKit block test (F2 regression)" <<<"$out"; then
    echo "  ok   — 缩进的 #if canImport(UIKit) 块被发现，块内测试出现在推导清单里 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 缩进块本该被发现且测试出现在清单里，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -rf "$INDENT_ROOT" 2>/dev/null || true

# R7（codex R7 finding，2026-07-15）：块识别此前要求整行精确等于 `#if canImport(UIKit)`
# （允许前导/尾随空白），复合条件（`&& targetEnvironment(macCatalyst)`，任意顺序）与尾注释
# （`#if canImport(UIKit) // 注释`）都不精确匹配，整个块连同块内 @Test 都不进期望清单、
# 也不被未归属检测兜住。同一份 fixture 还核对反向陷阱：不能简单放宽成「行内含
# canImport(UIKit)」，否则 `#if !canImport(UIKit)`（本仓 DecelerationAnimatorTests.swift:205
# 的真实写法，非 UIKit 环境专属块）会被误纳入。用隔离 fixture 树一次验证「复合条件+尾注释
# 都被纳入」和「反向门被排除」两件事：正向的 3 个测试必须齐全出现，反向门里的测试必须
# 不出现，且推导总数精确等于 3（不多不少，防止反向门被误纳后靠其它判据碰巧掩盖）。
echo
echo "R7：复合条件 / 尾注释块被纳入 + 反向门 !canImport(UIKit) 被排除（隔离 fixture 树）："
R7_ROOT="$FIX/../.uikit-r7-polarity-fixture-$$"
rm -rf "$R7_ROOT" 2>/dev/null || true
mkdir -p "$R7_ROOT/.github/scripts" "$R7_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests"
cp "$DIR/uikit-expected-tests.py" "$R7_ROOT/.github/scripts/uikit-expected-tests.py"
cat > "$R7_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/R7PolarityFixtureTests.swift" <<'SWIFTEOF4'
#if canImport(UIKit) && targetEnvironment(macCatalyst)
struct R7CompoundUIKitFirstTests {
    @Test("R7 compound AND UIKit-first") func compoundFirst() {}
}
#endif

#if targetEnvironment(macCatalyst) && canImport(UIKit)
struct R7CompoundUIKitLastTests {
    @Test("R7 compound AND UIKit-last") func compoundLast() {}
}
#endif

#if canImport(UIKit) // trailing comment probe
struct R7TrailingCommentTests {
    @Test("R7 trailing comment") func trailingComment() {}
}
#endif

#if !canImport(UIKit)
struct R7NegativeGateTests {
    @Test("R7 negative gate must not appear") func negativeGate() {}
}
#endif
SWIFTEOF4
out=$(python3 "$R7_ROOT/.github/scripts/uikit-expected-tests.py" 2>&1)
got=$?
out_count=$(printf '%s\n' "$out" | grep -c '.')
if [ "$got" -eq 0 ] && [ "$out_count" -eq 3 ] \
    && grep -qF "R7 compound AND UIKit-first" <<<"$out" \
    && grep -qF "R7 compound AND UIKit-last" <<<"$out" \
    && grep -qF "R7 trailing comment" <<<"$out" \
    && ! grep -qF "R7 negative gate must not appear" <<<"$out"; then
    echo "  ok   — 复合条件（两种顺序）+ 尾注释块的 3 个测试全部纳入，反向门 !canImport(UIKit) 里的测试被排除，总数精确=3 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — R7 极性判定回归，实得 exit=$got, count=$out_count, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -rf "$R7_ROOT" 2>/dev/null || true

# F2（codex R5 finding，2026-07-14）：以下 fixture 用例测的是「G8 判据逻辑本身对不对」，
# 不是「当前源码长什么样」。若让它们像生产环境一样从当前源码实时推导期望清单，任何 PR
# 只要新增/改名一个 UIKit-gated @Test，推导清单就会比 fixture 静态日志里的多一条，本文件
# 就会在 xcodebuild 真跑之前先崩——复现见下方 "F2 验收" 注。改用一份跟 fixture 日志配套、
# 冻结在提交历史里的期望清单（fixtures/uikit-expected-tests.frozen.txt），通过
# catalyst-gate.sh 已有的 UIKIT_EXPECTED_TESTS_SCRIPT 注入点喂给下面所有 `expect` 调用。
# 真实 xcodebuild 日志（workflow 里的真跑）不设这个环境变量，仍走 catalyst-gate.sh 的
# 默认值——对当前源码做实时推导，源码推导的保护完全没丢（见本文件末尾的独立验证）。
export UIKIT_EXPECTED_TESTS_SCRIPT="$FIX/uikit-expected-tests-frozen.py"

# 结构化结果同理解耦（2026-10-07）：G8 改读 xcresult 结构化结果后，闸门每次都要取数，
# 而 fixture 只有日志、没有二进制 .xcresult 包（它不能签进 git）。
# ⇒ 经 CATALYST_RESULT_TESTS_SCRIPT 把取数换成桩：按 <name>.log → <name>.tests.json 配对，
#   找不到就回退共享的 all-passed.tests.json。配对规则与陷阱见桩脚本头注释。
# 真实 xcodebuild 日志（workflow 里的真跑）不设这个环境变量，仍走 catalyst-result-tests.sh
# 的默认值去读真包——取数路径的保护完全没丢。
export CATALYST_RESULT_TESTS_SCRIPT="$FIX/result-tests-stub.sh"

# total 基线同理解耦（2026-07-18）：下面的 fixture 用例测的是「G7 total 判据逻辑」，
# 不是「main 当前真实总数」。若让它们读活 catalyst-total-baseline.txt，任何大幅增减
# 测试的 PR（如 #146 加 50 个）把活基线一挪，这些围绕 1407 构造的 fixture 就整片掉出
# delta 窗口、自测在真跑之前先崩（复现：main 6068522 F1 变红事故）。改用一份跟 fixture
# 日志配套、冻结在提交历史里的 total 基线（fixtures/total-baseline-frozen.txt=1407），
# 通过 catalyst-gate.sh 已有的 CATALYST_TOTAL_BASELINE_FILE 注入点喂给下面所有 expect。
# 真实 xcodebuild 日志（workflow 真跑）不设这个环境变量，仍走默认的活 catalyst-total-
# baseline.txt——活基线的保护完全没丢（见下方「活基线覆盖」用例）。
export CATALYST_TOTAL_BASELINE_FILE="$FIX/total-baseline-frozen.txt"

echo "catalyst-gate.sh 判据测试（fixture 用例，期望清单已冻结，不随当前源码漂移）："
expect 0 pass-new-scheme.log            "GATE PASS" \
    "新 scheme 的真实成功日志（本地 Xcode 格式）→ 通过（且不被 CoreData 运行期噪声误伤）"

# G7 环境保真度回归（2026-07-13，PR #145 真 CI 首跑现场）：本地 Xcode 与 CI 的 macos-15
# 输出的 swift-testing 汇总行格式不一样——本地是 'Test run with N tests in M suites passed'，
# CI 是 'Test run with N tests passed'（没有 "in M suites"）。fixture 集合必须同时覆盖两种格式，
# 否则闸门只在本地测过、从未见过真 CI 的输出长什么样，会在 CI 上误判 FAIL（测试其实全过了）。
# pass-ci-format.log 是从真实 CI 日志裁剪的（未手打），专门锁住这个格式分支。
expect 0 pass-ci-format.log             "GATE PASS" \
    "真 CI（macos-15）格式的成功日志，无 'in M suites' 分段 → 通过，且用例数取到 1407 而非 0"

# F1 补充断言（2026-07-14）：只看 "GATE PASS" 不够——G7 的下限判据可能悄悄拿错数字
# 却依然报 PASS（比如误取了 "in M suites" 里的 M）。必须核实闸门自己回显的执行用例数
# 确实是这份 CI fixture 的真实值 1407，而不是随便一个 >= MIN_TESTS 的数字。
expect 0 pass-ci-format.log             "1407" \
    "F1 补充：CI fixture 解析出的用例数确实是 1407（不只是退出码/GATE PASS 字样对）"

# hollow-old-scheme.log 是真实抓取的旧 scheme 空壳日志（历史回归现场），故意保留、不删。
# 它同时踩中 G2（无 TEST SUCCEEDED）和 G6（无 KlineTrainerContractsTests）——过度判定，
# 因为脚本按顺序执行、G2 先触发，所以这条 fixture 实际只验证了 G2，从未真正让 G6 开口。
# 下面紧跟的 missing-test-succeeded.log 才是把 G2 单独隔离出来的判据专属用例；
# G6 的隔离用例见 missing-test-target-marker.log。
expect 1 hollow-old-scheme.log          "缺少 '** TEST SUCCEEDED **' 标记" \
    "旧 scheme 的空壳日志（真实抓取，TEST BUILD SUCCEEDED 但零测试；过度判定见上注）→ 必须拦截【回归】"

expect 1 missing-test-succeeded.log     "缺少 '** TEST SUCCEEDED **' 标记" \
    "G2 隔离：仅缺 TEST SUCCEEDED 标记，其余判据全过 → 必须且只能由 G2 拦截"

expect 1 compile-error.log              "检测到编译器错误" \
    "含编译器 error: → 拦截（G3）"

expect 1 sources-warning.log            "生产代码 Sources/ 出现编译警告" \
    "生产代码 Sources/ 出现警告 → 拦截（G4）"

expect 1 missing-test-target-marker.log "测试 target 根本没被编译" \
    "G6 隔离：测试 target 标记（模拟改名）整体缺失，其余判据全过 → 必须且只能由 G6 拦截"

# F2 回归（2026-07-14，codex 对抗评审实测确认可利用）：旧 G8 只 grep 金丝雀文件名
# DrawDrawingsDispatchTests.swift，但该文件的测试体裹在 #if canImport(UIKit) 里——
# 非 Catalyst destination（如 platform=macOS）下文件依然会被编译（文件名照样进日志），
# 只是宏剔除了测试体，UIKit 套件实际执行 0 次。no-catalyst-no-uikit.log 是从真实抓取的
# host-macos.log（非 Catalyst 完整成功日志）裁剪的：TEST SUCCEEDED、金丝雀文件名、
# 1380 个用例全过——除了 macabi 和 UIKit 套件收尾行之外，其余判据全部满足。
# 旧 G8（裸文件名 grep）会判它 GATE PASS；新 G8（macabi + UIKit 套件收尾）必须拦截。
expect 1 no-catalyst-no-uikit.log       "macabi" \
    "F2 回归：真实非 Catalyst 完整成功日志（金丝雀文件名/TEST SUCCEEDED/1380 用例全过，唯独没编译成 Catalyst）→ 必须且只能由 G8·macabi 拦截"

expect 1 missing-macabi-marker.log      "macabi" \
    "G8 隔离 A：macabi 证据缺失，UIKit 套件收尾行仍在，其余判据全过 → 必须且只能由 G8·macabi 分支拦截"

# codex R4 finding 回归（2026-07-14）：UIKIT_SUITES/UIKIT_TESTS 硬编码哨兵列表只钉「套件/
# 单个测试跑完了」，从不逐个检查套件里的每个测试——DrawDrawingsDispatchTests 7 个测试只钉了
# 1 个，另外 6 个被删/跳过闸门无感；同样的缺陷在其余 6 个套件里也成立。根治后 catalyst-gate.sh
# 改成运行时从源码推导「全部 28 个 UIKit-gated 测试」，逐个断言 "Test ... passed"。
# missing-one-uikit-test.log 是从真实 CI 日志（pass-ci-format.log 的裁剪基底，逐行摘自
# ci-catalyst-real.log）删掉唯独一个**非哨兵**测试 —— DrawDrawingsDispatchTests 的第 2 个
# 测试「§5.3 #15 registered tool render called once with passed-through drawing」的
# started/passed 两行（模拟它被删/跳过），其余 27 个测试、macabi、全部其它判据均满足——
# 专门证明新的逐测试判据是承重的：删掉任何一个（哪怕不是旧哨兵列表里的那个）GATE 都必须 FAIL。
expect 1 missing-one-uikit-test.log     "UIKit-gated 测试未执行：§5.3 #15 registered tool render called once with passed-through drawing" \
    "G8 隔离 C（codex R4 回归）：源码推导出的 28 个测试之一（非旧硬编码哨兵）单独缺失，其余 27 个+macabi+全部判据全过 → 必须且只能由 G8·逐测试判据拦截，并点名具体测试"

# F4（codex R9 finding，2026-07-15，实测可利用）：旧 G8 逐测试判据是裸子串
# grep -qF 'Test "<名>" passed'，不锚定行首、不要求 ✔ 前缀——只要日志任何位置出现这串
# 字符就算数。stdout-spoof.log 从 pass-ci-format.log（真实 CI 日志裁剪件）裁出：删掉
# "§5.3 #14 drawDrawings with empty list calls no render" 的真实 ✔ 结果行，改在别处插入
# 一条**没有 ✔ 前缀的普通缩进 stdout**（`  some test stdout: Test "<名>" passed`，模拟
# 另一个测试自己打印的调试信息碰巧含有这串文字）。旧判据会被这条伪造 stdout 骗过，
# GATE PASS；新判据要求真实结果行专属的 ✔ 前缀 + ' passed after ' 收尾，必须拦截并
# 点名这一个测试（其余 27 个 UIKit 测试 + macabi + 全部其它判据均满足）。
expect 1 stdout-spoof.log               "UIKit-gated 测试未执行：§5.3 #14 drawDrawings with empty list calls no render" \
    "F4（codex R9 回归）：真实 ✔ 结果行被删、改插一条没有 ✔ 前缀的伪造 stdout（裸文字命中旧判据）→ 必须且只能由 G8·逐测试判据拦截，并点名具体测试"

expect 1 zero-tests.log                 "门是空的" \
    "swift-testing 执行 0 个用例 → 拦截（G7·零计数分支）（match 用 G7·零计数分支专属尾句，'执行了 0 个用例' 会被 MIN_TESTS 分支的消息文字包含，不够专属）"

expect 1 missing-summary-line.log       "找不到 swift-testing 汇总行" \
    "swift-testing 汇总行整体缺失（非 0 个用例，而是行都没有）→ 拦截（G7·缺失分支）"

# F4（codex R9 finding，2026-07-15）：G7 跟 G8 同一类漏洞——旧正则裸匹配
# 'Test run with N tests ... passed'，不要求 ✔ 前缀。summary-stdout-spoof.log 从
# pass-ci-format.log 裁出：删掉真实的 ✔ 汇总行，改插一条**没有 ✔ 前缀**的伪造 stdout
# （`Test run with 1400 tests passed after 0.010 seconds.`，1400 落在真实基线 1407 的
# delta 窗口 [1377,1437] 内——旧正则会把它当真汇总行接受并 GATE PASS，是有意选的最坏
# 情形）。新判据要求汇总行带 ✔ 前缀，日志里真实汇总行整体缺失，必须拦截在"找不到汇总
# 行"这一支（跟 missing-summary-line.log 命中同一条 fail 分支，但这里额外验证了伪造
# stdout 骗不过 G7，而不只是"完全没有这段文字"）。
expect 1 summary-stdout-spoof.log       "找不到 swift-testing 汇总行" \
    "F4（codex R9 回归）：真实 ✔ 汇总行被删、改插一条没有 ✔ 前缀且用例数落在 delta 窗口内的伪造 stdout → 必须仍由 G7·缺失分支拦截，不能被伪造数字骗过"

# F1（medium，2026-07-14）：G7 原本只在用例数 == 0 时才拦，-only-testing 被收窄到
# 只剩个位数用例也能过。too-few-tests.log 是 pass-new-scheme.log 基线上把汇总行
# 用例数改成 500（远低于当前基线-delta 下限，非 0）构造的隔离用例，其余判据（含
# macabi/UIKit 套件）全过，专门验证新增的下限判据（下限公式见 F3 说明）。
expect 1 too-few-tests.log              "低于下限" \
    "G7 隔离：用例数 500（非 0，远低于基线-delta 下限），其余判据全过 → 必须且只能由 G7·下限分支拦截"

# F3（codex R6 finding，2026-07-15）：MIN_TESTS 原本是写死的绝对下限 1200，跟真实值 1407
# 之间留了约 200 条余量——一次悄悄砍掉 200 个非 UIKit 测试的 `-only-testing`/scheme 回归，
# 只要 UIKit 那批还在，旧 G7 依然放行。根治后改成"相对签入仓库的总用例数基线
# （catalyst-total-baseline.txt=1407）算窄 delta（30）"：下限 = 1407 - 30 = 1377。
# 下面三条用 pass-new-scheme.log 为基底、只改汇总行用例数构造：
#   1300（< 1377，掉出 delta）→ 必须 FAIL；1390（>= 1377，delta 内的正常波动）→ 必须 PASS；
#   1407（原始值，见 pass-new-scheme.log 自身/pass-ci-format.log 上面的 F1 补充断言）→ PASS。
expect 1 total-baseline-below-delta.log "低于下限" \
    "F3 隔离：用例数 1300（基线 1407 - delta 30 = 下限 1377，1300 掉出 delta）→ 必须由 G7·基线 delta 分支拦截"

expect 0 total-baseline-within-delta.log "GATE PASS" \
    "F3 隔离：用例数 1390（基线 1407 - delta 30 = 下限 1377，1390 在 delta 内）→ 必须 PASS，不被基线 delta 判据误伤"

# R8（codex finding，2026-07-15）：原来的总数判据只卡下限，1500（远超基线+delta 上限 1437）
# 也会 GATE PASS——测试选择被放大/重复执行可掩盖同时跳过一大批目标测试。改成对称区间后，
# 超上限也必须拦。total-baseline-above-delta.log 是 below-delta fixture 基底上把用例数改成 1500。
expect 1 total-baseline-above-delta.log  "高于上限" \
    "R8 隔离：用例数 1500（基线 1407 + delta 30 = 上限 1437，1500 超出）→ 必须由 G7·基线上限分支拦截"

# 活基线覆盖（codex plan R1 [high]，2026-07-18）：上面所有 fixture 用例都走冻结基线
# （UIKIT_EXPECTED_TESTS_SCRIPT + CATALYST_TOTAL_BASELINE_FILE 两个 export），因此活
# catalyst-total-baseline.txt / catalyst-uikit-baseline.txt 不被它们覆盖——误设/漂移只会
# 在真 CI 的真构建步暴露、reviewer 无法从仓库状态复现。这条**显式 unset 两个冻结覆盖**、
# 走 catalyst-gate.sh 默认的活基线，对一份代表当前 main 的裁剪真日志（pass-main-current.log：
# 1532 tests / 58 UIKit / macabi）断言 GATE PASS 且回显 1532。活基线一旦被误改（漂出 ±30），
# 这条会在 Gate self-test 步就红，早于真构建步。
# 维护：任何改动 catalyst-uikit-baseline.txt、或让真实总用例数漂出 1532±30 的 PR，必须同时
# 用一次真 Catalyst 构建日志重裁 pass-main-current.log（禁手打伪造行，见 R9）。
# （1a-iii 切片1 Task2：uikit 35→41 / total 1457→1486，随 DrawingBottomBarHeightTests 2 条 +
# DrawingTapHitShieldTests 4 条 UIKit-gated 测试新增同步重裁。
#   1a-iii 切片1 Task3：uikit 41→43 / total 1486→1488，随 DrawingLayoutInvariantTests 2 条
#   UIKit-gated 测试新增同步重裁。
#   1a-iii 切片2 Task1：uikit 43→47 / total 1488→1498，随 DrawingStyleIconRenderTests 4 条
#   UIKit-gated 测试新增同步重裁。
#   1a-iii 切片2 Task2：uikit 47→52 / total 1498→1509，随 DrawingTapHitShieldTests 5 条
#   UIKit-gated 测试新增（两面板盾泛化 tallOverlayShieldsBothPanels/collapsedOverlayInstallsNoShield/
#   visibleLowerOnlyOverlayLeavesUpperUnshielded/upperPanelShieldBlocksOtherwiseCommittingTap/
#   tapRefusedWhileShieldsUnsettled）同步重裁。
#   1a-iii 切片2 Task3：uikit 52→53 / total 1509→1520，随 DrawingTapHitShieldTests 新增 1 条
#   UIKit-gated 差分测试（transparentGutterOutsideVisiblePanelStillCommits_inputLayer）同步重裁；
#   常驻样式面板守卫套件 DrawingStylePanelSourceGuardTests（迁自 DrawingStyleCardSourceGuardTests，
#   2 条→12 条，净 +10）是 host-pure（无 UIKit 依赖，纯源码字符串读取），不计入 uikit 基线，
#   但计入 total 基线：+10（守卫套件） +1（差分测试）= +11，1509→1520。）
#   1a-iii 切片2 Task4：uikit 53→56 / total 1520→1525，随 DrawingLayoutInvariantTests 新增 1 条
#   UIKit-gated 四态几何测试（chartFrameIdenticalAcrossFourStates）+ DrawingTapHitShieldTests 新增
#   2 条 UIKit-gated 上半区盾差分测试（topPositionShieldsUpperPanelOnly/togglingPositionClearsStaleShieldExactly）
#   同步重裁；DrawingStylePanelSourceGuardTests 新增 2 条 host-pure 守卫（mirrorFlipsOnlyTwoBlocks/
#   productionNeverUsesTestOnlySettleHelper）不计入 uikit 基线但计入 total：+3（uikit）+2（host-pure）=+5，1520→1525。
#   whole-branch fix wave（2026-07-20）：uikit 56→55 / total 1525→1526。删 DrawingLayoutInvariantTests
#   的 UIKit-gated 冗余测试 chartFrameIdenticalAcrossDrawingStates（严格子集于四态版本，−1 uikit/−1 total）；
#   新增 2 条 host-pure（不计入 uikit 基线）：DrawingTapHitShieldTests.setStylePanelVisibleRestoresPendingAfterSettledShields
#   （item4 模型不变量测试）+ DrawingStylePanelSourceGuardTests.lifecycleOnChangeHandlersUseFailClosedPendingNotClear
#   （从 productionNeverUsesTestOnlySettleHelper 拆出，覆盖 fail-open→fail-closed 关键修复）：
#   −1（uikit 冗余测试）+2（host-pure 新增）=+1，1525→1526；uikit 56−1=55。
#   P1b-1a-iii 回归修复（HIGH，codex adversarial review，6a84fa5 引入）：uikit 55→56 / total 1526→1527。
#   6a84fa5 那一波把三个生命周期 onChange 改成无条件 setStylePanelVisible(true)，复盘态样式面板
#   从不挂载却仍被强推 .pending、无人再触发 refreshShields()，复盘画线永久失效。修复收敛判据为
#   TrainingView.stylePanelWillBeVisible + syncPanelShields()（唯一实现），新增 1 条 UIKit-gated
#   模型级回归复现测试 DrawingTapHitShieldTests.reviewModePendingShieldsBlockTapUntilCleared：
#   +1（uikit），1526→1527；uikit 55+1=56。
#   codex R2-medium 回归修复（2026-07-20）：uikit 56→57 / total 1527→1528。ChartPanelsContainer
#   新增两条 `.task(id:)`（keyed on stylePanelPosition / stylePanelVisible）——切位置若测出与旧值
#   数值相同的样式面板几何（面板高+16pt padding==容器高时可复现），三条 onPreferenceChange 一条都
#   不触发，refreshShields() 永不重跑，两面板永久卡在 .pending。新增 1 条 UIKit-gated 端到端回归
#   DrawingTapHitShieldTests.toggleWithIdenticalGeometryEventuallySettles（同一个 ImageRenderer 实例
#   reassign .content，实测验证 view 身份/@State 跨 reassign 存活 + .task(id:) 单次 .uiImage() 内
#   同步跑完）：+1（uikit），1527→1528；uikit 56+1=57。
#   1a-iii 切片3 Task1（a4ac76a）：total 1528→1531（uikit 57 不变）。DrawingColorResolverTests 新增
#   3 条 host-pure 测试（adaptiveInkNoMuddyFallback/adaptiveInkAlwaysReadable/legacyTokensRenderAdaptiveInkBothSchemes）
#   钉住「.black/.white 改自适应纯 ink」，但当时 Task1 commit 未同步 catalyst-total-baseline.txt——
#   1528 已漂出真值 3 条（本 fixture 在 Task2 才用真 fresh 日志核实并补上，见下）。
#   1a-iii 切片3 Task2（本次）：total 净变化 0（uikit 57 不变，未新增/删除任何 UIKit-gated 测试）——
#   DrawingStyleAvailabilityTests 删 1 条 host-pure（`color`，随 colorEnabled 一起删）；
#   DrawingStylePanelSourceGuardTests 的 `colorSemanticsUnchangedInThisSlice` 1 条替换成 2 条新
#   host-pure 守卫（colorRowIsSevenChromaticPlusLineColor/colorRowHasExactlyEightSwatches），净 +1；
#   两者相抵 −1+1=0。本次改动的真实数字来自 Task1 遗留的基线纠偏：1528（已知漂移，见上）→
#   1531（fresh 日志实测真值，Task1 的 +3 与 Task2 的 ±0 相加）。
#   1a-iv Task1b（本次）：uikit 58→59（本 worktree 内 catalyst-total-baseline.txt/uikit 基线在
#   1a-iv Task1/Task2 期间已停在「58 / 1532」，本 task 是本分支首次改动它们）。新增 1 条 UIKit-gated
#   行为测试 ChartContainerViewDrawingSessionTests.tapDuringInertiaUsesSettledViewport（真调
#   handleDrawingTapForTesting + 假帧驱动，证「锚落在 settleDeceleration 之后的视口」）。total
#   基线文件本身仍是 1532（真实漂移 +9 在 ±30 容差内，未改 catalyst-total-baseline.txt）；但本条
#   自测的 fixture 必须用一次**真** fresh Catalyst 构建日志重裁（禁手打伪造行，见 R9）——本次
#   实测 fresh 总用例数 = 1541，故 pass-main-current.log 与下方回显数字同步改为 1541。
#   1b-i 切片1（本次）：+13 个 host-visible 测试（uikit 59 不变，未动 catalyst-uikit-baseline.txt）。
#   host swift test 独立实测同为 +13（1661→1674），且新增测试均无 canImport(UIKit) 门 →
#   Catalyst delta==host delta，pre-PR-1 base=1561。冻结 total 基线此前停在 1532（1a-iv 后续任务
#   累积漂移 riding 在 ±30 内、未同步），本 PR 真实总数 1574 已漂出 1532±30（+42），故按 G7 维护规则
#   catalyst-total-baseline.txt 1532→1574，并用本次一份**真** fresh Catalyst 构建日志
#   （1574 tests / 199 suites，禁手打伪造行）重裁 pass-main-current.log + 下方回显 1541→1574。
#   1b-i 切片2（PR-2，写入边界 API）：本 PR 新增 49 条 host-pure 测试（withStyle 语义闸 9 / 共享源码守卫
#   扫描器自检 6 + N5 守卫 1 / updateDrawingStyle 引擎门 8 / 两道耐久性门红绿验 9 / deleteDrawing(id:) 11 /
#   Task6 签名单射 1，另含 fix 轮次的判别力补强），**零新增 UIKit-gated 测试** → uikit 基线仍 59 不动；
#   真实总数 1574→1625（+51），其中 49 条为本 PR 新增、另 2 条为旧基线未同步的既有漂移（riding 在
#   ±30 容差内，非本 PR 引入）；已漂出 1574±30，故按 G7 维护规则同步 catalyst-total-baseline.txt
#   1574→1625，并用本次一份**真** fresh Catalyst 日志（1625 tests / 202 suites，逐行取自真日志、含
#   xcodebuild 的 XCTestOutputBarrier 插花未修剪，禁手打伪造行）重裁 pass-main-current.log + 下方回显
#   1574→1625（whole-branch fix：该份 1625 日志重裁的 pass-main-current.log 已由下面 PR-3 用 1663
#   日志整份重裁取代，此说法现已不成立——`grep -c XCTestOutputBarrier` 对当前 fixture 实测为 0）。
#   【1b-i PR-3（本轮）】真实总数 1625→1663（+38）。其中 37 条为 PR-3 在整支终审前新增的测试
#   （host +25、uikit +12），另 1 条为旧基线未同步的既有漂移、非本 PR 引入。
#   ⚠️ 这里**刻意不嵌「跑某条 git 命令应得 N」式的自验证**：整支终审的 fix 又补了 1 条 host 测试
#   （setSelectionRejectsEmptyID），任何以 HEAD 为终点的计数都会把后续提交算进去、注释一落地就过期
#   （本轮实测：同一条命令在 fix 提交上已从 37 变 38）。要复核请以 baseline 文件与真日志汇总行为准。
#   uikit 基线 59→71（+12，零删除，由 uikit-expected-tests.py 重生成）。
#   pass-main-current.log 已用一份**真** fresh Catalyst 日志（1663 tests / 203 suites）逐行重裁。
#   【1b-i PR-4（本轮）】真实总数 1663→1711（+48）；uikit 71→73（+2：Coordinator 视口发布/几何提示刷新）。
#   PR-4 原本还有第 3 条 UIKit-gated 测试（🗑 无障碍置灰），因在 Catalyst 上探测不到无障碍元素、
#   且唯一替代探测方式会崩掉 xctest 进程，已整条删除并记入真机验收必验项——不留杀不死的测试。
#   pass-main-current.log 已用本轮真 fresh Catalyst 日志（1711 tests / 205 suites）逐行重裁。
#   【1b-ii PR-1 Task7（本轮）】总数 1715→1745（+30）：其中 28 条为 Task1-6 期间新增的
#   host-visible 测试（此前未同步进本基线，riding 在 ±30 容差内直到本次漂出上限）；
#   Task7 本身净 +2——DrawingInteractionUISourceGuardTests 的两键守卫升三键 + 新增
#   TrainingView 接线守卫（净 +1 host-visible），KLineViewCompileTests 新增 L8c 契约测试
#   productionRegistryHasNoTrend（+1 UIKit-gated，钉住生产渲染注册表里没有 .trend）。
#   uikit 74→75（+1，同上 L8c）。pass-main-current.log 已用本轮真 fresh Catalyst 日志
#   （1745 tests / 205 suites）逐行重裁。
#   【本局画线默认样式持久化（本轮）】总数 1745→1778（+33）：Task 1-8 新增的 host-visible
#   测试（容错解码 / sanitize / 迁移 0010 / 两表列读写 / coordinator 写入与种子 / 视图层守卫
#   G4b·G4c·G6·G6b / m01 矩阵守卫 / user_version 断言守卫等）。uikit 75→77（+2）：Task 8 的
#   D94 行为证据 spike 两条（`DrawingAutosaveTriggersSpikeTests`：defaultStyle 触发档 + 既有
#   drawingsRevision 对照组），它们 `#if canImport(UIKit)` 门控、host `swift test` 完全不编译，
#   故只能落在本门。pass-main-current.log 已用本轮真 fresh Catalyst 日志（1778 tests /
#   208 suites，`-only-testing:KlineTrainerContractsTests`，与 CI 同款命令）逐行重裁。
#   【画完自动选中（本轮）】总数 1778→1798（+20）：其中 1 条为本轮 Task 4 新增的 M12 守门测试
#   （ChartContainerViewAutoSelectTests，`#if canImport(UIKit)` 门控，host swift test 完全不编译）；
#   其余 19 条是本分支自己 Task 1-3 新增的 host-visible 测试（非外部漂移，只是当时没顺手同步
#   进本基线）。同步理由**不是**「+20 漂出了 ±30 容差」——1778+30=1808，1798 根本没到上限；
#   真实理由是本轮新增了 UIKit-gated 测试，uikit 清单一变、gate self-test 的一致性检测就会红，
#   四处必须联动同步，顺带把 Task 1-3 累积的 +19 一并平账。uikit 77→78（+1，同上 M12）。
#   Task 4 把 `.draw` 分支的落库+选中收口进 `DrawingEditRouter.commitPendingAndSelect`
#   后，两条既有 UIKit-gated 行为测试的前提被自动选中打破（选中不再是"画线态恒空"）：
#   `drawModeTapAlwaysAnchorsNeverSelects`（D54 的"画线态永远不建立选中"一句已被 spec D54
#   明文推翻，判据改为"提交后选中的必须是刚画的那条新线"——**结果态**判据，不能证明
#   "不是靠 hitTest 命中已有那条"：`DrawingHitTester.firstHit` 取最上层，两种实现选到的都是
#   同一条，该机制改由三条既有结构守卫另行承担，见该测试注释）、
#   `selectedLineActuallyRendersHighlighted`（`before` 快照的手动 rebuildRenderState 挪到
#   `setMode(.select)` 之后，否则带着自动选中的旧渲染态、`before==after` 恒真）。
#   pass-main-current.log 已用本轮真 fresh Catalyst 日志（1798 tests / 211 suites）逐行重裁。
#   【画完自动选中 Task 7（本轮）】total 1798→1811（+13）：Task 5 新增 7 条 + Task 6 新增 6 条
#   host-visible 测试（styleFields/selectedLineStyle 显示置灰 + applyPanelStyleMutation 两个
#   base 写入 + G3/G4 守卫），均为纯 host-visible（无 canImport(UIKit) 门），Catalyst delta 与
#   host swift-testing delta（1901→1907，同为 +6；1894→1901，+7）对得上。uikit 清单不变，仍是
#   78（本轮未新增/删除任何 UIKit-gated 测试，故不触发四处联动）。
#   ⚠️ 同步理由**不是**「+13 漂出了 ±30 容差」——1798+30=1828，1811 远没到上限，实测没有漂出；
#   真实理由是：若不同步，下一轮读到的仍是旧基线 1798，窗口下限锁死在 1798−30=1768，而当前真实
#   总数已经是 1811 ⇒ 从 1811 掉到 1768 都不会报警，等于把这道门「掉 30 条就报警」的设计意图
#   悄悄放宽成了「掉 43 条才报警」，且这个偏移会随每一片不同步而逐片累积。不同步 = 门被静默
#   放宽，不是「反正没超容差就不用管」。
#   pass-main-current.log 本轮未重裁（该 fixture 仍是 uikit 78 / total 1798 的真实冻结日志，
#   1798 落在新窗口 [1781,1841] 内，下方活基线自测断言的回显数字不受影响）。
#   【1b-ii 撤销 PR（本轮）】total 1811→1861（+50）：本片新增 50 条 host 测试（撤销栈行为 + 源码守卫），
#   **零条 UIKit-gated 新增**（uikit 基线仍 78，已重生成确认零 diff）。
#   同步理由：不同步的话下一轮读到的仍是旧基线 1811，窗口下限锁死在 1811−30=1781，而当前真实总数
#   已是 1861 ⇒ 从 1861 掉到 1781 都不会报警，等于把这道门「掉 30 条就报警」的设计意图废掉。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁。
#   【1b-ii 撤销 PR 终审修复轮（本轮）】total 1861→1864（+3）：整支最终评审 Important-3 给
#   `pairedRedoSurvivesSaveAndResume` 补一条↩/↪中间态断言（同一条测试内，不新增测试数）、
#   Minor-2 给复盘门两个置灰谓词补 1 条回归 + 顺手补 D102 两条 fail-closed 回归网（嵌套 /
#   单作用域二次改动，各 1 条）——共 3 条 host swift-testing 测试新增，均落在
#   KlineTrainerContractsTests target。另有 1 条 XCTest 自检（U-G4 的 init 分类双向自检，
#   为 Important-4 补的判据配套）同落该 target，但 XCTest 用例数不计入本行的 swift-testing
#   汇总（"Test run with N tests" 只统计 swift-testing）。**零条 UIKit-gated 新增**（uikit
#   基线仍 78，已重生成确认零 diff）。
#   同步理由：不同步的话下一轮读到的仍是旧基线 1861，窗口下限锁死在 1861−30=1831，而当前真实
#   总数已是 1864 ⇒ 从 1864 掉到 1831 都不会报警，等于把这道门「掉 30 条就报警」的设计意图放宽。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁。
#   【Q13 结算弹窗诚实出口 PR #181】total 1864→1890（+26）：本片新增 14 条源码守卫
#   （FinalizeFailureAlertSourceGuardTests）+ 12 条行为测试（FinalizeAlertSafeExitTests，
#   含 DiscardFailureOriginTests 3 条），14+12=26 与增量精确对账。**零条 UIKit-gated 新增**
#   （uikit 基线仍 78；已逐行比对本轮真日志，78 条全部在场、无缺失）。
#   同步理由：不同步的话下一轮读到的仍是旧基线 1864，窗口下限锁死在 1864−30=1834，而当前真实
#   总数已是 1890 ⇒ 从 1890 掉到 1834 都不会报警，等于把这道门「掉 30 条就报警」的设计意图放宽。
#   ⚠️ 本轮曾漏做这一步（Kimi 评审指出）：基线上调了、fixture 没重裁 ⇒ 「活基线覆盖」自测从此
#   验证的是一份比活基线低 26 条的日志，低端余量只剩 5 条，这道自测会慢慢失去意义。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁（1 行汇总 + 78 行 UIKit 结果行取自
#   本轮真冷构建日志 原文，断行伪影 XCTestOutputBarrie 前缀保留作解析健壮性素材）。
#   另验：把重裁后 fixture 的汇总数字故意改坏 → 本自测确实红且退出码为 1（非假绿）。
#   【Q13 文案补真实出路 PR（本轮）】total 1890→1897（+7）：新增 5 条源码守卫 + 2 条行为测试 —— 「保不住」
#   三支各自只推荐**在该情形下真能走通**的出路：三支都不得把「放弃本局」说成确定可行的出路
#   （⛔ 也不得反过来断言它必然失败 —— 存档失败未必是存储问题，画线数据损坏也会触发同一支，
#   那时放弃其实会成功；这是 Kimi R10-low 收回的「成因外推」）、
#   第三支还不得给「关闭 App」建议（存档还在，关掉重开会引到打不开的局）。**零条 UIKit-gated 新增**
#   （uikit 基线仍 78；已逐行比对本轮真日志，78 条全部在场）。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁。
#   【划线 P1c 第 2 片 · 节点显示 + 选中态终局（本轮）】total 1897→1935（+38），
#   uikit 78→80（**本轮有 UIKit-gated 新增**，是这条记录里第一次不是「零条」）：
#   新增 N1「两条同价位重合的线 —— 只有被选中的那条画节点」与 T10「裁剪只作用于节点」两条
#   UIKit-gated 测试；另有第 31 行随 A7 翻转改名（D55 选中色 → D108 线仍是自己的颜色 + 画出节点）。
#   host 侧净增 36 条（节点几何 11 + 命中 8 + 绘制 4 + 源码顺序守卫 1 + isVisible 等价 1 ...），
#   同时**删除** 2 条（selectionColorIsOutsideTokenRange / selectionStrokeContrastWCAG ——
#   取消变蓝后 selectionRGBA 整个函数已删，它们测的东西不复存在）。38 = 40 新增 − 2 删除，精确对账。
#   ⚠️ 本轮又栽在同一处（CI 报红才发现）：基线上调了、fixture 没重裁 ⇒ 活基线里新增的 N1/T10
#   在旧 fixture 里找不到结果行，「活基线覆盖」自测当场 FAIL。
#   ⇒ 这条惯例值得再强调一次：**改 catalyst-uikit-baseline.txt 必须同时重裁 fixture 并更新下面的
#   回显数字**，三者是同一件事的三份副本，漏任何一份都会让这道自测失真。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁（1 行汇总 + 80 行 UIKit 结果行取自真日志原文）。
#   【划线 P1c 第 3 片 · Task 1-12（节点拖动）+ Task 13（T5 像素证据，本轮）】total 1935→2030（+95），
#   uikit 80→100（+20）：Task 1-12 落地期间（候选捕获/生命周期/拖动提交/撤销/陈旧回调清槧等）
#   新增的 UIKit-gated 测试（`NodeDragCandidateTests.swift` 17 档）与四处基线文件**一直没同步**——
#   本仓"漏一份=本地全绿、CI才红"的那类问题，直到 Task 13 才被发现并补上；Task 13 自身只新增
#   3 条 UIKit-gated（`NodeDragPixelEvidenceTests.swift` 的 T5 正序 + 正向对照 + 反向对照）。
#   17+3=20，与 uikit 80→100 精确对账。host 侧（swift test，Contracts target）净增 75 条
#   （由等式反推：Catalyst total = host − 1〔`DecelerationAnimatorTests.swift:205` 的
#   `#if !canImport(UIKit)` 专属 host 测试，Catalyst 不编译它〕+ uikit；75+20=95，与
#   1935→2030 精确对账）。实测 `swift test` 当前 host 总数 1931（Contracts）+ 173（Persistence，
#   Catalyst 门不跑这个 target）。
#   同步理由：不同步的话下一轮读到的仍是旧基线 1935，窗口下限锁死在 1935−30=1905，而当前真实
#   总数已是 2030 ⇒ 从 2030 掉到 1905 都不会报警，等于把这道门「掉 30 条就报警」的设计意图放宽；
#   且活基线里新增的 20 条 UIKit-gated 测试在旧 fixture 找不到结果行，「活基线覆盖」自测会当场 FAIL。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁（1 行汇总 + 100 行 UIKit 结果行取自真日志
#   原文；另验：把重裁后 fixture 的汇总数字故意改坏 → 本自测确实红且退出码为 1）。
#   【划线 P1c 第 3 片 · Task 14（变异验证，修复环第 1 轮）】total 2030→2031（+1），
#   uikit 100→101（+1）：Task 14 为 spec §8.4 变异 #9（D135b 两支判定顺序）补了 1 条永久回归测试
#   `NodeDragCandidateTests.staleCallbackWithBothSourceAndOwnershipMismatchNeverWrites`（owner
#   来源与归属同时失效的复合场景；既有矩阵里两者不同时失效，顺序无判别力，这条补上）。
#   ⚠️ 本轮同时发现并修复一处**跨轮未同步**的旧漂移：Task 13 把 T5 那条测试从「真实顺序」改名为
#   「真实路径，走 KLineView.draw(_:) 真实派发」后，从未重生成 catalyst-uikit-baseline.txt——
#   基线里一直留着旧名，直到本轮用 uikit-expected-tests.py 重新生成才被发现（diff 对账零差异后
#   确认）。两处改动（新增 1 条 + 改名 1 条）合计：uikit 清单净 +1（100→101），内容替换 1 处。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁（1 行汇总 + 101 行 UIKit 结果行取自真日志
#   原文，含 1 处 XCTestOutputBarrier 断行插花未修剪，禁手打伪造行）。
#   【划线 P1c 第 3 片 · Task 15（Q26 残留闭合）】total 2031→2032（+1），uikit 101→102（+1）：
#   Task 15 为 spec §10 Q26（夹取用的 mapper 是不是「每帧重取当前 viewport」而不是缓存
#   `.began` 时的旧值）补了 1 条永久回归测试
#   `NodeDragCandidateTests.viewportChangeMidDragUsesCurrentMapperNotCachedBeginMapper`
#   （真实 `rebuildRenderState` 把 bounds 宽度放大 3 倍，使 candleStep 真的改变，证明
#   `.changed` 读到的是新视口算出的锚点，不是 `.began` 时留下的旧值；变异验证：临时让
#   `activeNodeDrag()` 缓存 `.began` 视口复用 ⇒ 该测试精确变红、其余 18 条不受影响）。
#   pass-main-current.log 已用本轮真冷构建日志逐行重裁（1 行汇总 + 102 行 UIKit 结果行取自真日志
#
#   【划线 P1c 第 4 片 + 节点直径按线粗缩放】total 2034→2061（+27），uikit 103→106（+3）：
#   新增 `ChartContainerViewDrawingSessionTests.trendTwoTapCommitAndCrossPanelDiscard`、`DrawDrawingsDispatchTests`
#   两条节点按线粗缩放 UIKit 像素测试（总 106 条 UIKit-gated），并将 `KLineViewCompileTests` 原 L8c 契约翻转为
#   `D145 / §4 #8` 双工具注册表校验；host-pure 侧同步新增 2 条节点比例/渲染像素回归。
#   pass-main-current.log 与 all-passed.tests.json 已用本轮真 Catalyst 构建日志/结果包同步重裁。
#   【划线 P1c 第 5 片（ChannelTool + RectTool）】total 2061→2085（+24），uikit 106→111（+5）：
#   新增 `DrawDrawingsDispatchTests` 3 条（Channel/Rect 日夜像素与类型覆盖/样式参数实例化）与
#   `ChartContainerViewDrawingSessionTests` 2 条（Channel 三击提交+跨面板丢 pending、Rect 两击提交并自动选中），
#   总计 111 条 UIKit-gated，host-pure 同步新增 19 条几何/编辑路由/持久化往返回归。
#   pass-main-current.log 与 all-passed.tests.json 已用本轮真冷 Catalyst 构建日志/结果包同步重裁。
#   【划线 P1c 第 6 片（PolylineTool + 4键画制 + 锚点撤销 + 节点选中/删单节点 + 全工具 ◎ 靶环）】total 2085→2117（+32），uikit 111→116（+5）：
#   新增 `DrawDrawingsDispatchTests` 2 条（Polyline 类型行/样式参数与靶环派发、多锚 pending 仅最新点带 ◎ 外环，并更新单锚缩放测试）、
#   `ChartContainerViewDrawingSessionTests` 2 条（Polyline 多击入草稿与 finish 提交选中、全工具 .draw/.select ◎ 外环）、
#   `DrawingTapHitShieldTests` 1 条（5A 草稿隐面板清盾并恢复），并将 `DrawingBottomBarHeightTests` 两条等高测试由 3 栏升级为 4 栏，
#   总计 116 条 UIKit-gated；host-pure 侧同步新增 27 条折线几何/草稿独立撤销栈/节点选中与删单节点/Q20/Q21/全工具靶环回归。
#   pass-main-current.log 与 all-passed.tests.json 已用本轮真冷 Catalyst 构建日志/结果包同步重裁。
#   【轨道 D：训练组 ↔ App 契约对齐 · 切片二（合并 origin/main PR #220-#222）】total 2117→2147（+30），uikit 116→120（+4）：
#   新增 `KLineViewMarkerResolutionPixelTests` 4 条 UIKit-gated（V8-1..V8-4 轴前历史/复盘隔离/周线空洞回归）及
#   26 条 host-pure（`TrainingSetPeriodSemantics` / `MarkersLayout` / `PanLinkage` / `RenderStateBuilder` / `M01MatrixSyncGuard` 等），
#   总计 120 条 UIKit-gated（总基线仍保持 2117，2147 ≤ 2117 + 30）。
#   【划线 P2a（GoldenRatioTool + WaveRulerTool + DrawingRatioLabelLayout + 7 工具类型行 + projected(for:) 泛化 + D174 真机修订 + 拖动节点同心圆 ◎ + 合入 main #224）】total 2147→2180（+33），uikit 120→126（+6）：
#   新增 `DrawingTapHitShieldTests` 1 条（7 工具单行适配 390/430pt + 屏蔽罩）、`DrawDrawingsDispatchTests` 4 条（黄金率/波浪尺样式实例化、
#   日夜双列像素渲染、波浪尺恒定虚线 `[6,3]` 正交像素实测、D174 黄金率 0/1 与选中 p1–p2 恒定 1pt [2,3] 虚线派发）、
#   `ChartContainerViewDrawingSessionTests` 1 条（黄金率 2 锚/波浪尺 3 锚提交 + 拖中同心圆），总计 126 条 UIKit-gated；
#   host-pure 侧同步新增 GoldenRatioToolTests (6)、WaveRulerToolTests (6)、DrawingRatioLabelLayoutTests (6)、projected(for:) D167/D168 (2)、GoldenWaveIntegrationTests (6)、NodeDragPreconditionsTests D174-2A (+1)。
#   【划线 P2b（CycleLineTool + FibonacciTimeTool + TimeRulerTool + 无节点拖线 + 10 工具 6+4 类型行）】total 2180→2209（+29），uikit 126→130（+4）：
#   新增 `DrawDrawingsDispatchTests` 2 条（周期线/斐波那契底部编号与晕圈/第 2 根柄、`TimeRulerTool` 水平测量线与天数标注），
#   `CycleFibTimeRulerUIKitTests` 2 条（第 2 根→`.cycleSpacing`/其它根→`.translateAll`/locked 拒拖/空白 D32 与三处 `.all` 兜底），
#   并更新 `DrawingTapHitShieldTests` 为 10 工具 6+4 两行紧凑布局（<= 86pt）+ 三新工具参数面板，总计 130 条 UIKit-gated；
#   host-pure 侧同步新增 CycleLineTool + DrawingVerticalLabelLayout (24)、FibonacciTimeTool (5)、TimeRulerMetrics/Tool (4)、
#   nodeless/TimeRuler drag/D180 updateDrawingAnchors/3 proof groups，总计 2209。
#   【划线 P2b 真机体验打磨（tap 最近 K 线中心吸附 + 周期线/斐波那契连续拖线预览）】total 2209→2216（+7），uikit 130→131（+1）：
#   新增 `CoordinateMapper.nearestIndex(forX:)` 与 `NodelessDragPreview`，在 UIKit 侧新增 `NodeDragCandidateTests` 1 条（130→131），
#   host-pure 侧同步新增 6 条几何/预览/RenderState 单测，总计 2216。
#   【主图顶部留白与顶边 12pt 画线触摸容差（含近期合入用例）】total 2216→2244，uikit 131→136（+5）：
#   新增 `DrawingEdgeTapPolicyTests` 4 条（host-pure）、`DrawingEdgeTapIntegrationTests` 5 条（UIKit-gated 131→136），
#   与前期合入 main 的用例合计 2244。
#   【划线 P3（TextTool + 三种文字形式 + 可拖气泡尾巴 + 文字样式面板 + 防遮挡输入条 + D191，合入 main 后）】total 2295→2337（+42），uikit 136→142（+6）：
#   新增 `NodeDragCandidateTests.catalystTextTailDragRoundTrip`、`TextToolRenderTests` 4 条及 `DrawingLayoutInvariantTests` 1 条（UIKit-gated 136→142），
#   并与合入 main 后的全部 host-pure 单测合计 2337。
#   【轨道 D（#253）+ P6 全局默认（#254）+ 划线 P4（#256）+ Epoch 归档（#258）+ P4.1 OHLC/倍率/设置合入后】total →2447，uikit 147→152（+5）：
#   【轨道 A · A1 折线草稿节点直接拖动调整】total 2447→2468（+21），uikit 152→158（+6）：
#   新增 `DrawDrawingsDispatchTests` 1 条、`DrawingLoupeIntegrationTests` 1 条与 `ChartContainerDraftNodeDragTests` 4 条 UIKit-gated 用例（152→158），
#   并与 host-pure 新增用例合计 2468。
#   【轨道 A · A1.5 连续画线全局 & 局内开关（continuousDrawingEnabled）】合入 B1(#260) 后 total 2480→2488（+8），uikit 158→160（+2）：
#   新增 `DrawingGlobalDefaultsTests`/`DefaultSettingsDAOTests`/`DrawingCommitRouteTests`/`PolylineDraftRouterTests`/`TextInputFlowTests`/`DrawingSessionGlobalDefaultsTests` 6 条 host 单测，
#   与 `ChartContainerViewAutoSelectTests` 2 条 UIKit-gated 用例（158→160），合计 2488。
#   【轨道 C · C1.5 v3-iOS 9 周期全周期引擎升级与 Contract 1.19 对齐】合入 B1(#260)+A1.5(#263) 后 total 2488→2512（+24），uikit 160（不变）。
#   【轨道 B · B2 经典技术指标库、参数自定义与 0/1/2 副图槽位】合入 main(含 B1+A1.5+C1.5) 后 total 2512→2546（+34），uikit 160（不变）：
#   新增 `ChartIndicatorConfig`/`IndicatorCalculator`/动态 0/1/2 副图几何/配置持久化与同步等 host-pure 单测，合计 2546。
#   【轨道 A · A2 画线 P5 — 复盘画线完整集成】合入 main(含 B2+C1.5) 后 total 2546→2572（+26），uikit 160→163（+3）：
#   新增 P5 复盘画线层权限/隐藏原线/净改动判脏/删空收口/单步撤销等 23 条 host 单测与 `ReviewDrawingIntegrationUITests` 3 条 UIKit-gated 用例（160→163），合计 2572。
#   【轨道 B · B2.5 主流全量 OHLCV 指标库扩充、分栏参数管理、逐线样式定制与图例/纵坐标防重叠】合入 main(含 P5+P5.1) 后 total 2572→2651（+79），uikit 163→174（+11）：
#   新增 `IndicatorLegendUIKitTests` & `IndicatorLegendScrollUIKitTests` 11 条 UIKit-gated 用例（163→174）与 35 个指标注册表/公式/布局/UI/直输防错/2x7色板与AA对比度回归单测，合计 2651。
#   【轨道 D · D1 文华式单/双屏顶条切换 + 9 周期排序与双轨持久化】合入 main(含 B2.5) 后 total 2651→2688（+37），uikit 174→178（+4）：
#   新增 `FusedTopBarUIKitTests` 4 条 UIKit-gated 用例（174→178）与 33 个周期配置/切换规划/单屏放大镜/屏蔽盾/融合图例顶条/引擎/设置辅助回归单测，合计 2688。
#   【轨道 D · D1.5 右侧撞边回弹 + 单屏横排周期条与局内开关 + 设置精简与拖拽手柄修复】total 2688→2703（+15），uikit 178→179（+1）：
#   新增 `FusedTopBarUIKitTests` 1 条 UIKit-gated 用例（178→179）与右侧阻尼回弹/零未来K线/单双屏持久化/无红框/拖拽手柄守卫单测，合计 2703。
#   【轨道 B · B2.6 K 线/柱状图视觉精修 + 十字光标滑入副图 + 点击同步轮播 + 0~4 副图】total 2703→2729（+26），uikit 179→184（+5）：
#   新增 `B26ChartInteractionUIKitTests` 5 条 UIKit-gated 用例（179→184）与 B2.6 几何/容量策略/轮播/迁移/十字光标单测，合计 2729。
#   【真机体验修复 · 外观跟随系统同步 + 周期滑到头阻尼回弹 + 双屏留屏视口连续性】total 2746→2760（+14），uikit 189→194（+5）：
#   新增 `WindowAppearanceSyncUIKitTests` 2 条与 `uiUserInterfaceStyle` 1 条（外观桥接与清理验证）、`PeriodSwipeTransitionLayoutTests` 2 条、`PeriodSwipeTransitionUIKitTests` 2 条（边界阻尼回弹与双屏留屏 renderState 连续性）与 `TrainingEnginePinchTests` 6 条连续性单测（合计 +13 新增 + 1 既有计数基线校正，实得 2760 / uikit 194）。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【轨道 D · D1.6 iPhone 训练页横屏模式（全屏单屏 & 左右双屏看盘）】total 2760→2789（+29），uikit 194→201（+7）：
#   新增 `AppOrientationPolicyTests` 9 条、`TrainingLayoutMetricsTests` 6 条（含 1 条 UIKit）、`LandscapeOrientationWiringSourceGuardTests` 4 条、横屏放大镜/边缘转发/双栏传送带几何与 UIKit 单测 5 条，以及横屏顶栏/底栏/下单框/全屏单屏与左右双屏 `ChartPanelsContainer` hosted UIKit 单测 5 条（实得 2789 / uikit 201）。
#   【轨道 D · D1.6 横屏真机体验精修（大图标/2.5mm右边距/左右手底栏/窄画图卡/单屏自动避让）】total 2789→2798（+9），uikit 201→206（+5）：
#   新增 `TrainingLayoutMetricsTests` 4 条（安全区动态岛缩进、`LandscapeHandedness`、292pt 窄卡算宽、`autoDodgedDockSide`）与 `DrawingBottomBarHeightTests` / `DrawingLayoutInvariantTests` / `DrawingTapHitShieldTests` 5 条 UIKit 用例（对称左右手底栏、292pt 窄样式面板、横屏单屏左右停靠容器、安全区 LTR/RTL 映射、放大镜抑制面板清盾）（实得 2798 / uikit 206）。
#   【轨道 D · D1.6.1 横屏纵向空间极致优化与全屏看盘/画线细节打磨】total 2798→2811（+13），uikit 206→210（+4）：
#   新增 4 条 UIKit 用例（`D1.6.1-1A` 四底栏等高、`D1.6.1-1B` 紧凑底栏常量、`D1.6.1-2A` 单屏顶部横条点击与 DrawingShield 尊重、`D1.6.1-4A` 横屏底栏贴边价格对称适配）与 9 条 host 几何/容量/图例/坐标轴/可读性单测（实得 2811 / uikit 210）。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【轨道 D · D1.6.2 横屏双屏画线工具自动避让 + 切周期竖滑动效实验室与文华手感打磨】total 2811→2833（+22），uikit 210→219（+9）：
#   新增 `TrainingLayoutMetricsTests`（+3）、`DrawingTapHitShieldTests`（+1 UIKit）、`PeriodSwipeFeelConfigTests`（+5）、`PeriodSwipeTransitionLayoutTests`（+2）、`GestureClassifiersTests`（+2）、`TrainingEnginePeriodPaneTests`（+1）、`PeriodSwipeTransitionUIKitTests`（+8 UIKit：5 套预设 / 速度倍率 / 阻尼弹簧 / 微视差 / 实时拖拽 / 4 种布局与快切打断 / 触觉门控 / 实验室 Form），实得 2833 / uikit 219。pass-main-current.log 与 all-passed.tests.json 已用本轮真冷 Mac Catalyst 构建同步重裁。
#   【轨道 D · D1.6.2 补充打磨：防闪屏 + 文华1:1中途触发切周期 + 左右横滑惯性对比 + 单一图表触觉总开关】total 2833→2840（+7），uikit 219→222（+3）：
#   新增 `PeriodSwipeFeelConfigTests`（+1）、`GestureClassifiersTests`（+1）、`TrainingEngineBounceWiringTests`（+2）、`PeriodSwipeTransitionUIKitTests`（+3 UIKit：浅深色 systemBackground 防闪屏、文华1:1 中途触发不重发、左右撞边统一触觉总开关），实得 2840 / uikit 222。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【轨道 D · D2a iPad 大屏全应用响应式适配 + Apple Pencil 全手势 + 外接键盘快捷键 + 真机体验精修】total 2840→2864（+24），uikit 222→226（+4）：
#   新增 `AppOrientationPolicyTests`、`AdaptiveLayoutPolicyTests`（含防重入显示模式状态机与 detent 判定）、`SubChartCapacityPolicyTests`、`TrainingLayoutMetricsTests`、`ChartPencilGesturePolicyTests`、`TrainingKeyboardShortcutPolicyTests`、`DrawingNodeGeometryTests`（iPad 20pt 边缘节点命中）与 `DrawingBottomBarHeightTests`（+1 UIKit：iPad 对称底栏 43pt 等高），实得 2864 / uikit 226。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【轨道 D · D2a 第二轮 iPad 交互体验打磨】total 2864→2872（+8），uikit 226→227（+1）：
#   新增 `AppOrientationPolicyTests`（+3）、`TrainingLayoutMetricsTests`（+2）、`DrawingLoupeGeometryTests`（+1）、`DrawingLoupeSinglePaneTests`（+1）与 `DrawingLayoutInvariantTests`（+1 UIKit）。
#   【轨道 D · D2a 第三轮真机画线死区/折线拖点/放大镜全区精修】total 2872→2877（+5），uikit 227→230（+3）：
#   新增 `DrawingLoupeGeometryTests`（+1：iPad 横屏双屏占满对面板）、`DrawingLoupeSinglePaneTests`（+1：iPad 横屏单屏全高×1/3宽放大镜）、`DrawingLoupeIntegrationTests`（+2 UIKit：iPad 全模式放大镜几何切换与折线选态拖点防自动躲避误锁）与 `DrawingTapHitShieldTests`（+1 UIKit：iPad 竖屏双屏中线停靠切换无下面板顶部 1/5 死区），实得 2877 / uikit 230。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【轨道 D · D2a 第四轮双屏旋转放大镜半屏互换与折线完结残盾修复】total 2877→2880（+3），uikit 230→232（+2）：
#   新增 `DrawingLoupeGeometryTests`（+1：`resolvedDualPanelFrames` 跨轴旧半区校验与 Split View 缩容回退）、`DrawingLoupeIntegrationTests`（+1 UIKit：跨轴旧几何兜底与 Container bounds 变化自动重算）与 `DrawingTapHitShieldTests`（+1 UIKit：折线草稿隐藏(.bottom)->完成显出(.top) 与横竖旋转切换无下面板顶部残盾死区），实得 2880 / uikit 232。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【轨道 D · D2a 第五轮 iPad 竖屏双屏画线顶部 1/8 死区与 .bottom 工具栏下延迟卡顿修复】total 2880→2882（+2），uikit 232→234（+2）：
#   新增 `DrawingTapHitShieldTests`（+2 UIKit：`padVerticalMidlineDockShieldAlignsUnderNonZeroTopHeader` 与 `textInputBarShieldAlignsUnderNonZeroTopHeader`，覆盖非零顶栏偏移下 `.coordinateSpace(name: "chart")` 包裹所有 overlay），实得 2882 / uikit 234。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【专项修复：折线快速连点微滑吞点 + 草稿节点 11pt 紧致命中 + 静止免冗余 rebuild】total 2882→2891（+9），uikit 234→237（+3）：
#   新增 `GestureClassifiersTests`（+5：微滑恢复纯函数全边界）、`DrawingNodeGeometryTests`（+1：`polylineDraftTapHitRadius` 保持 11pt 而拖点保持 20pt）与 `ChartContainerDraftNodeDragTests`（+3 UIKit：快速连点混合微滑逐击落锚、真实平移/切周期/取消/非画线态不误恢复、15pt 紧凑落锚不吞点且 11pt 切焦点与 16pt 边缘拖点不退化），实得 2891 / uikit 237。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【画线交互三项体验升级：全端自动避让 + 画线态防误触切周期与草稿保护 + 宽屏/横屏紧凑归组与左右手切换 + iPad 竖屏贴边与旋转弹窗修复】total 2891→2906（+15），uikit 237→244（+7）：
#   新增 `TrainingLayoutMetricsTests`（+2）、`GestureClassifiersTests`（+2）、`PolylineDraftRouterTests`（+1）、`DrawingEditRouterTests`（+1）、`TrainingEnginePeriodPaneTests`（+1）、`DrawingInteractionUISourceGuardTests`（+1）与 UIKit（`DrawingBottomBarHeightTests` +2、`DrawingLayoutInvariantTests` +1、`DrawingLoupeIntegrationTests` +2、`DrawingTapHitShieldTests` +2），实得 2906 / uikit 244。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【手机端（iPhone）多周期双屏画线放大镜面积升级与 iPad 端完全一致】total 2906→2907（+1），uikit 244→245（+1）：
#   新增 UIKit 集成测试 `DrawingLoupeIntegrationTests.phoneDualPaneLoupeHostFillsFullOppositePanelAndRespectsSafeInsets`（+1），实得 2907 / uikit 245。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A1 · K 线 12 种多形态 + Heikin-Ashi 视觉/撮合隔离 + 全局设置预览】total 2910→2929（+19），uikit 246→247（+1）：
#   新增 `CandleGlyphStyleTests`（+5：含 +1 UIKit `UIKit 12 种 K 线形态与浅深双色渲染像素差异校验`）、`HeikinAshiIsolationTests`（+8）、`SettingsChartStyleViewTests`（+6）与 Persistence（由 host swift test 执行），实得 2929 / uikit 247。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A1b · 主图 7 种非柱状形态 + 副图 7 种去柱状形态引擎 + 主/副图联动实时预览】total 2929→2941（+12），uikit 247→249（+2）：
#   新增 `NonBarCandleGlyphStyleTests`（+5：含 +1 UIKit `UIKit 7 种非柱状形态在正常与极窄/单根/一字板边界均无崩溃且各异`）、`SubChartBarStyleTests`（+7：含 +1 UIKit `UIKit 7 种副图形态在 VOL 与 MACD 上渲染各自可区分且不遮挡 DIF/DEA 折线`）与 Persistence（由 host swift test 执行），实得 2941 / uikit 249。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A2 · 4 套主题皮肤全端语义色阶覆盖与零红绿泄露】total 2941→2947（+6），uikit 249→250（+1）：
#   新增 `StealthSkinTests`（+6：含 +1 UIKit `UIKit 19 主图 × 4 皮肤与 7 副图 × 4 皮肤渲染冒烟`）与 `ChartSkinPersistenceTests`（Persistence 由 host swift test 执行），实得 2947 / uikit 250。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A3 · 两档文案脱敏与局内快捷外观切换弹窗】total 2947→2957（+10），uikit 250→251（+1）：
#   新增 `DisplayTextSanitizerTests`（+5）、`TrainingAppearanceQuickSheetTests`（+5：含 +1 UIKit `UIKit 环境可构造弹窗且 KLineView 切换文案档位仅重绘而不丢失十字光标状态`）与 `CopySanitizationPersistenceTests`（Persistence 由 host swift test 执行），实得 2957 / uikit 251。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A4 · 多周期跨屏联动十字光标（文华/TV 标准方案 A）】total 2957→2988（+31），uikit 251→260（+9）：
#   新增 `CrosshairTimeAlignmentTests`（+10）、`CrosshairSyncRenderTests`（+12：含 +2 UIKit +5 host 旋转与过拖测试）、`CrosshairSyncIntegrationTests`（+9：含 +7 UIKit 含竖横屏切换与后置挂载重放），实得 2988 / uikit 260。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A5 · iPad 多宫格 1×1~3×3 布局内核、活跃红框与动态副图上限（D2b-1）+ 真机 Bugfix】total 2988→3026（+38），uikit 260→268（+8）：
#   新增 `MultiGridLayoutConfigTests`/`MultiGridCapacityTests`/`MultiGridSettingsPersistenceTests`/`TrainingEngineMultiGridTests`/`TrainingLayoutMetricsTests` host 测试（+30，Persistence 由 host swift test 执行）与 `MultiGridRenderAndSyncUIKitTests`（+8 UIKit），实得 3026 / uikit 268。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A6 · iPad 多宫格交互、自定义副图容量、智能放大镜、切周期手感动效与 9 屏性能/护盾收口（D2b-2）】total 3026→3069（+43），uikit 268→281（+13）：
#   新增 `MultiGridZoomStateTests`/`PadSubChartCapacityTests`/`DrawingLoupeMultiGridTests`/`PeriodSwipeMultiGridLayoutTests`/`DrawingStylePanelMultiGridDockTests`/`IndicatorLegendFusedTopBarTests`（以及 `PadSubChartCapacityPersistenceTests`，由 host swift test 执行）与 UIKit（`PeriodSwipeMultiGridUIKitTests` +4、`MultiGridPerfAndShieldUIKitTests` +7、`MultiGridRenderAndSyncUIKitTests` +2），实得 3069 / uikit 281。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A7 · 当日分时图与五日分时（P1-1a）】total 3069→3082（+13），uikit 281→285（+4）：
#   新增 `IntradayRenderBuilderTests`（+9：0 未来泄露、空基准周期早期分时、午休与 5 日分组、对称 Y 轴与 VWAP、3 分 80 槽与买卖标记、双向十字光标联动、暗色/伪装皮肤与脱敏、TrainingEngine 步进与周期切换失效、`t` 快捷键）与 `IntradayUIKitRenderTests`（+4 UIKit：全皮肤与紧凑光栅化、手势/画线/融合顶栏守卫、分时↔K线联动十字光标、单屏条/快速周期表/底栏脱敏与快捷键桥），实得 3082 / uikit 285。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 构建同步重裁。
#   【WP-A8 · VPVR 筹码分布（P1-1b）】total 3082→3114（+32），uikit 285→291（+6）：
#   新增 `VpvrCalculatorTests`（+23：以确定性 106-bit 有限精度模型替代旧平手容差，覆盖成交量守恒与多空/混合方向拆分、POC/VA70 严格比较、独立 Decimal 宽整数参考和与近 Int64.max 校验、有符号零/重复分数顺序不变性与边界域守卫，以及新增 R8.1a/R8.1b/R8.2/R8.3 回归测试、VPVRConfig 归一化与编解码、RenderStateBuilder 零未来泄露与分时互斥抑制）、`VpvrSkinAndCopyTests`（+3：4 皮肤色阶与 inkPaper 灰阶零红绿泄露、双档脱敏文案校验、单独启用 VPVR 使用模式无关中性摘要且不误标裸K）与 `VpvrUIKitRenderTests`（+6 UIKit：KLineView VPVR 光栅化与分时抑制、4 皮肤零红绿泄露、平价/窄小边界不越界、Coordinator RenderInputFingerprint 失效重绘、显式与轮播裸K隐藏并在退出后恢复 VPVR、启用与分档变更保持 PanelIndicatorCache 命中并重绘而主图指标变更仍未命中），实得 3114 / uikit 291（XCTest 128）。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 脱敏真实构建同步重裁并保留真实测试节点。
#   【WP-A9 · Presets】total 3114→3153（+39），uikit 291（不变）：
#   新增 39 条 Contracts 测试（+39 total / 0 UIKit），覆盖模型、计算、脱敏、填充态与编辑器恢复，实得 3153 / uikit 291（XCTest 128）。fixture 日志与结果包由证据保管另行生成。
#   【WP-A10 · ImmutableCache + Visual R1】total 3153→3158（+5），uikit 291→292（+1）：
#   新增 4 条 host Contracts 测试（`AppRouterTests` +2、`CacheManagementContentTests` +1、`TradeActionBarContentTests` +1，另有 3 条 M0.1 1.24→1.25 版本号替换净增 0）与 1 条 UIKit-gated 测试（`DrawingBottomBarHeightTests`：375pt TradeActionBar 等高，291→292），实得 3158 / uikit 292（XCTest 128）。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 脱敏真实构建同步重裁并保留真实测试节点。
#   【WP-A10-VersionedLedger】total 3158→3189（+31），uikit 292→294（+2）：
#   新增 29 条非 UIKit Contracts 测试与 2 条 UIKit-gated 测试（`SettlementRequestFingerprintTests` +1、`TrainingRecordClosingCashTests` +2、`LedgerKernelTests` +6、`LedgerKernelVerificationTests` +5、`TrainingEngineVersionedLedgerTests` +4、`ReviewLedgerV3Tests` +2、`HomeCorruptPendingRecoveryTests` +5 含 +1 UIKit、`SettlementAndUITruthfulnessTests` +6 含 +1 UIKit；另有 `ContractVersionTests`、`CycleFibTimeRulerIntegrationTests`、`SettlementContentTests` 共 3 条替换净增 0），实得 3189 / uikit 294（XCTest 128）。
#   【WP-A10-VersionedLedger + Visual R1–R3】total 3189→3210（+21；较 origin/main 3158 累计 +52），uikit 294→296（+2；较 origin/main 292 累计 +4）：
#   新增 19 条非 UIKit Contracts 测试与 2 条 UIKit-gated 净增测试（`DisplayTextSanitizerTests` +1、`DrawingBottomBarHeightTests` +1 UIKit、`HistoryActionSheetTests` +2 含 +1 UIKit、`HomeContentTests` +2、`HomeCorruptPendingRecoveryTests` +1、`PriceRangeTests` +2、`PriceTicksTests` +2、`ReviewControlBarTests` +1、`SettlementAndUITruthfulnessTests` +4 含 1 条 UIKit 替换净 +3、`SettlementContentTests` +1、`TimeTicksTests` +1、`TradeActionBarContentTests` +1、`TradeBoxContentTests` +1、`TrainingSessionLifecycleTests` +1、`TrainingTopBarPositionTierTests` +1），实得 3210 / uikit 296（XCTest 128）。
#   【WP-A10-VersionedLedger + Pre-PR R1 fix】total 3210→3211（+1；较 origin/main 3158 累计 +53），uikit 296（不变）：
#   新增 1 条非 UIKit Contracts 测试（`LedgerKernelTests` +1：`Finding 3 parity: 1e12 zero-commission 2e9 buy x2 -> 4e9 cumulative accepted, sell x2 settles 999_998_000_000.0, >Int32.max single op rejected`），实得 3211 / uikit 296（XCTest 128）。pass-main-current.log 与 all-passed.tests.json 已用本轮真 Mac Catalyst 脱敏冷构建同步重裁并保留真实测试节点。
out=$(env -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE bash "$GATE" "$FIX/pass-main-current.log" 2>&1)
got=$?
if [ "$got" -eq 0 ] && grep -qF "GATE PASS" <<<"$out" && grep -qF "Test run with 3211 tests" <<<"$out"; then
    echo "  ok   — 活基线覆盖：代表当前分支的真日志经活基线（uikit 296 / total 3211）→ GATE PASS 且回显 3211 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 活基线覆盖本该 GATE PASS 且回显 3211，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi

# C1 回归：xcodebuild 命令行回显本身就带 -only-testing:KlineTrainerContractsTests + 金丝雀文件名
# 也出现在 SwiftDriverJobDiscovery（任务规划，非真编译）行里——但整份日志没有一行 SwiftCompile、
# 没有一处 Tests/KlineTrainerContractsTests/ 源码路径。旧的裸字符串锚点会被这份日志骗过
# （GATE PASS），只有锚在源码路径上的 G6 才拦得住。
expect 1 echo-only-no-compile.log       "测试 target 根本没被编译" \
    "C1 回归：仅命令行回显 + 任务规划行，零 SwiftCompile 证据 → 必须由 G6 拦截"

# fail-closed 自动化回归（codex R4 finding 交付物 #3）：uikit-expected-tests.py 如果坏掉
# （空清单/非零退出），闸门绝不能把「没有期望项」误判成「全部通过」。用 UIKIT_EXPECTED_TESTS_SCRIPT
# 注入一个假的推导脚本，对 pass-ci-format.log（本该 GATE PASS 的真实成功日志）重跑一遍，
# 断言两种坏情况都必须 FAIL。
FAKE_EMPTY_SCRIPT="$FIX/../.fake-uikit-expected-empty-$$.py"
FAKE_CRASH_SCRIPT="$FIX/../.fake-uikit-expected-crash-$$.py"
printf '#!/usr/bin/env python3\n# 测试用：模拟推导脚本返回空清单但退出码 0\n' > "$FAKE_EMPTY_SCRIPT"
printf '#!/usr/bin/env python3\nimport sys\nprint("boom", file=sys.stderr)\nsys.exit(1)\n' > "$FAKE_CRASH_SCRIPT"

out=$(UIKIT_EXPECTED_TESTS_SCRIPT="$FAKE_EMPTY_SCRIPT" bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "UIKit-gated 测试清单推导为空" <<<"$out"; then
    echo "  ok   — fail-closed A：推导脚本空清单（退出码 0）→ 必须 FAIL，不能因'没有期望项'放行 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — fail-closed A：推导脚本空清单本该 FAIL 且报'推导为空'，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi

out=$(UIKIT_EXPECTED_TESTS_SCRIPT="$FAKE_CRASH_SCRIPT" bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "UIKit-gated 测试清单推导失败" <<<"$out"; then
    echo "  ok   — fail-closed B：推导脚本异常退出（exit=1）→ 必须 FAIL (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — fail-closed B：推导脚本异常退出本该 FAIL 且报'推导失败'，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -f "$FAKE_EMPTY_SCRIPT" "$FAKE_CRASH_SCRIPT"

# F5 fail-closed（codex R9 finding，2026-07-15）：期望清单里若有重复名，G8 的逐测试判据
# 会用同一行真实 'passed' 结果满足两次断言——一份结果顶替多个。用 UIKIT_EXPECTED_TESTS_SCRIPT
# 注入一个假的推导脚本，只输出三行、其中两行是同一个（合成、跟真实基线名无关的）名字，
# 对 pass-ci-format.log 重跑一遍：这个检测在遍历/grep 日志之前就该拦截，所以不需要这些
# 合成名字真的出现在日志里。
FAKE_DUP_SCRIPT="$FIX/../.fake-uikit-expected-dup-$$.py"
printf '#!/usr/bin/env python3\nprint("DupProbeTestA")\nprint("DupProbeTestA")\nprint("DupProbeTestB")\n' > "$FAKE_DUP_SCRIPT"

out=$(UIKIT_EXPECTED_TESTS_SCRIPT="$FAKE_DUP_SCRIPT" bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "UIKit-gated 期望测试清单里有重复名" <<<"$out" && grep -qF "DupProbeTestA" <<<"$out"; then
    echo "  ok   — fail-closed C（F5）：期望清单里有重复名 → 必须 FAIL 且点名重复的那个名字 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — fail-closed C（F5）：期望清单重复名本该 FAIL 且点名重复项，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -f "$FAKE_DUP_SCRIPT"

# F3 fail-closed（2026-07-15）：总用例数基线文件缺失/内容非法都必须让闸门 FAIL，不能
# 悄悄跳过下限判据。用 CATALYST_TOTAL_BASELINE_FILE 注入点指向一个不存在的文件，验证
# G7·基线 delta 分支会在"读基线"这一步就拦截，而不是在数字比较那步崩溃/放行。
out=$(CATALYST_TOTAL_BASELINE_FILE="$FIX/../.nonexistent-total-baseline-$$.txt" bash "$GATE" "$FIX/pass-new-scheme.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "总用例数基线文件不存在" <<<"$out"; then
    echo "  ok   — 总用例数基线文件缺失 → 必须 FAIL，不能 fail-open (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 总用例数基线文件缺失本该 FAIL 且报'基线文件不存在'，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi

# F6 fail-closed（2026-07-18）：活 total 基线文件存在但内容非整数（如被误写成空/文字/负号）
# 也必须 fail-closed，不能在算术比较那步崩溃或放行。现有 :421 只测了「文件缺失」，这里补
# 「内容非整数」这条既有 fail-closed 路径（catalyst-gate.sh:219-221）的回归。
NONINT_BASELINE="$FIX/../.noninteger-total-baseline-$$.txt"
printf 'abc\n' > "$NONINT_BASELINE"
out=$(CATALYST_TOTAL_BASELINE_FILE="$NONINT_BASELINE" bash "$GATE" "$FIX/pass-new-scheme.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "不是合法整数" <<<"$out"; then
    echo "  ok   — 活 total 基线内容非整数 → 必须 fail-closed，不能放行 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 活 total 基线非整数本该 FAIL 且报'不是合法整数'，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -f "$NONINT_BASELINE"

# 未归属 @Test 检测（2026-07-14，解析器盲区 finding 的自动化回归）：uikit-expected-tests.py
# 此前只能解析它「认识」的两种 @Test 写法——任何不认识的形式（如带 arguments 的参数化
# @Test(arguments:)）会被两个解析正则都跳过，测试悄悄从期望清单里消失，脚本仍退出 0、
# 闸门看起来在守门实则漏判。根治：脚本新增「@Test 属性出现次数」与「实际解析出名字数」
# 的核对，两个数字对不上就非零退出并点名文件/行。
#
# 本回归不能只测一个手搓的 stub 消息字符串（那样只验证 catalyst-gate.sh 认字符串，
# 不验证 uikit-expected-tests.py 真的检测到了）——必须让*真实脚本*对着一份*真实*、独立于
# 当前源码的 fixture 源码树跑一遍。做法：把 uikit-expected-tests.py 复制到一棵临时目录树
# 的 `.github/scripts/` 下（脚本用 `pathlib(__file__).parents[2]` 定位仓库根，跟着复制体
# 一起走，天然指向临时树而不是真仓库），临时树里放一个 UIKit-gated 区块内含一个
# `@Test(arguments:)` 参数化写法的最小 fixture 文件，验证：
#   (a) 脚本自身对这份 fixture 非零退出，且 stderr 点名 fixture 文件路径与行号；
#   (b) 把这个「会失败」的脚本通过 UIKIT_EXPECTED_TESTS_SCRIPT 接到 catalyst-gate.sh 上，
#       对一份本该 GATE PASS 的真实成功日志（pass-ci-format.log）重跑一遍，必须 GATE FAIL。
echo
echo "未归属 @Test 检测（解析器盲区 fail-closed 防线）："
UNATTR_ROOT="$FIX/../.unattributed-test-fixture-$$"
rm -rf "$UNATTR_ROOT" 2>/dev/null || true
mkdir -p "$UNATTR_ROOT/.github/scripts" "$UNATTR_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests"
cp "$DIR/uikit-expected-tests.py" "$UNATTR_ROOT/.github/scripts/uikit-expected-tests.py"
cat > "$UNATTR_ROOT/ios/Contracts/Tests/KlineTrainerContractsTests/UnattributedFixtureTests.swift" <<'SWIFTEOF'
#if canImport(UIKit)
import Testing

struct UnattributedFixtureTests {
    @Test(arguments: [1, 2]) func paramTest(x: Int) {}
}
#endif
SWIFTEOF

out=$(python3 "$UNATTR_ROOT/.github/scripts/uikit-expected-tests.py" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "检测到无法解析出测试名的 @Test 属性" <<<"$out" \
    && grep -qF "UnattributedFixtureTests.swift:5" <<<"$out"; then
    echo "  ok   — (a) uikit-expected-tests.py 对参数化 @Test(arguments:) 非零退出，且点名 fixture 文件:行 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — (a) 未归属 @Test 检测本该非零退出且点名文件:行，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi

out=$(UIKIT_EXPECTED_TESTS_SCRIPT="$UNATTR_ROOT/.github/scripts/uikit-expected-tests.py" bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "检测到无法解析出测试名的 @Test 属性" <<<"$out"; then
    echo "  ok   — (b) 未归属 @Test 推导失败经 UIKIT_EXPECTED_TESTS_SCRIPT 接入 catalyst-gate.sh → 本该 GATE PASS 的日志也必须 GATE FAIL (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — (b) 未归属 @Test 推导失败本该让闸门 GATE FAIL，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -rf "$UNATTR_ROOT" 2>/dev/null || true

# F1（high，2026-07-14，codex R5 finding）：旧实现用 here-string（`<<<`）把 G8 逐测试判据
# 的期望清单喂给循环——bash 用 here-string 会在 TMPDIR 下建临时文件，若 TMPDIR 不可写/满，
# 建临时文件失败，循环体一次都不执行，脚本却会不动声色地往下走完剩余判据、报 GATE PASS
# （fail-open，codex 在只读沙箱里用这个手法实测复现："cannot create temp file for here
# document" 后 exit 0）。根治后改用显式临时文件 + mktemp/写入失败立刻 fail-closed，外加
# 一道独立计数断言（实际执行次数 != 期望条数就拦）。下面把 TMPDIR 指到一个不存在的目录，
# 逼显式 mktemp 失败，验证新实现会在"建清单临时文件"这一步就 fail-closed，而不是像旧版
# 一样悄悄放行（注意：裸 `mktemp` 在本机 macOS/BSD 上会无视 TMPDIR，所以 catalyst-gate.sh
# 改成了显式模板 `mktemp "${TMPDIR:-/tmp}/....XXXXXX"`——这道回归同时验证了这一点）。
echo
echo "F1（codex R5）：TMPDIR 不可写 → G8 逐测试判据必须 fail-closed，不能 fail-open："
BROKEN_TMPDIR="$FIX/../.nonexistent-tmpdir-for-f1-regression-$$"
rm -rf "$BROKEN_TMPDIR" 2>/dev/null || true
out=$(TMPDIR="$BROKEN_TMPDIR" bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
got=$?
if [ "$got" -eq 1 ] && grep -qF "无法创建临时文件写入 UIKit-gated 期望测试清单" <<<"$out"; then
    echo "  ok   — TMPDIR 指向不存在目录（模拟 TMPDIR 不可写）→ 必须 FAIL，不能 fail-open (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — TMPDIR 不可写本该 FAIL 且报'无法创建临时文件'，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi
rm -rf "$BROKEN_TMPDIR" 2>/dev/null || true

# F1 结构性回归：防止未来有人把实现改回有 fail-open 隐患的 here-string 写法而没人发现。
#
# ⚠️ 必须**先剔掉注释行**再扫（2026-10-13）：这条守卫是按**文本**找被禁的写法，
#    而闸门里有一段注释**引用了**这个写法的字面量来解释「为什么禁它」——
#    不剔注释的话，守卫会命中那句解释文字、报一个假红。
#    （我这次就真踩了：补完说明注释后它立刻变红，而代码一个字没改。
#     本仓 feedback_source_guard_text_source_discipline：守卫读哪份文本本身就是判据的一部分。）
#    只剔「整行是注释」的行；`代码 ... # 尾注释` 这种行照样会被扫到。
if sed -e 's/^[[:space:]]*#.*$//' "$GATE" | grep -qE '<<<[[:space:]]*"\$UIKIT_EXPECTED_TESTS"'; then
    echo "  FAIL — 结构性回归：catalyst-gate.sh 又出现了 here-string 喂 UIKIT_EXPECTED_TESTS 的写法"
    FAILED=$((FAILED + 1))
else
    echo "  ok   — 结构性回归：catalyst-gate.sh 不再用 here-string 喂 G8 逐测试循环"
    PASSED=$((PASSED + 1))
fi

# F1 计数回归：正常路径下"实际执行次数 == 期望条数（冻结清单 28 条）"必须放行——
# 防止计数断言本身有 off-by-one 之类的 bug 而把正常路径也拦掉。
out=$(bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
got=$?
if [ "$got" -eq 0 ] && grep -qF "GATE PASS" <<<"$out"; then
    echo "  ok   — 正常路径计数 == 28（冻结清单条数）→ PASS，不被新增的计数断言误伤 (exit=$got)"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 正常路径本该 PASS，实得 exit=$got, out=$out"
    FAILED=$((FAILED + 1))
fi

# ── M8/M9（2026-10-07）：结构化结果取数的 fail-closed 四档 ──
# 背景：G8 改读 xcresult 结构化结果（spec 2026-10-06 §3）。取数这一步有四种坏情况，
# 每一种都必须 FAIL，⛔ 不许因为"拿不到数据"就放行——那正是本仓最常踩的 fail-open。
# 注入缝沿用本文件上方 UIKIT_EXPECTED_TESTS_SCRIPT 的同款模式（环境变量 + 默认值）。
RT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/catalyst-gate-rt.XXXXXX")"
RT_CRASH="$RT_DIR/crash.sh";   printf '#!/usr/bin/env bash\necho "boom" >&2\nexit 1\n'            > "$RT_CRASH"
RT_EMPTY="$RT_DIR/empty.sh";   printf '#!/usr/bin/env bash\nexit 0\n'                             > "$RT_EMPTY"
RT_BADJSON="$RT_DIR/bad.sh";   printf '#!/usr/bin/env bash\necho "not json at all {{{"\n'         > "$RT_BADJSON"
RT_NONODE="$RT_DIR/nonode.sh"; printf '#!/usr/bin/env bash\necho %s\n' "'{\"testNodes\":[]}'"     > "$RT_NONODE"
chmod +x "$RT_CRASH" "$RT_EMPTY" "$RT_BADJSON" "$RT_NONODE"

rt_case() {  # rt_case <脚本> <期望专属子串> <说明>
    local script="$1" match="$2" desc="$3" out got
    out=$(CATALYST_RESULT_TESTS_SCRIPT="$script" bash "$GATE" "$FIX/pass-ci-format.log" 2>&1)
    got=$?
    if [ "$got" -eq 1 ] && grep -qF -- "$match" <<<"$out"; then
        echo "  ok   — $desc (exit=$got)"
        PASSED=$((PASSED + 1))
    else
        echo "  FAIL — $desc (期望 exit=1 且输出含 \"$match\"，实得 exit=$got)"
        FAILED=$((FAILED + 1))
    fi
}

rt_case "$RT_CRASH"   "结构化结果取数失败"           "M8a fail-closed：取数脚本非零退出 → 必须 FAIL，不能当成'没有数据所以放行'"
rt_case "$RT_EMPTY"   "结构化结果为空"               "M8b fail-closed：取数脚本输出为空 → 必须 FAIL"
rt_case "$RT_BADJSON" "结构化结果解析失败"           "M8c fail-closed：输出不是合法 JSON → 必须 FAIL"
rt_case "$RT_NONODE"  "结构化结果里没有任何测试节点" "M9 fail-closed：JSON 合法但零个 Test Case 节点 → 门是空的，必须 FAIL"

rm -rf "$RT_DIR"

# ── M1/M2/M3/M5/M6/M7（2026-10-07）：G8 改读结构化结果后的判别力矩阵 ──
# spec 2026-10-06 §6。每档都必须红在 **G8 专属** 的失败信息上（点名具体测试），
# ⛔ 不许只看退出码——本文件开头的「教训 2」就是为此。
G8_TARGET='§5.3 #14 drawDrawings with empty list calls no render'
MX_DIR="$(mktemp -d "${TMPDIR:-/tmp}/catalyst-gate-mx.XXXXXX")"

# 按需从共享样本派生变体：删节点 / 改 result。变体由**真实样本**派生，⛔ 不手造节点。
#
# ⚠️ 这里必须**递归**找节点，⛔ 不许写 `d["testNodes"][0]["children"][0]["children"]`。
# 2026-10-13 对抗性评审 B1：原先那种硬编码路径只在「把套件层拍平」的假树上成立。
# 真包是四层（Test Plan → Unit test bundle → Test Suite 234 → Test Case 2054），
# 而且有 20 条 Test Case **直挂 bundle**（不在任何套件下）—— 两种深度同时存在。
# 样本改成真实树形后，硬编码路径会取到套件节点而不是用例节点，变异会悄悄落在错的地方。
mx_variant() {  # mx_variant <out.json> <mode: drop|result> <目标名> [新 result]
    python3 - "$FIX/all-passed.tests.json" "$1" "$2" "$3" "${4:-}" <<'PY'
import json, sys
src, dst, mode, target, newres = sys.argv[1:6]
d = json.load(open(src))

def is_case(n, name=None):
    return (isinstance(n, dict) and n.get("nodeType") == "Test Case"
            and (name is None or n.get("name") == name))

def count(node):
    n = 1 if is_case(node, target) else 0
    if isinstance(node, dict):
        for v in node.values(): n += count(v)
    elif isinstance(node, list):
        for v in node: n += count(v)
    return n

before = count(d)
assert before == 1, f"目标用例在样本里出现 {before} 次（应为 1）：{target}"

def walk(node):
    if isinstance(node, dict):
        if isinstance(node.get("children"), list):
            node["children"] = [c for c in node["children"] if not is_case(c, target)] \
                               if mode == "drop" else node["children"]
            for c in node["children"]:
                if mode == "result" and is_case(c, target):
                    c["result"] = newres
        for v in node.values(): walk(v)
    elif isinstance(node, list):
        for v in node: walk(v)

walk(d)
after = count(d)
if mode == "drop":
    assert after == 0, f"drop 没生效（目标仍在 {after} 处）"
else:
    assert after == 1, "result 模式不该删掉节点"
    found = []
    def chk(n):
        if is_case(n, target): found.append(n.get("result"))
        if isinstance(n, dict):
            for v in n.values(): chk(v)
        elif isinstance(n, list):
            for v in n: chk(v)
    chk(d)
    assert found == [newres], f"result 没改上: {found}"
json.dump(d, open(dst, "w"), ensure_ascii=False)
PY
}

mx_stub() {  # mx_stub <out.sh> <json>
    printf '#!/usr/bin/env bash\nexec cat %q\n' "$2" > "$1"
    chmod +x "$1"
}

mx_case() {  # mx_case <json> <log> <期望退出码> <期望专属子串> <说明>
    local json="$1" log="$2" want="$3" match="$4" desc="$5" stub out got
    stub="$MX_DIR/stub-$RANDOM.sh"; mx_stub "$stub" "$json"
    out=$(CATALYST_RESULT_TESTS_SCRIPT="$stub" bash "$GATE" "$FIX/$log" 2>&1)
    got=$?
    if [ "$got" -eq "$want" ] && { [ -z "$match" ] || grep -qF -- "$match" <<<"$out"; }; then
        echo "  ok   — $desc (exit=$got)"
        PASSED=$((PASSED + 1))
    else
        echo "  FAIL — $desc (期望 exit=$want${match:+ 且含 \"$match\"}，实得 exit=$got)"
        # 把闸门原话打出来：退出码对不上时，必须看得见红在**哪一条**判据，
        # 否则「别的判据碰巧也拦下了它」会被当成本档通过/失败（归因必须单独核）。
        echo "         闸门末行: $(tail -1 <<<"$out")"
        FAILED=$((FAILED + 1))
    fi
}

mx_variant "$MX_DIR/m1.json"  drop   "$G8_TARGET"
mx_variant "$MX_DIR/m2.json"  result "$G8_TARGET" Failed
mx_variant "$MX_DIR/m3.json"  result "$G8_TARGET" Flaky
mx_variant "$MX_DIR/m3b.json" result "$G8_TARGET" Skipped

mx_case "$MX_DIR/m1.json" pass-ci-format.log 1 "$G8_TARGET" \
    "M1：结构化结果里缺该 baseline 测试的节点 → G8 必须 FAIL 并点名"
mx_case "$MX_DIR/m2.json" pass-ci-format.log 1 "$G8_TARGET" \
    "M2：节点在但 result=Failed → G8 必须 FAIL 并点名"
mx_case "$MX_DIR/m3.json" pass-ci-format.log 1 "$G8_TARGET" \
    "M3：节点在但 result 是**未知取值** Flaky → 白名单必须 FAIL（⛔ 不许'不等于 Failed 就放行'）"
# M3b（2026-10-13 对抗性评审非阻断③）：`Skipped` 这个取值要单独一档。
# 它恰好是 G8 存在理由里点名的那个场景（见 catalyst-gate.sh 的 G8 注：
# 「不是编译了但被跳过」）。实测：把白名单放宽成 `in ("Passed","Skipped")`
# 之前，测试台 **零档被杀** —— M3 只钉住了「未知取值」这一类，钉不住这个**具名**取值。
mx_case "$MX_DIR/m3b.json" pass-ci-format.log 1 "$G8_TARGET" \
    "M3b：节点在但 result=Skipped（编译了却被跳过，正是 G8 要防的场景）→ 必须 FAIL 并点名"

# M5a/M5b：防伪造。stdout-spoof.log 里有一条没有 ✔ 前缀的**伪造**通过文本。
# 两档方向相反，缺一不可（spec §6.1 / codex spec-R2）：
mx_case "$MX_DIR/m1.json" stdout-spoof.log 1 "$G8_TARGET" \
    "M5a：节点被删 + stdout 伪造该测试的通过行 → 必须 FAIL（stdout 冒充不了未执行的测试）"
mx_case "$FIX/all-passed.tests.json" stdout-spoof.log 0 "" \
    "M5b 对照：节点在且 Passed + 同一条伪造 stdout → 必须 PASS（游离 stdout 不造成假红）"

# M6/M7：本片要治的那个病，以及"别治过头"。
mx_case "$FIX/all-passed.tests.json" uikit-tick-escaped.log 0 "" \
    "M6：baseline 某条的 ✔ 行被八进制转义（真日志定点改写）→ 必须 PASS（假红已治）"
mx_case "$FIX/all-passed.tests.json" uikit-started-escaped.log 0 "" \
    "M7：转义落在不参与匹配的 ◇ started 行 → 必须 PASS（⛔ 别把'有转义'本身当违规）"

mx_case "$FIX/superstring-name.tests.json" pass-ci-format.log 1 "$G8_TARGET" \
    "M10：结果里只有该测试名的**超串**（'…no render AND MORE STUFF'）→ 必须 FAIL（判据要整行相等，⛔ 子串匹配会放行）"

# G7 仍读文本汇总行（spec §4.1 的机械化版本）：结构化结果里只有 28 个节点，
# 而文本汇总行说 1407（在冻结基线 1407±30 内）。G7 读文本 ⇒ GATE PASS。
# 有人把 G7 改成数结构化节点 ⇒ 28 远低于下限 ⇒ 这一档立刻变红 = 红旗。
# R5 闭合（2026-10-11）：函数形式（末尾 "()"）的测试名，结构化 name 与期望清单逐字相同。
# 交付时全树没有函数形式的 UIKit-gated 测试 ⇒ 原本只能记成残留。实测真包发现 2054 个节点里
# 有 495 个是函数形式（源码 `@Test func 名字()`、文本日志印作 `✔ Test 名字() passed after`、
# 结构化 name 就是 `名字()`），于是把那个节点**原样搬进** fixture，正反两档钉死。
# ⇒ 将来真有人加一条函数形式的 UIKit-gated 测试，这两档已经覆盖了它。
mx_case_with_list() {  # mx_case_with_list <清单脚本> <json> <log> <期望退出码> <期望子串> <说明>
    local list="$1" json="$2" log="$3" want="$4" match="$5" desc="$6" stub out got
    stub="$MX_DIR/stub-list-$RANDOM.sh"; mx_stub "$stub" "$json"
    out=$(UIKIT_EXPECTED_TESTS_SCRIPT="$list" CATALYST_RESULT_TESTS_SCRIPT="$stub" bash "$GATE" "$FIX/$log" 2>&1)
    got=$?
    if [ "$got" -eq "$want" ] && { [ -z "$match" ] || grep -qF -- "$match" <<<"$out"; }; then
        echo "  ok   — $desc (exit=$got)"
        PASSED=$((PASSED + 1))
    else
        echo "  FAIL — $desc (期望 exit=$want${match:+ 且含 \"$match\"}，实得 exit=$got)"
        echo "         闸门末行: $(tail -1 <<<"$out")"
        FAILED=$((FAILED + 1))
    fi
}

FUNCFORM='g3_replayBaseline_captures_all_include_defaultStyle()'
mx_case_with_list "$FIX/uikit-expected-tests-frozen-plus-funcform.py" \
    "$FIX/frozen-28-plus-funcform.tests.json" pass-ci-format.log 0 "" \
    "R5 正向：期望清单含一条**函数形式**的测试，结构化结果里有同名 Passed 节点 → 必须 PASS（逐字相等对两种写法都成立）"
mx_case_with_list "$FIX/uikit-expected-tests-frozen-plus-funcform.py" \
    "$FIX/only-frozen-28.tests.json" pass-ci-format.log 1 "$FUNCFORM" \
    "R5 反向：同一清单，但结构化结果里**没有**那条函数形式 → 必须 FAIL 并点名它（⛔ 别因为带括号就匹配不上还放行）"

mx_case "$FIX/only-frozen-28.tests.json" pass-ci-format.log 0 "" \
    "G7 仍读文本汇总行：结构化只有 28 个节点、文本说 1407 → 必须 PASS（⛔ G7 刻意不迁移）"

# B1（2026-10-13 对抗性评审，已复现）：钉死 `nodeType == "Test Case"` 这条过滤器。
# 它防的是闸门自己头注释记过的那个**历史上真被利用过的假绿**：只看「套件报告通过」
# 不能证明套件里每个测试都跑了 —— 删掉套件内某个测试，套件照样 passed。
#
# ⚠️ 为什么本片之前没测到它：我造的 6 份样本把生产的套件层**整层拍平**了
#    （样本 0 个 Test Suite vs 真包 234 个），样本世界里不存在需要被滤掉的节点
#    ⇒ 把过滤器整条改宽，测试台仍然全绿、零档被杀（实测）。
#    现在样本已按真实四层树形重建，这一档用「同名套件顶替被删的测试」直接打那条过滤器。
# 样本里那个套件节点是从真包的 DrawDrawingsDispatchTests **原样复制**后只改 name/children，
# ⛔ 不手造字段（本仓 feedback_fixtures_must_match_production_format）。
mx_case_with_list "$FIX/uikit-expected-tests-frozen.py" \
    "$FIX/suite-name-collision.tests.json" pass-ci-format.log 1 "$G8_TARGET" \
    "B1：目标测试的节点被删、换成一个**同名的 Test Suite**（result=Passed）→ 必须 FAIL 并点名（⛔ 套件级通过不等于套件里每个测试都跑了）"

rm -rf "$MX_DIR"

# 元测试：钉住 fixture 配对规则本身（从 Task 3 挪来）。
# 共享样本会把本该缺失的节点补回来 ⇒ 凡断言「UIKit-gated 测试未执行」的档位
# **必须**有专属 .tests.json，否则正确实现反而让它通过。靠人记得会漂，这里机械钉住。
# 取数三条讲究（内部评审 Important #3，2026-10-12，已独立复现）：
#   ① ⛔ 不猜文件名的字符类。旧写法用 `[a-z0-9.-]+\.log`，带下划线或大写的
#      fixture 名**一个都扫不到** ⇒ 安全网比它自称的窄（实测 `some_new_fixture.log`
#      与 `NewFixture.log` 都漏）。而单纯放宽字符类会让它匹配到本段**自己**那行，
#      于是改成「行首是 expect + 取第 3 个字段」，不做字符类假设。
#   ② 先把反斜杠续行接起来：expect 调用常跨物理行，不接的话跨行那条扫不到。
#   ③ 扫到 0 个就判红。这是一条「报 0 违反」的检查，必须先能报非 0 ——
#      今天至少有 2 个这样的档位，扫出 0 只可能是取数本身坏了（本仓假绿家族头号形状）。
MISSING_PAIR=""
PAIR_SCANNED=0
while IFS= read -r f; do
    [ -z "$f" ] && continue
    PAIR_SCANNED=$((PAIR_SCANNED + 1))
    [ -f "$FIX/${f%.log}.tests.json" ] || MISSING_PAIR="$MISSING_PAIR $f"
done < <(sed -e ':a' -e '/\\$/{N;s/\\\n//;ba' -e '}' "$0" \
         | awk '/^expect /&&/"UIKit-gated 测试未执行/{print $3}' | sort -u)
if [ "$PAIR_SCANNED" -eq 0 ]; then
    echo "  FAIL — 元测试：一个断言「UIKit-gated 测试未执行」的 fixture 都没扫到 —— 取数坏了（它本该至少扫到 2 个），这条检查此刻没有判别力"
    FAILED=$((FAILED + 1))
elif [ -z "$MISSING_PAIR" ]; then
    echo "  ok   — 元测试：扫到 ${PAIR_SCANNED} 个断言「UIKit-gated 测试未执行」的 fixture，每个都有专属 .tests.json"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 元测试：这些 fixture 缺专属 .tests.json（共享样本会把节点补回来 → 它们会假绿）：$MISSING_PAIR"
    FAILED=$((FAILED + 1))
fi

# 结构性回归：G8 不得退回读 stdout 文本。
if grep -qE 'match_str=.*✔ Test' "$GATE"; then
    echo "  FAIL — 结构性回归：catalyst-gate.sh 的 G8 又出现了 '✔ Test … passed after' 文本匹配"
    FAILED=$((FAILED + 1))
else
    echo "  ok   — 结构性回归：G8 不再用 '✔ Test … passed after' 文本匹配（改读结构化结果）"
    PASSED=$((PASSED + 1))
fi

# 结构性守卫（2026-10-12）：禁止 `$VAR` 紧跟非 ASCII 字符。
# 这个仓的脚本提示语全是中文，而 bash 会把紧跟在 `$VAR` 后面的多字节字节
# **吃进变量名**，于是 `set -u` 下直接 "unbound variable" 崩在那一行。
# 本片里我连犯三次（判别力脚本两次、临时实验脚本一次），每次都是在**修完别处之后
# 新写的那几行**里复发 ⇒ 靠记性拦不住，必须机械钉住。
# 解法是写 `${VAR}`（花括号把名字括起来）。
DOLLAR_HITS=$(python3 - "$DIR" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
bad = []
for f in sorted(root.rglob("*.sh")):   # rglob：连 fixtures/ 下的脚本一起扫（非阻断⑤）
    for i, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
        if re.search(r'\$[A-Za-z_][A-Za-z0-9_]*(?=[^\x00-\x7F])', line):
            bad.append(f"{f.name}:{i}  {line.strip()[:90]}")
print("\n".join(bad))
PY
)
if [ -z "$DOLLAR_HITS" ]; then
    echo "  ok   — 结构性守卫：没有 '\$VAR 紧跟非 ASCII 字符' 的写法（bash 会把多字节字节吃进变量名 → unbound variable）"
    PASSED=$((PASSED + 1))
else
    echo "  FAIL — 结构性守卫：以下位置 \$VAR 紧跟非 ASCII 字符，运行到那行会崩（改写成 \${VAR}）："
    printf '%s\n' "$DOLLAR_HITS" | sed 's/^/           /'
    FAILED=$((FAILED + 1))
fi

echo "结果：$PASSED 通过，$FAILED 失败"
[ "$FAILED" -eq 0 ]
