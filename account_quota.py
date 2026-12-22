"""Read the signed-in ChatGPT quota through the official Codex app-server.

This module deliberately does not read Codex credential files or any other
client's quota store. Codex owns authentication and makes the upstream request;
this process only uses its public stdio protocol and discards identity fields
that the monitor does not need.
"""
from __future__ import annotations

import copy
import json
import os
import re
import select
import shutil
import signal
import subprocess
import tempfile
import threading
import time
from pathlib import Path

REFRESH_INTERVAL = 60
MIN_ATTEMPT_INTERVAL = 15
RPC_TIMEOUT = 16
MAX_LINE = 1024 * 1024


class QuotaUnavailable(Exception):
    """A failure with a message that is safe to show in the monitor."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


def mask_email(value):
    """Never pass the complete address through the monitor API."""
    if not isinstance(value, str) or not value or len(value) > 320:
        return "已登录账号"
    if any(ord(c) < 32 or ord(c) == 127 for c in value):
        return "已登录账号"
    local, sep, domain = value.partition('@')
    if not sep or not local or not domain:
        return "已登录账号"
    # Keep enough shape to tell accounts apart; omit the rest of both parts.
    if not domain.replace('.', '').isalnum():
        return "已登录账号"
    left, dot, suffix = domain.rpartition('.')
    if not dot or not left or not suffix:
        return "已登录账号"
    return local[0] + "***@" + left[0] + "***." + suffix


def codex_candidates(home=None):
    """Installed official clients first, then the official standalone CLI."""
    home = Path.home() if home is None else Path(home)
    app_suffix = 'Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'
    for base in ('/Applications', home / 'Applications'):
        for app in ('ChatGPT.app', 'Codex.app'):
            yield Path(base) / app / app_suffix
    yield home / '.codex/packages/standalone/current/bin/codex'
    # `codex` from PATH is usually the official CLI's symlink or npm wrapper.
    found = shutil.which('codex')
    if found:
        yield Path(found)
    yield home / '.local/bin/codex'


def locate_codex():
    for path in codex_candidates():
        if path.is_file() and os.access(path, os.X_OK):
            if _foreign_architecture(path):
                continue
            return str(path)
    raise QuotaUnavailable('codex_missing', '未检测到官方 Codex CLI，请先安装或更新官方 Codex')


def _foreign_architecture(path):
    import platform
    import struct
    cpu = platform.machine()
    if cpu not in ('arm64', 'x86_64'):
        return False
    try:
        with open(path, 'rb') as f:
            header = f.read(4096)
        if len(header) < 8:
            return False
        magic, = struct.unpack_from('<I', header)
        if magic == 0xfeedfacf:
            cputype, = struct.unpack_from('<I', header, 4)
            return cputype != (0x100000c if cpu == 'arm64' else 0x1000007)
        if header[:4] == b'\xca\xfe\xba\xbe':
            count, = struct.unpack_from('>I', header, 4)
            if count > 32 or len(header) < 8 + count * 20:
                return False
            want = 0x100000c if cpu == 'arm64' else 0x1000007
            return all(struct.unpack_from('>I', header, 8 + i * 20)[0] != want for i in range(count))
        return False
    except OSError:
        return False


def _number(value, low=0, high=100):
    return isinstance(value, int) and not isinstance(value, bool) and low <= value <= high


def _window(slot, value):
    if not isinstance(value, dict):
        return None
    used = value.get('usedPercent')
    if not _number(used):
        return None
    duration = value.get('windowDurationMins')
    reset = value.get('resetsAt')
    return {
        'slot': slot,
        'used_percent': used,
        'duration_minutes': duration if _number(duration, 1, 1000000) else None,
        'resets_at': reset if _number(reset, 1, 4102444800) else None,
    }


def _quota_snapshot(response):
    """Select the Codex bucket and keep only the two display windows."""
    if not isinstance(response, dict):
        raise QuotaUnavailable('bad_response', '官方 Codex 返回了无法识别的额度数据')
    buckets = response.get('rateLimitsByLimitId')
    raw = None
    if isinstance(buckets, dict):
        candidate = buckets.get('codex')
        if isinstance(candidate, dict):
            raw = candidate
    if raw is None:
        fallback = response.get('rateLimits')
        if isinstance(fallback, dict) and fallback.get('limitId') in (None, '', 'codex'):
            raw = fallback
    if raw is None:
        raise QuotaUnavailable('quota_missing', '官方 Codex 暂未返回主账号额度')
    windows = []
    for slot in ('primary', 'secondary'):
        if raw.get(slot) is None:
            continue
        window = _window(slot, raw.get(slot))
        if window is None:
            raise QuotaUnavailable('bad_response', '官方 Codex 返回了无法识别的额度数据')
        windows.append(window)
    if not windows:
        raise QuotaUnavailable('quota_missing', '官方 Codex 暂未返回主账号额度')
    # Only an explicit official signal marks the account as limited. A high
    # percentage alone does not establish that the backend is refusing work.
    signals = []
    if response.get('ordinaryUsageAllowed') is not None:
        signals.append(response['ordinaryUsageAllowed'] is False)
    if raw.get('spendControlReached') is not None:
        signals.append(raw['spendControlReached'] is True)
    if raw.get('rateLimitReachedType') is not None:
        signals.append(raw['rateLimitReachedType'] not in ('none', ''))
    return {'windows': windows, 'limited': True if any(signals) else (False if signals else None)}


def _plan(value):
    if isinstance(value, str) and re.fullmatch(r'[a-z][a-z0-9_]{0,31}', value):
        return value
    return 'unknown'


class OfficialCodexQuotaClient:
    """One short-lived official app-server per read; no long-lived credentials."""

    def __init__(self, executable=None, timeout=RPC_TIMEOUT):
        self.executable = executable or locate_codex()
        self.timeout = timeout

    def read(self):
        proc = None
        deadline = time.monotonic() + self.timeout
        buffered = bytearray()

        def send(message):
            data = (json.dumps(message, separators=(',', ':')) + '\n').encode('utf-8')
            try:
                proc.stdin.write(data)
                proc.stdin.flush()
            except (BrokenPipeError, OSError) as exc:
                raise QuotaUnavailable('codex_failed', '官方 Codex 在读取额度时退出') from exc

        def response(request_id):
            while True:
                while b'\n' in buffered:
                    end = buffered.index(b'\n') + 1
                    line = bytes(buffered[:end])
                    del buffered[:end]
                    if not line.strip():
                        continue
                    try:
                        item = json.loads(line)
                    except (UnicodeDecodeError, ValueError):
                        continue  # ignore an unrelated malformed frame
                    if not isinstance(item, dict):
                        continue
                    if item.get('id') == request_id and 'method' not in item:
                        return item
                    # Never approve server requests on the user's behalf. Reply
                    # with an error so the process can finish our read-only calls.
                    if 'id' in item and isinstance(item.get('method'), str):
                        try:
                            send({'id': item['id'], 'error': {'code': -32601, 'message': 'read-only monitor'}})
                        except QuotaUnavailable:
                            pass
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise QuotaUnavailable('codex_timeout', '官方 Codex 读取额度超时，请稍后重试')
                if proc.poll() is not None:
                    raise QuotaUnavailable('codex_failed', '官方 Codex 无法读取当前账号额度')
                ready, _, _ = select.select([proc.stdout], [], [], min(0.2, remaining))
                if not ready:
                    continue
                chunk = os.read(proc.stdout.fileno(), 8192)
                if not chunk:
                    raise QuotaUnavailable('codex_failed', '官方 Codex 无法读取当前账号额度')
                buffered.extend(chunk)
                if len(buffered) > MAX_LINE:
                    raise QuotaUnavailable('bad_response', '官方 Codex 返回的额度数据异常')

        def call(request_id, method, params):
            send({'id': request_id, 'method': method, 'params': params})
            item = response(request_id)
            if 'error' in item:
                error = item.get('error') if isinstance(item.get('error'), dict) else {}
                # The server is older or does not expose account quota reads.
                if error.get('code') == -32601 or 'method not found' in str(error.get('message', '')).lower():
                    raise QuotaUnavailable('unsupported', '当前官方 Codex 版本暂不支持额度读取，请先更新官方 Codex')
                raise QuotaUnavailable('quota_failed', '官方 Codex 暂时无法读取当前账号额度')
            if 'result' not in item:
                raise QuotaUnavailable('bad_response', '官方 Codex 返回了无法识别的额度数据')
            return item['result']

        try:
            with tempfile.TemporaryDirectory(prefix='codex-monitor-') as workdir:
                proc = subprocess.Popen(
                    [self.executable, 'app-server', '--stdio'],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                    bufsize=0, cwd=workdir, start_new_session=True,
                )
                # These two account methods are read-only. Do not request
                # experimental capabilities or send a token refresh flag.
                initialized = call(1, 'initialize', {
                    'clientInfo': {'name': 'codex-monitor', 'version': '1.0.0'}, 'capabilities': {},
                })
                if not isinstance(initialized, dict):
                    raise QuotaUnavailable('bad_response', '官方 Codex 返回了无法识别的初始化数据')
                send({'method': 'initialized'})
                account = call(2, 'account/read', {})
                if not isinstance(account, dict):
                    raise QuotaUnavailable('bad_response', '官方 Codex 返回了无法识别的账号数据')
                identity = account.get('account')
                if not isinstance(identity, dict):
                    return {'state': 'signed_out', 'message': '未登录 ChatGPT，请在官方 Codex 登录'}
                if identity.get('type') == 'apiKey':
                    return {'state': 'api_key', 'message': '当前为 API Key 登录，没有 ChatGPT 套餐额度'}
                if identity.get('type') != 'chatgpt':
                    raise QuotaUnavailable('unsupported_login', '当前登录方式不提供 ChatGPT 套餐额度')
                quotas = _quota_snapshot(call(3, 'account/rateLimits/read', {}))
                return {
                    'state': 'ready',
                    'account': {'email': mask_email(identity.get('email')), 'plan': _plan(identity.get('planType'))},
                    'quota': quotas,
                }
        except OSError as exc:
            raise QuotaUnavailable('codex_failed', '无法启动官方 Codex 读取额度') from exc
        finally:
            if proc is not None:
                try:
                    if proc.stdin:
                        proc.stdin.close()
                except OSError:
                    pass
                if proc.poll() is None:
                    try:
                        os.killpg(proc.pid, signal.SIGTERM)
                    except (ProcessLookupError, PermissionError):
                        proc.terminate()
                try:
                    proc.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except (ProcessLookupError, PermissionError):
                        proc.kill()
                    try:
                        proc.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        pass
                if proc.stdout:
                    proc.stdout.close()


class AccountQuotaService:
    """Small in-memory snapshot, refreshed in one background worker."""

    def __init__(self, client_factory=OfficialCodexQuotaClient, clock=time.time,
                 min_attempt_interval=MIN_ATTEMPT_INTERVAL, refresh_interval=REFRESH_INTERVAL):
        self._client_factory = client_factory
        self._clock = clock
        self._min_attempt_interval = min_attempt_interval
        self._refresh_interval = refresh_interval
        self._lock = threading.Lock()
        self._fetch_lock = threading.Lock()
        self._last_attempt = None
        self._snapshot = None
        self._refresh_requested = False
        self._fetching = False
        self._started = False
        self._wake = threading.Event()
        self._worker = None

    def start(self):
        with self._lock:
            if self._started:
                return
            self._started = True
        self._worker = threading.Thread(target=self._run, name='account-quota', daemon=True)
        self._worker.start()

    def _run(self):
        while True:
            self.snapshot(force=True)
            # wait() is also a wake-up for the manual refresh request.
            self._wake.wait(self._refresh_interval)
            self._wake.clear()

    def current(self):
        with self._lock:
            return copy.deepcopy(self._snapshot)

    def request_refresh(self):
        """Return immediately; a manual refresh never blocks the HTTP worker."""
        with self._lock:
            self._refresh_requested = True
        if self._started:
            self._wake.set()
        else:
            self.start()

    def refreshing(self):
        with self._lock:
            return self._fetching or self._refresh_requested

    def state_for_api(self):
        data = self.current()
        if data is not None:
            data['refreshing'] = self.refreshing()
        return data

    def snapshot(self, force=False):
        with self._fetch_lock:
            with self._lock:
                now = self._clock()
                if self._last_attempt is not None and self._snapshot is not None:
                    since_attempt = now - self._last_attempt
                    if since_attempt < self._min_attempt_interval:
                        # A manual click inside the throttle window is done;
                        # do not leave the spinner on indefinitely.
                        self._refresh_requested = False
                        return copy.deepcopy(self._snapshot)
                    snap = self._snapshot
                    if (not force and snap.get('state') == 'ready' and not snap.get('stale')
                            and since_attempt < self._refresh_interval):
                        return copy.deepcopy(snap)
                self._last_attempt = now
                self._refresh_requested = False
                self._fetching = True
            try:
                client = self._client_factory()
                result = client.read()
                if not isinstance(result, dict) or result.get('state') not in ('ready', 'signed_out', 'api_key'):
                    raise QuotaUnavailable('bad_response', '官方 Codex 返回了无法识别的额度数据')
                next_snapshot = {**result, 'observed_at': now, 'fetched_at': now, 'stale': False}
            except QuotaUnavailable as exc:
                next_snapshot = self._failure_snapshot(exc.code, exc.message, now)
            except Exception:
                # Do not log or forward raw subprocess errors: they may include
                # account identifiers or local paths.
                next_snapshot = self._failure_snapshot('unavailable', '暂时无法读取主账号额度，请稍后重试', now)
            with self._lock:
                self._snapshot = next_snapshot
                self._fetching = False
                return copy.deepcopy(self._snapshot)

    def _failure_snapshot(self, code, message, now):
        previous = self._snapshot
        if previous and previous.get('state') == 'ready':
            # Keep the last observed values explicitly marked stale. In
            # particular, do not pretend old percentages or resets are fresh.
            return {**previous, 'stale': True, 'fetched_at': now, 'message': message}
        return {
            'state': 'unavailable', 'code': code, 'message': message,
            'observed_at': None, 'fetched_at': now, 'stale': False,
        }
