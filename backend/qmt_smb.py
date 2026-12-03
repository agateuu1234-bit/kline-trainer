# backend/qmt_smb.py
"""SMB/UNC credential redaction, exception sanitization, and passwordless device checks."""
from __future__ import annotations

import re
import unicodedata

_SMB_UNC_START_RE = re.compile(r"(?i)(?:\b(?:smbs?|cifs)://|(?<![A-Za-z0-9_:])//|\\\\)")
_BARE_CRED_HOST_RE = re.compile(
    r"(?<![A-Za-z0-9_@])[^\s/\\<>:@]+:[^\s/\\]+@([^\s/\\]+)"
)
_UNSAFE_URI_CHARS = frozenset({'"', "'", "<", ">"})
_SAFE_HOST_RE = re.compile(r"^(?:[A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{1,5})?\Z")
_RAW_SMB_PREFIX_RE = re.compile(r"(?i)^(?:(?:smbs?|cifs)://|//|\\\\)")
_INLINE_CRED_RE = re.compile(
    r"(?i)\b(password|passwd|pwd|pass|secret|token|username|user)\s*=\s*([^\s,;\"'&]+)"
)


def has_raw_smb_prefix(raw: object) -> bool:
    """Return True when raw is a string beginning with an SMB URI or UNC prefix."""
    return isinstance(raw, str) and _RAW_SMB_PREFIX_RE.match(raw) is not None


def _line_end(text: str, pos: int) -> int:
    eol = len(text)
    for nl in ("\n", "\r"):
        idx = text.find(nl, pos)
        if idx >= 0:
            eol = min(eol, idx)
    return eol


def _consume_nonspace(text: str, pos: int, limit: int, *, stop_gt: bool) -> int:
    if stop_gt and text.startswith("<redacted>@", pos):
        pos = min(limit, pos + len("<redacted>@"))
    while pos < limit and text[pos] != " " and not (stop_gt and text[pos] == ">"):
        pos += 1
    return pos


def _has_unsafe_uri_chars(body: str, other_sep: str) -> bool:
    return any(
        ch in _UNSAFE_URI_CHARS
        or ch == other_sep
        or ch.isspace()
        or ord(ch) < 32
        or ord(ch) == 127
        for ch in body
    )


def _is_clean_host(host: str, other_sep: str) -> bool:
    return not _has_unsafe_uri_chars(host, other_sep) and _SAFE_HOST_RE.match(host) is not None


def _redact_smb_authority(authority: str, other_sep: str) -> str | None:
    if "@" not in authority:
        if ":" not in authority and _is_clean_host(authority, other_sep):
            return authority
        return None
    if authority.count("@") != 1:
        return None
    user_part, host_part = authority.split("@", 1)
    user_ok = user_part == "<redacted>" or not _has_unsafe_uri_chars(user_part, other_sep)
    if user_ok and _is_clean_host(host_part, other_sep):
        return f"<redacted>@{host_part}"
    return None


def _redact_strict_smb_token(prefix: str, body: str, sep: str) -> str | None:
    """Redact credentials only for strict, unambiguous SMB/UNC tokens; else None."""
    other_sep = "\\" if sep == "/" else "/"
    split_pos = body.find(sep)
    if split_pos <= 0 or (sep * 2) in body[split_pos:]:
        return None
    authority, rest = body[:split_pos], body[split_pos:]
    if _has_unsafe_uri_chars(rest, other_sep):
        return None
    redacted_auth = _redact_smb_authority(authority, other_sep)
    if redacted_auth is None:
        return None
    rest_clean = rest.split("?", 1)[0].split("#", 1)[0]
    return f"{prefix}{redacted_auth}{rest_clean}"


def _next_smb_start(text: str, pos: int, eol: int) -> int:
    for match in _SMB_UNC_START_RE.finditer(text, pos, eol):
        m_start = match.start()
        if m_start > pos and text[m_start - 1] == " ":
            return m_start
        if m_start > pos + 1 and text[m_start - 1] == "<" and text[m_start - 2] == " ":
            return m_start - 1
    return eol


def _has_valid_strict_boundary(
    text: str, tok_end: int, eol: int, *, stop_gt: bool, has_cred: bool
) -> bool:
    if (
        stop_gt
        and tok_end < eol
        and text[tok_end] == ">"
        and tok_end + 1 < eol
        and text[tok_end + 1] != " "
    ):
        return False
    return not (has_cred and "@" in text[tok_end : _next_smb_start(text, tok_end, eol)])


def _is_host_only_unc(prefix: str, body: str, sep: str, trailing: str) -> bool:
    return (
        "://" not in prefix
        and sep not in body
        and ":" not in body
        and "@" not in body
        and _SAFE_HOST_RE.match(body) is not None
        and "@" not in trailing
    )


def _redact_smb_unc_spans(text: str) -> str:
    out: list[str] = []
    pos = 0
    while True:
        match = _SMB_UNC_START_RE.search(text, pos)
        if match is None:
            out.append(text[pos:])
            return "".join(out)
        start = match.start()
        prefix = match.group(0)
        sep = "\\" if prefix == "\\\\" else "/"
        eol = _line_end(text, match.end())
        stop_gt = start > 0 and text[start - 1] == "<"
        tok_end = _consume_nonspace(text, match.end(), eol, stop_gt=stop_gt)
        body = text[match.end() : tok_end]
        out.append(text[pos:start])
        strict = _redact_strict_smb_token(prefix, body, sep)
        if strict is not None and _has_valid_strict_boundary(
            text, tok_end, eol, stop_gt=stop_gt, has_cred="<redacted>@" in strict
        ):
            out.append(strict)
            pos = tok_end
        elif _is_host_only_unc(prefix, body, sep, text[tok_end:eol]):
            out.append(f"{prefix}{body}")
            pos = tok_end
        else:
            out.append("<redacted-smb-uri>" if "://" in prefix else "<redacted-smb-unc>")
            pos = eol


def _redact_bare_cred(match: re.Match[str]) -> str:
    host = match.group(1)
    if _SAFE_HOST_RE.match(host) is not None:
        return f"<redacted>@{host}"
    return "<redacted>"


def redact_smb_credentials(text: str) -> str:
    """Strip SMB/UNC credentials strictly on safe URIs and fail closed to EOL otherwise."""
    if not isinstance(text, str) or not text:
        return "" if isinstance(text, str) else str(text)
    out = _redact_smb_unc_spans(text)
    out = _BARE_CRED_HOST_RE.sub(_redact_bare_cred, out)
    return _INLINE_CRED_RE.sub(lambda m: f"{m.group(1)}=<redacted>", out)


def sanitize_exception_text(exc: BaseException) -> str:
    """Render an exception chain (message, notes, cause, context) with credentials redacted."""
    parts: list[str] = []
    seen: set[int] = set()
    cur: BaseException | None = exc
    while cur is not None and id(cur) not in seen:
        seen.add(id(cur))
        parts.append(redact_smb_credentials(str(cur)))
        for note in getattr(cur, "__notes__", ()) or ():
            parts.append(redact_smb_credentials(str(note)))
        cur = cur.__cause__ if cur.__cause__ is not None else cur.__context__
    return " | ".join(p for p in parts if p)


def _check_smb_userinfo(userinfo: str, label: str) -> str | None:
    if not userinfo or ":" in userinfo:
        return f"{label} 凭据格式非法或包含密码"
    if ";" in userinfo:
        parts = userinfo.split(";")
        if len(parts) != 2 or not parts[0] or not parts[1]:
            return f"{label} 的 domain;user 段格式非法"
    return None


def _check_smb_authority(authority: str, label: str) -> tuple[str | None, str | None]:
    err: str | None = None
    host = authority
    if not authority:
        err = f"{label} 缺少主机名"
    elif any(ch.isspace() for ch in authority):
        err = f"{label} 的主机/凭据段不得包含空白字符"
    elif authority.count("@") > 1:
        err = f"{label} 的主机/凭据段不得包含多个 '@'"
    elif "@" in authority:
        userinfo, host = authority.split("@", 1)
        err = _check_smb_userinfo(userinfo, label)
    if err is not None:
        return None, err
    if not host or host in (".", "..") or ":" in host:
        return None, f"{label} 的主机名不合法"
    return host.lower(), None


def _has_control_chars(value: str) -> bool:
    return any(
        ord(ch) < 32 or ord(ch) == 127 or unicodedata.category(ch) in ("Cc", "Zl", "Zp")
        for ch in value
    )


def _check_smb_raw_chars(raw_device: object, label: str) -> str | None:
    if not isinstance(raw_device, str):
        return f"{label} 必须是字符串（实际类型 {type(raw_device).__name__}）"
    if not raw_device:
        return f"{label} 不能为空"
    if _has_control_chars(raw_device):
        return f"{label} 不得包含控制字符"
    if "?" in raw_device or "#" in raw_device or "\\" in raw_device:
        return f"{label} 不得包含 '?'、'#' 或 '\\\\'"
    if not raw_device.startswith("//"):
        return f"{label} 必须是无协议前缀的 //<server>/<share> 形式"
    return None


def check_smb_device(
    raw_device: object,
    *,
    label: str = "smb_device",
) -> tuple[str | None, str | None]:
    """Validate passwordless //server/share UNC strings without ever echoing input."""
    raw_err = _check_smb_raw_chars(raw_device, label)
    if raw_err is not None:
        return None, raw_err
    assert isinstance(raw_device, str)
    rest = raw_device[2:]
    if "/" not in rest:
        return None, f"{label} 必须包含共享路径 //<server>/<share>"
    authority, raw_share = rest.split("/", 1)
    host_lower, err = _check_smb_authority(authority, label)
    if host_lower is None:
        return None, err
    share_path = raw_share.rstrip("/")
    if not share_path or any(part in ("", ".", "..") for part in share_path.split("/")):
        return None, f"{label} 的共享路径不合法"
    return f"//{host_lower}/{share_path}", None


def redact_device_for_diagnostic(raw_device: object) -> str:
    """Return //<redacted>@host/share for valid passwordless UNC, else a fixed placeholder."""
    canonical, _ = check_smb_device(raw_device)
    if canonical is None:
        return "<redacted-invalid-device>"
    return f"//<redacted>@{canonical[2:]}"
