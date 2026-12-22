import sqlite3,json,tempfile
from pathlib import Path
from project_map import load_projects
import live
from unittest.mock import patch

def test_shared_cwds_and_projectless():
 with tempfile.TemporaryDirectory() as tmp:
  root=Path(tmp); db=sqlite3.connect(root/'state_5.sqlite')
  db.execute('attach ? as hist',(str(root/'thread_history_1.sqlite'),))
  db.executescript("""create table threads(id,cwd,name,title,model,created_at,attached_thread_parent_id,archived,thread_source,rollout_path,reasoning_effort,project_id);
  create table hist.thread_turns(thread_id,turn_id,status,started_at,completed_at,duration_ms,rollout_ordinal,rollout_byte_offset);
  insert into threads values
    ('one','/src/core','核心任务','','m',1,null,0,'user','/no/file','high',null),
    ('two','/src/core','算法任务','','m',2,null,0,'user','/no/file','high',null),
    ('three','/tmp/scratch','临时对话','','m',3,null,0,'user','/no/file','high',null);
  insert into hist.thread_turns values ('one','t1','completed',10,20,10000,1,null),('two','t2','inProgress',20,null,null,1,null);
  """);db.commit()
  other=sqlite3.connect(root/'.codex-global-state.sqlite')
  other.execute('create table settings(scope text,key text,value text,PRIMARY KEY(scope,key))')
  vals={'local-projects':{'pid-core':{'id':'pid-core','name':'核心项目','rootPaths':['/src/core']},'pid-algo':{'id':'pid-algo','name':'算法项目','rootPaths':['/src/core']}},'project-order':['pid-algo','pid-core'],'thread-project-assignments':{'one':{'projectKind':'local','projectId':'pid-core'},'two':{'projectKind':'local','projectId':'pid-algo'}},'projectless-thread-ids':['three']}
  for k,v in vals.items():other.execute("insert into settings values('global',?,?)",(k,json.dumps(v)))
  other.commit();other.close()
  with patch('live.time.time',return_value=100):
   s=live.snapshot(root)
  defs=load_projects(root)[0];assert [defs[k]['name'] for k in sorted(defs,key=lambda k:defs[k]['position'])]==['算法项目','核心项目']
  got={r['id']:r for r in s['rows']}
  assert got['one']['project_id']=='pid-core' and got['two']['project_id']=='pid-algo' and got['two']['project']=='算法项目'
  assert got['three']['project']=='未归入项目' and not got['three']['project_id']
  # Built-in project order preserved; projectless separated.
  assert [p['name'] for p in s['projects']]==['算法项目','核心项目']
  # ETA pool uses project id, not path, so same cwd chats do not cross pools accidentally.
  assert got['two']['eta'] is None
if __name__=='__main__': test_shared_cwds_and_projectless();print('project mapping tests passed')
