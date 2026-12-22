import json
import os
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import copy
from pathlib import Path

import account_quota as quota


def response(percent=90, weekly=50, **extra):
    bucket = {
        'limitId': 'codex', 'primary': {
            'usedPercent': percent, 'windowDurationMins': 300, 'resetsAt': 1797937936,
        }, 'secondary': {
            'usedPercent': weekly, 'windowDurationMins': 10080, 'resetsAt': 1798419680,
        },
    }
    bucket.update(extra)
    top = {'rateLimits': bucket, 'rateLimitsByLimitId': {'codex': bucket}}
    top.update({key: extra.pop(key) for key in ('ordinaryUsageAllowed',) if key in extra})
    return top


class FakeClient:
    def __init__(self, results):
        self.results = list(results)
        self.calls = 0

    def read(self):
        self.calls += 1
        value = self.results.pop(0)
        if isinstance(value, Exception):
            raise value
        return value


class ParseQuotaTests(unittest.TestCase):
    def test_masks_identity_and_keeps_two_windows(self):
        self.assertEqual(quota.mask_email('Person@example.com'), 'P***@e***.com')
        self.assertEqual(quota.mask_email(None), '已登录账号')
        self.assertEqual(quota.mask_email('a@b'), '已登录账号')
        # Do not serialize arbitrary unexpected server fields to the UI.
        result = quota._quota_snapshot(response(extra_field={'private': 'value'}))
        self.assertEqual(result, {'windows': [
            {'slot': 'primary', 'used_percent': 90, 'duration_minutes': 300, 'resets_at': 1797937936},
            {'slot': 'secondary', 'used_percent': 50, 'duration_minutes': 10080, 'resets_at': 1798419680},
        ], 'limited': None})

    def test_official_limit_signals_do_not_infer_from_percent(self):
        self.assertIsNone(quota._quota_snapshot(response())['limited'])
        self.assertTrue(quota._quota_snapshot(response(ordinaryUsageAllowed=False))['limited'])
        self.assertTrue(quota._quota_snapshot(response(spendControlReached=True))['limited'])
        self.assertTrue(quota._quota_snapshot(response(rateLimitReachedType='rate_limit_reached'))['limited'])
        self.assertFalse(quota._quota_snapshot(response(ordinaryUsageAllowed=True))['limited'])

    def test_rejects_missing_or_invalid_windows(self):
        for raw in (None, {}, {'rateLimitsByLimitId': {'other': {}}}, response(percent=True),
                    response(percent=101), response(percent=None, weekly=None)):
            with self.subTest(raw=raw), self.assertRaises(quota.QuotaUnavailable):
                quota._quota_snapshot(raw)
        # A non-Codex bucket in the backwards-compatible field must not be used.
        raw = response()
        raw['rateLimits'] = {'limitId': 'other', 'primary': {'usedPercent': 1}}
        raw['rateLimitsByLimitId'] = {}
        with self.assertRaises(quota.QuotaUnavailable):
            quota._quota_snapshot(raw)
        partial = quota._quota_snapshot({'rateLimits': {'limitId': 'codex', 'primary': {'usedPercent': 10}}})
        self.assertEqual(len(partial['windows']), 1)
        self.assertEqual(partial['windows'][0]['slot'], 'primary')


FAKE_CODEX = r'''
import json, sys
MODE = request_mode
LOG = log_path
def send(item):
    sys.stdout.write(json.dumps(item) + '\n')
    sys.stdout.flush()
for line in sys.stdin:
    msg = json.loads(line)
    with open(LOG, 'a') as log:
        log.write(json.dumps(msg) + '\n')
    method, idx = msg.get('method'), msg.get('id')
    if method == 'initialize':
        if MODE == 'missing':
            send({'id': idx, 'error': {'code': -32601, 'message': 'Method not found'}})
        else:
            send({'id': 9001, 'method': 'approval/request', 'params': {}})
            send({'id': idx, 'result': {'codexHome': '/private', 'platformFamily': 'unix', 'platformOs': 'macos', 'userAgent': 'fake'}})
    elif method == 'account/read':
        if MODE == 'signed_out':
            send({'id': idx, 'result': {'account': None, 'requiresOpenaiAuth': True}})
        elif MODE == 'api_key':
            send({'id': idx, 'result': {'account': {'type': 'apiKey'}, 'requiresOpenaiAuth': True}})
        else:
            send({'id': idx, 'result': {'account': {'type': 'chatgpt', 'email': 'Person@example.com', 'planType': 'plus'}, 'requiresOpenaiAuth': True, 'userId': 'sensitive-identifier'}})
    elif method == 'account/rateLimits/read':
        if MODE == 'missing':
            send({'id': idx, 'error': {'code': -32601, 'message': 'Method not found'}})
        else:
            send({'id': idx, 'result': {'rateLimits': {'limitId': 'codex', 'primary': {'usedPercent': 90, 'windowDurationMins': 300, 'resetsAt': 1797937936}, 'secondary': {'usedPercent': 50, 'windowDurationMins': 10080, 'resetsAt': 1798419680}}}})
'''


class OfficialClientTests(unittest.TestCase):
    def fake(self, directory, mode='ok'):
        script = Path(directory) / 'codex'
        log = Path(directory) / 'log.jsonl'
        script.write_text('#!' + sys.executable + '\n' + f'MODE = {mode!r}\n' +
                          FAKE_CODEX.replace('request_mode', repr(mode)).replace('log_path', repr(str(log))))
        script.chmod(stat.S_IRWXU)
        return script, log

    def test_official_protocol_is_read_only_and_drops_private_fields(self):
        with tempfile.TemporaryDirectory() as directory:
            script, log = self.fake(directory)
            result = quota.OfficialCodexQuotaClient(executable=str(script), timeout=4).read()
            self.assertEqual(result, {'state': 'ready', 'account': {'email': 'P***@e***.com', 'plan': 'plus'},
                                      'quota': {'windows': [
                                          {'slot': 'primary', 'used_percent': 90, 'duration_minutes': 300, 'resets_at': 1797937936},
                                          {'slot': 'secondary', 'used_percent': 50, 'duration_minutes': 10080, 'resets_at': 1798419680},
                                      ], 'limited': None}})
            self.assertNotIn('Person@example.com', json.dumps(result))
            self.assertNotIn('sensitive-identifier', json.dumps(result))
            frames = [json.loads(x) for x in log.read_text().splitlines()]
            methods = [x.get('method') for x in frames if x.get('method')]
            self.assertEqual(methods, ['initialize', 'initialized', 'account/read', 'account/rateLimits/read'])
            init = next(x for x in frames if x.get('method') == 'initialize')
            self.assertFalse(init['params']['capabilities'].get('experimentalApi'))
            account = next(x for x in frames if x.get('method') == 'account/read')
            self.assertNotIn('refreshToken', account['params'])
            limits = next(x for x in frames if x.get('method') == 'account/rateLimits/read')
            self.assertEqual(limits['params'], {})
            approval = next(x for x in frames if x.get('id') == 9001 and 'method' not in x)
            self.assertIn('error', approval)

    def test_signed_out_and_api_key_are_display_states(self):
        for mode, state in (('signed_out', 'signed_out'), ('api_key', 'api_key')):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                script, log = self.fake(directory, mode)
                result = quota.OfficialCodexQuotaClient(executable=str(script), timeout=4).read()
                self.assertEqual(result['state'], state)
                self.assertNotIn('quota', result)
                self.assertNotIn('rateLimits/read', log.read_text())

    def test_older_codex_reports_unsupported_without_raw_error(self):
        with tempfile.TemporaryDirectory() as directory:
            script, _ = self.fake(directory, 'missing')
            with self.assertRaises(quota.QuotaUnavailable) as ctx:
                quota.OfficialCodexQuotaClient(executable=str(script), timeout=4).read()
            self.assertEqual(ctx.exception.code, 'unsupported')
            self.assertNotIn('Method not found', ctx.exception.message)

    def test_timeout_does_not_wait_for_a_stuck_server(self):
        with tempfile.TemporaryDirectory() as directory:
            script, _ = self.fake(directory)
            script.write_text('#!/bin/sh\nexec sleep 20\n')
            start = time.monotonic()
            with self.assertRaises(quota.QuotaUnavailable) as ctx:
                quota.OfficialCodexQuotaClient(executable=str(script), timeout=0.25).read()
            self.assertEqual(ctx.exception.code, 'codex_timeout')
            self.assertLess(time.monotonic() - start, 1.5)

    def test_missing_binary_is_reported(self):
        with self.assertRaises(quota.QuotaUnavailable) as ctx:
            quota.OfficialCodexQuotaClient(executable='/not/a/real/codex', timeout=1).read()
        self.assertEqual(ctx.exception.code, 'codex_failed')


class ServiceTests(unittest.TestCase):
    def ready(self):
        return {'state': 'ready', 'account': {'email': 'P***@e***.com', 'plan': 'plus'},
                'quota': {'windows': [{'slot': 'primary', 'used_percent': 90, 'duration_minutes': 300, 'resets_at': 10}], 'limited': False}}

    def test_ttl_and_failed_refresh_preserves_marked_stale_data(self):
        now = [1000.0]
        client = FakeClient([self.ready(), quota.QuotaUnavailable('timeout', '读取超时'), self.ready()])
        service = quota.AccountQuotaService(lambda: client, clock=lambda: now[0], refresh_interval=60)
        first = service.snapshot()
        self.assertEqual(first['observed_at'], 1000)
        self.assertFalse(first['stale'])
        now[0] = 1010
        service.snapshot(force=True)  # throttle even on a manual request
        self.assertEqual(client.calls, 1)
        now[0] = 1020
        service.snapshot()  # fresh cache, below 60s refresh interval
        self.assertEqual(client.calls, 1)
        now[0] = 1060
        stale = service.snapshot()
        self.assertEqual(client.calls, 2)
        self.assertTrue(stale['stale'])
        self.assertEqual(stale['observed_at'], 1000)
        self.assertEqual(stale['fetched_at'], 1060)
        self.assertEqual(stale['message'], '读取超时')
        self.assertEqual(stale['quota'], first['quota'])
        now[0] = 1125
        recovered = service.snapshot()
        self.assertEqual(client.calls, 3)
        self.assertFalse(recovered['stale'])
        self.assertEqual(recovered['observed_at'], 1125)
        self.assertNotIn('message', recovered)

    def test_failure_without_valid_data_has_no_fake_quota(self):
        def fail():
            raise quota.QuotaUnavailable('codex_missing', '未检测到官方 Codex CLI')
        service = quota.AccountQuotaService(fail, clock=lambda: 1000.0)
        result = service.snapshot()
        self.assertEqual(result['state'], 'unavailable')
        self.assertIsNone(result['observed_at'])
        self.assertNotIn('quota', result)
        self.assertEqual(result['code'], 'codex_missing')

    def test_manual_refresh_is_asynchronous_and_reports_in_progress(self):
        entered, release = threading.Event(), threading.Event()
        class BlockingClient:
            def read(self):
                entered.set()
                if not release.wait(2):
                    raise quota.QuotaUnavailable('timeout', 'interrupted test')
                return ServiceTests.ready(self)
        service = quota.AccountQuotaService(BlockingClient, refresh_interval=100)
        service.start()
        try:
            self.assertTrue(entered.wait(1))
            self.assertTrue(service.refreshing())
            start = time.monotonic()
            service.request_refresh()
            self.assertLess(time.monotonic() - start, 0.2)
        finally:
            release.set()
        deadline = time.monotonic() + 2
        while service.refreshing() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse(service.refreshing())
        self.assertEqual(service.state_for_api()['state'], 'ready')

    def test_concurrent_snapshot_and_manual_refresh_are_coalesced(self):
        entered, release = threading.Event(), threading.Event()
        class BlockingClient:
            calls = 0
            def read(self):
                type(self).calls += 1
                entered.set()
                if not release.wait(2):
                    raise quota.QuotaUnavailable('timeout', 'interrupted test')
                return ServiceTests.ready(self)
        service = quota.AccountQuotaService(BlockingClient, min_attempt_interval=0.001)
        service.start()
        try:
            self.assertTrue(entered.wait(1))
            snapshots = []
            workers = [threading.Thread(target=lambda: snapshots.append(service.snapshot(force=True))) for _ in range(4)]
            for worker in workers: worker.start()
            service.request_refresh()
            time.sleep(0.02)
            self.assertEqual(BlockingClient.calls, 1)
        finally:
            release.set()
        for worker in workers: worker.join(timeout=2)
        self.assertEqual(len(snapshots), 4)
        self.assertTrue(all(s['state'] == 'ready' for s in snapshots))
        deadline = time.monotonic() + 2
        while service.refreshing() and time.monotonic() < deadline: time.sleep(0.01)
        self.assertGreaterEqual(BlockingClient.calls, 2)
        self.assertFalse(service.refreshing())


if __name__ == '__main__':
    unittest.main()
