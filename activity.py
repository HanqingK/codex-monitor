"""Read the latest active turn from append-only native rollout metadata.

Never expose message contents. SQLite is used only to locate native logs and
establish active turns; the raw log supplies precise, in-flight operation state.
"""
import bisect
import json
import math
from collections import deque
from datetime import datetime
NEWLINE=b'\n'


def seconds(stamp):
    try:
        return datetime.fromisoformat(stamp.replace('Z', '+00:00')).timestamp()
    except (ValueError, TypeError, AttributeError):
        return None


def args(q):
    val = q.get('arguments', q.get('input', '{}'))
    if isinstance(val, dict):
        return val
    try:
        obj = json.loads(val)
        return obj if isinstance(obj, dict) else {}
    except (ValueError, TypeError):
        return {}


class ActiveTurn:
    def __init__(self, uid):
        self.uid = uid
        self.turn = None
        self.calls = {}
        self.recent = deque(maxlen=15)
        self.pointer = 0
        self.prefix = False
        self.error = None
        self.hint_offset = None
        self.rebase = False
        self.done = False
        self.start_set = False
        self.tail_state = None
        self.tail_complete = False

    def feed(self, record, ts):
        q = record.get('payload', {})
        top = record.get('type')
        kind = q.get('type')
        if kind == 'task_started':
            tid = q.get('turn_id') or q.get('turn', {}).get('id')
            self.calls.clear()
            self.recent.clear()
            self.turn = dict(tid=tid, start=ts, begin=ts, activity=ts, response=ts,
                             operations=[], outcome=None, last='received')
            self.pointer += 1
            self.prefix = self.turn['begin'] < ts - 1
            return
        if not self.turn or self.turn['outcome']:
            return
        if kind == 'task_complete' and q.get('turn_id', '').startswith((self.turn['tid'] or '')[:8]):
            self.turn['outcome'] = 'completed'
            self.turn['duration_ms'] = q.get('duration_ms')
            self.turn['activity'] = ts
            return
        if kind == 'turn_aborted':
            self.turn['outcome'] = 'aborted'
            self.turn['activity'] = ts
            return
        if top == 'event_msg' and kind == 'user_message':
            self.turn['activity'] = self.turn['response'] = ts
            self.turn['last'] = 'received'
            return
        if top == 'response_item' and kind == 'message' and q.get('role') == 'assistant':
            phase = q.get('phase') or ''
            texts = q.get('content')
            text = ' '.join(x.get('text', '') for x in texts if isinstance(x, dict) and x.get('type') in ('output_text', 'text')) if isinstance(texts, list) else ''
            self.turn['activity'] = ts
            if phase in ('final_answer', 'commentary') or (text and not phase and kind == 'agent_message'):
                self.turn['response'] = ts
                self.turn['last'] = phase if phase else 'message'
                if text:
                    self.turn['note'] = text
                    # Minimal whitespace normalization for the compact progress strip.
                    self.turn['note'] = ' '.join(text.split())[:240]
            return
        if top == 'response_item' and kind in ('custom_tool_call', 'function_call'):
            cid = q.get('call_id')
            if not cid or cid in self.calls:
                return
            name = q.get('name') or ''
            namespace = q.get('namespace') or ''
            # The generic function_call mirror duplicates the earlier custom_tool_call.
            person_input = name in ('request_user_input', 'request_user_input_async')
            tool = {'exec': 'shell', 'js': 'browser', 'wait': 'wait_cell', 'sleep': 'sleep',
                    'request_user_input_async': 'ask_user', 'request_user_input': 'ask_user',
                    'spawn_agent': 'agent', 'send_message': 'agent', 'wait_agent': 'agent',
                    'apply_patch': 'edit', 'write_stdin': 'wait_cell', 'exec_command': 'shell'}.get(name, 'tool')
            info = args(q)
            op = dict(id=cid, tool=tool, name=name, returned=False, start=ts,
                      waited=info.get('yield_time_ms') if name in ('wait', 'write_stdin') else None,
                      duration=info.get('duration_ms') if name == 'sleep' else None,
                      target=str(info.get('cell_id') or info.get('target') or '')[:50],
                      title=str(info.get('title') or '').strip()[:120] or None)
            self.calls[cid] = op
            self.recent.append(op)
            self.turn['activity'] = ts
            self.turn['last'] = 'tool'
            return
        if top == 'response_item' and kind in ('custom_tool_call_output', 'function_call_output'):
            op = self.calls.get(q.get('call_id'))
            if not op or op['returned']:
                return
            op['returned'] = True
            op['returned_at'] = ts
            if op['tool'] == 'shell' and op['name'] in ('exec', 'wait', 'write_stdin'):
                def plain(v):
                    if isinstance(v, str):
                        try:
                            parsed = json.loads(v)
                            if isinstance(parsed, (list, dict)):
                                return plain(parsed)
                        except (ValueError, TypeError):
                            pass
                        return v
                    if isinstance(v, list):
                        return '\n'.join(plain(i) for i in v)
                    if isinstance(v, dict):
                        return str(v.get('text', ''))
                    return ''
                out = plain(q.get('output'))
                prefix = out.split('Output:', 1)[1] if 'Output:' in out[:300] else out
                marker = prefix.strip().split('\n', 1)[0].strip()[:160]
                op['headline'] = marker
            self.turn['activity'] = ts
            self.turn['last'] = 'returned'


def read_latest(path, uid, wanted_tid, target):
    """Tail only the requested turn. Jump past older turns using the projection
    byte offset when it matches a real task_started record; fall back to scanning.
    """
    if target.done:return
    size=path.stat().st_size
    if not target.turn or not target.pointer:
        offset=target.hint_offset
        marker=wanted_tid.encode()
        starts=[]
        if isinstance(offset,int) and 0<=offset<size:starts.append(offset)
        tail=max(0,size-4_000_000)
        if tail not in starts:starts.append(tail)
        with path.open('rb') as scan:
            for begin in starts:
                scan.seek(begin)
                while True:
                    raw=scan.readline()
                    if not raw:break
                    if b"task_started" not in raw or marker not in raw:continue
                    try:rec=json.loads(raw)
                    except ValueError:continue
                    q=rec.get('payload',{})
                    if rec.get('type')=='event_msg' and q.get('type')=='task_started' and q.get('turn_id')==wanted_tid:
                        target.feed(rec,seconds(rec['timestamp']));target.pointer=scan.tell();target.prefix=True;break
                if target.turn:break
    if target.done or not target.turn:return
    with path.open('rb') as f:
        f.seek(target.pointer)
        for raw in f:
            if not raw.endswith(NEWLINE):break
            target.pointer=f.tell()
            try:rec=json.loads(raw)
            except (ValueError,UnicodeDecodeError):continue
            ts=seconds(rec.get('timestamp'))
            if ts is None:continue
            q=rec.get('payload',{})
            if q.get('type')=='task_started' and q.get('turn_id')!=wanted_tid:
                target.done=True;return
            target.feed(rec,ts)
            if target.turn and target.turn.get('outcome'):
                target.done=True;return


def summary(target, now, start, active, wanted_tid=None):
    """Translate observed events into conservative, user-facing descriptions."""
    if not target.turn or (wanted_tid is not None and target.turn['tid'] != wanted_tid and not target.turn['outcome']) or (target.prefix and target.turn['begin'] < start - 1):
        return dict(last=start, quiet=False, event='活动记录未就绪', ongoing=None,
                    note=None, state='unknown', label='记录较少', detail='正在等待本轮状态落盘。',
                    stage={'seconds': max(0, now-start), 'hint': '暂时无法区分思考和执行。'})
    t = target.turn
    age = max(0, now - t['activity'])
    elapsed = max(0, now - start)
    pending = [op for op in target.recent if not op['returned']]
    op = pending[-1] if pending else None
    quiet = age >= 360
    common = dict(last=math.floor(t['activity']), quiet=quiet, note=t.get('note'),
                  state='working', phase_start=math.floor(t['activity']),turnState=t['last'],
                  phase_age=round(age, 1), observed_at=now)
    if t['last'] == 'tool' and op:
        kind=op['tool']; names={'shell':'运行命令','browser':'操作内置浏览器','agent':'协作子任务',
            'ask_user':'等待你回答','sleep':'定时等待','wait_cell':'等待任务输出','edit':'应用修改','tool':'运行工具'}
        detail = '正在'+names[kind]
        if op['name']=='agent':
            detail='整理或发送子任务上下文'
        if op['name']=='request_user_input_async':
            detail='正在把问题发给你，发送完成后等待你回答。'
        elif op['name']=='sleep' and op['duration']:
            detail='等待计时，预定 '+str(round(op['duration']/1000))+' 秒'
        elif kind=='wait_cell' and op['waited']:
            detail += '，本次最多等 '+str(round(op['waited']/1000))+' 秒'
        elif kind=='shell' and op['name']=='exec':
            detail='执行一个命令或工具调用'
        if op['name']=='request_user_input_async':
            common['state']='attention';common['attentionKind']='input'
        if op.get('target'):
            detail+=' · '+op['target']
        if op.get('title'):
            detail+=' · 《'+op['title']+'》'
        if age>=10:
            common['observed_at']=round(op['start'],1)
        common.update(label=detail, detail=(detail+' · ' if op['name'] in ('sleep','wait','ask_user') else '')+'尚未收到返回记录 · 已等待 '+human(age)+' · 开始于 '+clock(op['start']))
        if quiet:
            common.update(state='unknown',label='长时间未收到工具返回',detail='可能是外部请求在等待，也可能客户端已中断。没有返回证据，无法区分。')
        op_out=dict(kind=kind,name=op['name'],id=op['id'],seconds=round(age,1),target=op['target'],title=op['title'])
        common['stage']={'seconds':round(age,1),'kinds':[kind],'hint':stage_hint(kind, op)}
        common['operation']=op_out
        return common
    if t['last'] in ('received','returned'):
        label='等待模型开始或继续' if t['last']=='received' else '等待模型继续'
        detail=('已收到你的消息，尚未观察到模型输出。' if t['last']=='received' else '上一项操作已返回，等待模型处理结果或继续调用工具。')
        common.update(label=label,detail=detail+' 若持续较久，可能还在排队或准备上下文。',
                      stage={'seconds':round(age,1),'kinds':[],'hint':'这段时间混合了模型思考和客户端处理，无法精确拆开。'})
        if age>=60:
            common.update(label=label+' · '+human(age),detail=detail+' 尚无新的模型回复或工具记录。')
        return common
    if t['last'] in ('commentary','final_answer','message'):
        if t['last']=='final_answer':
            common.update(state='attention',attentionKind='finishing',label='已形成回复，等待收尾确认',detail='可见的最终回复已生成。本地会话尚未确认本轮结束，页面不把它计为已完成。',
                          stage={'seconds':round(age,1),'kinds':[],'hint':'等待完成记录或后续收尾操作。'})
        else:
            common.update(label='模型已发进度，等待下一步',detail='最新可读内容是进度回复。接下来可能继续调用工具、修正方案或整理答复；仅凭文本无法确定。',
                          stage={'seconds':round(age,1),'kinds':[],'hint':'等待模型决定下一步。'})
        return common
    common.update(state='unknown',label='等待新的会话记录',detail='当前记录尚不足以判断模型正在做什么。')
    return common


def clock(s):
    return datetime.fromtimestamp(s).strftime('%H:%M:%S')


def human(s):
    s=int(max(0,s))
    if s<60:return f'{s} 秒'
    if s<3600:return f'{s//60} 分 {s%60:02d} 秒'
    return f'{s//3600} 时 {s%3600//60} 分'


def stage_hint(kind,op):
    if kind=='browser':return '浏览器调用已超过 10 秒，可能仍在等待页面或脚本。具体执行步骤无法由这段日志确认。'
    if kind=='ask_user':return '等待用户作答的时间不应算进 Agent 工作耗时。'
    if kind=='agent':return '只看到协作调用尚未返回，不确定是否在执行附属任务。'
    if kind=='sleep':return '这是一段明确计时的等待，不是模型思考。'
    if kind=='wait_cell':return '程序在等待后台执行继续；可能包含模型等待，也可能只是轮询。'
    return '这条调用仍在等待返回。耗时可能包含程序运行、网络或外部服务等待，不一定是模型推理。'
