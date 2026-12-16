"""B-path immutable chart/indicator/skin/slot/namespace constants and field specs."""
from __future__ import annotations

VALID_MAIN_INDICATORS = frozenset(
    {
        "ma",
        "ema",
        "wma",
        "tema",
        "hma",
        "boll",
        "bbi",
        "sar",
        "superTrend",
        "kc",
        "dc",
        "env",
        "vwap",
    }
)
VALID_SUB_CHART_INDICATORS = frozenset(
    {
        "none",
        "vol",
        "obv",
        "vr",
        "mfi",
        "cmf",
        "emv",
        "macd",
        "atr",
        "dmi",
        "dma",
        "trix",
        "mtm",
        "kdj",
        "rsi",
        "wr",
        "cci",
        "bias",
        "roc",
        "stochRSI",
        "psy",
        "arbr",
        "cr",
    }
)
VALID_INDICATOR_DASH_STYLES = frozenset(
    {"solid", "dashed", "longDashed", "dotted", "dashDot", "dashDotDot"}
)
VALID_VWAP_MODES = frozenset({"sessionDaily", "rolling"})

VALID_DISPLAY_MODES = ("system", "light", "dark")
VALID_CHART_SKINS = ("normal", "biReport", "grafana", "inkPaper")
VALID_COPY_SANITIZATION_MODES = ("colorsOnly", "neutralTerms")
VALID_PENDING_SLOTS = ("pending_training", "pending_replay")
VALID_B_NAMESPACES = ("settings", "pending_states", "review_archives")

VALID_CANDLE_GLYPH_STYLES = (
    "allSolid",
    "hollowUpSolidDown",
    "allHollow",
    "bodyOnlyNoWick",
    "ohlcBar",
    "heikinAshi",
    "tightWaterfallBlocks",
    "roundedCapsule",
    "dumbbell",
    "ellipseBubble",
    "soft3DCylinder",
    "stepRibbonBlocks",
    "extremeEnvelope",
    "openCloseRibbon",
    "closeLineExtremeDots",
    "ecgPathLine",
    "statisticalErrorBar",
    "horizontalDash",
    "directionalChevron",
)

VALID_SUB_CHART_BAR_STYLES = (
    "classicBars",
    "tightGaplessBars",
    "gaplessStepArea",
    "continuousMountain",
    "symmetricZeroWave",
    "compactHeatmapStrip",
    "lollipopPins",
)

MAIN_CHART_STORAGE_REQUIRED_KEYS = frozenset(
    {
        "nakedMode",
        "mainOrder",
        "maLines",
        "emaLines",
        "wmaLines",
        "temaLines",
        "hmaLines",
        "boll",
        "bbi",
        "sar",
        "superTrend",
        "kc",
        "dc",
        "env",
        "vwap",
    }
)

MAIN_OVERLAY_FIELD_SPECS: dict[str, dict[str, str]] = {
    "boll": {
        "isEnabled": "bool",
        "period": "int",
        "multiplier": "float",
        "upperStyle": "lineStyle",
        "midStyle": "lineStyle",
        "lowerStyle": "lineStyle",
    },
    "bbi": {
        "isEnabled": "bool",
        "p1": "int",
        "p2": "int",
        "p3": "int",
        "p4": "int",
        "lineStyle": "lineStyle",
    },
    "sar": {
        "isEnabled": "bool",
        "afStep": "float",
        "afMax": "float",
        "pointStyle": "pointStyle",
    },
    "superTrend": {
        "isEnabled": "bool",
        "atrPeriod": "int",
        "multiplier": "float",
        "upStyle": "lineStyle",
        "downStyle": "lineStyle",
    },
    "kc": {
        "isEnabled": "bool",
        "emaPeriod": "int",
        "atrPeriod": "int",
        "multiplier": "float",
        "upperStyle": "lineStyle",
        "midStyle": "lineStyle",
        "lowerStyle": "lineStyle",
    },
    "dc": {
        "isEnabled": "bool",
        "period": "int",
        "upperStyle": "lineStyle",
        "midStyle": "lineStyle",
        "lowerStyle": "lineStyle",
    },
    "env": {
        "isEnabled": "bool",
        "period": "int",
        "shiftPercent": "float",
        "useEMA": "bool",
        "upperStyle": "lineStyle",
        "midStyle": "lineStyle",
        "lowerStyle": "lineStyle",
    },
    "vwap": {
        "isEnabled": "bool",
        "mode": "vwapMode",
        "rollingPeriod": "int",
        "lineStyle": "lineStyle",
    },
}

SUB_PARAM_FIELD_SPECS: dict[str, dict[str, str]] = {
    "vol": {"maLines": "maSlots"},
    "macd": {
        "fast": "int",
        "slow": "int",
        "signal": "int",
        "difStyle": "lineStyle",
        "deaStyle": "lineStyle",
    },
    "kdj": {
        "period": "int",
        "kSmooth": "int",
        "dSmooth": "int",
        "kStyle": "lineStyle",
        "dStyle": "lineStyle",
        "jStyle": "lineStyle",
    },
    "rsi": {"lines": "maSlots"},
    "wr": {"lines": "maSlots"},
    "atr": {"period": "int", "lineStyle": "lineStyle"},
    "obv": {
        "maEnabled": "bool",
        "maPeriod": "int",
        "obvStyle": "lineStyle",
        "maStyle": "lineStyle",
    },
    "cci": {"period": "int", "lineStyle": "lineStyle"},
    "dmi": {
        "diPeriod": "int",
        "adxPeriod": "int",
        "pdiStyle": "lineStyle",
        "mdiStyle": "lineStyle",
        "adxStyle": "lineStyle",
        "adxrStyle": "lineStyle",
    },
    "bias": {"lines": "maSlots"},
    "dma": {
        "shortPeriod": "int",
        "longPeriod": "int",
        "signalPeriod": "int",
        "difStyle": "lineStyle",
        "amaStyle": "lineStyle",
    },
    "trix": {
        "period": "int",
        "signalPeriod": "int",
        "trixStyle": "lineStyle",
        "trmaStyle": "lineStyle",
    },
    "mtm": {
        "period": "int",
        "maPeriod": "int",
        "mtmStyle": "lineStyle",
        "maStyle": "lineStyle",
    },
    "roc": {"period": "int", "maPeriod": "int", "rocStyle": "lineStyle", "maStyle": "lineStyle"},
    "stochRSI": {
        "rsiPeriod": "int",
        "stochPeriod": "int",
        "kSmooth": "int",
        "dSmooth": "int",
        "kStyle": "lineStyle",
        "dStyle": "lineStyle",
    },
    "vr": {"period": "int", "maPeriod": "int", "vrStyle": "lineStyle", "maStyle": "lineStyle"},
    "mfi": {"period": "int", "lineStyle": "lineStyle"},
    "cmf": {"period": "int", "lineStyle": "lineStyle"},
    "psy": {"period": "int", "maPeriod": "int", "psyStyle": "lineStyle", "maStyle": "lineStyle"},
    "arbr": {"period": "int", "arStyle": "lineStyle", "brStyle": "lineStyle"},
    "cr": {
        "period": "int",
        "ma1Period": "int",
        "ma2Period": "int",
        "ma3Period": "int",
        "crStyle": "lineStyle",
        "ma1Style": "lineStyle",
        "ma2Style": "lineStyle",
        "ma3Style": "lineStyle",
    },
    "emv": {"period": "int", "maPeriod": "int", "emvStyle": "lineStyle", "maStyle": "lineStyle"},
}
