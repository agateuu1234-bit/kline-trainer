# backend/qmt_resample.py
"""QMT 合成层（纯函数）。Spec: 2026-07-06-qmt-data-ingestion-pilot-design.md §4.2。"""
from __future__ import annotations
import datetime as _dt
import math
from dataclasses import dataclass
from zoneinfo import ZoneInfo
import pandas as pd
from qmt_normalize import trading_date

_SH = ZoneInfo("Asia/Shanghai")
# 合成输出统一 OHLCV 列；空结果也带此 schema，避免 pd.DataFrame([]).sort_values 抛 KeyError（PF1-R9-F2/F3）
_OHLCV_COLS = ["datetime", "open", "high", "low", "close", "volume", "amount"]
# 段名义起点（分钟数，自 00:00 起算）与每段时长
_MORNING_START = 9 * 60 + 30    # 09:30
_AFTERNOON_START = 13 * 60      # 13:00
_SESSION_MINUTES = 120

def _mins_of_day(epoch: int) -> int:
    t = _dt.datetime.fromtimestamp(epoch, _SH)
    return t.hour * 60 + t.minute

def _bucket_label_minute(close_min: int, minutes: int) -> int | None:
    """1m 收盘分钟(自 00:00) → 其所属桶的 label 分钟；跨午休/盘外返回 None。"""
    for start in (_MORNING_START, _AFTERNOON_START):
        lo, hi = start, start + _SESSION_MINUTES
        if start <= close_min <= hi:
            # 上午首桶含左端点 start（集竞）；其余桶 (b-N, b]
            k = max(1, -(-(close_min - start) // minutes))  # ceil，但 close_min==start → k=1
            if close_min == start:
                k = 1
            return start + k * minutes
    return None

def _agg(members: pd.DataFrame) -> dict:
    m = members.sort_values("datetime")
    return {"open": float(m.iloc[0]["open"]), "close": float(m.iloc[-1]["close"]),
            "high": float(m["high"].max()), "low": float(m["low"].min()),
            "volume": int(m["volume"].sum()), "amount": float(m["amount"].sum())}

def resample_intraday(df_1m: pd.DataFrame, minutes: int) -> pd.DataFrame:
    if df_1m.empty:
        return df_1m.copy()
    df = df_1m.copy()
    df["_date"] = df["datetime"].map(trading_date)
    df["_cm"] = df["datetime"].map(_mins_of_day)
    df["_label_min"] = df["_cm"].map(lambda c: _bucket_label_minute(c, minutes))
    df = df[df["_label_min"].notna()]
    if df.empty:
        # PF1-R9-F2：全盘外输入 → 带列构造空 DataFrame，避免 sort_values 抛 KeyError（覆盖层负责 drop 该日）
        return pd.DataFrame([], columns=_OHLCV_COLS)
    # 仅按唯一 (日期, 桶分钟) 求一次 tzdb 纪元秒，兼顾矢量分组与历史夏令时语义
    pairs = set(zip(df["_date"], df["_label_min"].astype(int), strict=True))
    epoch_map = {
        (d, lm): int(_dt.datetime(d.year, d.month, d.day, lm // 60, lm % 60, 0, tzinfo=_SH).timestamp())
        for d, lm in pairs
    }
    df["_label_epoch"] = [
        epoch_map[(d, lm)] for d, lm in zip(df["_date"], df["_label_min"].astype(int), strict=True)
    ]
    df = df.sort_values("datetime", kind="mergesort")
    out = (
        df.groupby("_label_epoch", sort=True, as_index=False)
        .agg(
            open=("open", "first"),
            high=("high", "max"),
            low=("low", "min"),
            close=("close", "last"),
            volume=("volume", "sum"),
            amount=("amount", "sum"),
        )
        .rename(columns={"_label_epoch": "datetime"})
    )
    out = out.astype(
        {
            "datetime": int,
            "open": float,
            "high": float,
            "low": float,
            "close": float,
            "volume": int,
            "amount": float,
        }
    )
    return out[_OHLCV_COLS].sort_values("datetime").reset_index(drop=True)

def _period_key(d, rule: str):
    if rule == "weekly":
        iso = d.isocalendar()
        return (iso[0], iso[1])
    return (d.year, d.month)      # monthly

def _first_day_midnight_epoch(d) -> int:
    return int(_dt.datetime(d.year, d.month, d.day, 0, 0, 0, tzinfo=_SH).timestamp())

def period_boundaries(df_daily: pd.DataFrame, rule: str) -> list[int]:
    """每周期首交易日午夜 Unix 秒（含当前 partial 周期哨兵；≠ emit 的 bar）。"""
    dates = sorted({trading_date(e) for e in df_daily["datetime"]})
    bounds, seen = [], set()
    for d in dates:
        k = _period_key(d, rule)
        if k not in seen:
            seen.add(k); bounds.append(_first_day_midnight_epoch(d))
    return bounds

def resample_calendar(df_daily: pd.DataFrame, rule: str) -> pd.DataFrame:
    if df_daily.empty:
        return df_daily.copy()
    df = df_daily.copy()
    df["_d"] = df["datetime"].map(trading_date)
    df["_k"] = df["_d"].map(lambda d: _period_key(d, rule))
    all_keys = sorted(set(df["_k"]))
    complete_keys = set(all_keys[:-1])   # 除最后一个周期（当前 partial，无后续周期）外都完整
    out_rows = []
    for k, grp in df.groupby("_k"):
        if k not in complete_keys:
            continue
        first_d = min(grp["_d"])
        out_rows.append({"datetime": _first_day_midnight_epoch(first_d), **_agg(grp)})
    # PF1-R9-F3：仅一个周期（当前 partial）→ complete_keys 空 → out_rows 空；带列构造避免 sort_values 抛 KeyError
    return pd.DataFrame(out_rows, columns=_OHLCV_COLS).sort_values("datetime").reset_index(drop=True)

def _expected_session_minutes() -> list[int]:
    """完整日精确 session 分钟集（自 00:00 起算）：0930..1130(121) + 1301..1500(120)=241。"""
    mins = list(range(9*60+30, 11*60+30 + 1)) + list(range(13*60+1, 15*60+0 + 1))
    return sorted(mins)

_EXPECTED_SORTED = _expected_session_minutes()   # 241 个唯一分钟值（升序）

def _expected_day_epochs(d) -> list[int]:
    """某交易日的精确 241 个 canonical epoch（session 分钟 + SS=00，Asia/Shanghai）。"""
    out = []
    for m in _EXPECTED_SORTED:
        h, mi = divmod(m, 60)
        out.append(int(_dt.datetime(d.year, d.month, d.day, h, mi, 0, tzinfo=_SH).timestamp()))
    return sorted(out)

@dataclass
class DenseCoverage:
    complete_dates: list
    dropped_dates: list
    start_date: object = None
    end_date: object = None

def compute_dense_coverage(df_1m: pd.DataFrame) -> DenseCoverage:
    """dense = 某交易日 1m **精确 epoch 集**（含秒）== canonical 241 epoch（codex PF1-F1/PF1-R3）——
    比对 epoch（非分钟）：`09:30:30` 替 `09:30:00` 分钟同但 epoch 不同 → drop；重复/缺失/盘外同样抓。"""
    if df_1m.empty:
        return DenseCoverage([], [], None, None)
    df = df_1m.copy()
    df["_d"] = df["datetime"].map(trading_date)
    complete, dropped = [], []
    for d, g in df.groupby("_d"):
        actual = sorted(int(e) for e in g["datetime"])
        (complete if actual == _expected_day_epochs(d) else dropped).append(d)
    complete.sort(); dropped.sort()
    return DenseCoverage(complete, dropped,
                         complete[0] if complete else None,
                         complete[-1] if complete else None)

def build_intraday(df_1m: pd.DataFrame):
    """**安全入口（codex PF1-R4-F1）**：resample 1m/3m/5m/15m/30m/60m 并**只保留 dense 完整日的桶**
    （非 dense 日整日 drop，含损坏/边界 partial），返回 `(windows: dict[str,DataFrame], DenseCoverage)`。
    **写库调用方必须用本入口**（而非直接 resample_intraday），杜绝半日 partial 桶入 PG。"""
    cov = compute_dense_coverage(df_1m)
    dense = set(cov.complete_dates)
    windows = {}
    for period, minutes in (
        ("1m", 1),
        ("3m", 3),
        ("5m", 5),
        ("15m", 15),
        ("30m", 30),
        ("60m", 60),
    ):
        df = resample_intraday(df_1m, minutes)
        if not df.empty:
            df = df[df["datetime"].map(lambda e: trading_date(e) in dense)].reset_index(drop=True)
        windows[period] = df
    return windows, cov

@dataclass
class ReconcileResult:
    ok: bool
    reason: str = ""

_DEFAULT_PRICE_RTOL = 1e-6
_DEFAULT_VOLUME_RTOL = 0.01
_DEFAULT_VOLUME_ATOL = 10
_DEFAULT_AMOUNT_RTOL = 0.01
_DEFAULT_AMOUNT_ATOL = 500.0

def _validate_reconcile_tolerances(
    price_rtol: float,
    volume_rtol: float,
    volume_atol: int | float,
    amount_rtol: float,
    amount_atol: float,
) -> None:
    """Validate that all reconciliation tolerances are finite, non-bool, and non-negative."""
    for name, val in (
        ("price_rtol", price_rtol),
        ("volume_rtol", volume_rtol),
        ("volume_atol", volume_atol),
        ("amount_rtol", amount_rtol),
        ("amount_atol", amount_atol),
    ):
        if isinstance(val, bool) or not isinstance(val, (int, float)) or not math.isfinite(val) or val < 0:
            raise ValueError(f"{name} must be a finite non-negative number, got {val!r}")

def _slice_from_first_trade(g: pd.DataFrame) -> pd.DataFrame:
    """Drop leading volume==0 flat-fill bars while keeping interior/closing bars.

    Requires ``g`` to be sorted chronologically by ``datetime``. If the entire day
    has zero volume, returns ``g`` unchanged.
    """
    positive = (g["volume"] > 0).to_numpy()
    if not positive.any():
        return g
    return g.iloc[int(positive.argmax()):]

def _day_ohlcv_matches(
    g: pd.DataFrame,
    daily_row: pd.Series,
    *,
    price_rtol: float,
    volume_rtol: float,
    volume_atol: int | float,
    amount_rtol: float,
    amount_atol: float,
) -> bool:
    """Check single-day 1m bars against daily OHLCV with leading flat-fill exclusion."""
    g = g.sort_values("datetime")
    g_eff = _slice_from_first_trade(g)
    prices = {
        "open": float(g_eff.iloc[0]["open"]),
        "close": float(g_eff.iloc[-1]["close"]),
        "high": float(g_eff["high"].max()),
        "low": float(g_eff["low"].min()),
    }
    for k, val in prices.items():
        if not math.isclose(val, float(daily_row[k]), rel_tol=price_rtol, abs_tol=0.0):
            return False
    vol_1m = int(g["volume"].sum())
    vol_d = int(daily_row["volume"])
    amt_1m = float(g["amount"].sum())
    amt_d = float(daily_row["amount"])
    if (vol_1m == 0) != (vol_d == 0) or (amt_1m == 0.0) != (amt_d == 0.0):
        return False
    return (
        math.isclose(vol_1m, vol_d, rel_tol=volume_rtol, abs_tol=volume_atol)
        and math.isclose(amt_1m, amt_d, rel_tol=amount_rtol, abs_tol=amount_atol)
    )

def reconcile_sources(df_1m: pd.DataFrame, df_daily: pd.DataFrame, *,
                      status_1m: str = "ok", status_daily: str = "ok",
                      price_rtol: float = _DEFAULT_PRICE_RTOL,
                      volume_rtol: float = _DEFAULT_VOLUME_RTOL,
                      volume_atol: int | float = _DEFAULT_VOLUME_ATOL,
                      amount_rtol: float = _DEFAULT_AMOUNT_RTOL,
                      amount_atol: float = _DEFAULT_AMOUNT_ATOL) -> ReconcileResult:
    """D10 双源对账：export_log status 门 + 端点覆盖 + 对称日期集 + OHLCV 容差（spec §4.1 D10 / codex PF1-R8-F2/R6-F2/R10-F1/R11-F1）。"""
    _validate_reconcile_tolerances(price_rtol, volume_rtol, volume_atol, amount_rtol, amount_atol)
    # (a) export_log status 门：任一文件非 'ok' → fail-closed，即使 df 内部自洽
    if status_1m != "ok" or status_daily != "ok":
        return ReconcileResult(False, "export_log_not_ok")
    cov = compute_dense_coverage(df_1m)
    if not cov.complete_dates:
        return ReconcileResult(False, "no_dense_1m")
    daily_dates = sorted({trading_date(e) for e in df_daily["datetime"]})
    if not daily_dates or daily_dates[0] > cov.start_date or daily_dates[-1] < cov.end_date:
        return ReconcileResult(False, "daily_not_cover_dense")          # 端点覆盖
    dense = set(cov.complete_dates)
    daily_in_span = {d for d in daily_dates if cov.start_date <= d <= cov.end_date}
    if dense != daily_in_span:
        return ReconcileResult(False, "date_set_mismatch")              # 对称日期集
    # OHLCV 对账
    d1 = df_1m.copy(); d1["_d"] = d1["datetime"].map(trading_date)
    dly = df_daily.copy(); dly["_d"] = dly["datetime"].map(trading_date)
    dly_by = {r["_d"]: r for _, r in dly.iterrows()}
    for d, g in d1.groupby("_d"):
        if d not in dense:
            continue
        if not _day_ohlcv_matches(
            g, dly_by[d],
            price_rtol=price_rtol,
            volume_rtol=volume_rtol, volume_atol=volume_atol,
            amount_rtol=amount_rtol, amount_atol=amount_atol,
        ):
            return ReconcileResult(False, "ohlcv_mismatch")
    return ReconcileResult(True, "")
