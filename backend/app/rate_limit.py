# backend/app/rate_limit.py
# Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §7.1
"""单进程内有界滑动窗口限流器（固定上限桶 + 溢出共享桶 + 可信代理 CIDR 解析 + XFF 防护）。"""
from __future__ import annotations

import ipaddress
import logging
import math
import threading
import time
from collections import OrderedDict, deque
from dataclasses import dataclass
from typing import Callable, Iterable, Optional, Union

logger = logging.getLogger(__name__)

OVERFLOW_IP_KEY = "__overflow_ip__"
OVERFLOW_USER_KEY = "__overflow_user__"
OVERFLOW_AUTH_IP_KEY = "__overflow_auth_ip__"
OVERFLOW_AUTH_EMAIL_KEY = "__overflow_auth_email__"
MAX_XFF_HEADER_BYTES = 2048
MAX_XFF_HOPS = 32
EXEMPT_PROBE_PATHS = frozenset({"/health", "/healthz", "/readyz"})

_IPAddress = Union[ipaddress.IPv4Address, ipaddress.IPv6Address]
_IPNetwork = Union[ipaddress.IPv4Network, ipaddress.IPv6Network]


@dataclass(frozen=True)
class RateLimitDecision:
    """单次限流判定结果。"""

    allowed: bool
    retry_after: int
    dimension: Optional[str] = None
    ip_key: str = ""
    user_key: Optional[str] = None


class BoundedSlidingWindowRateLimiter:
    """单进程内存有界滑动窗口限流器。

    - 内存严格受 MAX_RATE_LIMIT_BUCKETS 限制；饱和时先回收已过期空桶，仍满则不驱逐活跃桶，
      将新未知键路由至共享溢出桶（__overflow_ip__ / __overflow_user__）。
    - 仅当 TCP peer IP 命中 RATE_LIMIT_TRUSTED_PROXIES CIDR 白名单时才自右向左解析
      X-Forwarded-For；未命中时无条件忽略伪造 XFF。
    - 超长（>2048B）、超跳数（>32）、空值或非法 IP 的 XFF 统一隔离到 malformed_xff:<peer_ip>。
    """

    def __init__(
        self,
        *,
        enabled: bool = True,
        window_seconds: int = 60,
        ip_max_requests: int = 120,
        user_max_requests: int = 60,
        auth_ip_max_requests: int = 20,
        auth_email_max_requests: int = 10,
        max_buckets: int = 10000,
        trusted_proxies: Iterable[str] = (),
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        if (
            window_seconds < 1
            or ip_max_requests < 1
            or user_max_requests < 1
            or auth_ip_max_requests < 1
            or auth_email_max_requests < 1
            or max_buckets < 1
        ):
            raise ValueError("Rate limiter parameters must all be integers >= 1")

        self.enabled = bool(enabled)
        self.window_seconds = int(window_seconds)
        self.ip_max_requests = int(ip_max_requests)
        self.user_max_requests = int(user_max_requests)
        self.auth_ip_max_requests = int(auth_ip_max_requests)
        self.auth_email_max_requests = int(auth_email_max_requests)
        self.max_buckets = int(max_buckets)
        self._trusted_networks: tuple[_IPNetwork, ...] = tuple(
            ipaddress.ip_network(entry.strip(), strict=False)
            for entry in trusted_proxies
            if entry and entry.strip()
        )
        self._clock = clock

        self._lock = threading.Lock()
        self._ip_buckets: OrderedDict[str, deque[float]] = OrderedDict()
        self._user_buckets: OrderedDict[str, deque[float]] = OrderedDict()
        self._auth_ip_buckets: OrderedDict[str, deque[float]] = OrderedDict()
        self._auth_email_buckets: OrderedDict[str, deque[float]] = OrderedDict()
        self._overflow_ip_bucket: deque[float] = deque()
        self._overflow_user_bucket: deque[float] = deque()
        self._overflow_auth_ip_bucket: deque[float] = deque()
        self._overflow_auth_email_bucket: deque[float] = deque()

    def _is_trusted_ip(self, addr: _IPAddress) -> bool:
        return any(addr in net for net in self._trusted_networks)

    def _parse_xff_hops(
        self,
        x_forwarded_for: str,
        peer_str: str,
    ) -> Optional[list[_IPAddress]]:
        if len(x_forwarded_for.encode("utf-8")) > MAX_XFF_HEADER_BYTES:
            logger.warning("Oversized X-Forwarded-For rejected for trusted peer=%s", peer_str)
            return None
        if not x_forwarded_for.strip():
            return None
        raw_hops = x_forwarded_for.split(",")
        if len(raw_hops) > MAX_XFF_HOPS:
            logger.warning("Excessive X-Forwarded-For hops rejected for trusted peer=%s", peer_str)
            return None

        parsed_hops: list[_IPAddress] = []
        for raw_hop in raw_hops:
            hop = raw_hop.strip()
            if not hop:
                return None
            try:
                parsed_hops.append(ipaddress.ip_address(hop))
            except ValueError:
                return None
        return parsed_hops

    def resolve_client_ip(
        self,
        peer_ip: Optional[str],
        x_forwarded_for: Optional[str] = None,
    ) -> str:
        """按可信代理 CIDR 与 XFF 长度/跳数/合法性规则解析客户端 IP 限流键。"""
        if peer_ip is None or not peer_ip.strip():
            peer_str = "unknown"
            peer_addr: Optional[_IPAddress] = None
        else:
            raw_peer = peer_ip.strip()
            try:
                peer_addr = ipaddress.ip_address(raw_peer)
                peer_str = str(peer_addr)
            except ValueError:
                peer_addr = None
                peer_str = raw_peer

        if peer_addr is None or not self._is_trusted_ip(peer_addr) or x_forwarded_for is None:
            return peer_str

        parsed_hops = self._parse_xff_hops(x_forwarded_for, peer_str)
        if parsed_hops is None:
            return f"malformed_xff:{peer_str}"

        for addr in reversed(parsed_hops):
            if not self._is_trusted_ip(addr):
                return str(addr)
        return str(parsed_hops[0])

    @staticmethod
    def _prune_deque(dq: deque[float], cutoff: float) -> None:
        while dq and dq[0] <= cutoff:
            dq.popleft()

    @classmethod
    def _sweep_expired(cls, buckets: OrderedDict[str, deque[float]], cutoff: float) -> None:
        while buckets:
            oldest_key, oldest_dq = next(iter(buckets.items()))
            cls._prune_deque(oldest_dq, cutoff)
            if not oldest_dq:
                buckets.pop(oldest_key)
            else:
                break

    def _consume_bucket(
        self,
        buckets: OrderedDict[str, deque[float]],
        overflow_bucket: deque[float],
        overflow_key: str,
        key: str,
        limit: int,
        now: float,
    ) -> tuple[bool, int, str]:
        cutoff = now - self.window_seconds
        with self._lock:
            if key in buckets:
                dq = buckets[key]
                self._prune_deque(dq, cutoff)
                if len(dq) >= limit:
                    retry_after = max(1, math.ceil((dq[0] + self.window_seconds) - now))
                    return False, retry_after, key
                dq.append(now)
                buckets.move_to_end(key)
                return True, 0, key

            self._sweep_expired(buckets, cutoff)
            if len(buckets) < self.max_buckets:
                buckets[key] = deque([now])
                return True, 0, key

            self._prune_deque(overflow_bucket, cutoff)
            if len(overflow_bucket) >= limit:
                retry_after = max(1, math.ceil((overflow_bucket[0] + self.window_seconds) - now))
                return False, retry_after, overflow_key
            overflow_bucket.append(now)
            return True, 0, overflow_key

    def check_ip(
        self,
        *,
        peer_ip: Optional[str],
        x_forwarded_for: Optional[str] = None,
        now: Optional[float] = None,
    ) -> RateLimitDecision:
        if not self.enabled:
            return RateLimitDecision(allowed=True, retry_after=0)
        ts = self._clock() if now is None else now
        ip_key = self.resolve_client_ip(peer_ip, x_forwarded_for)
        allowed, retry_after, effective_key = self._consume_bucket(
            self._ip_buckets,
            self._overflow_ip_bucket,
            OVERFLOW_IP_KEY,
            ip_key,
            self.ip_max_requests,
            ts,
        )
        return RateLimitDecision(
            allowed=allowed,
            retry_after=retry_after,
            dimension=None if allowed else "ip",
            ip_key=effective_key,
        )

    def check_user(
        self,
        user_id: str,
        *,
        now: Optional[float] = None,
    ) -> RateLimitDecision:
        if not self.enabled:
            return RateLimitDecision(allowed=True, retry_after=0, user_key=user_id)
        ts = self._clock() if now is None else now
        allowed, retry_after, effective_key = self._consume_bucket(
            self._user_buckets,
            self._overflow_user_bucket,
            OVERFLOW_USER_KEY,
            user_id,
            self.user_max_requests,
            ts,
        )
        return RateLimitDecision(
            allowed=allowed,
            retry_after=retry_after,
            dimension=None if allowed else "user",
            user_key=effective_key,
        )

    def check(
        self,
        *,
        peer_ip: Optional[str],
        x_forwarded_for: Optional[str] = None,
        user_id: Optional[str] = None,
        path: Optional[str] = None,
        now: Optional[float] = None,
    ) -> RateLimitDecision:
        if not self.enabled or (path is not None and path in EXEMPT_PROBE_PATHS):
            return RateLimitDecision(allowed=True, retry_after=0)
        ip_res = self.check_ip(peer_ip=peer_ip, x_forwarded_for=x_forwarded_for, now=now)
        if not ip_res.allowed or user_id is None:
            return ip_res
        user_res = self.check_user(user_id, now=now)
        return RateLimitDecision(
            allowed=user_res.allowed,
            retry_after=user_res.retry_after,
            dimension=user_res.dimension,
            ip_key=ip_res.ip_key,
            user_key=user_res.user_key,
        )

    def check_auth_ip(
        self,
        *,
        peer_ip: Optional[str],
        x_forwarded_for: Optional[str] = None,
        now: Optional[float] = None,
    ) -> RateLimitDecision:
        if not self.enabled:
            return RateLimitDecision(allowed=True, retry_after=0)
        ts = self._clock() if now is None else now
        ip_key = self.resolve_client_ip(peer_ip, x_forwarded_for)
        allowed, retry_after, effective_key = self._consume_bucket(
            self._auth_ip_buckets,
            self._overflow_auth_ip_bucket,
            OVERFLOW_AUTH_IP_KEY,
            ip_key,
            self.auth_ip_max_requests,
            ts,
        )
        return RateLimitDecision(
            allowed=allowed,
            retry_after=retry_after,
            dimension=None if allowed else "auth_ip",
            ip_key=effective_key,
        )

    def check_auth_email(
        self,
        *,
        peer_ip: Optional[str],
        email: str,
        x_forwarded_for: Optional[str] = None,
        now: Optional[float] = None,
    ) -> RateLimitDecision:
        if not self.enabled:
            return RateLimitDecision(allowed=True, retry_after=0)
        ts = self._clock() if now is None else now
        ip_key = self.resolve_client_ip(peer_ip, x_forwarded_for)
        normalized_email = email.strip().lower()
        composite_key = f"{ip_key}\x00{normalized_email}"
        allowed, retry_after, effective_key = self._consume_bucket(
            self._auth_email_buckets,
            self._overflow_auth_email_bucket,
            OVERFLOW_AUTH_EMAIL_KEY,
            composite_key,
            self.auth_email_max_requests,
            ts,
        )
        return RateLimitDecision(
            allowed=allowed,
            retry_after=retry_after,
            dimension=None if allowed else "auth_email",
            ip_key=ip_key,
            user_key=effective_key,
        )
