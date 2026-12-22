import io
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from server import Handler, HOST, URL


class OpenThreadTests(unittest.TestCase):
    @patch('server.subprocess.run')
    def test_open_selected_thread_without_redirect(self, run):
        parent = '00000000-0000-4000-8000-000000000001'
        side = '00000000-0000-4000-8000-000000000002'
        run.return_value.returncode = 0
        request = Handler.__new__(Handler)
        request.headers = {'Host': HOST, 'Origin': URL, 'X-Monitor': 'open'}
        request.send_error = Mock()
        request.send_response = Mock()
        request.end_headers = Mock()
        with tempfile.TemporaryDirectory() as home, patch('server.Path.home', return_value=Path(home)):
            root = Path(home)/'.codex'
            root.mkdir()
            db = sqlite3.connect(root/'state_5.sqlite')
            db.execute('create table threads(id, attached_thread_parent_id)')
            db.executemany('insert into threads values(?,?)', [(side, parent), (parent, None)])
            db.commit()
            db.close()
            for uid in (side, parent):
                request.path = '/open/' + uid
                request.do_POST()
                request.send_response.assert_called_with(204)
                run.assert_called_with(['/usr/bin/open', '-b', 'com.openai.codex',
                                        'codex://threads/' + uid], timeout=5)
            request.path = '/open/00000000-0000-4000-8000-000000000003'
            request.do_POST()
            request.send_error.assert_called_with(404)
            self.assertEqual(run.call_count, 2)


class AccountHTTPTests(unittest.TestCase):
    def handler(self):
        request = Handler.__new__(Handler)
        request.wfile = io.BytesIO()
        request.send_response = Mock()
        request.send_header = Mock()
        request.end_headers = Mock()
        request.send_error = Mock()
        return request

    def test_cors_and_token_header_gate_refresh(self):
        for headers in ({'Host': HOST}, {'Host': HOST, 'X-Monitor': 'account'},
                        {'Host': HOST, 'Origin': URL, 'X-Monitor': 'open'},
                        {'Host': 'evil.example:8765', 'Origin': URL, 'X-Monitor': 'account'}):
            request = self.handler(); request.path = '/account/refresh'; request.headers = headers
            with patch('server._quota') as quota:
                request.do_POST()
                request.send_error.assert_called_once_with(403)
                quota.request_refresh.assert_not_called()

    def test_refresh_returns_immediately_with_snapshot_and_spinner(self):
        request = self.handler(); request.path = '/account/refresh'
        request.headers = {'Host': HOST, 'Origin': URL, 'X-Monitor': 'account'}
        with patch('server._quota') as quota:
            quota.state_for_api.return_value = {'state': 'ready', 'refreshing': True}
            request.do_POST()
            quota.request_refresh.assert_called_once_with()
            request.send_response.assert_called_once_with(202)
        self.assertIn(b'"refreshing": true', request.wfile.getvalue())

    def test_account_requires_local_host_and_rejects_cross_site(self):
        for headers in ({'Host': 'remote.example'}, {'Host': HOST, 'Sec-Fetch-Site': 'cross-site'}):
            request = self.handler(); request.path = '/api/account'; request.headers = headers
            with patch('server._quota') as quota:
                request.do_GET()
                request.send_error.assert_called_once_with(403)
                quota.state_for_api.assert_not_called()

    def test_first_account_request_returns_204_while_loading(self):
        request = self.handler(); request.path = '/api/account'; request.headers = {'Host': HOST}
        with patch('server._quota') as quota:
            quota.state_for_api.return_value = None
            request.do_GET()
            quota.start.assert_called_once_with()
            request.send_response.assert_called_once_with(204)
        self.assertEqual(request.wfile.getvalue(), b'')
