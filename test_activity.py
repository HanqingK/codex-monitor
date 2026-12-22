import tempfile
import unittest
from pathlib import Path
from activity import ActiveTurn, read_latest, summary
from datetime import datetime
BASE=10000

def at(t):return datetime.fromtimestamp(t).isoformat().replace('+00:00','Z')
def ev(t,q,top='response_item'):return {'timestamp':at(t),'type':top,'payload':q}
def call(t,ident,name='exec',**kw):return ev(t,dict(type='function_call',call_id=ident,name=name,**kw))
def ret(t,ident,text='ok'):return ev(t,dict(type='function_call_output',call_id=ident,output=text))
def msg(t,text='progress',phase='commentary'):return ev(t,dict(type='message',role='assistant',phase=phase,content=[{'type':'output_text','text':text}]))
def started(t,tid='ttt-11111111'):return ev(t,dict(type='task_started',turn_id=tid),'event_msg')
def completed(t,tid='ttt-11111111'):return ev(t,dict(type='task_complete',turn_id=tid),'event_msg')

class TestActivity(unittest.TestCase):
 def target(self):
  a=ActiveTurn('uid');a.feed(started(BASE),BASE);a.prefix=True
  return a
 def test_lag_start_tool_return_then_think(self):
  a=ActiveTurn('uid');a.feed(started(BASE),BASE)
  a.feed(call(BASE+1,'a',arguments='{"cmd":"ls"}'),BASE+1)
  self.assertEqual(a.turn['outcome'],None)
  a.feed(ret(BASE+1.2,'a','ok'),BASE+1.2)
  a.feed(msg(BASE+1.3,'正在检查项目'),BASE+1.3)
  # Summary must use response age for the waiting phase, not the tool timestamp.
  r=summary(a,BASE+60,BASE,True)
  self.assertEqual(r['state'],'working');self.assertNotIn('operation',r)
  self.assertEqual(r['last'],BASE+1);self.assertAlmostEqual(r['stage']['seconds'],58.7)
  self.assertIn('模型已发进度，等待下一步',r['label']);self.assertEqual(r['note'],'正在检查项目')
 def test_returned_is_not_a_running_command(self):
  a=self.target();a.feed(call(BASE+1,'a'),BASE+1);a.feed(ret(BASE+1.02,'a'),BASE+1.02)
  r=summary(a,BASE+10,BASE,True)
  self.assertEqual(r['label'],'等待模型继续');self.assertNotIn('operation',r);self.assertIn('上一项操作已返回',r['detail'])
 def test_mirror_is_idempotent_and_out_of_order(self):
  a=self.target();a.feed(call(BASE+10,'a'),BASE+10);a.feed(ret(BASE+10.5,'a'),BASE+10.5)
  a.feed(call(BASE+0.2,'a','exec_command'),BASE+0.2)
  self.assertEqual(len(a.recent),1);self.assertTrue(a.recent[0]['returned'])
 def test_actual_running_tool_is_observed_pending(self):
  a=self.target();a.feed(call(BASE+1,'a',arguments='{"cmd":"sleep 100"}'),BASE+1)
  for now,label in [(BASE+10,'执行一个'),(BASE+400,'长时间未收到工具返回')]:
   r=summary(a,now,BASE,True);self.assertIn(label,r['label']);self.assertEqual(r['operation']['seconds'],now-BASE-1)
  self.assertEqual(summary(a,BASE+10,BASE,True)['state'],'working')
  self.assertEqual(summary(a,BASE+400,BASE,True)['state'],'unknown')
 def test_wait_and_user_and_file(self):
  a=self.target();a.feed(call(BASE+1,'a',name='sleep',arguments='{"duration_ms":60000}'),BASE+1)
  self.assertIn('预定 60 秒',summary(a,BASE+10,BASE,True)['detail'])
  a.feed(ret(BASE+61,'a'),BASE+61);a.feed(call(BASE+62,'b',name='request_user_input_async',arguments='{"questions":[{"title":"Allow?"}]}'),BASE+62)
  r=summary(a,BASE+90,BASE,True);self.assertEqual(r['state'],'attention');self.assertEqual(r['label'],'正在把问题发给你，发送完成后等待你回答。');self.assertEqual(r['last'],BASE+62)
  a.feed(ret(BASE+62.1,'b','{}'),BASE+62.1)
  self.assertEqual(summary(a,BASE+90,BASE,True)['label'],'等待模型继续')
 def test_aborted_and_complete(self):
  for event in [completed(BASE+5),ev(BASE+5,dict(type='turn_aborted'),'event_msg')]:
   a=self.target();a.feed(event,BASE+5);self.assertIsNotNone(a.turn['outcome'])
 def test_incremental_tail_read(self):
  with tempfile.TemporaryDirectory() as tmp:
   p=Path(tmp)/'r.jsonl';p.write_text('')
   a=ActiveTurn('uid')
   with p.open('a') as f:f.write(__import__('json').dumps(started(BASE))+'\n')
   read_latest(p,'uid','ttt-11111111',a)
   with p.open('a') as f:
    f.write('{"partial":\n');f.write(__import__('json').dumps(call(BASE+1,'a'))+'\n')
   old=a.pointer;read_latest(p,'uid','ttt-11111111',a)
   self.assertGreater(a.pointer,old);self.assertFalse(a.recent[0]['returned'])
   # Concurrent independent turn must not steal the monitored active turn.
   with p.open('a') as f:
    f.write(__import__('json').dumps(completed(BASE+2))+'\n');f.write(__import__('json').dumps(started(BASE+3,'uuu-11111111'))+'\n')
   read_latest(p,'uid','ttt-11111111',a)
   read_latest(p,'uid','ttt-11111111',a);self.assertEqual(a.turn['tid'],'ttt-11111111');self.assertEqual(a.turn['outcome'],'completed')
 def test_new_turn_resets(self):
  a=self.target();a.feed(call(BASE+1,'a'),BASE+1);a.feed(ret(BASE+1.1,'a'),BASE+1.1);a.feed(completed(BASE+2),BASE+2);a.feed(started(BASE+3,'uuu-11111111'),BASE+3)
  self.assertEqual(len(a.recent),0);self.assertIsNone(a.turn['outcome']);self.assertEqual(a.turn['tid'],'uuu-11111111')
if __name__=='__main__':unittest.main()
class TestLongSession(unittest.TestCase):
 def test_exact_offset_and_earlier_target(self):
  import json,tempfile
  from pathlib import Path
  tid='zzz-00000000';old='aaa-00000000';B=datetime.now().timestamp()
  records=[started(B,tid),call(B+1,'first',arguments='{}'),ret(B+2,'first'),completed(B+3,tid),started(B+4,old),call(B+5,'second',arguments='{}')]
  body=''.join(json.dumps(x)+'\n' for x in records)
  with tempfile.TemporaryDirectory() as tmp:
   p=Path(tmp)/'rollout.jsonl';p.write_text(body);offset=body.index(chr(10))+1
   self.assertEqual(json.loads(body.splitlines()[0])['payload']['turn_id'],tid)
   a=ActiveTurn('uid');a.hint_offset=offset;read_latest(p,'uid',tid,a)
   self.assertEqual(a.turn['outcome'],'completed');self.assertEqual(a.turn['tid'],tid)
   a=ActiveTurn('uid');a.hint_offset=5;read_latest(p,'uid',tid,a)
   self.assertEqual(a.turn['outcome'],'completed');self.assertEqual(a.turn['tid'],tid)
