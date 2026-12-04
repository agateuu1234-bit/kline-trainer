# backend/app/routes.py
# Spec: kline_trainer_modules_v1.4.md §四 B3 (L755-808) + M0.2 (L351-393) + backend/openapi.yaml
#
# FastAPI 路由层（D1）：3 endpoint + dependency 注入 repo + ConfirmOutcome→HTTP 映射。
from __future__ import annotations

import base64
import hashlib
import logging
from datetime import datetime, timezone
from typing import Optional
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Query, Response
from fastapi.responses import JSONResponse

from app.lease_logic import LEASE_TTL, ConfirmOutcome, format_expires_at
from app.lease_repo import AsyncpgLeaseRepository, LeaseRepository
from app.training_set_paths import (
    TrainingSetLeafError,
    TrainingSetLeafNotFoundError,
    TrainingSetRootError,
    read_training_set_bytes_from_root,
)

logger = logging.getLogger(__name__)
router = APIRouter()

# 进程级默认 repo（main.py 装配；测试用 dependency_overrides 注入带数据的 InMemory）
_default_repo: Optional[LeaseRepository] = None
_default_training_sets_dir: Optional[str] = None
_default_training_sets_root_identity: Optional[tuple[int, int]] = None


def set_default_repo(repo: LeaseRepository) -> None:
    global _default_repo
    _default_repo = repo


def get_repository() -> LeaseRepository:
    if _default_repo is None:
        # 503 非契约覆盖状态码；用 JSONResponse 形状无所谓，这里抛运行期错即可
        raise RuntimeError("repository_not_configured")
    return _default_repo


def set_default_training_sets_dir(
    path: Optional[str],
    *,
    root_identity: Optional[tuple[int, int]] = None,
) -> None:
    global _default_training_sets_dir, _default_training_sets_root_identity
    _default_training_sets_dir = path
    _default_training_sets_root_identity = None if path is None else root_identity


def get_training_sets_dir() -> Optional[str]:
    return _default_training_sets_dir


def current_repository_kind() -> str:
    """当前进程装配的 repository 种类，取值**恰好**两个字面量（spec §4-D5）。

    - 请求时求值：lifespan 会在 startup 把 _default_repo 换成 Asyncpg 版本。
    - 固定字面量而非类名派生：类名派生会得到 "asyncpgleaserepository" 这种。
    - 不写第三个取值：_default_repo 未设的第三态在组合根不可达
      （app/main.py 模块 import 即 set_default_repo(InMemoryLeaseRepository())），
      不为不可达场景写分支；isinstance 对 None 自然落到 "inmemory"。
    - 刻意读模块全局而非经 Depends(get_repository)：/health 的职责是报**地面真相**
      （这个进程实际装配了什么），而 Depends 是可被 app.dependency_overrides 顶掉的 ——
      走 Depends 就等于允许测试替身把真相遮住，那这个字段也就不再能用来判「真连上没」。
      顺带的第二层好处（belt-and-braces）：_default_repo is None 时 get_repository()
      会抛 RuntimeError，绕开它就不会让健康检查端点变成 500。
    """
    return "asyncpg" if isinstance(_default_repo, AsyncpgLeaseRepository) else "inmemory"


@router.get("/training-sets/meta")
async def reserve_training_sets(
    count: int = Query(..., ge=1, le=100),
    repo: LeaseRepository = Depends(get_repository),
):
    """批量预占（partial-200 契约冻结：库存 < count 返 200 + 较少 sets，从不为库存不足返错误码）。"""
    now = datetime.now(timezone.utc)
    lease_id = uuid4()
    expires_at = now + LEASE_TTL
    sets = await repo.reserve_meta(count=count, lease_id=lease_id, expires_at=expires_at, now=now)
    return {
        "lease_id": str(lease_id),
        "expires_at": format_expires_at(expires_at),       # D4：...Z 格式
        "sets": sets,
    }


@router.get("/training-set/{id}/download")
async def download_training_set(
    id: int,
    repo: LeaseRepository = Depends(get_repository),
    training_sets_dir: Optional[str] = Depends(get_training_sets_dir),
):
    """下载已预占 zip；带 Content-MD5（D6 base64 md5）。

    终态 404 仅限 id 不存在或目标叶子本身缺失/非法/越权/非普通文件；
    根目录未配置、根目录损坏/身份失配或运行期 I/O 错统一返回 500 {"error":"internal_error"}。
    """
    file_path = await repo.get_file_path(id)
    if file_path is None:
        return JSONResponse(status_code=404, content={"error": "not_found"})
    if training_sets_dir is None:
        logger.error("TRAINING_SETS_DIR 未配置，拒绝下载 training_set id=%s", id)
        return JSONResponse(status_code=500, content={"error": "internal_error"})

    expected_id = (
        _default_training_sets_root_identity
        if training_sets_dir == _default_training_sets_dir
        else None
    )
    try:
        data = read_training_set_bytes_from_root(
            training_sets_dir,
            file_path,
            expected_root_identity=expected_id,
        )
    except TrainingSetLeafNotFoundError:
        return JSONResponse(status_code=404, content={"error": "not_found"})
    except TrainingSetLeafError as exc:
        logger.warning(
            "训练组叶子校验或类型异常: id=%s file_path=%r error=%s",
            id,
            file_path,
            type(exc).__name__,
        )
        return JSONResponse(status_code=404, content={"error": "not_found"})
    except (TrainingSetRootError, OSError):
        logger.exception(
            "读取训练组文件发生服务端运行期故障: id=%s file_path=%r",
            id,
            file_path,
        )
        return JSONResponse(status_code=500, content={"error": "internal_error"})

    md5_b64 = base64.b64encode(hashlib.md5(data).digest()).decode()
    return Response(
        content=data,
        media_type="application/zip",
        headers={"Content-MD5": md5_b64},
    )


@router.post("/training-set/{id}/confirm")
async def confirm_training_set(
    id: int,
    lease_id: UUID = Query(...),
    repo: LeaseRepository = Depends(get_repository),
):
    """确认下载完成 → sent；幂等（同 (id, lease_id) 重复返 200）。lease 不匹配/过期 → 409；id 不存在 → 404。"""
    now = datetime.now(timezone.utc)
    outcome = await repo.confirm(id, lease_id, now)
    if outcome in (ConfirmOutcome.COMMIT_SENT, ConfirmOutcome.IDEMPOTENT_OK):
        return {"ok": True}
    if outcome is ConfirmOutcome.NOT_FOUND:
        return JSONResponse(status_code=404, content={"error": "not_found"})
    # LEASE_INVALID
    return JSONResponse(status_code=409, content={"error": "lease_expired"})
