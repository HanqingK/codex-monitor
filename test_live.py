import datetime
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import live


def stamp(t):
    return datetime.datetime.fromtimestamp(t).isoformat().replace('+00:00', 'Z')


def event(t, **q):
    return json.dumps({'timestamp': stamp(t), 'type': 'response_item', 'payload': q})


class TestMonitor(unittest.TestCase):
    @patch('live.time.time', return_value=1000)
    def test_manual_unread_is_exact_empty_receipt(self, _):
        uid = '00000000-0000-4000-8000-000000000001'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = sqlite3.connect(root/'state_5.sqlite')
            self.addCleanup(db.close)
            db.execute('attach ? as hist', (str(root/'thread_history_1.sqlite'),))
            db.executescript('''
            create table threads(id,cwd,name,title,model,created_at,attached_thread_parent_id,archived,thread_source,rollout_path,reasoning_effort,project_id);
            create table hist.thread_turns(thread_id,turn_id,status,started_at,completed_at,duration_ms,rollout_ordinal,rollout_byte_offset);
            create table thread_read_receipts(thread_id,first_unread_turn);
            ''')
            db.execute('insert into threads values(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
                       (uid, '/a', 'Old', '', 'm', 1, None, 0, 'user', '/no/file', 'high', None))
            db.execute('insert into hist.thread_turns values(?, ?, ?, ?, ?, ?, ?, ?)',
                       (uid, 'old-turn', 'completed', 10, 20, 10000, 1, None))
            db.execute('insert into thread_read_receipts values(?, ?)', (uid, ''))
            db.commit()
            def read():
                return {r['id']: r for r in live.snapshot(root, sources={})['rows']}[uid]
            manual = read()
            self.assertEqual(manual['turns'][0]['tid'], 'old-turn')
            self.assertIs(manual['manual_unread'], True)
            self.assertNotIn('unread', manual)
            # Ordinary non-empty receipts keep their existing terminal-turn rule.
            for value, expected in [('missing-turn', False), ('old-turn', True), (None, False)]:
                db.execute('update thread_read_receipts set first_unread_turn=? where thread_id=?', (value, uid))
                db.commit()
                row = read()
                self.assertNotIn('manual_unread', row)
                self.assertEqual(row.get('unread', False), expected)
            # Whitespace is not the exact empty-string marker.
            db.execute('update thread_read_receipts set first_unread_turn=? where thread_id=?', (' ', uid))
            db.commit()
            row = read()
            self.assertNotIn('manual_unread', row)
            self.assertFalse(row['unread'])
            # Re-marking unread after reading brings the old thread back.
            db.execute('update thread_read_receipts set first_unread_turn=? where thread_id=?', ('', uid))
            db.commit()
            self.assertTrue(read()['manual_unread'])
    def test_estimate(self):
        self.assertIsNone(live.forecast([], [70]*7 + [10]*20, 30))
        self.assertTrue(live.forecast([80]*20, [80]*20 + [90]*50, 30)['same'])
        self.assertEqual(live.forecast([390]*20, [390]*20 + [660]*80, 300)['mid'], 90)
        self.assertIsNone(live.forecast([], [390]*11, 300))
    @patch('live.time.time', return_value=1000)
    def test_lifecycle(self, _):
        import builtins; orig=print
        def dbg(*a,**k): builtins.print(*(repr(x)[:500] for x in a),**k)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = sqlite3.connect(root/'state_5.sqlite')
            self.addCleanup(db.close)
            db.execute('attach ? as hist', (str(root/'thread_history_1.sqlite'),))
            db.executescript('''
            create table threads(id,cwd,name,title,model,created_at,attached_thread_parent_id,archived,thread_source,rollout_path,reasoning_effort,project_id);
            create table projects(id text primary key,name text,position integer);
            create table hist.thread_turns(thread_id,turn_id,status,started_at,completed_at,duration_ms,rollout_ordinal,rollout_byte_offset);
            insert into threads values('a','/a','A','','m',1,null,0,'user','/no/file','high',null),
             ('b','/b','B','','m',2,'a',0,'user','/no/file','high',null),
             ('c','/a','C','','m',3,null,0,'user','/no/file','high',null),
             ('d','/b','D','','m',4,null,0,'guardian_review','/no/file','high',null);
            insert into hist.thread_turns values('a','t1','failed',10,20,10000,1,null),
            ('a','t2','inProgress',50,null,null,2,null),('b','t3','inProgress',900,null,null,1,null),
            ('c','t4','inProgress',200,null,null,1,null),('d','t5','inProgress',990,null,null,1,null);
            ''')
            sources = {}
            def read():
                return {r['id']: r for r in live.snapshot(root, sources=sources)['rows']}
            rows = read()
            self.assertEqual(set(rows), set('abcd'))
            self.assertEqual(rows['a']['source'], 'user')
            self.assertEqual(rows['d']['source'], 'guardian_review')
            self.assertEqual(rows['a']['state'], 'unknown')  # no readable native log
            self.assertTrue(rows['b']['attached'])
            self.assertNotIn('side_tab_open', rows['b'])
            state = sqlite3.connect(root/'.codex-global-state.sqlite')
            self.addCleanup(state.close)
            state.execute('create table settings(scope,key,value)')
            state.execute("insert into settings values('atom','thread-tab-routes-v1:a',null)")
            def layout(value):
                state.execute('update settings set value=?', (json.dumps(value),))
                state.commit()
                return read()['b'].get('side_tab_open')
            side = {'kind': 'local-side-chat', 'params': {'conversationId': 'b'}}
            self.assertIs(layout({'version': 1, 'routes': [side]}), True)
            self.assertIs(layout({'version': 1, 'routes': [{'kind': 'browser'}]}), False)
            self.assertIs(layout({'version': 1, 'routes': []}), False)
            for invalid in ({}, {'version': 2, 'routes': []},
                            {'version': 1, 'routes': [{'kind':'local-side-chat'}]}):
                self.assertIsNone(layout(invalid))
            state.execute("update settings set value='broken'")
            state.commit()
            self.assertNotIn('side_tab_open', read()['b'])
            db.execute("update hist.thread_turns set status='completed',completed_at=1000 where thread_id='a' and turn_id='t2'")
            db.commit()
            self.assertNotIn('last', read()['a'])  # completed projection wins for history
            db.execute('create table thread_read_receipts(thread_id,first_unread_turn)')
            db.execute("insert into thread_read_receipts values('a','t2')")
            db.commit()
            self.assertTrue(read()['a']['unread'])
            for value in ('t3', None):
                db.execute('update thread_read_receipts set first_unread_turn=?', (value,))
                db.commit()
                self.assertFalse(read()['a'].get('unread'))
            p = root/'session.jsonl'
            p.write_text(chr(10).join([
                json.dumps({'timestamp': stamp(50), 'type': 'event_msg', 'payload': {'type': 'task_started', 'turn_id': 't2'}}),
                event(51, type='custom_tool_call', name='exec', call_id='x', input='{}'),
                event(52, type='custom_tool_call_output', call_id='x', output='done'),
                event(60, type='message', role='assistant', phase='commentary', content=[{'type': 'output_text', 'text': 'agent is working'}])])+chr(10))
            db.execute("update threads set rollout_path=? where id='a'", (str(p),))
            db.execute("update hist.thread_turns set status='inProgress',completed_at=null where thread_id='a' and turn_id='t2'")
            db.commit()
            rows = read()

            self.assertEqual(rows['a']['label'], '模型已发进度，等待下一步')
            self.assertNotIn('operation', rows['a'])
            with p.open('a') as f:
                f.write(event(63, type='function_call', name='exec', call_id='y', arguments='{}')+chr(10))
            rows = read()
            self.assertEqual(rows['a']['operation']['id'], 'y')
            self.assertIsNone(rows['a'].get('eta'))  # fixture has no completed historical samples
            # Start marker outside the bounded tail must not produce a misleading state.
            p.write_text('x' * 10 + '\n' + p.read_text())
            rows = live.snapshot(root, sources={})['rows']
            self.assertEqual(next(r for r in rows if r['id']=='a')['state'], 'unknown')


if __name__ == '__main__':
    unittest.main()
