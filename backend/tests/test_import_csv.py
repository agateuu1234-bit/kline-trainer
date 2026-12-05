# backend/tests/test_import_csv.py
# Spec: kline_trainer_modules_v1.4.md §四 B1 + plan 2026-05-29-pr-b1-import-csv.md Task 1
# 纯函数层：全部 in-memory DataFrame，不连 PostgreSQL（写库壳由 B3/NAS 集成测试覆盖，D14）。
from __future__ import annotations

import asyncio
import copy
import dataclasses
import math
from pathlib import Path

import numpy as np
import pandas as pd
import pytest

import import_csv
from import_csv import (
    CsvSchemaError,
    ImportBusyError,
    InvalidImportBundleError,
    LegacyImportBlockedError,
    ReimportBlockedError,
    SchemaDriftError,
    clean,
    compute_indicators,
    parse_csv,
    to_kline_records,
    validate_import_bundle,
    write_qmt_stock,
)

FIXTURE = Path(__file__).parent / "fixtures" / "sample_1m.csv"


def _synthetic(n: int) -> pd.DataFrame:
    """n 行单调递增 1m 数据（datetime 秒，close 0.10 递增）。"""
    rows = []
    base = 1_704_159_000  # 2024-01-02 09:30:00 UTC 秒（断言只看相对，不校时区）
    for i in range(n):
        close = 10.0 + i * 0.10
        rows.append({
            "datetime": base + i * 60,
            "open": round(close - 0.10, 2),
            "high": round(close + 0.10, 2),
            "low": round(close - 0.12, 2),
            "close": round(close, 2),
            "volume": 1000 + i,
            "amount": round(close * (1000 + i), 2),
        })
    return pd.DataFrame(rows)


# ---- D7 parse + schema error ----

def test_parse_csv_reads_fixture_columns():
    df = parse_csv(FIXTURE)
    assert {"datetime", "open", "high", "low", "close", "volume"} <= set(df.columns)
    assert len(df) >= 66  # 足够触发 MA66

def test_parse_csv_missing_required_column_raises():
    bad = pd.DataFrame({"datetime": [1], "open": [1.0]})  # 缺 high/low/close/volume
    with pytest.raises(CsvSchemaError):
        clean(bad)  # clean 先校验必需列存在

# ---- D9 cleaning（R04 A股异常）----

def test_clean_drops_nonpositive_price():
    df = _synthetic(3)
    df.loc[1, "close"] = 0.0  # 非正价
    out = clean(df)
    assert len(out) == 2
    assert 0.0 not in out["close"].values

def test_clean_drops_high_lt_low():
    df = _synthetic(3)
    df.loc[1, "high"] = 1.0
    df.loc[1, "low"] = 9.0  # high < low
    out = clean(df)
    assert len(out) == 2

def test_clean_dedupes_on_datetime_keep_last():
    # R1-H1：变异 volume（非 OHLC 校验字段），dup 行才不会被有效性过滤先丢掉，
    # 这样 drop_duplicates(keep="last") 的"保留后一条"才可观测。
    df = _synthetic(2)
    dup = df.iloc[[1]].copy()
    dup.loc[dup.index[0], "volume"] = 999_999  # schema-valid 变异
    df2 = pd.concat([df, dup], ignore_index=True)
    out = clean(df2)
    assert len(out) == 2
    last_dt = out["datetime"].max()
    assert int(out.loc[out["datetime"] == last_dt, "volume"].iloc[0]) == 999_999

def test_clean_sorts_ascending_by_datetime():
    df = _synthetic(3).iloc[::-1].reset_index(drop=True)  # 倒序
    out = clean(df)
    assert list(out["datetime"]) == sorted(out["datetime"])

def test_clean_drops_nonfinite_price_rows():
    # codex 对抗评审 high：klines 价格列放宽到 DOUBLE PRECISION 后，inf 能穿过既有
    # 正数校验（inf > 0 为真）与 high>=low / high>=max(open,close) 校验（inf>=inf 为真），
    # 直接落库并污染下游（reader 拒非有限蜡烛）。
    df = _synthetic(3)
    df.loc[0, "open"] = float("inf")
    df.loc[0, "high"] = float("inf")   # 复现 codex 给出的最小复现：open/high 均为 inf
    df.loc[1, "close"] = float("-inf")
    out = clean(df)
    assert len(out) == 1
    assert out["datetime"].iloc[0] == df["datetime"].iloc[2]  # 唯一合法行仍在
    for c in ("open", "high", "low", "close"):
        assert bool(np.isfinite(out[c]).all()), f"{c} 列仍含非有限值"

# ---- D3 MA66 ----

def test_ma66_null_before_window_and_exact_at_66():
    df = compute_indicators(clean(_synthetic(66)))
    assert df["ma66"].iloc[:65].isna().all()           # 前 65 行 NULL
    # 第 66 行（idx 65）= close[0..65] 均值；close = 10.00,10.10,...,16.50
    expected = round(sum(10.0 + i * 0.10 for i in range(66)) / 66, 4)
    assert df["ma66"].iloc[65] == pytest.approx(expected, abs=1e-4)

# ---- D4 BOLL ----

def test_boll_20_window_population_std():
    df = compute_indicators(clean(_synthetic(25)))
    assert df["boll_mid"].iloc[:19].isna().all()
    window = [10.0 + i * 0.10 for i in range(20)]      # idx 0..19
    mid = sum(window) / 20
    var = sum((x - mid) ** 2 for x in window) / 20      # ddof=0 总体
    std = math.sqrt(var)
    assert df["boll_mid"].iloc[19] == pytest.approx(round(mid, 4), abs=1e-4)
    assert df["boll_upper"].iloc[19] == pytest.approx(round(mid + 2 * std, 4), abs=1e-4)
    assert df["boll_lower"].iloc[19] == pytest.approx(round(mid - 2 * std, 4), abs=1e-4)

# ---- D5 MACD ----

def test_macd_ewm_adjust_false_and_bar_times_two():
    close = pd.Series([10.0 + i * 0.10 for i in range(40)])
    ema12 = close.ewm(span=12, adjust=False).mean()
    ema26 = close.ewm(span=26, adjust=False).mean()
    dif = ema12 - ema26
    dea = dif.ewm(span=9, adjust=False).mean()
    bar = (dif - dea) * 2
    df = compute_indicators(clean(_synthetic(40)))
    assert df["macd_diff"].iloc[-1] == pytest.approx(round(dif.iloc[-1], 6), abs=1e-6)
    assert df["macd_dea"].iloc[-1] == pytest.approx(round(dea.iloc[-1], 6), abs=1e-6)
    assert df["macd_bar"].iloc[-1] == pytest.approx(round(bar.iloc[-1], 6), abs=1e-6)

def test_macd_columns_present_from_first_row():
    df = compute_indicators(clean(_synthetic(30)))
    assert not df["macd_diff"].isna().any()   # ewm adjust=False 从首行起有值

# ---- to_records + 精度 ----

def test_to_kline_records_shape_and_period_stock():
    df = compute_indicators(clean(_synthetic(70)))
    records = to_kline_records(df, stock_code="600519", period="1m")
    assert len(records) == 70
    r = records[-1]
    assert r["stock_code"] == "600519" and r["period"] == "1m"
    assert set(r) >= {"datetime", "open", "high", "low", "close", "volume",
                      "amount", "ma66",
                      "boll_upper", "boll_mid", "boll_lower",
                      "macd_diff", "macd_dea", "macd_bar"}

def test_to_kline_records_nan_becomes_none():
    df = compute_indicators(clean(_synthetic(10)))  # MA66 全 NaN（<66 行）
    records = to_kline_records(df, stock_code="X", period="1m")
    assert records[0]["ma66"] is None  # NaN → None（asyncpg 写 NULL）

def test_to_kline_records_integer_columns_are_python_int():
    # R1-H2：BIGINT/INTEGER 列必须是 Python int（非 numpy.float64/int64），否则 asyncpg codec 拒收
    df = compute_indicators(clean(_synthetic(70)))
    rec = to_kline_records(df, stock_code="X", period="1m")[-1]
    for col in ("datetime", "volume"):
        assert type(rec[col]) is int, f"{col} 应是 Python int，实得 {type(rec[col])}"
    for col in ("close", "ma66"):  # ma66 在第 70 行有值（≥66）
        assert type(rec[col]) is float, f"{col} 应是 Python float，实得 {type(rec[col])}"


# ---- D3/R12-F1：ticket_index 停止写入（列保留、新行 NULL）----

def test_to_kline_records_omits_ticket_index():
    """D3：Python 侧不再产出 ticket_index；PG 列保留、新行为 NULL。"""
    df = compute_indicators(clean(_synthetic(70)))
    records = to_kline_records(df, stock_code="600519", period="1m")
    assert records, "fixture 应产出记录"
    assert "ticket_index" not in records[0], "ticket_index 应已停写"


def test_kline_insert_sql_has_no_ticket_index():
    """INSERT 语句不得再含该列——留着会让 executemany 元组数与占位符错位。"""
    from import_csv import _KLINE_INSERT
    assert "ticket_index" not in _KLINE_INSERT


def test_kline_insert_placeholder_count_matches_columns():
    """防"删列名忘删占位符"：列数必须与 $N 最大编号一致。"""
    import re
    from import_csv import _KLINE_INSERT
    cols = _KLINE_INSERT.split("INSERT INTO klines (")[1].split(")")[0]
    n_cols = len([c for c in cols.split(",") if c.strip()])
    n_ph = max(int(m) for m in re.findall(r"\$(\d+)", _KLINE_INSERT))
    assert n_cols == n_ph == 16, f"列 {n_cols} vs 占位符 {n_ph}，期望均为 16"


def test_compute_ticket_index_symbol_removed():
    """函数已删除；残留即说明停写没做干净。"""
    import import_csv
    assert not hasattr(import_csv, "compute_ticket_index")


# ---- D8a：写库前 schema fail-closed 断言（codex 对抗评审 high，spec §4.3 提前落地）----

def _dummy_kline_record() -> dict:
    return {
        "stock_code": "600519", "period": "1m", "datetime": 1,
        "open": 1.0, "high": 1.0, "low": 1.0, "close": 1.0,
        "volume": 10, "amount": None, "ma66": None,
        "boll_upper": None, "boll_mid": None, "boll_lower": None,
        "macd_diff": None, "macd_dea": None, "macd_bar": None,
    }


def _install_fake_asyncpg_for_schema_check(monkeypatch, *, data_type: str, calls: dict,
                                           lock_ok: bool = True,
                                           coverage_table_exists: bool = True,
                                           has_training_set: bool = False,
                                           coverage_row_exists: bool = False,
                                           global_lock_ok: bool = True,
                                           stock_session_lock_ok: bool = True):
    """假 asyncpg 模块：pg_catalog（经 to_regclass 精确定位关系）查询返回 data_type 可控，
    execute/executemany/transaction 各自计数——用于断言 fail-closed 时一次写入都没发生。
    记录实际 query 文本到 calls["query"]，供调用方断言用的是 to_regclass 精确查询
    （而非按表名裸过滤、跨 schema 会取到无关表的 information_schema.columns）。

    task-6 扩展（write_qmt_stock 需要）：新增 fetchval（按 query 文本内容分派到
    按股 xact 锁 / stock_coverage 存在性 / training_sets 互锁三条查询，返回值受
    lock_ok/coverage_table_exists/has_training_set 三个开关控制），三个开关默认值
    维持 write_to_postgres 既有两个测试的原有行为（它们从不调用 fetchval）。

    task-7 扩展（write_to_postgres 通用路径 fail-closed 护栏需要）：新增
    coverage_row_exists 开关，控制 `SELECT 1 FROM stock_coverage WHERE stock_code=$1`
    （行存在性——与 write_qmt_stock 的 `to_regclass('stock_coverage')` 表存在性是
    两条不同查询，分开判据）。默认 False，维持既有两个 write_to_postgres 测试的
    原有行为（无 coverage 行）。

    task-8 扩展（`_amain_qmt` rollout-drain 全局锁探测需要）：新增 global_lock_ok
    开关，控制 `SELECT pg_try_advisory_lock($1)`（session 级、单参数——与按股
    xact 锁 `pg_try_advisory_xact_lock($1,$2)` 是两条不同查询，query 文本互不为
    子串，分开判据）；`SELECT pg_advisory_unlock($1)`（探测通过后的释放）恒定
    返回 True，不受任何开关控制。默认 True，维持既有测试原有行为（它们从不触发
    这两条查询）。"""
    import sys
    import types

    class _FakeTx:
        async def __aenter__(self):
            return None

        async def __aexit__(self, *a):
            return False

    class _FakeConn:
        async def fetch(self, query, *args):
            calls["fetch"] = calls.get("fetch", 0) + 1
            calls["query"] = query
            calls.setdefault("order", []).append(("fetch", query))
            return [{"column_name": c, "data_type": data_type}
                    for c in ("open", "high", "low", "close")]

        async def fetchval(self, query, *args):
            calls["fetchval"] = calls.get("fetchval", 0) + 1
            calls.setdefault("order", []).append(("fetchval", query))
            if "pg_try_advisory_xact_lock" in query:
                return lock_ok
            if "pg_try_advisory_lock" in query:
                if len(args) == 2:  # R9-F1：_amain_qmt 的按股 session 锁（双参、非 xact），封 fresh-sweep race
                    return stock_session_lock_ok
                return global_lock_ok  # task-8：rollout-drain 全局锁探测（单参、session 级）
            if "pg_advisory_unlock" in query:  # task-8：探测通过后立即释放
                return True
            if "to_regclass('stock_coverage')" in query:
                return "stock_coverage" if coverage_table_exists else None
            if "SELECT 1 FROM stock_coverage" in query:
                return 1 if coverage_row_exists else None
            if "training_sets" in query:
                return 1 if has_training_set else None
            raise AssertionError(f"未预期的 fetchval 查询: {query}")

        async def execute(self, query, *args):
            calls["execute"] = calls.get("execute", 0) + 1
            calls.setdefault("order", []).append(("execute", query))
            return "ok"

        async def executemany(self, query, args_list):
            calls["executemany"] = calls.get("executemany", 0) + 1
            calls.setdefault("order", []).append(("executemany", query))

        def transaction(self):
            calls["transaction"] = calls.get("transaction", 0) + 1
            return _FakeTx()

        async def close(self):
            calls["closed"] = True

    fake = types.ModuleType("asyncpg")

    async def connect(dsn):
        return _FakeConn()

    fake.connect = connect
    monkeypatch.setitem(sys.modules, "asyncpg", fake)


def test_write_to_postgres_rejects_stale_decimal_schema_before_any_write(monkeypatch):
    # 目标库仍是旧 DECIMAL(10,2)（未跑 migration 0004）→ 必须 fail-closed 中止，
    # 且 execute/executemany/transaction 一次都不能被调用（否则 PG 会静默四舍五入丢精度）。
    # data_type 用 format_type(DECIMAL(10,2)) 的真实输出（"numeric(10,2)"），
    # 而非 information_schema.columns 的裸 "numeric"。
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="numeric(10,2)", calls=calls)
    from import_csv import SchemaDriftError, write_to_postgres

    with pytest.raises(SchemaDriftError):
        asyncio.run(write_to_postgres("postgres://x", "600519", "贵州茅台",
                                       [_dummy_kline_record()]))
    # codex R3-F2 后断言已移进事务、且先取 ROW EXCLUSIVE 锁 → 事务与 LOCK 会发生，
    # 但**任何写入语句都不许发生**（这才是"零写入"的真正含义；只数 execute 次数
    # 会把 LOCK 误算成写入）。
    order = calls.get("order", [])
    kinds = [k for k, _ in order]
    assert "fetch" in kinds, "断言查询未发生"
    writes = [q for k, q in order
              if k == "executemany" or (k == "execute" and "LOCK TABLE" not in q)]
    assert writes == [], f"旧库情形下发生了写入: {writes}"
    # 顺序：先锁、再断言 —— 锁必须早于检查，否则检查与使用之间仍可被 ALTER 插入
    lock_i = next(i for i, (k, q) in enumerate(order)
                  if k == "execute" and "LOCK TABLE" in q)
    fetch_i = next(i for i, (k, _) in enumerate(order) if k == "fetch")
    assert lock_i < fetch_i, f"LOCK 必须早于断言查询，实际 order={kinds}"
    assert "ROW EXCLUSIVE" in order[lock_i][1], "锁级别应为 ROW EXCLUSIVE"
    assert calls.get("transaction", 0) == 1, "断言应发生在写事务内部" 
    # 断言查询锁定的是 to_regclass 精确解析出的关系，而非按表名裸过滤的
    # information_schema.columns（后者跨 schema 会取到无关 klines 表，按列名收敛
    # 时后取到的行覆盖先前的，可能让本该 fail-closed 的旧 DECIMAL 库被掩盖放行）。
    assert "to_regclass" in calls.get("query", "")
    assert "information_schema" not in calls.get("query", "")


def test_write_to_postgres_allows_double_precision_schema(monkeypatch):
    # 目标库已跑 migration 0004（double precision）→ 正常放行、照常写入。
    # format_type(float8) 的真实输出就是 "double precision"，与 information_schema 一致。
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    from import_csv import write_to_postgres

    n = asyncio.run(write_to_postgres("postgres://x", "600519", "贵州茅台",
                                       [_dummy_kline_record()]))
    assert n == 1
    # 顺序契约（codex R3-F2）：LOCK TABLE → catalog 断言 → 写入。
    order = calls.get("order", [])
    lock_i = next(i for i, (k, q) in enumerate(order)
                  if k == "execute" and "LOCK TABLE" in q)
    fetch_i = next(i for i, (k, _) in enumerate(order) if k == "fetch")
    write_i = next(i for i, (k, q) in enumerate(order)
                   if k == "executemany" or (k == "execute" and "LOCK TABLE" not in q))
    assert lock_i < fetch_i < write_i, f"顺序应为 LOCK→断言→写入，实际 {[k for k, _ in order]}"
    assert "ROW EXCLUSIVE" in order[lock_i][1]
    assert calls.get("executemany", 0) == 1
    assert "to_regclass" in calls.get("query", "")


# ===== QMT Plan 3 Task7：write_to_postgres 通用路径 fail-closed 护栏 =====

def test_write_to_postgres_rejects_records_stock_code_mismatch(monkeypatch):
    """records 里的 stock_code 与 stock_code 参数不一致 → ValueError，取锁前拒绝
    （纯内存校验，asyncpg.connect 都不该被调用——用一个 connect 即报错的假 asyncpg
    module 证明真的没有发生任何 DB 往返）。"""
    import sys
    import types

    from import_csv import write_to_postgres

    fake = types.ModuleType("asyncpg")

    async def _connect_should_not_be_called(dsn):
        raise AssertionError("身份校验应在 asyncpg.connect 之前就拒绝")

    fake.connect = _connect_should_not_be_called
    monkeypatch.setitem(sys.modules, "asyncpg", fake)

    bad_record = dict(_dummy_kline_record())
    bad_record["stock_code"] = "600519"
    with pytest.raises(ValueError):
        asyncio.run(write_to_postgres("postgres://x", "000001", "平安", [bad_record]))


def test_write_to_postgres_rejects_qmt_managed_stock(monkeypatch):
    """该股已有 stock_coverage 行（已被 QMT 接管）→ LegacyImportBlockedError，
    零 INSERT（连 LOCK TABLE 都不该发生——coverage 门在 LOCK TABLE 之前）。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision",
                                           calls=calls, coverage_row_exists=True)
    from import_csv import write_to_postgres

    with pytest.raises(LegacyImportBlockedError):
        asyncio.run(write_to_postgres("postgres://x", "600519", "贵州茅台",
                                       [_dummy_kline_record()]))
    order = calls.get("order", [])
    assert any(k == "fetchval" and "SELECT 1 FROM stock_coverage" in q for k, q in order), \
        "coverage 行存在性查询应已发生"
    assert not any(k == "execute" for k, q in order), "coverage 已占用时不该到达任何 execute（含 LOCK TABLE）"
    assert calls.get("executemany", 0) == 0


def test_write_to_postgres_rejects_pre_migration_no_coverage_table(monkeypatch):
    """R7-F1：目标库未跑 migration 0004（无 stock_coverage 表）→ 通用 CSV 写路径必须抛
    受控 SchemaDriftError（「请先跑迁移」），而不是让 `SELECT 1 FROM stock_coverage` 抛裸
    asyncpg UndefinedTable 冒穿（滚动/部分部署、陈旧本地库）。to_regclass 存在性门须在
    coverage 行查询与任何 execute 之前，零写入。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision",
                                           calls=calls, coverage_table_exists=False)
    from import_csv import SchemaDriftError, write_to_postgres

    with pytest.raises(SchemaDriftError):
        asyncio.run(write_to_postgres("postgres://x", "600519", "贵州茅台",
                                       [_dummy_kline_record()]))
    order = calls.get("order", [])
    assert any(k == "fetchval" and "to_regclass('stock_coverage')" in q for k, q in order), \
        "应先做 stock_coverage 表存在性探测（to_regclass）"
    assert not any(k == "fetchval" and "SELECT 1 FROM stock_coverage" in q for k, q in order), \
        "表不存在时不该到达 coverage 行查询（存在性门在它之前）"
    assert not any(k == "execute" for k, q in order), "表缺失时零 execute（含 LOCK TABLE）"
    assert calls.get("executemany", 0) == 0


def test_write_to_postgres_lock_busy(monkeypatch):
    """按股 xact 锁被 B2 占用 → ImportBusyError，零 INSERT。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision",
                                           calls=calls, lock_ok=False)
    from import_csv import write_to_postgres

    with pytest.raises(ImportBusyError):
        asyncio.run(write_to_postgres("postgres://x", "600519", "贵州茅台",
                                       [_dummy_kline_record()]))
    order = calls.get("order", [])
    assert not any(k == "execute" for k, q in order), "锁忙时不该到达任何 execute（含 LOCK TABLE）"
    assert calls.get("executemany", 0) == 0


# ===== QMT Plan 3 Task6：validate_import_bundle（P3-D12，全 if/raise）=====

from qmt_ingest import ExportLogEntry, build_stock_import  # noqa: E402
from qmt_normalize import QmtSource  # noqa: E402
from qmt_normalize import trading_date as _qmt_trading_date  # noqa: E402
from tests._qmt_fixtures import gen_valid_sources  # noqa: E402


def _qmt_entry(code, period, df):
    return ExportLogEntry(code=code, period=period, status="ok", rows=len(df),
                          first_time=int(df.iloc[0]["datetime"]),
                          last_time=int(df.iloc[-1]["datetime"]), source=code)


# build_stock_import 走全套门 + 出货预检，构造一个 ~6万行 bundle 约数秒。
# module-scope 只 build 一次；各测试拿 deepcopy（独立可变、mutation 不跨测泄漏），
# 把该文件从 >2min 降回秒级（原 function-scope 每测重建 ~21 次是唯一慢源）。
@pytest.fixture(scope="module")
def _valid_bundle_master():
    s1, sd, e1, ed = gen_valid_sources("000001.SZ")
    return build_stock_import(s1, sd, stock_code="000001.SZ", stock_name="平安",
                              entry_1m=e1, entry_daily=ed)


@pytest.fixture
def valid_bundle(_valid_bundle_master):
    return copy.deepcopy(_valid_bundle_master)


@pytest.fixture(scope="module")
def _valid_bundle_with_boundary_drop_master():
    """首个 1m dense 交易日残缺（100/241 根）→ 落 dropped_dates；因它是窗口最早一日，
    complete[0] 顺延到下一天 → 该 dropped 日期落在 [start_date,end_date] 之外——
    覆盖率"端点分区外部分残缺"合法场景，validate_import_bundle 必须放行（不拒）。"""
    s1, sd, e1, ed = gen_valid_sources("000001.SZ")
    first_date = min(_qmt_trading_date(e) for e in s1.df["datetime"])
    is_first = s1.df["datetime"].map(lambda e: _qmt_trading_date(e) == first_date)
    truncated = s1.df[is_first].iloc[:100]
    m1 = pd.concat([truncated, s1.df[~is_first]]).sort_values("datetime").reset_index(drop=True)
    s1b = QmtSource(s1.code, s1.period, m1)
    e1b = _qmt_entry("000001.SZ", "1m", m1)
    return build_stock_import(s1b, sd, stock_code="000001.SZ", stock_name="平安",
                              entry_1m=e1b, entry_daily=ed)


@pytest.fixture
def valid_bundle_with_boundary_drop(_valid_bundle_with_boundary_drop_master):
    return copy.deepcopy(_valid_bundle_with_boundary_drop_master)


def test_bundle_valid_passes(valid_bundle):
    validate_import_bundle(valid_bundle, "000001.SZ")  # 不抛


def test_known_periods_cover_all_nine_qmt_periods():
    from generate_training_sets import PERIODS
    assert set(import_csv.KNOWN_PERIODS) == set(PERIODS)
    assert "5m" in import_csv.KNOWN_PERIODS and "30m" in import_csv.KNOWN_PERIODS


def test_bundle_missing_period_rejects(valid_bundle):
    for missing in ("1m", "5m", "30m", "3m"):
        recs = dict(valid_bundle.records)
        del recs[missing]
        bad = dataclasses.replace(valid_bundle, records=recs)
        with pytest.raises(InvalidImportBundleError):
            validate_import_bundle(bad, "000001.SZ")


def test_bundle_extra_period_rejects(valid_bundle):
    recs = dict(valid_bundle.records)
    recs["2m"] = recs["1m"]   # 九周期之外多出一个
    bad = dataclasses.replace(valid_bundle, records=recs)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_unknown_period_key_rejects(valid_bundle):
    """键集合含一个非 QMT 九周期名——同一条门（period 集合 ≠ 九周期）拦住。"""
    recs = dict(valid_bundle.records)
    del recs["3m"]
    recs["yearly"] = valid_bundle.records["3m"]
    bad = dataclasses.replace(valid_bundle, records=recs)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_empty_period_list_rejects(valid_bundle):
    recs = dict(valid_bundle.records)
    recs["3m"] = []
    bad = dataclasses.replace(valid_bundle, records=recs)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_period_mismatch_rejects(valid_bundle):
    valid_bundle.records["1m"][0]["period"] = "5m"
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_cross_stock_rejects(valid_bundle):
    valid_bundle.records["3m"][0]["stock_code"] = "000002.SZ"
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_missing_field_rejects(valid_bundle):
    valid_bundle.records["daily"][0]["close"] = None
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_amount_inf_rejects(valid_bundle):
    valid_bundle.records["3m"][0]["amount"] = float("inf")
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_amount_negative_rejects(valid_bundle):
    valid_bundle.records["3m"][0]["amount"] = -0.01
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_volume_negative_rejects(valid_bundle):
    valid_bundle.records["3m"][0]["volume"] = -5
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_volume_fractional_rejects(valid_bundle):
    valid_bundle.records["3m"][0]["volume"] = 10.5
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_duplicate_datetime_rejects(valid_bundle):
    valid_bundle.records["3m"][1]["datetime"] = valid_bundle.records["3m"][0]["datetime"]
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(valid_bundle, "000001.SZ")


def test_bundle_coverage_start_after_end_rejects(valid_bundle):
    bad_cov = dataclasses.replace(valid_bundle.coverage,
                                  start_date=valid_bundle.coverage.end_date,
                                  end_date=valid_bundle.coverage.start_date)
    bad = dataclasses.replace(valid_bundle, coverage=bad_cov)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_dense_day_count_mismatch_rejects(valid_bundle):
    bad_cov = dataclasses.replace(valid_bundle.coverage,
                                  dense_day_count=valid_bundle.coverage.dense_day_count + 1)
    bad = dataclasses.replace(valid_bundle, coverage=bad_cov)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_endpoint_not_in_daily_set_rejects(valid_bundle):
    import datetime as _dtm
    bad_cov = dataclasses.replace(
        valid_bundle.coverage,
        end_date=valid_bundle.coverage.end_date + _dtm.timedelta(days=3650))
    bad = dataclasses.replace(valid_bundle, coverage=bad_cov)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_dropped_non_date_rejects(valid_bundle):
    bad_cov = dataclasses.replace(
        valid_bundle.coverage,
        dropped_dates=list(valid_bundle.coverage.dropped_dates) + ["not-a-date"])
    bad = dataclasses.replace(valid_bundle, coverage=bad_cov)
    with pytest.raises(InvalidImportBundleError):
        validate_import_bundle(bad, "000001.SZ")


def test_bundle_dropped_outside_span_allowed(valid_bundle_with_boundary_drop):
    b = valid_bundle_with_boundary_drop
    assert len(b.coverage.dropped_dates) == 1
    assert b.coverage.dropped_dates[0] < b.coverage.start_date   # 确认真落在区间外
    validate_import_bundle(b, "000001.SZ")   # 不抛——合法的端点分区外部分残缺


# ===== QMT Plan 3 Task6：write_qmt_stock（替换语义 + 按股 xact 锁 + 重导入互锁）=====

@pytest.fixture
def fake_conn(monkeypatch):
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    return calls


@pytest.fixture
def fake_conn_has_training_set(monkeypatch):
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls,
                                           has_training_set=True)
    return calls


@pytest.fixture
def fake_conn_lock_busy(monkeypatch):
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls,
                                           lock_ok=False)
    return calls


@pytest.fixture
def fake_conn_no_coverage_table(monkeypatch):
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls,
                                           coverage_table_exists=False)
    return calls


def _order_index(order, pred):
    return next(i for i, (k, q) in enumerate(order) if pred(k, q))


def test_write_qmt_stock_order_and_atomicity(monkeypatch, fake_conn, valid_bundle):
    calls = fake_conn
    real_validate = import_csv.validate_import_bundle

    def _validate_and_record(bundle, stock_code):
        calls.setdefault("order", []).append(("validate", "validate_import_bundle"))
        return real_validate(bundle, stock_code)

    monkeypatch.setattr(import_csv, "validate_import_bundle", _validate_and_record)

    counts = asyncio.run(write_qmt_stock("postgres://x", "000001.SZ", "平安", valid_bundle))

    assert counts == {p: len(valid_bundle.records[p]) for p in valid_bundle.records}
    order = calls["order"]
    assert order[0][0] == "validate"   # 取连接前先校验，零 DB 往返
    i_validate = _order_index(order, lambda k, q: k == "validate")
    i_lock = _order_index(order, lambda k, q: k == "fetchval" and "pg_try_advisory_xact_lock" in q)
    i_cov_exists = _order_index(order, lambda k, q: k == "fetchval" and "to_regclass('stock_coverage')" in q)
    i_lock_table = _order_index(order, lambda k, q: k == "execute" and "LOCK TABLE" in q)
    i_assert_double = _order_index(order, lambda k, q: k == "fetch")
    i_interlock = _order_index(order, lambda k, q: k == "fetchval" and "training_sets" in q)
    i_stocks = _order_index(order, lambda k, q: k == "execute" and "INSERT INTO stocks" in q)
    i_delete = _order_index(order, lambda k, q: k == "execute" and "DELETE FROM klines" in q)
    i_first_insert = _order_index(order, lambda k, q: k == "executemany")
    i_last_insert = max(i for i, (k, q) in enumerate(order) if k == "executemany")
    i_coverage_upsert = _order_index(order, lambda k, q: k == "execute" and "INSERT INTO stock_coverage" in q)

    assert (i_validate < i_lock < i_cov_exists < i_lock_table < i_assert_double
            < i_interlock < i_stocks < i_delete < i_first_insert)
    assert i_last_insert < i_coverage_upsert
    assert calls.get("executemany", 0) == 9
    assert calls.get("transaction", 0) == 1   # 所有写在同一 transaction 内


def test_write_qmt_stock_reimport_blocked(fake_conn_has_training_set, valid_bundle):
    calls = fake_conn_has_training_set
    with pytest.raises(ReimportBlockedError):
        asyncio.run(write_qmt_stock("postgres://x", "000001.SZ", "平安", valid_bundle))
    order = calls.get("order", [])
    assert any(k == "fetchval" and "training_sets" in q for k, q in order), "互锁查询应已发生"
    assert not any(k == "execute" and "DELETE FROM klines" in q for k, q in order), "零写入：DELETE 不应发生"
    assert calls.get("executemany", 0) == 0, "零写入：INSERT 不应发生"


def test_write_qmt_stock_lock_busy(fake_conn_lock_busy, valid_bundle):
    calls = fake_conn_lock_busy
    with pytest.raises(ImportBusyError):
        asyncio.run(write_qmt_stock("postgres://x", "000001.SZ", "平安", valid_bundle))
    order = calls.get("order", [])
    assert not any(k == "execute" for k, q in order), "锁忙时不该到达任何 execute（含 LOCK TABLE）"
    assert calls.get("executemany", 0) == 0


def test_write_qmt_stock_missing_coverage_table_raises_schema_drift(fake_conn_no_coverage_table, valid_bundle):
    calls = fake_conn_no_coverage_table
    with pytest.raises(SchemaDriftError):
        asyncio.run(write_qmt_stock("postgres://x", "000001.SZ", "平安", valid_bundle))
    order = calls.get("order", [])
    assert not any(k == "execute" and "LOCK TABLE" in q for k, q in order), "stock_coverage 缺表须早于 LOCK TABLE 拦下"
    assert not any(k == "execute" and "DELETE FROM klines" in q for k, q in order)
    assert calls.get("executemany", 0) == 0


# ===== QMT Plan 3 Task8：CLI `--qmt` 模式 =====

_QMT_ARGV = ["--input", None, "--stock", "000001.SZ", "--dsn", "postgres://x", "--qmt"]


def _qmt_argv(input_dir) -> list:
    argv = list(_QMT_ARGV)
    argv[1] = str(input_dir)
    return argv


def _write_qmt_csv_stub(dirpath, stock="000001.SZ", name="平安", label="1分钟K线") -> Path:
    p = Path(dirpath) / f"{stock}_{name}_{label}_前复权.csv"
    p.write_text("time,open,high,low,close,volume,amount\n")
    return p


def test_qmt_and_period_mutually_exclusive(tmp_path):
    """--qmt 与 --period 同给 → argparse error（SystemExit），互斥不可绕过。"""
    with pytest.raises(SystemExit):
        import_csv.main(["--input", str(tmp_path), "--stock", "000001.SZ",
                         "--dsn", "postgres://x", "--qmt", "--period", "1m"])


def test_qmt_glob_zero_matches_returns_nonzero(tmp_path, monkeypatch):
    """--input 目录下一个 QMT CSV 都没有 → 探测通过后 glob 命中 0 个 → 干净非零退出。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    rc = import_csv.main(_qmt_argv(tmp_path))
    assert rc != 0
    assert calls.get("executemany", 0) == 0


def test_qmt_glob_two_matches_returns_nonzero(tmp_path, monkeypatch):
    """同一支股票的 1m 文件在两个子目录下各命中一个（递归 glob）→ 命中数 2 → 干净非零退出。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    (tmp_path / "a").mkdir()
    (tmp_path / "b").mkdir()
    _write_qmt_csv_stub(tmp_path / "a")
    _write_qmt_csv_stub(tmp_path / "b")
    _write_qmt_csv_stub(tmp_path, label="日K线")
    rc = import_csv.main(_qmt_argv(tmp_path))
    assert rc != 0
    assert calls.get("executemany", 0) == 0


def test_qmt_refuses_when_scheduler_lock_held(tmp_path, monkeypatch, capsys):
    """rollout-drain 探测：pg_try_advisory_lock(B2_GENERATION_LOCK_KEY) 返回 False
    （有活动 B2/B4 调度器持锁）→ _amain_qmt 干净返回 2，且探测是流程中第一件事——
    在它之前 glob/parse/write 一概不发生（零写入，零解锁）。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls,
                                           global_lock_ok=False)
    rc = import_csv.main(_qmt_argv(tmp_path))  # tmp_path 空目录：若探测被跳过会在别处失败，但探测必须先短路
    assert rc == 2
    order = calls.get("order", [])
    assert len(order) == 1, f"探测失败应立即短路，不该发生任何其它 DB 往返：{order}"
    kind, query = order[0]
    assert kind == "fetchval" and "pg_try_advisory_lock" in query and "xact" not in query
    assert calls.get("executemany", 0) == 0
    assert calls.get("closed") is True  # 探测连接仍须 close（finally）
    err = capsys.readouterr().err
    assert "调度器" in err or "drain" in err.lower()


def test_qmt_import_probe_released_before_write(tmp_path, monkeypatch):
    """探测锁通过后立即释放，再继续导入——顺序须为
    advisory_lock 探测 < advisory_unlock 释放 < write_qmt_stock 写入。
    parse_qmt_csv/parse_export_log/build_stock_import/write_qmt_stock 全部打桩，
    只验证 `_amain_qmt` 自身的控制流与顺序（CLI 层 D14，不做全量端到端）。"""
    import types

    import qmt_ingest
    import qmt_normalize

    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    _write_qmt_csv_stub(tmp_path, label="1分钟K线")
    _write_qmt_csv_stub(tmp_path, label="日K线")
    (tmp_path / "export_log.csv").write_text("code,period\n")  # review-fix：文件须存在才能过新增的存在性检查

    fake_source = object()

    def fake_parse_qmt_csv(path, period):
        calls.setdefault("order", []).append(("parse_qmt_csv", period))
        return fake_source

    def fake_parse_export_log(path):
        calls.setdefault("order", []).append(("parse_export_log", str(path)))
        return {("000001.SZ", "1m"): object(), ("000001.SZ", "daily"): object()}

    fake_bundle = types.SimpleNamespace(
        coverage=types.SimpleNamespace(start_date="2020-01-01", end_date="2020-12-31",
                                       dense_day_count=250),
        records={"daily": [{"datetime": 1577934600}, {"datetime": 1609470600}],
                "monthly": [{}] * 12, "weekly": [{}],
                "60m": [{}], "30m": [{}], "15m": [{}], "5m": [{}], "3m": [{}], "1m": [{}]},
    )

    def fake_build_stock_import(*a, **kw):
        calls.setdefault("order", []).append(("build_stock_import", None))
        return fake_bundle

    async def fake_write_qmt_stock(dsn, stock, name, bundle, *, conn=None):
        calls.setdefault("order", []).append(("write_qmt_stock", None))
        assert bundle is fake_bundle
        assert conn is not None, "R9-F1：_amain_qmt 须把持锁的 conn 传给 write_qmt_stock"
        return {"monthly": 1, "weekly": 1, "daily": 1,
                "60m": 1, "30m": 1, "15m": 1, "5m": 1, "3m": 1, "1m": 1}

    monkeypatch.setattr(qmt_normalize, "parse_qmt_csv", fake_parse_qmt_csv)
    monkeypatch.setattr(qmt_ingest, "parse_export_log", fake_parse_export_log)
    monkeypatch.setattr(qmt_ingest, "build_stock_import", fake_build_stock_import)
    monkeypatch.setattr(import_csv, "write_qmt_stock", fake_write_qmt_stock)

    rc = import_csv.main(_qmt_argv(tmp_path))
    assert rc == 0

    order = calls["order"]
    kinds = [k for k, _ in order]
    def _idx(pred):
        return next(i for i, (k, q) in enumerate(order) if pred(k, q))
    i_global_lock = _idx(lambda k, q: k == "fetchval" and "pg_try_advisory_lock($1)" in q)
    i_stock_lock = _idx(lambda k, q: k == "fetchval" and "pg_try_advisory_lock($1,$2)" in q)
    i_global_unlock = _idx(lambda k, q: k == "fetchval" and "pg_advisory_unlock($1)" in q)
    i_stock_unlock = _idx(lambda k, q: k == "fetchval" and "pg_advisory_unlock($1,$2)" in q)
    i_parse = _idx(lambda k, q: k == "parse_qmt_csv")
    i_write = kinds.index("write_qmt_stock")
    # R10-F1：按股锁在**释放全局探测锁之前**就取到（hand-over-hand）→ i_stock_lock < i_global_unlock，
    # 消除 unlock-to-stock-lock 的 TOCTOU 窗口（sweep 靠全局锁启动）。R9-F1：按股锁持到
    # write 之后才放，整个 parse/装配/写窗口在锁内。
    assert i_global_lock < i_stock_lock < i_global_unlock < i_parse < i_write < i_stock_unlock, \
        f"顺序应为 全局探测锁→按股锁→放全局→parse→write→放按股，实际 {kinds}"


def test_qmt_rejects_when_per_stock_lock_held(tmp_path, monkeypatch, capsys):
    """R9-F1：全局 drain 探测通过、但该股按股锁已被 B2 占用（stock_session_lock_ok=False）→
    _amain_qmt 在 parse **之前**就干净返回 2、零解析/装配/写入。按股锁在 parse 前取，故一个
    在探测释放后才启动的 fresh sweep 抢到该股锁时，B1 让路而非用旧数据竞态写入。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls,
                                           global_lock_ok=True, stock_session_lock_ok=False)
    _write_qmt_csv_stub(tmp_path, label="1分钟K线")
    _write_qmt_csv_stub(tmp_path, label="日K线")
    (tmp_path / "export_log.csv").write_text("code,period\n")

    rc = import_csv.main(_qmt_argv(tmp_path))
    assert rc == 2
    order = calls.get("order", [])
    assert any(k == "fetchval" and "pg_try_advisory_lock($1,$2)" in q for k, q in order), \
        "应已尝试按股锁"
    assert not any(k == "fetchval" and "pg_advisory_unlock($1,$2)" in q for k, q in order), \
        "按股锁没拿到就不该有对应 unlock"
    assert calls.get("executemany", 0) == 0
    err = capsys.readouterr().err
    assert "000001.SZ" in err and ("B2" in err or "按股锁" in err)


def test_qmt_missing_export_log_entry_clean_failure(tmp_path, monkeypatch, capsys):
    """export_log 缺该股条目 → 必须是干净的非零返回 + 可读 reason，不是裸 KeyError/traceback
    （Task1 review 遗留的已知缺口）。build_stock_import 从未被调用——在装配前就被拦下。"""
    import qmt_ingest
    import qmt_normalize

    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    _write_qmt_csv_stub(tmp_path, label="1分钟K线")
    _write_qmt_csv_stub(tmp_path, label="日K线")
    (tmp_path / "export_log.csv").write_text("code,period\n")  # review-fix：文件须存在才能过新增的存在性检查

    monkeypatch.setattr(qmt_normalize, "parse_qmt_csv", lambda path, period: object())
    monkeypatch.setattr(qmt_ingest, "parse_export_log", lambda path: {})  # 空——两条都缺

    build_called = []
    monkeypatch.setattr(qmt_ingest, "build_stock_import",
                        lambda *a, **kw: build_called.append(1))

    rc = import_csv.main(_qmt_argv(tmp_path))  # 不应抛出——必须干净返回
    assert rc == 2
    assert build_called == [], "缺 export_log 条目应在装配前就被拦下"
    err = capsys.readouterr().err
    assert "000001.SZ" in err and "export_log" in err


def test_qmt_missing_export_log_file_clean_failure(tmp_path, monkeypatch, capsys):
    """export_log.csv 文件本身不存在（P3-D3「文件不存在 → 报错退出」）→ `_amain_qmt`
    须在调用 parse_export_log 之前就干净拒绝（rc=2 + stderr reason），而不是让
    pd.read_csv 抛裸 FileNotFoundError 冒穿。write_qmt_stock 绝不该被触及。"""
    import qmt_ingest
    import qmt_normalize

    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    _write_qmt_csv_stub(tmp_path, label="1分钟K线")
    _write_qmt_csv_stub(tmp_path, label="日K线")
    assert not (tmp_path / "export_log.csv").exists()

    monkeypatch.setattr(qmt_normalize, "parse_qmt_csv", lambda path, period: object())
    parse_export_log_called = []
    monkeypatch.setattr(qmt_ingest, "parse_export_log",
                        lambda path: parse_export_log_called.append(1))
    write_qmt_stock_called = []

    async def fake_write_qmt_stock(*a, **kw):
        write_qmt_stock_called.append(1)

    monkeypatch.setattr(import_csv, "write_qmt_stock", fake_write_qmt_stock)

    rc = import_csv.main(_qmt_argv(tmp_path))  # 不应抛出——必须干净返回
    assert rc == 2
    assert parse_export_log_called == [], "文件不存在应在调用 parse_export_log 之前就被拦下"
    assert write_qmt_stock_called == []
    err = capsys.readouterr().err
    assert "export_log" in err and "不存在" in err


def test_qmt_write_schema_drift_clean_failure(tmp_path, monkeypatch, capsys):
    """write_qmt_stock 抛 SchemaDriftError（目标库未跑 migration 0004：klines 价格列
    仍 DECIMAL 或 stock_coverage 表缺失）→ `--qmt` 分支须打印 reason 并干净返回 2，
    不是裸 traceback 冒穿。"""
    import qmt_ingest
    import qmt_normalize

    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    _write_qmt_csv_stub(tmp_path, label="1分钟K线")
    _write_qmt_csv_stub(tmp_path, label="日K线")
    (tmp_path / "export_log.csv").write_text("code,period,x\n")

    monkeypatch.setattr(qmt_normalize, "parse_qmt_csv", lambda path, period: object())
    monkeypatch.setattr(qmt_ingest, "parse_export_log",
                        lambda path: {("000001.SZ", "1m"): object(),
                                      ("000001.SZ", "daily"): object()})
    monkeypatch.setattr(qmt_ingest, "build_stock_import",
                        lambda *a, **kw: object())

    async def fake_write_qmt_stock(*a, **kw):
        raise SchemaDriftError("klines 价格列类型与预期不符：open=numeric(10,2)")

    monkeypatch.setattr(import_csv, "write_qmt_stock", fake_write_qmt_stock)

    rc = import_csv.main(_qmt_argv(tmp_path))  # 不应抛出——必须干净返回
    assert rc == 2
    err = capsys.readouterr().err
    assert "拒绝导入" in err and "klines 价格列类型" in err


def test_qmt_zero_byte_csv_clean_failure(tmp_path, monkeypatch, capsys):
    """R5-F1（CLI 端到端）：零字节 1m QMT CSV（中断的导出/拷贝）→ 真 parse_qmt_csv 在
    pd.read_csv 处抛 pandas EmptyDataError、已归一化为 QmtSchemaError → `_amain_qmt`
    干净返回 2、绝不裸 traceback 冒穿。parse_qmt_csv 不打桩（真跑）；write 绝不触及。"""
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    (tmp_path / "000001.SZ_平安_1分钟K线_前复权.csv").write_bytes(b"")   # 零字节：中断的导出
    _write_qmt_csv_stub(tmp_path, label="日K线")   # daily 须存在（glob 需恰好 1 个；1m 先失败故不解析到它）
    (tmp_path / "export_log.csv").write_text("code,period\n")   # 须存在以过存在性检查

    rc = import_csv.main(_qmt_argv(tmp_path))   # 不应抛出——裸 traceback 会让此调用抛异常
    assert rc == 2
    assert calls.get("executemany", 0) == 0
    err = capsys.readouterr().err
    assert "拒绝导入" in err


def test_no_import_cycle():
    """`import_csv` 绝不能顶层 import `qmt_ingest`（后者顶层反向 import 了前者的
    clean/compute_indicators/to_kline_records）——一旦引入会在此处循环崩溃
    （codex plan-R2 钉住的防回归 smoke 测）。"""
    import importlib
    importlib.import_module("import_csv")
    importlib.import_module("qmt_ingest")
    importlib.import_module("generate_training_sets")


def test_parse_qmt_csv_accepts_named_binary_stream_and_rejects_unnamed(tmp_path):
    import io
    from qmt_normalize import parse_qmt_csv

    fname = "000001.SZ_平安_日K线_前复权.csv"
    csv_bytes = (
        "time,open,high,low,close,volume,amount\n"
        "20240102,10.0,10.5,9.8,10.2,1000,10200.0\n"
    ).encode("utf-8")
    p = tmp_path / fname
    p.write_bytes(csv_bytes)

    from_path = parse_qmt_csv(p, "daily")
    stream = io.BytesIO(csv_bytes)
    stream.name = fname
    from_stream = parse_qmt_csv(stream, "daily")

    assert from_stream.code == from_path.code == "000001.SZ"
    assert from_stream.period == from_path.period == "daily"
    assert from_stream.df.equals(from_path.df)

    unnamed = io.BytesIO(csv_bytes)
    with pytest.raises(TypeError):
        parse_qmt_csv(unnamed, "daily")


# ===== QMT Plan 4c-S1 Task 2：import_qmt_stock 公共入口与 *at/O_NOFOLLOW 边界 =====

def _write_minimal_qmt_staging(
    root_dir: Path,
    *,
    stock: str = "000001.SZ",
    name: str = "平安",
    daily_ymd: str = "20240102",
    subdir: str = "nested",
) -> tuple[Path, Path, Path]:
    target_dir = root_dir / subdir if subdir else root_dir
    target_dir.mkdir(parents=True, exist_ok=True)
    f_1m = target_dir / f"{stock}_{name}_1分钟K线_前复权.csv"
    f_daily = target_dir / f"{stock}_{name}_日K线_前复权.csv"
    f_1m.write_text(
        "time,open,high,low,close,volume,amount\n"
        f"{daily_ymd}093100,10.0,10.2,9.9,10.1,100,1010.0\n",
        encoding="utf-8",
    )
    f_daily.write_text(
        "time,open,high,low,close,volume,amount\n"
        f"{daily_ymd},10.0,10.2,9.9,10.1,100,1010.0\n",
        encoding="utf-8",
    )
    log_path = root_dir / "export_log.csv"
    log_path.write_text(
        "code,period,status,rows,first_time,last_time\n"
        f"{stock},1m,ok,1,{daily_ymd}093100,{daily_ymd}093100\n"
        f"{stock},daily,ok,1,{daily_ymd},{daily_ymd}\n",
        encoding="utf-8",
    )
    return f_1m, f_daily, log_path


def _stub_ingest_and_write(monkeypatch, *, stock="000001.SZ", daily_epoch=1704153600):
    import datetime as _dt
    import types
    import qmt_ingest

    fake_bundle = types.SimpleNamespace(
        coverage=types.SimpleNamespace(
            start_date=_dt.date(2024, 1, 2),
            end_date=_dt.date(2024, 1, 2),
            dense_day_count=1,
        ),
        records={
            "daily": [{"datetime": daily_epoch}],
            "monthly": [{}] * 12,
            "weekly": [{}],
            "60m": [{}],
            "30m": [{}],
            "15m": [{}],
            "5m": [{}],
            "3m": [{}],
            "1m": [{}],
        },
    )
    seen: dict = {}

    def fake_build_stock_import(s1, sd, *, stock_code, stock_name, entry_1m, entry_daily):
        seen["s1"] = s1
        seen["sd"] = sd
        seen["stock_name"] = stock_name
        seen["entry_1m"] = entry_1m
        seen["entry_daily"] = entry_daily
        return fake_bundle

    async def fake_write_qmt_stock(dsn, sc, sn, bundle, *, conn=None):
        seen["write_conn"] = conn
        seen["write_dsn"] = dsn
        return {
            p: len(bundle.records[p])
            for p in ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")
        }

    monkeypatch.setattr(qmt_ingest, "build_stock_import", fake_build_stock_import)
    monkeypatch.setattr(import_csv, "write_qmt_stock", fake_write_qmt_stock)
    return fake_bundle, seen


def test_import_qmt_stock_returns_import_result_with_pinned_and_default_fd(tmp_path, monkeypatch):
    import os
    from import_csv import ImportResult, import_qmt_stock
    from qmt_fsroot import open_root

    _write_minimal_qmt_staging(tmp_path)
    fake_bundle, seen = _stub_ingest_and_write(monkeypatch)
    sentinel_conn = object()

    before_fds = len(os.listdir("/dev/fd"))
    res_default = asyncio.run(import_qmt_stock(
        sentinel_conn,
        staging_dir=tmp_path,
        stock_code="000001.SZ",
        export_log_path=tmp_path / "export_log.csv",
    ))
    assert len(os.listdir("/dev/fd")) == before_fds
    assert isinstance(res_default, ImportResult)
    assert res_default.counts == {p: len(fake_bundle.records[p]) for p in fake_bundle.records}
    assert res_default.coverage is fake_bundle.coverage
    assert res_default.stock_name == "平安"
    assert seen["write_conn"] is sentinel_conn

    pinned_fd = open_root(str(tmp_path))
    try:
        res_pinned = asyncio.run(import_qmt_stock(
            sentinel_conn,
            staging_dir=tmp_path,
            stock_code="000001.SZ",
            export_log_path=tmp_path / "export_log.csv",
            staging_dir_fd=pinned_fd,
        ))
        assert os.fstat(pinned_fd).st_ino == tmp_path.stat().st_ino
        assert res_pinned == res_default
    finally:
        os.close(pinned_fd)


def test_import_qmt_stock_pinned_fd_survives_staging_dir_rename(tmp_path, monkeypatch):
    import datetime as _dt
    import os
    from import_csv import import_qmt_stock
    from qmt_fsroot import open_root

    real_dir = tmp_path / "staging"
    moved_dir = tmp_path / "staging_moved"
    _write_minimal_qmt_staging(real_dir, name="原目录", daily_ymd="20240102")

    pinned_fd = open_root(str(real_dir))
    try:
        real_dir.rename(moved_dir)
        # 在原路径放一个内容完全不同的诱饵目录，验证调用不会按路径重开
        _write_minimal_qmt_staging(real_dir, name="诱饵目录", daily_ymd="20240103")

        _, seen = _stub_ingest_and_write(monkeypatch)
        res = asyncio.run(import_qmt_stock(
            object(),
            staging_dir=real_dir,
            stock_code="000001.SZ",
            export_log_path=real_dir / "export_log.csv",
            staging_dir_fd=pinned_fd,
        ))
        assert res.stock_name == "原目录"
        expected_ts = int(
            _dt.datetime(2024, 1, 2, tzinfo=_dt.timezone(_dt.timedelta(hours=8))).timestamp()
        )
        assert int(seen["sd"].df["datetime"].iloc[0]) == expected_ts
        assert seen["entry_daily"].first_time == expected_ts
    finally:
        os.close(pinned_fd)


@pytest.mark.parametrize("kind", ["subdir_symlink", "dangling_symlink", "leaf_csv_symlink", "export_log_symlink"])
def test_import_qmt_stock_rejects_symlinked_subdir_and_dangling_symlink(tmp_path, monkeypatch, kind):
    from import_csv import import_qmt_stock
    from qmt_fsroot import PathEscapeError

    stg = tmp_path / "stg"
    outside = tmp_path / "outside"
    outside.mkdir()
    _write_minimal_qmt_staging(stg, subdir="")
    _stub_ingest_and_write(monkeypatch)

    if kind == "subdir_symlink":
        ext_sub = outside / "ext_sub"
        ext_sub.mkdir()
        (ext_sub / "000001.SZ_平安_1分钟K线_前复权.csv").write_text(
            "time,open,high,low,close,volume,amount\n", encoding="utf-8"
        )
        (stg / "link_sub").symlink_to(ext_sub, target_is_directory=True)
    elif kind == "dangling_symlink":
        (stg / "dangling").symlink_to(outside / "does_not_exist")
    elif kind == "leaf_csv_symlink":
        f_1m = stg / "000001.SZ_平安_1分钟K线_前复权.csv"
        ext_csv = outside / "real_1m.csv"
        f_1m.replace(ext_csv)
        f_1m.symlink_to(ext_csv)
    elif kind == "export_log_symlink":
        log = stg / "export_log.csv"
        ext_log = outside / "real_log.csv"
        log.replace(ext_log)
        log.symlink_to(ext_log)

    with pytest.raises(PathEscapeError):
        asyncio.run(import_qmt_stock(
            object(),
            staging_dir=stg,
            stock_code="000001.SZ",
            export_log_path=stg / "export_log.csv",
        ))


def test_import_qmt_stock_export_log_escape_and_cli_external_path(tmp_path, monkeypatch):
    import os
    from import_csv import import_qmt_stock
    from qmt_fsroot import PathDisciplineError, PathEscapeError, open_root

    stg = tmp_path / "stg"
    outside = tmp_path / "outside"
    outside.mkdir()
    _write_minimal_qmt_staging(stg)
    ext_log = outside / "custom_log.csv"
    ext_log.write_text((stg / "export_log.csv").read_text(encoding="utf-8"), encoding="utf-8")
    _stub_ingest_and_write(monkeypatch)

    pinned_fd = open_root(str(stg))
    try:
        with pytest.raises(PathDisciplineError):
            asyncio.run(import_qmt_stock(
                object(),
                staging_dir=stg,
                stock_code="000001.SZ",
                export_log_path=ext_log,
                staging_dir_fd=pinned_fd,
            ))
        with pytest.raises(PathDisciplineError):
            asyncio.run(import_qmt_stock(
                object(),
                staging_dir=stg,
                stock_code="000001.SZ",
                export_log_path=stg / ".." / "outside" / "custom_log.csv",
                staging_dir_fd=pinned_fd,
            ))
        res_rel = asyncio.run(import_qmt_stock(
            object(),
            staging_dir=stg,
            stock_code="000001.SZ",
            export_log_path=Path("export_log.csv"),
            staging_dir_fd=pinned_fd,
        ))
        assert res_rel.stock_name == "平安"
    finally:
        os.close(pinned_fd)

    # CLI 缺省 fd 模式下允许外部绝对路径，但外部父目录不得含符号链接
    res_ext = asyncio.run(import_qmt_stock(
        object(),
        staging_dir=stg,
        stock_code="000001.SZ",
        export_log_path=ext_log,
    ))
    assert res_ext.stock_name == "平安"

    sym_parent = tmp_path / "sym_outside"
    sym_parent.symlink_to(outside, target_is_directory=True)
    with pytest.raises(PathEscapeError):
        asyncio.run(import_qmt_stock(
            object(),
            staging_dir=stg,
            stock_code="000001.SZ",
            export_log_path=sym_parent / "custom_log.csv",
        ))


@pytest.mark.parametrize("target_kind", ["export_log", "csv_1m"])
def test_import_qmt_stock_rejects_fifo_and_non_regular_files(tmp_path, monkeypatch, target_kind):
    import os
    import subprocess
    import sys
    from import_csv import import_qmt_stock
    from qmt_fsroot import NotARegularFileError

    f_1m, _f_daily, log_path = _write_minimal_qmt_staging(tmp_path, subdir="")
    _stub_ingest_and_write(monkeypatch)
    target = log_path if target_kind == "export_log" else f_1m
    target.unlink()
    os.mkfifo(target)

    # 先用带 5 秒超时的子进程验证非阻塞拒绝（防止 O_NONBLOCK 回归把整个 pytest 挂死）
    probe_code = (
        "import asyncio, pathlib, import_csv\n"
        "from qmt_fsroot import NotARegularFileError\n"
        f"stg = pathlib.Path({str(tmp_path)!r})\n"
        f"logp = pathlib.Path({str(log_path)!r})\n"
        "try:\n"
        "    asyncio.run(import_csv.import_qmt_stock(object(), staging_dir=stg, "
        "stock_code='000001.SZ', export_log_path=logp))\n"
        "except NotARegularFileError:\n"
        "    print('FIFO_REJECTED_NONBLOCK')\n"
    )
    proc = subprocess.run(
        [sys.executable, "-c", probe_code],
        cwd=str(Path(__file__).resolve().parent.parent),
        capture_output=True,
        text=True,
        timeout=5,
    )
    assert proc.returncode == 0 and "FIFO_REJECTED_NONBLOCK" in proc.stdout, proc.stderr

    before_fds = len(os.listdir("/dev/fd"))
    with pytest.raises(NotARegularFileError):
        asyncio.run(import_qmt_stock(
            object(),
            staging_dir=tmp_path,
            stock_code="000001.SZ",
            export_log_path=log_path,
        ))
    assert len(os.listdir("/dev/fd")) == before_fds


def test_open_regular_stream_pins_nested_parent_before_probe(tmp_path, monkeypatch):
    import os
    import socket
    from qmt_fsroot import NotARegularFileError, PathEscapeError, open_root

    seen_probe_names: list[str] = []
    real_probe = import_csv.open_regular_probe

    def spy_probe(dir_fd, name, *, flags, mode=0o600):
        seen_probe_names.append(name)
        return real_probe(dir_fd, name, flags=flags, mode=mode)

    monkeypatch.setattr(import_csv, "open_regular_probe", spy_probe)
    nested = tmp_path / "a" / "b"
    nested.mkdir(parents=True)
    f = nested / "leaf.csv"
    f.write_text("x\n", encoding="utf-8")

    root_fd = open_root(str(tmp_path))
    try:
        with import_csv._open_regular_stream(root_fd, "a/b/leaf.csv", basename="leaf.csv") as st:
            assert st.name == "leaf.csv"
            assert st.read() == b"x\n"
        assert seen_probe_names == ["leaf.csv"]  # 只传单分量basename，绝不传多层 relpath

        # 嵌套目录下放 Unix socket：parent_fd_under 走后 open_regular_probe 仍正确报 NotARegularFileError
        # macOS AF_UNIX 路径上限 ~104 字节，切到 nested 下用相对名 bind
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            old_cwd = os.getcwd()
            os.chdir(nested)
            try:
                srv.bind("sock.csv")
            finally:
                os.chdir(old_cwd)
            with pytest.raises(NotARegularFileError):
                with import_csv._open_regular_stream(root_fd, "a/b/sock.csv", basename="sock.csv"):
                    pass
        finally:
            srv.close()

        # 中间目录换成符号链接时，parent_fd_under 在进入 probe 前即拒为 PathEscapeError
        outside = tmp_path / "outside"
        outside.mkdir()
        (outside / "sock.csv").write_text("ext\n", encoding="utf-8")
        (tmp_path / "sym_a").symlink_to(outside, target_is_directory=True)
        seen_probe_names.clear()
        with pytest.raises(PathEscapeError):
            with import_csv._open_regular_stream(root_fd, "sym_a/sock.csv", basename="sock.csv"):
                pass
        assert seen_probe_names == []
    finally:
        os.close(root_fd)


@pytest.mark.parametrize("exc_kind", [
    "QmtIngestRejected",
    InvalidImportBundleError,
    ImportBusyError,
    ReimportBlockedError,
    LegacyImportBlockedError,
    SchemaDriftError,
])
def test_import_qmt_stock_preserves_domain_exceptions_and_closes_owned_fd(tmp_path, monkeypatch, exc_kind):
    import os
    import qmt_ingest
    from import_csv import import_qmt_stock
    from qmt_normalize import QmtSchemaError

    _write_minimal_qmt_staging(tmp_path)
    exc_cls = qmt_ingest.QmtIngestRejected if exc_kind == "QmtIngestRejected" else exc_kind

    for target_exc in (exc_cls("boom"), QmtSchemaError("schema boom")):
        def _boom(*a, **kw):
            raise target_exc

        monkeypatch.setattr(qmt_ingest, "build_stock_import", _boom)
        before_fds = len(os.listdir("/dev/fd"))
        with pytest.raises(type(target_exc)) as ei:
            asyncio.run(import_qmt_stock(
                object(),
                staging_dir=tmp_path,
                stock_code="000001.SZ",
                export_log_path=tmp_path / "export_log.csv",
            ))
        assert ei.value is target_exc
        assert len(os.listdir("/dev/fd")) == before_fds


def test_amain_qmt_import_is_thin_shell_calling_import_qmt_stock(tmp_path, monkeypatch, capsys):
    import datetime as _dt
    import types
    from import_csv import ImportResult
    from qmt_fsroot import PathEscapeError

    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)

    captured: dict = {}

    async def spy_import_qmt_stock(conn, *, staging_dir, stock_code, export_log_path, staging_dir_fd=None):
        captured["conn"] = conn
        captured["staging_dir"] = staging_dir
        captured["stock_code"] = stock_code
        captured["export_log_path"] = export_log_path
        captured["staging_dir_fd"] = staging_dir_fd
        return ImportResult(
            counts={"monthly": 12, "weekly": 1, "daily": 1,
                    "60m": 1, "30m": 1, "15m": 1, "5m": 1, "3m": 1, "1m": 1},
            coverage=types.SimpleNamespace(
                start_date=_dt.date(2020, 1, 1),
                end_date=_dt.date(2020, 12, 31),
                dense_day_count=250,
            ),
            stock_name="平安",
            daily_first_date=_dt.date(2020, 1, 2),
            daily_last_date=_dt.date(2020, 12, 31),
            month_count=12,
        )

    monkeypatch.setattr(import_csv, "import_qmt_stock", spy_import_qmt_stock)
    rc = import_csv.main(_qmt_argv(tmp_path))
    assert rc == 0
    assert captured["staging_dir"] == tmp_path
    assert captured["stock_code"] == "000001.SZ"
    assert captured["export_log_path"] == tmp_path / "export_log.csv"
    assert captured["staging_dir_fd"] is None

    out = capsys.readouterr().out
    assert "[B1] period=monthly rows=12" in out
    assert "[B1] dense 1m 覆盖：2020-01-01 ~ 2020-12-31（dense_day_count=250）" in out
    assert "[B1] 日线：2020-01-02 ~ 2020-12-31，月边界数=12" in out
    assert "[B1] 000001.SZ QMT 导入完成" in out

    # 故意收紧（R75-F2）：符号链接 --input 走真实 import_qmt_stock 应返回 rc=2 并打印拒绝原因
    monkeypatch.undo()
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    real_in = tmp_path / "real_in"
    _write_minimal_qmt_staging(real_in)
    sym_in = tmp_path / "sym_in"
    sym_in.symlink_to(real_in, target_is_directory=True)
    rc_sym = import_csv.main(_qmt_argv(sym_in))
    assert rc_sym == 2
    err_sym = capsys.readouterr().err
    assert "拒绝导入" in err_sym and "普通目录" in err_sym


def test_amain_qmt_relative_input_and_relative_export_log(tmp_path, monkeypatch):
    calls: dict = {}
    _install_fake_asyncpg_for_schema_check(monkeypatch, data_type="double precision", calls=calls)
    _stub_ingest_and_write(monkeypatch)

    stg = tmp_path / "staging"
    _write_minimal_qmt_staging(stg)
    sub_log = stg / "logs" / "inner.csv"
    sub_log.parent.mkdir()
    sub_log.write_text((stg / "export_log.csv").read_text(encoding="utf-8"), encoding="utf-8")

    ext_dir = tmp_path / "ext"
    ext_dir.mkdir()
    ext_log = ext_dir / "outer.csv"
    ext_log.write_text((stg / "export_log.csv").read_text(encoding="utf-8"), encoding="utf-8")

    monkeypatch.chdir(tmp_path)

    # 1) 相对 --input + 缺省 export_log
    assert import_csv.main(["--input", "staging", "--stock", "000001.SZ", "--dsn", "postgres://x", "--qmt"]) == 0
    # 2) 相对 --input + 相对内嵌 --export-log
    assert import_csv.main([
        "--input", "staging", "--stock", "000001.SZ", "--dsn", "postgres://x", "--qmt",
        "--export-log", "staging/logs/inner.csv",
    ]) == 0
    # 3) 相对 --input + 相对外部 --export-log
    assert import_csv.main([
        "--input", "staging", "--stock", "000001.SZ", "--dsn", "postgres://x", "--qmt",
        "--export-log", "ext/outer.csv",
    ]) == 0
    # 4) 相对 --input 若指向符号链接仍必须拒绝
    (tmp_path / "sym_stg").symlink_to(stg, target_is_directory=True)
    assert import_csv.main([
        "--input", "sym_stg", "--stock", "000001.SZ", "--dsn", "postgres://x", "--qmt",
    ]) == 2


def test_import_csv_reexports_kline_transform_and_breaks_cycle():
    import ast
    import kline_transform

    assert import_csv.REQUIRED_COLUMNS is kline_transform.REQUIRED_COLUMNS
    assert import_csv.CsvSchemaError is kline_transform.CsvSchemaError
    assert import_csv.clean is kline_transform.clean
    assert import_csv.compute_indicators is kline_transform.compute_indicators
    assert import_csv.to_kline_records is kline_transform.to_kline_records

    backend_dir = Path(__file__).resolve().parent.parent
    local_mods = {p.stem for p in backend_dir.glob("*.py")}

    def _imported_tops(py_path: Path) -> set[str]:
        tree = ast.parse(py_path.read_text(encoding="utf-8"))
        tops: set[str] = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                tops.update(a.name.split(".")[0] for a in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                tops.add(node.module.split(".")[0])
        return tops

    ingest_imports = _imported_tops(backend_dir / "qmt_ingest.py")
    assert "import_csv" not in ingest_imports
    assert "kline_transform" in ingest_imports

    kt_imports = _imported_tops(backend_dir / "kline_transform.py")
    assert kt_imports & local_mods == set()


def test_register_training_set_then_write_qmt_stock_blocked_under_shadow_search_path(
    valid_bundle, tmp_path, monkeypatch
):
    """search_path=shadow,public 下：B2 登记至 public.training_sets 后，write_qmt_stock 必在同一表命中 ReimportBlockedError 且零源表写入。"""
    import re
    import sys
    import types
    import generate_training_sets as gts_mod

    fake_asyncpg = types.ModuleType("asyncpg")

    async def _connect_should_not_be_called(dsn):
        raise AssertionError("传入 conn 时不应调用 asyncpg.connect")

    fake_asyncpg.connect = _connect_should_not_be_called
    monkeypatch.setitem(sys.modules, "asyncpg", fake_asyncpg)

    class _Tx:
        async def __aenter__(self):
            return None

        async def __aexit__(self, *args):
            return False

    class _ShadowSearchPathConn:
        def __init__(self) -> None:
            self.schemas: dict[str, list[str]] = {"shadow": [], "public": []}
            self.klines_deletes = 0
            self.klines_inserts = 0
            self.coverage_upserts = 0

        def transaction(self):
            return _Tx()

        def _target_schema(self, query: str) -> str:
            if "public.training_sets" in query:
                return "public"
            if re.search(r"(?<!\.)\btraining_sets\b", query):
                # Under search_path=shadow,public, unqualified training_sets resolves to shadow
                return "shadow"
            raise AssertionError(f"Unexpected query target: {query}")

        async def fetch(self, query: str, *args):
            if "information_schema.columns" in query or "pg_attribute" in query:
                return [{"column_name": c, "data_type": "double precision"}
                        for c in ("open", "high", "low", "close")]
            raise AssertionError(f"Unexpected fetch: {query}")

        async def fetchval(self, query: str, *args):
            if "pg_try_advisory_xact_lock" in query:
                return True
            if "to_regclass('stock_coverage')" in query:
                return "stock_coverage"
            if "INSERT INTO" in query and "training_sets" in query:
                schema = self._target_schema(query)
                self.schemas[schema].append(str(args[0]))
                return 1
            if "SELECT 1 FROM" in query and "training_sets" in query:
                schema = self._target_schema(query)
                return 1 if str(args[0]) in self.schemas[schema] else None
            raise AssertionError(f"Unexpected fetchval: {query}")

        async def execute(self, query: str, *args):
            if "LOCK TABLE" in query:
                return "LOCK TABLE"
            if "DELETE FROM klines" in query:
                self.klines_deletes += 1
            elif "INSERT INTO stock_coverage" in query:
                self.coverage_upserts += 1
            return "OK"

        async def executemany(self, query: str, args_seq):
            self.klines_inserts += len(list(args_seq))

    conn = _ShadowSearchPathConn()
    gts = gts_mod.GeneratedTrainingSet(
        path=tmp_path / "000001.SZ_1756656000.zip",
        content_hash="d05c7a27",
        stock_code="000001.SZ",
        stock_name="平安",
        start_datetime=1756656000,
        end_datetime=1777996799,
        schema_version=gts_mod.SCHEMA_VERSION,
    )
    reg_id = asyncio.run(gts_mod._register_training_set(conn, gts))
    assert reg_id == 1
    assert conn.schemas["public"] == ["000001.SZ"]
    assert conn.schemas["shadow"] == []

    with pytest.raises(ReimportBlockedError):
        asyncio.run(write_qmt_stock("postgres://unused", "000001.SZ", "平安", valid_bundle, conn=conn))
    assert conn.klines_deletes == 0
    assert conn.klines_inserts == 0
    assert conn.coverage_upserts == 0
    assert conn.schemas["shadow"] == []
