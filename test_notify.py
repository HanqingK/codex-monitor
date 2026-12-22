"""只测通知状态机与接口校验；不访问真实 API，不构建或调用系统通知。"""
import io
import json
import unittest
import urllib.error
from unittest.mock import patch

import notify


def row(uid, state="working", quiet=False, status=None, **extra):
    record = {"id": uid, "title": f"任务 {uid}", "project": "/tmp/demo",
              "state": state, "last": 100, "quiet": quiet}
    if status is not None:
        record["turns"] = [{"status": status}]
    record.update(extra)
    return record


def history(uid, status):
    return {"id": uid, "title": f"任务 {uid}", "project": "/tmp/demo",
            "turns": [{"status": status}]}


class TestMonitor(unittest.TestCase):
    def test_finishing_is_not_user_input_and_real_question_still_alerts(self):
        base = row('x', state='attention', attentionKind='finishing')
        m = notify.Monitor()
        self.assertEqual(m.poll([base]), [])
        user = [row('x', state='attention', attentionKind='input')]
        self.assertEqual([a.kind for a in m.poll(user)], ['attention'])
        self.assertEqual(m.poll(user), [])
        self.assertEqual(m.poll([base]), [])  # question answered, resumed finishing is silent

    def test_first_snapshot_is_silent_baseline_and_new_attention_only(self):
        monitor = notify.Monitor()
        self.assertEqual(monitor.poll([
            row("wait"), row("stalled", "unknown", True), row("active"), history("old", "completed"),
        ]), [])
        alerts = monitor.poll([
            row("wait"), row("stalled", "unknown", True), row("active"), history("old", "completed"),
            row("new-work"), row("new-wait", "attention"), row("new-stall", "unknown", True),
        ])
        self.assertEqual([(a.kind, a.row_id) for a in alerts],
                         [("attention", "new-wait"), ("quiet", "new-stall")])
        self.assertIn("任务 new-wait", alerts[0].body)

    def test_repeated_attention_and_quiet_are_silent_but_state_transitions_alert(self):
        monitor = notify.Monitor(cooldown=0)
        monitor.poll([row("a"), row("b", "attention")])
        self.assertEqual(monitor.poll([row("a"), row("b", "attention")]), [])
        self.assertEqual(monitor.poll([row("a"), row("b", "attention")]), [])
        self.assertEqual(monitor.poll([row("a"), row("b", "working")]), [])
        [quiet] = monitor.poll([row("a"), row("b", "working", True)])
        self.assertEqual((quiet.kind, quiet.row_id), ("quiet", "b"))
        self.assertEqual(monitor.poll([row("a"), row("b", "working", True)]), [])
        [resumed] = monitor.poll([row("a"), row("b", "attention", True)])
        self.assertEqual(resumed.kind, "attention")
        [quiet_again] = monitor.poll([row("a"), row("b", "working", True)])
        self.assertEqual(quiet_again.kind, "quiet")

    def test_cooldown_only_suppresses_repeated_quiet(self):
        monitor = notify.Monitor(cooldown=60)
        monitor.poll([row("a")])
        self.assertEqual(len(monitor.poll([row("a", "unknown", True)], now=10)), 1)
        self.assertEqual(monitor.poll([row("a", "working", False)], now=20), [])
        self.assertEqual(monitor.poll([row("a", "unknown", True)], now=30), [])
        self.assertEqual(monitor.poll([row("a", "working", False)], now=40), [])
        self.assertEqual(monitor.poll([row("a", "unknown", True)], now=50), [])
        self.assertEqual(monitor.poll([row("a", "working", False)], now=79), [])
        self.assertEqual(len(monitor.poll([row("a", "unknown", True)], now=80)), 1)
        self.assertEqual(monitor.poll([row("a", "working", False)], now=81), [])
        self.assertEqual(len(monitor.poll([row("a", "attention", False)], now=72)), 1)
        self.assertEqual(monitor.poll([row("a", "working", False)], now=73), [])
        self.assertEqual(len(monitor.poll([row("a", "attention", False)], now=74)), 1)
        self.assertEqual(len(monitor.poll([row("a"), row("b", "attention")], now=75)), 1)

    def test_finished_results_and_missing_row_once_each(self):
        monitor = notify.Monitor(cooldown=0)
        initial = [row(uid) for uid in ("done", "failed", "aborted", "other", "gone")]
        monitor.poll(initial)
        final = [history("done", "completed"), history("failed", "failed"),
                 history("aborted", "interrupted"), history("other", "mystery")]
        alerts = monitor.poll(final)
        self.assertEqual([a.kind for a in alerts], ["ended"] * 5)
        self.assertIn("已完成", alerts[0].body)
        self.assertIn("失败", alerts[1].body)
        self.assertIn("已中断", alerts[2].body)
        self.assertIn("最终状态未知", alerts[3].body)
        self.assertIn("已离开看板", alerts[4].body)
        self.assertEqual(monitor.poll(final), [])
        self.assertEqual(monitor.poll([]), [])

    def test_history_only_and_malformed_rows_do_not_alert(self):
        monitor = notify.Monitor()
        self.assertEqual(monitor.poll([history("old", "completed"), row("bad", "surprise")]), [])
        self.assertEqual(monitor.poll([history("old", "completed"), row("bad", "surprise")]), [])

    def test_state_requires_last_and_non_boolean_state(self):
        monitor = notify.Monitor()
        monitor.poll([history("history", "completed"), row("live")])
        alerts = monitor.poll([history("history", "completed"), history("live", "completed")])
        self.assertEqual([a.kind for a in alerts], ["ended"])
        self.assertTrue(all(a.row_id == "live" for a in alerts))
        bad = notify.Monitor()
        bad.poll([row("bad")])
        weird = row("bad")
        weird["state"] = True
        self.assertEqual([a.kind for a in bad.poll([weird])], ["ended"])

    def test_message_cleaning_and_result_keys(self):
        monitor = notify.Monitor()
        monitor.poll([row("a", title="  first\nsecond  ", project="~/x")])
        [alert] = monitor.poll([{**history("a", "completed"), "result": "FAILED", "outcome": "success"}])
        self.assertIn("~/x · first second", alert.body)
        self.assertIn("失败", alert.body)
        monitor.poll([row("x")])
        self.assertIn("任务 x", monitor.poll([row("x", "unknown", True)])[0].body)
        self.assertEqual([a.kind for a in monitor.poll([row("x", "attention", title="\n\t")])], ["attention"])

    def test_validation(self):
        with self.assertRaises(ValueError):
            notify.Monitor(cooldown=-1)
        monitor = notify.Monitor()
        monitor.poll([])
        with self.assertRaises(notify.APIError):
            monitor.poll({})
        self.assertEqual(notify.parse_payload({"version": 3, "rows": []}), [])
        for bad in (None, [], {}, {"version": 2, "rows": []}, {"version": 3}, {"version": True, "rows": []}):
            with self.subTest(bad=bad), self.assertRaises(notify.APIError):
                notify.parse_payload(bad)

    def test_fetch_rows_version3_and_errors_without_network(self):
        class Response(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *args):
                self.close()

        class Opener:
            def __init__(self, body):
                self.body = body

            def open(self, request, timeout):
                return Response(self.body)

        url = "http://127.0.0.1:8765/api"
        payload = {"version": 3, "rows": [row("one")]}
        with patch.object(notify.urllib.request, "build_opener", return_value=Opener(json.dumps(payload).encode())) as build:
            self.assertEqual(notify.fetch_rows(url), payload["rows"])
            self.assertIsInstance(build.call_args.args[0], notify.urllib.request.ProxyHandler)
        with patch.object(notify.urllib.request, "build_opener", return_value=Opener(b'{"version":2,"rows":[]}')):
            with self.assertRaises(notify.APIError):
                notify.fetch_rows(url)
        with patch.object(notify.urllib.request, "build_opener", return_value=Opener(b"not-json")):
            with self.assertRaises(notify.APIError):
                notify.fetch_rows(url)
        with patch.object(notify.urllib.request, "build_opener", return_value=Opener(b"{}")):
            with self.assertRaises(notify.APIError):
                notify.fetch_rows(url)
        with patch.object(notify.urllib.request, "build_opener") as build:
            for bad in ("https://127.0.0.1:8765/api", "http://example.com/api", "http://127.0.0.1.evil/api", "file:///tmp/api"):
                with self.subTest(bad=bad), self.assertRaises(notify.APIError):
                    notify.fetch_rows(bad)
            self.assertFalse(build.called)


if __name__ == "__main__":
    unittest.main()
