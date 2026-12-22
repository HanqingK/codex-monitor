import json
import threading
import time
import subprocess
import uuid
import sqlite3
import webbrowser
import sys
from live import snapshot
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

PAGE = Path(__file__).with_name('index.html')
HOST = '127.0.0.1:8765'
URL = 'http://' + HOST
_guard = threading.Lock()
_cache = {}
_last_good = [None]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if (self.headers.get('Host') != HOST or self.headers.get('Origin') != URL
                or self.headers.get('X-Monitor') != 'open' or not self.path.startswith('/open/')):
            return self.send_error(403)
        try:
            uid = str(uuid.UUID(self.path[6:]))
        except ValueError:
            return self.send_error(400)
        target = self._resolve_open_target(uid)
        if target is None:
            return self.send_error(404)
        try:
            result=subprocess.run(['/usr/bin/open', '-b', 'com.openai.codex', 'codex://threads/'+target], timeout=5).returncode
        except (OSError, subprocess.TimeoutExpired):
            return self.send_error(502)
        if result:
            return self.send_error(502)
        self.send_response(204)
        self.end_headers()

    def _resolve_open_target(self, uid):
        db = Path.home() / '.codex' / 'state_5.sqlite'
        found = False
        parent = None
        try:
            con = sqlite3.connect('file:%s?mode=ro' % db, uri=True, timeout=2)
            row = con.execute('select attached_thread_parent_id from threads where id=?', (uid,)).fetchone()
            con.close()
            found = row is not None
            parent = row[0] if row else None
        except sqlite3.Error:
            found = False
        if not found:
            return uid if any(r['id'] == uid for r in snapshot()['rows']) else None
        return parent or uid

    def do_GET(self):
        if self.headers.get('Host') != HOST or self.headers.get('Sec-Fetch-Site') == 'cross-site' and self.path != '/':
            return self.send_error(403)
        if self.path == '/':
            body, mime = PAGE.read_bytes(), 'text/html'
        elif self.path == '/api':
            try:
                with _guard:
                    last=_last_good[0]
                    try:
                        data=snapshot(sources=_cache)
                        _last_good[0]=(data['now'],data)
                    except sqlite3.Error:
                        # A short lock/IO race must not turn an active task into 'ended'.
                        if last is None: raise
                        data=last[1]
                        delay=int(time.time())-last[0]
                        data={**data,'delayed':delay}
                        if delay>=60: raise
                body, mime = json.dumps(data).encode(), 'application/json'
            except sqlite3.Error:
                return self.send_error(503)
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Type',mime+'; charset=utf-8')
        self.send_header('Content-Length',str(len(body)))
        if self.path == '/api':
            self.send_header('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'")
        else:
            self.send_header('Content-Security-Policy', "default-src 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
        self.send_header('Referrer-Policy','no-referrer')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self,*args):
        pass


if __name__ == '__main__':
    server = ThreadingHTTPServer(('127.0.0.1',8765),Handler)
    if '--open' in sys.argv:
        webbrowser.open(URL)
    server.serve_forever()
