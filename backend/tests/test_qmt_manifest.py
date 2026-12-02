"""QMT 4b S2：fetch_manifest.json 的结构、读侧闭合校验与生命周期。

Spec: docs/superpowers/specs/2026-07-27-qmt-plan4b-fetch-design.md §4.4 + §4.5
（含文末「S2 实施轮」的五条更正 S2-F1~F5）。

⚠️ 本文件全部测试跑在 tmp_path 或纯内存，零 DB、零网络、零真实挂载点。
"""
from __future__ import annotations

import copy

import pytest

from qmt_manifest import (
    MANIFEST_VERSION,
    MANIFEST_NAME,
    MARKETS,
    PERIODS,
    REQUIRED_KEYS,
    STOPPED_REASONS,
    FATAL_KINDS,
    REASONS_REQUIRING_FATAL,
    VERIFICATION_LEVELS,
    LIFECYCLE_KEYS,
    ManifestInvalidError,
    ManifestVersionError,
)


def test_constants_have_the_exact_spec_values():
    """外延写死的枚举必须逐字等于 spec，不多不少。

    判别力：任一枚举漏一个值或多一个值，本条必红。spec 反复栽在
    「新错误码没进任何枚举」（R89 自查补抓到 staging_path_escape 出现 4 次
    却不属于任何枚举）。
    """
    assert MANIFEST_VERSION == 2
    assert MANIFEST_NAME == "fetch_manifest.json"
    assert MARKETS == ("SH", "SZ", "BJ")
    assert PERIODS == ("1m", "daily")
    assert set(STOPPED_REASONS) == {
        "max_bytes", "source_path_escape",
        "staging_path_escape", "staging_recheck_failed",
    }
    assert set(FATAL_KINDS) == {"source_path_escape", "staging_path_escape"}
    assert set(REASONS_REQUIRING_FATAL) == {
        "source_path_escape", "staging_path_escape", "staging_recheck_failed",
    }
    assert set(VERIFICATION_LEVELS) == {"snapshot", "full", "partial"}
    assert set(LIFECYCLE_KEYS) == {
        "stopped_reason", "stopped_reason_secondary", "fetch_fatal_error",
    }


def test_required_keys_is_the_exact_ten_and_excludes_top_level_universe():
    """必需键外延写死，且**顶层没有 universe**（spec S2-F3）。

    判别力：把 "universe" 加回去，本条必红——而照原 spec 实现正是加了它，
    后果是本工具诚实产出的每一份 manifest 都被自己的读侧判非法。
    """
    assert set(REQUIRED_KEYS) == {
        "manifest_version", "seed", "source_snapshot", "source_mount",
        "pool_order", "cursor", "files", "staged_export_log",
        "source_verification", "source_verification_evidence",
        "committed_bytes",
    }
    assert len(REQUIRED_KEYS) == 11
    assert "universe" not in REQUIRED_KEYS


def test_version_error_is_not_an_invalid_error():
    """两族异常必须可区分（spec O2-F8）：一个是「换 staging」，
    一个是「换工具版本」，混成一句话会让操作者无路可走。

    判别力：把 ManifestVersionError 写成 ManifestInvalidError 的子类，本条必红。
    """
    assert not issubclass(ManifestVersionError, ManifestInvalidError)
    assert not issubclass(ManifestInvalidError, ManifestVersionError)


def test_version_error_carries_kind_and_actionable_guidance():
    older = ManifestVersionError(kind="older", found=0, expected=2)
    newer = ManifestVersionError(kind="newer", found=99, expected=2)
    assert older.kind == "older" and older.found == 0 and older.expected == 2
    assert newer.kind == "newer"
    # 指引必须不同，且都是操作者能照做的动作
    assert older.guidance != newer.guidance
    assert "换新 staging" in older.guidance
    assert "更新版本" in newer.guidance


def test_invalid_error_carries_a_detail_string():
    e = ManifestInvalidError("缺少必需字段 seed")
    assert "seed" in str(e)


def test_every_invalid_error_carries_actionable_guidance():
    """⭐ 不变量：**任何**一条「账本坏了」的拒绝，字符串里都必须带动作指引。

    本模块有 90 个拒绝点，逐点检查那句话写没写是不可能的纪律——
    把指引提到异常类里统一追加，这条不变量就成了结构上不可违反的东西。
    （本片被评审提了三次「只说哪里不对、没说该怎么办」，根因即在此。）

    判别力：把 GUIDANCE 的追加去掉（`super().__init__(detail)`），本条必红。
    """
    e = ManifestInvalidError("随便什么细节")
    assert "随便什么细节" in str(e)          # 「哪里不对」还在
    assert "该怎么办" in str(e)              # 「该怎么办」被统一追加
    assert "换一个新的 staging" in str(e)    # 且是可执行的动作，不是空话


def test_invalid_error_keeps_the_raw_detail_separately():
    """`detail` 保留未经追加的原文，便于精确断言与日志分级。"""
    e = ManifestInvalidError("缺少必需字段 'seed'")
    assert e.detail == "缺少必需字段 'seed'"


def test_invalid_error_survives_a_serialization_round_trip():
    """⭐ 指引只能出现一次——哪怕异常被序列化后重建。

    上一轮把指引拼进了 `args`，而反序列化用 `cls(*args)` 重建 → 指引被追加两遍
    （2026-08-25 控制者实测确认）。改为 `args` 保持原文、`__str__` 负责追加之后，
    往返才幂等。4c 将来可能跨进程传这个异常。

    判别力：把 `super().__init__(detail)` 改回拼接串，本条必红。
    """
    import pickle
    e = ManifestInvalidError("缺少必需字段 'seed'")
    back = pickle.loads(pickle.dumps(e))
    assert str(back).count("该怎么办") == 1
    assert back.detail == "缺少必需字段 'seed'"
    assert str(back) == str(e)


from qmt_manifest import check_version


def test_check_version_accepts_current():
    """正向放行档。"""
    assert check_version({"manifest_version": 2}) == 2


def test_check_version_missing_is_treated_as_zero_and_reported_as_older():
    """缺失视为 0，走「低于」档（O4-F10：原文只写了「低于」一档，
    「大于」与「缺失」只在 §5 出现过）。"""
    with pytest.raises(ManifestVersionError) as ei:
        check_version({})
    assert ei.value.kind == "older"
    assert ei.value.found == 0
    assert ei.value.expected == 2


def test_check_version_older_and_newer_are_distinct_kinds():
    for v in (0, 1):
        with pytest.raises(ManifestVersionError) as older:
            check_version({"manifest_version": v})
        assert older.value.kind == "older"
        assert older.value.found == v
        assert older.value.expected == 2

    with pytest.raises(ManifestVersionError) as newer:
        check_version({"manifest_version": 3})
    assert newer.value.kind == "newer"
    assert newer.value.found == 3
    assert newer.value.expected == 2


def test_check_version_rejects_non_dict_as_invalid_not_version():
    """根本不是对象 → 形状非法，**不是**版本问题。"""
    for bad in ([], "x", 3, None):
        with pytest.raises(ManifestInvalidError):
            check_version(bad)


def test_check_version_rejects_non_int_version_as_invalid():
    """版本号存在但不是整数 → 形状非法。

    ⚠️ bool 是 int 的子类：True 必须被拒，否则 {"manifest_version": True}
    会被当成版本 1 放行。
    """
    for bad in ("1", 1.0, True, None, [1]):
        with pytest.raises(ManifestInvalidError):
            check_version({"manifest_version": bad})


def test_check_version_ignores_everything_but_the_version():
    """一份**只有版本号、别的全没有**的输入，`check_version` 也必须只看版本
    ——它不该顺手去查形状（那是 `validate_manifest` 的活）。

    ⚠️ **本条测不到「先版本后形状」的次序**（2026-08-25 控制者归因自查）：
    次序是 `validate_manifest` 内部两步的先后，而它到 Task 5 才存在。
    真正的次序钉是 Task 5 的 `test_validate_manifest_reports_version_before_shape`。
    判别力：`raw > MANIFEST_VERSION` 那一支短路掉，本条必红（已变异证实）。
    """
    with pytest.raises(ManifestVersionError) as ei:
        check_version({"manifest_version": 99})       # 只有版本号，别的全没有
    assert ei.value.kind == "newer"


import hashlib
import json as _json

from qmt_manifest import aggregate_sha256, manifest_members


def test_aggregate_sha256_is_the_exact_frozen_serialization():
    """算法逐字写死（S2-F4）：按相对路径升序 → JSON（中文不转义、分隔符无空格）
    → UTF-8 → sha256。

    判别力：ensure_ascii、separators、排序、UTF-8 任一改动，本条必红。
    这四个都是**判据的一部分**——周期目录名是中文，ensure_ascii 的两个取值
    会产出完全不同的字节。
    """
    members = [
        ("日K线_前复权/000001.SZ_平安银行_日K线_前复权.csv", "b" * 64),
        ("1分钟K线_前复权/000001.SZ_平安银行_1分钟K线_前复权.csv", "a" * 64),
    ]
    expect_blob = _json.dumps(
        [["1分钟K线_前复权/000001.SZ_平安银行_1分钟K线_前复权.csv", "a" * 64],
         ["日K线_前复权/000001.SZ_平安银行_日K线_前复权.csv", "b" * 64]],
        ensure_ascii=False, separators=(",", ":"),
    ).encode("utf-8")
    assert aggregate_sha256(members) == hashlib.sha256(expect_blob).hexdigest()


def test_aggregate_sha256_is_order_independent_of_input():
    """输入次序不影响结果（内部排序），否则「先拷谁」会改变聚合值。"""
    a = [("x/1.csv", "a" * 64), ("x/2.csv", "b" * 64)]
    assert aggregate_sha256(a) == aggregate_sha256(list(reversed(a)))


def test_aggregate_sha256_differs_when_ensure_ascii_would_differ():
    """钉住 ensure_ascii=False 这一半：若实现漏写它（默认 True），
    中文路径会被转成 \\uXXXX，聚合值不同。

    判别力：把 ensure_ascii=False 删掉，本条必红。
    """
    members = [("1分钟K线_前复权/a.csv", "a" * 64)]
    ascii_blob = _json.dumps([["1分钟K线_前复权/a.csv", "a" * 64]],
                             ensure_ascii=True, separators=(",", ":")).encode("utf-8")
    assert aggregate_sha256(members) != hashlib.sha256(ascii_blob).hexdigest()


def test_aggregate_sha256_differs_when_separators_would_differ():
    """钉住 separators 这一半：默认分隔符带空格，聚合值不同。

    判别力：把 separators=(",", ":") 删掉，本条必红。
    """
    members = [("a.csv", "a" * 64)]
    spaced = _json.dumps([["a.csv", "a" * 64]], ensure_ascii=False).encode("utf-8")
    assert aggregate_sha256(members) != hashlib.sha256(spaced).hexdigest()


def test_manifest_members_is_files_plus_staged_export_log():
    """成员集合写死（O2-F12）：files 每条 + staged_export_log 一条。
    故 files_verified 恒为奇数 2N+1（O4-F13 定的就是这个数）。

    判别力：漏掉 staged_export_log 那一条，本条必红——而 spec 原文正是
    「写侧含 export_log、读侧要求由 files 逐条重算而 files 里没有它」，
    差这一项就让每份诚实产出的 manifest 都被判非法。
    """
    m = {
        "files": [
            {"relative_path": "1分钟K线_前复权/a.csv", "sha256": "a" * 64},
            {"relative_path": "日K线_前复权/a.csv", "sha256": "b" * 64},
        ],
        "staged_export_log": {"relative_path": "export_log.csv", "sha256": "c" * 64},
    }
    members = manifest_members(m)
    assert len(members) == 3                      # 2N+1，N=1
    assert ("export_log.csv", "c" * 64) in members


from qmt_manifest import validate_manifest


def _sha(tag: str) -> str:
    """造一个形状合法、可区分的假 sha256（只用于测试，不代表真实哈希）。"""
    return hashlib.sha256(tag.encode("utf-8")).hexdigest()


def _file_rec(code: str, name: str, period: str) -> dict:
    """按**真实 QMT 导出格式**造一条文件记录。

    ⚠️ 目录名与文件名里的 label 必须同源：目录 = f"{label}_前复权"，
    文件名 = f"{code}_{name}_{label}_前复权.csv"。照想象造样本让两个缺陷
    藏了三年且测试全绿（见 qmt_ingest 的 1d/status 两个生产缺陷）。
    """
    label = "1分钟K线" if period == "1m" else "日K线"
    rel = f"{label}_前复权/{code}_{name}_{label}_前复权.csv"
    return {"stock_code": code, "period": period, "relative_path": rel,
            "bytes": 1234567, "sha256": _sha(rel)}


_STOCKS = (("600000.SH", "浦发银行"), ("000001.SZ", "平安银行"))


def _valid_manifest(**overrides) -> dict:
    """一份**必须能通过全部校验**的最小合法 manifest。

    所有否定档从它派生、只改一处。`source_verification_evidence` 在 overrides
    **之后**按最终的 files/staged_export_log 重算，这样改 files 的档不会因为
    聚合值对不上而被**另一条**判据拒掉——**两条判据互相掩盖时，单独变异
    都不会红**（本仓栽过的假阴性形态之一）。
    """
    universe = {
        "SH": ["600000.SH", "600004.SH", "600006.SH"],
        "SZ": ["000001.SZ", "000002.SZ"],
        "BJ": ["430047.BJ"],
    }
    elog_sha = _sha("export_log.csv@2026-08-24")
    m: dict = {
        "manifest_version": MANIFEST_VERSION,
        "seed": "s-2026-08-24",
        "source_snapshot": {"export_log_sha256": elog_sha, "universe": universe},
        "source_mount": {
            "fstype": "smbfs",
            "device": "//agate@192.168.5.151/QMT_Export",
            "source_root_relative": "front_ratio_cn_stocks_ab_bj",
        },
        "pool_order": {
            "SH": [{"code": "600000.SH", "universe_idx": 0}],
            "SZ": [{"code": "000001.SZ", "universe_idx": 0}],
            "BJ": [],
        },
        "cursor": {"SH": 1, "SZ": 1, "BJ": 0},
        "files": [r for code, nm in _STOCKS for r in
                  (_file_rec(code, nm, "1m"), _file_rec(code, nm, "daily"))],
        "staged_export_log": {"relative_path": "export_log.csv",
                              "bytes": 2399554, "sha256": elog_sha},
        "source_verification": "full",
        # ⚠️ 2026-09-01 补：spec 的写侧枚举里有「累计字节」，而本夹具一直没有它
        # —— 于是「有 files 就必须带合法 committed_bytes」这条判据（R15 high C）
        # 在夹具上根本触发不了。**测试样本要照生产真实格式造。**
        # 值 = 4 条 files × 1234567 + staged_export_log 2399554。
        "committed_bytes": 4 * 1234567 + 2399554,
        "operator_attestation": {"no_export_window": True,
                                 "recorded_at": "2026-08-24T12:00:00+08:00"},
    }
    m.update(overrides)
    if "source_verification_evidence" not in overrides:
        try:
            agg = aggregate_sha256(manifest_members(m))
            n = len(m["files"]) + 1
        except Exception:                     # overrides 把 files 弄坏了
            agg, n = _sha("uncomputable"), 0
        m["source_verification_evidence"] = {
            "level": "full",
            "passes": [
                {"pass": 1, "files_verified": n, "aggregate_sha256": agg,
                 "completed_at": "2026-08-24T12:01:00+08:00"},
                {"pass": 2, "files_verified": n, "aggregate_sha256": agg,
                 "completed_at": "2026-08-24T12:09:00+08:00"},
            ],
            "passes_agree": True,
        }
    return m



def _min_bytes(m):
    """这份账本**至少**该有的累计字节：已记录文件之和 + staged export_log。

    ⚠️ 写侧要求 `committed_bytes ≥ sum(files[].bytes)`（R15 high C）——
    夹具此前随手写个小数字，**本来就不真实**（本仓栽过「照想象造样本」）。
    """
    return sum(f["bytes"] for f in m["files"]) + m["staged_export_log"]["bytes"]


def _fix_bytes(m, extra=0):
    """把 `committed_bytes` 补到合法下限（可再加 extra）。"""
    m["committed_bytes"] = _min_bytes(m) + extra
    return m


def _recompute_evidence(m: dict) -> dict:
    """改动 files / staged_export_log 之后**必须**调它一次。

    ⚠️⚠️ 不调的后果是**两条判据互相掩盖，让变异验证出假阴性**：聚合指纹的成员是
    `(relative_path, sha256)`，改了任一项（或增删条目）都会让存根里的
    `aggregate_sha256` 与 `files_verified` 同时对不上。此时否定档照样红——
    但红的是**聚合判据**，不是被测的那一条。于是把被测判据变异掉之后测试
    **仍然绿**，而变异表会显示「零红」，被误读成「测试没判别力」。
    本仓栽过这个形态（见 feedback_mutation_false_negatives_two_shapes）。

    弄坏到算不出来时保持原样：那种档由 files / staged_export_log 的形状判据
    负责（它们排在存根校验**之前**）。
    """
    try:
        agg = aggregate_sha256(manifest_members(m))
        n = len(m["files"]) + 1
    except Exception:
        return m
    m["source_verification_evidence"]["passes"] = [
        {"pass": i + 1, "files_verified": n, "aggregate_sha256": agg,
         "completed_at": f"2026-08-24T12:0{i}:00+08:00"} for i in range(2)]
    return m


def _with_universe(uni: dict, **overrides) -> dict:
    """只换 universe，**保持两处 export_log sha256 一致**。

    ⚠️ 不这么做的话，「staged_export_log.sha256 必须等于
    source_snapshot.export_log_sha256」那条判据会**掩盖**本要测的判据：
    否定档照样红，但红的是相等判据，于是变异掉被测判据后测试仍绿。
    """
    base = _valid_manifest()
    return _valid_manifest(
        source_snapshot={
            "export_log_sha256": base["source_snapshot"]["export_log_sha256"],
            "universe": uni},
        **overrides)


def test_the_baseline_manifest_passes_everything():
    """⭐ 正向放行档 —— 整套否定档的判别力全部建立在它之上。

    没有这一条，一个 `def validate_manifest(p): raise ManifestInvalidError("x")`
    的**恒抛**实现会让下面每一条否定档都绿，而五组判据一次都没执行过。
    本仓真栽过这个形态（429 测试 + codex 14 轮全漏）。
    """
    m = _valid_manifest()
    assert validate_manifest(m) == m


@pytest.mark.parametrize("missing", [
    "manifest_version", "seed", "source_snapshot", "source_mount",
    "pool_order", "cursor", "files", "staged_export_log",
    "source_verification", "source_verification_evidence",
    "committed_bytes",
])
def test_every_required_key_is_actually_required(missing):
    """11 个必需键**逐个**删，每个都必须让整份 manifest 被拒。

    判别力：把 REQUIRED_KEYS 里任一项删掉，对应那个参数档必红。
    ⚠️ 缺 manifest_version 那一档抛的是 ManifestVersionError（缺失视为 0），
    与其余十档不同——这正是「版本与形状是两族」的体现。
    """
    m = _valid_manifest()
    del m[missing]
    expected = ManifestVersionError if missing == "manifest_version" else ManifestInvalidError
    with pytest.raises(expected):
        validate_manifest(m)


def test_top_level_universe_is_not_required_and_not_rejected():
    """顶层没有 universe（S2-F3）：不加它照样过；加了也只当未知键保留。

    判别力：把 "universe" 加回 REQUIRED_KEYS，本条第二半必红。
    """
    assert "universe" not in _valid_manifest()          # 基座本来就没有它
    validate_manifest(_valid_manifest())                # 且照样通过


def test_validate_manifest_reports_version_before_shape():
    """⭐⭐ **真正的次序钉**（Task 3 那条测不到它——它调的是 `check_version`，
    而 `validate_manifest` 那时还不存在；2026-08-25 控制者归因自查发现）。

    一份版本更高、且按**本版**要求缺了九个必需键的 manifest，必须报
    `ManifestVersionError`（「你的工具太旧」），**而不是** `ManifestInvalidError`
    （「账本畸形」）。一棵已拉几百只股的 staging 收到错误的那一句，
    操作者就不知道该重拉还是该换工具版本（O4-F10 栽过的那档）。

    判别力：把 `validate_manifest` 写成「先查必需键、再 `check_version`」，本条必红。
    """
    with pytest.raises(ManifestVersionError) as ei:
        validate_manifest({"manifest_version": 99})     # 只有版本号，别的全没有
    assert ei.value.kind == "newer"


def test_validate_manifest_reports_shape_error_when_version_matches():
    """反向档：版本对上了，才轮到形状判据说话。

    没有这一条，一个「凡缺键就报 VersionError」的实现也能让上一条绿。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest({"manifest_version": MANIFEST_VERSION})      # 版本对，但十个必需键全缺


def test_empty_seed_is_rejected():
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(seed=""))


def test_non_string_seed_is_rejected():
    for bad in (1, None, ["s"]):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(seed=bad))


def test_source_snapshot_universe_must_have_all_three_markets_as_lists():
    for bad in (
        {"SH": [], "SZ": []},                       # 缺 BJ
        {"SH": [], "SZ": [], "BJ": {}},             # BJ 不是 list
        {"SH": [], "SZ": [], "BJ": [], "HK": []},   # 多一层
    ):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_with_universe(
                bad, pool_order={"SH": [], "SZ": [], "BJ": []},
                cursor={"SH": 0, "SZ": 0, "BJ": 0}, files=[]))


def test_source_snapshot_universe_entries_must_be_valid_codes():
    """池与清单一并清空，好让 pool_order 的交叉核对（与本判据重叠）够不着
    ——否则变异掉本判据后交叉核对会顶上来，测试仍绿而变异表显示「零红」。"""
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_with_universe(
            {"SH": ["../escape"], "SZ": [], "BJ": []},
            pool_order={"SH": [], "SZ": [], "BJ": []},
            cursor={"SH": 0, "SZ": 0, "BJ": 0}, files=[]))


def test_universe_code_suffix_must_match_its_layer():
    """⭐ 只有本条够得到：代码本身合法，但被放进了**错的层**。

    池与清单清空的理由同上：pool_order 的交叉核对与本判据重叠。
    （对比 Task 7 的同名判据——那一条**造不出**专属档，已登记为等价变异。）
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_with_universe(
            {"SH": ["000001.SZ"], "SZ": [], "BJ": []},
            pool_order={"SH": [], "SZ": [], "BJ": []},
            cursor={"SH": 0, "SZ": 0, "BJ": 0}, files=[]))


def test_source_snapshot_export_log_sha256_must_be_hex64():
    """⚠️ **两处 sha 同时设成同一个坏值**，好让「两处必须相等」那条判据够不着。

    只改 source_snapshot 那一处的话，相等判据会掩盖格式判据：把格式判据
    变异掉（例如放宽成允许大写）之后，"A"*64 那一档仍会被相等判据拒 →
    测试仍绿 → 变异表显示「零红」，被误读成「测试没判别力」。
    """
    base = _valid_manifest()
    for bad in ("", "XYZ", "A" * 64, "a" * 63, 1, None):
        m = _valid_manifest(
            source_snapshot={"export_log_sha256": bad,
                             "universe": base["source_snapshot"]["universe"]})
        m["staged_export_log"]["sha256"] = bad
        _recompute_evidence(m)
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_source_mount_requires_three_subkeys():
    base = {"fstype": "smbfs", "device": "//h/s", "source_root_relative": "d"}
    for drop in ("fstype", "device", "source_root_relative"):
        bad = dict(base)
        del bad[drop]
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(source_mount=bad))


def test_source_mount_fstype_and_device_must_be_nonempty():
    for key in ("fstype", "device"):
        bad = {"fstype": "smbfs", "device": "//h/s", "source_root_relative": "d"}
        bad[key] = ""
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(source_mount=bad))


def test_source_root_relative_may_be_empty_string():
    """⭐ S2-F2：`source_root_relative` **允许空串**。

    §4.6 (ii-a) 用实测论证了「共享本身就是导出根」时它就是空串，并规定拼接
    走 posixpath.normpath 以免撞空分量。而读侧原文写「三子键均为非空 str」——
    两条并存时，一次**完全合法的部署**会先过 (ii-a) 的拼接、再被读侧判死，
    操作者被指向一个不存在的问题。

    判别力：把 source_root_relative 也按「非空」校验，本条必红。
    """
    m = _valid_manifest(source_mount={
        "fstype": "smbfs", "device": "//h/s", "source_root_relative": "",
    })
    assert validate_manifest(m) == m


def test_source_root_relative_must_still_be_a_string():
    """允许空串 ≠ 允许任意类型。"""
    for bad in (None, 0, [], {}):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(source_mount={
                "fstype": "smbfs", "device": "//h/s", "source_root_relative": bad,
            }))


def test_source_mount_may_carry_extra_trace_only_keys():
    """mountpoint / source_root 只留痕、不参与判定（R25-F2），
    带着它们必须照样通过——否则一个诚实产出的 manifest 会被拒。"""
    m = _valid_manifest(source_mount={
        "fstype": "smbfs", "device": "//h/s",
        "source_root_relative": "front_ratio_cn_stocks_ab_bj",
        "mountpoint": "/Users/agate/qmt_mnt",
        "source_root": "/Users/agate/qmt_mnt/front_ratio_cn_stocks_ab_bj",
    })
    assert validate_manifest(m) == m


def test_pool_order_must_have_all_three_markets_as_lists():
    for bad in ({"SH": [], "SZ": []}, {"SH": [], "SZ": [], "BJ": 0}):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(pool_order=bad))


def test_pool_order_bare_string_elements_are_rejected():
    """⭐ 旧式裸字符串必须被拒（R13-F1）。

    判别力：若实现「兼容」裸字符串（退回只读 code），本条必红。
    退回等于丢掉 universe_idx，把 R12-F1 那个「产出取决于网络抖动」的口子重开。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(pool_order={
            "SH": ["600000.SH"], "SZ": [], "BJ": [],
        }))


def test_pool_order_string_element_containing_the_key_names_is_still_rejected():
    """⭐ 只有类型判据够得到的档：一个**含有那两个键名子串**的字符串。

    对字符串来说 `"code" in item` 是**子串检查**而非键检查，所以
    `"code universe_idx"` 这种输入能穿过「两个键都要在」那条判据；
    再往下执行 `item["code"]` 就会泄漏裸 `TypeError`
    （英文报错，操作者读不懂，也不带「该怎么办」）。

    `isinstance(item, dict)` 排在第一道挡住了它——本条就是给那条判据配的
    专属档（2026-08-25 控制者变异时发现它此前无档：删掉类型判据，
    现有测试一条都测不出来）。

    判别力：把类型判据挪到键存在性判据之后，或删掉它，本条必红
    （届时抛的是 TypeError 而不是 ManifestInvalidError）。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": ["code universe_idx"], "SZ": [], "BJ": []}))


def test_pool_order_element_needs_both_code_and_universe_idx():
    for bad in ({"code": "600000.SH"}, {"universe_idx": 0}, {}):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                pool_order={"SH": [bad], "SZ": [], "BJ": []},
                files=[], staged_export_log={"relative_path": "export_log.csv",
                                             "bytes": 1, "sha256": _sha("e")}))


def test_pool_order_code_must_match_the_stock_code_pattern():
    for bad in ("600000", "600000.HK", "../600000.SH", "600000.sh", ""):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                pool_order={"SH": [{"code": bad, "universe_idx": 0}],
                            "SZ": [], "BJ": []}))


def test_pool_order_code_suffix_must_match_its_market_layer():
    """代码本身合法，但被放进了错的层。

    ⚠️⚠️ **本条的判别力是「有时序的」**（2026-08-25 实施 Task 7 时由实施者发现、
    控制者实测确认）：

    · **Task 8 落地之前**（`_validate_pool_order` 里还没有交叉核对
      `universe[mk][idx] == code`）——本条**有真判别力**：关掉后缀判据它就红。
    · **Task 8 落地之后**——交叉核对会覆盖它：在一份**合法的** universe 下
      （每层 code 后缀都对），一个后缀错的 pool_order code 必然也过不了
      `universe[mk][idx] == code`。两条判据**结构上重叠**，本条随之退化为
      **等价变异**（关掉后缀判据仍绿是**预期**）。

    ⚠️ **别因为它「退化了」就删掉后缀判据**：保留它的理由是**更准确的错误信息**
    （「放错层了」而不是「锚点对不上」），不是它挡住了别的判据挡不住的东西。
    ⚠️ 也别为了让它「看起来有判别力」而伪造一个非法的 universe——那会同时踩到
    `_validate_source_snapshot` 的后缀判据，测的就不是这一条了。

    （`source_snapshot.universe` 那一侧的同名判据**有永久专属档**，见
    `test_universe_code_suffix_must_match_its_layer`——它把 pool_order 与 files
    清空，好让交叉核对够不着。）
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": [{"code": "000001.SZ", "universe_idx": 0}],
                        "SZ": [], "BJ": []}))


def test_pool_order_duplicate_code_within_a_layer_is_rejected():
    """⭐ 层内 code 唯一：同一只股出现两次会让下游重复消费。

    ⚠️⚠️ **构造要点**（2026-08-25 全量重跑时发现）：两条重复项必须**各自指向
    自己在 universe 里的真实位置**，否则 **Task 8 加的交叉核对会兜底**——
    原构造的第二条写 `universe_idx: 1`，而 `universe["SH"][1]` 是 `"600004.SH"`，
    交叉核对先把它拒了，唯一性判据**从未被求值**。
    （本条在 Task 7 交付时是真档；Task 8 加了交叉核对之后被掩盖——
    **判据的判别力不是永久属性**。）

    故这里让 `universe["SH"]` 本身含重复项，两条各指其一：交叉核对**都通过**，
    只剩唯一性判据能拒。

    判别力：删掉 `code not in seen_codes` 那条，本条必红。
    """
    base = _valid_manifest()
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            source_snapshot={
                "export_log_sha256": base["source_snapshot"]["export_log_sha256"],
                "universe": {"SH": ["600000.SH", "600000.SH"], "SZ": [], "BJ": []}},
            pool_order={"SH": [{"code": "600000.SH", "universe_idx": 0},
                               {"code": "600000.SH", "universe_idx": 1}],
                        "SZ": [], "BJ": []},
            cursor={"SH": 2, "SZ": 0, "BJ": 0},
            files=[_file_rec("600000.SH", "浦发银行", "1m"),
                   _file_rec("600000.SH", "浦发银行", "daily")]))


def test_pool_order_duplicate_universe_idx_within_a_layer_is_rejected():
    """⭐ 层内 universe_idx 也必须唯一 —— 与 code 唯一是**两条**判据。

    判别力：只查 code 唯一的实现会放行本档（两个不同 code 指向同一下标），
    而那意味着锚点坏了。删掉 idx 唯一那条，本条必红。

    ⚠️⚠️ **本条的判别力也「有时序」，但与上面那条不同——它无法用同样的手法修**
    （2026-08-26 全量变异重跑时发现，控制者与实施者共同核实）：

    · **Task 8 落地之前**：删掉 idx 唯一判据，本条真的会红。
    · **Task 8 落地之后**（交叉核对 `universe[mk][idx] == code`）：本条已
      **不可逆地退化为等价变异**——且**证明为数学上不可能绕开**，不是构造
      技巧不够：第一条记录 `{code0, idx}` 要想在**未变异**的实现下走到
      「第二条」的唯一性判据，它自己必须先通过交叉核对，即
      `universe[mk][idx] == code0`；第二条记录若真的换成不同的 `code1 ≠ code0`
      却复用同一个 `idx`，它的交叉核对算的是同一个 `universe[mk][idx]`——
      已经被第一条锁定等于 `code0`，不可能同时又等于 `code1`。于是不论
      idx 唯一判据在不在，第二条都会被交叉核对拒——**与「层内 code 唯一」
      能靠 `universe` 里放重复值来绕开不同**：那条的两个下标各自独立、互不
      锁定同一个值；这条的两个下标**就是同一个**，同一个位置只能锁一个值。

    ⚠️ **别删这条判据、也别删这个测试**：它仍是产线上**真正先触发**的那一句
    （检查顺序上排在交叉核对之前），给出的错误信息也更准确（「在本层重复
    出现」而不是「锚点对不上」）——不删的理由与 M19
    （`test_pool_order_code_suffix_must_match_its_market_layer`）完全一致。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": [{"code": "600000.SH", "universe_idx": 0},
                               {"code": "600004.SH", "universe_idx": 0}],
                        "SZ": [], "BJ": []}))


def test_universe_idx_out_of_range_is_rejected():
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": [{"code": "600000.SH", "universe_idx": 99}],
                        "SZ": [], "BJ": []}))


def test_negative_universe_idx_is_rejected():
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": [{"code": "600000.SH", "universe_idx": -1}],
                        "SZ": [], "BJ": []}))


def test_negative_index_pointing_at_a_real_entry_is_still_rejected():
    """⭐ 只有「界内」判据够得到的档：负数下标 + code **恰好等于** `layer[-1]`。

    Python 的负数下标是合法索引，所以 `layer[-1]` 取得到最后一只股。
    此时交叉核对 `layer[idx] == code` **会通过**——挡住它的只有界内判据。

    （对比：`test_negative_universe_idx_is_rejected` 用的 code 与 `layer[-1]`
    不匹配，两条判据都会拒，因此它对界内判据**零判别力**——2026-08-25 控制者
    单独变异时发现：删掉界内判据后那一条仍绿。）

    ⚠️⚠️ **`files` 必须跟着 `pool_order` 一起改**（2026-08-25 全量重跑时发现）：
    只改 `pool_order` 的话，基座 `files` 里那两只股就成了「不属于任何 pooled 股的
    多余记录」——于是**变异掉界内判据之后，Task 9 才加的 `files` 判据会兜底**，
    测试仍红、变异什么都没证明。（本条在 Task 8 交付时是真档；Task 9 加了 `files`
    判据之后被掩盖——**判据的判别力不是永久属性**。）

    不挡住的后果：下游按 `universe_idx` 升序消费时 `-1` 排在最前，
    而它实际指向最后一只股 → **消费顺序静默错乱，且没有任何一处会报错**。

    判别力：删掉 `0 <= idx` 那半个条件，本条必红。
    """
    # 基座的 universe["SH"] 是 ["600000.SH", "600004.SH", "600006.SH"]
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": [{"code": "600006.SH", "universe_idx": -1}],
                        "SZ": [], "BJ": []},
            files=[_file_rec("600006.SH", "申能股份", "1m"),
                   _file_rec("600006.SH", "申能股份", "daily")]))


def test_universe_idx_must_actually_point_at_that_code():
    """⭐ 交叉核对：下标合法、代码合法、后缀对层，但**指向的是另一只股**。

    ⚠️ **`files` 必须跟着 `pool_order` 一起给**（2026-08-26 整支评审实测发现）：
    若只改 `pool_order`、`files` 仍是基座那两只股，删掉交叉核对之后
    `000001.SZ` 的两条记录会变成「不属于任何 pooled 股的多余记录」，被
    Task 9 的 `files` 判据兜底拒绝——测试照样红，但红的不是交叉核对。

    判别力：删掉 `universe[mk][idx] == code` 那条，本条必红（且只有它会红）。
    一份手工编辑或版本错位的 manifest 正是这个形状。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            pool_order={"SH": [{"code": "600000.SH", "universe_idx": 1}],  # [1] 是 600004.SH
                        "SZ": [], "BJ": []},
            files=[_file_rec("600000.SH", "浦发银行", "1m"),
                   _file_rec("600000.SH", "浦发银行", "daily")]))


def test_cursor_must_be_int_per_market():
    for bad in ({"SH": "1", "SZ": 1, "BJ": 0}, {"SH": 1.0, "SZ": 1, "BJ": 0},
                {"SH": True, "SZ": 1, "BJ": 0}):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(cursor=bad))


def test_cursor_out_of_range_is_rejected():
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(cursor={"SH": 4, "SZ": 1, "BJ": 0}))
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(cursor={"SH": -1, "SZ": 1, "BJ": 0}))


def test_cursor_equal_to_universe_length_is_the_legal_exhausted_state():
    """⭐ 上界是**闭**区间：取遍全层时 cursor == len(universe)，那是池穷尽
    这个合法终态，不是越界。

    判别力：把 `<= len` 写成 `< len`，本条必红——而那会让一次正常跑到池尽的
    staging 在下次启动时被判「账本非法」。
    """
    m = _valid_manifest(cursor={"SH": 3, "SZ": 2, "BJ": 1})   # 各层 len 分别是 3/2/1
    assert validate_manifest(m) == m


def test_each_pooled_stock_needs_exactly_two_file_records():
    m = _valid_manifest()
    m["files"] = [r for r in m["files"] if r["stock_code"] != "600000.SH"]
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_a_stock_with_two_records_of_the_same_period_is_rejected():
    """⭐ 只有本条够得到：条数对（2 条）、文件名都合规、code 与 period 都自洽，
    但周期集合是 {1m, 1m} 而不是 {1m, daily}。

    ⚠️ **构造要点**（2026-08-25 控制者变异时发现原构造有缺陷）：重复的那条必须
    用一个**文件名仍然合规**的路径——原构造把 `.csv` 换成 `_2.csv`，那个名字
    过不了 `parse_qmt_filename`，于是它在**文件名判据**就被拒了，
    **根本走不到**周期集合这条判据（变异证实：只数条数的实现下本条仍绿）。
    改名（`浦发银行` → `浦发银行B`）即可让文件名合规而周期重复。

    判别力：把 `got == sorted(PERIODS)` 改成 `len(got) == 2`，本条必红。
    """
    m = _valid_manifest()
    dup = _file_rec("600000.SH", "浦发银行B", "1m")     # 文件名合规，周期与既有那条重复
    m["files"] = [r for r in m["files"]
                  if not (r["stock_code"] == "600000.SH" and r["period"] == "daily")] + [dup]
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_extra_file_record_not_belonging_to_any_pooled_stock_is_rejected():
    m = _valid_manifest()
    m["files"] = m["files"] + [_file_rec("600004.SH", "上海机场", "1m")]
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_file_relative_path_must_stay_inside_staging():
    for bad in ("../outside.csv", "/etc/passwd", "a/../../x.csv", "./x.csv", ""):
        m = _valid_manifest()
        m["files"][0]["relative_path"] = bad
        _recompute_evidence(m)
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


@pytest.mark.parametrize("escaping", [
    "../1分钟K线_前复权/600000.SH_浦发银行_1分钟K线_前复权.csv",      # 上跳
    "/1分钟K线_前复权/600000.SH_浦发银行_1分钟K线_前复权.csv",       # 绝对路径
    "a/../../1分钟K线_前复权/600000.SH_浦发银行_1分钟K线_前复权.csv",  # 中段上跳
    "./1分钟K线_前复权/600000.SH_浦发银行_1分钟K线_前复权.csv",       # 当前目录
    "1分钟K线_前复权//600000.SH_浦发银行_1分钟K线_前复权.csv",        # 空分量
])
def test_escaping_path_with_a_valid_filename_is_still_rejected(escaping):
    """⭐⭐ 只有**路径判据**够得到的档：路径逃出 staging，但**末段文件名完全合规**。

    ⚠️ **为什么需要这一组**（2026-08-25 控制者变异 → 评审质疑 → 控制者再实测，三轮才定案）：
    `test_file_relative_path_must_stay_inside_staging` 的五个坏路径**对路径判据零判别力**，
    但**机理不是「路径判据没被求值」**——实测：真实实现下那五个**全部**由路径判据拒下，
    它确实在工作。真正的原因是**变异掉路径判据之后，文件名判据会兜底**：
    那五个路径的末段（`outside.csv` / `passwd` / `x.csv` / `""`）本身也不合规，
    于是绕过路径判据后它们仍会被 `parse_qmt_filename` 拒 → 测试**仍红** → 变异什么都没证明。

    本组的末段是 `600000.SH_浦发银行_1分钟K线_前复权.csv`，**完全合规**——
    绕过路径判据后**没有任何判据兜底**，测试才会变绿，判别力才落在路径判据上。

    ⚠️ **这条判据是防逃逸的防线**：绕过它，`../` 路径会被接受 → 下游按这个相对路径
    读文件 → **读到 staging 之外**；而全套指纹校验查的是「同一条路径读回来的字节」，
    **逃逸对它完全透明**，指纹会完美吻合。

    判别力：把 `split_relative_components(relpath)` 换成 `relpath.split("/")`，本组必红。
    """
    m = _valid_manifest()
    m["files"][0]["relative_path"] = escaping
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_file_name_must_parse_to_the_same_code_and_period():
    """⭐ 文件名解析出的 code/period 必须与记录里写的一致。

    判别力：删掉这条，「把 1m 的哈希绑到 daily 上」就静默通过——
    而校验的字节与导入器消费的字节从此不是同一批（R21-F3 原话）。
    """
    m = _valid_manifest()
    # 记录说自己是 daily，文件名却是 1 分钟线
    rec = next(r for r in m["files"]
               if r["stock_code"] == "600000.SH" and r["period"] == "daily")
    rec["relative_path"] = "日K线_前复权/600000.SH_浦发银行_1分钟K线_前复权.csv"
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_file_name_code_mismatch_is_rejected():
    m = _valid_manifest()
    m["files"][0]["relative_path"] = "1分钟K线_前复权/600004.SH_上海机场_1分钟K线_前复权.csv"
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_file_name_not_matching_qmt_rules_is_rejected():
    m = _valid_manifest()
    m["files"][0]["relative_path"] = "1分钟K线_前复权/随便一个名字.csv"
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_file_bytes_must_be_nonnegative_int():
    for bad in (-1, "1", 1.5, True, None):
        m = _valid_manifest()
        m["files"][0]["bytes"] = bad
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_file_sha256_must_be_hex64_lowercase():
    for bad in ("", "z" * 64, "A" * 64, "a" * 63, 1):
        m = _valid_manifest()
        m["files"][0]["sha256"] = bad
        _recompute_evidence(m)
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_zero_byte_file_record_is_allowed():
    """正向档：bytes == 0 合法（一只 status=empty 的股导出 0 行的 CSV
    仍是一个真实存在、可被哈希的文件）。判据是「非负」，不是「正」。"""
    m = _valid_manifest()
    m["files"][0]["bytes"] = 0
    assert validate_manifest(m) == m


def test_empty_pool_with_empty_files_is_valid():
    """⭐ 正向档：一次刚起步、还没拷到任何股的 fetch。

    判据是「pool_order 里每只股恰好 2 条」，池为空时 files 也为空是合法的
    ——首份 manifest 就是这个形状（staged_export_log 先于任何 K 线落盘）。
    """
    m = _valid_manifest(
        pool_order={"SH": [], "SZ": [], "BJ": []},
        cursor={"SH": 0, "SZ": 0, "BJ": 0},
        files=[])
    assert validate_manifest(m) == m


def test_staged_export_log_requires_all_three_subkeys():
    for drop in ("relative_path", "bytes", "sha256"):
        m = _valid_manifest()
        del m["staged_export_log"][drop]
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_staged_export_log_path_must_stay_inside_staging():
    for bad in ("../export_log.csv", "/etc/passwd", ""):
        m = _valid_manifest()
        m["staged_export_log"]["relative_path"] = bad
        _recompute_evidence(m)
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_staged_export_log_sha256_must_equal_source_snapshot_sha256():
    """⭐ 只有本条够得到：两处都是合法的 sha256，但**互不相等**。

    同一份字节在 manifest 里被记了两次（源那一份 / staged 那一份），
    不等即 manifest **自相矛盾**（R38-F1）。

    判别力：删掉这条相等判据，本条必红（且只有它会红）。
    """
    m = _valid_manifest()
    m["staged_export_log"]["sha256"] = _sha("another")
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_staged_export_log_bytes_must_be_nonnegative_int():
    for bad in (-1, "1", 1.5, True):
        m = _valid_manifest()
        m["staged_export_log"]["bytes"] = bad
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_staged_export_log_zero_bytes_is_allowed():
    """⭐ 正向档：`bytes == 0` 合法——判据是「非负」，不是「正」。

    ⚠️ **这条钉的是职责边界**：零字节的 `export_log.csv` 确实是坏数据，但拒绝它是
    **解析阶段**的事（设计文档 §5：缺失/零字节/截断 → `parse_export_log` 抛
    `QmtSchemaError` 干净拒绝）。一份记着 `bytes=0` + 空文件指纹的账本，
    **结构上是自洽的**——账本的结构校验**不替内容校验做决定**。

    （对称性：`files` 那边已有 `test_zero_byte_file_record_is_allowed`；
    此处此前缺档——2026-08-25 控制者变异时发现：把 `>= 0` 改成 `> 0` 全绿。）

    判别力：把 `sel["bytes"] >= 0` 改成 `> 0`，本条必红。
    """
    m = _valid_manifest()
    m["staged_export_log"]["bytes"] = 0
    assert validate_manifest(m) is m


def _fatal(kind="staging_path_escape"):
    return {"kind": kind, "relative_path": "1分钟K线_前复权/x.csv",
            "component": "1分钟K线_前复权", "errno": "ENOTDIR"}


def test_manifest_without_stopped_reason_is_valid():
    """正向档：绝大多数 manifest 没有这个字段（它是可选的）。"""
    m = _valid_manifest()
    assert "stopped_reason" not in m
    assert validate_manifest(m) == m


def test_max_bytes_needs_no_fatal_error():
    """正向档：干净的配额触顶**不**带 fetch_fatal_error（R44-F2：
    容量停止是可恢复的、与数据无关的终止条件，不是信任边界破坏）。"""
    m = _valid_manifest(stopped_reason="max_bytes")
    assert validate_manifest(m) == m


def test_stopped_reason_outside_the_closed_enum_is_rejected():
    for bad in ("disk_full", "", "MAX_BYTES", None, 1):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(stopped_reason=bad))


@pytest.mark.parametrize("reason", [
    "source_path_escape", "staging_path_escape", "staging_recheck_failed",
])
def test_escape_reasons_require_a_fetch_fatal_error(reason):
    """⭐ 三个值都必须同时带 fetch_fatal_error。

    判别力：只对两个 escape 要求而漏掉 staging_recheck_failed（原 spec 只写了
    两个值，O4-F3 才补的第四值），本条第三个参数档必红。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(stopped_reason=reason))


@pytest.mark.parametrize("reason", [
    "source_path_escape", "staging_path_escape", "staging_recheck_failed",
])
def test_escape_reasons_pass_with_a_well_formed_fatal_error(reason):
    """正向放行档：带上合规的四字段就必须通过。

    没有这一条，一个「凡带 stopped_reason 就拒」的实现也能让上一条绿。

    ⚠️ 2026-08-30 订正：原本三档都固定用 `_fatal()`（kind 恒为
    `staging_path_escape`），于是 `source_path_escape` 那一档其实是一份
    **reason 与 kind 不配对**的 manifest —— 它当时能过，正说明读侧漏了
    那条配对判据（codex R2 [high]）。现在 escape 两档各自带同名 kind；
    `staging_recheck_failed` 仍固定用默认 kind，因为它正是 spec 明写的
    **唯一**一种合法解耦（O4-F3），这一档同时充当那条解耦的正向放行档。
    """
    kind = reason if reason in FATAL_KINDS else "staging_path_escape"
    m = _valid_manifest(stopped_reason=reason, fetch_fatal_error=_fatal(kind=kind))
    assert validate_manifest(m) == m


def test_fetch_fatal_error_needs_exactly_four_fields():
    """⭐ 四字段（R94-F2）：写侧曾写三字段、读侧要四字段 → 一个合规的写者
    产出的 manifest 会被读者判 FAIL_MANIFEST_INVALID，于是一次信任边界破坏
    被报成「manifest 畸形」，恢复指引整个走错。"""
    for drop in ("kind", "relative_path", "component", "errno"):
        bad = _fatal()
        del bad[drop]
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                stopped_reason="staging_path_escape", fetch_fatal_error=bad))


def test_fatal_kind_must_be_in_the_kind_enum():
    """⚠️ 2026-08-30 订正 stopped_reason：原本用 `staging_path_escape`，
    而新增的「escape 类 reason 必须等于 kind」配对判据会**抢先**把这些坏 kind
    接住 → 本档对 kind 枚举本身**零判别力**（机械 sweep 实测：把枚举判据变空后
    本档仍绿）。改用 `staging_recheck_failed` —— 那是配对判据**够不着**的
    唯一一种合法 reason（O4-F3 的解耦档），于是只剩枚举判据能拒它。
    """
    for bad in ("staging_recheck_failed", "max_bytes", "whatever", ""):
        f = _fatal()
        f["kind"] = bad
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                stopped_reason="staging_recheck_failed", fetch_fatal_error=f))


def test_fatal_errno_must_be_eloop_or_enotdir():
    for bad in ("EACCES", "ENOENT", 20, ""):
        f = _fatal()
        f["errno"] = bad
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                stopped_reason="staging_path_escape", fetch_fatal_error=f))


def test_fatal_kind_is_decoupled_from_stopped_reason():
    """⭐⭐ O4-F3 的核心：`kind` 记首次逃逸类型，`stopped_reason` 记本次为何停。
    「保留 fatal + 换 stopped_reason」是复校失败那一档的**唯一**表达方式。

    判别力：把校验写成 `kind == stopped_reason`，本条必红——而那会让
    「修好后重跑、复校没过」这一档**结构上不可表达**，实施者无路可走。
    """
    m = _valid_manifest(stopped_reason="staging_recheck_failed",
                        fetch_fatal_error=_fatal(kind="staging_path_escape"))
    assert validate_manifest(m) == m


def test_fetch_fatal_error_without_stopped_reason_is_rejected():
    """反向配对：有 fatal 却没有 stopped_reason 说明写侧漏了一半。"""
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(fetch_fatal_error=_fatal()))


def test_max_bytes_with_a_retained_fatal_error_is_valid():
    """⭐ 正向档：Run1 撞 escape、Run2 触顶——**fatal 原样保留、escape 的
    stopped_reason 不得被覆盖**，本次触顶另记 stopped_reason_secondary（O4-F1）。

    这份形状必须**可读**，否则那条「不许被 max_bytes 洗白」的规则无处落地。
    """
    m = _valid_manifest(stopped_reason="staging_path_escape",
                        fetch_fatal_error=_fatal(),
                        stopped_reason_secondary="max_bytes")
    assert validate_manifest(m) == m


def test_stopped_reason_secondary_only_allows_max_bytes():
    for bad in ("staging_path_escape", "", None, 1):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                stopped_reason="staging_path_escape",
                fetch_fatal_error=_fatal(),
                stopped_reason_secondary=bad))


def test_explicit_null_fetch_fatal_error_is_rejected():
    """⭐ 只有形状判据够得到：显式写了 `fetch_fatal_error: null`，且**没有** stopped_reason。

    「键写了却写成 null」与「键根本不存在」是**两件事**：前者是一份写坏了的账本，
    必须拒；后者是绝大多数正常账本的样子，必须放行。用 `.get() is not None`
    判断会把两者混成一档而放行。

    ⚠️ 注意与 `..._with_a_retained_fatal_error` 那档的区别：那一档有 escape 类
    stopped_reason，`null` 会被**配对判据**接住；本档**没有** stopped_reason，
    配对判据够不着，**只有形状判据能拒它**（2026-08-25 控制者实测：修正前放行）。

    判别力：把 `if "fetch_fatal_error" in payload:` 改回 `if fatal is not None:`，本条必红。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(fetch_fatal_error=None))


def test_absent_lifecycle_keys_are_still_valid():
    """⭐ 对称的正向档：三个生命周期键**都不存在**时必须放行。

    没有这一条，一个「凡是这三个键沾边就拒」的实现也能让上面那些否定档全绿——
    而绝大多数正常账本正是三个键都没有的样子。
    """
    m = _valid_manifest()
    assert "stopped_reason" not in m
    assert "fetch_fatal_error" not in m
    assert "stopped_reason_secondary" not in m
    assert validate_manifest(m) == m


_GMT = "@GMT-2026.08.24-04.00.00"


def _evidence(level, *, n_pass, files_verified, agg, agree=None, mount=None):
    ev = {"level": level, "passes": [
        {"pass": i + 1, "files_verified": files_verified, "aggregate_sha256": agg,
         "completed_at": f"2026-08-24T12:0{i}:00+08:00"} for i in range(n_pass)]}
    if agree is not None:
        ev["passes_agree"] = agree
    if mount is not None:
        ev["mount_check"] = mount
    return ev


def _agg_of(m):
    return aggregate_sha256(manifest_members(m))


def test_source_verification_must_be_one_of_three_levels():
    for bad in ("FULL", "verified", "", None, 1):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(source_verification=bad))


def test_source_verification_outside_the_three_levels_is_rejected():
    """⭐ 只有顶层枚举判据够得到：一个不在三级之内的取值。

    ⚠️ 上一条 `test_source_verification_must_be_one_of_three_levels` 对本判据
    **零判别力**（2026-08-26 整支评审实测证实：删掉顶层枚举判据，那条测试
    仍然全绿）——因为它没有同步改 `source_verification_evidence.level`（后者
    由 `_valid_manifest` 自动补成固定的 `"full"`）。顶层枚举判据一旦被删，
    执行会继续往下走到「evidence.level 与 source_verification 必须一致」
    那条，`"full" != "FULL"`（或其余坏值）照样让它拒——红的不是被测的那条。

    本条把 `evidence.level` 也**同设为同一个坏值**，一致性判据因此够不着，
    只剩顶层枚举判据能拒。

    ⚠️ **不挡住的后果比「拒绝一份坏账本」严重**：判据被删后
    `_PASSES_REQUIRED[level]` 会抛裸 `KeyError`——英文报错、无中文指引，
    且**逃出 `ManifestInvalidError` 家族**，调用方的 fail-closed 分支够不着它，
    变成未捕获崩溃而不是干净的「账本非法」。

    判别力：删掉 `level in VERIFICATION_LEVELS` 那条，本条必红（届时抛的是
    未被捕获的 `KeyError`，不是 `ManifestInvalidError`）。
    """
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            source_verification="banana",
            source_verification_evidence={"level": "banana", "passes": []}))


def test_full_level_requires_operator_attestation():
    """⭐ R15-F2：一个光秃秃的 "full" 字符串不许换来出货级标签。"""
    m = _valid_manifest()
    del m["operator_attestation"]
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_full_level_attestation_must_be_true_and_timestamped():
    for bad in ({"no_export_window": False, "recorded_at": "t"},
                {"no_export_window": True},
                {"no_export_window": True, "recorded_at": ""},
                {"recorded_at": "t"}):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(operator_attestation=bad))


def test_snapshot_level_requires_a_well_formed_gmt_token():
    base = _valid_manifest()
    agg = _agg_of(base)
    n = len(base["files"]) + 1
    for token in (None, "", "@GMT-2026.8.24-4.0.0", "2026.08.24", "@GMT-xxxx"):
        snap = {"export_log_sha256": base["source_snapshot"]["export_log_sha256"],
                "universe": base["source_snapshot"]["universe"]}
        sm = dict(base["source_mount"])
        if token is not None:
            snap["gmt_token"] = token
            sm["gmt_token"] = token
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                source_snapshot=snap,
                source_mount=sm,
                source_verification="snapshot",
                source_verification_evidence=_evidence(
                    "snapshot", n_pass=1, files_verified=n, agg=agg,
                    mount={"gmt_token": _GMT, "verified_against_mount": True})))


def test_snapshot_level_passes_with_a_valid_token():
    """正向放行档。"""
    base = _valid_manifest()
    snap = dict(base["source_snapshot"], gmt_token=_GMT)
    sm = dict(base["source_mount"], gmt_token=_GMT)
    m = _valid_manifest(
        source_snapshot=snap,
        source_mount=sm,
        source_verification="snapshot",
        source_verification_evidence=_evidence(
            "snapshot", n_pass=1, files_verified=len(base["files"]) + 1,
            agg=_agg_of(base),
            mount={"gmt_token": _GMT, "verified_against_mount": True}))
    assert validate_manifest(m) == m


def test_trailing_newline_after_sha256_or_gmt_token_is_rejected():
    """⭐ M3：`_SHA256_RE` 与 `_GMT_TOKEN_RE` 都必须用 `\\Z` 收尾，不是 `$`——
    不加 `re.MULTILINE` 时 `$` 仍会容忍**恰好一个尾随换行**（匹配到那个换行
    之前的位置，不要求那是字符串真正的末尾），于是 `sha256 + "\\n"` 与
    `"@GMT-...\\n"` 都会被当成合法值放行（2026-08-26 整支评审实测证实）。

    ⚠️ **`STOCK_CODE_RE` 的同一个问题未在此处配档**（2026-08-26 逐个 call
    site 实测确认为等价变异）：股票代码在三处（`pool_order[mk][i].code` /
    `source_snapshot.universe[mk][i]` / `files[i].stock_code`）都伴随一条
    **字面量**判据（`.endswith("." + mk)`，或与文件名解析出的 code 相等）。
    要触发 `$` 的尾随换行豁免，字符串必须以 `"\\n"` 结尾；而这样的字符串
    **不可能同时**字面量地以 `.SH`/`.SZ`/`.BJ` 结尾、或等于解析出的 code——
    三处都会先被那条字面量判据拦下（已用真实变异逐一验证：三处的判据被
    弱化回 `$` 之后，测试全部仍红，红的都是那条字面量判据而不是正则本身）。
    故对股票代码而言，`\\Z` 是**防御性冗余**，不是本条能证明的独立判据；
    源码里那半个改动仍然做了（按判据本身穷尽），只是没有配到只有它才够得着
    的档。

    判别力：把 `_SHA256_RE` 或 `_GMT_TOKEN_RE` 的 `\\Z` 换回 `$`，本条对应的
    那一半必红。
    """
    # sha256：files[i].sha256 尾随一个换行——这一处除了正则判据本身没有任何
    # 字面量判据兜底（不像 staged_export_log.sha256 那样还要与另一处相等）。
    m = _valid_manifest()
    m["files"][0]["sha256"] = m["files"][0]["sha256"] + "\n"
    _recompute_evidence(m)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)

    # GMT token：source_snapshot.gmt_token 与 source_mount.gmt_token 均尾随一个换行
    # （同步给齐 source_mount 与 mount_check，保证只由 _GMT_TOKEN_RE 拒它）。
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)
    snap = dict(base["source_snapshot"], gmt_token=_GMT + "\n")
    sm = dict(base["source_mount"], gmt_token=_GMT + "\n")
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            source_snapshot=snap,
            source_mount=sm,
            source_verification="snapshot",
            source_verification_evidence=_evidence(
                "snapshot", n_pass=1, files_verified=n, agg=agg,
                mount={"gmt_token": _GMT + "\n", "verified_against_mount": True})))


def test_partial_level_needs_no_inputs_at_all():
    """正向放行档：partial 什么都不需要（它什么都没证明）。"""
    m = _valid_manifest(
        source_verification="partial",
        source_verification_evidence={"level": "partial", "passes": []})
    del m["operator_attestation"]
    assert validate_manifest(m) == m


def test_evidence_level_must_match_source_verification():
    base = _valid_manifest()
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            source_verification_evidence=_evidence(
                "snapshot", n_pass=2, files_verified=len(base["files"]) + 1,
                agg=_agg_of(base), agree=True)))


def test_full_level_requires_exactly_two_passes():
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)
    for k in (0, 1, 3):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                source_verification_evidence=_evidence(
                    "full", n_pass=k, files_verified=n, agg=agg, agree=True)))


def test_full_level_requires_passes_agree_true():
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)
    for agree in (False, None, "true"):
        ev = _evidence("full", n_pass=2, files_verified=n, agg=agg)
        if agree is not None:
            ev["passes_agree"] = agree
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(source_verification_evidence=ev))


def test_full_level_rejects_two_passes_with_different_aggregates():
    """两趟都在、`passes_agree` 写着 true，但两趟的聚合摘要**不等**。

    ⚠️⚠️ **本条实际拒它的是「聚合与重算相符」那条，不是「两趟相等」**
    （2026-08-25 控制者单独变异发现）：把 pass2 的聚合改成别的值之后，它在
    **循环内**就被 `p["aggregate_sha256"] == expect_agg` 拒了，**根本走不到**
    循环后的 `aggs[0] == aggs[1]`。

    真正钉住「聚合与重算相符」的是
    `test_aggregate_must_match_recomputation_from_manifests_own_records`；
    本条与它判别力重叠，保留是因为它描述的**场景**（passes_agree 在撒谎）
    对读者有意义。
    """
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)
    ev = _evidence("full", n_pass=2, files_verified=n, agg=agg, agree=True)
    ev["passes"][1]["aggregate_sha256"] = _sha("different")
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(source_verification_evidence=ev))


def test_snapshot_level_requires_exactly_one_pass_and_a_verified_mount_check():
    base = _valid_manifest()
    snap = dict(base["source_snapshot"], gmt_token=_GMT)
    sm = dict(base["source_mount"], gmt_token=_GMT)
    n, agg = len(base["files"]) + 1, _agg_of(base)
    ok_mount = {"gmt_token": _GMT, "verified_against_mount": True}
    for ev in (
        _evidence("snapshot", n_pass=2, files_verified=n, agg=agg, mount=ok_mount),
        _evidence("snapshot", n_pass=1, files_verified=n, agg=agg),           # 缺 mount_check
        _evidence("snapshot", n_pass=1, files_verified=n, agg=agg,
                  mount={"gmt_token": _GMT, "verified_against_mount": False}),
    ):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                source_snapshot=snap, source_mount=sm,
                source_verification="snapshot",
                source_verification_evidence=ev))


def test_files_verified_must_equal_len_files_plus_one():
    """⭐ O4-F13：是 2N+1 不是 2N。

    原文「已成功拷贝的文件数」的自然读法是 2N，与 O2-F12 写死的成员集合
    （files 每条 + staged_export_log 一条）互斥 —— **两边照哪个实现都会让
    另一边全红**。

    判别力：把判据写成 len(files)，本条必红。
    """
    base = _valid_manifest()
    agg = _agg_of(base)
    for wrong in (len(base["files"]), len(base["files"]) + 2, 0):
        with pytest.raises(ManifestInvalidError):
            validate_manifest(_valid_manifest(
                source_verification_evidence=_evidence(
                    "full", n_pass=2, files_verified=wrong, agg=agg, agree=True)))


def test_aggregate_must_match_recomputation_from_manifests_own_records():
    """⭐ 存根里的聚合必须与「拿 manifest 自己记的逐文件 sha256 重算」逐字相符。

    判别力：删掉重算比对，一份自填聚合的 manifest 就静默通过。
    （它挡的是截断/版本错位/字段缺失；**挡不住**手工伪造——那由 pilot 自己
    读源来挣，R17-F2。）
    """
    base = _valid_manifest()
    n = len(base["files"]) + 1
    with pytest.raises(ManifestInvalidError):
        validate_manifest(_valid_manifest(
            source_verification_evidence=_evidence(
                "full", n_pass=2, files_verified=n, agg=_sha("forged"), agree=True)))


@pytest.mark.parametrize("pass_values", [
    pytest.param((1, 1), id="duplicate_identity"),
    pytest.param((2, 1), id="reversed_order"),
    pytest.param((None, 2), id="none"),
    pytest.param((True, False), id="boolean"),
    pytest.param((7, 9), id="out_of_range"),
    pytest.param(("一", "二"), id="chinese_string"),
])
def test_full_level_rejects_malformed_pass_numbers(pass_values):
    """codex R1 唯一一条 finding：循环内「四个键都要在」的 `for key in (...)`
    只校验 `passes[i]["pass"]` **键存在**，从不校验**取值**。控制者实测证实
    以下六种畸形存根在 full 级（要求恰两趟）下**全部被放行**：两趟都写
    `pass: 1`（重复身份）/ 次序颠倒 `[2, 1]` / `pass: None` / `pass: True`、
    `False`（布尔）/ 越界 `[7, 9]` / 字符串 `["一", "二"]`。

    这个字段的存在意义就是标明「这是第几趟」：spec 第 737-739 行把形状钉死
    为 `{"pass": 1, …}, {"pass": 2, …}`；一份两条都标 `pass 1` 的记录**不是**
    两趟连续复校的记录，却能冒充它（R16-F1：存根的作用正是证明「那两趟全量
    哈希校验真的跑过、且结果一致」）。

    ⚠️ 每档只改 `pass` 这一个键，`files_verified` / `aggregate_sha256` 仍取自
    `_evidence(...)` 算出的合法基线——不会被别的判据顺带拦下（自查纪律①）。
    新判据排在循环内「四个键都要在」之后、`files_verified` 比对之前
    （自查纪律②）：删掉它，执行会直接走到 `files_verified`/`aggregate_sha256`
    比对，而这两项本档都没弄坏，因此**不会**被别的判据顶上——本条对新判据
    有干净的判别力（自查纪律③见下面的变异验证）。

    断言到具体文案片段（`.pass = ` + `必须是整数`），不只断异常类型——本文件
    这个循环里还有 files_verified / aggregate_sha256 / completed_at 三条重叠
    判据，只断类型分不出红的是哪一条。
    """
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)
    ev = _evidence("full", n_pass=2, files_verified=n, agg=agg, agree=True)
    for i, val in enumerate(pass_values):
        ev["passes"][i]["pass"] = val
    with pytest.raises(ManifestInvalidError) as ei:
        validate_manifest(_valid_manifest(source_verification_evidence=ev))
    assert ".pass = " in ei.value.detail
    assert "必须是整数" in ei.value.detail


def test_valid_pass_numbers_are_accepted_at_snapshot_and_full_level():
    """⭐ 正向放行档：合法的 `[1]`（snapshot）与 `[1, 2]`（full）必须被放行。

    ⚠️ 不是可选的：本仓栽过「全是『拒了』的套件让一个恒抛的守卫处处像在
    工作」——上面那条否定档全红只能证明新判据**拒了**东西，不能证明它拒得
    对；必须另配一条证明它对合法输入**放行**。

    判别力：把新判据错写成恒假（例如 `p["pass"] == i + 2`），本条两个断言都
    必红——合法的 `[1]` / `[1, 2]` 会被误拒。
    """
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)

    m_full = _valid_manifest(
        source_verification_evidence=_evidence(
            "full", n_pass=2, files_verified=n, agg=agg, agree=True))
    assert validate_manifest(m_full) == m_full

    snap = dict(base["source_snapshot"], gmt_token=_GMT)
    sm = dict(base["source_mount"], gmt_token=_GMT)
    m_snapshot = _valid_manifest(
        source_snapshot=snap, source_mount=sm, source_verification="snapshot",
        source_verification_evidence=_evidence(
            "snapshot", n_pass=1, files_verified=n, agg=agg,
            mount={"gmt_token": _GMT, "verified_against_mount": True}))
    assert validate_manifest(m_snapshot) == m_snapshot


def test_partial_evidence_is_always_readable_even_mid_crash():
    """⭐⭐ O4-F2：partial 级的 manifest **永远可读**。

    模拟「首次 fetch 拷到一半被 SIGKILL」：几百条 files 都在、**没有任何存根**
    （存根只能由批后的收尾复校产出）。若对 partial 也强制趟数/聚合一致性，
    读侧会 fail-closed 拒绝 → 而崩溃恢复明写在「读完并校验账本**之后**」→
    .inflight.json 回滚、幂等四象限、按股事务**一条都执行不到**，
    代价是一棵 2 GiB 的 staging。

    判别力：把 partial 也纳入趟数/聚合校验，本条必红。
    """
    m = _valid_manifest(
        source_verification="partial",
        source_verification_evidence={"level": "partial", "passes": []})
    del m["operator_attestation"]
    assert validate_manifest(m) == m


def test_partial_evidence_still_needs_the_two_structural_keys():
    """partial 宽容的是**一致性**，不是**形状**：level 与 passes 仍必须在。"""
    for bad in ({}, {"level": "partial"}, {"passes": []}):
        m = _valid_manifest(source_verification="partial",
                            source_verification_evidence=bad)
        m.pop("operator_attestation", None)
        with pytest.raises(ManifestInvalidError):
            validate_manifest(m)


def test_partial_evidence_level_must_match_source_verification():
    """⭐ M12：`{"level": "full", "passes": []}` 这个取值两个结构键都在，
    命中的其实是「evidence.level 必须与 source_verification 一致」那条判据，
    不是上一条测的「结构键缺失」——单独拆出来，测试名才对得上它实际验的东西
    （2026-08-26 整支评审指出：原先混进上一条参数表里名不副实）。
    """
    m = _valid_manifest(source_verification="partial",
                        source_verification_evidence={"level": "full", "passes": []})
    m.pop("operator_attestation", None)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_partial_with_nonempty_passes_is_rejected():
    """per-stock 提交时的取值写死为 passes: []（O4-F2）。带着趟数的 partial
    说明写侧没按写死的取值来。"""
    base = _valid_manifest()
    m = _valid_manifest(
        source_verification="partial",
        source_verification_evidence=_evidence(
            "partial", n_pass=1, files_verified=len(base["files"]) + 1,
            agg=_agg_of(base)))
    m.pop("operator_attestation", None)
    with pytest.raises(ManifestInvalidError):
        validate_manifest(m)


def test_unknown_top_level_keys_are_preserved_not_dropped():
    """⭐ O4-F10：读侧不认识的顶层键必须原样保留。

    这里用的正是 S3/S4 将要定义、而本片**不认识**的那些键——它们靠这条
    通道流转，因此**不需要 bump manifest_version**。

    判别力：把 validate_manifest 写成「只返回认识的键」（白名单投影），
    本条必红。
    """
    extras = {
        "failures": [{"stock_code": "600004.SH", "market": "SH",
                      "universe_idx": 1, "reason": "fetch_missing_file",
                      "attempts": 1}],
        "batches": [{"seed": "s-2026-08-24", "quota": {"SH": 120},
                     "added": ["600000.SH"]}],
        "inflight_rollbacks": {"1": 2},
        "quota": {"SH": 120, "SZ": 160, "BJ": 120},
        "committed_bytes": 8_000_000,
        "一个将来才会有的字段": {"任意": "结构"},
    }
    m = _valid_manifest(**extras)
    out = validate_manifest(m)
    for k, v in extras.items():
        assert out[k] == v, f"未知顶层键 {k!r} 被丢掉或改动了"


def test_validate_returns_the_same_object_not_a_copy():
    """返回的就是传进去的那个对象——避免调用方以为拿到了净化过的副本，
    转头把原对象写回磁盘。"""
    m = _valid_manifest()
    assert validate_manifest(m) is m


def _leaf_paths(obj, path=()):
    """枚举一份 manifest 里**每一个**可替换位置（含容器本身）。"""
    yield path
    if isinstance(obj, dict):
        for k, v in obj.items():
            yield from _leaf_paths(v, path + (k,))
    elif isinstance(obj, list):
        for i, v in enumerate(obj):
            yield from _leaf_paths(v, path + (i,))


def _set_at(obj, path, value):
    cur = obj
    for step in path[:-1]:
        cur = cur[step]
    cur[path[-1]] = value


def test_no_field_of_any_json_type_can_escape_as_a_raw_exception():
    """⭐⭐ **整族守卫**：把**任何**字段换成**任何** JSON 类型，读侧都必须给出
    `ManifestInvalidError` / `ManifestVersionError`，**绝不能抛原始异常**。

    codex R3 挖出的形态：`fetch_fatal_error.kind` 或 `errno` 被写成 list/dict 时，
    代码先做 `x in FATAL_KINDS`（frozenset）再验类型 → `TypeError: unhashable type`。
    于是一份被编辑坏的 manifest **不是**被 fail-closed 拒绝，而是让进程带着原始
    traceback 崩掉，`ManifestInvalidError.GUIDANCE` 那句「换新 staging + 新 seed
    重拉」一个字都印不出来——**守卫自己被它该抓的那种损坏弄坏了**（本仓已栽过
    同形态：机械检查器被损坏禁用了自身解析器 → 静默全绿）。

    ⚠️ **为什么写成整族扫描而不是 4 条点测**：控制者实测过 984 个组合，崩溃**恰好**
    只有那 4 个；但这个数字**会随字段增加而变化**。点测只钉住今天已知的 4 个，
    新字段照样能把这个洞重开。这条扫描对**将来新增的字段自动生效**。

    ⚠️ **防空转**：断言探测数有下限。若 `_leaf_paths` 哪天被改坏、只枚举出几个
    位置，这条测试会「零崩溃」通过而实际什么都没测——下限断言让它当场红。
    """
    bases = [
        _valid_manifest(),
        # ⚠️ kind 必须与 reason 相等，否则这个 base 自身即非法，
        # 新增的配对判据会**掩盖整条扫描**（上游判据掩盖下游档的老形态）。
        _valid_manifest(stopped_reason="source_path_escape",
                        fetch_fatal_error=_fatal(kind="source_path_escape")),
    ]
    for base in bases:
        _recompute_evidence(base)

    bad_values = {"list": [], "dict": {}, "null": None,
                  "int": 0, "str": "x", "bool": True}
    probed = 0
    escapes = []
    for base in bases:
        for path in list(_leaf_paths(base)):
            if not path:
                continue
            for name, value in bad_values.items():
                victim = copy.deepcopy(base)
                _set_at(victim, path, value)
                probed += 1
                try:
                    validate_manifest(victim)
                except (ManifestInvalidError, ManifestVersionError):
                    pass                      # 承诺的行为
                except Exception as exc:      # noqa: BLE001 —— 正是要抓这些
                    escapes.append(
                        f"{'.'.join(map(str, path))} = {name} → "
                        f"{type(exc).__name__}: {exc}")

    assert probed >= 900, (
        f"只探测了 {probed} 个组合（预期 900+）——_leaf_paths 可能被改坏了，"
        "这次运行对本判据零判别力")
    assert not escapes, (
        "以下字段的坏值逃出了 fail-closed，抛的是原始异常而不是 "
        "ManifestInvalidError：\n  " + "\n  ".join(escapes))


# ═════════════════════════════════════════════════════════════
# S2b Task 15：read_manifest —— 逐段无跟随读回并校验
# ═════════════════════════════════════════════════════════════
import fcntl
import os
import stat as _stat
import json as _json_rw

from qmt_fsroot import atomic_write_json, open_root, PathEscapeError
from qmt_manifest import read_manifest, lifecycle_snapshot, MANIFEST_NAME


def _staging(tmp_path, manifest=None, *, raw=None):
    """造一个 staging 目录并返回 `(path, stg_fd)`。调用方负责 `os.close`。"""
    d = tmp_path / "staging"
    d.mkdir()
    if raw is not None:
        (d / MANIFEST_NAME).write_text(raw, encoding="utf-8")
    elif manifest is not None:
        (d / MANIFEST_NAME).write_text(
            _json_rw.dumps(manifest, ensure_ascii=False), encoding="utf-8")
    return d, open_root(str(d))


def test_read_manifest_round_trips_a_valid_one(tmp_path):
    """正向放行档。

    ⚠️ 每一族「全是拒了」的档都必须配一条正向放行档，否则一个**恒抛**的
    实现会让整族看起来都在工作（本仓栽过）。
    """
    m = _valid_manifest()
    _d, fd = _staging(tmp_path, m)
    try:
        assert read_manifest(fd) == m
    finally:
        os.close(fd)


def test_read_manifest_returns_none_when_absent(tmp_path):
    """⭐ 引导态：manifest 不存在 ≠ manifest 坏了。

    判别力：把「不存在」也抛成 ManifestInvalidError，本条必红——而那会让
    「崩在归属标记落盘与首份 manifest 之间」这一档无法与畸形区分，
    一棵本可继续初始化的 staging 变成人工才能清理的状态（R60-F3）。
    """
    _d, fd = _staging(tmp_path)
    try:
        assert read_manifest(fd) is None
    finally:
        os.close(fd)


def test_read_manifest_rejects_truncated_json(tmp_path):
    """⭐ 截断的 manifest 往往仍是合法 JSON 的**前缀片段**。

    静默消费它 = 把 manifest 损坏伪装成「候选就这么多」（R1-F4）。
    """
    good = _json_rw.dumps(_valid_manifest(), ensure_ascii=False)
    _d, fd = _staging(tmp_path, raw=good[: len(good) // 2])
    try:
        with pytest.raises(ManifestInvalidError):
            read_manifest(fd)
    finally:
        os.close(fd)


def test_read_manifest_rejects_empty_file(tmp_path):
    _d, fd = _staging(tmp_path, raw="")
    try:
        with pytest.raises(ManifestInvalidError):
            read_manifest(fd)
    finally:
        os.close(fd)


def test_read_manifest_rejects_a_json_array(tmp_path):
    """合法 JSON 但不是对象。"""
    _d, fd = _staging(tmp_path, raw="[1,2,3]")
    try:
        with pytest.raises(ManifestInvalidError):
            read_manifest(fd)
    finally:
        os.close(fd)


def test_read_manifest_rejects_oversized_file(tmp_path, monkeypatch):
    """⭐ 不可信输入的大小上限（本片新增，非 spec 条款）：manifest 决定整棵
    staging 可不可信，读到 EOF 为止意味着一个被植入的几 GB 文件能把进程 OOM 掉，
    而不是得到一个干净的拒绝。与 S1 给归属标记设 `_MARKER_MAX_BYTES` 同源。

    判别力：删掉上限检查，本条必红。
    ⚠️ **本条区分不了「读中计数」与「只查 st_size 早拒」两种实现**（如实登记）：
    静态大文件两条路都拦得住。实现取**读中计数**——与 S1 逐字同规格，理由见
    `read_manifest` 的 docstring（`st_size` 是打开那一刻的快照，文件可以边读边长）。
    """
    import qmt_manifest as qm
    monkeypatch.setattr(qm, "_MANIFEST_MAX_BYTES", 100)
    _d, fd = _staging(tmp_path, _valid_manifest())      # 远超 100 字节
    try:
        with pytest.raises(ManifestInvalidError) as ei:
            read_manifest(fd)
        assert "过大" in str(ei.value)
    finally:
        os.close(fd)


def test_read_manifest_refuses_a_fifo_manifest_without_hanging(tmp_path):
    """⭐⭐ manifest 被换成 FIFO —— 必须**当场拒绝**，绝不能挂起。

    `open(O_RDONLY)` 打开 FIFO 会**一直阻塞等写入方**。本机实测（S2b Step 0
    M-S0-c）：去掉 `O_NONBLOCK` 后本条不是变红，而是 15 秒被闹钟杀掉、
    日志 0 字节——**工具永久挂起且不打印任何提示**，比崩溃更糟。
    这是「凡是本工具要打开的、可能被篡改的路径都必须经 open_regular_probe」
    的第四个执行点（S1 已有取锁 / 探测 / 读标记三个）。

    判别力：把 `open_regular_probe` 换回裸 `open_under(flags=O_RDONLY)`，
    本条**挂死**（而不是变红）。
    """
    d = tmp_path / "staging"
    d.mkdir()
    os.mkfifo(str(d / MANIFEST_NAME))
    fd = open_root(str(d))
    try:
        with pytest.raises(ManifestInvalidError) as ei:
            read_manifest(fd)
        assert "普通文件" in str(ei.value)
    finally:
        os.close(fd)


def test_read_manifest_refuses_a_directory_manifest(tmp_path):
    """⭐ manifest 被换成**目录** —— 必须得到干净的 ManifestInvalidError。

    本机实测：目录能被 `O_RDONLY|O_NOFOLLOW` 成功打开（`st_size=64`），
    随后 `os.read` 抛原始 `IsADirectoryError`——一份自称 fail-closed 的读侧
    校验于是带着原始 traceback 崩掉，`ManifestInvalidError` 那句恢复指引
    一个字都印不出来。**守卫自己被它该抓的那种损坏弄坏了**（S2-F9 同族，
    只是这次坏的不是 JSON 值的类型，而是磁盘对象的类型）。

    判别力：删掉 `S_ISREG` 检查，本条必红（抛 IsADirectoryError 而非本模块异常）。
    """
    d = tmp_path / "staging"
    d.mkdir()
    (d / MANIFEST_NAME).mkdir()
    fd = open_root(str(d))
    try:
        with pytest.raises(ManifestInvalidError) as ei:
            read_manifest(fd)
        assert "普通文件" in str(ei.value)
    finally:
        os.close(fd)


def test_read_manifest_lets_path_escape_bubble_up(tmp_path):
    """⭐ manifest 被换成指向 staging 之外的符号链接 → `open_under` 逐段
    `O_NOFOLLOW` 撞 ELOOP → **PathEscapeError 原样上浮**，不被降级成
    「manifest 畸形」。

    判别力：把 open_under 的异常 catch 成 ManifestInvalidError，本条必红——
    而那会把一次**信任边界破坏**报成「账本坏了」，恢复指引整个走错
    （R94-F2 同族）。处置（stopped_reason: staging_path_escape + rc≠0）由 S4/S5 负责。
    """
    outside = tmp_path / "outside.json"
    outside.write_text(_json_rw.dumps(_valid_manifest(), ensure_ascii=False),
                       encoding="utf-8")
    d = tmp_path / "staging"
    d.mkdir()
    (d / MANIFEST_NAME).symlink_to(outside)
    fd = open_root(str(d))
    try:
        with pytest.raises(PathEscapeError):
            read_manifest(fd)
    finally:
        os.close(fd)


def test_read_manifest_propagates_version_error_not_invalid(tmp_path):
    """版本三档必须原样穿过 read_manifest（两族异常不许在这一层被抹平）。"""
    _d, fd = _staging(tmp_path, _valid_manifest(manifest_version=99))
    try:
        with pytest.raises(ManifestVersionError) as ei:
            read_manifest(fd)
        assert ei.value.kind == "newer"
    finally:
        os.close(fd)


def test_lifecycle_snapshot_captures_only_the_three_keys():
    m = _valid_manifest(stopped_reason="staging_path_escape",
                        fetch_fatal_error=_fatal(),
                        stopped_reason_secondary="max_bytes")
    snap = lifecycle_snapshot(m)
    assert set(snap) == {"stopped_reason", "fetch_fatal_error",
                         "stopped_reason_secondary"}


def test_lifecycle_snapshot_of_a_clean_manifest_is_empty():
    assert lifecycle_snapshot(_valid_manifest()) == {}


# ═════════════════════════════════════════════════════════════
# S2b Task 16：commit_stock —— per-stock 提交够不到生命周期三字段
# ═════════════════════════════════════════════════════════════
from qmt_manifest import commit_stock, attest_staging_recheck


def _fcntl_cmd_spy(monkeypatch) -> list:
    """记录本次经过 `fcntl.fcntl` 的所有 cmd（用于证明走没走 F_FULLFSYNC）。"""
    calls = []
    real = fcntl.fcntl
    monkeypatch.setattr(
        fcntl, "fcntl",
        lambda fd, cmd, *a: (calls.append(cmd), real(fd, cmd, *a))[1],
    )
    return calls



def _expect(fd):
    """测试便利：就地取一份反映**当前**磁盘状态的运行凭据。

    ⚠️ 只用于**不针对凭据比对本身**的档；针对它的档要显式在正确的时刻
    `begin_run(fd)` 取凭据，否则本帮手会让那些档恒真。
    """
    return begin_run(fd)


def _rechecked(fd):
    """账本带着「必须做全量复校才能清」记录时的**正常起跑序列**：
    `begin_run` → 跑完整棵 staging 的全量复校 → 登记结论 → 才允许提交。

    ⚠️ 用它替换 `_expect(fd)` 的那几档，测的**仍是原来那件事**（生命周期三字段
    够不够得到），只是把起跑序列补成 spec P2-F3 要求的样子（codex R16 [high]）。
    """
    ledger = begin_run(fd)
    attest_staging_recheck(ledger, passed=True)
    return ledger


def test_commit_stock_writes_a_readable_manifest(tmp_path):
    """正向放行档：写出去的必须读得回来。"""
    m = _valid_manifest()
    _d, fd = _staging(tmp_path)
    try:
        written = commit_stock(fd, m, ledger=_expect(fd))
        # ⚠️ 比对**返回的那份**而不是入参：per-stock 提交会把 source_verification
        # 写死成 partial（spec §4.5:785，O4-F2），故与入参本就不同。
        assert read_manifest(fd) == written
        assert written["source_verification"] == "partial"
    finally:
        os.close(fd)


def test_commit_stock_cannot_change_lifecycle_fields(tmp_path):
    """⭐⭐ 核心不变量：即使调用方**故意**改了内存里的三个字段，
    磁盘上写出去的仍是 lifecycle 快照里的值。

    判别力：把实现写成 `atomic_write_json(fd, NAME, manifest)`（直接写入参），
    本条必红。这就是 spec §9-3s 说的「使规则可机械检验」——不是靠实施者记得别改。
    """
    prev = {"stopped_reason": "staging_path_escape",
            "fetch_fatal_error": _fatal()}
    poisoned = _valid_manifest(**prev)

    # 调用方「不小心」把 fatal 洗掉了
    del poisoned["fetch_fatal_error"]
    poisoned["stopped_reason"] = "max_bytes"

    _d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(**prev))       # 磁盘上是上一次留下的真相
        commit_stock(fd, poisoned, ledger=_rechecked(fd))
        on_disk = read_manifest(fd)
        assert on_disk["stopped_reason"] == "staging_path_escape"
        assert on_disk["fetch_fatal_error"] == _fatal()
    finally:
        os.close(fd)


def test_commit_stock_cannot_invent_lifecycle_fields(tmp_path):
    """反向档：一份**干净的** manifest，调用方硬塞一个 stopped_reason 进去 ——
    磁盘上必须仍然干净。

    没有这一条，「只在 lifecycle 有值时覆盖」的实现也能让上一条绿。
    **「剥」与「塞」是两个动作，各配一档，缺一会互相掩盖。**
    """
    poisoned = _valid_manifest(stopped_reason="max_bytes")
    _d, fd = _staging(tmp_path)
    try:
        commit_stock(fd, poisoned, ledger=_expect(fd))       # 启动时磁盘上是干净的
        assert "stopped_reason" not in read_manifest(fd)
    finally:
        os.close(fd)


def test_commit_stock_preserves_unknown_top_level_keys(tmp_path):
    """S3/S4 的 failures / batches 等经 per-stock 提交流转，不得被剥掉（O4-F10）。"""
    m = _valid_manifest(failures=[{"stock_code": "600004.SH", "attempts": 1}])
    m["committed_bytes"] = _min_bytes(m) + 123
    _d, fd = _staging(tmp_path)
    try:
        commit_stock(fd, m, ledger=_expect(fd))
        on_disk = read_manifest(fd)
        assert on_disk["failures"] == [{"stock_code": "600004.SH", "attempts": 1}]
        assert on_disk["committed_bytes"] == _min_bytes(m) + 123
    finally:
        os.close(fd)


def test_commit_stock_uses_full_fsync(tmp_path, monkeypatch):
    """manifest 提交按 O4-F11 定案走 F_FULLFSYNC（断电在威胁模型之内）。

    判别力：把 `full_sync=True` 去掉，本条在 macOS 上必红。
    ⚠️ Linux 上 `full_fsync` 本就退回 `os.fsync`，该平台上无判别力（如实登记）。
    **按平台分支，绝不 skip**——本仓 CI 把任何 skip 判失败。
    """
    calls = _fcntl_cmd_spy(monkeypatch)
    fsynced = []
    real_fsync = os.fsync
    monkeypatch.setattr(os, "fsync", lambda fd: (fsynced.append(fd), real_fsync(fd))[1])
    _d, fd = _staging(tmp_path)
    try:
        commit_stock(fd, _valid_manifest(), ledger=_expect(fd))
    finally:
        os.close(fd)
    if hasattr(fcntl, "F_FULLFSYNC"):
        assert fcntl.F_FULLFSYNC in calls
    else:
        assert fsynced


def test_commit_stock_is_atomic_leaving_no_tmp_files(tmp_path):
    """走 tmp → replace，落地后目录里不得有残留临时文件。"""
    d, fd = _staging(tmp_path)
    try:
        commit_stock(fd, _valid_manifest(), ledger=_expect(fd))
    finally:
        os.close(fd)
    assert sorted(p.name for p in d.iterdir()) == [MANIFEST_NAME]


# ═════════════════════════════════════════════════════════════
# S2b Task 17：收尾生命周期决策表（纯函数）
# ═════════════════════════════════════════════════════════════
from qmt_manifest import (
    FinalOutcome, clean_finish, max_bytes_stop, escape_stop,
    resolve_final_lifecycle, SkipVerifyWithEscapeError,
)


def _prev(fatal=None, reason=None, secondary=None):
    m = _valid_manifest()
    if reason is not None:
        m["stopped_reason"] = reason
    if fatal is not None:
        m["fetch_fatal_error"] = fatal
    if secondary is not None:
        m["stopped_reason_secondary"] = secondary
    return m


# ── 上次没有 fatal ────────────────────────────────────────────
def test_clean_finish_on_a_clean_manifest_clears_stopped_reason():
    assert resolve_final_lifecycle(_prev(), clean_finish()) == {}


def test_max_bytes_on_a_clean_manifest_records_max_bytes():
    assert resolve_final_lifecycle(_prev(), max_bytes_stop()) == {
        "stopped_reason": "max_bytes"}


def test_clean_finish_drops_a_stale_max_bytes_reason():
    """上次是干净的容量停止，这次跑完了 → 那条 stopped_reason 该消失。"""
    assert resolve_final_lifecycle(_prev(reason="max_bytes"), clean_finish()) == {}


# ── 本次撞 escape ─────────────────────────────────────────────
def test_escape_stop_overwrites_everything():
    """本次又撞 escape → 写入本次的四字段并清掉 secondary。

    ⚠️ 2026-08-30 订正方向：原本测的是 `staging → source`，而那恰恰是
    **唯一不许覆盖**的方向（codex R3 [high]：清除 staging 逃逸另需全量复校，
    用只需一道前提的 source 逃逸覆盖它 = 把那道门取消）。原样保留这条断言
    等于把一个被证明有洞的行为焊死成回归钉。
    改用 `source → staging`（升级方向，新状态更严），
    「覆盖」这件事照样被钉住；不许覆盖的那个方向由
    `test_a_source_escape_never_replaces_an_unresolved_staging_escape` 承担。
    """
    out = escape_stop(kind="staging_path_escape",
                      relative_path="1分钟K线_前复权/x.csv",
                      component="1分钟K线_前复权", errno="ENOTDIR")
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(kind="source_path_escape"), reason="source_path_escape",
              secondary="max_bytes"), out)
    assert got == {
        "stopped_reason": "staging_path_escape",
        "fetch_fatal_error": {"kind": "staging_path_escape",
                              "relative_path": "1分钟K线_前复权/x.csv",
                              "component": "1分钟K线_前复权", "errno": "ENOTDIR"},
    }
    assert "stopped_reason_secondary" not in got


# ── ⭐⭐ max_bytes 绝不洗白 escape（O4-F1）────────────────────
def test_max_bytes_never_launders_a_retained_escape():
    """⭐⭐ 本片最危险的一档：Run1 撞 escape，Run2 触顶。

    若把 stopped_reason 改写成 max_bytes，pilot 读到就放行，那 56 只从未被
    复校过的股照常消费——一次被证明破坏的信任边界被一次容量停止洗白成
    合法凭据。

    判别力：把实现写成「max_bytes 一律覆盖 stopped_reason」，本条必红。
    """
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(), reason="staging_path_escape"), max_bytes_stop())
    assert got["stopped_reason"] == "staging_path_escape"      # 未被覆盖
    assert got["fetch_fatal_error"] == _fatal()                # 原样保留
    assert got["stopped_reason_secondary"] == "max_bytes"      # 只作诊断附注


# ── ⭐ 清除的谓词是「证明干净」而非「本次没撞」（O2-F7）───────
def test_clean_finish_without_revisiting_the_fatal_path_keeps_the_fatal():
    """⭐ 反例场景：上次 staging_path_escape 记了 56 只股，操作者重建目录，
    本次新股走**新建目录**全部成功、收尾复校只对**源**重算——
    从不回读那 56 只股。「本次没撞 escape」成立，但什么都没被证明干净。

    判别力：把清除条件写成「本次没撞 escape」，本条必红。
    """
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(), reason="staging_path_escape"),
        clean_finish(revisited_fatal_path=False))
    assert got["fetch_fatal_error"] == _fatal()
    assert got["stopped_reason"] == "staging_path_escape"


def test_source_escape_clears_after_revisiting_that_path():
    """source_path_escape 只要前提①（重走过那条路径）——
    前提②（staging 全量复校）是 staging_path_escape **另加**的。"""
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(kind="source_path_escape"), reason="source_path_escape"),
        clean_finish(revisited_fatal_path=True))
    assert got == {}


def test_staging_escape_clears_only_after_a_passing_full_recheck():
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(), reason="staging_path_escape"),
        clean_finish(revisited_fatal_path=True, staging_recheck="passed"))
    assert got == {}


def test_staging_escape_with_failing_recheck_keeps_fatal_and_renames_reason():
    """⭐ P2-F3：此前完全未定义 → 不可解 staging。
    保留 fatal、覆盖 stopped_reason 为 staging_recheck_failed。

    ⭐ 这一档也是 `kind` 与 `stopped_reason` **必须解耦**的唯一理由（O4-F3）：
    kind 仍是 staging_path_escape，reason 已换成 recheck_failed。
    """
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(), reason="staging_path_escape"),
        clean_finish(revisited_fatal_path=True, staging_recheck="failed"))
    assert got["fetch_fatal_error"] == _fatal()
    assert got["fetch_fatal_error"]["kind"] == "staging_path_escape"
    assert got["stopped_reason"] == "staging_recheck_failed"


def test_a_failing_staging_recheck_blocks_clearing_even_for_a_source_escape():
    """⭐ 计划原文照抄会留一个洞（spec 对这一格没写）：上次是 source_path_escape、
    本次重走过那条路径，但操作者跑的 staging 全量复校**失败了** ——
    计划的分支次序（先判 kind 再判复校结果）会走到 `return {}`，
    **把 fatal 清掉、且把复校失败这个信号一起丢掉**，
    于是一棵已被证明与账本对不上的 staging 拿到干净标签。

    改法是把「复校失败」提到 kind 判断**之前**：复校失败一律不清除。
    双向都问过：①它只增加拒绝，畸形溜不过去；②被它拦下的唯一新情形就是
    「staging 复校失败却要清 fatal」，那不是合法状态。

    判别力：把这两句挪回 kind 判断之后，本条必红。
    """
    got = resolve_final_lifecycle(
        _prev(fatal=_fatal(kind="source_path_escape"), reason="source_path_escape"),
        clean_finish(revisited_fatal_path=True, staging_recheck="failed"))
    assert got["fetch_fatal_error"]["kind"] == "source_path_escape"
    assert got["stopped_reason"] == "staging_recheck_failed"


def test_skipping_the_recheck_on_a_staging_escape_manifest_is_refused():
    """⭐ P2-F3：--skip-existing-verify 与「manifest 带 escape 记录」互斥。

    不拒的话：第 1 次带 flag 跑清掉 fatal、标 partial（看似安全），
    第 2 次不带 flag 跑时收尾复校**只重算源、从不回读 staging** →
    **一棵被证明动过、且从未被复校过的 staging 拿到了出货级 full 标签**。

    判别力：把这一档实现成「当作 passed 清除」或「当作没重走过保留」，
    本条必红——前者是那条出货级假凭据，后者会让 fatal 永远清不掉。
    """
    with pytest.raises(SkipVerifyWithEscapeError):
        resolve_final_lifecycle(
            _prev(fatal=_fatal(), reason="staging_path_escape"),
            clean_finish(revisited_fatal_path=True, staging_recheck=None))


# ── 输入自相矛盾时不许产出非法 manifest ──────────────────────
def test_resolve_refuses_a_manifest_with_a_fatal_but_no_stopped_reason():
    """⭐ 写侧/读侧配对家族的第 N 次：读侧明写「有 fetch_fatal_error 却没有
    stopped_reason」非法。计划原文用 `if prev_reason is not None:` 兜着，
    于是这种自相矛盾的输入会**安静地产出一份读侧判非法的 manifest**
    ——一个合规的写者写出自己读不回来的账本。

    改为当场拒绝：真实路径上 prev 来自 read_manifest（已保证配对成立），
    故这一条不会误杀任何合法状态；而那两个 `is not None` 分支本身
    **没有任何测试钉得住**（S1：一道钉不住的守卫是负债不是资产）。

    判别力：把这条守卫删掉，本条必红。
    """
    for outcome in (clean_finish(), max_bytes_stop(),
                    clean_finish(revisited_fatal_path=True, staging_recheck="passed")):
        with pytest.raises(ManifestInvalidError, match="stopped_reason"):
            resolve_final_lifecycle({"fetch_fatal_error": _fatal()}, outcome)


# ── 构造期就排除非法组合 ──────────────────────────────────────
def test_escape_stop_rejects_a_kind_outside_the_enum():
    for bad in ("staging_recheck_failed", "max_bytes", ""):
        with pytest.raises(ValueError):
            escape_stop(kind=bad, relative_path="x", component="c", errno="ELOOP")


def test_escape_stop_rejects_an_errno_outside_the_enum():
    with pytest.raises(ValueError):
        escape_stop(kind="staging_path_escape", relative_path="x",
                    component="c", errno="EACCES")


def test_escape_stop_rejects_non_string_path_fields():
    """⭐ 「非法组合在构造期就被排除」这句话必须对**类型**也成立。

    只查 `not relative_path` 时，`relative_path=123` 一路通过构造、通过决策表，
    直到 `commit_final` 把它写上磁盘，才在**下一次读**时被判非法 ——
    又一次「一个合规的写者产出的 manifest 被读者判非法」。

    判别力：把 isinstance 检查删掉，本条必红。
    """
    for bad in (123, None, ["x"], {"a": 1}, True):
        with pytest.raises(ValueError):
            escape_stop(kind="staging_path_escape", relative_path=bad,
                        component="c", errno="ELOOP")
        with pytest.raises(ValueError):
            escape_stop(kind="staging_path_escape", relative_path="x",
                        component=bad, errno="ELOOP")


def test_clean_finish_rejects_an_unknown_recheck_verdict():
    for bad in ("ok", "PASSED", True):
        with pytest.raises(ValueError):
            clean_finish(revisited_fatal_path=True, staging_recheck=bad)


def test_final_outcome_rejects_a_kind_outside_the_three():
    """⭐ `FinalOutcome` 是公开的 dataclass，可以被直接构造。

    不校验 kind 的话，`FinalOutcome(kind="whatever")` 会一路落到「上次没 fatal
    → 返回 {}」那一支，被**静默当成干净跑完**——安静的那种错。

    判别力：删掉 __post_init__ 的校验，本条必红。
    """
    for bad in ("whatever", "", "Clean", None):
        with pytest.raises(ValueError):
            FinalOutcome(kind=bad)
    for good in ("clean", "max_bytes"):
        assert FinalOutcome(kind=good).kind == good


def test_max_bytes_stop_takes_no_clearing_preconditions():
    """⭐ 计划原文给 `max_bytes_stop` 也开了 revisited_fatal_path /
    staging_recheck 两个参数，而决策表对 max_bytes 这一支**根本不看它们**
    （O4-F1：容量停止一律不清除）。可传而被静默忽略 = 安静的错。

    正确做法是让它**不可表达**：这两个参数从签名里去掉。

    判别力：把参数加回去，本条必红。
    """
    with pytest.raises(TypeError):
        max_bytes_stop(revisited_fatal_path=True)
    with pytest.raises(TypeError):
        max_bytes_stop(staging_recheck="passed")


def test_every_resolved_state_passes_the_read_side_validator():
    """⭐⭐ 写侧/读侧配对钉：决策表吐出的**每一种**状态，塞回 manifest 后
    都必须能过读侧校验。

    这是 R94-F2 / O4-F13 / S2-F3 / S2-F4 那个家族（写侧形状与读侧要求不配对）
    的**机械防线**：任何一支的输出若读侧不认，一个合规的写者就会产出被自己
    判非法的 manifest。
    """
    cases = [
        (_prev(), clean_finish()),
        (_prev(), max_bytes_stop()),
        (_prev(reason="max_bytes"), clean_finish()),
        (_prev(fatal=_fatal(), reason="staging_path_escape"), max_bytes_stop()),
        (_prev(fatal=_fatal(), reason="staging_path_escape", secondary="max_bytes"),
         max_bytes_stop()),
        (_prev(fatal=_fatal(), reason="staging_path_escape"),
         clean_finish(revisited_fatal_path=False)),
        (_prev(fatal=_fatal(), reason="staging_path_escape"),
         clean_finish(revisited_fatal_path=True, staging_recheck="passed")),
        (_prev(fatal=_fatal(), reason="staging_path_escape"),
         clean_finish(revisited_fatal_path=True, staging_recheck="failed")),
        (_prev(fatal=_fatal(kind="source_path_escape"), reason="source_path_escape"),
         clean_finish(revisited_fatal_path=True)),
        (_prev(fatal=_fatal(kind="source_path_escape"), reason="source_path_escape"),
         clean_finish(revisited_fatal_path=True, staging_recheck="failed")),
        (_prev(), escape_stop(kind="staging_path_escape", relative_path="a/b.csv",
                              component="a", errno="ELOOP")),
        (_prev(fatal=_fatal(), reason="staging_path_escape", secondary="max_bytes"),
         escape_stop(kind="source_path_escape", relative_path="a/b.csv",
                     component="a", errno="ENOTDIR")),
    ]
    for prev, outcome in cases:
        new_lc = resolve_final_lifecycle(prev, outcome)
        merged = {k: v for k, v in prev.items() if k not in LIFECYCLE_KEYS}
        merged.update(new_lc)
        assert validate_manifest(merged) is merged


# ═════════════════════════════════════════════════════════════
# S2b Task 18：commit_final —— 唯一能动生命周期字段的落盘入口
# ═════════════════════════════════════════════════════════════
from qmt_manifest import RecoveryScope, RunLedger, begin_run, commit_final


def test_commit_final_writes_a_readable_manifest(tmp_path):
    """正向放行档。"""
    _d, fd = _staging(tmp_path)
    try:
        startup = begin_run(fd)
        written = commit_final(fd, _valid_manifest(), ledger=startup, outcome=clean_finish())
        assert read_manifest(fd) == written
    finally:
        os.close(fd)


def test_commit_final_clears_the_fatal_when_proven_clean(tmp_path):
    """⭐ 与 commit_stock 的权限差：收尾提交**能**清除。"""
    m = _valid_manifest(fetch_fatal_error=_fatal(kind="source_path_escape"),
                        stopped_reason="source_path_escape")
    _d, fd = _staging(tmp_path)
    try:
        # ⚠️ 凭据取自**磁盘**（R5 high B），故必须先把这份账本真正落盘；
        # 只放在内存里的话本档会因为「决策表看不到 fatal」而恒真。
        _seed_disk(fd, m)
        startup = begin_run(fd)
        commit_final(fd, _valid_manifest(),
                     ledger=startup, outcome=clean_finish(revisited_fatal_path=True))
        on_disk = read_manifest(fd)
        assert "fetch_fatal_error" not in on_disk
        assert "stopped_reason" not in on_disk
    finally:
        os.close(fd)


def test_commit_final_keeps_the_fatal_when_not_proven(tmp_path):
    m = _valid_manifest(fetch_fatal_error=_fatal(), stopped_reason="staging_path_escape")
    _d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, m)
        startup = begin_run(fd)
        commit_final(fd, _valid_manifest(),
                     ledger=startup, outcome=clean_finish(revisited_fatal_path=False))
        on_disk = read_manifest(fd)
        assert on_disk["fetch_fatal_error"] == _fatal()
        assert on_disk["stopped_reason"] == "staging_path_escape"
    finally:
        os.close(fd)


def test_commit_final_ignores_lifecycle_fields_already_in_the_passed_manifest(tmp_path):
    """⭐ 与 commit_stock 同源的结构性保证：写出去的三个字段**只能**来自决策表，
    绝不来自调用方内存里那份 manifest 的直接赋值。

    这里内存里带着 escape、本次是容量触顶——磁盘上应当出现的是「保留 escape +
    另记 secondary」，因为决策表看的是 manifest 里**上一次**的 fatal。

    判别力：把实现写成 `payload = dict(manifest)` 而不先剥 LIFECYCLE_KEYS，
    `stopped_reason_secondary` 那条断言仍会绿（决策表塞得回去），但把它改成
    「内存里预先带一个假的 secondary」就能分辨——故本档预置一个假 secondary。
    """
    m = _valid_manifest(fetch_fatal_error=_fatal(),
                        stopped_reason="staging_path_escape")
    _d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, m)
        startup = begin_run(fd)
        attest_staging_recheck(startup, passed=True)         # 本轮复校跑过且通过
        polluted = _valid_manifest()
        polluted["stopped_reason_secondary"] = "max_bytes"   # 内存里预置的陈旧附注
        commit_final(fd, polluted, ledger=startup, outcome=clean_finish(revisited_fatal_path=True,
                                                        staging_recheck="passed"))
        on_disk = read_manifest(fd)
        assert "fetch_fatal_error" not in on_disk
        assert "stopped_reason" not in on_disk
        # ⭐ 决策表这一支返回 {}，故内存里那条陈旧的 secondary 必须被剥掉
        assert "stopped_reason_secondary" not in on_disk
    finally:
        os.close(fd)


def test_commit_final_uses_full_fsync(tmp_path, monkeypatch):
    """manifest 提交按 O4-F11 定案走 F_FULLFSYNC。

    ⚠️ Linux 上 `full_fsync` 本就退回 `os.fsync`，该平台上无判别力（如实登记）。
    """
    calls = _fcntl_cmd_spy(monkeypatch)
    fsynced = []
    real_fsync = os.fsync
    monkeypatch.setattr(os, "fsync", lambda fd: (fsynced.append(fd), real_fsync(fd))[1])
    _d, fd = _staging(tmp_path)
    try:
        startup = begin_run(fd)
        commit_final(fd, _valid_manifest(), ledger=startup, outcome=clean_finish())
    finally:
        os.close(fd)
    if hasattr(fcntl, "F_FULLFSYNC"):
        assert fcntl.F_FULLFSYNC in calls
    else:
        assert fsynced


def test_commit_final_refuses_skip_verify_with_escape_and_writes_nothing(tmp_path):
    """⭐ P2-F3 的落盘侧：拒绝时**一个字节都不写**。

    判别力：把 resolve 的调用放在写入之后，本条必红。
    """
    m = _valid_manifest(fetch_fatal_error=_fatal(), stopped_reason="staging_path_escape")
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, m)
        startup = begin_run(fd)
        before = (d / MANIFEST_NAME).read_bytes()
        with pytest.raises(SkipVerifyWithEscapeError):
            commit_final(fd, _valid_manifest(),
                         ledger=startup, outcome=clean_finish(revisited_fatal_path=True))
        # 拒绝时一个字节都不写：磁盘上那份必须逐字节未变
        assert (d / MANIFEST_NAME).read_bytes() == before
        assert sorted(p.name for p in d.iterdir()) == [MANIFEST_NAME]
    finally:
        os.close(fd)


def test_full_round_trip_stock_commits_then_final(tmp_path):
    """⭐⭐ 端到端不变量：一次带着 escape 记录的运行里，
    **任意多次 per-stock 提交都动不了 fatal，只有收尾那一次能**。
    """
    start = _valid_manifest(fetch_fatal_error=_fatal(),
                            stopped_reason="staging_path_escape")
    _d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, start)                    # 上一次运行留下的账本
        startup = begin_run(fd)                  # ⚠️ 整轮共用同一份凭据
        attest_staging_recheck(startup, passed=True)   # 复校先于任何提交（P2-F3）
        for _ in range(3):                       # 三次 per-stock 提交
            commit_stock(fd, start, ledger=startup)
            assert read_manifest(fd)["fetch_fatal_error"] == _fatal()
        commit_final(fd, start, ledger=startup,
                     outcome=clean_finish(revisited_fatal_path=True,
                                          staging_recheck="passed"))
        assert "fetch_fatal_error" not in read_manifest(fd)
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# S2b 收口：机械化全量 sweep 挖出的「无任何测试隔离守护」的四条判据
#
# sweep 做法：把模块里每个 `_require*` 调用的第一个实参改成恒真值，各跑一遍。
# 84 个判据里 12 条变异后仍绿，逐条核归因后分四类：
#   ① 邻居兜底（6 条）——非法值撞不过下游那条更强的判据，登记不修：
#      L262/L449 sha 格式（两处必须相等）、L330 层内 idx 唯一（code 唯一 + 交叉核对）、
#      L395/L397 files 的 code/period（文件名解析一致性）、L623 存根 sha 格式（须等于重算值）
#   ② 等价变异（1 条）——L324「后缀与层一致」与交叉核对结构上重叠，S2a 已登记（M19）
#   ③ 已写明的恒真断言（1 条）——L644 两趟聚合相等，S2a 变异证实，保留作防御性冗余
#   ④ **真的没人守（4 条）**——结构上造得出专属档，按纪律就该补，即下面四条
#
# ⚠️ 为什么 984 组合那条整族扫描探不到它们：它只断言「若抛异常则必须是本模块的族」，
# **不断言「必须抛」**。守卫被变空之后不抛任何异常，那条扫描照样绿。
# 且它做的是「替换值」，从不做「删键」——L263 那种缺键的形态它够不着。
# ═════════════════════════════════════════════════════════════


def test_source_snapshot_without_universe_is_rejected_not_a_raw_keyerror():
    """L263：缺 `source_snapshot.universe` 必须是 ManifestInvalidError。

    判别力：把那条 `_require("universe" in snap, …)` 变空，本条必红——
    且红的形态是**原始 KeyError**，恢复指引一个字都印不出来（S2-F9 同族）。
    """
    m = _valid_manifest()
    del m["source_snapshot"]["universe"]
    with pytest.raises(ManifestInvalidError, match="universe"):
        validate_manifest(m)


def test_fatal_relative_path_must_not_be_empty():
    """L507：`fetch_fatal_error.relative_path` 为空串必须被拒。

    空串是「写侧只落了一半」的典型形态——四字段都在、值却是空的，
    恢复指引会印出「路径 ''」这种什么都没说的东西。
    判别力：把那条 `_require_nonempty_str` 变空，本条必红。
    """
    m = _valid_manifest(stopped_reason="staging_path_escape",
                        fetch_fatal_error=_fatal())
    m["fetch_fatal_error"]["relative_path"] = ""
    with pytest.raises(ManifestInvalidError, match="relative_path"):
        validate_manifest(m)


def test_fatal_component_must_not_be_empty():
    """L508：`fetch_fatal_error.component` 为空串必须被拒。

    `component` 是「哪一段被换掉了」——空串等于没记，
    而它正是操作者唯一能据以定位现场的字段。
    判别力：把那条 `_require_nonempty_str` 变空，本条必红。
    """
    m = _valid_manifest(stopped_reason="staging_path_escape",
                        fetch_fatal_error=_fatal())
    m["fetch_fatal_error"]["component"] = ""
    with pytest.raises(ManifestInvalidError, match="component"):
        validate_manifest(m)


def test_evidence_pass_completed_at_must_not_be_empty():
    """L627：`passes[].completed_at` 为空串必须被拒。

    R16-F1 造这份存根的全部理由是证明那两趟**真的跑过**；
    没有时间戳的一趟，「跑过」这件事就没有任何可核对的痕迹。
    判别力：把那条 `_require_nonempty_str` 变空，本条必红。
    """
    m = _valid_manifest()
    m["source_verification_evidence"]["passes"][0]["completed_at"] = ""
    with pytest.raises(ManifestInvalidError, match="completed_at"):
        validate_manifest(m)


# ═════════════════════════════════════════════════════════════
# codex R1 的三条 high（本机端到端复现后修复）
#
# 共同形态：**结构性保证被「可变的嵌套状态」与「没被校验的字段」绕过**。
# 这是「按字段穷尽而非按判据句穷尽」的又一次——我校验了想到的那几个字段
# （kind / staging_recheck / relative_path / component），漏了 revisited_fatal_path；
# 我拷贝了顶层的三个键，漏了它们**里面**那一层。
# ═════════════════════════════════════════════════════════════


def test_lifecycle_snapshot_does_not_alias_the_manifests_nested_fatal(tmp_path):
    """⭐⭐ [high #1] 快照只拷了顶层映射，`fetch_fatal_error` 仍是**同一个**可变 dict。

    端到端复现（本机真跑）：取完快照后改 `manifest["fetch_fatal_error"]["kind"]`，
    per-stock 提交把改过的值**写进了磁盘**——Task 16 那条「调用方即使污染了内存里
    的 manifest 也写不进磁盘」的核心不变量被绕过。

    后果链不止于此：`kind` 从 `staging_path_escape` 被改成 `source_path_escape`
    之后仍能过读侧校验，而 source escape 的清除**只要前提①**（不需要 staging 全量
    复校）→ 下一次收尾提交就能把它清掉。**一棵被证明动过的树被洗成干净凭据。**

    判别力：把 `lifecycle_snapshot` 改回浅拷贝，本条必红。
    """
    m = _valid_manifest(stopped_reason="staging_path_escape",
                        fetch_fatal_error=_fatal())
    snap = lifecycle_snapshot(m)
    assert snap["fetch_fatal_error"] is not m["fetch_fatal_error"]

    m["fetch_fatal_error"]["kind"] = "source_path_escape"      # 取完快照后再污染
    _d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(stopped_reason="staging_path_escape",
                                       fetch_fatal_error=_fatal()))
        commit_stock(fd, m, ledger=_rechecked(fd))
        assert read_manifest(fd)["fetch_fatal_error"]["kind"] == "staging_path_escape"
    finally:
        os.close(fd)


def test_resolve_final_lifecycle_does_not_alias_the_input_fatal():
    """[high #1 同族] 决策表保留 fatal 时不得把**输入那个对象**递出去。

    否则调用方改一下输入，已经算好的「新状态」跟着变——纯函数的结论
    在被写盘之前就可能被改掉。

    判别力：把两处 `deepcopy(prev_fatal)` 改回 `prev_fatal`，本条必红。
    """
    prev = _prev(fatal=_fatal(), reason="staging_path_escape")
    for outcome in (max_bytes_stop(), clean_finish(revisited_fatal_path=False),
                    clean_finish(revisited_fatal_path=True, staging_recheck="failed")):
        got = resolve_final_lifecycle(prev, outcome)
        assert got["fetch_fatal_error"] is not prev["fetch_fatal_error"]
        assert got["fetch_fatal_error"] == _fatal()


def test_revisited_fatal_path_must_be_a_real_bool():
    """⭐⭐ [high #2] `revisited_fatal_path` 从来没被校验过类型。

    本机复现：`clean_finish(revisited_fatal_path="false")` 被接受，
    而非空字符串是**真值** → 决策表当成「重走过那条路径」→
    **无凭无据就把 source escape 的 fatal 清掉了**。
    命令行/配置里传进来的 `"false"` 是这条路上最自然的形态。

    判别力：删掉 bool 校验，本条必红。
    """
    for bad in ("false", "true", "", 0, 1, None, [], {}):
        with pytest.raises(ValueError, match="revisited_fatal_path"):
            clean_finish(revisited_fatal_path=bad)
    for good in (True, False):
        assert clean_finish(revisited_fatal_path=good).revisited_fatal_path is good


def test_escape_evidence_cannot_be_mutated_after_construction():
    """⭐ [high #2 同族] `escape` 是个可变 dict 塞进 frozen dataclass ——
    构造期校验形同虚设：构造完再改一下就绕过去了（本机复现改成了 `bogus`）。

    判别力：把 MappingProxyType 换回裸 dict，本条必红。
    """
    e = escape_stop(kind="staging_path_escape", relative_path="a/b.csv",
                    component="a", errno="ELOOP")
    with pytest.raises(TypeError):
        e.escape["kind"] = "bogus"
    assert e.escape["kind"] == "staging_path_escape"


def test_final_outcome_enforces_the_kind_escape_pairing():
    """⭐ [high #2 同族] 跨字段不变量必须在 `__post_init__` 里兑现，
    否则**直接构造**这条路上全部校验都不存在。

    - `kind="escape"` 却没带证据 → 决策表里只剩一句 `assert`（`python -O` 下会被剥掉）；
    - `kind="clean"` 却带着证据 → 那份证据被**静默忽略**。

    判别力：删掉这两条配对校验，本条必红。
    """
    with pytest.raises(ValueError, match="escape"):
        FinalOutcome(kind="escape")
    with pytest.raises(ValueError, match="escape"):
        FinalOutcome(kind="clean", escape={"kind": "staging_path_escape",
                                           "relative_path": "a", "component": "a",
                                           "errno": "ELOOP"})


def test_final_outcome_validates_escape_evidence_on_direct_construction():
    """⭐ [high #2 同族] 校验必须落在 `__post_init__`，不能只落在 `escape_stop`。

    「守卫立在工厂而对象可以绕过工厂构造 = 守卫不存在」——本仓已栽过同形态
    （守卫立在调用方而 open() 发生在被调方）。

    判别力：把校验搬回 escape_stop、只留工厂那一份，本条必红。
    """
    ok = {"kind": "staging_path_escape", "relative_path": "a/b.csv",
          "component": "a", "errno": "ELOOP"}
    for key, bad in [("kind", "max_bytes"), ("errno", "EACCES"),
                     ("relative_path", ""), ("component", 123),
                     ("relative_path", None)]:
        broken = dict(ok, **{key: bad})
        with pytest.raises(ValueError):
            FinalOutcome(kind="escape", escape=broken)
    with pytest.raises(ValueError):
        FinalOutcome(kind="escape", escape=dict(ok, extra=1))     # 多余字段
    assert FinalOutcome(kind="escape", escape=ok).escape["kind"] == "staging_path_escape"


# ═════════════════════════════════════════════════════════════
# codex R2 的两条 high（本机复现后修复），外加按判据穷尽挖出的同族两条
#
# 家族 A：**读侧接受了写侧根本产不出的生命周期组合**（S2-F7 那个方向：
#         畸形被放行 · 安静）。修法是把「写侧能产出哪些组合」列全，
#         读侧照单收口。
# 家族 B：**提交入口能写出一份自己读不回来的账本**（R94-F2/O4-F13/S2-F3/
#         S2-F4/S2-F5 那个家族的第六次，只是这次跨的是「写入口与读入口」）。
#         修法是落盘前先过一遍读侧校验——让坏状态不可表达，而不是靠调用方小心。
# ═════════════════════════════════════════════════════════════


def _pair(reason, kind):
    return _valid_manifest(stopped_reason=reason, fetch_fatal_error=_fatal(kind=kind))


def test_reader_rejects_an_escape_reason_that_disagrees_with_the_fatal_kind():
    """⭐⭐ [R2 high #1] `stopped_reason="staging_path_escape"` 配
    `fetch_fatal_error.kind="source_path_escape"` 此前**被放行**。

    后果（本机复现）：决策表只看 `kind`，于是这份账本走
    `clean_finish(revisited_fatal_path=True, staging_recheck=None)` 时
    **绕过了 staging 全量复校**（那是 P2-F3 无条件要求的）直接 `return {}`，
    把粘性的 fatal 证据删掉 —— 一棵被证明动过的树拿到干净标签。
    改一个字段的 6 个字符就能做到，而「有人动过 staging」正是本模块的威胁模型。

    判别力：删掉这条配对判据，本条必红。
    """
    for reason, kind in [("staging_path_escape", "source_path_escape"),
                         ("source_path_escape", "staging_path_escape")]:
        with pytest.raises(ManifestInvalidError, match="fetch_fatal_error.kind"):
            validate_manifest(_pair(reason, kind))


def test_reader_still_accepts_the_one_legitimately_decoupled_pair():
    """⭐ 方向②（合法状态不得被判死）：`staging_recheck_failed` 是 spec 明写的
    **唯一**一种 `kind` 与 `stopped_reason` 解耦的状态（O4-F3）——
    「保留 fatal + 换 stopped_reason」在「kind 恒等于 reason」下结构上不可表达。

    两种 kind 都必须放行：复校失败这件事与「上次为什么出事」无关。
    """
    for kind in ("staging_path_escape", "source_path_escape"):
        m = _pair("staging_recheck_failed", kind)
        assert validate_manifest(m) is m


def test_reader_rejects_a_fatal_paired_with_a_reason_that_does_not_require_it():
    """⭐ 同族（按判据穷尽挖出，非评审报告的那一处）：
    读侧只查了「reason 要求 fatal ⇒ fatal 在」，**反向没查**——
    于是 `(stopped_reason="max_bytes", fetch_fatal_error=…)` 被放行，
    而决策表任何一支都产不出它。

    方向②：写侧带 fatal 时，reason 只可能是那三个之一
    （分支①写 escape 值、复校失败那支写 staging_recheck_failed、
    其余分支原样保留上一次的），故不误杀。

    判别力：删掉这条，本条必红。
    """
    with pytest.raises(ManifestInvalidError, match="stopped_reason"):
        validate_manifest(_valid_manifest(stopped_reason="max_bytes",
                                          fetch_fatal_error=_fatal()))


def test_reader_rejects_a_secondary_without_a_fatal():
    """⭐ 同族第三条：`stopped_reason_secondary` 只在「上次有 fatal + 本次容量
    触顶」那一支产生（O4-F1），没有 fatal 时它是无源之水。

    判别力：删掉这条，本条必红。
    """
    with pytest.raises(ManifestInvalidError, match="stopped_reason_secondary"):
        validate_manifest(_valid_manifest(stopped_reason_secondary="max_bytes"))


def test_resolve_refuses_a_mismatched_escape_pair():
    """⭐ [R2 high #1 的纵深] 决策表是**公开的纯函数**，可以不经 read_manifest
    直接调用。读侧堵上之后它仍要自己 fail closed，而不是「把不匹配的当成
    source escape 处理」——那正是被利用的那条路径。

    判别力：删掉决策表里那句配对检查，本条必红。
    """
    with pytest.raises(ManifestInvalidError, match="fetch_fatal_error.kind"):
        resolve_final_lifecycle(_pair("staging_path_escape", "source_path_escape"),
                                clean_finish(revisited_fatal_path=True))


def test_commit_stock_refuses_to_publish_a_manifest_its_own_reader_would_reject(tmp_path):
    """⭐⭐ [R2 high #2] 提交入口此前**不校验**就落盘。

    最初复现用的是 `lifecycle={"stopped_reason": "source_path_escape"}`（那时
    per-stock 提交还收快照参数）：过了键白名单、写入**报告成功**，而下一次
    `read_manifest` 判它非法 → **整棵 staging 读不回来**，而干成这件事的那次
    调用返回的是成功。一次 per-stock 提交就能把已经拉了几百只股的 staging
    变成砖头。那条走私通道后来被整个拆掉了（R6），此处改用**本身就残缺的
    manifest** ——「组装到一半就调提交」在 S3/S4 里完全可能。

    判别力：把 `_write_manifest` 里的 `validate_manifest` 删掉，本条必红。
    """
    broken = _valid_manifest()
    del broken["cursor"]
    _d, fd = _staging(tmp_path)
    try:
        with pytest.raises(ManifestInvalidError, match="cursor"):
            commit_stock(fd, broken, ledger=_expect(fd))
    finally:
        os.close(fd)


def test_commit_final_refuses_to_publish_a_manifest_its_own_reader_would_reject(tmp_path):
    """同上，另一个入口。决策表的输出恒合法（已有配对钉），故这里用一份
    本身就残缺的入参 manifest —— S3/S4 组装到一半就调提交是完全可能的。
    """
    broken = _valid_manifest()
    del broken["seed"]
    _d, fd = _staging(tmp_path)
    try:
        startup = begin_run(fd)
        with pytest.raises(ManifestInvalidError, match="seed"):
            commit_final(fd, broken, ledger=startup, outcome=clean_finish())
    finally:
        os.close(fd)


def test_a_refused_commit_leaves_the_previous_manifest_byte_identical(tmp_path):
    """⭐⭐ 「拒绝」必须是**一个字节都不写**，而不是「写坏了再报错」。

    校验必须排在 `atomic_write_json` **之前**：排在之后的话，上一份好账本
    已经被 `os.replace` 换掉了，报不报错都救不回来。

    判别力：把 `validate_manifest` 挪到 `atomic_write_json` 之后，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        commit_stock(fd, _valid_manifest(), ledger=_expect(fd))
        before = (d / MANIFEST_NAME).read_bytes()
        broken = _valid_manifest()
        del broken["cursor"]
        with pytest.raises(ManifestInvalidError):
            commit_stock(fd, broken, ledger=_expect(fd))
        assert (d / MANIFEST_NAME).read_bytes() == before
        assert sorted(p.name for p in d.iterdir()) == [MANIFEST_NAME]   # 无临时残留
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R3 [high]：一次**后来的**逃逸会把未解除的粘性信任证据覆盖掉
#
# spec 原文写「本次又撞了 escape → 覆盖上一次的」，而 O4-F1 同时又说
# `fetch_fatal_error` 是**粘性的信任状态**。两句话在「staging → source」
# 这个次序上直接冲突：staging 逃逸要清除得过**两道**前提（另加全量复校，
# P2-F3），source 逃逸只要一道。用后者覆盖前者，等于把那道门取消了。
#
# 本机三次运行端到端复现：Run1 撞 staging → Run2 撞 source（staging 证据没了）
# → Run3 干净跑完、重走过源路径、**没做 staging 全量复校** → fatal 被清除。
# 一棵从未证明恢复过的 staging 拿到干净账本。
#
# 判据升级为「**新状态必须至少和旧状态一样严**才允许覆盖」，
# 严格性 = 「清除它是否需要 staging 全量复校」。
# ═════════════════════════════════════════════════════════════


def _commit_cycle(m, outcome):
    """模拟一次收尾提交（纯内存）：剥掉三键、塞回决策表输出、并过一遍读侧。"""
    new = resolve_final_lifecycle(m, outcome)
    out = {k: v for k, v in m.items() if k not in LIFECYCLE_KEYS}
    out.update(new)
    return validate_manifest(out)


def _staging_escape(path="1分钟K线_前复权/a.csv", comp="1分钟K线_前复权"):
    return escape_stop(kind="staging_path_escape", relative_path=path,
                       component=comp, errno="ELOOP")


def _source_escape(path="日K线_前复权/b.csv", comp="日K线_前复权"):
    return escape_stop(kind="source_path_escape", relative_path=path,
                       component=comp, errno="ENOTDIR")


def test_a_source_escape_never_replaces_an_unresolved_staging_escape():
    """⭐⭐ [R3 high] 降级不许：`source_path_escape` 不得覆盖尚未解除的
    `staging_path_escape`。

    判别力：把这条守卫删掉，本条必红。
    """
    m = _commit_cycle(_valid_manifest(), _staging_escape())
    m = _commit_cycle(m, _source_escape())
    assert m["fetch_fatal_error"]["kind"] == "staging_path_escape"
    assert m["stopped_reason"] == "staging_path_escape"


def test_a_source_escape_never_replaces_an_unresolved_staging_recheck_failure():
    """⭐ 同族变体（控制者按判据穷尽挖出，评审只报了上一条）：
    `staging_recheck_failed` 也是「必须做过全量复校才能清」的状态，
    而它的 `fetch_fatal_error.kind` 可以是 `source_path_escape`（O4-F3 解耦）。

    只按 `kind` 判「严不严」会漏掉它：一次 source 逃逸就能把
    「上次复校没通过」这个结论抹掉。判据必须同时看 `stopped_reason`。

    判别力：把守卫里那半条 `prev_reason == "staging_recheck_failed"` 删掉，本条必红。
    """
    m = _valid_manifest(fetch_fatal_error=_fatal(kind="source_path_escape"),
                        stopped_reason="source_path_escape")
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=True, staging_recheck="failed"))
    assert m["stopped_reason"] == "staging_recheck_failed"
    m = _commit_cycle(m, _source_escape())
    assert m["stopped_reason"] == "staging_recheck_failed"      # 未被覆盖


def test_the_staging_then_source_then_clean_chain_cannot_launder():
    """⭐⭐ [R3 high] 完整的三次运行洗白链必须走不通。

    修好后第三次运行会当场撞上 P2-F3：「这棵 staging 带着 escape 记录，
    而你跳过了既有文件复校，两者互斥」——正是它该给出的那句话。
    """
    m = _commit_cycle(_valid_manifest(), _staging_escape())
    m = _commit_cycle(m, _source_escape())
    with pytest.raises(SkipVerifyWithEscapeError):
        resolve_final_lifecycle(m, clean_finish(revisited_fatal_path=True,
                                                staging_recheck=None))


def test_the_same_chain_clears_after_a_passing_staging_recheck():
    """方向②：真做了全量复校就必须能清掉，否则这棵 staging 永远解不开。"""
    m = _commit_cycle(_valid_manifest(), _staging_escape())
    m = _commit_cycle(m, _source_escape())
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=True,
                                      staging_recheck="passed"))
    assert "fetch_fatal_error" not in m
    assert "stopped_reason" not in m


def test_a_staging_escape_may_replace_a_source_escape():
    """方向②：**升级**方向必须放行 —— 新状态更严，覆盖是安全的。"""
    m = _commit_cycle(_valid_manifest(), _source_escape())
    m = _commit_cycle(m, _staging_escape())
    assert m["fetch_fatal_error"]["kind"] == "staging_path_escape"


def test_a_staging_escape_may_replace_another_staging_escape_on_a_different_path():
    """方向②：同类覆盖必须放行。

    只留最新那条路径**不构成信息损失**：清除 `staging_path_escape` 的前提②是
    对 manifest 里**所有已记录的 staging 文件**做存在性 + sha256 全量复校
    ——它是**路径无关**的，先前那条路径的损坏一样会被它抓到。
    """
    m = _commit_cycle(_valid_manifest(), _staging_escape("a/x.csv", "a"))
    m = _commit_cycle(m, _staging_escape("b/y.csv", "b"))
    assert m["fetch_fatal_error"]["relative_path"] == "b/y.csv"
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=True,
                                      staging_recheck="passed"))
    assert "fetch_fatal_error" not in m


def test_a_source_escape_may_replace_another_source_escape():
    """方向②：同类覆盖放行（新状态与旧状态一样严）。

    没有这一条，一个「source 逃逸永远不许覆盖任何东西」的过严实现也能让
    上面那批档全绿，而它会让 manifest 一直指向**第一次**出事的那条路径。
    """
    m = _commit_cycle(_valid_manifest(), _source_escape("a/x.csv", "a"))
    m = _commit_cycle(m, _source_escape("b/y.csv", "b"))
    assert m["fetch_fatal_error"]["relative_path"] == "b/y.csv"


# ═════════════════════════════════════════════════════════════
# codex R4 [high]：清除闸仍按 `kind` 判「严不严」，漏掉 staging_recheck_failed
#
# ⚠️ **这是我自己的修复动作留下的洞**（本仓已栽过多次的形态：
#    「结构性改动后要重核原来成立的东西」）：
#    R3 那轮我为「哪些状态必须做过 staging 全量复校才能清」抽出了
#    `_needs_staging_recheck`，把它用在了**覆盖闸**上，却忘了**清除闸**
#    ——而清除闸正是它本来要服务的地方。
#    同一件事判两次、改了一处忘了另一处 ⇒ 修完必须留**机械守卫**。
# ═════════════════════════════════════════════════════════════


def test_a_failed_staging_recheck_cannot_be_cleared_without_a_passing_one():
    """⭐⭐ [R4 high] 两次运行：source 逃逸 → 复校失败 → 干净跑完（未复校）。

    第一步产出的 `(stopped_reason="staging_recheck_failed", kind="source_path_escape")`
    **是本代码自己产出的合法状态**（O4-F3 解耦 + 本片 D5 把「复校失败」提到
    kind 判断之前）。而清除闸只看 `kind`，于是第二次运行不做任何 staging 复校
    就把「上次复校没通过」和 fatal **一起抹掉** ——
    一棵已被证明与账本对不上的 staging 拿到干净账本。

    判别力：把清除闸换回 `prev_fatal["kind"] == "staging_path_escape"`，本条必红。
    """
    m = _valid_manifest(fetch_fatal_error=_fatal(kind="source_path_escape"),
                        stopped_reason="source_path_escape")
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=True,
                                      staging_recheck="failed"))
    assert m["stopped_reason"] == "staging_recheck_failed"
    with pytest.raises(SkipVerifyWithEscapeError):
        resolve_final_lifecycle(m, clean_finish(revisited_fatal_path=True,
                                                staging_recheck=None))


def test_a_failed_staging_recheck_clears_after_a_passing_one():
    """方向②：真做了全量复校并通过，就必须解得开——否则这棵 staging 死锁。"""
    m = _valid_manifest(fetch_fatal_error=_fatal(kind="source_path_escape"),
                        stopped_reason="source_path_escape")
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=True,
                                      staging_recheck="failed"))
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=True,
                                      staging_recheck="passed"))
    assert "fetch_fatal_error" not in m
    assert "stopped_reason" not in m


def test_only_one_place_decides_whether_a_staging_recheck_is_required():
    """⭐ 机械守卫：「这个状态要不要 staging 全量复校」**只许在一处判定**。

    R4 那条 high 的根因就是同一件事判在两处、改了一处忘了另一处。
    本守卫用 AST 找出所有与字面量 `"staging_path_escape"` 的比较，
    断言它们只出现在 `_needs_staging_recheck` 里。

    ⚠️ 用 AST 而不是 grep：**注释与 docstring 里出现这个字面量是正常的**
    （承重注释要引用它），文本扫描会被自己的注释打红，而绕过方式是删注释
    ——那正是本仓立过的「源码守卫读哪份文本是判据的一部分」。

    ⚠️ **防空转**：同时断言至少找到 1 处。若 AST 遍历哪天被改坏、一处都找不到，
    这条守卫会「零违规」通过而实际什么都没查。
    """
    import ast as _ast
    import inspect
    import pathlib
    import qmt_manifest as _qm

    # 用 inspect 取被测模块**自己**的源文件路径，不靠相对层级拼——
    # 拼错了这条守卫就变成「永远因为路径错而红」，与它要查的东西无关。
    src = pathlib.Path(inspect.getsourcefile(_qm))
    tree = _ast.parse(src.read_text(encoding="utf-8"))

    # ⚠️ **两处都要扫，两个字面量都要认**（Opus 评审 [low]）：
    #   ① 只看 `comparators` 时，`"staging_path_escape" == kind`（常量在**左边**）
    #      与 `kind in ("staging_path_escape",)`（比较项是 Tuple 而非 Constant）
    #      都能溜过去；
    #   ② `_needs_staging_recheck` 是**按两个字面量**判定的（O4-F3 让
    #      `staging_recheck_failed` 的 kind 可以是 source_path_escape），
    #      只认第一个时，拿第二个字面量另判一处照样查不出来。
    #   守卫本来就是为「同一件事判在两处、改了一处忘了另一处」而立的，
    #   它自己漏掉一半判据就等于没立。
    STRICT_LITERALS = {"staging_path_escape", "staging_recheck_failed"}

    def _literals(node):
        """一个比较节点里出现的字符串常量（含 Tuple/List/Set 容器里的）。"""
        out = set()
        for side in [node.left, *node.comparators]:
            if isinstance(side, _ast.Constant):
                out.add(side.value)
            elif isinstance(side, (_ast.Tuple, _ast.List, _ast.Set)):
                out |= {e.value for e in side.elts
                        if isinstance(e, _ast.Constant)}
        return out

    found = []
    for fn in _ast.walk(tree):
        if not isinstance(fn, (_ast.FunctionDef, _ast.AsyncFunctionDef)):
            continue
        for node in _ast.walk(fn):
            if isinstance(node, _ast.Compare) and _literals(node) & STRICT_LITERALS:
                found.append(fn.name)

    assert found, ("AST 遍历一处都没找到——守卫可能被改坏了，"
                   "这次运行对本判据零判别力")
    assert set(found) == {"_needs_staging_recheck"}, (
        "「这个状态要不要 staging 全量复校」只许在 _needs_staging_recheck 里判定，"
        f"但下列函数也在直接比 kind：{sorted(set(found) - {'_needs_staging_recheck'})}"
        "——同一件事判在两处，改了一处忘了另一处正是 codex R4 那条 high 的根因")


# ═════════════════════════════════════════════════════════════
# codex R5：三条，共同形态仍是「我修了一半」
#   A 复校失败被前提①的早退挡住 —— D5/D16 两轮都动过这个分支的次序，
#     却一直没把它提到**最前面**；
#   B commit_final 的「上一次状态」取自调用方内存 —— R1 我给 commit_stock
#     配了启动快照，却没管 commit_final，而**能清除证据的恰恰只有它**；
#   C 写侧不查序列化后的字节数 —— S2-F13 我补了「结构合法」那一半，
#     漏了「大小也在读侧接受范围内」那一半。
# ═════════════════════════════════════════════════════════════


def _seed_disk(fd, manifest):
    """把一份 manifest 直接落到磁盘（模拟**上一次运行**留下的账本）。

    ⚠️ 不能再借 `commit_stock` 来种：它现在**从磁盘读生命周期**，
    磁盘是空的时候那三个字段根本写不进去——这正是它该有的性质。
    """
    atomic_write_json(fd, MANIFEST_NAME, manifest)
    return read_manifest(fd)


def test_a_failed_recheck_is_recorded_even_without_revisiting_the_fatal_path():
    """⭐⭐ [R5 high A] 「本次全量复校失败」是**本次运行的事实**，
    与「有没有重走过上次出事的那条路」无关。

    前提①（重走过）管的是**能不能清除**，不该挡住**记录一个新的失败**。
    照旧次序：`clean_finish(revisited_fatal_path=False, staging_recheck="failed")`
    会走前提①的早退、原样保留旧的 source reason，**把「复校失败」这个事实丢掉**；
    下一次运行重走过源路径、不做复校，就只看见一个 source 逃逸 → 全清。

    判别力：把「复校失败」那一支挪回前提①早退**之后**，本条必红。
    """
    m = _valid_manifest(fetch_fatal_error=_fatal(kind="source_path_escape"),
                        stopped_reason="source_path_escape")
    got = resolve_final_lifecycle(m, clean_finish(revisited_fatal_path=False,
                                                  staging_recheck="failed"))
    assert got["stopped_reason"] == "staging_recheck_failed"
    assert got["fetch_fatal_error"]["kind"] == "source_path_escape"


def test_the_unrevisited_failed_recheck_chain_cannot_launder():
    """⭐ [R5 high A] 两次运行的完整链条必须走不通。"""
    m = _valid_manifest(fetch_fatal_error=_fatal(kind="source_path_escape"),
                        stopped_reason="source_path_escape")
    m = _commit_cycle(m, clean_finish(revisited_fatal_path=False,
                                      staging_recheck="failed"))
    with pytest.raises(SkipVerifyWithEscapeError):
        resolve_final_lifecycle(m, clean_finish(revisited_fatal_path=True,
                                                staging_recheck=None))


def test_commit_final_takes_the_previous_lifecycle_from_disk_not_from_memory(tmp_path):
    """⭐⭐ [R5 high B] `commit_final` 是**唯一能清除证据的入口**，
    它凭据的「上一次状态」必须来自**磁盘**，不能来自调用方内存里那份 manifest。

    本机复现：磁盘上有未解除的 staging 警报，而内存里那份「不小心」把三个键
    弄没了 → 决策表看见「上次没有 fatal」→ 产出空生命周期 →
    **发布了一份干净账本**。落盘前的读侧校验也抓不到，因为它结构上完全合法。

    `commit_stock` 早就用启动快照挡住了同一件事（R1），而**能清除的恰恰只有
    收尾提交**——我当时只修了一半。

    判别力：把 `commit_final` 改回从入参 manifest 取上一次状态，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        startup = begin_run(fd)
        polluted = _valid_manifest()          # 内存里三个键都没了
        commit_final(fd, polluted, ledger=startup, outcome=clean_finish(revisited_fatal_path=False))
        on_disk = read_manifest(fd)
        assert on_disk["fetch_fatal_error"] == _fatal()
        assert on_disk["stopped_reason"] == "staging_path_escape"
    finally:
        os.close(fd)


def test_commit_final_still_clears_when_the_persisted_state_says_it_may(tmp_path):
    """方向②：凭据换成磁盘之后，**该清的仍要清得掉**，否则 staging 永远解不开。"""
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        startup = begin_run(fd)
        attest_staging_recheck(startup, passed=True)
        commit_final(fd, _valid_manifest(), ledger=startup,
                     outcome=clean_finish(revisited_fatal_path=True,
                                          staging_recheck="passed"))
        assert "fetch_fatal_error" not in read_manifest(fd)
    finally:
        os.close(fd)


def test_commit_final_works_in_the_bootstrap_state_with_no_manifest_on_disk(tmp_path):
    """方向②：引导态（磁盘上还没有 manifest）必须照常工作 ——
    `read_manifest` 返回 None 是**合法**的，不能被当成错误。"""
    d, fd = _staging(tmp_path)
    try:
        startup = begin_run(fd)
        written = commit_final(fd, _valid_manifest(), ledger=startup, outcome=clean_finish())
        assert read_manifest(fd) == written
        assert "stopped_reason" not in written
    finally:
        os.close(fd)


def test_the_writer_refuses_a_payload_bigger_than_the_readers_limit(tmp_path, monkeypatch):
    """⭐ [R5 medium C] 写侧此前只查「结构合法」，不查**序列化后的字节数**。

    未知顶层键按 O4-F10 是**原样保留且无上限**的通道；一份结构完全合法、
    序列化后 67,113,084 字节的账本（读侧上限 67,108,864）**写入报告成功**，
    而下一次启动就以「过大」拒绝整棵 staging —— 已积累的数据全部不可用。

    这是 S2-F13 的另一半：我补了「结构合法」，漏了「大小也在读侧接受范围内」。

    判别力：删掉写侧的大小检查，本条必红。
    """
    import qmt_manifest as qm
    monkeypatch.setattr(qm, "_MANIFEST_MAX_BYTES", 4096)
    d, fd = _staging(tmp_path)
    try:
        commit_stock(fd, _valid_manifest(), ledger=_expect(fd))       # 先写一份好的
        before = (d / MANIFEST_NAME).read_bytes()
        big = _valid_manifest()
        # ⚠️ 填充键必须是**真正未知**的键：原本用 `batches`，而它是**已知**的
        #    扩展字段（列表），会撞上写侧新加的容器类型检查（独立评审 [medium]）——
        #    那样本条就在测别的判据了。换成一个模块不认识的键，判据不变。
        big["未来某个巨大字段"] = "x" * 8192                     # 未知顶层键，结构合法
        with pytest.raises(ManifestInvalidError, match="过大"):
            commit_stock(fd, big, ledger=_expect(fd))
        assert (d / MANIFEST_NAME).read_bytes() == before        # 好账本逐字节未变
        assert sorted(p.name for p in d.iterdir()) == [MANIFEST_NAME]
    finally:
        os.close(fd)


def test_the_write_side_limit_is_measured_on_the_bytes_actually_published(tmp_path, monkeypatch):
    """⭐ 量的必须**就是**写的那批字节（codex R5 的「序列化漂移」）。

    中文周期目录名在 `ensure_ascii=True` 下会膨胀成 `\\uXXXX`，长度差好几倍。
    若「量长度」与「写文件」各自 dumps 一次，参数一旦不一致，量到的就不是
    落盘的。本条把上限卡在**恰好等于真实落盘长度**上：多一个字节就必须被拒。

    判别力：让写侧改用另一种编码去量（例如 ensure_ascii=True），本条必红。
    """
    import qmt_manifest as qm
    m = _valid_manifest()
    # ⚠️ 量的必须是**真正会落盘的那份**：per-stock 提交把 source_verification
    # 写死成 partial，长度与入参不同。先跑一次拿到它，再据此设上限。
    (tmp_path / "probe").mkdir()
    _probe_d, _probe_fd = _staging(tmp_path / "probe")
    try:
        published = commit_stock(_probe_fd, m, ledger=_expect(_probe_fd))
    finally:
        os.close(_probe_fd)
    exact = len(_json_rw.dumps(published, ensure_ascii=False).encode("utf-8"))
    d, fd = _staging(tmp_path)
    try:
        monkeypatch.setattr(qm, "_MANIFEST_MAX_BYTES", exact)
        commit_stock(fd, m, ledger=_expect(fd))                        # 恰好等于上限 → 放行
        assert (d / MANIFEST_NAME).read_bytes() == \
            _json_rw.dumps(published, ensure_ascii=False).encode("utf-8")
    finally:
        os.close(fd)
    # ⚠️⚠️ **「少一个字节 → 拒」这一半必须换一棵空的 staging**（Kimi 评审 [low]，
    #    控制者变异复核坐实）：留在同一棵目录上时，盘里已有那份**恰好 exact
    #    字节**的账本，`begin_run` 一读就先被**读侧**上限拒掉，`commit_stock`
    #    根本没被调用 —— 实测把写侧那段大小检查整个删掉，本档这一半仍然绿，
    #    它钉的是读侧而不是写侧。
    # ⚠️ `match` 也必须换成**写侧专属措辞**：两侧的报错都含「过大」，
    #    拿它做断言等于让两条判据互相掩盖（S2-F49 / S2-F54 同族，第三次）。
    (tmp_path / "fresh").mkdir()
    d2, fd2 = _staging(tmp_path / "fresh")
    try:
        monkeypatch.setattr(qm, "_MANIFEST_MAX_BYTES", exact - 1)
        with pytest.raises(ManifestInvalidError, match="拒绝发布"):
            commit_stock(fd2, m, ledger=_expect(fd2))       # 引导态：读侧无从插手
        assert not (d2 / MANIFEST_NAME).exists()            # 一个字节都没写出去
    finally:
        os.close(fd2)


# ═════════════════════════════════════════════════════════════
# codex R6：两条 high，外加控制者顺带核实的一条**已登记残留其实是活的洞**
#
# ⚠️ A 是 **R5 那个修复自己带出来的另一面**：把凭据从「内存」换成「磁盘」之后，
#    「磁盘上没有账本」就成了新的洗白入口——运行中把账本删掉，
#    收尾提交把它当成全新引导态，于是发布一份没有警报的干净账本。
#    ⇒ 正解不是二选一，而是**两边都要**：磁盘是当前真相，启动快照是预期；
#      两者不一致（含「预期有、磁盘没了」）一律 fail closed。
#
# ⚠️ C 是我在 R1 亲手登记为「已接受残留」的那条——本轮实测证明它是**活的**：
#    per-stock 提交传一个伪造的空快照，就能把磁盘上的警报抹掉。
#    ⇒ 结构性解法：**per-stock 提交根本不收快照参数**，三个字段一律从磁盘
#      读出来原样写回去。「够不到」从此是无条件的，不再依赖调用方老实。
#      —— 登记为「已接受残留」的东西，下一轮要重新问一次它还能不能被利用。
# ═════════════════════════════════════════════════════════════


def test_begin_run_returns_the_startup_lifecycle_snapshot(tmp_path):
    """启动闸返回生命周期启动快照，它是收尾提交的**预期**。"""
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(fetch_fatal_error=_fatal(),
                            stopped_reason="staging_path_escape")
        _seed_disk(fd, m)
        assert begin_run(fd).lifecycle == {"fetch_fatal_error": _fatal(),
                                           "stopped_reason": "staging_path_escape"}
    finally:
        os.close(fd)


def test_begin_run_on_a_bootstrap_staging_returns_an_empty_snapshot(tmp_path):
    """引导态（磁盘上还没有账本）合法，返回空快照。"""
    d, fd = _staging(tmp_path)
    try:
        assert begin_run(fd).lifecycle == {}
    finally:
        os.close(fd)


def test_begin_run_refuses_skip_existing_verify_against_an_unresolved_escape(tmp_path):
    """⭐⭐ [R6 high B] P2-F3 明写这是**拒绝启动**，而此前它只在**收尾提交**
    那条路径上求值 —— 一次带 flag 的运行可以先拷完文件、推进游标、写满池子，
    到最后才被拒，**已提交的状态和已消耗的配额都收不回来**。

    判别力：删掉启动闸里的这条检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        with pytest.raises(SkipVerifyWithEscapeError):
            begin_run(fd, skip_existing_verify=True)
    finally:
        os.close(fd)


def test_begin_run_allows_skip_existing_verify_on_a_clean_staging(tmp_path):
    """方向②：没有未解除证据时，这个 flag 完全合法，不得被误杀。"""
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        assert begin_run(fd, skip_existing_verify=True).lifecycle == {}
    finally:
        os.close(fd)


def test_begin_run_also_refuses_skip_verify_after_a_failed_recheck(tmp_path):
    """同族：`staging_recheck_failed` 同样必须做全量复校才能清 → 同样互斥。"""
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(
            fetch_fatal_error=_fatal(kind="source_path_escape"),
            stopped_reason="staging_recheck_failed"))
        with pytest.raises(SkipVerifyWithEscapeError):
            begin_run(fd, skip_existing_verify=True)
    finally:
        os.close(fd)


def test_commit_stock_takes_no_lifecycle_parameter_at_all(tmp_path):
    """⭐⭐ [R6 / R1 残留 C] 「per-stock 提交够不到那三个字段」从**有条件**
    （靠调用方传对快照）变成**无条件**：那个参数根本不存在了。

    判别力：把参数加回去，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        with pytest.raises(TypeError):
            commit_stock(fd, _valid_manifest(), lifecycle={})    # noqa: 参数已不存在
    finally:
        os.close(fd)


def test_commit_stock_preserves_the_on_disk_lifecycle_no_matter_what_memory_says(tmp_path):
    """⭐⭐ [R6 / R1 残留 C] 本机复现过的洗白路径：per-stock 提交传一个伪造的
    空快照，磁盘上的警报就被抹掉了。现在三个字段一律**从磁盘读、原样写回**，
    调用方内存里是什么都无关。

    判别力：把实现改回「用调用方给的快照」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        commit_stock(fd, _valid_manifest(), ledger=_rechecked(fd))        # 内存里干干净净
        on_disk = read_manifest(fd)
        assert on_disk["fetch_fatal_error"] == _fatal()
        assert on_disk["stopped_reason"] == "staging_path_escape"
    finally:
        os.close(fd)


def test_commit_final_refuses_when_an_expected_manifest_has_disappeared(tmp_path):
    """⭐⭐ [R6 high A] 运行中账本被删/被改名 → `read_manifest` 返回 None。

    把它当成「全新引导态」就等于：**内存里还带着未解除的警报，磁盘上的证据
    却被删了，于是发布一份结构完全合法的干净账本**。本机复现过。

    正解：磁盘是当前真相，启动快照是**预期**；预期非空而磁盘没了 = 有人在
    本次运行期间动过账本 → fail closed。

    判别力：删掉这条检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(fetch_fatal_error=_fatal(),
                            stopped_reason="staging_path_escape")
        _seed_disk(fd, m)
        startup = begin_run(fd)
        os.unlink(str(d / MANIFEST_NAME))              # 运行中有人把账本删了
        with pytest.raises(ManifestInvalidError, match="不见了|消失|删"):
            commit_final(fd, m, outcome=clean_finish(),
                         ledger=startup)
    finally:
        os.close(fd)


def test_commit_final_refuses_when_disk_lifecycle_drifted_from_the_startup_snapshot(tmp_path):
    """⭐ 同族：磁盘上的生命周期与启动快照**不一致**（有人在运行期间改了账本）
    同样 fail closed。这条顺带把「伪造启动快照」也堵死了——伪造的对不上磁盘。

    判别力：删掉这条比对，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        startup = begin_run(fd)                        # {}
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        with pytest.raises(ManifestInvalidError, match="不一致|漂移"):
            commit_final(fd, _valid_manifest(), outcome=clean_finish(),
                         ledger=startup)
    finally:
        os.close(fd)


def test_commit_final_still_works_on_a_genuine_bootstrap(tmp_path):
    """方向②：真正的引导态（启动时就没有账本、快照为空）必须照常发布。"""
    d, fd = _staging(tmp_path)
    try:
        startup = begin_run(fd)
        assert startup.lifecycle == {} and startup.existed is False
        written = commit_final(fd, _valid_manifest(), outcome=clean_finish(),
                               ledger=startup)
        assert read_manifest(fd) == written
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# 控制者自查（R7 等配额期间，拿十条自问对**刚改过的新代码**跑一遍）
#   ⑨「凭据从 A 换成 B ⇒ 问 B 缺席/被篡改时会怎样」——R6 只把它应用在
#      commit_final 上，而 commit_stock 这一轮也刚改成从磁盘取，同样的洞照样在。
#   ①「每个字段都校验了吗」——R1 那条 bool 教训没有应用到**新加的**参数上。
# ═════════════════════════════════════════════════════════════


def test_commit_stock_refuses_when_an_expected_manifest_has_disappeared(tmp_path):
    """⭐⭐ 与 `commit_final` 同一个洞，只是在另一个入口（控制者自查挖出）。

    per-stock 提交这一轮刚改成「三个字段从磁盘读」——那么账本被删时 `previous`
    是 `None`，它就会写出一份**没有警报**的账本。收尾提交的快照比对能在**最后**
    兜住，但**运行若崩在收尾之前，下一次就从一份干净账本开始了**，
    而崩溃恰恰是这套设计明写要扛的场景。

    判别力：删掉这条检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        startup = begin_run(fd)
        attest_staging_recheck(startup, passed=True)
        os.unlink(str(d / MANIFEST_NAME))              # 运行中有人把账本删了
        with pytest.raises(ManifestInvalidError, match="不见了|消失|删"):
            commit_stock(fd, _valid_manifest(), ledger=startup)
    finally:
        os.close(fd)


def test_commit_stock_refuses_when_the_disk_lifecycle_drifted(tmp_path):
    """⭐ 同族：磁盘上的生命周期与启动快照不一致 → 有人在运行期间动过账本。

    这条同时把「伪造启动快照」堵死：伪造的对不上磁盘。
    ⚠️ 注意 `startup_lifecycle` 在这里只当**预期**用来比对，**从不被写进 payload**
    （写的永远是磁盘上那份），所以它不构成新的走私通道。

    判别力：删掉这条比对，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        startup = begin_run(fd)                        # {}
        _seed_disk(fd, _valid_manifest(fetch_fatal_error=_fatal(),
                                       stopped_reason="staging_path_escape"))
        with pytest.raises(ManifestInvalidError, match="不一致|漂移"):
            commit_stock(fd, _valid_manifest(), ledger=startup)
    finally:
        os.close(fd)


def test_commit_stock_writes_the_first_manifest_in_a_genuine_bootstrap(tmp_path):
    """方向②：真引导态（启动时就没有账本、快照为空）必须能写出首份 manifest。

    没有这一条，一个「磁盘上没有账本就一律拒绝」的实现也能让上面两条绿，
    而那会让**首份 manifest 永远写不出来**（R60-F3 明写引导态要能继续初始化）。
    """
    d, fd = _staging(tmp_path)
    try:
        startup = begin_run(fd)
        assert startup.lifecycle == {} and startup.existed is False
        written = commit_stock(fd, _valid_manifest(), ledger=startup)
        assert read_manifest(fd) == written
    finally:
        os.close(fd)


def test_begin_run_requires_a_real_bool_for_skip_existing_verify(tmp_path):
    """⭐ R1 那条教训（非空字符串是真值）没有应用到这个**新加的**参数上。

    `skip_existing_verify="false"` 会被当成真 → 在一棵干净 staging 上凭空拒绝启动；
    反过来说，任何非布尔值都意味着调用方对这个开关的理解与实现不一致，
    而它守的是「拒绝启动」这条闸。构造期拒掉，别猜调用方的意思。

    判别力：删掉这条 bool 校验，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        for bad in ("false", "true", "", 0, 1, None, []):
            with pytest.raises(ValueError, match="skip_existing_verify"):
                begin_run(fd, skip_existing_verify=bad)
        assert begin_run(fd, skip_existing_verify=False).lifecycle == {}
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R7 [high]：`{}` 这个哨兵把两种截然不同的状态混成了一个
#
# `begin_run()` 对「磁盘上没有账本」和「账本在、但没有生命周期字段」都返回 `{}`，
# 而 `_lifecycle_from_disk` 拿它的**真假值**去判断「后来账本不见了算不算合法引导态」。
# 于是一棵**已经积累了 files / pool_order / cursor 的干净 staging**，账本被删掉之后
# 两个提交入口都会拿调用方内存里那份（可能是过期的）把它**凭空重建**，
# 已积累的进度被静默丢弃；换成另一份合法账本同样无人察觉。
#
# ⚠️ 与 R1 那条「manifest 不存在 ≠ manifest 坏了」是同一族错误的**反向**：
#    那次我把两种状态**正确地分开了**，这次我又把两种状态**合并**成一个哨兵。
#    判据：**凡用「空值/假值」当哨兵，先问它是不是把两种语义压在了一起。**
#
# 处置：`begin_run` 改为返回**不透明凭据** `RunLedger`，分别记「当时有没有账本」
# 与「那份账本的字节指纹」；每次提交成功后**更新**这份预期。
# ═════════════════════════════════════════════════════════════


def _established(**kw):
    """一份**已经积累了进度**的干净账本（有额外顶层键、没有生命周期字段）。"""
    m = _valid_manifest(failures=[{"stock_code": "600004.SH", "attempts": 1}], **kw)
    return _fix_bytes(m, extra=1234567)


def test_begin_run_distinguishes_bootstrap_from_an_established_clean_ledger(tmp_path):
    """⭐⭐ [R7 high] 两种状态必须可区分。

    判别力：把凭据换回裸的生命周期 dict，两者都是 `{}`，本条必红。
    """
    (tmp_path / "a").mkdir(); (tmp_path / "b").mkdir()
    d1, fd1 = _staging(tmp_path / "a")
    d2, fd2 = _staging(tmp_path / "b")
    try:
        _seed_disk(fd2, _established())
        boot = begin_run(fd1)          # 真引导态
        est = begin_run(fd2)           # 已建成、但干净
        assert boot.existed is False
        assert est.existed is True
        assert est.digest is not None
    finally:
        os.close(fd1); os.close(fd2)


@pytest.mark.parametrize("commit", ["stock", "final"])
def test_commit_refuses_when_an_established_clean_ledger_disappears(tmp_path, commit):
    """⭐⭐ [R7 high] 已建成的**干净**账本被删 → 两个入口都必须拒。

    此前只有「带 fatal 的账本被删」有档，干净那一档漏掉了——而账本正是
    `files` / `pool_order` / `cursor` 的**唯一**真相，丢了就是丢进度。

    判别力：把「有没有账本」这个位去掉、退回看生命周期真假值，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _established())
        ledger = begin_run(fd)
        os.unlink(str(d / MANIFEST_NAME))
        stale = _valid_manifest()                      # 调用方手里那份是过期的
        with pytest.raises(ManifestInvalidError, match="不见了|消失|删"):
            if commit == "stock":
                commit_stock(fd, stale, ledger=ledger)
            else:
                commit_final(fd, stale, outcome=clean_finish(), ledger=ledger)
    finally:
        os.close(fd)


@pytest.mark.parametrize("commit", ["stock", "final"])
def test_commit_refuses_when_the_ledger_was_replaced_by_another_valid_one(tmp_path, commit):
    """⭐ [R7 high 同族] 账本被**换成另一份同样合法的干净账本** → 必须拒。

    只比「生命周期字段」时两份都是空的、完全看不出来；比**字节指纹**才看得出。

    判别力：删掉指纹比对，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _established())
        ledger = begin_run(fd)
        _seed_disk(fd, _valid_manifest(seed="别人的-seed"))     # 被换掉
        with pytest.raises(ManifestInvalidError, match="不一致|换|改"):
            if commit == "stock":
                commit_stock(fd, _valid_manifest(), ledger=ledger)
            else:
                commit_final(fd, _valid_manifest(), outcome=clean_finish(), ledger=ledger)
    finally:
        os.close(fd)


def test_a_bootstrap_run_fails_closed_if_its_own_first_manifest_disappears(tmp_path):
    """⭐⭐ [R7 high] 预期必须**每次提交后更新**：引导态第一次提交成功之后，
    这棵 staging 就**不再是引导态**了；账本再消失就是有人动过。

    判别力：不在提交后更新预期，本条必红（第二次提交会把它当成仍在引导态）。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        commit_stock(fd, _established(), ledger=ledger)     # 首份账本
        os.unlink(str(d / MANIFEST_NAME))
        with pytest.raises(ManifestInvalidError, match="不见了|消失|删"):
            commit_stock(fd, _valid_manifest(), ledger=ledger)
    finally:
        os.close(fd)


def test_commit_refuses_when_a_manifest_appears_during_a_bootstrap_run(tmp_path):
    """⭐ 反方向：本次运行开始时这里**没有**账本，提交时却出现了一份 ——
    有别的进程在同一棵 staging 上跑。覆盖它等于把对方的进度盖掉。

    判别力：删掉这条反向检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)                              # 引导态
        _seed_disk(fd, _established())                      # 别人写了一份
        with pytest.raises(ManifestInvalidError, match="出现|不一致"):
            commit_stock(fd, _valid_manifest(), ledger=ledger)
    finally:
        os.close(fd)


def test_many_commits_in_one_run_are_all_accepted(tmp_path):
    """方向②：**同一次运行里连续多次提交必须全部通过** ——
    每次写完都要把预期更新到刚写出去的那份，否则第二次就会被自己拒掉。

    没有这一条，一个「提交后不更新预期」的实现会让整条按股流水线在第二只股上死掉。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        _base = _min_bytes(_valid_manifest())
        for i in range(5):
            commit_stock(fd, _valid_manifest(committed_bytes=_base + i), ledger=ledger)
        assert read_manifest(fd)["committed_bytes"] == _base + 4
        # ⚠️ 收尾也必须带上已累计的量：调用方丢掉 committed_bytes 会被单调守卫
        # 正确地判红（R10 high B）——现实里 S4 手里那份本来就该是累计的。
        commit_final(fd, _valid_manifest(committed_bytes=_base + 4),
                     outcome=clean_finish(), ledger=ledger)
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# 控制者追查（R8 被配额掐断前，codex 留下的一条**未完成**的线索）
#
# 它的原话：「the ledger validates only the disk file, while both commit paths
# rebuild all non-lifecycle state from caller memory. I'm testing whether a
# stale-but-valid caller snapshot can roll back already committed progress」
# —— 那是**进行时的计划**、不是结论（判决行是伪造的），但线索本身值得追。
#
# 本机复现坐实：调用方拿一份**过期副本**再提交一次，已提交的 files 从 6 条退回
# 4 条、cursor 倒退、pool_order 缩水，而凭据检查**照过**——因为磁盘上那份确实是
# 我们上次写的。凭据管的是「账本有没有被外人动过」，管不了「调用方自己交回来的
# 内容是不是退步了」。
#
# ⚠️ **差点修过头**：第一反应是「条目只增不减」，而 spec §4.4:429 明写崩溃恢复
#    发生在「读完并校验 manifest **之后**、任何拷贝**之前**」——也就是在 begin_run
#    之后、运行之内；恢复第③档更是**合法地**删该股条目并回退 cursor。
#    写死单调就会打死 spec 自己的恢复路径。
# ⇒ 正解：让调用方**显式声明唯一正当理由**，其余一律拒。
# ═════════════════════════════════════════════════════════════


def _with_more_stocks(m):
    """在一份 manifest 上「再拉一只股」：files +2、池 +1、cursor 前进。"""
    m = copy.deepcopy(m)
    m["files"] += [_file_rec("600004.SH", "浦发银行", "1m"),
                   _file_rec("600004.SH", "浦发银行", "daily")]
    m["pool_order"]["SH"].append({"code": "600004.SH", "universe_idx": 1})
    m["cursor"]["SH"] = 2
    if isinstance(m.get("committed_bytes"), int):
        m["committed_bytes"] += 2 * 1234567        # 新增两条文件，累计量同步涨够
    return _recompute_evidence(m)


def _multi_bytes(m):
    """给多股夹具把累计字节补到合法下限。"""
    return _fix_bytes(m)


def test_commit_stock_refuses_a_stale_snapshot_that_rolls_back_progress(tmp_path):
    """⭐⭐ 调用方交回一份**过期副本** → 已提交的进度被回滚，而凭据检查照过。

    本机复现：files 6→4、cursor SH 2→1、池 SH 2→1。账本是 files / pool_order /
    cursor 的唯一真相，回滚它等于把已拷到盘上的股票从台账里抹掉——它们随后既
    不在池里，又会被 pilot 当成 `untracked_target_file`。

    判别力：删掉这条守卫，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        stale = _valid_manifest()
        commit_stock(fd, stale, ledger=ledger)
        commit_stock(fd, _with_more_stocks(stale), ledger=ledger)
        assert len(read_manifest(fd)["files"]) == 6
        with pytest.raises(ManifestInvalidError, match="回滚|倒退|退步"):
            commit_stock(fd, stale, ledger=ledger)          # 又拿过期那份
    finally:
        os.close(fd)


def test_commit_final_also_refuses_a_progress_rollback(tmp_path):
    """同族的另一个入口（第⑪问：评审报了 A 处，同族的 B 处呢）。

    收尾提交同样从调用方内存重建全部非生命周期内容 —— 而收尾**永远**没有
    正当理由回滚进度（崩溃恢复不走收尾提交）。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        stale = _valid_manifest()
        commit_stock(fd, _with_more_stocks(stale), ledger=ledger)
        with pytest.raises(ManifestInvalidError, match="回滚|倒退|退步"):
            commit_final(fd, stale, outcome=clean_finish(), ledger=ledger)
    finally:
        os.close(fd)


def test_normal_growth_and_no_change_are_both_accepted(tmp_path):
    """方向②：只增不减、以及**完全不变**（配额触顶那一支不推进 cursor）都必须放行。

    没有这一条，一个「payload 必须与磁盘严格相等」或「必须严格变大」的过严实现
    也能让上面几条绿。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        m = _valid_manifest()
        commit_stock(fd, m, ledger=ledger)
        commit_stock(fd, m, ledger=ledger)                       # 完全不变
        commit_stock(fd, _with_more_stocks(m), ledger=ledger)    # 只增
        assert len(read_manifest(fd)["files"]) == 6
    finally:
        os.close(fd)


def test_a_cursor_only_regression_is_refused(tmp_path):
    """⭐ 隔离 `cursor` 倒退这一条判据。

    ⚠️ 为什么必须单独造这一档：机械变异实测，「files 回滚」「pool 回滚」
    「cursor 倒退」三条判据在**同一份过期副本**上会一起触发，最先命中的那条
    把后两条挡住了 —— 于是删掉 `cursor` 那条**零红**。
    只回退游标、不动 files/pool 的账本**仍然合法**，故这一档只有它够得着。

    ⚠️ **`files` 与 `pool_order` 两条则造不出专属档（如实登记等价重叠）**：
    账本自身的一致性规则（R21-F3：每个池条目恰配 1m + daily 两条文件记录）
    把它们**结构上绑死**了——只缩其中一边会先被读侧校验拒掉，
    根本走不到回滚守卫。**这是「结构上做不到」，不是「懒得写」。**

    判别力：删掉 cursor 那条判据，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        m = _valid_manifest()
        commit_stock(fd, m, ledger=ledger)
        ahead = copy.deepcopy(m)
        ahead["cursor"]["SH"] = 2                    # 游标前进（files/pool 不变，合法）
        commit_stock(fd, ahead, ledger=ledger)
        assert read_manifest(fd)["cursor"]["SH"] == 2
        with pytest.raises(ManifestInvalidError, match="倒退"):
            commit_stock(fd, m, ledger=ledger)       # 只有游标退回去
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R9：三条（2 high + 1 medium），最彻底的一轮（73 条查看命令）
#
# A 回滚守卫**只看我想到的那三样**（files 身份 / pool 身份 / cursor 方向），
#   其余非生命周期字段全都能被一份过期副本改写 —— 第①问（按字段穷尽）
#   应用到**守卫本身**，我又只列了想得到的那几个。
# B `recovering_from_crash=True` 是**无限制**的旁路：spec 只允许删「那一只在途
#   的股」并把该层 cursor 退到它的下标，而这个 API 收不到目标、也不校验增量。
# C 语法合法的 JSON 仍可能抛**裸 ValueError**（超长整数撞 Python 的位数上限）。
# ═════════════════════════════════════════════════════════════


def _rich(**kw):
    """一份带齐「计数 / 历史 / 遥测」的账本。"""
    return _valid_manifest(committed_bytes=9_000_000,
                           failures=[{"stock_code": "600006.SH", "attempts": 2}],
                           batches=[{"n": 1}], inflight_rollbacks={"1": 2}, **kw)


def _committed(fd, m):
    """先提交一份，返回运行凭据。"""
    ledger = begin_run(fd)
    commit_stock(fd, m, ledger=ledger)
    return ledger


@pytest.mark.parametrize("label,mutate", [
    # ⚠️ 值必须**停在固有下限之上**：写成 1 时 R16 新加的
    #    「committed_bytes ≥ files 之和 + export_log」会**抢先**把它拒掉，
    #    单调守卫删掉本档也照样绿（Opus 评审 [medium]，本机变异实测零红）。
    #    退到**恰好等于**下限 ⇒ 只有单调守卫能拦它。
    ("committed_bytes 被调小", lambda t: t.__setitem__("committed_bytes",
                                                       _min_bytes(t))),
    ("failures[].attempts 被清零", lambda t: t["failures"][0].__setitem__("attempts", 0)),
    ("batches 历史被丢弃", lambda t: t.__setitem__("batches", [])),
    ("inflight_rollbacks 遥测被丢弃", lambda t: t.__setitem__("inflight_rollbacks", {})),
    ("已提交文件的 sha256 被改", lambda t: t["files"][0].__setitem__("sha256", "0" * 64)),
    ("已提交文件的 bytes 被改", lambda t: t["files"][0].__setitem__("bytes", 1)),
    ("冻结的 seed 被换", lambda t: t.__setitem__("seed", "别人的-seed")),
    ("冻结的 universe 被换",
     lambda t: t["source_snapshot"]["universe"].__setitem__("BJ", [])),
    ("冻结的 source_mount 被换",
     lambda t: t["source_mount"].__setitem__("device", "//别人/share")),
])
def test_a_stale_snapshot_cannot_rewrite_committed_state(tmp_path, label, mutate):
    """⭐⭐ [R9 high A] 这 9 个字段此前**逐个实测全部能被改写**。

    危害各不相同、但都实在：累计字节调小 → **绕开 `--max-bytes` 硬上限**；
    重试次数清零 → **复活已耗尽的候选**；历史与遥测被丢弃 → 报告里的
    `inflight_rollbacks` 归零，把本机故障史抹成「市场就这样」；
    已提交文件的 bytes/sha256 被改 → **完整性基线被污染**，
    pilot 的 `staging_intact` 从此校验的是一条假基线；
    冻结的 seed / universe / source_mount 被换 → staging 与归属标记**永久对不上**。

    判别力：删掉对应那条判据，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _rich()
        ledger = _committed(fd, m)
        tampered = copy.deepcopy(m)
        mutate(tampered)
        _recompute_evidence(tampered)
        with pytest.raises(ManifestInvalidError):
            commit_stock(fd, tampered, ledger=ledger)
    finally:
        os.close(fd)


def test_legitimate_growth_of_counters_and_history_is_accepted(tmp_path):
    """⭐ 方向②：这些字段**正常往前走**必须照常放行，否则整条流水线动不了。

    没有这一条，一个「所有非生命周期字段都必须逐字不变」的过严实现也能让
    上面 9 档全绿 —— 而那会让第二只股根本提交不了。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _rich()
        ledger = _committed(fd, m)
        grown = copy.deepcopy(m)
        # ⚠️ 新增两条文件记录时，累计量必须**至少涨够它们的字节数**（R14 high B）。
        _added = 2 * 1234567
        grown["failures"][0]["attempts"] = 3                        # 重试次数增加
        grown["failures"].append({"stock_code": "600008.SH", "attempts": 1})
        grown["batches"].append({"n": 2})                           # 历史追加
        grown["inflight_rollbacks"]["1"] = 3                        # 遥测增加
        grown["inflight_rollbacks"]["2"] = 1
        grown = _with_more_stocks(grown)      # 再拉一只股（内部已把累计量涨够）
        commit_stock(fd, grown, ledger=ledger)
        on = read_manifest(fd)
        assert on["committed_bytes"] == 9_000_000 + _added
        assert len(on["files"]) == 6 and len(on["batches"]) == 2
    finally:
        os.close(fd)


# ── B：崩溃恢复必须是**窄口**，不是旁路 ──────────────────────

def _multi_stock():
    m = _valid_manifest()
    for code, name, idx in [("600004.SH", "浦发银行", 1), ("600006.SH", "工商银行", 2)]:
        m["files"] += [_file_rec(code, name, "1m"), _file_rec(code, name, "daily")]
        m["pool_order"]["SH"].append({"code": code, "universe_idx": idx})
    m["cursor"] = {"SH": 3, "SZ": 1, "BJ": 0}
    _fix_bytes(m)
    return _recompute_evidence(m)


def test_recovery_cannot_wipe_stocks_outside_its_scope(tmp_path):
    """⭐⭐ [R9 high B] 声明「崩溃恢复」此前是**无限制**旁路。

    本机复现：一次「恢复」把所有市场的所有股票全清了、cursor 全归零，
    而 spec §4.4 恢复第③档只允许**删那一只在途的股**并把**该层** cursor
    退到它的 `universe_idx`。后果：已提交的 CSV 全部变成无主文件，
    整轮进度丢光，而账本结构上还是合法的。

    判别力：把范围描述符换回布尔旁路，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = _committed(fd, _multi_stock())
        wipe = _valid_manifest()
        wipe["pool_order"] = {"SH": [], "SZ": [], "BJ": []}
        wipe["files"] = []
        wipe["cursor"] = {"SH": 0, "SZ": 0, "BJ": 0}
        _recompute_evidence(wipe)
        with pytest.raises(ManifestInvalidError, match="范围|超出|只允许"):
            commit_stock(fd, wipe, ledger=ledger,
                         recovery=RecoveryScope(stock_code="600004.SH",
                                                market="SH", universe_idx=1))
    finally:
        os.close(fd)


def test_recovery_removes_exactly_the_inflight_stock(tmp_path):
    """⭐⭐ 方向②：spec 明写允许的那一次回退必须**跑得通**。

    §4.4 恢复第③档：只删该股的 files / pool_order 条目，
    并 `cursor[market] ← min(cursor, universe_idx)`。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        rolled = copy.deepcopy(full)
        rolled["files"] = [f for f in rolled["files"] if f["stock_code"] != "600004.SH"]
        rolled["pool_order"]["SH"] = [e for e in rolled["pool_order"]["SH"]
                                      if e["code"] != "600004.SH"]
        rolled["cursor"]["SH"] = 1
        # R1（2026-10-01）：恢复必须**恰好退还**被移除记录的字节。
        _removed = sum(f["bytes"] for f in full["files"]
                       if f["stock_code"] == "600004.SH")
        rolled["committed_bytes"] = full["committed_bytes"] - _removed
        _recompute_evidence(rolled)
        commit_stock(fd, rolled, ledger=ledger,
                     recovery=RecoveryScope(stock_code="600004.SH",
                                            market="SH", universe_idx=1))
        on = read_manifest(fd)
        assert {f["stock_code"] for f in on["files"]} == {"600000.SH", "000001.SZ",
                                                          "600006.SH"}
        assert on["cursor"]["SH"] == 1 and on["cursor"]["SZ"] == 1
        assert on["committed_bytes"] == full["committed_bytes"] - _removed, \
            "退还必须真的落盘，不能只是通过了守卫"
    finally:
        os.close(fd)


def test_recovery_still_enforces_every_unrelated_invariant(tmp_path):
    """⭐ 恢复只放开「删那一只股」，**其余不变量照旧**（codex R9 原话）。

    这里在一次合法范围的恢复里顺手把 seed 换掉 —— 必须仍被拒。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        rolled = copy.deepcopy(full)
        rolled["files"] = [f for f in rolled["files"] if f["stock_code"] != "600004.SH"]
        rolled["pool_order"]["SH"] = [e for e in rolled["pool_order"]["SH"]
                                      if e["code"] != "600004.SH"]
        rolled["cursor"]["SH"] = 1
        rolled["seed"] = "别人的-seed"                      # 顺手夹带
        _recompute_evidence(rolled)
        with pytest.raises(ManifestInvalidError, match="seed"):
            commit_stock(fd, rolled, ledger=ledger,
                         recovery=RecoveryScope(stock_code="600004.SH",
                                                market="SH", universe_idx=1))
    finally:
        os.close(fd)


def test_recovery_scope_rejects_malformed_descriptors():
    """范围描述符本身在构造期就要挡住非法值（与本模块其它构造期校验同规格）。"""
    ok = dict(stock_code="600004.SH", market="SH", universe_idx=1)
    for k, bad in [("stock_code", "600004"), ("stock_code", 123),
                   ("market", "XX"), ("market", None),
                   ("universe_idx", -1), ("universe_idx", "1"),
                   ("universe_idx", True)]:
        with pytest.raises(ValueError):
            RecoveryScope(**dict(ok, **{k: bad}))
    with pytest.raises(ValueError, match="后缀|一致"):
        RecoveryScope(stock_code="600004.SH", market="SZ", universe_idx=1)


# ── C：解析器级异常 ──────────────────────────────────────────

def test_an_oversized_integer_is_rejected_as_a_manifest_error(tmp_path):
    """⭐ [R9 medium C] Python 3.11（CI 钉的版本）对超过 4300 位的整数
    在 `int()` 转换时抛**裸 `ValueError`**，而不是 `JSONDecodeError`。

    一份约 5 KB 的 manifest（远低于 64 MiB 上限）就能让读回口带着原始
    traceback 崩掉，`ManifestInvalidError` 那句恢复指引一个字都印不出来
    —— 与 S2-F9、S2-F10 是同一族：**守卫自己被它该抓的那种损坏弄坏了**。

    判别力：把 `except` 改回只接 `JSONDecodeError`，本条必红。
    """
    _d, fd = _staging(tmp_path, raw='{"manifest_version": ' + "9" * 5000 + "}")
    try:
        with pytest.raises(ManifestInvalidError):
            read_manifest(fd)
    finally:
        os.close(fd)


def test_a_deeply_nested_json_is_rejected_as_a_manifest_error(tmp_path):
    """同族：深嵌套 JSON 会撞递归上限抛 `RecursionError`（不是 ValueError）。"""
    _d, fd = _staging(tmp_path, raw="[" * 20000 + "]" * 20000)
    try:
        with pytest.raises(ManifestInvalidError):
            read_manifest(fd)
    finally:
        os.close(fd)


def test_recovery_cursor_may_only_go_to_the_declared_index(tmp_path):
    """⭐ 隔离「恢复的 cursor 只许退到 `min(cursor, universe_idx)`」这一条判据。

    这里删的股、删的池条目**都在声明范围内**（files / pool 两条判据都放行），
    只有 cursor 退过了头 —— 于是只剩 cursor 那条够得着。

    ⚠️ **`files` 那一侧的范围判据造不出专属档（如实登记）**：
    要让它单独触发，就得让 pool 判据放行，而账本自身的一致性规则（R21-F3）
    要求每个池条目恰配 1m + daily 两条文件记录 —— 少一边就先被读侧校验拒掉。
    这与前面 `_require_no_progress_rollback` 那条登记是**同一个结构性绑定**。

    判别力：把 cursor 的范围判据放宽成「声明了恢复就随便退」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        rolled = copy.deepcopy(full)
        rolled["files"] = [f for f in rolled["files"] if f["stock_code"] != "600004.SH"]
        rolled["pool_order"]["SH"] = [e for e in rolled["pool_order"]["SH"]
                                      if e["code"] != "600004.SH"]
        rolled["cursor"]["SH"] = 0          # 声明的是 idx=1，却退到了 0
        _recompute_evidence(rolled)
        with pytest.raises(ManifestInvalidError, match="游标"):
            commit_stock(fd, rolled, ledger=ledger,
                         recovery=RecoveryScope(stock_code="600004.SH",
                                                market="SH", universe_idx=1))
    finally:
        os.close(fd)


def test_recovery_may_not_touch_another_markets_cursor(tmp_path):
    """⭐ 同族：恢复声明的是 SH 层，就不许顺手把 SZ 层的 cursor 也退回去。"""
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        rolled = copy.deepcopy(full)
        rolled["files"] = [f for f in rolled["files"] if f["stock_code"] != "600004.SH"]
        rolled["pool_order"]["SH"] = [e for e in rolled["pool_order"]["SH"]
                                      if e["code"] != "600004.SH"]
        rolled["cursor"]["SH"] = 1
        rolled["cursor"]["SZ"] = 0          # 顺手夹带别的层
        _recompute_evidence(rolled)
        with pytest.raises(ManifestInvalidError, match="SZ"):
            commit_stock(fd, rolled, ledger=ledger,
                         recovery=RecoveryScope(stock_code="600004.SH",
                                                market="SH", universe_idx=1))
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R10：两条 high，**两条都是我 R9 那次修复自己引入的**
#
# A 我那条「attempts 只增不减」把 spec 自己的**重试成功**路径堵死了
#   （§4.4:350 + O2-F14 原文：「重试成功即把该条目移出 failures 并计入 batches」）
#   —— 又一次修过头，而且是方向②没测到的那一半：我为「增长」配了放行档，
#   **没为「合法的移除」配**。
# B 我那些守卫写成 `if isinstance(旧) and isinstance(新) …`，于是**类型不符或
#   字段缺席时守卫被跳过**而不是拒绝 —— 「对坏输入要健壮」被我写成了
#   「对坏输入就放行」。⚠️ 这是 S2-F9 那条纪律的**反向陷阱**。
# ═════════════════════════════════════════════════════════════


def _retry_succeeded(m):
    """把 600004.SH 从 failures 里移出，并给它补上「成功」的证据。"""
    t = copy.deepcopy(m)
    t["files"] += [_file_rec("600004.SH", "浦发银行", "1m"),
                   _file_rec("600004.SH", "浦发银行", "daily")]
    t["pool_order"]["SH"].append({"code": "600004.SH", "universe_idx": 1})
    t["cursor"]["SH"] = 2
    t["failures"] = [f for f in t["failures"] if f["stock_code"] != "600004.SH"]
    _fix_bytes(t)
    return _recompute_evidence(t)


def test_a_successfully_retried_stock_may_leave_the_failure_ledger(tmp_path):
    """⭐⭐ [R10 high A] 方向②：spec 明写「**重试成功即把该条目移出 `failures`**」
    （§4.4:350 与 O2-F14）。我那条「attempts 只增不减」把这条路堵死了 ——
    于是一个只是**瞬时**失败过的候选**永远回不到池子里**，池子凭空缩水，
    最终可能报出假的「池穷尽 / 达不到地板」，而那是要记到市场账上的结论。

    判别力：把「移出必须自证成功」那一支删掉（退回一律拒），本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(failures=[{"stock_code": "600004.SH",
                                       "universe_idx": 1, "attempts": 1}])
        ledger = _committed(fd, m)
        commit_stock(fd, _retry_succeeded(m), ledger=ledger)
        on = read_manifest(fd)
        assert on["failures"] == []
        assert any(e["code"] == "600004.SH" for e in on["pool_order"]["SH"])
    finally:
        os.close(fd)


def test_a_failure_entry_may_not_vanish_without_proof_of_success(tmp_path):
    """⭐ 与上一条配对：**只有自证成功**才准移出。

    没有这一条，「移出一律放行」的实现也能让上一条绿 —— 而那正是
    「重试次数被清零、候选被复活」那个洞换了个形状。
    自证 = 该股在 `pool_order` 里有锚点条目、且 `files` 里恰好两条记录。

    ⚠️ **「恰好两条记录」那半边造不出专属档（如实登记，本片第三次撞同一个耦合）**：
    要单独触发它，就得构造「池里有该股、files 却不足两条」——而那本身就是一份
    **非法账本**（R21-F3），落盘前的读侧校验会先把它拒掉，走不到这条判据。
    与 `_require_no_progress_rollback` 里 files/pool 那两处登记同源。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(failures=[{"stock_code": "600004.SH",
                                       "universe_idx": 1, "attempts": 1}])
        ledger = _committed(fd, m)
        sneaky = copy.deepcopy(m)
        sneaky["failures"] = []            # 凭空移出，没有任何成功证据
        _recompute_evidence(sneaky)
        with pytest.raises(ManifestInvalidError, match="failures"):
            commit_stock(fd, sneaky, ledger=ledger)
    finally:
        os.close(fd)


@pytest.mark.parametrize("label,mutate", [
    ("committed_bytes 换成字符串", lambda t: t.__setitem__("committed_bytes", "0")),
    ("committed_bytes 换成 None", lambda t: t.__setitem__("committed_bytes", None)),
    ("batches 换成等长但内容不同", lambda t: t.__setitem__("batches", [{"n": 999}])),
    ("batches 换成非列表", lambda t: t.__setitem__("batches", "x")),
    ("inflight_rollbacks 换成非字典", lambda t: t.__setitem__("inflight_rollbacks", [])),
])
def test_a_monotonic_field_may_not_be_erased_by_omission_or_wrong_type(
        tmp_path, label, mutate):
    """⭐⭐ [R10 high B] 守卫此前写成「两边类型都对才比」——于是**字段缺席或
    类型不对时守卫被跳过**，改写照样落盘。而这些都是**扩展字段**，
    读侧校验（`validate_manifest`）根本不要求它们存在，兜不住。

    「对坏输入要健壮」（S2-F9）指的是**别崩**，**不是别拦**。
    正确姿势：**上一份里有的单调字段，新的必须仍在、类型仍对、且满足转移规则**。

    ⚠️ `batches` 还要求**旧列表是新列表的前缀**——只比长度的话，
    一次等长改写就能把历史悄悄换掉（本机复现过）。

    判别力：把对应那条改回「类型不符就跳过」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(committed_bytes=9_000_000, batches=[{"n": 1}],
                            inflight_rollbacks={"1": 2})
        ledger = _committed(fd, m)
        tampered = copy.deepcopy(m)
        mutate(tampered)
        _recompute_evidence(tampered)
        with pytest.raises(ManifestInvalidError):
            commit_stock(fd, tampered, ledger=ledger)
    finally:
        os.close(fd)


def test_batches_may_grow_by_appending(tmp_path):
    """方向②：`batches` 追加必须放行（前缀不变即可），否则历史永远记不下去。"""
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(batches=[{"n": 1}])
        ledger = _committed(fd, m)
        grown = copy.deepcopy(m)
        grown["batches"].append({"n": 2})
        _recompute_evidence(grown)
        commit_stock(fd, grown, ledger=ledger)
        assert read_manifest(fd)["batches"] == [{"n": 1}, {"n": 2}]
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R11：1 high + 1 medium
#   A 恢复的两半（删条目 / 退游标）我是**各自独立**判的，而 spec §4.4 恢复第③档
#     是**一次耦合的转移**。删了却不退 → 那只股永远不会被重拉、池子静默缩水。
#   B §4.5:785（O4-F2）明写「per-stock 提交时这两个字段的取值**必须写死**：
#     `source_verification: "partial"` + evidence `{"level":"partial","passes":[]}`」
#     —— 我实现时**漏了这条**，调用方的 `full` 标签被原样写盘。
# ═════════════════════════════════════════════════════════════


def _scope(idx=1):
    return RecoveryScope(stock_code="600004.SH", market="SH", universe_idx=idx)


def _drop_stock(m, code="600004.SH"):
    t = copy.deepcopy(m)
    t["files"] = [f for f in t["files"] if f["stock_code"] != code]
    for mk in ("SH", "SZ", "BJ"):
        t["pool_order"][mk] = [e for e in t["pool_order"][mk] if e["code"] != code]
    return t


def test_recovery_removing_a_stock_must_also_rewind_the_cursor(tmp_path):
    """⭐⭐ [R11 high A] 恢复是**一次耦合的转移**：删该股条目 **且**
    `cursor[market] ← min(cursor, universe_idx)`（spec §4.4 恢复第③档）。

    我把两半各自独立判了 → 「删了条目、游标原样停在后面」照样通过。
    后果：那只股**永远不会被重新拉取**（游标已经走过它），池子静默缩水，
    最终可能报出假的池穷尽 —— 正是恢复流程本来要消灭的那个状态。

    判别力：把耦合检查删掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        bad = _drop_stock(full)          # cursor 原样不动
        _recompute_evidence(bad)
        with pytest.raises(ManifestInvalidError, match="游标|cursor"):
            commit_stock(fd, bad, ledger=ledger, recovery=_scope())
    finally:
        os.close(fd)


def test_recovery_may_not_rewind_the_cursor_without_removing_the_stock(tmp_path):
    """⭐ 反方向：只退游标、不删该股条目，也超出了恢复的确切范围。

    判别力：把「未删除时不许退游标」那半删掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        only_rewind = copy.deepcopy(full)
        only_rewind["cursor"]["SH"] = 1        # 退了，但条目都还在
        _recompute_evidence(only_rewind)
        with pytest.raises(ManifestInvalidError, match="游标|cursor"):
            commit_stock(fd, only_rewind, ledger=ledger, recovery=_scope())
    finally:
        os.close(fd)


def test_recovery_scope_must_be_anchored_in_the_frozen_universe(tmp_path):
    """⭐ [R11 high A 同族] 声明的 `universe_idx` 必须在**冻结名单**里确实是这只股。

    spec 对在途标记的形状校验就要求 `source_snapshot.universe[market][idx] == code`
    ——恢复范围是同一件事，否则一个错的下标能让 cursor 退到任意位置。
    ⚠️ 构造期查不了这个（`RecoveryScope` 手里没有 manifest），只能在提交时查。

    判别力：删掉锚点核对，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        bad = _drop_stock(full)
        bad["cursor"]["SH"] = 0
        _recompute_evidence(bad)
        with pytest.raises(ManifestInvalidError, match="锚点|冻结|universe"):
            # 冻结名单里 SH[0] 是 600000.SH，不是 600004.SH
            commit_stock(fd, bad, ledger=ledger, recovery=_scope(idx=0))
    finally:
        os.close(fd)


def test_recovery_of_a_never_committed_stock_needs_no_removal(tmp_path):
    """方向②：恢复第①档（manifest 里该股无记录，崩在提交之前）——
    什么都不用删、`cursor` 也不推进，必须照常提交（它要记 inflight_rollbacks）。

    没有这一条，一个「声明了恢复就**必须**删点什么」的过严实现也能让上面几条绿，
    而那会让第①档根本提交不了。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(inflight_rollbacks={"1": 1})
        ledger = _committed(fd, m)
        again = copy.deepcopy(m)
        again["inflight_rollbacks"]["1"] = 2      # 只是遥测 +1
        _recompute_evidence(again)
        commit_stock(fd, again, ledger=ledger, recovery=_scope())
        assert read_manifest(fd)["inflight_rollbacks"]["1"] == 2
    finally:
        os.close(fd)


# ── B：per-stock 提交的校验级别写死 partial ──────────────────

def test_commit_stock_always_publishes_partial_verification(tmp_path):
    """⭐⭐ [R11 medium B] spec §4.5:785（O4-F2）明写 per-stock 提交时
    `source_verification` / `source_verification_evidence` **取值写死**：
    `partial` + 空 passes。

    不写死的后果（codex 的场景）：一棵干净 staging 用 `--skip-existing-verify`
    起跑，一次「只失败、没新增文件」的提交把上一次的 `full` 存根**原样写回**
    （它结构上仍然合法）；若进程随后崩在收尾之前，**磁盘上那份账本就一直
    声称自己是 full 级**，而本次运行明确跳过了校验。

    判别力：把这两行投影删掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest()                       # 调用方那份写着 full + 两趟
        assert m["source_verification"] == "full"
        ledger = begin_run(fd)
        commit_stock(fd, m, ledger=ledger)
        on = read_manifest(fd)
        assert on["source_verification"] == "partial"
        assert on["source_verification_evidence"] == {"level": "partial", "passes": []}
    finally:
        os.close(fd)


def test_commit_final_still_publishes_the_real_verification_level(tmp_path):
    """方向②：**收尾提交**才是定级的地方，不得被一并写死成 partial。

    没有这一条，「两个入口都写死 partial」的实现也能让上一条绿 ——
    而那会让 full / snapshot 级永远发布不出来，出货资格永远拿不到。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        commit_stock(fd, _valid_manifest(), ledger=ledger)
        written = commit_final(fd, _valid_manifest(), outcome=clean_finish(),
                               ledger=ledger)
        assert written["source_verification"] == "full"
        assert len(read_manifest(fd)["source_verification_evidence"]["passes"]) == 2
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# 控制者自查（R12 等配额期间，用第⑪问追 R11-B 的另一半）
#
# R11 报的是「**per-stock 提交**把调用方的 full 标签原样写盘」。同族的另一处：
# **收尾提交**同样照发调用方给的级别，而 spec §4.5:342 明写
# 「**一旦使用 `--skip-existing-verify`，manifest 与 pilot 报告都打上
#   `source_verification: "partial"`**」——运行凭据里根本没记住这个开关。
# ═════════════════════════════════════════════════════════════


def test_a_skip_verify_run_can_never_publish_a_full_label(tmp_path):
    """⭐⭐ 用了 `--skip-existing-verify` 的运行，**收尾也不许发布 full/snapshot**。

    spec §4.5:342 的原话：「宁可让报告自己承认它证不了什么，也不要让读者以为
    它证过。」而此前收尾提交照发调用方给的 `full` —— 一次明确跳过了校验的运行
    产出一份**自称完整校验过**的账本，下游据此判出货资格。

    ⚠️ 与 R11-B 同族：那条管 per-stock 提交，这条管**收尾**提交
    （第⑪问：评审报了 A 处，先问「同样的改动我还做在哪些地方」）。

    判别力：把凭据里的 `skip_existing_verify` 位或收尾的投影删掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd, skip_existing_verify=True)
        assert ledger.skip_existing_verify is True
        commit_stock(fd, _valid_manifest(), ledger=ledger)
        written = commit_final(fd, _valid_manifest(), outcome=clean_finish(),
                               ledger=ledger)
        assert written["source_verification"] == "partial"
        assert written["source_verification_evidence"] == {"level": "partial",
                                                           "passes": []}
        assert read_manifest(fd)["source_verification"] == "partial"
    finally:
        os.close(fd)


def test_a_normal_run_still_publishes_the_earned_label(tmp_path):
    """方向②：**没**用那个开关时，收尾必须能发布真实级别。

    没有这一条，「收尾一律写死 partial」的实现也能让上一条绿 ——
    而那会让 full / snapshot 永远发布不出来、出货资格永远拿不到。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        assert ledger.skip_existing_verify is False
        commit_stock(fd, _valid_manifest(), ledger=ledger)
        written = commit_final(fd, _valid_manifest(), outcome=clean_finish(),
                               ledger=ledger)
        assert written["source_verification"] == "full"
        assert len(written["source_verification_evidence"]["passes"]) == 2
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R12：两条 high
#   A **运行凭据本身是可变的** —— 它记的是安全事实（跳没跳过校验、见没见过账本、
#     那份账本的指纹），而调用方一行赋值就能抹掉；两个提交入口还**不核对**
#     传进来的到底是不是真凭据（鸭子类型照收）。
#     ⚠️ 与 R1 那条「escape 证据塞进 frozen dataclass 仍可变」同族——
#        **凡承载安全事实的对象，先问「调用方改得动吗」**。
#   B **`failures` 里放两条同名记录**就能绕开有界重试：转移守卫按 stock_code
#     收进 dict（后者覆盖前者），而读侧根本不校验 `failures`。
# ═════════════════════════════════════════════════════════════


def test_the_run_ledger_cannot_be_mutated_by_the_caller(tmp_path):
    """⭐⭐ [R12 high A] 凭据的每个字段都是安全事实，必须改不动。

    本机复现三档：
    · 把 `skip_existing_verify` 改回 False → **跳过校验的运行又发布了 full**；
    · 把 `existed` 改成 False → 被删掉的账本被当成引导态**凭空重建**；
    · `digest` 同理（改成任意值即可让「被替换」检测失效）。

    判别力：去掉 `frozen=True`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd, skip_existing_verify=True)
        for field, value in [("skip_existing_verify", False), ("existed", True),
                             ("digest", "0" * 64), ("lifecycle", {})]:
            with pytest.raises(AttributeError):
                setattr(ledger, field, value)
    finally:
        os.close(fd)


def test_commit_entry_points_reject_a_counterfeit_ledger(tmp_path):
    """⭐ [R12 high A 同族] 「凭据不可变」挡不住**另造一个**。

    两个提交入口此前不核对类型，任何带着同名属性的对象都收 ——
    一个 `existed=False` 的假凭据就能让「账本被删」重新变成「引导态」。

    判别力：去掉 isinstance 核对，本条必红。
    """
    class Counterfeit:
        existed = False
        digest = None
        lifecycle = {}
        skip_existing_verify = False

        def _advance(self, *a):
            pass

    d, fd = _staging(tmp_path)
    try:
        for call in (lambda: commit_stock(fd, _valid_manifest(), ledger=Counterfeit()),
                     lambda: commit_final(fd, _valid_manifest(),
                                          outcome=clean_finish(),
                                          ledger=Counterfeit())):
            with pytest.raises(ValueError, match="RunLedger"):
                call()
    finally:
        os.close(fd)


@pytest.mark.parametrize("order", ["低在前", "高在前"])
def test_duplicate_failure_records_are_refused(tmp_path, order):
    """⭐⭐ [R12 high B] `failures` 里放两条同名记录就能绕开有界重试。

    转移守卫按 `stock_code` 收进 dict（**后者覆盖前者**），而读侧根本不校验
    `failures`（它是扩展字段）。于是 `[attempts 0, attempts 2]` 两条同名记录
    既过守卫、又过读侧校验 —— 而补拉时「先重试 `attempts < 2` 的条目」会命中
    **第一条**，**一个已经耗尽重试的候选被复活**，反复运行还可能原地打转。

    两种次序都要拦：低在前时守卫看到的是高值（放行），高在前时看到的是低值
    （虽然会被单调判据拦下，但拦下的理由是错的）。

    判别力：删掉重复检测，「低在前」那一档必红。
    """
    lo = {"stock_code": "600006.SH", "universe_idx": 2, "attempts": 0}
    hi = {"stock_code": "600006.SH", "universe_idx": 2, "attempts": 2}
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(failures=[dict(hi)])
        ledger = _committed(fd, m)
        dup = copy.deepcopy(m)
        dup["failures"] = [lo, hi] if order == "低在前" else [hi, lo]
        _recompute_evidence(dup)
        with pytest.raises(ManifestInvalidError, match="重复|同名"):
            commit_stock(fd, dup, ledger=ledger)
    finally:
        os.close(fd)


def test_distinct_failure_records_are_still_accepted(tmp_path):
    """方向②：不同股票各一条必须照常放行，否则失败台账根本记不下去。"""
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(failures=[{"stock_code": "600006.SH", "attempts": 1}])
        ledger = _committed(fd, m)
        more = copy.deepcopy(m)
        more["failures"].append({"stock_code": "000002.SZ", "attempts": 1})
        _recompute_evidence(more)
        commit_stock(fd, more, ledger=ledger)
        assert len(read_manifest(fd)["failures"]) == 2
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R13：两条 high —— **两条都是 R12 那次修复留下的边界**
#   A 恢复豁免只看「条数 + 在不在池里」，于是**换掉两条记录的路径/字节数/指纹**
#     仍是 (2, True)，既不触发「完全移除」也不需要退游标 —— 已提交股票被
#     **重新绑定到不同的文件**，原文件变孤儿，下游从此信任被换过的基线。
#   B `isinstance` 证明不了凭据**来自 begin_run** —— dataclass 的构造函数是公开的，
#     照着字段值另造一个一模一样的实例即可。冻结挡住了「改」，没挡住「重造」。
# ═════════════════════════════════════════════════════════════


def test_recovery_may_not_rebind_a_committed_stock_to_different_files(tmp_path):
    """⭐⭐ [R13 high A] 恢复豁免必须**只在该股被完全移除时**生效。

    本机复现：把 600004.SH 那两条记录的 `relative_path` / `bytes` / `sha256`
    全换掉、条数仍是 2、池条目原样保留 → 豁免照样放行、也不用退游标。
    后果：一只**已提交**的股票被重新绑定到**不同的（甚至不存在的）文件**，
    原文件变成无主孤儿，而 pilot 的 `staging_intact` 从此校验的是**被换过的基线**。

    判别力：把豁免的 `scoped_removed` 前置条件去掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        swap = copy.deepcopy(full)
        for f in swap["files"]:
            if f["stock_code"] == "600004.SH":
                f["relative_path"] = f["relative_path"].replace("600004", "699999")
                f["bytes"] = 1
                f["sha256"] = "e" * 64
        _recompute_evidence(swap)
        with pytest.raises(ManifestInvalidError, match="回滚|范围"):
            commit_stock(fd, swap, ledger=ledger, recovery=_scope())
    finally:
        os.close(fd)


def test_a_forged_ledger_of_the_real_class_is_refused(tmp_path):
    """⭐⭐ [R13 high B] 冻结挡住了「改」，没挡住「**重造**」。

    本机复现两档：
    · `RunLedger(real.existed, real.digest, real.lifecycle, False)` ——
      把「跳过校验」那一位关掉 → 收尾又发布了 `full`；
    · `RunLedger(False, None, {}, False)` —— 伪造成引导态 →
      **被删掉的账本被凭空重建**。

    ⇒ 凭据必须是**只有本模块造得出**的能力对象（构造期核对模块私有令牌）。

    判别力：去掉构造期的令牌核对，本条必红。
    """
    # ⚠️ 2026-09-01 订正：R14 之后凭据已不是 dataclass，而是**不透明句柄**
    # （安全事实存在模块内部的注册表里）。「另造一个」的形态也随之变了：
    # 公开构造路径直接拒绝，`object.__new__` 造出来的不在注册表里。
    with pytest.raises(ValueError, match="begin_run"):
        RunLedger()
    with pytest.raises(TypeError):
        RunLedger(True, "0" * 64, {}, False)          # 连签名都对不上了


def test_begin_run_still_produces_a_usable_ledger(tmp_path):
    """方向②：`begin_run` 造出来的那个必须照常能用，否则整条流水线动不了。"""
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        assert isinstance(ledger, RunLedger)
        commit_stock(fd, _valid_manifest(), ledger=ledger)
        commit_final(fd, _valid_manifest(), outcome=clean_finish(), ledger=ledger)
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R14：三条 high
#   A 令牌是 dataclass 的**初始化字段** → `dataclasses.replace` 连它一起复制；
#     `object.__setattr__` 也照样改得动冻结实例。
#     ⇒ 安全事实不能存在**调用方手里那个对象**上，只能存在模块内部。
#   B 累计字节守卫只拦「减少」→ **加了文件却原地不动**照样通过，
#     下一次运行从一个被低估的总数起步 → 突破 `--max-bytes` 硬上限。
#   C **引导态（首次提交）整个跳过了只看 payload 的检查** ——
#     `previous is None` 直接 return，连「同名 failures」都没查。
# ═════════════════════════════════════════════════════════════


def test_a_ledger_cannot_be_forged_by_reconstruction_or_setattr(tmp_path):
    """⭐⭐ [R14 high A] 凭据必须是**不透明句柄**，安全事实存在模块内部。

    本机复现两条绕法：
    · `dataclasses.replace(real, skip_existing_verify=False)` —— 令牌被一起复制，
      构造期核对照过 → 跳过校验的运行又发布了 `full`；
    · `object.__setattr__(real, "existed", False)` —— 冻结实例照样改得动。

    判别力：把安全事实搬回句柄自身的字段，本条必红。
    """
    import dataclasses as _dc
    d, fd = _staging(tmp_path)
    try:
        real = begin_run(fd, skip_existing_verify=True)
        with pytest.raises(TypeError):
            _dc.replace(real, skip_existing_verify=False)     # 已不是 dataclass
        with pytest.raises(AttributeError):
            object.__setattr__(real, "existed", False)        # 没有可写的字段
        with pytest.raises(ValueError, match="begin_run"):
            RunLedger()                                       # 也造不出空的
        assert real.skip_existing_verify is True              # 事实原样可读
    finally:
        os.close(fd)


def test_a_handle_not_issued_by_begin_run_is_refused(tmp_path):
    """⭐ 绕过注册表另造一个句柄（`object.__new__`）也必须被拒 ——
    句柄只是钥匙，钥匙不在锁里登记过就不算数。
    """
    d, fd = _staging(tmp_path)
    try:
        stray = object.__new__(RunLedger)
        with pytest.raises(ValueError, match="begin_run"):
            commit_stock(fd, _valid_manifest(), ledger=stray)
    finally:
        os.close(fd)


def test_committed_bytes_must_grow_with_newly_added_files(tmp_path):
    """⭐⭐ [R14 high B] 守卫只拦「减少」，于是**加了文件却原地不动**照样通过。

    本机复现：新增两条共 246 万字节的文件记录，而 `committed_bytes` 仍是 1000。
    后果：下一次运行从一个**被低估的累计值**起步，
    **突破 `--max-bytes` 这条硬上限**，最坏把仅约 30 GiB 的可用空间写满。

    判据取「**至少涨够新增文件的字节数**」而非严格相等：
    ⚠️ spec 未定「committed_bytes 计不计失败 `.part` 的字节」（5o 说 `--max-bytes`
    是逐块扣减的流式上限），严格相等会把那种合法记账方式判死。已在 spec 登记。

    判别力：把判据退回「只拦减少」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        # ⚠️ 必须留出**足够的余量**：不留时新增文件把固有下限抬到 _base 之上，
        #    R16 那条下限会**抢先**拒掉，本档对增量判据零判别力
        #    （Opus 评审 [medium]，本机变异实测：判据删掉后本档仍绿）。
        m = _fix_bytes(_valid_manifest(), extra=5_000_000)
        _base = m["committed_bytes"]
        ledger = _committed(fd, m)
        flat = _with_more_stocks(m)          # 加了两条文件记录
        flat["committed_bytes"] = _base      # 累计值原地不动（仍在固有下限之上）
        _recompute_evidence(flat)
        assert flat["committed_bytes"] >= _min_bytes(flat), "本档必须绕过固有下限"
        with pytest.raises(ManifestInvalidError, match="至少涨够"):
            commit_stock(fd, flat, ledger=ledger)
    finally:
        os.close(fd)


def test_committed_bytes_may_grow_by_more_than_the_new_files(tmp_path):
    """方向②：涨得**比新增文件更多**必须放行 —— 失败的 `.part` 也消耗了预算，
    而 spec 未规定它计不计。过严会把一种合法记账判死。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _fix_bytes(_valid_manifest())
        _base = m["committed_bytes"]
        ledger = _committed(fd, m)
        grown = _with_more_stocks(m)
        added = sum(f["bytes"] for f in grown["files"]
                    if f["stock_code"] == "600004.SH")
        grown["committed_bytes"] = _base + added + 999_999    # 多算了失败的 .part
        _recompute_evidence(grown)
        commit_stock(fd, grown, ledger=ledger)
        assert read_manifest(fd)["committed_bytes"] == _base + added + 999_999
    finally:
        os.close(fd)


def test_the_first_commit_still_refuses_duplicate_failures(tmp_path):
    """⭐⭐ [R14 high C] 引导态（磁盘上还没有账本）**整个跳过了只看 payload 的检查**。

    本机复现：**首次**提交就把 `[attempts 0, attempts 2]` 两条同名记录写了进去
    —— 既复活一个已耗尽重试的候选，又让**下一次**提交因为「重复」被拒，
    这棵 staging 当场卡死。

    根因是把「只看 payload 的固有检查」与「新旧对比的转移检查」绑在了同一个
    `if previous is None: return` 里。

    判别力：把重复检测挪回早退之后，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        first = _valid_manifest(failures=[{"stock_code": "600006.SH", "attempts": 0},
                                          {"stock_code": "600006.SH", "attempts": 2}])
        with pytest.raises(ManifestInvalidError, match="重复|同名"):
            commit_stock(fd, first, ledger=ledger)
    finally:
        os.close(fd)


# ═════════════════════════════════════════════════════════════
# codex R15：三条 high —— **层次终于变了**
#   A 打的是**核心提交语义**（不是我加的守卫）：提交 = 用调用方那份整体覆盖，
#     于是**省略**任何一个已持久化的顶层键就等于静默删掉它 —— O4-F10
#     「未知顶层键原样保留」那条前向兼容通道被打破。
#   B 是**一条 spec 要求我从来没实现**：P2-F3 明写「复校失败那一轮**不得推进
#     cursor、不得新增 files/pool_order**」。
#   C 才是守卫边界（S2-F29 那一族的又一次：字段缺席 → 判据永久不生效）。
# ═════════════════════════════════════════════════════════════


@pytest.mark.parametrize("entry", ["stock", "final"])
def test_a_commit_may_not_delete_a_persisted_top_level_key_by_omission(tmp_path, entry):
    """⭐⭐ [R15 high A] **省略即删除**，而 O4-F10 要求未知顶层键原样保留。

    那条通道正是 S3/S4 的 `failures` / `batches` / `inflight_rollbacks` / `quota`
    赖以流转、且**不需要 bump manifest_version** 的理由；它一旦漏水，
    「旧工具消费新版 manifest 后把不认识的字段丢掉 → 再用新工具打开时缺必需字段
    → 一棵 400 只股的 staging 被一次『用错版本跑补拉』永久毁掉」就重新成立。

    判别力：删掉「磁盘上有而 payload 没有的键原样带过来」那一步，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(committed_bytes=7_337_822, batches=[{"n": 1}],
                            未来某个安全字段={"x": 1}, 预筛统计={"剔除": 469})
        ledger = _committed(fd, m)
        lean = copy.deepcopy(m)
        del lean["预筛统计"]
        del lean["未来某个安全字段"]
        _recompute_evidence(lean)
        if entry == "stock":
            commit_stock(fd, lean, ledger=ledger)
        else:
            commit_final(fd, lean, outcome=clean_finish(), ledger=ledger)
        on = read_manifest(fd)
        assert on["预筛统计"] == {"剔除": 469}
        assert on["未来某个安全字段"] == {"x": 1}
    finally:
        os.close(fd)


def test_a_failed_recheck_run_may_not_have_advanced_progress(tmp_path):
    """⭐⭐ [R15 high B] spec P2-F3 明写：复校失败那一轮
    「**本次不得推进 `cursor`、不得新增 `files`/`pool_order` 条目**」——
    否则每次重跑都继续消耗冻结宇宙与 `--max-bytes` 预算，却永远清不掉 fatal。

    我此前只写了「保留 fatal + 换 stopped_reason」，**没有实现那半句**。
    本机复现：复校失败的那一轮先提交了一只股，收尾照样接受。

    ⚠️ **R16 更正**：原来的进攻路径是「先 `commit_stock` 拉一只股、再收尾」——
    codex R16 [high A] 证明那条路**本身就该被更早地掐掉**（复校必须先于任何
    per-stock 提交），现在它被新闸挡在前面了。本条改走**仍然够得到**的那一条：
    收尾提交自己交回来的 payload 带着新增的 `files`/`pool_order`/`cursor`——
    收尾那一次同样会落盘，所以这条判据仍是必需的，不是冗余。

    判别力：删掉「与运行起点比对」那一步，本条必红。
    """
    warn = _valid_manifest(fetch_fatal_error=_fatal(),
                           stopped_reason="staging_path_escape",
                           committed_bytes=7_337_822)
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, warn)
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)    # 本轮复校没过
        grown = _with_more_stocks(warn)                 # 收尾却交回一份推进过的
        with pytest.raises(ManifestInvalidError, match="推进|进度"):
            commit_final(fd, grown, ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="failed"))
    finally:
        os.close(fd)


def test_a_failed_recheck_run_that_stayed_put_is_accepted(tmp_path):
    """方向②：没推进进度的那一轮必须能把「复校失败」记下去，
    否则这棵 staging 连「我复校没过」都写不进账本。"""
    warn = _valid_manifest(fetch_fatal_error=_fatal(),
                           stopped_reason="staging_path_escape",
                           committed_bytes=7_337_822)
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, warn)
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        written = commit_final(fd, warn, ledger=ledger,
                               outcome=clean_finish(revisited_fatal_path=True,
                                                    staging_recheck="failed"))
        assert written["stopped_reason"] == "staging_recheck_failed"
        assert len(read_manifest(fd)["files"]) == 4
    finally:
        os.close(fd)


def test_growth_without_any_committed_bytes_is_refused(tmp_path):
    """⭐ [R15 high C] 账本里**一直不带** `committed_bytes` → 配额判据永久不生效。

    本机复现：files 从 4 条涨到 6 条，而该字段始终缺席，守卫一次都没触发。
    ⇒ 只要有 `files`，就必须带一个**非负整数**且**不小于已记录文件字节之和**。

    ⚠️ **只在写侧强制**：把它加进读侧必需键会构成「新增必需字段」，
    按 O2-F8 必须 bump `manifest_version` —— 那超出本片范围，已在 spec 登记。

    判别力：删掉这条，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        naked = copy.deepcopy(_valid_manifest())
        naked.pop("committed_bytes", None)
        ledger = begin_run(fd)
        with pytest.raises(ManifestInvalidError, match="committed_bytes"):
            commit_stock(fd, naked, ledger=ledger)
    finally:
        os.close(fd)


# ⚠️ 这里原有一条 R15 的正向档 `test_a_manifest_with_no_files_needs_no_committed_bytes`
# —— codex R16 [high C] 证明它**本身就是错的**：引导态账本 files 为空，
# 但盘上**已经躺着一份 staged export_log**（spec:538 它在第一份 manifest
# 之前落盘）。它被 `test_a_bootstrap_manifest_must_still_account_for_the_
# export_log` 取代（见文件末尾 R16 段）。
# ⚠️ 教训：写「方向②（合法状态不得被判死）」的正向档时，**也要按字段穷尽**
#    ——我当时只看了 `files`，没问「这份账本里还有谁占着字节」。


@pytest.mark.parametrize("field", ["batches", "inflight_rollbacks"])
def test_omitting_a_persisted_extension_field_carries_it_forward(tmp_path, field):
    """⭐ [R15 high A 的正向面] 「省略」扩展字段不再是**擦除**，而是**原样带过来**。

    （D-S5-1 起 `committed_bytes` 正式进读侧必需键，省略它必须被拒，见下方测试。）
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(batches=[{"n": 1}], inflight_rollbacks={"1": 2})
        _fix_bytes(m, extra=5_000_000)
        ledger = _committed(fd, m)
        lean = copy.deepcopy(m)
        lean.pop(field)
        _recompute_evidence(lean)
        commit_stock(fd, lean, ledger=ledger)
        assert read_manifest(fd)[field] == m[field]
    finally:
        os.close(fd)


def test_omitting_required_committed_bytes_is_rejected_not_carried_forward(tmp_path):
    """D-S5-1：`committed_bytes` 已入 REQUIRED_KEYS，省略它必须拒为 ManifestInvalidError。"""
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(batches=[{"n": 1}], inflight_rollbacks={"1": 2})
        _fix_bytes(m, extra=5_000_000)
        ledger = _committed(fd, m)
        lean = copy.deepcopy(m)
        lean.pop("committed_bytes")
        _recompute_evidence(lean)
        with pytest.raises(ManifestInvalidError, match="committed_bytes"):
            commit_stock(fd, lean, ledger=ledger)
    finally:
        os.close(fd)


# ── codex R16 的三条 high ───────────────────────────────────────
# 三条**全部**落在核心语义 / spec 漏实现，没有一条是守卫边界：
#   A 复校闸的**收口点位置**错了（判在收尾，而进度早已落盘）；
#   B `pool_order` 只比**集合**，spec:545 明写它是「按序追加」且是 pilot
#     的**唯一消费顺序来源**；
#   C 配额判据只算 `files`，漏掉 spec:532 明定的「唯一的非股级计账对象」。


def _warned(**kw):
    """一份带着「必须做全量复校才能清」记录的账本（上一次运行留下的）。"""
    return _valid_manifest(fetch_fatal_error=_fatal(),
                           stopped_reason="staging_path_escape", **kw)


def test_a_run_that_owes_a_staging_recheck_cannot_commit_a_stock_first(tmp_path):
    """⭐⭐ [R16 high A] P2-F3 的**收口点位置**错了。

    本机复现：带 `staging_path_escape` 的账本起跑 → per-stock 提交**照常落盘**
    （cursor 1→3、files 4→8）→ 直到收尾才抛。而抛异常**收不回**已经写进磁盘的
    进度：下一次重跑从被推进过的 cursor 起步，继续消耗冻结宇宙与 `--max-bytes`
    预算；更糟的是 P2-F3 为这一轮指定的 `stopped_reason: staging_recheck_failed`
    **一次都没记上**（磁盘上仍是上一轮的 `staging_path_escape`）。
    ⇒ 全量复校必须发生在**任何 per-stock 提交之前**。

    判别力：删掉 `commit_stock` 里那道复校闸，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        before = read_manifest(fd)
        with pytest.raises(ManifestInvalidError, match="复校"):
            commit_stock(fd, _with_more_stocks(_warned()), ledger=ledger)
        assert read_manifest(fd) == before        # 一个字节都没写
    finally:
        os.close(fd)


def test_an_attested_failure_keeps_every_per_stock_commit_shut(tmp_path):
    """⭐ 登记「复校没过」之后，per-stock 提交仍然一律拒绝。

    判别力：把闸的判据写成「登记过就放行」（不看结论），本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        with pytest.raises(ManifestInvalidError, match="复校"):
            commit_stock(fd, _with_more_stocks(_warned()), ledger=ledger)
    finally:
        os.close(fd)


def test_a_passing_recheck_reopens_per_stock_commits(tmp_path):
    """⭐ **正向档（必须有）**：复校过了，这棵修好的 staging 必须能继续拉股。

    没有这一档，一个**恒抛**的闸看起来处处在工作 —— 本仓最常踩的假绿家族。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        commit_stock(fd, _with_more_stocks(_warned()), ledger=ledger)
        assert len(read_manifest(fd)["files"]) == 6
    finally:
        os.close(fd)


def test_a_clean_run_never_owes_an_attestation(tmp_path):
    """⭐ **正向档**：账本上没有那类记录的运行，这道闸根本不该出现。

    判别力：把闸写成「一律要求登记」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        commit_stock(fd, _valid_manifest(), ledger=ledger)
        assert len(read_manifest(fd)["files"]) == 4
    finally:
        os.close(fd)


def test_a_source_escape_alone_does_not_owe_a_staging_recheck(tmp_path):
    """⭐ **正向档（判据边界）**：源树逃逸的清除只要前提①，
    它**不该**被这道 staging 复校闸卡住（`_needs_staging_recheck` 的定义）。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(
            fetch_fatal_error=_fatal("source_path_escape"),
            stopped_reason="source_path_escape"))
        ledger = begin_run(fd)
        commit_stock(fd, _with_more_stocks(_valid_manifest()), ledger=ledger)
        assert len(read_manifest(fd)["files"]) == 6
    finally:
        os.close(fd)


def test_the_recheck_verdict_cannot_be_flipped_once_attested(tmp_path):
    """⭐ 复校在一次运行里只做一次；允许改口就等于给「洗白失败」开了门。"""
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        attest_staging_recheck(ledger, passed=False)      # 重复登记同一结论：放行
        with pytest.raises(ValueError, match="改口|已登记"):
            attest_staging_recheck(ledger, passed=True)
    finally:
        os.close(fd)


def test_attest_requires_a_real_bool_and_a_real_ledger(tmp_path):
    """⭐ 与 `begin_run` / `revisited_fatal_path` 同一条纪律：
    非空字符串是**真值**，`passed="false"` 会把一次失败的复校登记成通过。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = begin_run(fd)
        for bad in ("false", 0, 1, None):
            with pytest.raises(ValueError, match="布尔"):
                attest_staging_recheck(ledger, passed=bad)
        # 类型对、但不在注册表里（伪造句柄）
        with pytest.raises(ValueError, match="RunLedger|注册表"):
            attest_staging_recheck(object.__new__(RunLedger), passed=True)
        # ⚠️ **类型不对**这一档才分得开两条判据：入口检查被关掉时，
        # 后面的 `ledger._state()` 会抛 `AttributeError` 而不是 `ValueError`
        # ——两条判据的文案都带 "RunLedger"，只用伪造句柄那一档会**互相掩盖**
        # （变异实测：入口检查关掉后零红）。
        for junk in ({"fake": 1}, None, "ledger"):
            with pytest.raises(ValueError, match="RunLedger"):
                attest_staging_recheck(junk, passed=True)
    finally:
        os.close(fd)


def test_the_final_outcome_must_match_the_attested_verdict(tmp_path):
    """⭐⭐ 登记的结论与收尾上报的结论**必须一致**。

    不查这一条时：登记 `failed` 把 per-stock 提交挡住，收尾却上报
    `passed` —— 一次**没通过**的复校照样把 fatal 清掉，本条闸白立。

    判别力：删掉一致性检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        with pytest.raises(ManifestInvalidError, match="登记|一致"):
            commit_final(fd, _warned(), ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="passed"))
    finally:
        os.close(fd)


def test_reporting_a_recheck_that_was_never_attested_is_refused(tmp_path):
    """⭐ 反方向：没登记过却上报结论 —— 模块手里那份记录才是唯一真相。"""
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        with pytest.raises(ManifestInvalidError, match="登记|一致"):
            commit_final(fd, _warned(), ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="passed"))
    finally:
        os.close(fd)


def test_an_attested_pass_flows_through_to_clearing_the_fatal(tmp_path):
    """⭐ **正向档**：登记 + 上报一致的那一轮，fatal 必须真的被清掉。"""
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        written = commit_final(fd, _warned(), ledger=ledger,
                               outcome=clean_finish(revisited_fatal_path=True,
                                                    staging_recheck="passed"))
        assert "fetch_fatal_error" not in written
        assert "stopped_reason" not in written
    finally:
        os.close(fd)


# ── B：`pool_order` 是**有序**的（spec:545「按序追加」）────────────

def test_committed_pool_entries_cannot_be_reordered(tmp_path):
    """⭐⭐ [R16 high B] 守卫把 `pool_order` 压成**集合**，只查「有没有少」。

    本机复现：已提交的 SH 池 `[600000, 600004, 600006]` 被**整个倒序**
    写回去，成员一个没少 → 放行。而 spec:545 明写 pilot **只从 manifest 读
    顺序**，`pool_order` 是它的唯一消费顺序来源 —— 顺序被改写等于换掉了
    「先消费哪几只」，断点续跑的 `already_done` 与「池穷尽」判定双双失真，
    而这一切不改变任何成员身份，**安静地**发生。

    判别力：把顺序判据改回集合比较，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        flipped = copy.deepcopy(full)
        flipped["pool_order"]["SH"] = list(reversed(flipped["pool_order"]["SH"]))
        with pytest.raises(ManifestInvalidError, match="顺序|次序"):
            commit_stock(fd, flipped, ledger=ledger)
    finally:
        os.close(fd)


def test_a_new_pool_entry_cannot_jump_ahead_of_committed_ones(tmp_path):
    """⭐⭐ [R16 high B 同族] 新条目**插到已提交条目之前**同样是改写顺序。

    「按序追加」= 上一份必须是新一份的**前缀**；只查「有没有少」时，
    插队的条目让 pilot 先消费一只**本该排在后面**的股。

    判别力：把前缀判据换成「集合只增不减」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        base = _valid_manifest()
        ledger = _committed(fd, base)
        jumped = copy.deepcopy(base)
        jumped["files"] += [_file_rec("600004.SH", "浦发银行", "1m"),
                            _file_rec("600004.SH", "浦发银行", "daily")]
        jumped["pool_order"]["SH"].insert(0, {"code": "600004.SH",
                                              "universe_idx": 1})
        jumped["cursor"]["SH"] = 2
        jumped["committed_bytes"] += 2 * 1234567
        _recompute_evidence(jumped)
        with pytest.raises(ManifestInvalidError, match="顺序|次序"):
            commit_stock(fd, jumped, ledger=ledger)
    finally:
        os.close(fd)


def test_appending_to_the_pool_is_still_the_normal_path(tmp_path):
    """⭐ **正向档**：正常的「按序追加」必须照常通过。"""
    d, fd = _staging(tmp_path)
    try:
        base = _valid_manifest()
        ledger = _committed(fd, base)
        commit_stock(fd, _with_more_stocks(base), ledger=ledger)
        assert [e["code"] for e in read_manifest(fd)["pool_order"]["SH"]] == \
            ["600000.SH", "600004.SH"]
    finally:
        os.close(fd)


def test_recovery_removal_keeps_everyone_elses_order(tmp_path):
    """⭐ **正向档**：崩溃恢复把**中间**那只股删掉是合法的，
    只要其余条目的相对次序原样保留。

    判别力：把恢复档的前缀判据写成「必须与上一份完全相同」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()                 # SH: 600000 / 600004 / 600006
        ledger = _committed(fd, full)
        fixed = _drop_stock(full)             # 删中间那只 600004
        fixed["cursor"]["SH"] = 1             # ← min(cursor, universe_idx)
        # R1（2026-10-01）：恢复必须恰好退还被移除记录的字节。
        _removed = sum(f["bytes"] for f in full["files"]
                       if f["stock_code"] == "600004.SH")
        fixed["committed_bytes"] = full["committed_bytes"] - _removed
        _recompute_evidence(fixed)
        commit_stock(fd, fixed, ledger=ledger, recovery=_scope())
        assert [e["code"] for e in read_manifest(fd)["pool_order"]["SH"]] == \
            ["600000.SH", "600006.SH"]
        assert read_manifest(fd)["committed_bytes"] == \
            full["committed_bytes"] - _removed
    finally:
        os.close(fd)


def test_recovery_may_not_reorder_the_survivors(tmp_path):
    """⭐ 恢复声明**只**授权删那一只；幸存条目的次序照旧不许动。

    判别力：恢复那一支若跳过顺序判据，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        fixed = _drop_stock(full)
        fixed["pool_order"]["SH"] = list(reversed(fixed["pool_order"]["SH"]))
        fixed["cursor"]["SH"] = 1
        _recompute_evidence(fixed)
        with pytest.raises(ManifestInvalidError, match="顺序|次序"):
            commit_stock(fd, fixed, ledger=ledger, recovery=_scope())
    finally:
        os.close(fd)


# ── C：staged export_log 也计入配额（spec:532）────────────────────

def test_the_staged_export_log_bytes_count_toward_the_quota(tmp_path):
    """⭐⭐ [R16 high C] 配额判据只加 `files`，漏掉 spec:532 明定的
    「**唯一的非股级计账对象**」staged `export_log.csv`。

    本机复现：`committed_bytes` 恰好等于四条 files 之和、把 export_log 的
    2399554 字节整个漏掉 → 放行。下一次运行从一个**被低估的总数**起步，
    `--max-bytes` 这条硬上限被突破正好一份 export_log 的量。

    判别力：把 export_log 那一项从下限里去掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest()
        m["committed_bytes"] = sum(f["bytes"] for f in m["files"])   # 只算 files
        ledger = begin_run(fd)
        with pytest.raises(ManifestInvalidError, match="committed_bytes"):
            commit_stock(fd, m, ledger=ledger)
    finally:
        os.close(fd)


def test_a_bootstrap_manifest_must_still_account_for_the_export_log(tmp_path):
    """⭐⭐ [R16 high C 的另一半] 引导态账本 **files 为空**，
    而 export_log 在**第一份 manifest 之前**就已落盘（spec:538）。

    ⚠️ 这一条推翻了我在 R15 那轮写下的正向档
    `test_a_manifest_with_no_files_needs_no_committed_bytes` ——
    我当时只想到「还没拷任何文件」，忘了盘上其实**已经躺着一份 export_log**。
    判据挂在 `if files:` 上，于是整个引导态被跳过，而引导态正是它最该管的那档。

    判别力：把触发条件写回 `if files:`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        empty = copy.deepcopy(_valid_manifest())
        empty.pop("committed_bytes", None)
        empty["files"] = []
        empty["pool_order"] = {"SH": [], "SZ": [], "BJ": []}
        empty["cursor"] = {"SH": 0, "SZ": 0, "BJ": 0}
        _recompute_evidence(empty)
        ledger = begin_run(fd)
        with pytest.raises(ManifestInvalidError, match="committed_bytes"):
            commit_stock(fd, empty, ledger=ledger)
    finally:
        os.close(fd)


def test_a_bootstrap_manifest_that_accounts_for_it_is_accepted(tmp_path):
    """⭐ **正向档**：引导态如实记上 export_log 的字节 → 照常通过。"""
    d, fd = _staging(tmp_path)
    try:
        empty = copy.deepcopy(_valid_manifest())
        empty["files"] = []
        empty["pool_order"] = {"SH": [], "SZ": [], "BJ": []}
        empty["cursor"] = {"SH": 0, "SZ": 0, "BJ": 0}
        empty["committed_bytes"] = empty["staged_export_log"]["bytes"]
        _recompute_evidence(empty)
        ledger = begin_run(fd)
        commit_stock(fd, empty, ledger=ledger)
        assert read_manifest(fd)["committed_bytes"] == 2399554
    finally:
        os.close(fd)


# ── Opus 对抗性评审（替代 codex 那一轮）的五条 ────────────────────
# ⚠️ 其中 A 与 C **都是 R16 那次修复自己引入的**：一致性检查把两个工厂函数
#    产出的合法结局全挡了；固有下限把两条老攻击档抬到了门槛以下。


def test_a_max_bytes_stop_is_publishable_after_a_passing_recheck(tmp_path):
    """⭐⭐ [Opus high] R16 的一致性检查把**唯一合法的恢复路径**堵死了。

    场景（正是 spec O4-F1 说「几乎必然」的那一个）：Run1 撞 `staging_path_escape`
    停在 56 只股；操作者修好目录树；Run2 做完 P2-F3 无条件要求的全量复校（通过）、
    登记、继续拉股，然后触到 `--max-bytes`（累计字节含 Run1）。
    此时 `max_bytes_stop()` 的 `staging_recheck` 恒为 `None`（工厂不收这个参数，
    因为决策表这一支根本不看它），而凭据里登记的是 `"passed"` ——
    R16 那条「上报必须等于登记」于是**拒绝发布**，报的还是
    「这份账本已不可信，请换新 staging + 新 seed 重拉」：
    **一棵几百只股的健康 staging 被劝报废**，而 O4-F1 特意要产出的
    `stopped_reason_secondary: "max_bytes"` 诊断一个字都没写下去。

    根因是**版本化不变量的漏检**：`max_bytes_stop()` 的注释说「决策表对这一支
    根本不看它们」——对 `resolve_final_lifecycle` 成立，但 R16 给
    `outcome.staging_recheck` **加了第二个消费者**，那句理由没被重核。

    判别力：把 `commit_final` 的一致性检查退回「无条件相等」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        prev = _warned()
        _seed_disk(fd, prev)
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        commit_stock(fd, _with_more_stocks(prev), ledger=ledger)
        written = commit_final(fd, _with_more_stocks(prev), ledger=ledger,
                               outcome=max_bytes_stop())
        assert written["fetch_fatal_error"] == _fatal()          # 一律保留
        assert written["stopped_reason"] == "staging_path_escape"
        assert written["stopped_reason_secondary"] == "max_bytes"
    finally:
        os.close(fd)


def test_a_new_escape_is_recordable_after_a_passing_recheck(tmp_path):
    """⭐⭐ [Opus high 同族] `escape_stop()` 同样被堵死 —— 后果更重：
    本次**新发生**的信任边界破坏根本记不进账本。

    判别力：同上。
    """
    d, fd = _staging(tmp_path)
    try:
        prev = _warned()
        _seed_disk(fd, prev)
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        written = commit_final(fd, prev, ledger=ledger, outcome=escape_stop(
            kind="staging_path_escape", relative_path="日K线_前复权/z.csv",
            component="日K线_前复权", errno="ELOOP"))
        assert written["fetch_fatal_error"]["relative_path"] == "日K线_前复权/z.csv"
        assert written["stopped_reason"] == "staging_path_escape"
    finally:
        os.close(fd)


def test_an_attested_failure_may_only_publish_the_named_outcome(tmp_path):
    """⭐ 反方向：登记为**失败**的那一轮，只许发布 P2-F3 那个具名结局。

    放开「非 clean 结局不查一致性」之后，若不加这条，`attest(False)` 之后
    发一个 `max_bytes_stop()` 就会把「复校没过」这个结论整个丢掉
    ——盘上只留下上一轮的 reason 加一条 max_bytes 附注。

    判别力：删掉 `attested == "failed"` 那一支，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        with pytest.raises(ManifestInvalidError, match="失败|具名"):
            commit_final(fd, _warned(), ledger=ledger, outcome=max_bytes_stop())
    finally:
        os.close(fd)


def test_a_non_clean_outcome_may_not_carry_a_recheck_verdict():
    """⭐ 「不可表达」必须落在 `__post_init__`，不能只落在工厂函数。

    两个工厂不收这个参数，但 `FinalOutcome` 是公开的 dataclass，
    直接构造 `FinalOutcome(kind="max_bytes", staging_recheck="passed")`
    能造出一个**决策表永远不看、而 commit_final 会拿去比对**的取值。

    判别力：把守卫挪回工厂函数，本条必红。
    """
    for kind, extra in [("max_bytes", {}),
                        ("escape", {"escape": {"kind": "staging_path_escape",
                                               "relative_path": "a/b.csv",
                                               "component": "a", "errno": "ELOOP"}})]:
        FinalOutcome(kind=kind, **extra)                        # 正向：不带就合法
        for verdict in ("passed", "failed"):
            with pytest.raises(ValueError, match="staging_recheck"):
                FinalOutcome(kind=kind, staging_recheck=verdict, **extra)


def test_attesting_a_recheck_the_run_does_not_owe_is_refused(tmp_path):
    """⭐ [Opus medium] 账本上**没有**那类记录时，登记复校结论会被静默丢弃。

    本机复现：干净账本 + `attest(passed=False)` → per-stock 提交**照样放行**
    （闸只看起跑状态），收尾走决策表分支②（上次没有 fatal）返回 `{}` ——
    「这棵树复校没过」这个结论**哪都没写**，而 4c 的 fail-closed 判据读到的
    是一份完全干净的账本。

    ⚠️ **为什么修法是「拒绝登记」而不是「把它记下来」**：pilot 的 fail-closed
    判据是「`fetch_fatal_error` 存在」（O4-F1），`stopped_reason` 只是人读附注 ——
    所以只写 reason 是**假安全**；要真生效就得**凭空造一个 fatal**
    （造不出 kind / relative_path / component / errno 四字段）。
    本入口只为 P2-F3 的前提②存在，账本上没有那类记录时它没有可写入的位置。
    这一轮的失败由 S4/S5 在**运行级**（rc≠0 + 报告）表达 —— 与 S2-F14
    已接受的那条残留同规格。已在 spec 登记。

    判别力：删掉这道前置检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())                  # 干净账本
        ledger = begin_run(fd)
        for verdict in (True, False):
            with pytest.raises(ValueError, match="没有|不欠"):
                attest_staging_recheck(ledger, passed=verdict)
    finally:
        os.close(fd)


def test_skip_existing_verify_is_refused_for_a_source_escape_too(tmp_path):
    """⭐ [Opus medium] 互斥判据**窄于 spec 原文**。

    spec §4.5:484 原文：「`--skip-existing-verify` 与「manifest 带 **escape 记录**」
    互斥——撞上即拒绝启动」，**没有限定 kind**。而实现只挡
    `_needs_staging_recheck` 那两种（staging 侧），于是带 `source_path_escape`
    的账本配上该 flag 能正常起跑，**并在同一轮把 fatal 清掉**
    （清除 source escape 只要前提①）——而这一轮恰恰跳过了「已 staged 的文件
    与源对不对得上」的校验，正是该 flag 跳过的那件事。本机端到端复现。

    判别力：把判据退回 `_needs_staging_recheck`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(
            fetch_fatal_error=_fatal("source_path_escape"),
            stopped_reason="source_path_escape"))
        with pytest.raises(SkipVerifyWithEscapeError, match="互斥|escape|复校"):
            begin_run(fd, skip_existing_verify=True)
    finally:
        os.close(fd)


def test_a_passing_recheck_must_still_be_reported_at_the_final_commit(tmp_path):
    """⭐ 自查补档（控制者，非评审）：`attested == "passed"` 而收尾**不上报**。

    放开非 clean 结局之后，`elif` 那一支只剩「clean 且取值不等」这一种情形，
    而上面两条新正向档（max_bytes / escape）都不经过它 —— 若有人把判据窄化成
    `outcome.staging_recheck is not None and ...`，**一次做过且通过的复校被
    悄悄隐去**（fatal 于是不被清除，方向虽是 fail-closed，但账本与事实不符，
    且操作者会以为「我明明复校过了怎么还锁着」）。

    判别力：把 `elif` 的判据加上 `outcome.staging_recheck is not None`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        with pytest.raises(ManifestInvalidError, match="登记|一致"):
            commit_final(fd, _warned(), ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True))
    finally:
        os.close(fd)


# ── Opus 对抗性评审 第 2 轮 ──────────────────────────────────────
# 1 medium（收尾入口没有复校闸）+ 3 low（全是**测试判别力**：生产代码本身正确，
# 但判据没有任何测试隔离地守着，将来被改坏不会红）。


def test_a_run_that_owes_a_recheck_may_not_advance_progress_at_the_final_commit(tmp_path):
    """⭐⭐ [Opus-2 medium] 复校闸只立在 **per-stock** 那个入口。

    本机端到端复现（**同一份 payload、同一次运行**）：
      `commit_stock` → 被拒 ✅ ；`commit_final` → **被接受** ❌
      cursor 1→3、files 4→8、committed_bytes +490 万。
    于是一棵**已被证明动过**的 staging，只要把进度全走收尾那个入口，就能一轮
    一轮地把冻结宇宙与 `--max-bytes` 预算烧光 —— 正是 P2-F3 存在的理由。

    ⚠️ 修法不是「也在收尾入口拒绝提交」，而是把闸从「入口」改成「**进度**」：
    这一轮没证明 staging 干净 ⇒ 收尾 payload 的进度指纹必须与**运行起点**逐项
    相同。这样既堵死烧预算，又不妨碍它把「我撞了新逃逸」这类证据记下来。
    ⭐ 原来那条 `outcome.staging_recheck == "failed"` 的判据被它**完全涵盖**
    （上报 failed ⇒ 登记 failed ⇒ 欠一次复校且未通过），故合并成一条。

    判别力：把判据退回 `outcome.staging_recheck == "failed"`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        before = read_manifest(fd)
        ledger = begin_run(fd)                   # **不登记任何复校结论**
        grown = _with_more_stocks(_warned())
        with pytest.raises(ManifestInvalidError, match="推进|进度"):
            commit_final(fd, grown, ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=False))
        assert read_manifest(fd) == before        # 一个字节都没写
    finally:
        os.close(fd)


def test_a_run_that_owes_a_recheck_may_still_commit_without_advancing(tmp_path):
    """⭐ **正向档**：没推进进度的那一轮必须能照常收尾（否则一棵欠复校的
    staging 连「我看见 fatal 了、我停了」都记不下去，而 fatal 必须被保留）。

    判别力：把闸写成「欠复校就一律拒绝收尾」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        written = commit_final(fd, _warned(), ledger=ledger,
                               outcome=clean_finish(revisited_fatal_path=False))
        assert written["fetch_fatal_error"] == _fatal()       # 保留
        assert written["stopped_reason"] == "staging_path_escape"
    finally:
        os.close(fd)


@pytest.mark.parametrize("label,advance", [
    ("只推进 cursor", lambda m: m["cursor"].__setitem__("SH", 2)),
    ("只涨 committed_bytes", lambda m: m.__setitem__(
        "committed_bytes", m["committed_bytes"] + 1000)),
])
def test_the_progress_fingerprint_covers_every_component_it_names(tmp_path, label, advance):
    """⭐ [Opus-2 low] 进度指纹的四个分量里，此前**只有 `files` 被钉住**。

    原来那条 P2-F3 的档用 `_with_more_stocks` 一次性推进了 files + pool +
    cursor + committed_bytes，**任何一个分量单独满足不等式就够了** ——
    实测把 `cursor` 或 `committed_bytes` 从 `_progress_of` 的元组里删掉，
    全量 1301 条**一条都不红**。而 `cursor` 恰恰是 spec P2-F3 点名的第一个，
    `committed_bytes` 则写在本模块自己的报错文案里。
    这正是本仓栽过的「两条判据互相掩盖 → 变异假阴性」那一族。

    判别力：从 `_progress_of` 的元组里删掉对应分量，对应那一档必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        moved = copy.deepcopy(_warned())
        advance(moved)
        with pytest.raises(ManifestInvalidError, match="推进|进度"):
            commit_final(fd, moved, ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="failed"))
    finally:
        os.close(fd)


def test_the_ledger_tells_the_caller_whether_it_owes_a_staging_recheck(tmp_path):
    """⭐ 调用方**问得到**「这一轮欠不欠一次全量复校」。

    不暴露时 S4 只能自己重新推导 `_needs_staging_recheck` —— 正是
    `test_only_one_place_decides_whether_a_staging_recheck_is_required`
    立起来要禁止的「同一件事判在两处」。

    判别力：把这个属性删掉或写死成 False，本条必红。
    """
    (tmp_path / "a").mkdir(); (tmp_path / "b").mkdir()
    d1, fd1 = _staging(tmp_path / "a")
    d2, fd2 = _staging(tmp_path / "b")
    try:
        _seed_disk(fd1, _valid_manifest())                     # 干净
        _seed_disk(fd2, _warned())                             # 欠一次复校
        assert begin_run(fd1).owes_staging_recheck is False
        assert begin_run(fd2).owes_staging_recheck is True
    finally:
        os.close(fd1); os.close(fd2)


def test_recovery_scope_rejects_a_stock_code_with_a_trailing_newline():
    """(*) [Opus-2 low] `STOCK_CODE_RE` 的 \\Z 此前**没有任何测试守着**。

    模块里那条注释说「三个正则都改成 \\Z，按判据本身穷尽」并给了实测依据
    （不加 re.MULTILINE 时 `$` 仍容忍**恰好一个尾随换行**），而三个里只有
    `_SHA256_RE` 与 `_GMT_TOKEN_RE` 被钉住 —— 实测把它退回 `$`，全量一条都不红。

    (!!) **本档第一版是假的，控制者变异实测抓出来的**：`RecoveryScope` 还有
    第四条检查 `stock_code.endswith("." + market)`，尾随换行同样过不了它 ——
    正则退回 `$` 时**邻居抢先抛**，而邻居的文案里也含 `stock_code`，
    于是 `match="stock_code"` 照样匹配、本档照样绿。
    **这正是同一轮评审刚教的那一族**（判据之间互相掩盖），我在修它时又踩了一次。
    => 断言必须用**判据专属措辞**：正则那条报「形如 600000.SH」，
    后缀那条报「后缀与 market 不一致」，两者可分辨。
    (!) manifest 里那三个调用点**没有一个隔离得开**（后缀比对 / 冻结名单锚点 /
    文件名解析对表都会抢先接住换行），故只有这条路钉得住它。

    判别力：把 \\Z 退回 `$`，本条必红（已实测）。
    """
    RecoveryScope(stock_code="600004.SH", market="SH", universe_idx=1)   # 正向
    # 恰好一个尾随换行 = `$` 与 \Z 的**唯一**分界
    for bad in ("600004.SH\n", "600004.SH\n\n", "\n600004.SH"):
        with pytest.raises(ValueError, match="形如"):
            RecoveryScope(stock_code=bad, market="SH", universe_idx=1)


# ── Opus 对抗性评审 第 3 轮 ──────────────────────────────────────
# 1 medium（socket 型账本逃过「不是普通文件」那道闸）+ 3 low（判据没人守）。

# `_progress_of` 是私有的纯函数 —— 端到端档造不出「只动一个分量」的隔离
# （R21-F3 把 files 与 pool 结构性绑死），只能直接对它下断言。
from qmt_manifest import _progress_of, _hashable, _require_no_progress_rollback


def test_read_manifest_refuses_a_socket_manifest(tmp_path, monkeypatch):
    """⭐⭐ [Opus-3 medium] 「先 open、后查 S_ISREG」对 **socket** 整个失效。

    `O_NONBLOCK` 解决了 FIFO 阻塞，但 socket 上 `open(2)` **直接失败**
    （macOS `ENOTSUP`=102，别处 `EOPNOTSUPP`/`ENXIO`）—— 于是**根本走不到**
    那句 `S_ISREG`，四个入口（`read_manifest` / `begin_run` / 两个提交）
    全部抛**裸 `OSError`**，而不是 fail-closed 的 `ManifestInvalidError` +
    恢复指引。本机复现：FIFO 与目录都拿到干净拒绝，socket 抛
    `OSError: [Errno 102] Operation not supported on socket`。
    ⚠️ 而模块注释白纸黑字写着这条枚举是「FIFO / 目录 / 设备 / **socket**」——
    **穷尽性主张必须按字面量逐条兑现**，我列了四项只兑现两项。

    ⚠️ 定级：**不是洗白洞**（没有任何东西被放行），但 `read_manifest` 文档
    声明的异常集合被突破，照文档写 `except` 的 S4/S5 接不住，操作者拿到的是
    traceback 而不是「请换新 staging + 新 seed 重拉」。

    判别力：把 `_open_regular_probe` 里那段「打不开就回头 lstat 问它是什么」
    删掉，本条必红。
    """
    import socket as _socket
    d, fd = _staging(tmp_path)
    sock = _socket.socket(_socket.AF_UNIX, _socket.SOCK_STREAM)
    # ⚠️ `AF_UNIX` 的路径上限约 104 字节，pytest 的 tmp_path 本身就超了
    # （实测 `OSError: AF_UNIX path too long`）——切进目录再用相对名绑定。
    monkeypatch.chdir(d)
    try:
        sock.bind(MANIFEST_NAME)
        for entry in (read_manifest, begin_run):
            with pytest.raises(ManifestInvalidError, match="不是普通文件"):
                entry(fd)
    finally:
        sock.close()
        os.close(fd)


def test_commit_final_does_not_let_the_caller_inject_a_lifecycle_field(tmp_path):
    """⭐ [Opus-3 low] 收尾入口剥掉生命周期三键那一步**没人守**。

    实测把 `basis = {k: v ... if k not in LIFECYCLE_KEYS}` 换成 `dict(manifest)`，
    全量 1307 条一条都不红 —— 而它是真承重的：一棵**干净**的 staging 上，
    调用方内存里塞一条伪造的 `fetch_fatal_error`，收尾就会把它**写上磁盘**
    （`basis.update(on_disk)` 只挡得住「抹掉」方向，挡不住「注入」方向）。
    方向是 fail-closed（凭空报警，不是洗白），故 low —— 但一棵健康的 staging
    会被一条假警报永久锁死。
    ⚠️ `commit_stock` 那一侧的同族档**是有的**，所以这是**测试集的不对称**，
    不是代码的不对称。

    判别力：把那句改成 `dict(manifest)`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())                 # 磁盘上干干净净
        ledger = begin_run(fd)
        forged = copy.deepcopy(_valid_manifest())
        forged["stopped_reason"] = "staging_path_escape"  # 调用方内存里伪造的
        forged["fetch_fatal_error"] = _fatal()
        written = commit_final(fd, forged, ledger=ledger, outcome=clean_finish())
        assert "fetch_fatal_error" not in written
        assert "stopped_reason" not in written
        assert "fetch_fatal_error" not in read_manifest(fd)
    finally:
        os.close(fd)


@pytest.mark.parametrize("component,mutate", [
    ("files", lambda m: m["files"].append(
        _file_rec("600004.SH", "浦发银行", "1m"))),
    ("pool_order", lambda m: m["pool_order"]["SH"].append(
        {"code": "600004.SH", "universe_idx": 1})),
    ("cursor", lambda m: m["cursor"].__setitem__("SH", 2)),
    ("committed_bytes", lambda m: m.__setitem__(
        "committed_bytes", m["committed_bytes"] + 1)),
])
def test_progress_fingerprint_reacts_to_each_component_alone(component, mutate):
    """⭐ [Opus-3 low] 进度指纹的 `files` 与 `pool_order` 两个分量**互相掩盖**。

    实测把其中**任意一个**从 `_progress_of` 的元组里删掉，全量 1307 条一条不红：
    每个推进进度的档都是「加一只股」，files 与 pool 必然**同时**变化，于是
    留下的那个分量自己就让不等式成立。而 P2-F3 的原文恰恰是
    「不得新增 `files`/`pool_order`」。
    ⚠️ 端到端档造不出隔离（R21-F3 把两者结构性绑死：每个池条目恰配两条 files），
    故直接对**纯函数**下断言 —— 这是唯一能把四个分量各自钉住的写法。

    判别力：从元组里删掉对应分量，对应那一档必红。
    """
    base = _valid_manifest()
    moved = copy.deepcopy(base)
    mutate(moved)
    assert _progress_of(moved) != _progress_of(base), (
        f"{component} 单独变化时进度指纹没有变 —— P2-F3 的「不得推进」"
        f"对这个分量形同虚设")


def test_a_forged_handles_property_access_is_refused_too(tmp_path):
    """⭐ [Opus-3 low] `commit_stock` 的 docstring 说「真正的防线在句柄的
    **属性访问**上（每次读取都查注册表）」，而唯一那条伪造句柄的档走的是
    **入口**那道检查 —— 被它称为主防线的那一道**没有任何测试守着**
    （实测关掉它，全量一条不红）。

    判别力：把 `_state()` 里的注册表查找关掉，本条必红。
    """
    forged = object.__new__(RunLedger)
    for attr in ("existed", "digest", "lifecycle", "skip_existing_verify",
                 "owes_staging_recheck"):
        with pytest.raises(ValueError, match="注册表|begin_run"):
            getattr(forged, attr)


def test_commit_stock_refuses_a_recovery_that_is_not_a_scope(tmp_path):
    """⭐ [Opus-3 low] 「恢复声明必须是 RecoveryScope」这条检查没人守。

    它是「这次回退是有意的、范围到此为止」的**唯一**声明；收一个鸭子类型
    对象等于让调用方自己定义范围。

    判别力：把那条 isinstance 检查关掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = _committed(fd, _multi_stock())
        for junk in (True, {"stock_code": "600004.SH", "market": "SH",
                            "universe_idx": 1}, "600004.SH"):
            with pytest.raises(ValueError, match="RecoveryScope"):
                commit_stock(fd, _multi_stock(), ledger=ledger, recovery=junk)
    finally:
        os.close(fd)


def test_final_outcome_refuses_escape_evidence_that_is_not_a_mapping():
    """⭐ [Opus-3 low] 「escape 证据必须是映射」这条检查没人守。

    关掉它之后 `dict(escape)` 会对一个 list 抛原始 `ValueError`/`TypeError`，
    构造期校验的报错指引整个走错。

    判别力：把那条 isinstance 检查关掉，本条必红。
    """
    for junk in (["kind", "x"], "staging_path_escape", 42, None):
        with pytest.raises(ValueError, match="映射|escape"):
            FinalOutcome(kind="escape", escape=junk)


# ── Kimi(K3) 对抗性评审 K1 ───────────────────────────────────────
# 1 medium（不可哈希的 JSON 值让写侧新守卫抛裸 TypeError）+ 2 low。


@pytest.mark.parametrize("bad", [["600004.SH"], {"a": 1}, 600004, None])
def test_a_failures_stock_code_that_is_not_a_string_is_refused(tmp_path, bad):
    """⭐⭐ [Kimi K1 medium] 守卫拿 JSON 里读来的值**当集合成员**，而
    `failures` 是扩展字段、**读侧 `validate_manifest` 完全不碰它**
    （本机实测：`stock_code` 是 list 的账本读侧照样放行），
    且这些守卫都排在 `_write_manifest` 的读侧校验**之前** ——
    于是一份 `stock_code: ["600004.SH"]` 的 payload 让守卫**自己**抛
    `TypeError: unhashable type: 'list'`，调用方拿到 traceback 而不是
    `ManifestInvalidError` 的恢复指引。
    「**守卫自己被它该抓的那种损坏弄坏了**」在本仓是第四次（S2-F9 / S2-F27 同族）。

    ⇒ 按本仓既有做法「**先验类型再比取值**」：`stock_code` 必须是字符串。

    判别力：删掉那条类型检查，list / dict 两档必红（抛 TypeError 而非本类）。
    """
    d, fd = _staging(tmp_path)
    try:
        m = _valid_manifest(failures=[{"stock_code": bad, "attempts": 1}])
        with pytest.raises(ManifestInvalidError, match="stock_code"):
            commit_stock(fd, m, ledger=begin_run(fd))
    finally:
        os.close(fd)


def test_transfer_guards_survive_an_unhashable_failures_record_on_disk(tmp_path):
    """⭐ 同族的**另一半**：坏记录**已经躺在磁盘上**（读侧从不校验 `failures`，
    所以它进得去），而这次的 payload 自己是干净的。

    此时 payload 侧的类型检查够不着它，`_attempts(previous)` 会拿它当字典键
    → 裸 `TypeError`。守卫必须**总是**能算出一个键来，而不是崩掉。

    ⚠️ 判据不是「跳过坏记录」而是「换一个稳定的键」——S2-F29 的教训是
    「对坏输入健壮」不许写成「对坏输入放行」，单调/重名那几条判据仍须成立。

    判别力：把 `_hashable` 换回直接取值，本条必红（TypeError）。
    """
    d, fd = _staging(tmp_path)
    try:
        rotten = _valid_manifest(failures=[{"stock_code": ["600004.SH"],
                                            "attempts": 1}])
        _seed_disk(fd, rotten)                      # 读侧放行 → 它进得去
        ledger = begin_run(fd)
        clean = _valid_manifest(failures=[{"stock_code": "600006.SH",
                                           "attempts": 1}])
        with pytest.raises(ManifestInvalidError):   # 而**不是** TypeError
            commit_stock(fd, clean, ledger=ledger)
    finally:
        os.close(fd)


def test_transfer_guards_survive_unhashable_file_records(tmp_path):
    """⭐ 同族第三处：`_by_id` 用 `(stock_code, period, relative_path)` 做元组键，
    元组里塞一个 list 同样不可哈希。

    判别力：把 `_by_id` 里的 `_hashable` 去掉，本条必红（TypeError）。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = _committed(fd, _valid_manifest())          # 先有一份 previous
        broken = copy.deepcopy(_valid_manifest())
        broken["files"][0]["stock_code"] = ["600000.SH"]
        with pytest.raises(ManifestInvalidError):           # 而**不是** TypeError
            commit_stock(fd, broken, ledger=ledger)
    finally:
        os.close(fd)


@pytest.mark.parametrize("field,value", [
    ("files", [{"stock_code": ["x"], "period": "1m", "relative_path": "a.csv"}]),
    ("pool_order", {"SH": [{"code": {"a": 1}, "universe_idx": 0}],
                    "SZ": [], "BJ": []}),
])
def test_the_progress_fingerprint_survives_unhashable_input(field, value):
    """⭐ 同族第四处：`_progress_of` 把这些值装进 `frozenset`。

    它在收尾提交的进度闸里被调用，**排在读侧校验之前**，所以拿到的
    完全可能是一份没被校验过的 payload。它必须**算得出**一个指纹，
    而不是抛 `TypeError` 把整次提交炸掉。

    判别力：把 `_progress_of` 里的 `_hashable` 去掉，本条必红。
    """
    m = copy.deepcopy(_valid_manifest())
    m[field] = value
    fp = _progress_of(m)                       # 不许抛
    assert fp != _progress_of(_valid_manifest())


@pytest.mark.parametrize("a,b,same", [
    (["600004.SH"], ["600004.SH"], True),          # 相等的坏值 → 同一个键
    (["600004.SH"], ["600006.SH"], False),         # 不同的坏值 → 不同的键
    ({"a": 1, "b": 2}, {"b": 2, "a": 1}, True),    # 键序不同但相等 → 同一个键
    ({"a": 1}, {"a": 2}, False),
    ([{"x": [1]}], [{"x": [1]}], True),            # 嵌套
    ([{"x": [1]}], [{"x": [2]}], False),
    ("600000.SH", "600000.SH", True),              # 正常值不受影响
    ("600000.SH", "600004.SH", False),
])
def test_hashable_preserves_equality_and_distinctness(a, b, same):
    """⭐ `_hashable` 的注释claim「**相等**的坏值映到同一个键」——
    而「**不同**的坏值必须映到**不同**的键」是同一句话的另一半，
    控制者变异实测发现**没有任何测试守它**：把它退化成「所有坏值都返回同一个
    常量」，全量 1324 条一条不红。

    那一半失守的后果是**放行方向**：磁盘上两条 `stock_code` 不同的坏记录会被
    `_attempts` 折叠成同一个键、后者覆盖前者 —— 单调判据对被覆盖的那条整个
    不生效，而 S2-F29 的教训正是「对坏输入健壮」不许写成「对坏输入放行」。

    判别力：把归一逻辑换成任何**丢信息**的写法（返回常量 / 只看类型），本条必红。
    """
    ka, kb = _hashable(a), _hashable(b)
    hash(ka); hash(kb)                              # 必须真的可哈希
    assert (ka == kb) is same


def test_hashable_returns_hashable_values_untouched():
    """⭐ 正常取值必须**原样返回**（同一个对象），否则
    `_proved_success` 那类「拿键回去比对原值」的逻辑会静默失配。

    判别力：改成无条件包一层，本条必红。
    """
    for value in ("600000.SH", 42, None, True, ("a", 1), frozenset({"x"})):
        assert _hashable(value) is value


def test_no_field_of_any_json_type_escapes_as_a_raw_exception_on_the_write_side():
    """⭐⭐ **读侧那条整族扫描的写侧对偶**（控制者自查补，非评审要求）。

    读侧那条只喂 `validate_manifest` —— **写侧守卫一个都没被它扫过**。
    Kimi K1 那条 medium（不可哈希的值让守卫抛裸 `TypeError`）正是从这个缺口
    漏出去的；而把同一套扫描对准写侧之后，**又当场挖出 7 类 34 个逃逸**，
    全在 `_pool_ids` 一处：
      · `.get(mk, [])` 的默认值只在键**缺席**时生效 ⇒ `pool_order.SH = null`
        交出来的是那个 `None`，随后 `for e in None` 抛裸 TypeError（6 值 × 3 层）；
      · 集合成员没过 `_hashable` ⇒ `code` 是 list/dict 时集合推导自己崩（16 个）。
    两个 bug 都是我**已经在旁边那个帮手里修过**的 —— 同一件事判在两处、
    只改对了一处，本片第三次。

    ⚠️ **不直接跑 `commit_stock`**：它每次都要真落盘（`F_FULLFSYNC`），
    ~3000 次组合会把整套测试拖慢一个量级。**入口确实接上了这些守卫**，
    由那四条走真 `commit_stock` / `commit_final` 的点测钉住（分工写在这里，
    免得将来有人以为本条覆盖了入口）。

    ⚠️ **防空转**：断言探测数下限 —— `_leaf_paths` 哪天被改坏、只枚举出几个
    位置时，这条会「零逃逸」通过而实际什么都没测。
    """
    allowed = (ManifestInvalidError, ManifestVersionError, PathEscapeError)
    bases = [
        _valid_manifest(),
        _valid_manifest(stopped_reason="source_path_escape",
                        fetch_fatal_error=_fatal(kind="source_path_escape")),
    ]
    for b in bases:
        _recompute_evidence(b)
    bad_values = {"list": [], "dict": {}, "null": None,
                  "int": 0, "str": "x", "bool": True}
    previous = _valid_manifest()

    probed = 0
    escapes = []
    for base in bases:
        for path in list(_leaf_paths(base)):
            if not path:
                continue
            for name, value in bad_values.items():
                victim = copy.deepcopy(base)
                _set_at(victim, path, value)
                for label, call in (
                    ("引导态", lambda v: _require_no_progress_rollback(
                        None, v, "写侧整族扫描")),
                    ("有上一份", lambda v: _require_no_progress_rollback(
                        copy.deepcopy(previous), v, "写侧整族扫描")),
                    ("进度指纹", _progress_of),
                ):
                    probed += 1
                    try:
                        call(victim)
                    except allowed:
                        pass
                    except Exception as exc:            # noqa: BLE001
                        escapes.append(
                            f"{label} / {'.'.join(map(str, path))} = {name}"
                            f" → {type(exc).__name__}: {exc}")

    assert probed >= 2500, (
        f"只探测了 {probed} 次——`_leaf_paths` 可能被改坏了，本次运行对本判据"
        "零判别力")
    assert not escapes, (
        f"{len(escapes)} 处以**原始异常**逃逸（守卫自己被它该抓的损坏弄坏了）：\n"
        + "\n".join(escapes[:12]))


# ── Opus 对抗性评审 第 4 轮 ─────────────────────────────────────
# 2 medium + 3 low。⭐ medium ① 不需要任何篡改，用本模块自己的公开 API 就走得通。


@pytest.mark.parametrize("first", [
    pytest.param({}, id="attempts 整个缺席"),
    pytest.param({"attempts": "2"}, id="attempts 是字符串"),
    pytest.param({"attempts": None}, id="attempts 是 null"),
])
def test_a_failures_entry_cannot_vanish_even_when_its_attempts_was_never_a_number(
        tmp_path, first):
    """⭐⭐ [Opus-4 medium①] **单调守卫被「上一份的值必须已经是良型 int」整条关掉**。

    R10 那次修的是**新值**（`nv is None or nv < v`），而**旧值**仍然是整条检查的
    前置条件（`if v is None: continue`）—— 于是「凭空移出必须自证成功」这一条
    也被一起跳过了。
    ⚠️⚠️ **不需要任何篡改**：本模块**自己**就写得出没有 `attempts` 的 failures 记录
    （读侧完全不碰 `failures`，写侧此前只校验 `stock_code` 的类型、没校验 `attempts`）。
    本机端到端复现：第一次提交写进一条没有 `attempts` 的记录，第二次把它整个删掉
    —— 那只股既不在 `pool_order` 里、也没有 `files` 记录（**毫无成功证据**），
    却被凭空移出 ⇒ 下一次补拉会重新挑中它，正是 codex R10/R12 定为 high 的
    「**复活一个已经耗尽重试的候选**」。

    判别力：把「凭空移出」那一段挪回 `if v is None: continue` 之后，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        rec = {"stock_code": "600004.SH", "universe_idx": 1, **first}
        # ⚠️ 加了写侧类型校验之后，本模块**自己已经写不出**这种记录了；
        #    但读侧仍不校验 `failures`，所以它可能来自旧版本或外部编辑 ——
        #    转移守卫必须照样拦住「凭空移出」。（种进磁盘而不是走 commit_stock。）
        _seed_disk(fd, _valid_manifest(failures=[rec]))
        ledger = begin_run(fd)
        with pytest.raises(ManifestInvalidError, match="移出|成功的证据"):
            commit_stock(fd, _valid_manifest(failures=[]), ledger=ledger)
    finally:
        os.close(fd)


@pytest.mark.parametrize("bad", [pytest.param("__absent__", id="整个缺席"),
                                "2", -1, True, 1.5, [2]])
def test_failures_attempts_must_be_a_non_negative_int_when_present(tmp_path, bad):
    """⭐ 同族的**另一半：让它一开始就不可能是坏型**。

    `stock_code` 上一轮已经加了类型校验，理由是「它是『哪只股失败过、还剩几次
    重试』的唯一标识」——而 `attempts` 才是**真正携带重试次数**的那个字段，
    当时漏了。⚠️ 这是「按字段穷尽而不是按判据句穷尽」的又一次。

    ⚠️ 评审同时推翻了我不做读侧校验的理由：**「键存在时校验它的类型」既不是
    新增必需字段、也不需要 bump `manifest_version`**（O2-F8 管的是前者）。
    这条落在写侧固有检查里，正是同一个道理。

    判别力：删掉这条类型检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        rec = {"stock_code": "600004.SH", "universe_idx": 1}
        if bad != "__absent__":
            rec["attempts"] = bad
        m = _valid_manifest(failures=[rec])
        with pytest.raises(ManifestInvalidError, match="attempts"):
            commit_stock(fd, m, ledger=begin_run(fd))
    finally:
        os.close(fd)


@pytest.mark.parametrize("field,seed", [
    ("committed_bytes", lambda m: m.__setitem__("committed_bytes", "9000000")),
    ("inflight_rollbacks", lambda m: m.__setitem__("inflight_rollbacks", {"1": "2"})),
])
def test_a_corrupt_previous_monotonic_value_is_refused_not_skipped(tmp_path, field, seed):
    """⭐ 同族第三处：**上一份**的单调计数是坏型时，守卫整条被跳过而不是拒绝。

    D-S5-1 起 `committed_bytes` 已进读侧必需键（磁盘读侧先拒）；
    白盒转移守卫的纵深防御仍照旧守着（与 U21/U22/U23 同体例）。
    """
    rotten = _valid_manifest()
    seed(rotten)
    if field == "committed_bytes":
        with pytest.raises(ManifestInvalidError):
            validate_manifest(rotten)
        with pytest.raises(ManifestInvalidError, match="读到的上一份"):
            _require_no_progress_rollback(rotten, _valid_manifest(), "corrupt-prev")
        return
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, rotten)                 # 读侧不校验 inflight_rollbacks 扩展字段
        with pytest.raises(ManifestInvalidError, match="读到的上一份"):
            commit_stock(fd, _valid_manifest(), ledger=begin_run(fd))
    finally:
        os.close(fd)


def test_an_escape_published_this_run_re_arms_the_recheck_gate(tmp_path):
    """⭐⭐ [Opus-4 medium②] 复校凭据只锚定**运行起点**，而 `commit_final`
    **不是每轮只能调一次**。

    本机复现：账本带旧逃逸 → 登记复校通过（针对**旧**那条路径）→ 收尾发布一条
    **新路径**的 staging 逃逸 → **同一轮**再收尾一次，fatal 被清光。
    那份凭据**早于**它要清掉的那条逃逸 —— 等于拿昨天的体检报告证明今天没病。

    判别力：把 `_advance` 里「本轮自己发布的 fatal 要重新武装」删掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind="staging_path_escape", relative_path="新路径/x.csv",
            component="新路径", errno="ELOOP"))
        with pytest.raises(ManifestInvalidError, match="登记|一致"):
            commit_final(fd, _valid_manifest(), ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="passed"))
        assert read_manifest(fd)["fetch_fatal_error"]["relative_path"] == "新路径/x.csv"
    finally:
        os.close(fd)


def test_an_escape_published_this_run_freezes_progress(tmp_path):
    """⭐⭐ [Opus-4 medium② 的另一面] 干净起步的运行发布了一条 escape 之后，
    **进度冻结闸也没被武装**：`commit_stock` 照样推进 `files` / `cursor`。

    本机复现：files 4→6、cursor SH 1→2，而盘上带着一条**未解除的**
    `staging_path_escape`。spec:1035 / P2-F3 明写这样的一轮不得推进。

    判别力：同上，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())                 # 干净起步
        ledger = begin_run(fd)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind="staging_path_escape", relative_path="a/x.csv",
            component="a", errno="ELOOP"))
        before = read_manifest(fd)
        with pytest.raises(ManifestInvalidError, match="复校|推进|进度"):
            commit_stock(fd, _with_more_stocks(_valid_manifest()), ledger=ledger)
        assert read_manifest(fd) == before
    finally:
        os.close(fd)


def test_a_permission_error_is_not_mislabelled_as_a_tampered_staging(tmp_path, monkeypatch):
    """⭐ [Opus-4 low] 一个**普通文件**打不开（权限/资源）时，绝不能被报成
    「这棵 staging 已被动过，请换新 staging + 新 seed 重拉」。

    ⚠️ **两个方向都要钉**：
    ① 探测器的兜底**必须**先问「它到底是不是普通文件」——去掉那一问，一次
       `EACCES` 就会让操作者把一棵几百只股的健康 staging 报废（评审实测该判据
       无人守）；
    ② 于是权限错误**如实**以 `OSError` 冒出来。它**不属于**
       `ManifestInvalidError` 那族 —— 恢复动作是 `chmod`，不是重拉。
       故 `read_manifest` 的 docstring 把它列进声明的异常集合，而不是硬翻译成
       一句会误导人的指引。

    ⚠️ 用 monkeypatch 而不是 `chmod 000`：CI 上可能以 root 跑，那样 chmod 拦不住
    读取，本条会在 Linux 上无声失效（本仓「零跳过」，不能靠 skip 绕过）。

    判别力：把探测器兜底里的 `S_ISREG` 判断删掉，本条必红。
    """
    import qmt_fsroot as _fs
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())                 # 盘上是**普通文件**
        real = _fs.open_under

        def deny(dir_fd, name, **kw):
            if name == MANIFEST_NAME:
                raise PermissionError(13, "Permission denied")
            return real(dir_fd, name, **kw)

        monkeypatch.setattr(_fs, "open_under", deny)
        with pytest.raises(PermissionError):
            read_manifest(fd)
        with pytest.raises(PermissionError):
            begin_run(fd)
    finally:
        os.close(fd)


def test_recovery_may_not_rebind_a_different_stocks_files(tmp_path):
    """⭐ [Opus-4 low] 恢复豁免里的「**必须是那一只**」没人守。

    实测删掉 `and key[0] == recovery.stock_code`，全量一条不红。而它真承重：
    一次合法地移除在途股 R 的提交，可以**同时**把**另一只**已提交股 X 的两条
    `files` 记录改绑到别的路径 —— 正是 codex R13 定为 high 的
    「一只已提交的股票被重新绑定到不同的文件，pilot 的 `staging_intact`
    从此校验的是被换过的基线」。
    ⚠️ 既有那条 `..._may_not_rebind_a_committed_stock_to_different_files` 改绑的是
    **恢复目标本身**，被 `scoped_removed` 保持 False 接住，**走不到这条豁免**。

    判别力：删掉那半个条件，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _multi_stock()
        ledger = _committed(fd, full)
        bad = _drop_stock(full)                      # 合法：移除在途的 600004
        bad["cursor"]["SH"] = 1                      # 合法：耦合的游标回退
        for f in bad["files"]:                       # 非法：顺手改绑**另一只**股
            if f["stock_code"] == "600000.SH":
                f["relative_path"] = f["relative_path"].replace(".csv", "_换过.csv")
        _recompute_evidence(bad)
        with pytest.raises(ManifestInvalidError, match="回滚|范围"):
            commit_stock(fd, bad, ledger=ledger, recovery=_scope())
    finally:
        os.close(fd)


@pytest.mark.parametrize("mutate", [
    pytest.param(lambda m: m["staged_export_log"].__setitem__(
        "relative_path", "别处/export_log.csv"), id="relative_path 被换"),
    pytest.param(lambda m: m["staged_export_log"].__setitem__("bytes", 1),
                 id="bytes 被调小"),
])
def test_the_staged_export_log_record_is_frozen(tmp_path, mutate):
    """⭐ [Opus-4 low] `staged_export_log` 在 `_FROZEN_KEYS` 里的那一项没人守。

    实测把它从冻结清单里删掉，全量一条不红 —— `sha256` 的漂移被冻结的
    `source_snapshot` 掩盖了，但 `relative_path` 与 `bytes` **没有**：
    把 `bytes` 调小会让 `--max-bytes` 的下限**少算**一整份 export_log。

    判别力：从 `_FROZEN_KEYS` 里删掉 `staged_export_log`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        ledger = _committed(fd, _valid_manifest())
        tampered = copy.deepcopy(_valid_manifest())
        mutate(tampered)
        _recompute_evidence(tampered)
        with pytest.raises(ManifestInvalidError, match="冻结"):
            commit_stock(fd, tampered, ledger=ledger)
    finally:
        os.close(fd)


# ── Opus 对抗性评审 第 5 轮 ─────────────────────────────────────
# 2 high + 1 medium + 2 low。⚠️⚠️ **两条 high 都是 Opus-4 那次「重新武装」
# 修复自己捅出来的**：我把判据绑在 `_needs_staging_recheck` 上，而
#   ① P2-F3 那个具名结局本身就满足它 ⇒ 发布它会把本轮自己的凭据清掉；
#   ② `source_path_escape` 不满足它 ⇒ 对源侧逃逸整个不生效。
# ⇒ 把两件事拆开：「整次致命 ⇒ 冻结 + 需要新凭据」对**任何** fatal 生效，
#   `_needs_staging_recheck` 只回答「清除它要哪一道前提」。


def test_publishing_the_named_failed_recheck_outcome_keeps_the_verdict_sticky(tmp_path):
    """⭐⭐ [Opus-5 high①] 发布 P2-F3 **明令要发布**的那个结局，把本轮自己的
    「复校失败」凭据清掉了 —— 于是「结论不许改口」那道闸凭空消失。

    本机端到端复现（**全程公开 API、没有篡改也没有说谎**）：
      `attest(False)` → `commit_final(staging_recheck="failed")`（盘上正确记下
      `staging_recheck_failed` + 保留 fatal）→ **`attest(True)` 被接受** →
      再收尾一次 → **fatal 与 stopped_reason 全被删掉**。
    一棵**已被证明复校没通过**的 staging 就这样带着干净账本出货，
    而 pilot 的 fail-closed 判据（`fetch_fatal_error` 存在，O4-F1）没了。

    ⚠️ 既有那条 `test_the_recheck_verdict_cannot_be_flipped_once_attested`
    之所以是绿的，只因为它把两次 `attest` **背靠背**放在一起、中间没有
    `commit_final` —— 有意思的那个次序它的 setup 根本到不了。

    判别力：把 `failed` 的粘性去掉（让 `_advance` 照常重置它），本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned())
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=False)
        commit_final(fd, _warned(), ledger=ledger,
                     outcome=clean_finish(revisited_fatal_path=True,
                                          staging_recheck="failed"))
        assert read_manifest(fd)["stopped_reason"] == "staging_recheck_failed"
        with pytest.raises(ValueError, match="改口|已登记"):
            attest_staging_recheck(ledger, passed=True)
        assert "fetch_fatal_error" in read_manifest(fd)
    finally:
        os.close(fd)


@pytest.mark.parametrize("kind", ["source_path_escape", "staging_path_escape"])
def test_a_fatal_published_this_run_blocks_further_stock_commits(tmp_path, kind):
    """⭐⭐ [Opus-5 high②(a)] 「整次 fetch 致命」对**两种** kind 都成立
    （spec:1025 与 spec:1035 措辞一致：不记 failure / 不加 attempts / 不推进 cursor），
    而重新武装此前绑在 `_needs_staging_recheck` 上 —— 它对源侧逃逸是 False。

    本机复现（source 侧）：发布 `source_path_escape` 之后 `commit_stock` 照样
    把 files 4→6、cursor SH 1→2、累计字节 733 万→980 万 —— 一棵**已被证明
    分量被换过**的树继续烧冻结宇宙与 `--max-bytes` 预算。

    判别力：把冻结判据换回 `_needs_staging_recheck`，source 那一档必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        ledger = begin_run(fd)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind=kind, relative_path="日K线_前复权/b.csv",
            component="日K线_前复权", errno="ENOTDIR"))
        before = read_manifest(fd)
        with pytest.raises(ManifestInvalidError, match="致命|复校"):
            commit_stock(fd, _with_more_stocks(_valid_manifest()), ledger=ledger)
        assert read_manifest(fd) == before
    finally:
        os.close(fd)


@pytest.mark.parametrize("kind,fresh_attest", [
    ("source_path_escape", False),      # 清它只要前提①
    ("staging_path_escape", True),      # 清它另需前提②，故本轮补登记一次复校
])
def test_a_fatal_published_this_run_cannot_be_cleared_in_the_same_run(
        tmp_path, kind, fresh_attest):
    """⭐⭐ [Opus-5 high②(b)] **本轮自己发布的 fatal 不许在同一轮里清掉**。

    任何清除前提（重走过那条路径 / 全量复校通过）**都必然早于**它 ——
    拿昨天的体检报告证明今天没病。本机复现（source 侧，payload 与推进后的
    磁盘状态一致，避免被回滚守卫以别的理由拒掉）：第二次收尾声称
    `revisited_fatal_path=True`，fatal 与 stopped_reason 全被清光。

    ⚠️ 这条判据**不看 kind**，所以它同时兜住了 high① 那条路。
    ⚠️ **判据取「本轮发布过就不许清」而不是「凭据要晚于它」**：spec 把撞逃逸
    定为**整次 fetch 致命**（rc≠0 就该结束），所以「发布 fatal 之后又干净收尾」
    这条流程本来就不该存在 —— 与其去追凭据的先后，不如让它不可表达。
    ⚠️⚠️ **断言必须用这条判据的专属措辞「自己发布」**（控制者变异实测）：
    第一版写 `match="同一轮|本次运行"` 时**两档都假绿** —— 它撞上了既有
    一致性检查的文案「而**本次运行**登记的是 None」。同一族第五次，
    其中第三次是我自己的断言太宽（前两次是 `match="过大"` 与裸字段名）。

    判别力：删掉「本轮发布过 fatal 就不许清」这条，两档都必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        ledger = begin_run(fd)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind=kind, relative_path="日K线_前复权/b.csv",
            component="日K线_前复权", errno="ENOTDIR"))
        cur = read_manifest(fd)
        payload = {k: v for k, v in cur.items() if k not in LIFECYCLE_KEYS}
        if fresh_attest:
            attest_staging_recheck(ledger, passed=True)     # 本轮补做的复校
            outcome = clean_finish(revisited_fatal_path=True,
                                   staging_recheck="passed")
        else:
            outcome = clean_finish(revisited_fatal_path=True)
        with pytest.raises(ManifestInvalidError, match="自己发布"):
            commit_final(fd, payload, ledger=ledger, outcome=outcome)
        assert read_manifest(fd)["fetch_fatal_error"]["kind"] == kind
    finally:
        os.close(fd)


def test_a_fatal_published_this_run_may_still_be_overwritten_by_a_stricter_one(tmp_path):
    """⭐ **正向档**：本轮发布过 fatal 之后，**换成同级或更严的那一条**必须照常允许
    （新的生命周期里仍然带着 fatal，不构成「清掉」）。

    判别力：把判据写成「本轮发布过 fatal 就一律拒绝收尾」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        ledger = begin_run(fd)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind="source_path_escape", relative_path="日K线_前复权/b.csv",
            component="日K线_前复权", errno="ENOTDIR"))
        cur = read_manifest(fd)
        payload = {k: v for k, v in cur.items() if k not in LIFECYCLE_KEYS}
        w = commit_final(fd, payload, ledger=ledger, outcome=escape_stop(
            kind="staging_path_escape", relative_path="1分钟K线_前复权/y.csv",
            component="1分钟K线_前复权", errno="ELOOP"))
        assert w["fetch_fatal_error"]["kind"] == "staging_path_escape"   # 升级成功
    finally:
        os.close(fd)


def test_a_skip_verify_run_can_never_attest_a_full_recheck(tmp_path):
    """⭐ [Opus-5 medium] `--skip-existing-verify` 的互斥**只在启动时判**。

    干净起步的运行带着该 flag 合法启动，随后**自己发布**一条 staging 逃逸 →
    此时它与「启动时就带着 escape 记录」完全等价，而模块什么都没复判：
    `attest(passed=True)` 被接受，下一次收尾把 fatal 清掉。
    而 `attest_staging_recheck` 存在的全部理由就是「调用方口头上报的东西不能
    当凭据」—— 这恰恰是它**唯一能交叉核对却没核**的那个调用方声明。

    判别力：删掉 attest 里的 skip-verify 检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        ledger = begin_run(fd, skip_existing_verify=True)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind="staging_path_escape", relative_path="a/x.csv",
            component="a", errno="ELOOP"))
        with pytest.raises(SkipVerifyWithEscapeError, match="互斥|跳过"):
            attest_staging_recheck(ledger, passed=True)
    finally:
        os.close(fd)


def test_resolve_refuses_a_reason_that_requires_a_fatal_without_one():
    """⭐ [Opus-5 low] 决策表的纵深防御**只查了配对的一个方向**。

    它 fail-close「有 fatal 却没 reason」，而 `_require_escape_pairing` 在
    `fatal is None` 时直接返回 ⇒ 反方向（reason 属于 `REASONS_REQUIRING_FATAL`
    却没有 fatal）掉进分支②被当成「上次没有 fatal」，返回 `{}`
    —— **静默丢掉一个「已证明复校没通过」的结论**。
    ⚠️ 走 `commit_final` 到不了这里（磁盘那份先过读侧），所以这纯粹是
    docstring 自称提供的那层纵深防御没做全。

    判别力：删掉新加的反方向检查，本条必红。
    """
    for reason in sorted(REASONS_REQUIRING_FATAL):
        m = _valid_manifest(stopped_reason=reason)          # 没有 fetch_fatal_error
        with pytest.raises(ManifestInvalidError, match="配对|没有 fetch_fatal_error"):
            resolve_final_lifecycle(m, clean_finish(revisited_fatal_path=True))


@pytest.mark.parametrize("field,rotten,payload", [
    ("batches", {"batches": {"n": 1}}, {"batches": []}),
    ("inflight_rollbacks", {"inflight_rollbacks": ["x"]}, {"inflight_rollbacks": {}}),
])
def test_a_wrong_typed_previous_container_is_refused_not_skipped(
        tmp_path, field, rotten, payload):
    """⭐ [Opus-5 low] 上一份的**容器类型**不对时，整条 append-only / 单调判据
    被跳过 —— 正是同一次提交里刚给 `committed_bytes` 与**内层取值**改成「拒绝」
    的那个形态（注释里自己写着「三处同族」），**容器这一层漏了**。

    本机复现：盘上 `batches` 是 dict / `inflight_rollbacks` 是 list 时，
    下一次提交把历史抹成空，无人拦。而这两个都是扩展字段、读侧写侧都不校验
    ⇒ 本模块自己就可能把坏容器写上盘。

    判别力：把新加的「容器类型不对即拒」删掉，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest(**rotten))
        with pytest.raises(ManifestInvalidError, match="读到的上一份"):
            commit_stock(fd, _valid_manifest(**payload), ledger=begin_run(fd))
    finally:
        os.close(fd)


def test_a_fatal_published_this_run_also_freezes_progress_at_the_final_commit(tmp_path):
    """⭐ 发布 fatal 之后，**收尾入口**也不许推进进度（控制者变异自查补）。

    `commit_stock` 已经被整个挡住了，但 `commit_final` **自己交回来的 payload
    仍然会落盘** —— 一次「覆盖成更严的 fatal」的收尾（新生命周期里仍有 fatal，
    所以「不许清」那条拦不住它）可以顺手把 `files` / `cursor` / 累计字节推上去，
    继续烧冻结宇宙与 `--max-bytes` 预算。

    判别力：把进度冻结条件里的 `or st.fatal_published` 去掉，本条必红
    （变异实测：去掉后全量一条不红，此档就是补上的那一条）。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _valid_manifest())
        ledger = begin_run(fd)
        commit_final(fd, _valid_manifest(), ledger=ledger, outcome=escape_stop(
            kind="source_path_escape", relative_path="日K线_前复权/b.csv",
            component="日K线_前复权", errno="ENOTDIR"))
        cur = read_manifest(fd)
        grown = _with_more_stocks(
            {k: v for k, v in cur.items() if k not in LIFECYCLE_KEYS})
        with pytest.raises(ManifestInvalidError, match="推进|进度"):
            commit_final(fd, grown, ledger=ledger, outcome=escape_stop(
                kind="staging_path_escape", relative_path="1分钟K线_前复权/y.csv",
                component="1分钟K线_前复权", errno="ELOOP"))
        assert len(read_manifest(fd)["files"]) == len(cur["files"])
    finally:
        os.close(fd)


# ── 独立评审（守卫层增量收口轮）──────────────────────────────────
# ⚠️⚠️ 这一轮挖出的 high **正是控制者 5832 条状态机探索漏掉的那一类**：
# 我的 `escape_stop` 永远用一条**不同的路径**，于是生命周期总在变、武装总会触发；
# 「本轮再次撞上磁盘上一模一样的那条逃逸」这一整类操作**根本没进枚举空间**，
# 而它恰恰是现实中最常见的一种（操作者没修好就重跑）。
# ⇒ **「穷尽探索」的说服力完全取决于操作集选得对不对，而少一类操作不会以任何
#    形式报错，只会安静地给你一个漂亮的 0。**


def _same_fatal():
    return {"kind": "staging_path_escape", "relative_path": "1分钟K线_前复权/x.csv",
            "component": "1分钟K线_前复权", "errno": "ENOTDIR"}


def _warned_with(fatal):
    return _valid_manifest(fetch_fatal_error=dict(fatal),
                           stopped_reason=fatal["kind"])


def _live_payload(fd):
    cur = read_manifest(fd)
    return {k: v for k, v in cur.items() if k not in LIFECYCLE_KEYS}


def test_republishing_the_very_same_escape_still_arms_the_run(tmp_path):
    """⭐⭐ [独立评审 high(b)] **没修好就重跑**：本轮再次撞上磁盘上那条
    **一模一样**的逃逸 —— 记录逐字节相同 ⇒ `lifecycle != st.lifecycle` 为假
    ⇒ 武装整个不触发。于是还能继续提交股票，还能在**同一轮**把 fatal 清光。

    ⚠️ 对照实验（评审做的、控制者复核过）：把 `relative_path` 换成别的，
    武装就正常触发、提交被拒 —— **说明武装与否只取决于「记录变没变」，
    而不是「这一轮撞没撞逃逸」**，这正是判据问错了问题。

    判别力：把武装判据换回 `lifecycle != st.lifecycle and 有 fatal`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned_with(_same_fatal()))
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        commit_final(fd, _live_payload(fd), ledger=ledger,
                     outcome=escape_stop(**_same_fatal()))     # 同一条逃逸
        with pytest.raises(ManifestInvalidError, match="自己发布|致命"):
            commit_stock(fd, _with_more_stocks(_live_payload(fd)), ledger=ledger)
        # ⚠️ 发布之后**补登记一次复校**：不补的话「上报 vs 登记」那条一致性检查
        #    会先开火（武装时 recheck 被重置成 None），本档就钉不到「不许清」。
        attest_staging_recheck(ledger, passed=True)
        with pytest.raises(ManifestInvalidError, match="自己发布"):
            commit_final(fd, _live_payload(fd), ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="passed"))
        assert read_manifest(fd)["fetch_fatal_error"]["kind"] == "staging_path_escape"
    finally:
        os.close(fd)


def test_an_escape_refused_as_a_downgrade_still_arms_the_run(tmp_path):
    """⭐⭐ [独立评审 high(a)] 决策表分支①**保住更严的旧 fatal**（拒绝降级）时，
    返回的生命周期与旧的相等 ⇒ 武装同样不触发。

    场景：盘上是 staging 逃逸；本轮复校通过、拉了股，然后**发现源树被换过**
    （source 逃逸）。分支①正确地拒绝降级、保住 staging 那条 —— 但这一轮
    **确实撞了逃逸**，却没有被武装，于是同轮再收尾一次就把 fatal 清光了：
    一个**发现源树被换过**的运行，最后交出一份**完全没有 fatal** 的账本。

    判别力：同上，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned_with(_same_fatal()))
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        commit_final(fd, _live_payload(fd), ledger=ledger, outcome=escape_stop(
            kind="source_path_escape", relative_path="日K线_前复权/b.csv",
            component="日K线_前复权", errno="ENOTDIR"))
        assert read_manifest(fd)["stopped_reason"] == "staging_path_escape"  # 分支①
        attest_staging_recheck(ledger, passed=True)      # 同上，让一致性检查过关
        with pytest.raises(ManifestInvalidError, match="自己发布"):
            commit_final(fd, _live_payload(fd), ledger=ledger,
                         outcome=clean_finish(revisited_fatal_path=True,
                                              staging_recheck="passed"))
        assert "fetch_fatal_error" in read_manifest(fd)
    finally:
        os.close(fd)


def test_the_ledgers_lifecycle_is_not_a_live_reference(tmp_path):
    """⭐⭐ [独立评审 high(c)] `ledger.lifecycle` 返回的是**内部那个 dict 本身**，
    调用方一行赋值就能改掉模块的内部状态。

    ⚠️ 这与 R1 那条「`lifecycle_snapshot` 只拷了顶层」是**同一个教训的第二处**：
    凡是「把安全事实交出去」的读取口，都要问「交出去的是副本还是本体」。

    判别力：把属性改回 `return self._state().lifecycle`，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned_with(_same_fatal()))
        ledger = begin_run(fd)
        got = ledger.lifecycle
        got["fetch_fatal_error"] = {"kind": "伪造"}
        got["stopped_reason"] = "伪造"
        assert ledger.lifecycle["stopped_reason"] == "staging_path_escape"
        assert ledger.lifecycle["fetch_fatal_error"]["kind"] == "staging_path_escape"
    finally:
        os.close(fd)


@pytest.mark.parametrize("bad", [
    pytest.param({"batches": {"n": 1}}, id="batches 是 dict"),
    pytest.param({"batches": None}, id="batches 是 null"),
    pytest.param({"inflight_rollbacks": ["x"]}, id="inflight 是 list"),
    pytest.param({"inflight_rollbacks": 3}, id="inflight 是 int"),
])
def test_the_write_side_cannot_mint_a_container_the_read_side_will_refuse(tmp_path, bad):
    """⭐⭐ [独立评审 medium] **我上一轮自己捅的「过紧」**：新加的容器类型检查
    只查 `previous`，而写侧固有检查**没有**这两条 ⇒ **首次提交**就能把
    `batches: {...}` 写上盘，此后每次提交（含崩溃恢复）都被拒 ——
    **那棵 staging 永久砖化，只能手改 JSON 才能救回来。**

    本机复现三种形态全部砖化。这正是本模块自己 docstring 里点名的失败形态
    （「引导态第一次提交就把…写了进去…这棵 staging 当场卡死」），而我在
    加读侧那半时没把写侧这半补上。

    判别力：删掉写侧新加的容器检查，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        with pytest.raises(ManifestInvalidError, match="batches|inflight_rollbacks"):
            commit_stock(fd, _valid_manifest(**bad), ledger=begin_run(fd))
    finally:
        os.close(fd)


def test_a_max_bytes_annotation_does_not_pretend_the_run_published_a_fatal(tmp_path):
    """⭐ [独立评审 low] 决策表分支③给**别人的** fatal 加一条 `max_bytes` 附注，
    字典变了且带 fatal ⇒ 被误判成「本轮自己发布了 fatal」：
    `fatal_published` 置位、已登记的 `passed` 被清成 `None`，
    而随后的报错文案会说「本次运行已经**自己发布**过 fetch_fatal_error」—— 那是假的。

    判别力：把武装判据换回「记录变了且带 fatal」，本条必红。
    """
    d, fd = _staging(tmp_path)
    try:
        _seed_disk(fd, _warned_with(_same_fatal()))
        ledger = begin_run(fd)
        attest_staging_recheck(ledger, passed=True)
        commit_final(fd, _live_payload(fd), ledger=ledger, outcome=max_bytes_stop())
        st = ledger._state()
        assert st.fatal_published is False, "本轮并没有发布 fatal，只是加了附注"
        assert st.recheck == "passed", "已登记的复校结论不该被附注清掉"
    finally:
        os.close(fd)


# ── R1 · committed_bytes 退还（2026-10-01 spec）─────────────────────────────
# 术语：ob = 上一份的 committed_bytes；nb = 本次的；
#       removed_bytes = 消失的记录字节之和；added = 新增记录字节之和。
#
# ⚠️ 夹具一律**复用既有的 `_multi_stock()`**，不自己手搓。
# 理由（codex 实测点出）：手搓时很容易只改一个市场的池，把别的市场的池条目
# 变成「有池条目、没 files 记录」的孤儿，而 `validate_manifest` 会拒绝那种账本。
# 直接调 `_require_no_progress_rollback` 不做形状校验，于是用例会在**非法账本**
# 上通过 —— 测了个寂寞。`_multi_stock()` 本身是合法的，且现有的两条恢复测试
# 就用它，结构一致。
import copy as _r1_copy

from qmt_manifest import RecoveryScope as _R1Scope, validate_manifest as _r1_validate

_R1_VICTIM = "600004.SH"      # 被恢复移除的那只（SH 名单里下标 1，与现有恢复测试一致）
_R1_SPARE = ("000002.SZ", "万科A")   # 冻结名单里有、但池里还没有的一只（用来测 R4）
_R1_MARKET = "SH"


def _r1_assert_valid(m, label):
    """任何**意在合法**的夹具都要过一次真校验 —— 不让非法账本偷偷通过用例。"""
    _r1_validate(_r1_copy.deepcopy(m))
    return m


def _r1_base(headroom=0):
    """起点账本 = 既有的 `_multi_stock()`，committed_bytes = 下界 + headroom。

    headroom 的用途：把累计量抬到远高于固有下界，这样「被拦住」只可能是
    转移守卫干的，不会是固有下界代为拦截（spec §3 的夹具纪律）。
    """
    m = _multi_stock()
    m["committed_bytes"] = _min_bytes(m) + headroom
    return _r1_assert_valid(m, "_r1_base")


def _r1_victim_bytes(m, code=_R1_VICTIM):
    return sum(f["bytes"] for f in m["files"] if f["stock_code"] == code)


def _r1_remove_stock(m, refund, code=_R1_VICTIM):
    """模拟崩溃恢复第③档：删该股的 files + 池条目 **且**退游标。

    ⚠️ 退游标不可省：恢复是一次**耦合转移**（删条目且 cursor ← min(cursor, idx)），
    只删不退会先被既有的耦合检查拦下，于是用例**测不到本 PR 的判据**。
    """
    m2 = _r1_copy.deepcopy(m)
    removed = _r1_victim_bytes(m2, code)
    idx = m2["source_snapshot"]["universe"][_R1_MARKET].index(code)
    m2["files"] = [f for f in m2["files"] if f["stock_code"] != code]
    m2["pool_order"][_R1_MARKET] = [e for e in m2["pool_order"][_R1_MARKET]
                                    if e["code"] != code]
    m2["cursor"][_R1_MARKET] = min(m2["cursor"][_R1_MARKET], idx)
    _recompute_evidence(m2)
    if refund:
        m2["committed_bytes"] -= removed
    return _r1_assert_valid(m2, "_r1_remove_stock"), removed


def _r1_scope(m, code=_R1_VICTIM):
    idx = m["source_snapshot"]["universe"][_R1_MARKET].index(code)
    return _R1Scope(stock_code=code, market=_R1_MARKET, universe_idx=idx)


def _r1_add_spare(m):
    """把冻结名单里那只**还没进池**的股加进来（files 两条 + 池条目）。"""
    code, name = _R1_SPARE
    m2 = _r1_copy.deepcopy(m)
    recs = [_file_rec(code, name, "1m"), _file_rec(code, name, "daily")]
    m2["files"] += recs
    m2["pool_order"]["SZ"].append(
        {"code": code,
         "universe_idx": m2["source_snapshot"]["universe"]["SZ"].index(code)})
    _recompute_evidence(m2)
    return m2, sum(r["bytes"] for r in recs)


def test_r1_u5_undeclared_rollback_still_rejected():
    """U5 · **未**声明恢复时删 files 记录（连带把累计量调小）—— R1 不变，照旧拦。

    ⚠️ **判别力订正**（控制者变异自测 2026-10-01 坐实）：原 docstring 说本用例
    钉的是「累计量不许调小」那条（守卫⑤ else 分支），但停用那条判据后本用例
    **照样全绿**——真正拦住它的是**排在更前面**的守卫②（已提交的 files 记录
    不得回滚）：本夹具用 `_r1_remove_stock` 先摘掉受害股的两条 files 记录，
    未声明 `recovery` 时守卫②没有豁免，先一步抛错，守卫⑤根本走不到。
    「累计量不许调小」那条判据由**既有的**
    `test_a_stale_snapshot_cannot_rewrite_committed_state` 参数化用例里
    `[committed_bytes 被调小]` 那一档钉着（它只改 committed_bytes、不动
    files，专门隔离出守卫⑤）。本用例仍有效：钉住「未声明恢复时，files
    记录消失会被拦」。
    """
    before = _r1_base()
    after, _removed = _r1_remove_stock(before, refund=True)
    with pytest.raises(ManifestInvalidError, match="已提交的 files 记录"):
        _require_no_progress_rollback(before, after, "U5")   # 不传 recovery


def test_r1_u6_partial_removal_still_rejected():
    """U6 · 声明恢复但只**部分**移除 —— 既有耦合检查不得被削弱。

    注：这一份**故意非法**（一只股只剩一条记录），所以不走 `_r1_assert_valid`。
    """
    before = _r1_base()
    after = _r1_copy.deepcopy(before)
    after["files"] = [f for f in after["files"]
                      if not (f["stock_code"] == _R1_VICTIM and f["period"] == "1m")]
    _recompute_evidence(after)
    with pytest.raises(ManifestInvalidError,
                       match="spec 要求那只股的两条 files 与池条目"):
        _require_no_progress_rollback(before, after, "U6",
                                      recovery=_r1_scope(before))


def test_r1_u7_removal_without_cursor_rewind_still_rejected():
    """U7 · 声明恢复、完整移除，但 **cursor 没退** —— 耦合检查不得被削弱。"""
    before = _r1_base()
    after, _removed = _r1_remove_stock(before, refund=True)
    after["cursor"][_R1_MARKET] = before["cursor"][_R1_MARKET]   # 把游标推回去
    _recompute_evidence(after)
    with pytest.raises(ManifestInvalidError, match="删条目与退游标是"):
        _require_no_progress_rollback(before, after, "U7",
                                      recovery=_r1_scope(before))


def test_r1_u12_negative_refund_is_caught_by_the_intrinsic_check():
    """U12 · 账本已损坏（ob < 被移除字节），退还会变成负数 —— 必须拦。

    ⚠️ 这是一条**表征用例**：拦住它的是**固有检查**
    （`nb ≥ sum(files) + staged_export_log`），不是退款分支。
    正因为固有检查保证了 `nb ≥ 0`，退款分支里**不需要**再查一次非负
    —— 那条判据永远执行不到，故本 PR 不实现它。
    本用例的作用就是把这个依据钉住：哪天固有检查被放宽，它会变红。
    """
    before = _r1_base()
    before["committed_bytes"] = 1                  # 远低于被移除的字节数
    after = _r1_copy.deepcopy(before)
    removed = _r1_victim_bytes(after)
    after["files"] = [f for f in after["files"] if f["stock_code"] != _R1_VICTIM]
    after["pool_order"][_R1_MARKET] = [e for e in after["pool_order"][_R1_MARKET]
                                       if e["code"] != _R1_VICTIM]
    after["cursor"][_R1_MARKET] = 1
    _recompute_evidence(after)
    after["committed_bytes"] = 1 - removed
    assert after["committed_bytes"] < 0, "夹具自检：这份账本退还后应为负"
    with pytest.raises(ManifestInvalidError, match="不小于两者之和"):
        _require_no_progress_rollback(before, after, "U12",
                                      recovery=_r1_scope(before))


def _r1_u11_base():
    """U11 专用夹具：**零字节 `staged_export_log`** + 受害股以外的 files 记录
    字节也清零，使受害股自身的字节成为这份账本 committed_bytes 的**唯一**
    来源：`ob = _min_bytes(m) = 受害股字节之和`。

    ⚠️ 必须这样构造（spec §3 U11 实测）：不清零时固有下界
    （`nb ≥ sum(files) + staged_export_log`）会在退还到 0 之前就先把 `ob`
    本身的下限抬高，导致「退还后恰好为 0」这一格永远够不着——
    退还后剩下的其它股 files 与 export_log 必须都是 0 字节，0 才可能
    同时等于 `nb` 又不小于固有下界。
    """
    m = _multi_stock()
    for f in m["files"]:
        if f["stock_code"] != _R1_VICTIM:
            f["bytes"] = 0
    m["staged_export_log"]["bytes"] = 0
    _recompute_evidence(m)
    m["committed_bytes"] = _min_bytes(m)
    return _r1_assert_valid(m, "_r1_u11_base")


def test_r1_u11_refund_to_zero_does_not_trip_the_intrinsic_floor():
    """U11 · 退款分支把累计量恰好退到 **0** —— 固有下界检查不得误伤（R2 边界）。

    `_r1_u11_base()` 让受害股自身字节成为 `committed_bytes` 的唯一来源
    （其余 files 与 `staged_export_log` 都清零），于是 `ob` 恰等于受害股
    字节之和；完整移除受害股并恰好退还后，`nb = 0`——这正是「退款分支
    与固有下界在 0 这个边界上不打架」要钉的那一格：**放行**，不抛异常。
    """
    before = _r1_u11_base()
    after, removed = _r1_remove_stock(before, refund=True)
    assert removed == before["committed_bytes"], \
        "夹具自检：受害股字节应恰好吃光全部累计量"
    assert after["committed_bytes"] == 0, "夹具自检：退还后累计量应恰为 0"
    _require_no_progress_rollback(before, after, "U11",
                                  recovery=_r1_scope(before))   # 不抛即通过


def test_r1_u13_normal_non_recovery_commit_passes():
    """U13 · 正常的非恢复提交（新增一只股、累计量涨够）—— 必须放行。"""
    before = _r1_base()
    after, added = _r1_add_spare(before)
    after["committed_bytes"] = before["committed_bytes"] + added
    _r1_assert_valid(after, "U13 after")
    _require_no_progress_rollback(before, after, "U13")      # 不抛即通过


def test_r1_u14_identical_recopy_with_zero_added_still_passes():
    """U14 · 重拷成功那一格：记录逐字相同 ⇒ added = 0，而 nb > ob —— 必须放行。

    这是 D7 的 S2-F38 悬案（「能否收紧成严格相等」答否）。本 PR 只收紧
    `scoped_removed` 那一格，**不得**误伤这一格。
    """
    before = _r1_base()
    after = _r1_copy.deepcopy(before)                 # files 一字不改
    after["committed_bytes"] = before["committed_bytes"] + 140
    _require_no_progress_rollback(before, after, "U14")      # 不抛即通过


def test_r1_u1_recovery_with_exact_refund_passes():
    """U1 · 恢复 + 恰好退还 —— 这是**今天被拒**的那一格，修好后必须放行。"""
    before = _r1_base()
    after, removed = _r1_remove_stock(before, refund=True)
    assert removed > 0, "夹具自检：被移除的那只股应当有字节数"
    assert after["committed_bytes"] == before["committed_bytes"] - removed
    _require_no_progress_rollback(before, after, "U1",
                                  recovery=_r1_scope(before))   # 不抛即通过


def test_r1_u2_recovery_without_refund_rejected():
    """U2 · 恢复但**不退还**（今天的行为）—— 修好后必须拦。"""
    before = _r1_base()
    after, _removed = _r1_remove_stock(before, refund=False)
    with pytest.raises(ManifestInvalidError, match="恰好退还"):
        _require_no_progress_rollback(before, after, "U2",
                                      recovery=_r1_scope(before))


def test_r1_u3_recovery_refunding_one_byte_too_much_rejected():
    """U3 · 多退 1 字节 —— 等式的下侧要钉住。

    ⚠️ 必须带 headroom：无余量时 `ob - removed - 1` 会低于固有下界，
    于是先被**固有检查**拦掉，这条用例就测不到 R2（codex 实测）。
    """
    before = _r1_base(headroom=10_000_000)
    after, _removed = _r1_remove_stock(before, refund=True)
    after["committed_bytes"] -= 1
    with pytest.raises(ManifestInvalidError, match="恰好退还"):
        _require_no_progress_rollback(before, after, "U3",
                                      recovery=_r1_scope(before))


def test_r1_u4_recovery_refunding_one_byte_too_little_rejected():
    """U4 · 少退 1 字节 —— 等式的上侧要钉住。"""
    before = _r1_base()
    after, _removed = _r1_remove_stock(before, refund=True)
    after["committed_bytes"] += 1
    with pytest.raises(ManifestInvalidError, match="恰好退还"):
        _require_no_progress_rollback(before, after, "U4",
                                      recovery=_r1_scope(before))


def test_r1_u18_declared_recovery_that_removed_nothing_takes_the_else_branch():
    """U18 · 声明了恢复范围但**什么都没移除** ⇒ `scoped_removed` 为假 ⇒ 照旧走 else 分支。

    钉住的是「口子挂在 `scoped_removed` 上」这条硬约束本身：
    若有人把它改挂到 `recovery is not None`，这条会变红
    （变异体会把这次合法提交当成「移除了 0 字节的恢复」而拦死）。
    """
    before = _r1_base()
    after, added = _r1_add_spare(before)
    after["committed_bytes"] = before["committed_bytes"] + added
    _r1_assert_valid(after, "U18 after")
    _require_no_progress_rollback(before, after, "U18", recovery=_r1_scope(before))


def test_r1_u15_recovery_that_also_adds_another_stock_rejected():
    """U15 · 恢复提交里**完整移除受害股的同时新增另一只** —— 必须拦（R4）。

    ⚠️ 夹具把 committed_bytes 抬高 1000 万：这样「被拦住」只可能是 R4 干的，
    不会是固有下界检查代为拦截（否则这条用例测不到它要测的判据）。
    """
    before = _r1_base(headroom=10_000_000)
    after, removed = _r1_remove_stock(before, refund=True)
    after, _added = _r1_add_spare(after)
    after["committed_bytes"] = before["committed_bytes"] - removed
    _r1_assert_valid(after, "U15 after")
    with pytest.raises(ManifestInvalidError, match="只许移除"):
        _require_no_progress_rollback(before, after, "U15",
                                      recovery=_r1_scope(before))


def test_r1_u16_recovery_adding_another_stock_rejected_even_if_paid_for():
    """U16 · 同 U15，但把新增那只的字节补上 —— **照样拦**。

    理由：恢复提交一律不许新增，否则 R2 的等式就不再可机械检验
    （无法区分「退还了多少」与「新增补了多少」）。
    """
    before = _r1_base(headroom=10_000_000)
    after, removed = _r1_remove_stock(before, refund=True)
    after, added = _r1_add_spare(after)
    after["committed_bytes"] = before["committed_bytes"] - removed + added
    _r1_assert_valid(after, "U16 after")
    with pytest.raises(ManifestInvalidError, match="只许移除"):
        _require_no_progress_rollback(before, after, "U16",
                                      recovery=_r1_scope(before))


def test_r1_u19_recovery_rejects_added_records_even_with_zero_bytes():
    """U19 · 恢复提交里新增的记录即便 `bytes` 为 0 也必须拒。

    spec §2.2 的 R4 约束的是「不得包含任何新增的**键**」，不是「新增字节数为
    0」——两者在新增记录 `bytes` 恰为 0 时**分岔**：按字节和判的旧版会把
    这份**合法**账本（先过 `_r1_assert_valid`）上新增的 2 条键判成「字节和
    为 0」从而放行。本用例把新增那只的两条记录字节都设成 0，钉住这个分岔点。
    """
    before = _r1_base(headroom=10_000_000)
    after, removed = _r1_remove_stock(before, refund=True)
    code, name = _R1_SPARE
    after = _r1_copy.deepcopy(after)
    zero_byte_recs = [dict(_file_rec(code, name, "1m"), bytes=0),
                      dict(_file_rec(code, name, "daily"), bytes=0)]
    after["files"] += zero_byte_recs
    after["pool_order"]["SZ"].append(
        {"code": code,
         "universe_idx": after["source_snapshot"]["universe"]["SZ"].index(code)})
    _recompute_evidence(after)
    after["committed_bytes"] = before["committed_bytes"] - removed  # 新增字节和为 0，无需再补
    _r1_assert_valid(after, "U19 after")
    with pytest.raises(ManifestInvalidError, match="只许移除"):
        _require_no_progress_rollback(before, after, "U19",
                                      recovery=_r1_scope(before))


# ═════════════════════════════════════════════════════════════
# Task 4：端到端回归 —— R1 缺陷本身的钉子
# ═════════════════════════════════════════════════════════════

def _r1_readd(m_removed, base_full, committed, code=_R1_VICTIM):
    """重拉：把受害股的两条记录加回 files，池条目**追加到末尾**，游标推回去。

    ⚠️ **不能把池条目插回原位**（实测）：`pool_order` 只许**按序追加**，
    恢复删掉中间那只之后，重拉若还原成原来的顺序，守卫会报
    「改写了已提交池条目的**顺序**」。这是系统的既有性质，不是本 PR 引入的 ——
    重拉后该股在池序里排到末尾。本辅助函数照这个真实行为构造。
    """
    m3 = _r1_copy.deepcopy(m_removed)
    m3["files"] = m3["files"] + [f for f in base_full["files"]
                                 if f["stock_code"] == code]
    m3["pool_order"][_R1_MARKET] = m3["pool_order"][_R1_MARKET] + [
        {"code": code,
         "universe_idx": base_full["source_snapshot"]["universe"][_R1_MARKET].index(code)}]
    m3["cursor"] = _r1_copy.deepcopy(base_full["cursor"])
    _recompute_evidence(m3)
    m3["committed_bytes"] = committed
    return m3


def _r1_min_acceptable_on_readd(m_removed, base_full, lo, hi):
    """扫描 [lo, hi]，返回重拉时最小可接受的 committed_bytes（没有则 None）。"""
    for cand in range(lo, hi + 1):
        try:
            _require_no_progress_rollback(
                m_removed, _r1_readd(m_removed, base_full, cand), "扫描")
            return cand
        except ManifestInvalidError:
            continue
    return None


def test_r1_u8_readd_after_refund_accepts_the_original_total():
    """U8 · 恢复（已退还）后重拉，nb = ob —— 必须放行。

    ⚠️ **必须带 headroom**（U9 坑过一次，控制者变异自测 2026-10-01）：无余量时
    `committed_bytes` 停在固有下界上，payload 自身的固有检查
    （`_require_intrinsic_payload_ok`）会先于转移守卫判定，U8/U9 就测不到
    它们点名的那条「至少涨够新增」判据了。
    """
    before = _r1_base(headroom=10_000_000)
    ob = before["committed_bytes"]
    removed_m, _removed = _r1_remove_stock(before, refund=True)
    _require_no_progress_rollback(
        removed_m, _r1_readd(removed_m, before, ob), "U8")      # 不抛即通过


def test_r1_u9_readd_one_byte_below_the_original_total_rejected():
    """U9 · 重拉时 nb = ob - 1 —— 仍受「至少涨够新增」约束，必须拦。

    ⚠️ **必须带 headroom**：无余量时 `ob - 1` 低于 payload 自身的固有下界
    （`_require_intrinsic_payload_ok` 要求 `nb ≥ sum(files) + staged_export_log`），
    会被那条**固有**检查抢先拦住，而不是这条用例点名的转移守卫「至少涨够
    新增」判据——变异测试实测坐实：停用转移守卫那条判据后，本用例原先
    （无 headroom 时）照样抛错，钉的其实是另一条判据，判别力为零
    （控制者变异自测 2026-10-01 坐实，非 codex 通道）。加 headroom 让
    `ob - 1` 停在固有下界之上，才轮得到转移守卫接手。
    """
    before = _r1_base(headroom=10_000_000)
    ob = before["committed_bytes"]
    removed_m, _removed = _r1_remove_stock(before, refund=True)
    with pytest.raises(ManifestInvalidError, match="累计量必须至少涨够"):
        _require_no_progress_rollback(
            removed_m, _r1_readd(removed_m, before, ob - 1), "U9")


def test_r1_u10_repeated_crash_and_readd_does_not_inflate_the_budget():
    """U10 · **R1 缺陷的直接回归钉**：连续两轮「崩 → 重拉」，预算不得被放大。

    修复前：最小可接受值 ob → ob+S → ob+2S（S = 受害股两条记录之和）。
    修复后：两轮都恒等于 ob。
    """
    before = _r1_base()
    ob = before["committed_bytes"]
    per_stock = _r1_victim_bytes(before)
    cur = before
    seen = []
    for _ in range(2):
        removed_m, _removed = _r1_remove_stock(cur, refund=True)
        _require_no_progress_rollback(cur, removed_m, "U10 恢复",
                                      recovery=_r1_scope(cur))
        lo = removed_m["committed_bytes"]
        got = _r1_min_acceptable_on_readd(removed_m, before,
                                          lo, lo + per_stock + 3)
        assert got is not None, "重拉找不到任何可接受的 committed_bytes"
        seen.append(got)
        cur = _r1_readd(removed_m, before, got)
    assert seen == [ob, ob], (
        f"预算被放大了：两轮最小可接受值 {seen}，应当都等于 {ob}。"
        f"若出现 {[ob, ob + per_stock]} 这种递增，说明退还没生效。"
    )


def test_r1_u17_end_to_end_recovery_and_readd_through_the_public_path(tmp_path):
    """U17 · **走公开路径**的一整轮「崩 → 重拉」：commit_stock + read_manifest。

    前面几条都是直接对转移守卫下断言（那是唯一能隔离单条判据的办法）。
    本条补上端到端：证明退还在**真实提交路径**上也成立，且确实落了盘。
    """
    d, fd = _staging(tmp_path)
    try:
        full = _r1_base()
        ledger = _committed(fd, full)
        ob = full["committed_bytes"]
        rolled, removed = _r1_remove_stock(full, refund=True)
        commit_stock(fd, rolled, ledger=ledger, recovery=_r1_scope(full))
        assert read_manifest(fd)["committed_bytes"] == ob - removed, \
            "退还必须真的落盘"
        back = _r1_readd(rolled, full, ob)
        commit_stock(fd, back, ledger=ledger)
        on = read_manifest(fd)
        assert on["committed_bytes"] == ob, "重拉后累计量应回到 ob，不得被放大"
        # 成员必须一致；**顺序会变**——重拉后受害股排到池序末尾（见 _r1_readd 的说明）。
        assert {f["stock_code"] for f in on["files"]} == \
            {f["stock_code"] for f in full["files"]}
        assert [e["code"] for e in on["pool_order"][_R1_MARKET]][-1] == _R1_VICTIM, \
            "重拉后受害股应排在池序末尾（pool_order 只许追加）"
    finally:
        os.close(fd)


def test_r1_u20_non_recovery_commit_shrinking_committed_bytes_by_one_byte_rejected():
    """U20 · **非恢复**提交里 committed_bytes 只比上一份**少 1 字节**（`files`
    一字不改）—— 单调守卫⑤（else 分支 `nb < ob`）必须拦。

    钉住的是哪一格：既有的
    `test_a_stale_snapshot_cannot_rewrite_committed_state
    [committed_bytes 被调小]` 用例用 `_rich()` 夹具把 committed_bytes 一口气
    调小了 1662178 字节，挡得住「调小一大截」；但把判据本身放宽 1 字节
    （`if nb is None or nb < ob:` 改成 `if nb is None or nb < ob - 1:`）后，
    那条既有用例照样全绿，`test_qmt_manifest.py` 全套一条都不红（变异实测
    坐实）——「恰好小 1 字节」这个边界此前没有任何用例钉着。本用例把调小的
    量钉死在 1，专门堵这个 off-by-one 缺口。

    ⚠️ 必须带 headroom：不带余量时 `ob - 1` 会低于固有下界
    （`_require_intrinsic_payload_ok` 的 `nb ≥ sum(files) + staged_export_log`），
    会被那条**固有检查**先一步拦下，这条用例就测不到单调守卫⑤——本片
    U3/U9/U11/U12 都栽过同一个坑。

    ⚠️ 只改 `committed_bytes`，绝不碰 `files`：一动 `files` 就会先撞上
    守卫②（已提交的 files 记录不得回滚/改写，U5 即是如此被拦），守卫⑤
    根本走不到。

    ⚠️ 不传 `recovery`：传了且构成 `scoped_removed` 就会转去走退款分支
    （「恰好退还」那条等式判据），测不到本条 else 分支。
    """
    before = _r1_base(headroom=10_000_000)
    after = _r1_copy.deepcopy(before)
    after["committed_bytes"] = before["committed_bytes"] - 1
    with pytest.raises(ManifestInvalidError, match="它是累计量"):
        _require_no_progress_rollback(before, after, "U20")   # 不传 recovery


# ── codex 对抗性评审 第 1 轮（判决 needs-attention；修复 2026-10-04）───────
# 唯一一条 finding：R2/R4 整段被嵌在 `if ob is not None:` 里，而**读侧允许旧账本
# 没有 `committed_bytes` 这个字段**（spec §8 的 R-B2 明文保留这条兼容性：把它变成
# 读侧必需键须 bump `manifest_version`、会让既有 staging 全部作废，故交接 S5）。
# ⇒ `ob is None` 时 R2 与 R4 **双双不执行**，R4 这条 binding 契约被整条绕开。
#
# 实测（两份账本都先过真正的 `validate_manifest`，证明是合法账本不是畸形输入）：
#   对照组：旧账本**带** committed_bytes → ✅拦住（R4 报「只许移除」并列出新增的键）
#   实验组：旧账本**缺** committed_bytes → ⛔放行，夹带 2 条新记录（2469134 字节）
#
# 修法（塌层 + 去开关，不在旁边再补一条检查）：R4 上移为无条件执行，
# R2 仍需基准、缺基准就 fail closed。下面三条分别钉住：
#   U21 = 绕法本身（R4 被跳过）；U23 = 缺基准那条新判据；U22 = 邻居没被误伤。

def _r1_drop_committed_bytes(m, label):
    """先验证基准合法、再复制并摘掉 `committed_bytes` —— 供 R1 白盒守卫单测 U21/U22/U23 使用。

    D-S5-1 起 `committed_bytes` 已进 `REQUIRED_KEYS`（读侧拒缺该键）；此处保留
    `_require_no_progress_rollback` 内部对 `ob is None` 的纵深防御白盒验证。
    """
    _r1_assert_valid(m, f"{label} (base)")
    m2 = _r1_copy.deepcopy(m)
    del m2["committed_bytes"]
    _recompute_evidence(m2)
    return m2


def test_r1_u21_recovery_on_a_ledger_without_committed_bytes_cannot_smuggle_new_files():
    """U21 · **旧账本缺 `committed_bytes` 时，R4 仍必须拦住夹带新增** —— 绕法本身。

    这是 codex 对抗性评审第 1 轮（判决 `needs-attention`）唯一一条 finding，
    控制者本机实测复现、实施者动手之前又独立复现了一次（两次数字一致）：
    场景与 U15 逐字相同（完整移除受害股 + 同时新增另一只股的两条记录、且不为
    新增字节付账），唯一的差别是**上一份账本没有 `committed_bytes` 这个字段**。

    绕的是哪条判据：**R4**（`new_files` 不得包含任何 `prev_files` 里没有的键）。
    它此前与 R2 一起嵌在 `if ob is not None:` 里，于是 `ob is None` 时整段被跳过，
    夹带进来的 2469134 字节**完全不计账** —— 正是本 PR 要堵的那类记账旁路，
    只是换了个入口。R4 压根不需要 `ob`（它只看键的差集），这个开关与它无关。

    ⚠️ **本条的 `match=` 串依赖判据次序**：守卫里 R4 排在「缺基准就拒」**前面**
    （R4 更具体、文案能列出夹带了哪些键）。谁要是把这两段调换顺序，本条会变红
    —— 红的原因是**次序被换了**，不是 R4 失效：本条收到的会是「缺基准」那条的
    文案，命不中「只许移除」。这不是推断，是把「缺基准就拒」提到顶层那次变异
    实测到的副作用（记在 `docs/acceptance/2026-10-02-...-mutation-log.md` 的 M11）。

    为什么旧账本能缺这个字段：`committed_bytes` **不是读侧必需键**，
    spec §8 的 **R-B2** 明文保留这条兼容性（进必需键要 bump `manifest_version`、
    会让既有 staging 全部作废，本 PR 不做，交接 S5）。所以这不是畸形输入 ——
    `before` 先过了真正的 `validate_manifest`。

    ⚠️ 夹具沿用 U15 的 1000 万余量：这样「被拦住」只可能是 R4 干的，
    不会是固有下界检查代为拦截。

    ⚠️ `after` **必须**带合法的 `committed_bytes`：固有检查
    （`_require_intrinsic_payload_ok`）对 payload 是强制的，payload 也缺的话
    会先被它拦掉、根本走不到转移守卫 —— 控制者第一次写探针就栽在这一下，
    错以为缺陷不存在。R-B2 的兼容性只在**读侧**（上一份）。

    判别力（放宽方向变异）：把「缺基准就拒」改回原来的嵌套
    （恢复 `if ob is not None:` 的包裹），本条必红。
    """
    full = _r1_base(headroom=10_000_000)
    before = _r1_drop_committed_bytes(full, "U21 before")
    after, removed = _r1_remove_stock(full, refund=True)
    after, added = _r1_add_spare(after)
    # 不为夹带的那两条付账 —— 这正是「完全不计账」的那一格。
    after["committed_bytes"] = full["committed_bytes"] - removed
    assert added > 0, "夹具自检：夹带的那只股应当有字节数"
    _r1_assert_valid(after, "U21 after")
    with pytest.raises(ManifestInvalidError, match="只许移除"):
        _require_no_progress_rollback(before, after, "U21",
                                      recovery=_r1_scope(before))


def test_r1_u23_recovery_on_a_ledger_without_committed_bytes_is_refused():
    """U23 · 旧账本缺 `committed_bytes` 时，**恢复提交一律拒** —— R2 没基准可核对。

    同一条 finding 的另一半：缺基准时连 R2 的「恰好退还」也**无从核对**
    （`removed_bytes` 算得出来，但 `ob - removed_bytes` 里的 `ob` 不存在），
    于是恢复提交可以把累计量写成任意只要过得了固有下界的数字。
    故修法里 R2 之前加了一条 **fail closed**：`scoped_removed` 且 `ob is None`
    ⇒ 拒绝。体例对齐**守卫函数里**上面「`committed_bytes` 坏型时直接拒」那条
    —— 坏型与缺席，对恢复提交是同一种处境。

    本条与 U21 的分工：U21 夹带新增，先撞排在前面的 R4、走不到这里；本条**不夹带**，
    所以这三条新用例里只有它走得到这条新判据。
    （夹具顺手让它「退得恰好对」，但那**不是**走到这里的条件 —— 新判据排在 R2
    之前，退多退少都一样先被它拦下。）

    判别力（两个方向都实测过）：
    - 把这条新判据整段删掉 ⇒ 本条必红，而且红的形态是 `None - int` 抛**裸
      `TypeError`**（不是 `ManifestInvalidError`）—— 这正是它非写不可的理由：
      没有它，一个合法旧账本上的恢复提交会把守卫自己弄崩。
    - 把它从「只拦恢复提交」改成「一律拦」⇒ U22 必红。
    """
    full = _r1_base(headroom=10_000_000)
    before = _r1_drop_committed_bytes(full, "U23 before")
    after, removed = _r1_remove_stock(full, refund=True)   # 退得恰好对，且不夹带
    assert removed > 0, "夹具自检：被移除的那只股应当有字节数"
    with pytest.raises(ManifestInvalidError, match="拒绝在它之上做恢复提交"):
        _require_no_progress_rollback(before, after, "U23",
                                      recovery=_r1_scope(before))


def test_r1_u22_a_ledger_without_committed_bytes_still_passes_a_normal_commit():
    """U22 · 旧账本缺 `committed_bytes` 时，**正常（非恢复）提交照旧放行**。

    这是「没误伤邻居」那一格：本次收紧的只有**恢复提交**这一条路径，
    spec §8 的 **R-B2** 这条兼容性是 binding 的 —— 没有把 `committed_bytes`
    变成读侧必需键、没有 bump `manifest_version`、既有 staging 不作废。
    本仓有过「收紧一条判据时把邻居的合法路径一起拦死」的教训，故单独钉一格。

    场景与 U13 逐字相同（正常提交、新增一只股、累计量涨够），
    唯一差别是上一份账本没有 `committed_bytes`。

    ⚠️ 既有测试里**没有**任何一条钉住这一格 —— 实施者按判据穷尽 `grep` 过：
    全后端测试里让 manifest 缺这个字段的地方只有 3 处（本文件 4745 / 5120 行，
    加上面那个新夹具），**前两处摘的都是 payload**；而 `_valid_manifest()` 默认
    带这个字段，所以任何从它派生的 `previous` 都带着它。
    离得最近的 `test_omitting_a_persisted_extension_field_carries_it_forward
    [committed_bytes]` **方向正好相反**：它摘 payload 里的字段，断言「落盘后仍
    等于旧值」（carry-forward，「省略不等于擦除」）。整族坏值扫描那条也只变异
    payload，`previous` 恒为 `_valid_manifest()`。两者都不是「**上一份**缺它」。

    判别力（收紧方向变异）：把「缺基准就拒」从「只拦恢复提交」改成「一律拦」
    （把那段判据移出 `if scoped_removed:`），本条必红。
    """
    full = _r1_base(headroom=10_000_000)
    before = _r1_drop_committed_bytes(full, "U22 before")
    after, added = _r1_add_spare(full)
    after["committed_bytes"] = full["committed_bytes"] + added
    _r1_assert_valid(after, "U22 after")
    _require_no_progress_rollback(before, after, "U22")   # 不传 recovery；不抛即通过


# ═════════════════════════════════════════════════════════════
# S5 Task 2 (D-S5-1)：v2 bump / committed_bytes / token 对称 / SMB 凭据零回显
# ═════════════════════════════════════════════════════════════


def test_manifest_version_is_2_and_required_keys_exact_11():
    assert MANIFEST_VERSION == 2
    assert REQUIRED_KEYS == (
        "manifest_version", "seed", "source_snapshot", "source_mount",
        "pool_order", "cursor", "files", "staged_export_log",
        "source_verification", "source_verification_evidence",
        "committed_bytes",
    )
    assert len(REQUIRED_KEYS) == 11
    assert "universe" not in REQUIRED_KEYS


def test_v1_and_missing_version_rejected_before_shape_checks():
    for payload, expected_found in (
        ({"manifest_version": 1}, 1),
        ({"manifest_version": 1, "files": "bad", "committed_bytes": "bad"}, 1),
        ({}, 0),
        ({"files": "bad"}, 0),
    ):
        with pytest.raises(ManifestVersionError) as ei:
            validate_manifest(payload)
        assert ei.value.kind == "older"
        assert ei.value.found == expected_found
        assert ei.value.expected == 2

    with pytest.raises(ManifestVersionError) as ei_newer:
        validate_manifest({"manifest_version": 3})
    assert ei_newer.value.kind == "newer"
    assert ei_newer.value.found == 3
    assert ei_newer.value.expected == 2


def test_validate_committed_bytes_malformed_shapes_raise_manifest_invalid_across_read_and_commit(
    tmp_path,
):
    from qmt_manifest import _validate_committed_bytes

    for non_dict in (None, [], "x", 123):
        with pytest.raises(ManifestInvalidError):
            _validate_committed_bytes(non_dict)

    base = _valid_manifest()
    min_b = _min_bytes(base)
    assert validate_manifest(_valid_manifest(committed_bytes=min_b)) is not None

    def _drop_cb(m):
        m.pop("committed_bytes", None)

    def _drop_file_bytes(m):
        m["files"][0].pop("bytes", None)

    def _drop_sel_bytes(m):
        m["staged_export_log"].pop("bytes", None)

    mutators = [
        _drop_cb,
        lambda m: m.__setitem__("committed_bytes", True),
        lambda m: m.__setitem__("committed_bytes", False),
        lambda m: m.__setitem__("committed_bytes", str(min_b)),
        lambda m: m.__setitem__("committed_bytes", -1),
        lambda m: m.__setitem__("committed_bytes", min_b - 1),
        lambda m: m.__setitem__("files", "not-a-list"),
        lambda m: m.__setitem__("files", None),
        lambda m: m.__setitem__("files", ["not-a-dict"]),
        _drop_file_bytes,
        lambda m: m["files"][0].__setitem__("bytes", True),
        lambda m: m["files"][0].__setitem__("bytes", "10"),
        lambda m: m["files"][0].__setitem__("bytes", -1),
        lambda m: m.__setitem__("staged_export_log", "not-a-dict"),
        lambda m: m.__setitem__("staged_export_log", None),
        _drop_sel_bytes,
        lambda m: m["staged_export_log"].__setitem__("bytes", True),
        lambda m: m["staged_export_log"].__setitem__("bytes", "10"),
        lambda m: m["staged_export_log"].__setitem__("bytes", -1),
    ]

    for idx, mutate in enumerate(mutators):
        bad = copy.deepcopy(base)
        mutate(bad)

        with pytest.raises(ManifestInvalidError):
            _validate_committed_bytes(bad)
        with pytest.raises(ManifestInvalidError):
            validate_manifest(bad)

        sub = tmp_path / f"case_{idx}"
        sub.mkdir()
        _d, fd = _staging(sub)
        try:
            ledger = begin_run(fd)
            with pytest.raises(ManifestInvalidError):
                commit_stock(fd, bad, ledger=ledger)
            with pytest.raises(ManifestInvalidError):
                commit_final(fd, bad, ledger=ledger, outcome=clean_finish())
        finally:
            os.close(fd)


def test_gmt_token_symmetric_presence_and_equality_across_all_levels(tmp_path):
    other_gmt = "@GMT-2026.08.25-04.00.00"
    base = _valid_manifest()
    n, agg = len(base["files"]) + 1, _agg_of(base)

    def _make(level, sm_has, sm_val, ss_has, ss_val, mc_val=_GMT):
        m = _valid_manifest()
        if sm_has:
            m["source_mount"]["gmt_token"] = sm_val
        if ss_has:
            m["source_snapshot"]["gmt_token"] = ss_val
        if level == "partial":
            m["source_verification"] = "partial"
            m["source_verification_evidence"] = {"level": "partial", "passes": []}
            m.pop("operator_attestation", None)
        elif level == "full":
            pass
        elif level == "snapshot":
            m["source_verification"] = "snapshot"
            m.pop("operator_attestation", None)
            m["source_verification_evidence"] = _evidence(
                "snapshot", n_pass=1, files_verified=n, agg=agg,
                mount={"gmt_token": mc_val, "verified_against_mount": True},
            )
        return m

    # Positives: partial/full accept both absent OR symmetric valid token; snapshot accepts all 3 matching.
    for level in ("partial", "full"):
        assert validate_manifest(_make(level, False, None, False, None))
        assert validate_manifest(_make(level, True, _GMT, True, _GMT))
    assert validate_manifest(_make("snapshot", True, _GMT, True, _GMT, _GMT))

    # Asymmetric / None / malformed / mismatched tokens must fail at every level.
    bad_pairs = [
        (True, _GMT, False, None),
        (False, None, True, _GMT),
        (True, None, False, None),
        (False, None, True, None),
        (True, None, True, None),
        (True, "@GMT-bad", True, "@GMT-bad"),
        (True, 123, True, 123),
        (True, _GMT, True, other_gmt),
    ]
    for level in ("partial", "full", "snapshot"):
        for sm_has, sm_val, ss_has, ss_val in bad_pairs:
            bad = _make(level, sm_has, sm_val, ss_has, ss_val)
            with pytest.raises(ManifestInvalidError):
                validate_manifest(bad)
            if level in ("partial", "full"):
                sub = tmp_path / f"{level}_{sm_has}_{ss_has}_{sm_val}_{ss_val}"
                sub.mkdir(exist_ok=True)
                _d, fd = _staging(sub)
                try:
                    ledger = begin_run(fd)
                    with pytest.raises(ManifestInvalidError):
                        commit_stock(fd, bad, ledger=ledger)
                    with pytest.raises(ManifestInvalidError):
                        commit_final(fd, bad, ledger=ledger, outcome=clean_finish())
                finally:
                    os.close(fd)

    # Snapshot mount_check.gmt_token missing / None / mismatched must fail.
    for bad_mc in (
        {"verified_against_mount": True},
        {"gmt_token": None, "verified_against_mount": True},
        {"gmt_token": other_gmt, "verified_against_mount": True},
    ):
        bad_snap = _make("snapshot", True, _GMT, True, _GMT)
        bad_snap["source_verification_evidence"]["mount_check"] = bad_mc
        with pytest.raises(ManifestInvalidError):
            validate_manifest(bad_snap)


def _assert_no_credential_leak(exc: BaseException, forbidden: tuple[str, ...]) -> None:
    seen: set[int] = set()
    stack: list[BaseException | None] = [exc]
    while stack:
        cur = stack.pop()
        if cur is None or id(cur) in seen:
            continue
        seen.add(id(cur))
        pieces = [
            str(cur),
            repr(cur.args),
            str(getattr(cur, "detail", "")),
            *map(str, getattr(cur, "__notes__", ()) or ()),
        ]
        blob = "\n".join(pieces)
        for token in forbidden:
            assert token not in blob, f"Credential token {token!r} leaked in {blob!r}"
        stack.append(cur.__cause__)
        stack.append(cur.__context__)


def test_check_smb_device_and_validators_never_echo_credentials(tmp_path):
    from qmt_manifest import (
        _write_manifest,
        check_smb_device,
        redact_device_for_diagnostic,
        validate_and_canonicalize_smb_device,
    )

    valid_cases = [
        ("//agate@host/share/", "//host/share", "//<redacted>@host/share"),
        ("//DOM;agate@HOST/Share/Sub/", "//host/Share/Sub", "//<redacted>@host/Share/Sub"),
        ("//别人/share", "//别人/share", "//<redacted>@别人/share"),
        ("//192.168.5.151/QMT_Export", "//192.168.5.151/QMT_Export", "//<redacted>@192.168.5.151/QMT_Export"),
        ("//HOST/My Share/", "//host/My Share", "//<redacted>@host/My Share"),
    ]
    for raw, expected_canon, expected_redacted in valid_cases:
        canon, reason = check_smb_device(raw)
        assert canon == expected_canon and reason is None
        assert validate_and_canonicalize_smb_device(raw) == expected_canon
        assert redact_device_for_diagnostic(raw) == expected_redacted
        m = _valid_manifest()
        m["source_mount"]["device"] = raw
        assert validate_manifest(m)["source_mount"]["device"] == raw

    bad_credentialed = [
        "//u:secret@h/s",
        "//DOM;u:secret@h/s",
        "smb://u:secret@h/s",
        "\\\\u:secret@h\\s",
        "//u:secret@h/s?a=1",
        "//u:secret@h/s#frag",
        "//u:secret@h\n/s",
        "//u:secret@h:445/s",
        "//a@secret@h/s",
        "//u secret@h/s",
        "//h/secret/../s",
        "//h/secret/./s",
        "//h/secret//s",
        ["//u:secret@h/s"],
    ]
    bad_other = [
        "//h/s/../x",
        "//h/./s",
        "//h//s",
        "//h/",
        "//h",
        "///s",
        "//u@h:445/s",
        "//;u@h/s",
        "//DOM;@h/s",
        "//a;b;c@h/s",
        "",
        None,
        123,
    ]
    forbidden = ("secret", "//u:secret@h/s", "//DOM;u:secret@h/s", "smb://u:secret@h/s", "\\\\u:secret@h\\s")

    for bad in bad_credentialed + bad_other:
        canon, reason = check_smb_device(bad)
        assert canon is None and isinstance(reason, str) and reason != ""
        assert redact_device_for_diagnostic(bad) == "<redacted-invalid-device>"
        for token in forbidden:
            assert token not in reason
        if isinstance(bad, str) and bad in bad_credentialed:
            assert bad not in reason

        with pytest.raises(ManifestInvalidError) as ei_canon:
            validate_and_canonicalize_smb_device(bad)
        assert ei_canon.value.__cause__ is None
        assert ei_canon.value.__context__ is None
        _assert_no_credential_leak(ei_canon.value, forbidden)

        m = _valid_manifest()
        m["source_mount"]["device"] = bad
        with pytest.raises(ManifestInvalidError) as ei_val:
            validate_manifest(m)
        assert ei_val.value.__cause__ is None
        assert ei_val.value.__context__ is None
        _assert_no_credential_leak(ei_val.value, forbidden)

    for idx, bad in enumerate(bad_credentialed[:5]):
        sub = tmp_path / f"cred_{idx}"
        sub.mkdir()
        _d, fd = _staging(sub)
        try:
            m = _valid_manifest()
            m["source_mount"]["device"] = bad
            ledger = begin_run(fd)
            with pytest.raises(ManifestInvalidError) as ei_stock:
                commit_stock(fd, m, ledger=ledger)
            _assert_no_credential_leak(ei_stock.value, forbidden)

            with pytest.raises(ManifestInvalidError) as ei_final:
                commit_final(fd, m, ledger=ledger, outcome=clean_finish())
            _assert_no_credential_leak(ei_final.value, forbidden)

            with pytest.raises(ManifestInvalidError) as ei_write:
                _write_manifest(fd, m)
            _assert_no_credential_leak(ei_write.value, forbidden)
        finally:
            os.close(fd)


def test_downgrade_from_full_strips_stale_operator_attestation(tmp_path):
    """Finding 6: commit_stock & non-full commit_final must strip stale operator_attestation."""
    from qmt_manifest import commit_final, commit_stock

    def _make_full_manifest():
        return _valid_manifest()

    # 1. commit_stock starting from a full manifest strips operator_attestation
    sub_stock = tmp_path / "downgrade_stock"
    sub_stock.mkdir()
    _d1, fd1 = _staging(sub_stock, _make_full_manifest())
    try:
        led1 = begin_run(fd1)
        next_m = copy.deepcopy(read_manifest(fd1))
        next_m["cursor"]["SH"] = 2
        next_m["pool_order"]["SH"].append({"code": "600004.SH", "universe_idx": 1})
        rec1 = _file_rec("600004.SH", "白云机场", "1m")
        rec2 = _file_rec("600004.SH", "白云机场", "daily")
        next_m["files"].extend([rec1, rec2])
        next_m["committed_bytes"] += rec1["bytes"] + rec2["bytes"]
        # Remove from caller payload to also exercise _carry_forward_persisted_keys
        next_m.pop("operator_attestation", None)
        committed_stock = commit_stock(fd1, next_m, ledger=led1)
        assert committed_stock["source_verification"] == "partial"
        assert "operator_attestation" not in committed_stock
        assert "operator_attestation" not in read_manifest(fd1)
    finally:
        os.close(fd1)

    # 2. commit_final downgraded to partial (both explicit partial & skip_existing_verify=True)
    for idx, (skip_flag, caller_keeps_att) in enumerate(((False, True), (False, False), (True, True))):
        sub_part = tmp_path / f"downgrade_partial_{idx}"
        sub_part.mkdir()
        _d2, fd2 = _staging(sub_part, _make_full_manifest())
        try:
            led2 = begin_run(fd2, skip_existing_verify=skip_flag)
            payload2 = copy.deepcopy(read_manifest(fd2))
            if not caller_keeps_att:
                payload2.pop("operator_attestation", None)
            if not skip_flag:
                payload2["source_verification"] = "partial"
                payload2["source_verification_evidence"] = {"level": "partial", "passes": []}
            committed_part = commit_final(fd2, payload2, ledger=led2, outcome=clean_finish())
            assert committed_part["source_verification"] == "partial"
            assert "operator_attestation" not in committed_part
            assert "operator_attestation" not in read_manifest(fd2)
        finally:
            os.close(fd2)

    # 3. commit_final downgraded from full to snapshot strips operator_attestation
    sub_snap = tmp_path / "downgrade_snapshot"
    sub_snap.mkdir()
    tok = "@GMT-2026.12.01-12.00.00"
    full_with_tok = _make_full_manifest()
    full_with_tok["source_snapshot"]["gmt_token"] = tok
    full_with_tok["source_mount"]["gmt_token"] = tok
    _d3, fd3 = _staging(sub_snap, full_with_tok)
    try:
        led3 = begin_run(fd3)
        payload3 = copy.deepcopy(read_manifest(fd3))
        payload3["source_verification"] = "snapshot"
        agg = aggregate_sha256(manifest_members(payload3))
        payload3["source_verification_evidence"] = {
            "level": "snapshot",
            "mount_check": {"gmt_token": tok, "verified_against_mount": True},
            "passes": [
                {
                    "pass": 1,
                    "files_verified": len(payload3["files"]) + 1,
                    "aggregate_sha256": agg,
                    "completed_at": "2026-12-01T12:00:00+08:00",
                }
            ],
        }
        # Deliberately keep stale operator_attestation on caller payload too
        committed_snap = commit_final(fd3, payload3, ledger=led3, outcome=clean_finish())
        assert committed_snap["source_verification"] == "snapshot"
        assert "operator_attestation" not in committed_snap
        assert "operator_attestation" not in read_manifest(fd3)
    finally:
        os.close(fd3)
