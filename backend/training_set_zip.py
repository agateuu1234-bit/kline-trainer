# backend/training_set_zip.py
"""Bounded, fail-closed ZIP container and regular-file reader for training sets."""
from __future__ import annotations

import io
import os
from pathlib import Path
import re
import stat
import struct
from typing import Any
import zipfile
import zlib

from app.training_set_paths import (
    InvalidTrainingSetPathError,
    validate_relative_file_path,
)
from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    NotARegularFileError,
    PathDisciplineError,
    PathEscapeError,
    close_fd_or_note,
    open_regular_probe,
    open_root,
)

MAX_ZIP_BYTES = 64 * 1024 * 1024
MAX_DB_UNCOMPRESSED_BYTES = 64 * 1024 * 1024
_READ_CHUNK_BYTES = 64 * 1024
_ALLOWED_ZIP_COMPRESS_TYPES = frozenset({zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED})
_LOCAL_FILE_HEADER_STRUCT = struct.Struct("<4sHHHHHIIIHH")
_CENTRAL_DIR_HEADER_STRUCT = struct.Struct("<4sHHHHHHIIIHHHHHII")
_ZIP_FILENAME_RE = re.compile(r"^([0-9]{6}\.(?:SH|SZ|BJ))_([0-9]+)\.zip$", re.ASCII)


class TrainingSetValidationError(ValueError):
    """Raised when a training-set archive fails safety, schema, or iOS checks."""


def parse_zip_filename(name: str) -> tuple[str, int]:
    """Validate single-layer training-set ``.zip`` filename and extract key."""
    try:
        validated = validate_relative_file_path(name)
    except InvalidTrainingSetPathError as exc:
        raise TrainingSetValidationError(f"非法训练组文件名 {name!r}: {exc}") from exc
    match = _ZIP_FILENAME_RE.fullmatch(validated)
    if match is None:
        raise TrainingSetValidationError(
            f"训练组文件名 {name!r} 不符合 <CODE>.<MKT>_<start_datetime>.zip 格式"
        )
    stock_code = match.group(1)
    start_datetime = int(match.group(2))
    if start_datetime <= 0:
        raise TrainingSetValidationError(f"文件名起点时间戳必须 > 0: {name!r}")
    return stock_code, start_datetime


def _read_bounded_fd(fd: int, st: os.stat_result, max_bytes: int, label: str, name: str) -> bytes:
    if not stat.S_ISREG(st.st_mode):
        raise NotARegularFileError(name, st)
    if st.st_size > max_bytes:
        raise TrainingSetValidationError(f"{label} 体积超限: {st.st_size} > {max_bytes}")
    buf = bytearray()
    while chunk := os.read(fd, _READ_CHUNK_BYTES):
        if len(buf) + len(chunk) > max_bytes:
            raise TrainingSetValidationError(f"{label} 实际读取字节超限 (> {max_bytes})")
        buf.extend(chunk)
    return bytes(buf)


def read_regular_under_fd(
    dir_fd: int,
    name: str,
    *,
    max_bytes: int = MAX_ZIP_BYTES,
    label: str = "file",
) -> bytes:
    """Safely read a non-symlink regular file relative to ``dir_fd``."""
    try:
        fd, st = open_regular_probe(dir_fd, name, flags=os.O_RDONLY)
        with CloseFd(fd):
            return _read_bounded_fd(fd, st, max_bytes, label, name)
    except TrainingSetValidationError:
        raise
    except (
        OSError,
        BoundaryError,
        NotARegularFileError,
        PathDisciplineError,
        PathEscapeError,
        ValueError,
    ) as exc:
        raise TrainingSetValidationError(f"无法安全读取 {label} {name}: {exc}") from exc


def read_regular_file_bytes(
    path: Path, *, max_bytes: int = MAX_ZIP_BYTES, label: str = "file"
) -> bytes:
    """Safely read a non-symlink regular file with bounded size."""
    if not path.is_absolute():
        raise TrainingSetValidationError(f"{label} 路径必须是绝对路径: {path!r}")
    dir_fd = -1
    pending: BaseException | None = None
    try:
        dir_fd = open_root(str(path.parent), create_leaf=False)
        return read_regular_under_fd(
            dir_fd, path.name, max_bytes=max_bytes, label=label
        )
    except TrainingSetValidationError as exc:
        pending = exc
        raise
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError, ValueError) as exc:
        wrapped = TrainingSetValidationError(f"无法安全读取 {label} {path}: {exc}")
        pending = wrapped
        raise wrapped from exc
    finally:
        if dir_fd >= 0:
            close_fd_or_note(dir_fd, pending)


def _decode_zip_name(name_bytes: bytes, flag_bits: int, label: str) -> str:
    if b"\x00" in name_bytes:
        raise TrainingSetValidationError(f"{label}包含非法 NUL 字节")
    encoding = "utf-8" if (flag_bits & 0x800) else "cp437"
    try:
        return name_bytes.decode(encoding)
    except UnicodeDecodeError as exc:
        raise TrainingSetValidationError(f"{label}解码失败: {exc}") from exc


def _verify_zip_local_sizes(
    info: zipfile.ZipInfo,
    *,
    local_flag: int,
    local_crc: int,
    local_csize: int,
    local_fsize: int,
) -> None:
    if (local_flag & 0x8) == 0:
        if (
            local_crc != info.CRC
            or local_csize != info.compress_size
            or local_fsize != info.file_size
        ):
            raise TrainingSetValidationError(
                f"ZIP 本地文件头与中央目录摘要/体积不一致: {info.filename!r}"
            )
        return
    if (
        local_crc not in (0, info.CRC)
        or local_csize not in (0, info.compress_size)
        or local_fsize not in (0, info.file_size)
    ):
        raise TrainingSetValidationError(
            f"ZIP 本地文件头数据描述符前字段与中央目录冲突: {info.filename!r}"
        )


def _read_single_cd_header(
    raw_zip: bytes, zf: zipfile.ZipFile, expected_db_name: str
) -> tuple[int, bytes]:
    cd_offset = zf.start_dir
    if not isinstance(cd_offset, int) or cd_offset < 0:
        raise TrainingSetValidationError(f"ZIP 中央目录偏移无效或越界: {cd_offset!r}")
    cd_end = cd_offset + _CENTRAL_DIR_HEADER_STRUCT.size
    if cd_end > len(raw_zip):
        raise TrainingSetValidationError(f"ZIP 中央目录偏移无效或越界: {cd_offset!r}")
    unpacked = _CENTRAL_DIR_HEADER_STRUCT.unpack_from(raw_zip, cd_offset)
    cd_sig, cd_flag = unpacked[0], unpacked[3]
    cd_fname_len, cd_extra_len, cd_comment_len = unpacked[10], unpacked[11], unpacked[12]
    if cd_sig != b"PK\x01\x02":
        raise TrainingSetValidationError("ZIP 中央目录文件头签名无效")
    cd_name_end = cd_end + cd_fname_len
    if cd_name_end + cd_extra_len + cd_comment_len > len(raw_zip):
        raise TrainingSetValidationError("ZIP 中央目录条目长度越界")
    cd_name_bytes = raw_zip[cd_end:cd_name_end]
    cd_name = _decode_zip_name(cd_name_bytes, cd_flag, "ZIP 中央目录文件名")
    if cd_name != expected_db_name:
        raise TrainingSetValidationError(
            f"ZIP 中央目录原始文件名 {cd_name!r} 与期望 {expected_db_name!r} 不一致"
        )
    return cd_offset, cd_name_bytes


def _verify_local_name(
    local_name_bytes: bytes,
    local_flag: int,
    info: zipfile.ZipInfo,
    cd_name_bytes: bytes,
) -> None:
    if b"\x00" in local_name_bytes or local_name_bytes != cd_name_bytes:
        raise TrainingSetValidationError(
            "ZIP 本地文件名与中央目录原始字节不一致或包含非法 NUL 字节"
        )
    local_name = _decode_zip_name(local_name_bytes, local_flag, "ZIP 本地文件名")
    if local_name != info.filename:
        raise TrainingSetValidationError(
            f"ZIP 本地文件名 {local_name!r} 与中央目录 {info.filename!r} 不一致"
        )


def _verify_local_header_fields(
    raw_zip: bytes, info: zipfile.ZipInfo, cd_offset: int
) -> tuple[int, int, int, int]:
    offset = info.header_offset
    hdr_end = offset + _LOCAL_FILE_HEADER_STRUCT.size
    if offset < 0 or hdr_end > cd_offset:
        raise TrainingSetValidationError(
            f"ZIP 本地文件头偏移越界或与中央目录重叠: {offset}"
        )
    unpacked = _LOCAL_FILE_HEADER_STRUCT.unpack_from(raw_zip, offset)
    sig, local_flag, local_method = unpacked[0], unpacked[2], unpacked[3]
    local_crc, local_csize, local_fsize = unpacked[6], unpacked[7], unpacked[8]
    fname_len, extra_len = unpacked[9], unpacked[10]
    if sig != b"PK\x03\x04":
        raise TrainingSetValidationError("ZIP 本地文件头签名无效")
    if (local_flag & 0x1) != 0 or local_flag != info.flag_bits:
        raise TrainingSetValidationError("ZIP 本地文件头标志与中央目录不一致")
    if local_method != info.compress_type:
        raise TrainingSetValidationError(
            f"ZIP 本地压缩方式 {local_method} 与中央目录 {info.compress_type} 不一致"
        )
    _verify_zip_local_sizes(
        info,
        local_flag=local_flag,
        local_crc=local_crc,
        local_csize=local_csize,
        local_fsize=local_fsize,
    )
    return hdr_end, local_flag, fname_len, extra_len


def _verify_zip_local_header(
    raw_zip: bytes,
    info: zipfile.ZipInfo,
    *,
    cd_offset: int,
    cd_name_bytes: bytes,
) -> int:
    if info.compress_type not in _ALLOWED_ZIP_COMPRESS_TYPES:
        raise TrainingSetValidationError(
            f"ZIP 压缩方式 {info.compress_type} 不受 iOS 支持（仅支持 STORED/DEFLATED）"
        )
    if (info.flag_bits & 0x1) != 0:
        raise TrainingSetValidationError("拒绝加密 ZIP 条目")
    hdr_end, local_flag, fname_len, extra_len = _verify_local_header_fields(
        raw_zip, info, cd_offset
    )
    name_end = hdr_end + fname_len
    data_start = name_end + extra_len
    if name_end > cd_offset or data_start + info.compress_size > cd_offset:
        raise TrainingSetValidationError("ZIP 本地头或压缩数据区与中央目录重叠或越界")
    _verify_local_name(raw_zip[hdr_end:name_end], local_flag, info, cd_name_bytes)
    return data_start


def _write_bounded_decomp_out(
    out: bytes, dst: Any, total: int, crc: int, max_bytes: int
) -> tuple[int, int]:
    if not out:
        return total, crc
    next_total = total + len(out)
    if next_total > max_bytes:
        raise TrainingSetValidationError(f"SQLite 实际解压体积超限 (> {max_bytes})")
    dst.write(out)
    return next_total, zlib.crc32(out, crc)


def _decompress_raw_deflate_bounded(
    compressed: memoryview, dst: Any, max_bytes: int
) -> tuple[int, int]:
    decomp = zlib.decompressobj(-zlib.MAX_WBITS)
    total = 0
    crc = 0
    pos = 0
    nbytes = len(compressed)

    while pos < nbytes or decomp.unconsumed_tail:
        if decomp.eof:
            raise TrainingSetValidationError("ZIP DEFLATE 流结束后存在多余压缩数据")
        if decomp.unconsumed_tail:
            chunk = decomp.unconsumed_tail
        else:
            end_pos = min(pos + _READ_CHUNK_BYTES, nbytes)
            chunk = bytes(compressed[pos:end_pos])
            pos = end_pos
        budget = min(_READ_CHUNK_BYTES, (max_bytes - total) + 1)
        out = decomp.decompress(chunk, budget)
        total, crc = _write_bounded_decomp_out(out, dst, total, crc, max_bytes)

    while tail := decomp.flush(min(_READ_CHUNK_BYTES, (max_bytes - total) + 1)):
        total, crc = _write_bounded_decomp_out(tail, dst, total, crc, max_bytes)

    if not decomp.eof:
        raise TrainingSetValidationError("ZIP DEFLATE 流未完整结束")
    if decomp.unused_data:
        raise TrainingSetValidationError("ZIP DEFLATE 流结束后存在多余压缩数据")
    return total, crc & 0xFFFFFFFF


def _extract_member_payload(
    compressed: memoryview, info: zipfile.ZipInfo, db_path: Path, max_bytes: int
) -> tuple[int, int]:
    if info.compress_type == zipfile.ZIP_STORED:
        total = len(compressed)
        if total > max_bytes:
            raise TrainingSetValidationError(f"SQLite 实际解压体积超限 (> {max_bytes})")
        with open(db_path, "wb") as dst:
            dst.write(compressed)
        return total, zlib.crc32(compressed) & 0xFFFFFFFF

    try:
        with open(db_path, "wb") as dst:
            return _decompress_raw_deflate_bounded(compressed, dst, max_bytes)
    except (zlib.error, EOFError) as exc:
        raise TrainingSetValidationError(f"ZIP 条目损坏: {exc}") from exc


def extract_single_sqlite_member(
    raw_zip: bytes,
    expected_db_name: str,
    dest_dir: Path,
    *,
    max_uncompressed_bytes: int = MAX_DB_UNCOMPRESSED_BYTES,
) -> Path:
    """Validate single-member ZIP invariants and extract SQLite with bounded output."""
    try:
        zf = zipfile.ZipFile(io.BytesIO(raw_zip), mode="r")
    except (zipfile.BadZipFile, zlib.error, EOFError, RuntimeError, UnicodeDecodeError) as exc:
        raise TrainingSetValidationError(f"ZIP 文件损坏: {exc}") from exc

    with zf:
        infos = zf.infolist()
        if len(infos) != 1:
            raise TrainingSetValidationError(
                f"ZIP 必须且只能包含 1 个成员，实得 {len(infos)}"
            )
        info = infos[0]
        if info.is_dir() or info.filename != expected_db_name:
            raise TrainingSetValidationError(
                f"ZIP 成员名必须为 {expected_db_name!r}，实得 {info.filename!r}"
            )
        mode = info.external_attr >> 16
        file_fmt = stat.S_IFMT(mode)
        if file_fmt != 0 and not stat.S_ISREG(mode):
            raise TrainingSetValidationError(
                f"ZIP 成员 {info.filename!r} 非普通文件 (mode={oct(mode)})"
            )
        cd_offset, cd_name_bytes = _read_single_cd_header(raw_zip, zf, expected_db_name)
        data_start = _verify_zip_local_header(
            raw_zip, info, cd_offset=cd_offset, cd_name_bytes=cd_name_bytes
        )
        if info.file_size > max_uncompressed_bytes:
            raise TrainingSetValidationError(
                f"SQLite 声明解压体积超限: {info.file_size} > {max_uncompressed_bytes}"
            )
        db_path = dest_dir / expected_db_name
        compressed = memoryview(raw_zip)[data_start : data_start + info.compress_size]
        total, actual_crc = _extract_member_payload(
            compressed, info, db_path, max_uncompressed_bytes
        )
        if total != info.file_size or actual_crc != info.CRC:
            raise TrainingSetValidationError(
                f"ZIP 解压字节数/CRC 与声明不一致 (size {total}!={info.file_size}, "
                f"crc {actual_crc:#x}!={info.CRC:#x})"
            )
        return db_path
