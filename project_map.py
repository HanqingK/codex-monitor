"""Read-only membership from the unified Codex sidebar state."""
import json
import sqlite3
from contextlib import closing


def load_projects(root):
    """Return project definitions, thread -> project id, and projectless ids.

    Logical projects can share a working directory. Never use cwd to invent
    groups when the official membership exists. Missing state falls back to
    the optional legacy thread column.
    """
    definitions = {}
    assignments = {}
    projectless = set()
    state = root/'.codex-global-state.sqlite'
    if state.exists():
        try:
            with closing(sqlite3.connect(state.as_uri()+'?mode=ro', uri=True)) as db:
                for key,value in db.execute("select key,value from settings where scope='global' and key in ('thread-project-assignments','projectless-thread-ids','local-projects','project-order')"):
                    obj=json.loads(value)
                    if key=='local-projects' and isinstance(obj,dict):
                        definitions={pid: {'id':pid, 'name':str(p.get('name') or pid), 'position':i, 'roots':p.get('rootPaths') or []}
                                     for i,(pid,p) in enumerate(obj.items()) if isinstance(p,dict)}
                    elif key=='project-order' and isinstance(obj,list):
                        ranks={pid:i for i,pid in enumerate(obj)}
                        for pid,p in definitions.items():p['position']=ranks.get(pid,len(ranks)+p['position'])
                    elif key=='thread-project-assignments' and isinstance(obj,dict):
                        assignments={uid:a['projectId'] for uid,a in obj.items()
                                     if isinstance(a,dict) and a.get('projectKind')=='local' and isinstance(a.get('projectId'),str)}
                    elif key=='projectless-thread-ids' and isinstance(obj,list):
                        projectless={x for x in obj if isinstance(x,str)}
        except (sqlite3.Error,ValueError,TypeError):
            pass
    return definitions, assignments, projectless
