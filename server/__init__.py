"""Native Hiring files and task-scoped onboarding through the authenticated Files gateway."""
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


def identifier(value):
    if isinstance(value,str):
        try:
            if str(UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise Denied('Expected an immutable identifier')


def dispatch(store, principal, request):
    op = request.get('operation')
    if request.get('resource') != 'hiring' or not isinstance(op,str) or op not in FIELDS:
        raise Denied('Unknown Hiring command')
    exact(request, ['resource','operation',*FIELDS[op]])
    team = identifier(request['business']) if 'business' in request else None
    assignment = identifier(request['assignment']) if 'assignment' in request else None
    path = list(parts(request['path'])) if 'path' in request else None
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
            return db.execute('SELECT webos_hiring.assignment_options(%s,%s,%s)',(team,path,rev)).fetchone()[0]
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
        selected, = db.execute('SELECT webos_hiring.assign_task(%s,%s,%s,%s,%s,%s,%s)',
            (team,path,rev,request['candidate'],request['task'],worker,previous)).fetchone()
        return {'assignment':str(selected)}
