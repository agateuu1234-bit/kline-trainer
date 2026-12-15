"""Version-pinned Unicode 16.0 UAX #29 extended grapheme cluster segmenter.

Pure-Python implementation with zero third-party dependencies, matching Swift
`String.count` extended grapheme cluster boundaries across Emoji ZWJ, Regional
Indicators, Hangul Jamo, Combining Marks, and UAX #29 GB9c Indic Conjuncts
(including exact separation between InCB=Linker, InCB=Extend e.g. U+0BCD,
and U+200C ZWNJ which has GCB=Extend yet InCB=None).
"""
from __future__ import annotations

from bisect import bisect_right
import unicodedata

# Tuple of closed inclusive intervals (start, end), strictly sorted & disjoint.
RangeTable = tuple[tuple[int, int], ...]

_ZWJ = 0x200D
_ZWNJ = 0x200C

# Unicode 16.0 InCB=Linker codepoints (GraphemeBreak / DerivedCoreProperties)
_INCB_LINKER: RangeTable = (
    (0x094D, 0x094D),  # Devanagari Virama
    (0x09CD, 0x09CD),  # Bengali Virama
    (0x0ACD, 0x0ACD),  # Gujarati Virama
    (0x0B4D, 0x0B4D),  # Oriya Virama
    (0x0C4D, 0x0C4D),  # Telugu Virama
    (0x0D4D, 0x0D4D),  # Malayalam Virama
)

# Unicode 16.0 InCB=Consonant ranges (six scripts participating in GB9c)
_INCB_CONSONANT: RangeTable = (
    (0x0915, 0x0939),
    (0x0958, 0x095F),
    (0x0978, 0x097F),
    (0x0995, 0x09A8),
    (0x09AA, 0x09B0),
    (0x09B2, 0x09B2),
    (0x09B6, 0x09B9),
    (0x09DC, 0x09DD),
    (0x09DF, 0x09DF),
    (0x09F0, 0x09F1),
    (0x0A95, 0x0AA8),
    (0x0AAA, 0x0AB0),
    (0x0AB2, 0x0AB3),
    (0x0AB5, 0x0AB9),
    (0x0AF9, 0x0AF9),
    (0x0B15, 0x0B28),
    (0x0B2A, 0x0B30),
    (0x0B32, 0x0B33),
    (0x0B35, 0x0B39),
    (0x0B5C, 0x0B5D),
    (0x0B5F, 0x0B5F),
    (0x0B71, 0x0B71),
    (0x0C15, 0x0C28),
    (0x0C2A, 0x0C39),
    (0x0C58, 0x0C5A),
    (0x0D15, 0x0D3A),
)

# Unicode 16.0 InCB=Extend = Mc/Mn/Me marks & ZWJ + Tamil Virama U+0BCD,
# strictly EXCLUDING U+200C ZWNJ (InCB=None) and Linker codepoints.
_TAMIL_VIRAMA = 0x0BCD

# Unicode 16.0 Extended_Pictographic key ranges (compact & exact for Emoji/Symbol clusters)
_EXTENDED_PICTOGRAPHIC: RangeTable = (
    (0x00A9, 0x00A9),
    (0x00AE, 0x00AE),
    (0x203C, 0x203C),
    (0x2049, 0x2049),
    (0x2122, 0x2122),
    (0x2139, 0x2139),
    (0x2194, 0x2199),
    (0x21A9, 0x21AA),
    (0x231A, 0x231B),
    (0x2328, 0x2328),
    (0x23CF, 0x23CF),
    (0x23E9, 0x23F3),
    (0x23F8, 0x23FA),
    (0x24C2, 0x24C2),
    (0x25AA, 0x25AB),
    (0x25B6, 0x25B6),
    (0x25C0, 0x25C0),
    (0x25FB, 0x25FE),
    (0x2600, 0x27BF),
    (0x2934, 0x2935),
    (0x2B05, 0x2B07),
    (0x2B1B, 0x2B1C),
    (0x2B50, 0x2B50),
    (0x2B55, 0x2B55),
    (0x3030, 0x3030),
    (0x303D, 0x303D),
    (0x3297, 0x3297),
    (0x3299, 0x3299),
    (0x1F000, 0x1FAFF),
)

_PREPEND_CODEPOINTS: frozenset[int] = frozenset(
    {
        0x0600, 0x0601, 0x0602, 0x0603, 0x0604, 0x0605, 0x06DD, 0x070F,
        0x0890, 0x0891, 0x08E2, 0x0D4E, 0x110BD, 0x110CD, 0x111C2, 0x111C3,
        0x1193F, 0x11941, 0x11A3A, 0x11A84, 0x11A85, 0x11A86, 0x11A87,
        0x11A88, 0x11A89, 0x11D46, 0x11F02,
    }
)

_SPACING_MARK_EXCEPTIONS: frozenset[int] = frozenset(
    {
        0x0E30, 0x0E32, 0x0E33, 0x0EB0, 0x0EB2, 0x0EB3,
    }
)

_EMOJI_MODIFIERS = (0x1F3FB, 0x1F3FF)
_VARIATION_SELECTORS = (0xFE00, 0xFE0F)
_VARIATION_SELECTORS_SUPP = (0xE0100, 0xE01EF)
_TAGS = (0xE0020, 0xE007F)

_CONTROL_EXCEPTIONS: frozenset[int] = frozenset(
    {
        0x000A, 0x000D, _ZWJ, _ZWNJ,
    }
)


def _in_ranges(cp: int, ranges: RangeTable) -> bool:
    idx = bisect_right(ranges, (cp, 0x110000)) - 1
    if idx < 0:
        return False
    start, end = ranges[idx]
    return start <= cp <= end


def _is_regional_indicator(cp: int) -> bool:
    return 0x1F1E6 <= cp <= 0x1F1FF


def _hangul_gcb(cp: int) -> str | None:
    if (0x1100 <= cp <= 0x115F) or (0xA960 <= cp <= 0xA97C):
        return "L"
    if (0x1160 <= cp <= 0x11A7) or (0xD7B0 <= cp <= 0xD7C6):
        return "V"
    if (0x11A8 <= cp <= 0x11FF) or (0xD7CB <= cp <= 0xD7FB):
        return "T"
    if 0xAC00 <= cp <= 0xD7A3:
        return "LV" if (cp - 0xAC00) % 28 == 0 else "LVT"
    return None


def _gcb(cp: int) -> str:
    if cp == 0x000D:
        return "CR"
    if cp == 0x000A:
        return "LF"
    if cp == _ZWJ:
        return "ZWJ"
    if cp in _PREPEND_CODEPOINTS:
        return "Prepend"
    if _is_regional_indicator(cp):
        return "RI"
    hangul = _hangul_gcb(cp)
    if hangul is not None:
        return hangul
    if (
        cp == _ZWNJ
        or (_EMOJI_MODIFIERS[0] <= cp <= _EMOJI_MODIFIERS[1])
        or (_VARIATION_SELECTORS[0] <= cp <= _VARIATION_SELECTORS[1])
        or (_VARIATION_SELECTORS_SUPP[0] <= cp <= _VARIATION_SELECTORS_SUPP[1])
        or (_TAGS[0] <= cp <= _TAGS[1])
    ):
        return "Extend"

    ch = chr(cp)
    cat = unicodedata.category(ch)
    if cat in ("Mn", "Me") or cp in (0x09BE, 0x09D7, 0x0B3E, 0x0B57, 0x0BBE, 0x0BD7, 0x0CC2, 0x0CD5, 0x0CD6, 0x0D3E, 0x0D57, 0x0DCF, 0x0DDF, 0x200C):
        return "Extend"
    if cat == "Mc" and cp not in _SPACING_MARK_EXCEPTIONS:
        return "SpacingMark"
    if cat in ("Zl", "Zp", "Cc", "Cf") and cp not in _CONTROL_EXCEPTIONS:
        return "Control"
    if cp in (0x2028, 0x2029, 0x0085):
        return "Control"
    return "Other"


def _is_incb_linker(cp: int) -> bool:
    return _in_ranges(cp, _INCB_LINKER)


def _is_incb_consonant(cp: int) -> bool:
    return _in_ranges(cp, _INCB_CONSONANT)


def _is_incb_extend(cp: int, gcb: str) -> bool:
    # Per Unicode 16.0 DerivedCoreProperties: InCB=Extend includes ZWJ and combining
    # marks (incl. U+0BCD TAMIL SIGN VIRAMA), but strictly excludes U+200C ZWNJ and
    # InCB=Linker codepoints.
    if cp == _ZWNJ or _is_incb_linker(cp):
        return False
    if cp == _TAMIL_VIRAMA or cp == _ZWJ:
        return True
    return gcb == "Extend" and unicodedata.category(chr(cp)) in ("Mn", "Me")


def grapheme_clusters(text: str) -> list[str]:
    """Split ``text`` into Unicode 16.0 UAX #29 extended grapheme clusters."""
    if not text:
        return []

    cps = [ord(ch) for ch in text]
    gcbs = [_gcb(cp) for cp in cps]

    clusters: list[str] = []
    start = 0

    ri_pair_open = gcbs[0] == "RI"
    # Emoji ZWJ sequence tracking: 0=none, 1=seen ExtPict (+ Extend*), 2=seen ZWJ
    extpict_state = 1 if _in_ranges(cps[0], _EXTENDED_PICTOGRAPHIC) else 0
    # Indic conjunct tracking (GB9c): 0=none, 1=Consonant (+ Extend*), 2=Linker (+ Extend|Linker*)
    incb_state = 1 if _is_incb_consonant(cps[0]) else 0

    for idx in range(1, len(cps)):
        prev_gcb = gcbs[idx - 1]
        cur_cp = cps[idx]
        cur_gcb = gcbs[idx]

        # Evaluate UAX #29 break rules GB3..GB999
        no_break = False
        if prev_gcb == "CR" and cur_gcb == "LF":  # GB3
            no_break = True
        elif prev_gcb in ("Control", "CR", "LF"):  # GB4
            no_break = False
        elif cur_gcb in ("Control", "CR", "LF"):  # GB5
            no_break = False
        elif prev_gcb == "L" and cur_gcb in ("L", "V", "LV", "LVT"):  # GB6
            no_break = True
        elif prev_gcb in ("LV", "V") and cur_gcb in ("V", "T"):  # GB7
            no_break = True
        elif prev_gcb in ("LVT", "T") and cur_gcb == "T":  # GB8
            no_break = True
        elif cur_gcb in ("Extend", "ZWJ"):  # GB9
            no_break = True
        elif cur_gcb == "SpacingMark":  # GB9a
            no_break = True
        elif prev_gcb == "Prepend":  # GB9b
            no_break = True
        elif incb_state == 2 and _is_incb_consonant(cur_cp):  # GB9c
            no_break = True
        elif extpict_state == 2 and _in_ranges(cur_cp, _EXTENDED_PICTOGRAPHIC):  # GB11
            no_break = True
        elif prev_gcb == "RI" and cur_gcb == "RI" and ri_pair_open:  # GB12/13
            no_break = True

        if not no_break:
            clusters.append(text[start:idx])
            start = idx

        # Update sequence automata for next boundary
        if cur_gcb == "RI":
            ri_pair_open = not ri_pair_open if no_break and prev_gcb == "RI" else True
        else:
            ri_pair_open = False

        if extpict_state == 1 and cur_gcb == "Extend":
            pass
        elif extpict_state == 1 and cur_gcb == "ZWJ":
            extpict_state = 2
        elif _in_ranges(cur_cp, _EXTENDED_PICTOGRAPHIC):
            extpict_state = 1
        else:
            extpict_state = 0

        if _is_incb_consonant(cur_cp):
            incb_state = 1
        elif incb_state in (1, 2) and _is_incb_linker(cur_cp):
            incb_state = 2
        elif incb_state in (1, 2) and _is_incb_extend(cur_cp, cur_gcb):
            pass
        else:
            incb_state = 0

    clusters.append(text[start:])
    return clusters


def grapheme_len(text: str) -> int:
    """Return UAX #29 extended grapheme cluster count (matching Swift `String.count`)."""
    return len(grapheme_clusters(text))
