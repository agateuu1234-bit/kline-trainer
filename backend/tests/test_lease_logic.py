# backend/tests/test_lease_logic.py
from __future__ import annotations

import ast
import asyncio
import re
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import UUID

from app.lease_logic import (
    DEFAULT_TENANT_ID,
    LEASE_TTL,
    ConfirmOutcome,
    DownloadAuthorization,
    DownloadOutcome,
    RowState,
    decide_confirm,
    decide_download,
    format_expires_at,
    is_meta_selectable,
)
from app.lease_repo import InMemoryLeaseRepository, MetaRow, UserLeaseState

NOW = datetime(2026, 5, 22, 12, 30, 0, tzinfo=timezone.utc)
LID = UUID("6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d")
OTHER = UUID("11111111-2222-4333-8444-555566667777")
FUTURE = NOW + timedelta(minutes=5)
PAST = NOW - timedelta(minutes=5)


# ---- decide_confirm（D2 状态机；判定顺序：not_found → idempotent → invalid → commit）----
def test_confirm_row_missing_returns_not_found():
    assert decide_confirm(None, LID, NOW) is ConfirmOutcome.NOT_FOUND


def test_confirm_already_sent_same_lease_is_idempotent():
    row = RowState(status="sent", lease_id=LID, lease_expires_at=FUTURE)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.IDEMPOTENT_OK


def test_confirm_sent_idempotent_even_if_lease_expired():
    # 关键：已 sent 行即使 lease_expires_at 已过期，幂等检查仍先命中（不返 409）
    row = RowState(status="sent", lease_id=LID, lease_expires_at=PAST)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.IDEMPOTENT_OK


def test_confirm_lease_id_mismatch_is_invalid():
    row = RowState(status="reserved", lease_id=OTHER, lease_expires_at=FUTURE)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.LEASE_INVALID


def test_confirm_expired_lease_is_invalid():
    row = RowState(status="reserved", lease_id=LID, lease_expires_at=PAST)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.LEASE_INVALID


def test_confirm_completed_row_is_invalid():
    row = RowState(status="completed", lease_id=LID, lease_expires_at=FUTURE)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.LEASE_INVALID


def test_confirm_unsent_row_is_invalid():
    row = RowState(status="unsent", lease_id=None, lease_expires_at=None)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.LEASE_INVALID


def test_confirm_valid_reserved_commits_sent():
    row = RowState(status="reserved", lease_id=LID, lease_expires_at=FUTURE)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.COMMIT_SENT


def test_confirm_boundary_expires_equal_now_commits_sent():
    # confirm 用严格 `<`：lease_expires_at == now → NOT < now → 不因过期判 invalid；
    # 但 reserved 且 lease 匹配且未过期 → COMMIT_SENT（边界 == now 视为未过期）
    row = RowState(status="reserved", lease_id=LID, lease_expires_at=NOW)
    assert decide_confirm(row, LID, NOW) is ConfirmOutcome.COMMIT_SENT


# ---- decide_download（租约与受控兼容门禁）----
def test_decide_download_missing_catalog_returns_not_found():
    auth = decide_download(
        catalog_exists=False,
        file_path=None,
        content_hash=None,
        row=None,
        lease_id=LID,
        user_id="user_a",
        allow_leaseless=False,
        now=NOW,
    )
    assert auth == DownloadAuthorization(outcome=DownloadOutcome.NOT_FOUND)


def test_decide_download_leased_reserved_authorized_and_boundary():
    for exp in (FUTURE, NOW):
        auth = decide_download(
            catalog_exists=True,
            file_path="000001.SZ_1756656000.zip",
            content_hash="deadbeef",
            row=RowState(status="reserved", lease_id=LID, lease_expires_at=exp),
            lease_id=LID,
            user_id="user_a",
            allow_leaseless=False,
            now=NOW,
        )
        assert auth.outcome is DownloadOutcome.AUTHORIZED
        assert auth.file_path == "000001.SZ_1756656000.zip"
        assert auth.content_hash == "deadbeef"
        assert auth.lease_expires_at == exp
        assert auth.lease_id == LID
        assert auth.status == "reserved"


def test_decide_download_leased_blocks_sent_completed_mismatch_and_expired():
    cases = [
        None,
        RowState(status="reserved", lease_id=OTHER, lease_expires_at=FUTURE),
        RowState(status="reserved", lease_id=LID, lease_expires_at=PAST),
        RowState(status="sent", lease_id=LID, lease_expires_at=FUTURE),
        RowState(status="completed", lease_id=LID, lease_expires_at=FUTURE),
    ]
    for row in cases:
        auth = decide_download(
            catalog_exists=True,
            file_path="000001.SZ_1756656000.zip",
            content_hash="deadbeef",
            row=row,
            lease_id=LID,
            user_id="user_a",
            allow_leaseless=True,
            now=NOW,
        )
        assert auth.outcome is DownloadOutcome.LEASE_INVALID


def test_decide_download_leaseless_compat_scope():
    # 非默认租户或未启用 allow_leaseless 时一律拒绝
    assert (
        decide_download(
            catalog_exists=True,
            file_path="x.zip",
            content_hash="deadbeef",
            row=None,
            lease_id=None,
            user_id=DEFAULT_TENANT_ID,
            allow_leaseless=False,
            now=NOW,
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )
    assert (
        decide_download(
            catalog_exists=True,
            file_path="x.zip",
            content_hash="deadbeef",
            row=None,
            lease_id=None,
            user_id="jwt_user",
            allow_leaseless=True,
            now=NOW,
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )
    # DEFAULT_TENANT_ID + allow_leaseless=True：未完成行放行，completed 拒绝
    for row in (
        None,
        RowState(status="reserved", lease_id=LID, lease_expires_at=PAST),
        RowState(status="sent", lease_id=LID, lease_expires_at=PAST),
    ):
        assert (
            decide_download(
                catalog_exists=True,
                file_path="x.zip",
                content_hash="deadbeef",
                row=row,
                lease_id=None,
                user_id=DEFAULT_TENANT_ID,
                allow_leaseless=True,
                now=NOW,
            ).outcome
            is DownloadOutcome.AUTHORIZED
        )
    assert (
        decide_download(
            catalog_exists=True,
            file_path="x.zip",
            content_hash="deadbeef",
            row=RowState(status="completed", lease_id=LID, lease_expires_at=FUTURE),
            lease_id=None,
            user_id=DEFAULT_TENANT_ID,
            allow_leaseless=True,
            now=NOW,
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )


# ---- is_meta_selectable（D3 选择谓词；用 `<=`）----
def test_meta_unsent_selectable():
    assert is_meta_selectable("unsent", None, NOW) is True


def test_meta_reserved_expired_selectable():
    assert is_meta_selectable("reserved", PAST, NOW) is True


def test_meta_reserved_not_expired_not_selectable():
    assert is_meta_selectable("reserved", FUTURE, NOW) is False


def test_meta_reserved_expires_equal_now_selectable():
    # meta 用 `<=`：lease_expires_at == now → 视为已过期可重选（与 confirm 的 `<` 不对称）
    assert is_meta_selectable("reserved", NOW, NOW) is True


def test_meta_sent_and_completed_never_selectable():
    assert is_meta_selectable("sent", PAST, NOW) is False
    assert is_meta_selectable("completed", PAST, NOW) is False


# ---- format_expires_at（D4 契约修正：必须 Z 后缀、无小数秒）----
def test_format_expires_at_uses_z_suffix_no_fraction():
    s = format_expires_at(datetime(2026, 5, 22, 12, 45, 0, tzinfo=timezone.utc))
    assert s == "2026-05-22T12:45:00Z"
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", s)
    assert "+00:00" not in s


def test_format_expires_at_truncates_microseconds():
    s = format_expires_at(datetime(2026, 5, 22, 12, 45, 0, 123456, tzinfo=timezone.utc))
    assert s == "2026-05-22T12:45:00Z"


def test_format_expires_at_converts_non_utc_offset():
    # H2 防御：+08:00 的 20:45 = UTC 12:45（不能把 +08:00 wall-clock 直接贴 Z）
    from datetime import timezone as _tz

    beijing = _tz(timedelta(hours=8))
    s = format_expires_at(datetime(2026, 5, 22, 20, 45, 0, tzinfo=beijing))
    assert s == "2026-05-22T12:45:00Z"


def test_format_expires_at_naive_treated_as_utc():
    s = format_expires_at(datetime(2026, 5, 22, 12, 45, 0))   # naive → 视作 UTC
    assert s == "2026-05-22T12:45:00Z"


def test_lease_ttl_and_default_tenant_constants():
    assert LEASE_TTL == timedelta(minutes=10)
    assert DEFAULT_TENANT_ID == "anonymous_default"


# ---- InMemoryLeaseRepository 直测（稀疏 user_training_sets 状态，默认 DEFAULT_TENANT_ID）----
def _repo_with_rows():
    return InMemoryLeaseRepository(
        rows=[
            MetaRow(
                id=1,
                stock_code="600519",
                stock_name="贵州茅台",
                filename="600519_202001.zip",
                schema_version=1,
                content_hash="deadbeef",
                status="unsent",
                lease_id=None,
                lease_expires_at=None,
                file_path="000001.SZ_1756656000.zip",
            ),
            MetaRow(
                id=2,
                stock_code="000001",
                stock_name="平安银行",
                filename="000001_202103.zip",
                schema_version=1,
                content_hash="a0b1c2d3",
                status="unsent",
                lease_id=None,
                lease_expires_at=None,
                file_path="600519.SH_1762099200.zip",
            ),
        ],
        leases=[
            UserLeaseState(
                user_id=DEFAULT_TENANT_ID,
                training_set_id=2,
                status="sent",
                lease_id=LID,
                leased_at=NOW,
                lease_expires_at=FUTURE,
            )
        ],
    )


def test_inmemory_reserve_meta_marks_sparse_user_lease_and_returns_meta():
    repo = _repo_with_rows()
    assert repo.get_user_lease(1) is None  # 稀疏语义：未抽取前无行
    reserved = asyncio.run(repo.reserve_meta(count=5, lease_id=LID, expires_at=FUTURE, now=NOW))
    # 只有 id=1（无租约行）可选；id=2 对 DEFAULT_TENANT_ID 已 sent 不可选
    assert [r["id"] for r in reserved] == [1]
    assert reserved[0]["content_hash"] == "deadbeef"
    lease1 = repo.get_user_lease(1)
    assert lease1 is not None
    assert (
        lease1.user_id == DEFAULT_TENANT_ID
        and lease1.status == "reserved"
        and lease1.lease_id == LID
        and lease1.lease_expires_at == FUTURE
        and lease1.leased_at == NOW
        and lease1.completed_at is None
    )
    # 公共只读目录行不被写入租约状态，且其他租户仍不受影响
    assert repo._catalog_by_id(1).status == "unsent"
    assert repo.get_user_lease(1, user_id="other_tenant") is None


def test_inmemory_reserve_meta_respects_count_upper_bound():
    repo = _repo_with_rows()
    reserved = asyncio.run(repo.reserve_meta(count=0, lease_id=LID, expires_at=FUTURE, now=NOW))
    assert reserved == []   # count=0 → 空（partial/empty 合法）
    assert repo.get_user_lease(1) is None


def test_inmemory_confirm_commit_then_idempotent():
    repo = _repo_with_rows()
    # 未预占的已有目录行 confirm 返回 LEASE_INVALID（非 NOT_FOUND）
    assert asyncio.run(repo.confirm(1, LID, NOW)) is ConfirmOutcome.LEASE_INVALID

    asyncio.run(repo.reserve_meta(count=1, lease_id=LID, expires_at=FUTURE, now=NOW))
    o1 = asyncio.run(repo.confirm(1, LID, NOW))
    assert o1 is ConfirmOutcome.COMMIT_SENT
    assert repo.get_user_lease(1).status == "sent"
    o2 = asyncio.run(repo.confirm(1, LID, NOW))     # 重复
    assert o2 is ConfirmOutcome.IDEMPOTENT_OK
    assert repo.get_user_lease(1).status == "sent"


def test_inmemory_confirm_unknown_id_not_found():
    repo = _repo_with_rows()
    assert asyncio.run(repo.confirm(999, LID, NOW)) is ConfirmOutcome.NOT_FOUND


def test_inmemory_file_path_lookup_and_authorize_download():
    repo = _repo_with_rows()
    assert asyncio.run(repo.get_file_path(1)) == "000001.SZ_1756656000.zip"
    assert asyncio.run(repo.get_file_path(999)) is None

    # 未预占且不启用 leaseless → LEASE_INVALID；启用 compat leaseless → AUTHORIZED
    denied = asyncio.run(
        repo.authorize_download(1, lease_id=None, allow_leaseless=False, now=NOW)
    )
    assert denied.outcome is DownloadOutcome.LEASE_INVALID

    compat_ok = asyncio.run(
        repo.authorize_download(1, lease_id=None, allow_leaseless=True, now=NOW)
    )
    assert compat_ok.outcome is DownloadOutcome.AUTHORIZED
    assert compat_ok.file_path == "000001.SZ_1756656000.zip"
    assert compat_ok.content_hash == "deadbeef"

    # 预占后持 lease_id 可授权；confirm 转 sent 后持 lease_id 被拒绝
    asyncio.run(repo.reserve_meta(count=1, lease_id=LID, expires_at=FUTURE, now=NOW))
    leased_ok = asyncio.run(
        repo.authorize_download(1, lease_id=LID, allow_leaseless=False, now=NOW)
    )
    assert leased_ok.outcome is DownloadOutcome.AUTHORIZED
    assert leased_ok.lease_expires_at == FUTURE
    assert leased_ok.lease_id == LID
    assert leased_ok.status == "reserved"

    assert asyncio.run(repo.confirm(1, LID, NOW)) is ConfirmOutcome.COMMIT_SENT
    after_confirm = asyncio.run(
        repo.authorize_download(1, lease_id=LID, allow_leaseless=False, now=NOW)
    )
    assert after_confirm.outcome is DownloadOutcome.LEASE_INVALID

    missing = asyncio.run(
        repo.authorize_download(999, lease_id=LID, allow_leaseless=True, now=NOW)
    )
    assert missing.outcome is DownloadOutcome.NOT_FOUND


def test_runtime_training_sets_sql_explicitly_qualifies_public_schema():
    """AsyncpgLeaseRepository、scheduler_main、generate_training_sets 与 import_csv 中的全部 SQL
    必须显式限定 public.training_sets 与 public.user_training_sets，避免 search_path 漂移。"""
    backend_dir = Path(__file__).resolve().parent.parent
    ts_word_re = re.compile(r"\btraining_sets\b")
    bare_ts_re = re.compile(r"(?<!\.)\btraining_sets\b")
    uts_word_re = re.compile(r"\buser_training_sets\b")
    bare_uts_re = re.compile(r"(?<!\.)\buser_training_sets\b")

    lease_src = (backend_dir / "app" / "lease_repo.py").read_text(encoding="utf-8")
    lease_tree = ast.parse(lease_src)
    cls_node = next(
        n for n in lease_tree.body
        if isinstance(n, ast.ClassDef) and n.name == "AsyncpgLeaseRepository"
    )
    lease_ts_sqls = [
        node.value for node in ast.walk(cls_node)
        if isinstance(node, ast.Constant)
        and isinstance(node.value, str)
        and ts_word_re.search(node.value)
    ]
    lease_uts_sqls = [
        node.value for node in ast.walk(cls_node)
        if isinstance(node, ast.Constant)
        and isinstance(node.value, str)
        and uts_word_re.search(node.value)
    ]
    assert len(lease_ts_sqls) >= 5
    assert len(lease_uts_sqls) >= 5
    for sql in lease_ts_sqls:
        assert "public.training_sets" in sql, f"lease_repo SQL 未限定 public.training_sets: {sql!r}"
        assert not bare_ts_re.search(sql), f"lease_repo SQL 仍含裸 training_sets: {sql!r}"
    for sql in lease_uts_sqls:
        assert "public.user_training_sets" in sql, f"lease_repo SQL 未限定 public.user_training_sets: {sql!r}"
        assert not bare_uts_re.search(sql), f"lease_repo SQL 仍含裸 user_training_sets: {sql!r}"

    sched_main_src = (backend_dir / "app" / "scheduler_main.py").read_text(encoding="utf-8")
    sched_main_tree = ast.parse(sched_main_src)
    sched_uts_sqls = [
        node.value for node in ast.walk(sched_main_tree)
        if isinstance(node, ast.Constant)
        and isinstance(node.value, str)
        and uts_word_re.search(node.value)
    ]
    assert sched_uts_sqls, "scheduler_main 缺少 public.user_training_sets 启动门禁 SQL"
    for sql in sched_uts_sqls:
        assert "public.user_training_sets" in sql, f"scheduler_main SQL 未限定 public.: {sql!r}"
        assert not bare_uts_re.search(sql), f"scheduler_main SQL 仍含裸 user_training_sets: {sql!r}"

    gen_src = (backend_dir / "generate_training_sets.py").read_text(encoding="utf-8")
    gen_tree = ast.parse(gen_src)
    checked_funcs = {"_fetch_existing_starts", "_exists_start", "_register_training_set"}
    found_funcs = set()
    for node in gen_tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name in checked_funcs:
            found_funcs.add(node.name)
            doc = ast.get_docstring(node, clean=False)
            sql_literals = [
                c.value for c in ast.walk(node)
                if isinstance(c, ast.Constant)
                and isinstance(c.value, str)
                and c.value != doc
                and ts_word_re.search(c.value)
            ]
            assert sql_literals, f"{node.name} 缺少 training_sets SQL 字面量"
            for sql in sql_literals:
                assert "public.training_sets" in sql, f"{node.name} SQL 未限定 public.: {sql!r}"
                assert not bare_ts_re.search(sql), f"{node.name} SQL 仍含裸 training_sets: {sql!r}"
    assert found_funcs == checked_funcs

    import_src = (backend_dir / "import_csv.py").read_text(encoding="utf-8")
    import_tree = ast.parse(import_src)
    write_fn = next(
        n for n in import_tree.body
        if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n.name == "write_qmt_stock"
    )
    import_doc = ast.get_docstring(write_fn, clean=False)
    import_sqls = [
        c.value for c in ast.walk(write_fn)
        if isinstance(c, ast.Constant)
        and isinstance(c.value, str)
        and c.value != import_doc
        and ts_word_re.search(c.value)
    ]
    assert import_sqls, "write_qmt_stock 缺少 training_sets 互锁 SQL"
    for sql in import_sqls:
        assert "public.training_sets" in sql, f"write_qmt_stock SQL 未限定 public.: {sql!r}"
        assert not bare_ts_re.search(sql), f"write_qmt_stock SQL 仍含裸 training_sets: {sql!r}"
