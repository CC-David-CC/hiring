"""Hiring projects and task-scoped onboarding through the authenticated Files gateway."""
import base64
import re
from uuid import UUID

from webos_storage.policy import Denied, exact, parts


def read_native_project(db, names, item, ordinal):
    project, = db.execute('SELECT webos_hiring.open_native(%s,%s,%s)', (names,item,ordinal)).fetchone()
    return project


FIELDS = {
    'onboarding-list': (),
    'onboarding-options': ('business','path','revision'),
    'onboarding-assign': ('business','path','revision','candidate','task','worker','previous'),
    'onboarding-remove': ('business','assignment'),
    'onboarding-complete': ('business','assignment','revision'),
}

MAX_PROJECT_BYTES = 128 * 1024 * 1024
PROJECT_FIELDS = {
    'project-list': ('after',),
    'project-open': ('project','expectedRevision'),
    'project-save': ('project','title','expectedRevision','data'),
}

STAFF_COMMANDS = {
    'staff-catalog': ('staff_catalog', ()),
    'staff-options': ('staff_options', ('source', 'project', 'revision')),
    'staff-list': ('staff_list', ()),
    'staff-open': ('staff_detail', ('placement',)),
    'staff-create': ('staff_open_placement', (
        'target', 'business', 'site', 'worker', 'hiringProject', 'hiringRevision', 'candidate',
        'contractsProject', 'contractsRevision', 'contract', 'document', 'assetProject', 'assetRevision',
        'assetSite', 'shiftsProject', 'shiftsRevision', 'rosterSite', 'employee',
    )),
    'staff-sign': ('staff_sign', ('placement', 'revision', 'sha256', 'decision')),
    'staff-pdf': ('staff_pdf', ('placement', 'sha256')),
    'staff-issue': ('staff_issue', ('placement', 'target', 'revision', 'access', 'equipment')),
    'staff-return': ('staff_return', ('placement', 'target', 'revision', 'purpose', 'condition', 'note')),
    'staff-depart': ('staff_depart', ('placement', 'target', 'revision', 'note')),
    'staff-release': ('staff_release', ('placement', 'target', 'note')),
}
STAFF_READS = {'staff-catalog', 'staff-options', 'staff-list', 'staff-open', 'staff-pdf'}


def identifier(value):
    if isinstance(value,str):
        try:
            if str(UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise Denied('Expected an immutable identifier')


def staff_request(store, principal, request):
    op = request['operation']
    function, fields = STAFF_COMMANDS[op]
    exact(request, ('resource', 'operation', *fields))
    values = []
    for key in fields:
        val = request[key]
        if key in {'target', 'business', 'site', 'placement', 'project'} or key.endswith('Project'):
            values.append(identifier(val))
            continue
        if not isinstance(val, str) or len(val) > 500 or '\x00' in val or (not val and key != 'rosterSite'):
            raise Denied('Choose a saved staff record and enter its details')
        if key.lower().endswith('revision'):
            match = re.fullmatch(r'([0-9a-f-]{36})\.[1-9][0-9]{0,18}', val)
            if not match:
                raise Denied('Expected the accepted project revision')
            identifier(match[1])
        elif key == 'worker':
            if not val.startswith('user:'):
                raise Denied('Choose an enrolled worker')
            identifier(val[5:])
        elif key == 'sha256' and not re.fullmatch(r'[0-9a-f]{64}', val):
            raise Denied('Expected the accepted PDF digest')
        values.append(val)
    placeholders = ','.join('%s' for _ in fields)
    connection = store.tree if op in STAFF_READS else store.mutation
    with connection(principal) as db:
        result, = db.execute(f'SELECT webos_hiring.{function}({placeholders})', values).fetchone()
    if op == 'staff-pdf':
        return {'data': base64.b64encode(result).decode('ascii')}
    return result


def project_receipt(row):
    item,title,revision,digest,size = row[:5]
    return {'id':str(item),'title':title,'acceptedRevision':revision,'sha256':digest,'bytes':size}


def project_request(store, principal, request):
    op = request['operation']
    exact(request, ('resource','operation',*PROJECT_FIELDS[op]))
    if op == 'project-list':
        after = request['after']
        with store.tree(principal) as db:
            rows = db.execute('SELECT * FROM webos_hiring.list_projects(%s)',
                              (None if after is None else identifier(after),)).fetchall()
        return {'projects':[project_receipt(row) for row in rows[:64]],'next':str(rows[63][0]) if len(rows)>64 else None}

    project, expected = identifier(request['project']), request['expectedRevision']
    if expected is not None and (not isinstance(expected,str) or
                                 not re.fullmatch(re.escape(project)+r'\.[1-9][0-9]{0,18}',expected)):
        raise Denied('Expected the accepted project revision')
    if op == 'project-open':
        with store.tree(principal) as db:
            row = db.execute('SELECT * FROM webos_hiring.open_project(%s,%s)',(project,expected)).fetchone()
        return {**project_receipt(row),'data':base64.b64encode(row[5]).decode('ascii')}

    title, encoded = request['title'], request['data']
    if not isinstance(title,str) or title != title.strip() or not 1 <= len(title) <= 120:
        raise Denied('Expected a Hiring project name')
    if not isinstance(encoded,str) or not 0 < len(encoded) <= 4*((MAX_PROJECT_BYTES+2)//3):
        raise Denied('Expected a bounded Hiring project')
    try:
        data = base64.b64decode(encoded,validate=True)
    except ValueError:
        raise Denied('Invalid Hiring project encoding') from None
    with store.mutation(principal) as db:
        row = db.execute('SELECT * FROM webos_hiring.save_project(%s,%s,%s,%s)',(project,title,expected,data)).fetchone()
    return project_receipt(row)


def dispatch(store, principal, request):
    op = request.get('operation')
    if request.get('resource') != 'hiring' or not isinstance(op,str):
        raise Denied('Unknown Hiring command')
    if op in PROJECT_FIELDS:
        return project_request(store, principal, request)
    if op in STAFF_COMMANDS:
        return staff_request(store, principal, request)
    if op not in FIELDS:
        raise Denied('Unknown Hiring command')
    catalog = 'path' in FIELDS[op] and 'project' in request
    fields = ('project' if catalog and field == 'path' else field for field in FIELDS[op])
    exact(request, ('resource','operation',*fields))
    team = identifier(request['business']) if 'business' in request else None
    assignment = identifier(request['assignment']) if 'assignment' in request else None
    path = list(parts(request['path'])) if 'path' in request else None
    project = identifier(request['project']) if catalog else None
    rev = request.get('revision')
    if 'revision' in request and (not isinstance(rev,str) or not re.fullmatch(r'[0-9a-f-]{36}\.[1-9][0-9]{0,18}',rev)):
        raise Denied('Expected an accepted file revision')
    with store.tree(principal) as db:
        if op == 'onboarding-list':
            tasks = db.execute('SELECT * FROM webos_hiring.my_tasks()').fetchall()
            businesses = db.execute('SELECT * FROM webos_teams.my_businesses()').fetchall()
            return {'businesses':[{'id':str(k),'name':n,'role':r} for k,n,r in businesses],
                    'tasks':[dict(business=str(b),assignment=str(a),person=p,role=r,title=t,category=c,done=d,revision=v)
                             for b,a,p,r,t,c,d,v in tasks]}
        if op == 'onboarding-options':
            return db.execute('SELECT webos_hiring.project_assignment_options(%s,%s,%s,%s)',
                              (team,path,project,rev)).fetchone()[0]
        if op == 'onboarding-remove':
            db.execute('SELECT webos_hiring.remove_assignment(%s,%s)',(team,assignment))
            return {'removed':True}
        if op == 'onboarding-complete':
            accepted, = db.execute('SELECT webos_hiring.complete_task(%s,%s,%s)',(team,assignment,rev)).fetchone()
            return {'acceptedRevision':accepted}
        worker, previous = request['worker'], request['previous']
        if not isinstance(worker,str) or not worker.startswith('user:'):
            raise Denied('Choose a business member')
        identifier(worker[5:])
        if previous is not None:
            identifier(previous)
        if any(not isinstance(request[k],str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,64}',request[k]) for k in ('candidate','task')):
            raise Denied('Choose a candidate and task')
        selected, = db.execute('SELECT webos_hiring.assign_project_task(%s,%s,%s,%s,%s,%s,%s,%s)',
            (team,path,project,rev,request['candidate'],request['task'],worker,previous)).fetchone()
        return {'assignment':str(selected)}
