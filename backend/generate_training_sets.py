# backend/generate_training_sets.py
# Spec: kline_trainer_modules_v1.4.md §四 B2 (L725-753) + M0.1 CRC32 (L163-219)
#       + kline_trainer_plan_v1.5.md §8.3 (L1097-1144) + 训练组 SQLite DDL §3.2
#       + backend/sql/training_set_schema_v1.sql（本 PR 只读不改）
#
# 双层（D1）：纯装配层（crc32_hex / compute_after_end / select_period_window /
#   eligible_start_indices / select_valid_window / per_day_intraday_complete /
#   build_training_windows / assign_global_indices / build_training_set_sqlite /
#   zip_and_hash）host pytest 全测、不碰 PostgreSQL；旧未门控 assemble_training_set 已
#   fail-closed 停用（codex PF1-R10-F1，重接 build_training_windows 留 Plan 2）；
#   薄 asyncpg PG 壳 + CLI 在同文件下半（Task 2，D13，CI 不单测，B3/NAS scope）。
#
# 决议：
# - D2 最小周期 = 3m，global_index 仅赋 3m（其它 NULL）
# - D3 content_hash = format(zlib.crc32(zip_file_bytes) & 0xFFFFFFFF, '08x')（8 字符小写；modules L750 字面）
# - D4 end_global_index = bisect_right(3m_dts, period_end(本根 datetime, 周期)) - 1，clamp[0,N-1]
#      （spec 2026-09-01 §2.2；⛔ 旧表述「[open,下一open) 上界」已作废，见 §1.1）
# - D5 起始 idx ∈ [30, len-9]，rng 可注入；月线<39 → GenerateSkipException
# - D6 before=min(pivot,cap)（monthly=ALL），after=[start, after_end]；per-period before≥30 & after≥1 硬校验
# - D8 SQLite 逐字 training_set_schema_v1.sql；numpy→python int/float，NaN→None
from __future__ import annotations

import calendar
import contextlib
import datetime as _dt
import json
import os
import random
import sqlite3
import stat
import sys
import tempfile
import unicodedata
import zipfile
import zlib
from bisect import bisect_left, bisect_right
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Optional, Sequence

import pandas as pd

from qmt_fsroot import (
    CloseFd,
    PathDisciplineError,
    close_fd_or_note,
    fsync_dir,
    open_root,
    split_relative_components,
)
from qmt_normalize import is_valid_stock_code, trading_date
from qmt_normalize import _SH as _SHANGHAI      # ⭐ 刻意复用私有常量而非另建一个 ZoneInfo：
                                                #    本片的整个主题就是「不要写第二份」，
                                                #    tz 对象的单一真相在 qmt_normalize。
from qmt_resample import period_boundaries

from app.training_set_paths import (
    InvalidTrainingSetPathError,
    validate_relative_file_path,
)

SCHEMA_VERSION = 3
MIN_PERIOD = "1m"
# 训练组包含的周期（v3；最细=1m，9 周期）
PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")
# 各周期"起始前"取根数上限；None = 全取（monthly）
# Plan 2b：generate_one_training_set 作 build_training_windows(..., before_caps=PERIOD_BEFORE_CAP) 传入。
PERIOD_BEFORE_CAP = {
    "monthly": None,
    "weekly": 120,
    "daily": 150,
    "60m": 150,
    "30m": 150,
    "15m": 150,
    "5m": 150,
    "3m": 150,
    "1m": 150,
}

# B2 生成互斥锁 key（codex PF2-R5-F2；与 scheduler_main.SCHEDULER_LOCK_KEY 刻意不同——
# 复用那把会让运行中的 CLI 把 B4 守护进程挡在启动之外）。CLI 与 B4 sweep 两条
# 调用 B2 的路径都必须先拿到它，杜绝同一 (stock_code,start) 被两个 writer 同时产出。
B2_GENERATION_LOCK_KEY = 0x42345CEE

# 与 B2_GENERATION_LOCK_KEY 刻意不同（同用会让 B1 导入把 B2 挡在启动外）。
IMPORT_GEN_LOCK_KEY = 0x42345CF0


def _week_end_date(open_epoch: int) -> _dt.date:
    """该周的周日（Asia/Shanghai 交易日历）。

    ⭐ 单一真相：`select_period_window` 的 weekly 过滤与 `period_end(weekly)` **共用本函数**
    —— 两处各写一份正是本次整个缺陷的成因（spec §1.4 / §3.1）。
    ⛔ **不得用 `isocalendar()` 的周数反推**：`date(2024,12,30).isocalendar()` 的 ISO 年是
    **2025**，任何以 `(iso_year, iso_week)` 为键的写法都会在跨年周出错。实现一律 `6 - weekday()`。
    """
    d = trading_date(open_epoch)
    return d + _dt.timedelta(days=(6 - d.weekday()))


# 周期 → datetime 标注约定（v3 spec）。⛔ 显式常量表，不得用「周期名里有没有 m」之类的字符串把戏。
CLOSE_LABELLED_PERIODS = frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})
_CLOSE_LABELLED = CLOSE_LABELLED_PERIODS


def period_end(datetime_epoch: int, period: str) -> int:
    """spec §2.2 / v3：这根 K 线所属【日历周期】的**结束时刻**（Unix 秒）。

    - **收盘标注**（`1m` / `3m` / `5m` / `15m` / `30m` / `60m`）：`datetime` 本身就是收盘时刻 ⇒ 原样返回；
    - **开盘侧标注**（`daily` / `weekly` / `monthly`）：返回该日历周期的最后一秒。

    时区一律 tz 数据库的 `Asia/Shanghai`（⛔ 不得写固定 `+08:00`）。
    ⚠️ 当前数据下两种写法结果完全相同（1991 年及更早的夏令时区间全在 1m 轴起点之前、
    一律 clamp 到 0）⇒ **没有任何测试能抓住这个差异**，故只写进规矩、不设守卫。

    ⛔ **开盘侧不得退化成「下一根 − 1」**：那些序列**允许有洞**（spec §1.3 —— `select_period_window`
    会故意删掉跨训练起点 / 跨 `after_end` 的那根周线），洞前那根会被判成「在洞里某个时刻才完成」。
    """
    if period in _CLOSE_LABELLED:
        return int(datetime_epoch)
    d = trading_date(datetime_epoch)
    if period == "daily":
        last = d
    elif period == "weekly":
        last = _week_end_date(datetime_epoch)
    elif period == "monthly":
        last = _dt.date(d.year, d.month, calendar.monthrange(d.year, d.month)[1])
    else:
        raise ValueError(f"period_end: 未知周期 {period!r}（认识的只有 {sorted(_CLOSE_LABELLED)} "
                         f"+ daily/weekly/monthly）")
    return int(_dt.datetime(last.year, last.month, last.day, 23, 59, 59,
                            tzinfo=_SHANGHAI).timestamp())


def stock_lock_key(stock_code: str) -> int:
    """按股 advisory lock 的第二参数：crc32 落 int4 正区间。
    碰撞只影响并发度、不影响正确性（B1 import 侧也 import 本函数，保证两端同一把 key）。"""
    return zlib.crc32(stock_code.encode("utf-8")) & 0x7FFFFFFF


class GenerateSkipException(Exception):
    """月线不足 / "之后" 窗口为空 / 起始点冲突 → 跳过重选（modules L737）。"""


@dataclass
class GeneratedTrainingSet:
    path: Path                 # zip 文件路径
    content_hash: str          # zip 文件 CRC32 8 字符小写十六进制（D3）
    stock_code: str
    stock_name: str
    start_datetime: int
    end_datetime: int
    schema_version: int = SCHEMA_VERSION

    @property
    def rel_file_path(self) -> str:
        return validate_relative_file_path(self.path.name)


def crc32_hex(data: bytes) -> str:
    """D3：zip 字节 CRC32 → 8 字符小写十六进制（modules v1.3 L750 字面公式）。"""
    return format(zlib.crc32(data) & 0xFFFFFFFF, "08x")


def select_period_window(bars: pd.DataFrame, start_datetime: int, before_cap: Optional[int],
                         after_end: int, period: str, month_boundaries=None) -> pd.DataFrame:
    """D6：单周期窗口 = 起始前 min(pivot, cap) 根 + datetime∈[start, after_end] 的所有根。
    bars 须按 datetime 升序。**两侧周期边界校验**（codex PF1-R5）：weekly 额外——
    after 排除周末 > after_end 的 trailing 跨月周；before 排除周末 >= start 的跨 start 周
    （其含 post-start 数据，作 before-context 会 lookahead）。月/日与边界天然对齐无 straddle。"""
    b = bars.sort_values("datetime").reset_index(drop=True)
    dts = b["datetime"].tolist()
    pivot = bisect_left(dts, start_datetime)               # 第一根 datetime >= start 的下标
    before_count = pivot if before_cap is None else min(pivot, before_cap)
    before = b.iloc[pivot - before_count: pivot]
    after = b[(b["datetime"] >= start_datetime) & (b["datetime"] <= after_end)]

    if period == "weekly":
        ae_date = trading_date(after_end)
        st_date = trading_date(start_datetime)
        after = after[after["datetime"].map(lambda e: _week_end_date(e) <= ae_date)]   # trailing 跨月周
        before = before[before["datetime"].map(lambda e: _week_end_date(e) < st_date)] # PF1-R5: 跨 start 周不作 before-context

    return pd.concat([before, after]).reset_index(drop=True)


def compute_after_end(month_boundaries: list[int], start_idx: int, months: int = 8) -> int:
    """第 (start_idx+months) 月边界 open − 1 秒 = 第 `months` 个完整前向月月末（调用方保证
    start_idx+months < len）。`months` 默认 8（生产）；单测可传小值缩小 fixture。"""
    return int(month_boundaries[start_idx + months]) - 1


def eligible_start_indices(month_boundaries, rng, *, dense_dates, trading_dates,
                           months: int = 8, dropped=frozenset()) -> list:
    """全部 dense 覆盖的候选起点下标（随机序），供 bounded retry（codex PF1-F2/PF1-R3-F2）：
    按**交易日历**遍历——[start..after_end] 内该股每个交易日（∈ trading_dates）都 ∈ dense_dates；
    周末/假期不在 trading_dates、不误拒。

    `dropped`（codex R5-F2）：coverage 权威的 dropped_1m_dates，须作**独立于 trading_dates**
    的阻断器。`trading_dates` 是从现存 daily klines 反推的——若某 dropped 日的 daily 行也
    缺失（B1 半途导入 / 行丢失），它就不在 trading_dates，也就不在下面 `window_trading` 的
    遍历里，上面按交易日历逐日核对 dense 的检查对它完全失明；`dense_day_count` 交叉校验
    （PF2-R6-F1）在这个场景里同样测不出来——两边都从现存 daily 反推，缺失的那天在两个算式
    里同步消失，天数照样对得上。故这里直接用候选窗口的日历区间 `[d0,d1]` 与 dropped 集合
    求交，不依赖该日是否还在 trading_dates 里。"""
    n = len(month_boundaries)
    if n < 31 + months:
        raise GenerateSkipException(f"月边界仅 {n}，不足 {31 + months}")
    lo, hi = 30, n - 1 - months
    candidates = list(range(lo, hi + 1))
    rng.shuffle(candidates)                       # random.Random.shuffle
    out = []
    for idx in candidates:
        d0 = trading_date(int(month_boundaries[idx]))
        d1 = trading_date(compute_after_end(month_boundaries, idx, months))
        if any(d0 <= dd <= d1 for dd in dropped):     # 独立阻断：不靠 trading_dates 代劳
            continue
        window_trading = [d for d in trading_dates if d0 <= d <= d1]   # 按交易日历、非日历日
        if window_trading and all(d in dense_dates for d in window_trading):
            out.append(idx)
    return out


def select_valid_window(month_boundaries, rng, *, dense_dates, trading_dates,
                        try_assemble, max_retries: int = 8, months: int = 8,
                        exclude_starts=frozenset(), dropped=frozenset()):
    """bounded candidate retry（codex R12-F2/PF1-R3-F2）：逐 eligible 候选调 try_assemble(start)；
    首个不抛的返回 (start, 其返回值)；抛 GenerateSkipException → 试下一个；穷尽 → skip。

    `exclude_starts`（Plan 2b）：已登记的 start_datetime（uq_stock_start）。**必须在切
    `cands[:max_retries]` 之前过滤**——若放进循环再拒，每个被排除者会吃掉一个重试名额，
    股票累积训练组后 shuffle 把已登记的排前面，就会明明还有可用起点却整股被跳过、
    且非确定性（B4 库存莫名欠产）。codex PF2-R1-F2。

    `dropped`（codex R5-F2）：透传给 `eligible_start_indices` 作独立阻断器，见其 docstring。"""
    cands = eligible_start_indices(month_boundaries, rng, dense_dates=dense_dates,
                                   trading_dates=trading_dates, months=months, dropped=dropped)
    if exclude_starts:
        cands = [i for i in cands if int(month_boundaries[i]) not in exclude_starts]
    for idx in cands[:max_retries]:
        start = int(month_boundaries[idx])
        try:
            return start, try_assemble(start)
        except GenerateSkipException:
            continue
    raise GenerateSkipException("bounded retry 穷尽：无通过的候选起点")


INTRADAY_EXPECTED = {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}
_INTRADAY_EXPECTED = INTRADAY_EXPECTED


def build_training_windows(period_bars, month_boundaries, rng, *, dense_dates, trading_dates,
                           before_caps, months: int = 8, intraday_expected=None,
                           before_min: int = 30, max_retries: int = 8,
                           exclude_starts=frozenset(), dropped=frozenset()):
    """**生产纯入口（codex PF1-R6-F2）**：组合 compute_after_end / select_period_window(两侧周边界) /
    D6 per-period before-after / D9 per_day 硬门 + bounded retry。返回 `(start_datetime, windows)`。
    **Plan 2 的 `generate_one_training_set` 必须调本入口**（而非旧 select_start_index/monthly_after_end），
    再做 SQLite/zip/register/起点唯一性。gate 参数（`months`/`intraday_expected`/`before_min`）可调以便端到端单测。

    `exclude_starts` 透传给 `select_valid_window`（uq_stock_start → **候选资格**，
    在重试预算之前过滤；**不要**改成在 `_try` 里拒，那会吃掉重试名额，见该函数 docstring）。

    `dropped`（codex R5-F2）：透传给 `select_valid_window` → `eligible_start_indices`
    作独立阻断器，见其 docstring。"""
    idx_of = {int(b): i for i, b in enumerate(month_boundaries)}

    def _try(start):
        idx = idx_of[int(start)]
        after_end = compute_after_end(month_boundaries, idx, months)
        windows = {p: select_period_window(bars, start, before_caps[p], after_end, p)
                   for p, bars in period_bars.items()}
        for p, w in windows.items():                       # D6 per-period before>=before_min & after>=1
            before_n = int((w["datetime"] < start).sum()); after_n = int((w["datetime"] >= start).sum())
            if before_n < before_min or after_n < 1:
                raise GenerateSkipException(f"{p} before {before_n}(<{before_min}) / after {after_n}(<1)")
        intraday = {p: windows[p] for p in CLOSE_LABELLED_PERIODS if p in windows}
        if not per_day_intraday_complete(intraday, trading_dates, after_end, intraday_expected,
                                         full_bars=period_bars, dropped=dropped):  # PF2-R7-F2 边界日对照全量 + R6-F1 before-context dropped 门
            raise GenerateSkipException("D9 per-day 硬门失败")
        return windows

    return select_valid_window(month_boundaries, rng, dense_dates=dense_dates, trading_dates=trading_dates,
                               try_assemble=_try, max_retries=max_retries, months=months,
                               exclude_starts=exclude_starts, dropped=dropped)


def per_day_intraday_complete(windows, trading_dates, after_end, expected=None,
                              *, full_bars=None, dropped=frozenset()) -> bool:
    """D9 per-day 硬门（codex PF1-R2/PF1-R4-F2/PF1-R6-F1 + Plan 2b 边界日修正）：
    **每个盘中周期**在 `[该周期首选中日, trading_date(after_end)]` 内、每个交易日
    （∈ trading_dates）桶数精确 == 应有数（3m=80/15m=16/60m=4）；**首日 d0 同样精确验**，
    只是判据换成「**该日在 `full_bars` 里是完整的**」（d0 只是被 before_cap 切片的那天，
    窗口内不足是切片产物；但它在库里必须有满 need 根）。不传 `full_bars` 则退回严格
    全量，向后兼容既有调用。
    **跨度终点用 `after_end`、非 `dates.max()`**——否则 after_end 附近盘中全缺的
    尾日会落在 max 之外、漏检（高周期 bar 覆盖了无盘中回放的日期）。任一周期任一日不符 → False。

    `dropped`（codex R6-F1）：coverage 权威 dropped_1m_dates；任一 dropped 日落在某周期
    窗口实际跨度 `[d0, ae_date]`（d0=dates.min()、含 before-context）→ False，独立于
    trading_dates（补住 both-missing 日在 before-context 的静默空洞）。"""
    expected = expected or _INTRADAY_EXPECTED
    ae_date = trading_date(after_end)
    for period, need in expected.items():
        win = windows.get(period)
        if win is None or win.empty:
            return False
        dates = pd.Series([trading_date(e) for e in win["datetime"]])
        d0 = dates.min()
        span = [d for d in trading_dates if d0 <= d <= ae_date]     # 到 after_end（含尾日）、非 dates.max()
        # R6-F1：dropped_1m 日若落在本周期窗口实际跨度 [d0, ae_date]（d0=dates.min() 含
        # before-context、可早于 start）→ 静默盘中空洞。dropped 是 coverage 权威集，须
        # **独立于 trading_dates** 判：某 dropped 日的 daily 行也缺时它不在 trading_dates、
        # 也就不在上面 span 里，仅靠下方内部逐日 counts 门漏检（eligible_start_indices 的
        # dropped 门只覆盖 [start, after_end] 前向、够不到 before-context）。
        if any(d0 <= dd <= ae_date for dd in dropped):
            return False
        counts = dates.value_counts().to_dict()
        # **边界日 d0 对照全量 bars 校验，内部日对照窗口校验**（codex PF2-R7-F2）。
        #
        # 为什么 d0 不能用窗口里的根数判：`select_period_window` 取「起点前
        # min(pivot, cap) 根」，生产 cap(150) 不是每日根数(80/16/4)的整数倍 → d0 必然
        # 只被切到部分根（3m 70/80）。要求它 == need 的话，**完美数据也 0 候选通过**
        # （Plan 1 的 D9 测全用 cap=2/cap=0 等对齐值，生产 cap 从未被测过）。
        #
        # 为什么也不能用「从窗口反推的余数」判（本轮实测否掉的写法）：
        # `boundary_need = (before_n % need) or need` 里的 before_n 若从**窗口自身**算，
        # 该公式是**自指**的——边界日被损坏 → before_n 同步变小 → 期望值跟着变小 →
        # 恰好匹配损坏值 → 漏检。（实测：边界日 80→60 时该写法返回 True。）
        #
        # 正解：d0 只是被切片的那天，但**它在库里必须是完整的**。故对照 full_bars
        # 数该日在 PG 里的实际根数，要求 == need。非自指、且直接命中要防的坏数据。
        # 注：若某 before-context 日被整日 drop，切片会往更早取够根数 → d0 前移、
        # 空洞落进 [d0, ae]。该日 daily 在库时它 ∈ trading_dates ∈ span → 下面内部精确门
        # （counts）抓住；daily 也缺时它不在 trading_dates/span → 由上方 R6-F1 的 dropped
        # 独立门抓住（codex R6-F1：both-missing 场景仅靠内部门会漏检，故加 dropped 门）。
        if full_bars is None:
            boundary_ok = counts.get(d0, 0) == need      # 向后兼容既有调用：严格全量
        else:
            fb = full_bars.get(period)
            d0_full = 0 if fb is None or fb.empty else int(
                sum(1 for e in fb["datetime"] if trading_date(e) == d0))
            boundary_ok = d0_full == need
        if not boundary_ok:
            return False
        if not all(counts.get(d, 0) == need for d in span if d != d0):
            return False
    return True


def assign_global_indices(windows: dict[str, pd.DataFrame]) -> dict[str, pd.DataFrame]:
    """D2/D4 (v3)：1m 升序赋 global_index 0,1,2…（其它 8 周期 NULL）；所有 9 周期（含 1m）
    end_global_index = 「这根 K 线在全局 1 分钟轴上**于第几刻形成**」
    = bisect_right(m1_dts, period_end(本根 datetime, 周期)) - 1，clamp[0, N1-1]。

    ⭐ upper 由 `period_end` 按 datetime 标注语义分流（spec v3）：
       收盘标注（1m/3m/5m/15m/30m/60m）取本根 datetime；开盘侧标注（daily/weekly/monthly）
       取该【日历周期】的结束时刻。
    ⛔ **不得退化成「下一根 open − 1」** —— 开盘侧序列允许有洞（spec §1.3）。
    """
    m1 = windows[MIN_PERIOD].sort_values("datetime").reset_index(drop=True)
    m1_dts = m1["datetime"].tolist()
    n1 = len(m1_dts)
    if n1 == 0:
        raise GenerateSkipException("1m 窗口为空，无法建 global_index")

    out: dict[str, pd.DataFrame] = {}
    for period, df in windows.items():
        d = df.sort_values("datetime").reset_index(drop=True).copy()
        opens = d["datetime"].tolist()
        egi = []
        for _open in opens:
            upper = period_end(_open, period)
            j = bisect_right(m1_dts, upper) - 1
            egi.append(max(0, min(j, n1 - 1)))
        d["end_global_index"] = egi
        d["global_index"] = list(range(len(d))) if period == MIN_PERIOD else None
        out[period] = d
    return out


def _int_or_none(v: Any) -> Optional[int]:
    # pd.isna 统一处理 None / float NaN / pd.NA（标量），避免 int(pd.NA) 抛 TypeError
    if v is None or pd.isna(v):
        return None
    return int(v)


def _float_or_none(v: Any) -> Optional[float]:
    if v is None or pd.isna(v):
        return None
    return float(v)


# 训练组 SQLite DDL（逐字对齐 backend/sql/training_set_schema_v1.sql，D8）
# 注：`PRAGMA user_version = 3` 用字面 3（== SCHEMA_VERSION）以逐字对齐 schema 文件
# （原 f-string `{SCHEMA_VERSION}` 渲染后不含子串 "user_version = 3"，会让验收 grep 锚失配）。
# 锚点在：scripts/acceptance/plan_b2_generate_training_sets.sh:30
_TRAINING_SET_DDL = """
PRAGMA user_version = 3;
CREATE TABLE meta (
    stock_code TEXT NOT NULL, stock_name TEXT NOT NULL,
    start_datetime INTEGER NOT NULL, end_datetime INTEGER NOT NULL
);
CREATE TABLE klines (
    id INTEGER PRIMARY KEY AUTOINCREMENT, period TEXT NOT NULL,
    datetime INTEGER NOT NULL, open REAL NOT NULL, high REAL NOT NULL,
    low REAL NOT NULL, close REAL NOT NULL, volume INTEGER NOT NULL, amount REAL,
    ma66 REAL, boll_upper REAL, boll_mid REAL, boll_lower REAL,
    macd_diff REAL, macd_dea REAL, macd_bar REAL,
    global_index INTEGER, end_global_index INTEGER NOT NULL
);
CREATE INDEX idx_period_endidx ON klines(period, end_global_index);
CREATE INDEX idx_period_datetime ON klines(period, datetime);
"""

_KLINE_INSERT = (
    "INSERT INTO klines (period, datetime, open, high, low, close, volume, amount, "
    "ma66, boll_upper, boll_mid, boll_lower, macd_diff, macd_dea, macd_bar, "
    "global_index, end_global_index) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
)


def build_training_set_sqlite(db_path: Path, *, stock_code: str, stock_name: str,
                              start_datetime: int, end_datetime: int,
                              windows: dict[str, pd.DataFrame]) -> None:
    """D8：写独立训练组 SQLite（schema=training_set_schema_v1.sql）。
    sqlite3 不接受 numpy 标量 → 用 to_dict('records') 逐列 cast 成 Python int/float，NaN→None。"""
    conn = sqlite3.connect(str(db_path))
    try:
        conn.executescript(_TRAINING_SET_DDL)
        conn.execute("INSERT INTO meta (stock_code, stock_name, start_datetime, end_datetime) "
                     "VALUES (?,?,?,?)", (stock_code, stock_name, int(start_datetime), int(end_datetime)))
        for period in PERIODS:
            for row in windows[period].to_dict("records"):
                conn.execute(_KLINE_INSERT, (
                    period, _int_or_none(row.get("datetime")),
                    _float_or_none(row.get("open")), _float_or_none(row.get("high")),
                    _float_or_none(row.get("low")), _float_or_none(row.get("close")),
                    _int_or_none(row.get("volume")), _float_or_none(row.get("amount")),
                    _float_or_none(row.get("ma66")), _float_or_none(row.get("boll_upper")),
                    _float_or_none(row.get("boll_mid")), _float_or_none(row.get("boll_lower")),
                    _float_or_none(row.get("macd_diff")), _float_or_none(row.get("macd_dea")),
                    _float_or_none(row.get("macd_bar")),
                    _int_or_none(row.get("global_index")), _int_or_none(row.get("end_global_index")),
                ))
        conn.commit()
    finally:
        conn.close()


def _build_zip_info(arcname: str) -> zipfile.ZipInfo:
    """确定性 ZipInfo（spec §3.4）：固定 mtime、ZIP_DEFLATED 与 S_IFREG|0644。"""
    info = zipfile.ZipInfo(filename=arcname, date_time=(1980, 1, 1, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    # 固定权限位，避免 umask 影响字节；必须带 S_IFREG 类型位——消费端
    # （ios DefaultZipExtractor）按 entry.type 分流，缺类型位只能靠解压库的
    # 兜底启发式（无尾部斜杠猜 .file），不是靠这一位本身。
    info.external_attr = (stat.S_IFREG | 0o644) << 16
    return info


def _validate_zip_target_name(stock_code: str, final_name: str) -> None:
    """词法单分量校验（不走 resolve()）：拒绝穿越或绝对路径 stock_code。"""
    if (
        not stock_code
        or stock_code in (".", "..")
        or "/" in stock_code
        or "\\" in stock_code
        or "\x00" in stock_code
    ):
        raise GenerateSkipException(
            f"{stock_code}: 装配路径逃出 output_dir（拒绝写入，信任边界校验）"
        )
    try:
        parts = split_relative_components(final_name)
    except PathDisciplineError as exc:
        raise GenerateSkipException(
            f"{stock_code}: 装配路径逃出 output_dir（拒绝写入，信任边界校验）"
        ) from exc
    if len(parts) != 1 or "\\" in final_name or "\x00" in final_name:
        raise GenerateSkipException(
            f"{stock_code}: 装配路径逃出 output_dir（拒绝写入，信任边界校验）"
        )
    try:
        validate_relative_file_path(final_name)
    except InvalidTrainingSetPathError as exc:
        raise GenerateSkipException(
            f"{stock_code}: 装配文件名不符合规范相对路径契约（{exc}）"
        ) from exc


def _atomic_write_zip_at(dir_fd: int, db_path: Path, final_name: str) -> str:
    """经已钉住的 dir_fd 原子写入 zip 并从同一新建 inode 描述符计算 CRC32（R19-F3/R57-F1）。

    以 O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW 创建独占临时文件后直接 seek(0) 回读计算哈希，
    消除关后再按名重开带来的路径回读窗口；os.replace 仍按既有契约假设同目录内无外部写者调包临时名。"""
    tmp_name = f".{final_name}.{os.getpid()}.{os.urandom(6).hex()}.tmp"
    wfd = os.open(
        tmp_name,
        os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW,
        0o644,
        dir_fd=dir_fd,
    )
    try:
        try:
            raw_fh = os.fdopen(wfd, "w+b")
        except BaseException as exc:
            close_fd_or_note(wfd, exc)
            raise
        with raw_fh:
            with zipfile.ZipFile(raw_fh, "w") as zf:
                zf.writestr(_build_zip_info(db_path.name), db_path.read_bytes())
            raw_fh.flush()
            os.fsync(raw_fh.fileno())
            raw_fh.seek(0)
            content_hash = crc32_hex(raw_fh.read())
        # 直接传 dir_fd（禁 os.supports_dir_fd 探测，O4-F14）；replace 不跟随目标符号链接
        os.replace(tmp_name, final_name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except BaseException as exc:
        try:
            os.unlink(tmp_name, dir_fd=dir_fd)
        except FileNotFoundError:
            pass
        except OSError as uexc:
            exc.add_note(f"清理临时 zip {tmp_name!r} 失败——{type(uexc).__name__}: {uexc}")
        raise
    fsync_dir(dir_fd)
    return content_hash


def zip_and_hash(db_path: Path, zip_path: Path) -> str:
    """D3：把 .db 压进 zip → 返回整个 zip 文件字节的 CRC32（8 字符小写）。

    ⭐ **确定性**（spec §3.4「其它硬要求」）：固定 `ZipInfo.date_time` 与权限位，使同一输入
    **恒产出同一字节** —— `zipfile` 默认把文件 mtime 嵌进 zip 头，不固定就每跑一次 CRC 都变，
    而运维侧「产物有疑就重跑、必得同一批包」这条恢复前提完全架在本条上。
    ⛔ 成员名仍是 `db_path.name`（`<code>_<start>.db`），契约不变。
    """
    info = _build_zip_info(db_path.name)
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr(info, db_path.read_bytes())
    return crc32_hex(zip_path.read_bytes())


def assemble_from_windows(output_dir: Path, *, stock_code: str, stock_name: str,
                          start_datetime: int, end_datetime: int,
                          windows: dict[str, pd.DataFrame],
                          output_dir_fd: Optional[int] = None) -> GeneratedTrainingSet:
    """纯装配（不碰 PG）：已门控的 windows → 赋 index → 建 SQLite → 原子 zip → CRC32。

    **取代 Plan 1 里 fail-closed 停用的 assemble_training_set**（codex PF1-R10-F1）：
    旧函数自带"月线里随机选起点"，绕过 D2 dense 覆盖门与 D9 per-day 硬门；本函数
    **不选起点**——起点/窗口由安全纯入口 build_training_windows 门控后传入，
    本函数只负责序列化。文件名/end_datetime 语义沿用 PR #74 既有契约（B3 按路径下载）。

    `output_dir_fd`（R19-F3/R57-F1/R60-F2）：给了就复用调用方的 fd（且不关闭它）；
    没给则以 `open_root` 无跟随打开 `output_dir`，并在返回前关闭。"""
    fname = f"{stock_code}_{start_datetime}"
    final_name = f"{fname}.zip"
    _validate_zip_target_name(stock_code, final_name)
    out_path = Path(output_dir)
    if not out_path.is_absolute():
        raise PathDisciplineError(
            f"output_dir 必须是绝对路径（收到 {output_dir!r}），"
            "open_root 无跟随打开禁止依赖调用方 cwd"
        )
    windows = assign_global_indices(windows)
    zip_path = out_path / final_name

    owns_fd = output_dir_fd is None
    dir_fd = open_root(str(out_path)) if owns_fd else output_dir_fd
    cm = CloseFd(dir_fd) if owns_fd else contextlib.nullcontext(dir_fd)

    # 中间 .db 建在**临时目录**（codex PF2-R5-F1）：它是纯构建中间产物——从不登记、
    # 无人引用。放最终目录会留崩溃残渣，而 `_TRAINING_SET_DDL` 是裸 `CREATE TABLE`
    # （无 IF NOT EXISTS）→ 下次同起点重试撞 `table meta already exists`
    # （`sqlite3.OperationalError`，**不是** GenerateSkipException）→ 中止整轮 sweep。
    # 文件名仍用 `{code}_{start}.db` 以保持 zip 内 arcname 契约不变。
    with cm as pinned_fd:
        with tempfile.TemporaryDirectory() as _tmp:
            db_path = Path(_tmp) / f"{fname}.db"
            build_training_set_sqlite(db_path, stock_code=stock_code, stock_name=stock_name,
                                      start_datetime=start_datetime, end_datetime=end_datetime,
                                      windows=windows)
            content_hash = _atomic_write_zip_at(pinned_fd, db_path, final_name)
    return GeneratedTrainingSet(path=zip_path, content_hash=content_hash,
                                stock_code=stock_code, stock_name=stock_name,
                                start_datetime=start_datetime, end_datetime=end_datetime,
                                schema_version=SCHEMA_VERSION)


# ===== 薄 asyncpg PG 壳 + CLI（D1/D13：不单测，B3/NAS 集成 scope）=====
import argparse
import asyncio

# klines 列：复制进训练组 SQLite 的列（指标由 B1 预计算，D15 B2 不重算）
_KLINE_SELECT_COLS = ("period, datetime, open, high, low, close, volume, amount, "
                      "ma66, boll_upper, boll_mid, boll_lower, macd_diff, macd_dea, macd_bar")


async def _fetch_period_bars(conn, stock_code: str, period: str) -> pd.DataFrame:
    """读某股某周期全部 klines（升序）→ DataFrame。指标列已由 B1 算好（D15）。"""
    rows = await conn.fetch(
        f"SELECT {_KLINE_SELECT_COLS} FROM klines "
        "WHERE stock_code=$1 AND period=$2 ORDER BY datetime", stock_code, period)
    return pd.DataFrame([dict(r) for r in rows])


async def _fetch_dense_coverage(conn, stock_code: str):
    """D11：读 stock_coverage 权威 dense 1m 覆盖（**不从 klines 反推**——反推会在
    边角/retry/周期变更下与 B1 的决定漂移、且失败难诊断，codex R17-F1）。
    返回 (start_date, end_date, dropped_dates_set, dense_day_count)；无该股行 →
    (None, None, set(), None)。

    **坏行一律降级成 GenerateSkipException**（codex PF2-R2-F1）：schema 有 CHECK 兜底，
    但历史行 / 手工修补 / Plan 3 writer 半成品仍可能带非法内容（如 `["nope"]` 能过
    `jsonb_typeof` 数组检查却不是 ISO 日期）。裸 `json.loads` / `date.fromisoformat`
    抛的 JSONDecodeError·ValueError·TypeError **不被 generate_batch 捕获**（它只捕
    GenerateSkipException）→ **中止整轮 sweep** 而非跳过一只股，且在 B4 常驻进程里
    会一路冒泡。故在此转成带原因的 skip。"""
    row = await conn.fetchrow(
        "SELECT dense_1m_start_date, dense_1m_end_date, dropped_1m_dates, dense_day_count "
        "FROM stock_coverage WHERE stock_code=$1", stock_code)
    if row is None:
        return None, None, set(), None
    start_date, end_date = row["dense_1m_start_date"], row["dense_1m_end_date"]
    if start_date is None or end_date is None:
        raise GenerateSkipException(
            f"{stock_code}: stock_coverage 覆盖带端点为 NULL（坏行）")
    if start_date > end_date:
        raise GenerateSkipException(
            f"{stock_code}: stock_coverage 覆盖带反向（{start_date} > {end_date}）")
    raw = row["dropped_1m_dates"]
    if raw is None:
        raw = "[]"
    try:
        # asyncpg 默认把 jsonb 当 str 返回；若调用方装了 json codec 则已是 list，两者都接
        parsed = json.loads(raw) if isinstance(raw, str) else raw
        if not isinstance(parsed, list):
            raise ValueError(f"非数组（{type(parsed).__name__}）")
        dropped = {_dt.date.fromisoformat(s) for s in parsed}
    except (ValueError, TypeError) as exc:      # JSONDecodeError ⊂ ValueError
        raise GenerateSkipException(
            f"{stock_code}: stock_coverage.dropped_1m_dates 非法（{exc}）") from exc
    return start_date, end_date, dropped, row["dense_day_count"]


async def _fetch_existing_starts(conn, stock_code: str) -> set:
    """uq_stock_start：该股已登记的所有 start_datetime，作 build_training_windows
    的 exclude_starts（把唯一性变成候选资格，而非事后撞库重来）。"""
    rows = await conn.fetch(
        "SELECT start_datetime FROM public.training_sets WHERE stock_code=$1", stock_code)
    return {int(r["start_datetime"]) for r in rows}


async def _exists_start(conn, stock_code: str, start_datetime: int) -> bool:
    """D7：幂等预检——schema.sql 有 uq_stock_start UNIQUE(stock_code,start_datetime) 作硬底线；
    本 SELECT 预检让冲突走"重选起始点"的干净 UX（而非撞 UNIQUE 抛 UniqueViolationError）。"""
    row = await conn.fetchrow(
        "SELECT 1 FROM public.training_sets WHERE stock_code=$1 AND start_datetime=$2",
        stock_code, start_datetime)
    return row is not None


async def _register_training_set(conn, gts: GeneratedTrainingSet) -> Optional[int]:
    """登记 training_sets 行（status 默认 'unsent'）。返回新行 id；
    **起点已被并发 sweep 抢先登记 → 返回 None**（codex PF2-R2-F2）。

    用 `ON CONFLICT (stock_code, start_datetime) DO NOTHING RETURNING id` 原子处理
    `uq_stock_start` 的 TOCTOU：否则并发 sweep 在预检与 INSERT 之间插入同一起点时，
    asyncpg 抛 UniqueViolationError → **穿出 generate_batch**（它只捕
    GenerateSkipException）→ 中止整轮 sweep，而不是干净跳过这一只股。"""
    return await conn.fetchval(
        "INSERT INTO public.training_sets (stock_code, stock_name, start_datetime, end_datetime, "
        "schema_version, file_path, content_hash) VALUES ($1,$2,$3,$4,$5,$6,$7) "
        "ON CONFLICT (stock_code, start_datetime) DO NOTHING RETURNING id",
        gts.stock_code, gts.stock_name, gts.start_datetime, gts.end_datetime,
        gts.schema_version, gts.rel_file_path, gts.content_hash)


@dataclass(frozen=True)
class GatingInputs:
    """`generate_one_training_set` 与 P4 重建入口共用的门控输入（spec §3.1 的精神：
    同一件事只许有一份实现 —— 本切片的根缺陷正是「两侧各写一份」）。"""
    period_bars: dict
    trading_dates: list
    dense_dates: set
    dropped: frozenset
    month_boundaries: list


async def load_gating_inputs(conn, stock_code: str) -> GatingInputs:
    """读 coverage + 九周期 bars，重建交易日历并与权威天数交叉校验，求月边界。

    ⛔ **只读**：全部是 SELECT，且包在 repeatable_read + readonly 的快照事务里
       —— coverage 与九周期 bars 分属两次读，`repeatable_read` 让它们看到**同一个
       提交时点**的快照，不会被并发写者（比如同时在跑的 B1 导入）撕成两半
       （coverage 是新写的、bars 还是旧的，或反过来）。
    ⛔ 不含 `_fetch_existing_starts` —— 那是生产路径独有的「起点去重」，P4 重建要的
       恰恰是【已登记的那三个起点】，带上它会把目标起点自己排除掉。
    """
    async with conn.transaction(isolation="repeatable_read", readonly=True):
        start_date, end_date, dropped, dense_day_count = await _fetch_dense_coverage(
            conn, stock_code)
        if start_date is None or end_date is None:
            raise GenerateSkipException(
                f"{stock_code}: stock_coverage 无覆盖 artifact（B1 未写入）→ 无法门控，跳过")

        period_bars = {p: await _fetch_period_bars(conn, stock_code, p) for p in PERIODS}
        for p, bars in period_bars.items():
            if bars.empty:
                raise GenerateSkipException(f"{stock_code}: {p} 无 bars")

    daily = period_bars["daily"]
    trading_dates = sorted({trading_date(int(e)) for e in daily["datetime"]})
    dense_dates = {d for d in trading_dates if start_date <= d <= end_date} - dropped
    if not dense_dates:
        raise GenerateSkipException(f"{stock_code}: dense 覆盖为空")

    # **交叉校验重建出的日历 vs 权威计数**（codex PF2-R6-F1）。
    # 上面的 trading_dates 是从**现存的 daily klines** 反推的：若带内某个交易日的
    # daily 行本身缺失（B1 半途导入 / 行丢失），那天就同时从 dense_dates 与 D9 的
    # span 里**一起消失** —— 两道门都看不见它，窗口能带着整日空洞过关。
    # dense_day_count 是 B1 写下的权威天数，对不上即 fail-closed。
    if dense_day_count is None:
        raise GenerateSkipException(
            f"{stock_code}: stock_coverage.dense_day_count 为 NULL，无法交叉校验")
    if len(dense_dates) != int(dense_day_count):
        raise GenerateSkipException(
            f"{stock_code}: dense 日历不一致——artifact 记 {dense_day_count} 天，"
            f"由 daily klines 重建出 {len(dense_dates)} 天（带内有 daily 行缺失？）")

    month_boundaries = period_boundaries(daily, "monthly")
    return GatingInputs(period_bars=period_bars, trading_dates=trading_dates,
                        dense_dates=dense_dates, dropped=frozenset(dropped),
                        month_boundaries=month_boundaries)


_MAX_STOCK_NAME_LEN = 50


def _stock_name_of(stock_code: str) -> str:
    """历史 P4 rebuild_training_sets.py 兼容占位；新 B2 路径请调用 _fetch_stock_name。"""
    return stock_code


async def _fetch_stock_name(conn, stock_code: str) -> str:
    """从 public.stocks 读取真实中文名；缺失、空白、含控制字符或超长一律 fail-closed 跳过。"""
    row = await conn.fetchrow(
        "SELECT name FROM public.stocks WHERE code = $1",
        stock_code,
    )
    if row is None:
        raise GenerateSkipException(
            f"{stock_code}: public.stocks 无该股记录，跳过"
        )
    raw_name = row["name"]
    if not isinstance(raw_name, str) or not raw_name.strip():
        raise GenerateSkipException(
            f"{stock_code}: public.stocks.name 为空，跳过"
        )
    if (
        any(unicodedata.category(ch) == "Cc" for ch in raw_name)
        or len(raw_name) > _MAX_STOCK_NAME_LEN
    ):
        raise GenerateSkipException(
            f"{stock_code}: public.stocks.name 非法（{raw_name!r}），跳过"
        )
    return raw_name


async def generate_one_training_set(conn, stock_code: str, output_dir: Path,
                                    rng: Optional[random.Random] = None,
                                    max_retries: int = 8,
                                    output_dir_fd: Optional[int] = None) -> GeneratedTrainingSet:
    """D7 + Plan 2b 重接：取各周期 bars → 读 stock_coverage 权威 dense 覆盖 →
    走安全纯入口 build_training_windows（D2 dense 门 + D6 before/after + D9 per-day
    硬门 + bounded retry）→ 纯装配 → 登记。

    **不再经旧 assemble_training_set**（已删；它自带随机选起点、绕过全部门控）。
    月边界哨兵从**日线**求（period_boundaries），非从已发射的月 bar——后者不含当前
    partial 月的 open，会让最新完整月当不成第 8 前向月、白白少候选（codex R9-F1）。
    任一前置缺失（周期数据空 / 无覆盖 artifact）→ GenerateSkipException，fail-closed。"""
    rng = rng or random.Random()

    # 信任边界（codex R4-F1）：stock_code 来自 generate_batch 的
    # `SELECT code FROM stocks`（数据库派生输入，非硬编码常量）。它最终被直接拼进
    # assemble_from_windows 的 zip 路径与临时 SQLite 路径——若某行 `stocks.code`
    # 含 `/`、`..`，或本身就是绝对路径，会致目录穿越 / 写到 output_dir 外
    # （绝对路径整体替换 `Path.__truediv__` 的 RHS）；坏码致父目录缺失时抛的
    # `FileNotFoundError` 也不被 generate_batch 捕获（它只捕 GenerateSkipException）
    # → 中止整轮 sweep，而不是跳过这一只股。此检查排在最前——比 stock_coverage
    # 早退检查更早、比九周期全历史加载更早——坏码零额外开销即被拒。
    if not (is_valid_stock_code(stock_code) and stock_code.isascii()):
        raise GenerateSkipException(
            f"{stock_code}: 非法 stock_code，拒绝写入（信任边界校验）")
    if not Path(output_dir).is_absolute():
        raise PathDisciplineError(
            f"output_dir 必须是绝对路径（收到 {output_dir!r}），"
            "open_root 无跟随打开与落盘必须基于明确绝对根目录"
        )

    # Plan 3 Task4：按股 session 级 advisory lock，最外层——早于 coverage/RR 快照。
    # 与 B1 导入共用同一把 (IMPORT_GEN_LOCK_KEY, stock_lock_key(code))：某股正被
    # B1 导入时，B2 对同一股的生成必须让路，非阻塞跳过。
    sk = stock_lock_key(stock_code)
    if not await conn.fetchval("SELECT pg_try_advisory_lock($1,$2)",
                               IMPORT_GEN_LOCK_KEY, sk):
        raise GenerateSkipException(
            f"{stock_code}: 正被导入（按股锁被占），跳过")
    try:
        # **早退检查排在九周期全量历史加载之前**（codex whole-branch I1）：
        # stock_coverage 空表（本 PR 上线首日的真实状态，见验收清单 L1）时，无需先把
        # 每只股票的六个周期全历史 `SELECT ... FROM klines` 读进 pandas 再扔掉——
        # 这条检查只需要 stock_coverage 那一行是否存在，不依赖 period_bars 里的任何东西。
        gi = await load_gating_inputs(conn, stock_code)
        stock_name = await _fetch_stock_name(conn, stock_code)
        period_bars = gi.period_bars
        trading_dates = gi.trading_dates
        dense_dates = gi.dense_dates
        dropped = gi.dropped
        month_boundaries = gi.month_boundaries
        exclude = await _fetch_existing_starts(conn, stock_code)

        # R8-F1：候选预算必须 ≥ 导入门，否则 fail-closed 保证是假的。build_stock_import 的
        # 出货可行性预检用 n_cand=max(1,len(month_boundaries)) **穷尽**证「某候选可出」才写
        # coverage；若 B2 这里只试 max_retries(默认 8) 个、且运行时 rng 与导入的固定 Random(0)
        # 种子不同（洗牌序完全不同）→「导入门放行、写了 coverage，但 B2 前 8 个候选恰好全落在
        # 坏窗口 → GenerateSkipException 静默产 0」，正是本 plan 要消灭的失败面（R6-F1 加的
        # before-context 门更放大了坏窗口面）。到此的股必有 coverage（553 已挡无覆盖）＝恒 QMT
        # 管理 → B2 恒穷尽、与导入门同预算：数据同一份时，穷尽与洗牌序无关（有解必中），
        # 导入门放行 ⟺ B2 必能出货。exclude_starts 仍在切片前过滤，重复起点照常收敛。
        retries = max(max_retries, len(month_boundaries))
        start_datetime, windows = build_training_windows(
            period_bars, month_boundaries, rng,
            dense_dates=dense_dates, trading_dates=trading_dates,
            before_caps=PERIOD_BEFORE_CAP, max_retries=retries,
            exclude_starts=frozenset(exclude), dropped=dropped)

        idx = month_boundaries.index(int(start_datetime))
        after_end = compute_after_end(month_boundaries, idx)

        # **写入临界区加锁**（codex R1-F2 收敛；spec 2026-07-20）。
        # 不变量 = 任一时刻最多一个 session 处于「写确定性最终路径 + 登记」的临界区。
        # 此前该不变量只靠调用方纪律（_amain / _gen 各自在外层取锁），直调本函数
        # 或 generate_batch 的路径零防御 → 输家会覆写赢家已登记的 zip、content_hash 失配。
        #
        # PG session 级 advisory lock 是**可重入计数**的：已持锁的 CLI / 调度器
        # 在此再取同一把锁必然成功（计数 +1），配对释放，故既有两条路径行为零变化。
        # 外层两处锁保留——它们提供整轮 sweep 独占 + 用户可见的拒绝语义（CLI 退出码 1 /
        # 调度器 warning 本轮产 0），这两样内层给不了。
        #
        # 早退检查（覆盖行 / bars / 交叉校验 / 选窗口）全部在此**之前**完成，故真库
        # 当前"每股都跳过"的状态下这段根本不执行，零额外往返（spec §2.5）。
        if not await conn.fetchval("SELECT pg_try_advisory_lock($1)",
                                   B2_GENERATION_LOCK_KEY):
            raise GenerateSkipException(
                f"{stock_code}: B2 生成锁被占（另一个 B2 正在写入），跳过")
        try:
            # 顺序 = **锁内先查、后写文件、再登记**（codex R2-high 收敛：原先检查排在
            # assemble_from_windows 之后——`exclude_starts` 快照取自锁**之前**
            # （_fetch_existing_starts，见上方注释），两个调用者的快照都可能不含某
            # 起点 S；输家 B 拿锁时 A 已登记 S，但 B 的快照仍是 stale 的、照样选中 S。
            # 若检查排在写之后，B 会先用 assemble_from_windows 把 A 已登记的 S.zip
            # 整个覆写一遍（新建临时 .db → 新 zip，内嵌 mtime 变了，字节必然不同），
            # 检查才发现已登记——覆写已经发生，A 那行 content_hash 与磁盘字节从此失配。
            #
            # 为什么「锁内先检查、再写」堵住了这个洞：本 session 从取锁到放锁全程持有
            # B2_GENERATION_LOCK_KEY，是所有 B2 写者的互斥点。若 A 抢先登记了 S，
            # 那个登记必然发生在本 session 拿到锁**之前**（要么 A 早已放锁、要么本
            # session 在等锁）——`_exists_start` 在锁内查到的是已提交的最新状态，
            # 不会是 stale 的。命中即在动笔写之前跳过，assemble_from_windows 根本
            # 不会被调用，也就没有「覆写已登记文件」这回事。
            #
            # 跳过时压根没写过文件，故不存在「命中的是对方文件、删不删」的问题
            # （区别于下面 ON CONFLICT 分支——那里 gts.path 已经写好，是否为对方
            # 产物才需要考虑）。
            if await _exists_start(conn, stock_code, int(start_datetime)):
                raise GenerateSkipException(
                    f"{stock_code}: start {int(start_datetime)} 已登记，跳过")

            # 崩溃窗口 = 写完 zip、登记前进程死 → **孤儿 zip + 无数据库行**，它是**自愈**的：
            # 没有行引用它、exclude_starts 也不含该起点 → 下次 sweep 可重选同一起点、
            # 覆盖它并登记成功。（反之「先登记后发布」留下的是 uq_stock_start 被占、
            # B3 反复预定却 404 的**永久卡死行**，严格更糟。）上面的写前检查不改变这条
            # 论证——孤儿场景里从未有过登记行，`_exists_start` 恒为 False，直通写入。
            gts = assemble_from_windows(output_dir, stock_code=stock_code,
                                        stock_name=stock_name,
                                        start_datetime=int(start_datetime),
                                        end_datetime=int(after_end), windows=windows,
                                        output_dir_fd=output_dir_fd)

            # ON CONFLICT DO NOTHING = **最终兜底**（codex 明确要求保留）：上面的写前
            # 检查已覆盖「另一个持有本锁的 B2 session 抢先登记同一起点」这条主路径；
            # 这里覆盖的是更窄的残留——不受本锁保护的外部插入（如运维手工往
            # training_sets 插行）。唯一冲突返回 None 而非抛 UniqueViolationError
            # （后者不被 generate_batch 捕获 → 中止整轮 sweep）。此时 gts.path 已经
            # 写好，可能是对方的产物，不删，只干净跳过。
            row_id = await _register_training_set(conn, gts)
            if row_id is None:
                raise GenerateSkipException(
                    f"{stock_code}: start {gts.start_datetime} 已登记（并发 CLI？），跳过")
            return gts                   # 中间 .db 从不落在 output_dir，无需清理
        finally:
            await conn.fetchval("SELECT pg_advisory_unlock($1)", B2_GENERATION_LOCK_KEY)
    finally:
        await conn.fetchval("SELECT pg_advisory_unlock($1,$2)", IMPORT_GEN_LOCK_KEY, sk)


async def generate_batch(conn, target_count: int, output_dir: Path,
                         rng: Optional[random.Random] = None,
                         output_dir_fd: Optional[int] = None) -> list:
    """D10：B4 调度器直接调用。循环生成直到 target_count 个，或**连续一整轮**（len(codes)
    次连续 skip、一次成功都没有）判定确实无进展为止（防死循环）。

    停止判据是**连续** skip 计数、非累积（codex R5-F3）：旧公式 `max_skips =
    max(target_count*4, len(codes))` 是**累积**上限——多股无 coverage（每轮都 skip）+
    少数 eligible 股时，累积 skip 约一轮多就撞顶提前停，即便 eligible 股本可在后续轮
    换不同 start（exclude_starts 排除已登记）继续产出，会致 B4 欠产。改成连续 skip、
    成功即清零后：只要还有股在产出，连续计数就不断被打断，不会攒到 len(codes)；
    只有整整一轮（len(codes) 次连续尝试）全部 skip、真无进展时才停，仍是有限的。"""
    rng = rng or random.Random()
    codes = [r["code"] for r in await conn.fetch("SELECT code FROM stocks ORDER BY code")]
    if not codes:
        print(f"[B2] 警告：仅生成 0/{target_count}（stocks 表为空，无股票可生成）")
        return []
    out: list = []
    consecutive_skips = 0
    total_skips = 0                        # 仅用于诊断打印，不参与停止判据
    first_skip: Optional[str] = None       # 首条 skip 原因（诊断用；不逐条刷屏）
    i = 0
    while len(out) < target_count and consecutive_skips < len(codes):
        code = codes[i % len(codes)]
        i += 1
        try:
            out.append(await generate_one_training_set(
                conn, code, output_dir, rng, output_dir_fd=output_dir_fd
            ))
            consecutive_skips = 0
        except GenerateSkipException as exc:
            consecutive_skips += 1
            total_skips += 1
            if first_skip is None:
                # 多数 GenerateSkipException 消息（generate_one_training_set 内部各处）
                # 已自带 "{code}: " 前缀；直接拼会重复（"600519: 600519: ..."）。少数
                # 来自更深处（eligible_start_indices 等）的消息不带前缀，仍需补上，
                # 否则运维看不出是哪只股。
                msg = str(exc)
                first_skip = msg if msg.startswith(f"{code}: ") else f"{code}: {msg}"
    if len(out) < target_count:
        # 欠产必须可诊断：只报数字会让"stock_coverage 空表"（Plan 3 前的预期状态）
        # 与"真回归"长得一模一样。
        print(f"[B2] 警告：仅生成 {len(out)}/{target_count}（skip {total_skips} 次）"
              f"；首条 skip 原因 = {first_skip}")
    return out


async def backfill_content_hash(conn, *args, **kwargs) -> int:
    """已退役（fail-closed）：自 v1.4 基线起 training_sets.content_hash 为 NOT NULL。"""
    raise RuntimeError(
        "backfill_content_hash 已退役：自 v1.4 基线起 training_sets.content_hash 为 NOT NULL，"
        "不再存在 v1.3 NULL 回填路径"
    )


async def _amain(args) -> int:
    if getattr(args, "backfill", False):
        print(
            "[B2] 错误：--backfill 已退役（fail-closed）：自 v1.4 基线起 "
            "training_sets.content_hash 为 NOT NULL，不再提供 v1.3 NULL 回填。",
            file=sys.stderr,
        )
        return 2
    import asyncpg                          # 局部 import：纯装配层不依赖 asyncpg（单测不装也能跑）
    conn = await asyncpg.connect(args.dsn)
    try:
        out_dir = Path(args.output)
        # F3（codex R3）：--output 非绝对路径 → 拒绝（open_root 与 CLI 落盘均必须基于明确绝对根目录，
        # 禁止依赖进程 cwd；同类先例见 scheduler_main.py 的 TRAINING_SETS_DIR 守卫）。
        if not out_dir.is_absolute():
            print(f"[B2] 错误：--output 必须是绝对路径（收到 {args.output!r}），"
                  "open_root 与落盘均禁止依赖进程 cwd。")
            return 1
        out_dir.mkdir(parents=True, exist_ok=True)
        if not await conn.fetchval("SELECT pg_try_advisory_lock($1)",
                                   B2_GENERATION_LOCK_KEY):
            print("[B2] 错误：B2 生成锁被占（B4 调度器正在 sweep，或另一个 B2 CLI 在跑）。"
                  "并发生成会覆盖已登记的 .zip 并让 content_hash 失配，故拒绝启动。")
            return 1
        try:
            sets = await generate_batch(conn, args.count, out_dir, random.Random(args.seed))
        finally:
            await conn.execute("SELECT pg_advisory_unlock($1)", B2_GENERATION_LOCK_KEY)
        for g in sets:
            print(f"[B2] {g.path.name} crc32={g.content_hash} start={g.start_datetime}")
        print(f"[B2] 完成：生成 {len(sets)} 个训练组")
        return 0
    finally:
        await conn.close()


def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="生成训练组 SQLite + zip + 登记 training_sets (B2)")
    ap.add_argument("--dsn", default=os.environ.get("DATABASE_URL"), help="PostgreSQL DSN")
    ap.add_argument("--count", type=int, default=100, help="目标生成个数")
    ap.add_argument("--output", help="训练组 .zip 输出目录")
    ap.add_argument("--seed", type=int, default=None, help="随机种子（可复现）")
    ap.add_argument(
        "--backfill",
        action="store_true",
        help="已退役（fail-closed 返回退出码 2）：自 v1.4 起 content_hash 为 NOT NULL",
    )
    args = ap.parse_args(argv)
    if args.backfill:
        print(
            "[B2] 错误：--backfill 已退役（fail-closed）：自 v1.4 基线起 "
            "training_sets.content_hash 为 NOT NULL，不再提供 v1.3 NULL 回填。",
            file=sys.stderr,
        )
        return 2
    if not args.output:
        ap.error("需要 --output")
    if not args.dsn:
        ap.error("需要 --dsn 或环境变量 DATABASE_URL")
    return asyncio.run(_amain(args))


if __name__ == "__main__":
    raise SystemExit(main())
