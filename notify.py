#!/usr/bin/env python3
"""本机 Codex 告警：首次采样只建基线，之后仅推送状态转变。

公开接口：
  Monitor.poll(rows) -> list[Alert]   比较一次快照，不负责发送。
  fetch_rows(url)                    读取本机 version=3 的 dashboard API。
  ensure_helper() / send_mac(...)    构建并调用 macOS 通知辅助程序。
  默认运行 ./notify.py               持续采样；--dry-run 打印告警供本地验证。
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Iterable

ROOT = Path(__file__).resolve().parent
CACHE_DIR = ROOT / ".monitor-cache"
HELPER_SOURCE = ROOT / "notify_helper.swift"
HELPER_BINARY = CACHE_DIR / "notify_helper"
DEFAULT_API = "http://127.0.0.1:8765/api"
DEFAULT_INTERVAL = 3.0
DEFAULT_COOLDOWN = 60.0
MAX_RESPONSE_BYTES = 4_000_000
STATES = frozenset({"working", "attention", "unknown"})


class APIError(RuntimeError):
    """dashboard API 不可用或返回了不符合 v3 约定的数据。"""


class HelperError(RuntimeError):
    """通知辅助程序无法构建或运行。"""


@dataclass(frozen=True)
class Alert:
    """一条待发送的本机通知。kind 为 attention、quiet 或 ended。"""

    kind: str
    row_id: str
    title: str
    body: str


@dataclass(frozen=True)
class _Active:
    state: str
    quiet: bool
    title: str
    project: str
    attention_kind: str = ''


def _clean(value: object, fallback: str = "", limit: int = 160) -> str:
    text = " ".join(str(value).split()) if isinstance(value, (str, int, float)) else ""
    return text[:limit] if text else fallback


def _label(record: _Active) -> str:
    return f"{record.project} · {record.title}"


def _result_status(row: dict | None) -> str:
    """从已结束行的顶层结果或最新 turn 状态提取结果。"""
    if not isinstance(row, dict):
        return "missing"
    candidates: list[object] = [row.get("status"), row.get("result"), row.get("outcome")]
    turns = row.get("turns")
    if isinstance(turns, list) and turns and isinstance(turns[0], dict):
        candidates.extend((turns[0].get("status"), turns[0].get("result"), turns[0].get("outcome")))
    aliases = {
        "completed": "completed", "complete": "completed", "succeeded": "completed",
        "success": "completed", "done": "completed", "finished": "completed",
        "failed": "failed", "failure": "failed", "error": "failed", "errored": "failed",
        "interrupted": "interrupted", "aborted": "interrupted", "cancelled": "interrupted",
        "canceled": "interrupted", "stopped": "interrupted",
    }
    for value in candidates:
        if isinstance(value, str) and value.strip().lower() in aliases:
            return aliases[value.strip().lower()]
    return "unknown"


def _result_alert(row_id: str, record: _Active, status: str) -> Alert:
    if status == "completed":
        title, result = "Codex 任务已完成", "已完成"
    elif status == "failed":
        title, result = "Codex 任务失败", "失败"
    elif status == "interrupted":
        title, result = "Codex 任务已中断", "已中断"
    elif status == "missing":
        title, result = "Codex 任务已结束", "已离开看板，最终状态未知"
    else:
        title, result = "Codex 任务已结束", "已不再运行，最终状态未知"
    return Alert("ended", row_id, title, f"{_label(record)}\n结果：{result}")


class Monitor:
    """有状态的本地轮询器；cooldown 只限制同一对话反复进入 quiet。"""

    def __init__(self, cooldown: float = DEFAULT_COOLDOWN,
                 clock: Callable[[], float] = time.monotonic) -> None:
        if cooldown < 0:
            raise ValueError("cooldown must be non-negative")
        self.cooldown = float(cooldown)
        self._clock = clock
        self._rows: dict[str, _Active] = {}
        self._initialized = False
        self._last_sent: dict[tuple[str, str], float] = {}

    def poll(self, rows: Iterable[dict], now: float | None = None) -> list[Alert]:
        """首次 poll 仅保存基线；之后返回新增/转变产生的告警，不发送通知。"""
        if isinstance(rows, (str, bytes, dict)):
            raise APIError("rows must be a list")
        stamp = self._clock() if now is None else now
        active: dict[str, _Active] = {}
        raw_by_id: dict[str, dict] = {}
        for raw in rows:
            if not isinstance(raw, dict):
                continue
            uid = raw.get("id")
            if not isinstance(uid, str) or not uid:
                continue
            raw_by_id[uid] = raw
            state = raw.get("state")
            # 运行中的行带 last 与 state；历史行留在 rows 中用于读取结果。
            if ("last" not in raw or raw.get("last") is None
                    or not isinstance(state, str) or state not in STATES):
                continue
            active[uid] = _Active(
                state=state,
                quiet=raw.get("quiet") is True,
                title=_clean(raw.get("title"), fallback=uid[:8]),
                project=_clean(raw.get("project"), fallback="未知项目"),
                attention_kind=_clean(raw.get("attentionKind")),
            )

        if not self._initialized:
            self._rows = active
            self._initialized = True
            return []

        candidates: list[Alert] = []
        for uid, current in active.items():
            previous = self._rows.get(uid)
            if previous is None:
                if current.state == 'attention' and current.attention_kind in ('', 'input'):
                    candidates.append(Alert(
                        "attention", uid, "Codex 等待你的输入",
                        f"{_label(current)}\n正在等待你回答或确认",
                    ))
                elif current.quiet:
                    candidates.append(Alert(
                        "quiet", uid, "Codex 长时间无进展",
                        f"{_label(current)}\n超过无进展阈值，请打开对话核实",
                    ))
                continue
            if current.state == 'attention' and current.attention_kind in ('', 'input') and not (previous.state == 'attention' and previous.attention_kind in ('', 'input')):
                candidates.append(Alert(
                    "attention", uid, "Codex 等待你的输入",
                    f"{_label(current)}\n正在等待你回答或确认",
                ))
            else:
                was_stalled = previous.quiet and previous.state != "attention"
                is_stalled = current.quiet and current.state != "attention"
                if is_stalled and not was_stalled:
                    candidates.append(Alert(
                        "quiet", uid, "Codex 长时间无进展",
                        f"{_label(current)}\n超过无进展阈值，请打开对话核实",
                    ))

        for uid, previous in self._rows.items():
            if uid not in active:
                candidates.append(_result_alert(uid, previous, _result_status(raw_by_id.get(uid))))

        self._rows = active
        alerts: list[Alert] = []
        for alert in candidates:
            if alert.kind == "quiet":
                key = (alert.row_id, alert.kind)
                last = self._last_sent.get(key)
                if last is not None and stamp - last < self.cooldown:
                    continue
                self._last_sent[key] = stamp
            alerts.append(alert)
        # 只保留仍可能影响冷却判断的记录，避免长时间运行后无限增长。
        horizon = max(self.cooldown, 3600.0)
        self._last_sent = {key: seen for key, seen in self._last_sent.items()
                           if stamp - seen < horizon}
        return alerts


def parse_payload(payload: object) -> list[dict]:
    """校验 version=3 的响应并返回 rows。"""
    if not isinstance(payload, dict):
        raise APIError("dashboard API returned a non-object JSON payload")
    if payload.get("version") != 3:
        raise APIError(f"unsupported dashboard API version: {payload.get('version')!r} (need 3)")
    rows = payload.get("rows")
    if not isinstance(rows, list):
        raise APIError("dashboard API payload has no rows list")
    return rows


def fetch_rows(url: str = DEFAULT_API, timeout: float = 2.0) -> list[dict]:
    """只允许读取本机 HTTP API，并校验它确实返回 version=3。"""
    try:
        parsed = urllib.parse.urlsplit(url)
    except (TypeError, ValueError) as exc:
        raise APIError("invalid dashboard API URL") from exc
    if (parsed.scheme != "http" or parsed.hostname not in {"127.0.0.1", "localhost", "::1"}
            or parsed.username is not None or parsed.password is not None):
        raise APIError("dashboard API URL must be a local loopback http URL")
    try:
        request = urllib.request.Request(url, headers={"Accept": "application/json"})
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    except ValueError as exc:
        raise APIError("invalid dashboard API URL") from exc
    try:
        with opener.open(request, timeout=timeout) as response:
            raw = response.read(MAX_RESPONSE_BYTES + 1)
    except (urllib.error.URLError, OSError, ValueError) as exc:
        raise APIError(f"cannot read dashboard API: {exc}") from exc
    if len(raw) > MAX_RESPONSE_BYTES:
        raise APIError("dashboard API response is too large")
    try:
        payload = json.loads(raw)
    except (UnicodeDecodeError, ValueError) as exc:
        raise APIError(f"dashboard API returned invalid JSON: {exc}") from exc
    return parse_payload(payload)


def ensure_helper() -> Path:
    """仅在 notify.py 启动时按需用 swiftc 构建辅助程序，产物留在缓存目录。"""
    try:
        if (HELPER_BINARY.is_file() and os.access(HELPER_BINARY, os.X_OK)
                and HELPER_BINARY.stat().st_mtime_ns >= HELPER_SOURCE.stat().st_mtime_ns):
            return HELPER_BINARY
    except OSError as exc:
        raise HelperError(f"cannot inspect notification helper: {exc}") from exc
    swiftc = shutil.which("swiftc") or "/usr/bin/swiftc"
    if not Path(swiftc).is_file():
        raise HelperError("swiftc is unavailable")
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise HelperError(f"cannot create helper cache: {exc}") from exc
    temporary = CACHE_DIR / f".notify_helper.{os.getpid()}.tmp"
    command = [swiftc, "-O", "-framework", "AppKit", str(HELPER_SOURCE), "-o", str(temporary)]
    try:
        completed = subprocess.run(command, capture_output=True, text=True, timeout=120)
        if completed.returncode != 0:
            detail = (completed.stderr or completed.stdout).strip()[-800:]
            raise HelperError(f"swiftc failed: {detail}")
        os.replace(temporary, HELPER_BINARY)
    except (OSError, subprocess.SubprocessError) as exc:
        raise HelperError(f"cannot build notification helper: {exc}") from exc
    finally:
        try:
            temporary.unlink(missing_ok=True)
        except OSError:
            pass
    return HELPER_BINARY


def send_mac(title: str, body: str, binary: Path = HELPER_BINARY) -> None:
    """调用已构建的辅助程序发送一条本机 macOS 通知。"""
    try:
        completed = subprocess.run([str(binary), title, body], capture_output=True,
                                   text=True, timeout=5)
    except (OSError, subprocess.SubprocessError) as exc:
        raise HelperError(f"cannot run notification helper: {exc}") from exc
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()[:300]
        raise HelperError(f"notification helper failed ({completed.returncode}): {detail}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="本机 Codex 状态告警（首次采样只建立基线）")
    parser.add_argument("--api-url", default=DEFAULT_API, help="本机 dashboard API 地址")
    parser.add_argument("--interval", type=float, default=DEFAULT_INTERVAL, help="轮询间隔秒数")
    parser.add_argument("--cooldown", type=float, default=DEFAULT_COOLDOWN, help="同一对话反复进入 quiet 的冷却秒数")
    parser.add_argument("--once", action="store_true", help="采样一次后退出；首次仅建立基线")
    parser.add_argument("--dry-run", action="store_true", help="把告警打印到标准输出，不发送系统通知")
    args = parser.parse_args(argv)
    if args.interval <= 0 or args.cooldown < 0:
        parser.error("--interval 必须大于 0，--cooldown 不能小于 0")
    try:
        binary = ensure_helper()
    except HelperError as exc:
        print(f"notify: {exc}", file=sys.stderr, flush=True)
        return 1

    monitor = Monitor(cooldown=args.cooldown)
    try:
        while True:
            try:
                alerts = monitor.poll(fetch_rows(args.api_url))
                for alert in alerts:
                    if args.dry_run:
                        print(f"[{alert.kind}] {alert.title} | {alert.body}", flush=True)
                    else:
                        try:
                            send_mac(alert.title, alert.body, binary)
                        except HelperError as exc:
                            print(f"notify: {exc}", file=sys.stderr, flush=True)
            except APIError as exc:
                print(f"notify: {exc}", file=sys.stderr, flush=True)
                if args.once:
                    return 1
            if args.once:
                return 0
            time.sleep(args.interval)
    except KeyboardInterrupt:
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
