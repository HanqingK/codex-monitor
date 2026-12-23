from __future__ import annotations
"""Read-only turn summaries and time estimates for local Codex conversations."""
import json
import sqlite3
import threading
import time
from collections import defaultdict
from contextlib import closing
from pathlib import Path
from statistics import median

from activity import ActiveTurn, read_latest, summary
from project_map import load_projects

ROOT = Path.home() / '.codex'


def project_for_cwd(definitions, cwd):
    """Pick the project whose root path contains the working directory."""
    if not cwd:
        return None
    best = None
    best_len = 0
    for pid, project in definitions.items():
        for root in project.get('roots') or []:
            root = root.rstrip('/')
            if cwd == root or cwd.startswith(root + '/'):
                if len(root) > best_len:
                    best, best_len = pid, len(root)
    return best


def forecast(project, pooled, elapsed):
    """Trailing runtime distribution of completed work. No task is known until it finishes."""
    floor = 20 if elapsed < 60 else 32
    local = sorted(float(x[1] if isinstance(x,(tuple,list)) else x) for x in project if (x[1] if isinstance(x,(tuple,list)) else x) > elapsed + floor)
    other = sorted(float(x[1] if isinstance(x,(tuple,list)) else x) for x in pooled if (x[1] if isinstance(x,(tuple,list)) else x) > elapsed + floor)
    sample = local if len(local) >= 12 else other
    if len(sample) < 12:
        return None
    def pick(frac):
        return sample[int((len(sample)-1) * frac)]
    return dict(low=round(pick(.25)-elapsed), high=round(pick(.75)-elapsed),
                mid=round(median(sample)-elapsed), n=len(sample), same=sample==local,
                max_age=round(max(sample)/60, 1), flag='estimates_duration_only')


def context_root(root):
    return root/'sessions' if (root/'sessions').is_dir() else root


def side_tabs(root):
    """Map parent IDs to retained tabs. No valid layout means unknown, not closed."""
    tabs = {}
    prefix = 'thread-tab-routes-v1:'
    try:
        with closing(sqlite3.connect((root/'.codex-global-state.sqlite').as_uri()+'?mode=ro',
                                     uri=True, timeout=0.1)) as db:
            for key, value in db.execute(
                    "select key,value from settings where scope='atom' and key glob ?", (prefix+'*',)):
                try:
                    layout = json.loads(value)
                except (ValueError, TypeError):
                    continue
                if not isinstance(layout, dict) or layout.get('version') != 1:
                    continue
                routes = layout.get('routes')
                if not isinstance(routes, list):
                    continue
                ids = set()
                for route in routes:
                    if not isinstance(route, dict) or not route.get('kind'):
                        break
                    if route['kind'] == 'local-side-chat':
                        params = route.get('params')
                        uid = params.get('conversationId') if isinstance(params, dict) else None
                        if not isinstance(uid, str) or not uid:
                            break
                        ids.add(uid)
                else:
                    tabs[key[len(prefix):]] = ids
    except sqlite3.Error:
        return {}
    return tabs


def snapshot(root=ROOT, sources=None):
    now=int(time.time())
    groups=defaultdict(list)
    rows={}
    definitions,memberships,projectless=load_projects(root)
    tabs = side_tabs(root)
    with closing(sqlite3.connect((root/'state_5.sqlite').as_uri()+'?mode=ro',uri=True)) as db:
        db.execute('attach ? as hist',((root/'thread_history_1.sqlite').as_uri()+'?mode=ro',))
        db.execute('pragma query_only=on')
        db.execute('begin')
        # Stable rows: attach the latest running turn plus archived completed turns.
        # Sub-agent and guardian threads are running work too, so they join the row
        # set while a turn is in flight even though they are not conversations.
        for uid,cwd,title,model,created,parent,legacy,src in db.execute("""
          select t.id,t.cwd,substr(coalesce(nullif(t.name,''),t.title),1,85),t.model,t.created_at,t.attached_thread_parent_id,t.project_id,t.thread_source
          from threads t where archived=0 and (thread_source='user' or exists(
            select 1 from hist.thread_turns h where h.thread_id=t.id and h.status='inProgress' and h.completed_at is null))"""):
            pid=memberships.get(uid,legacy if legacy in definitions else None)
            if not pid and src!='user':
                pid=project_for_cwd(definitions,cwd)
            if not pid and uid not in projectless:
                pid=next((k for k,v in definitions.items() if v['name']=='others'),None)
            title=title.strip().split('\n')[0]
            if title.startswith(('# AGENTS.md','<environment_context','<INSTRUCTIONS>')):
                title=''
            if src=='subagent' and title.startswith('Task: '):
                title=title[6:]
            rows[uid]=dict(id=uid,project=definitions[pid]['name'] if pid else '未归入项目',project_id=pid or '',projectless=not pid,project_path=cwd.replace(str(root.parent),'~',1),
                           title=title or '未命名对话 · '+uid[:8],model=model,source=src,
                           created=created,attached=bool(parent),parent_thread_id=parent or '',parent_project='',parent_project_id='',turns=[])
        for row in rows.values():
            par=row.get('parent_thread_id')
            if par and par in tabs:
                row['side_tab_open'] = row['id'] in tabs[par]
            if row['attached'] and par and par in rows:
                row['parent_project']=rows[par]['project']
                row['parent_project_id']=rows[par]['project_id']
        for uid,tid,state,start,end,ms in db.execute("""
          select thread_id,turn_id,status,started_at,completed_at,duration_ms
          from hist.thread_turns order by started_at desc,rollout_ordinal desc"""):
            if uid not in rows:continue
            row=rows[uid]
            duration=ms/1000 if ms is not None else (end-start if start and end else None)
            if state=='completed' and duration and duration>0 and not row['attached'] and row['source']=='user':
                sample_id=(tid,duration)
                groups[row['project_id']].append(sample_id); groups[None].append(sample_id)
            row['turns'].append(dict(status=state,start=start,end=end,duration=duration,tid=tid))
        # Older Codex databases may not expose read receipts. Only trust
        # receipts that point to a terminal turn in this thread's history.
        # Codex stores a manual "mark unread" as an exact empty string. Keep
        # that distinct from receipt-derived unread so old threads bypass the
        # first-run window without relaxing checks for ordinary unread rows.
        columns = {col[1] for col in db.execute('pragma main.table_info(thread_read_receipts)')}
        if {'thread_id', 'first_unread_turn'} <= columns:
            for uid, first in db.execute("""
                select thread_id, first_unread_turn from main.thread_read_receipts
                where first_unread_turn is not null"""):
                if uid in rows:
                    if first == '':
                        rows[uid]['manual_unread'] = True
                    else:
                        rows[uid]['unread'] = any(
                            t['tid'] == first and t['end'] is not None and t['status'] != 'inProgress'
                            for t in rows[uid]['turns'])
        active=[]
        for uid,path,effort,hint_offset in db.execute("""
          select t.id,t.rollout_path,t.reasoning_effort,rollout_byte_offset from threads t join hist.thread_turns ON thread_id=id
          where archived=0 and status='inProgress' and completed_at is null
            and rollout_ordinal=(select max(rollout_ordinal) from hist.thread_turns where thread_id=id)
            and started_at is not null"""):
            if uid in rows and rows[uid]['turns'] and rows[uid]['turns'][0]['status']=='inProgress':
                active.append((uid,path,effort,hint_offset))
    sources={} if sources is None else sources
    # Read changed tails independently for every active turn, outside the DB transaction.
    threads=[]
    for uid,path,effort,hint_offset in active:
        row=rows[uid];start=row['turns'][0]['start'];turn_id=row['turns'][0]['tid']
        row['effort']=effort
        target=sources.get(uid)
        # A new native turn can be visible in the rollout before the history
        # projection catches up. Never keep a consumed reader for the old turn.
        stale = (target is None or not target.turn or target.turn.get('tid')!=turn_id
                 or (target.done and not target.turn.get('outcome')))
        if stale:
            target=ActiveTurn(uid);sources[uid]=target
            target.hint_offset=hint_offset
        try:
            if not target.turn or target.turn['tid']!=turn_id or not target.turn['outcome']:
                def read(source=target,filename=path,tid=turn_id):
                    try:read_latest(Path(filename),uid,tid,source)
                    except Exception as exc:
                        source.error='会话文件暂时不可读'
                if len(active)==1:
                    read()
                else:
                    thread=threading.Thread(target=read,daemon=True);thread.start();threads.append(thread)
        except (OSError,ValueError):
            target.error='会话文件暂时不可读'
    for thread in threads:
        thread.join(timeout=0.08)
    for uid,path,effort,hint_offset in active:
        row=rows[uid];start=row['turns'][0]['start'];turn_id=row['turns'][0]['tid'];target=sources[uid]
        row['sampled_at']=now
        if target.turn and target.turn.get('outcome') and target.turn['tid']==turn_id:
            row.update(turnState='outcome',label='已收到本轮结束记录',detail='正在等待本地历史索引更新，随后会移到历史对话。',state='attention',attentionKind='finishing',quiet=False,observed_at=now)
            row.pop('operation',None)
            continue
        if target.done and not target.turn:
            row.update(turnState='outcome',label='检测到后续会话活动',detail='对话索引尚未归档本轮，正在等待明确的结束记录。',state='attention',attentionKind='finishing',quiet=False,observed_at=now)
            row.pop('operation',None)
            continue
        if not getattr(target,'done',False):
            row.update(summary(target,now,start,True,turn_id))
            if row.get('stage',{}).get('seconds',0)>0 and row.get('last'):
                row['thinking']=round(row['stage']['seconds'],1)
            if row.get('state')=='attention' and row.get('phase_start') and now-int(row['phase_start'])>=8:
                row['operation']={'kind':'ask_user','name':'request_user_input_async','seconds':now-int(row['phase_start'])}
        if not target.turn and target.error:
            row.update(state='unknown',label='会话文件暂时不可读',detail=target.error+'; 本地历史仍显示未结束。',quiet=False)
        if not getattr(target,'done',False) and row.get('state') != 'attention':
            estimate=forecast(groups[row['project_id']],groups[None],max(0,now-start))
            if estimate:
                # Countdowns and clock ranges are relative to this sample time,
                # not to the (possibly older) timestamp of the last event.
                estimate['at']=now
                row['eta']=estimate
            else:
                row['eta']=None
    # Remove ended sources to keep memory bounded without interrupting their reader.
    for uid in list(sources):
        if uid not in rows or not rows[uid]['turns'] or rows[uid]['turns'][0]['status']!='inProgress':
            sources.pop(uid,None)
    ordered=[{'id':k,'name':v['name'],'paths':[p.replace(str(root.parent),'~',1) for p in v.get('roots',[])]} for k,v in sorted(definitions.items(),key=lambda kv:kv[1]['position'])]
    return dict(now=now,rows=list(rows.values()),projects=ordered,version=3)
