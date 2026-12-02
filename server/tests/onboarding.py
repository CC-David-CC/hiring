"""Run scoped onboarding acceptance as separate Files principals on a disposable PostgreSQL clone."""
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, document, *, generated=False, catalog=False, registered=False):
    prefix='webos_qa_hiring_generated' if generated else 'webos_qa_hiring_team_'
    if not database.startswith(prefix) and not (registered and database=='webos_qa_lantern_financing_verified01'):
        raise ValueError('A disposable Hiring team database is required')
    checks = []
    path = ['Receiving.hiring']
    title = 'Receiving project'
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
        epochs = sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()
        if registered:
            sql("INSERT INTO webos_files.released_app VALUES('hiring')")
            sql('INSERT INTO webos_teams.registered_access VALUES(true)')

        def account(*, command_only=False):
            who, sid = 'user:'+str(uuid4()), str(uuid4())
            x,y = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (who, 'qahiring'+uuid4().hex[:12], 'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),sid,who,int(time.time())+600,x,y))
            if not registered:
                sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(who,))
                sql("INSERT INTO webos_files.app_preview VALUES('hiring',%s)",(who,))
            if command_only:
                sql('INSERT INTO webos_files.command_only_account VALUES(%s)',(who,))
            return who,sid,x,y,*epochs

        @contextmanager
        def session(creds):
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for k,v in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),creds,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+k,v))
                if sql('SELECT webos_files.open_home()').fetchone()==('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        def one(stmt,*args):
            return sql(stmt,args).fetchone()[0]

        def deny(label,code,perform):
            try:
                with db.transaction():
                    perform()
            except psycopg.Error as err:
                if err.sqlstate!=code:
                    raise
            else:
                raise AssertionError(label)
            checks.append(label)

        def check(label,condition):
            assert condition, label
            checks.append(label)

        def token(rev):
            return f'{rev[0]}.{rev[1]}'

        def save(doc,rev=None):
            raw=json.dumps(doc,ensure_ascii=False).encode()
            if catalog:
                return catalog_record(sql('SELECT * FROM webos_hiring.save_project(%s,%s,%s,%s)',
                    (rev[0] if rev else uuid4(),title,token(rev) if rev else None,raw)).fetchone())
            return sql('SELECT * FROM webos_files.accept_file(%s,%s,%s,%s,%s)',
                (path,rev[2] if rev else None,raw,sha256(raw).hexdigest(),token(rev) if rev else None)).fetchone()

        def catalog_record(row):
            return row[0],int(row[2].split('.')[1]),row[3]

        def options(rev):
            if catalog:
                return one('SELECT webos_hiring.project_assignment_options(%s,NULL,%s,%s)',team,rev[0],token(rev))
            return one('SELECT webos_hiring.assignment_options(%s,%s,%s)',team,path,token(rev))

        def assign(rev,worker,task=0,previous=None):
            if catalog:
                return one('SELECT webos_hiring.assign_project_task(%s,NULL,%s,%s,%s,%s,%s,%s)',
                           team,rev[0],token(rev),candidate,tasks[task]['id'],worker[0],previous)
            return one('SELECT webos_hiring.assign_task(%s,%s,%s,%s,%s,%s,%s)',
                       team,path,token(rev),candidate,tasks[task]['id'],worker[0],previous)

        def complete(assignment,base,business=None):
            return one('SELECT webos_hiring.complete_task(%s,%s,%s)',business or team,assignment,token(base))

        def my_tasks():
            return sql('SELECT * FROM webos_hiring.my_tasks()').fetchall()

        def workers(who,active=True):
            one('SELECT webos_teams.set_worker(%s,%s,%s)',team,who[0],active)

        def reopen(rev):
            if catalog:
                return json.loads(sql('SELECT * FROM webos_hiring.open_project(%s,%s)',
                                      (rev[0],token(rev))).fetchone()[5])
            return json.loads(one('SELECT webos_hiring.open_native(%s,%s,%s)',path,*rev[:2]))

        manager,worker,second,outside=[account() for _ in range(4)]
        limited=account(command_only=True) if registered else None
        team,elsewhere=uuid4(),uuid4()
        candidate=document['data']['candidates'][0]['id']
        tasks=document['data']['onboarding'][candidate]['tasks']
        with session(manager):
            one('SELECT webos_teams.create_business(%s,%s)',team,'North Ridge')
            base=save(document)
            if catalog:
                listed=sql('SELECT * FROM webos_hiring.list_projects(NULL)').fetchall()
                check('Catalog lists one private generated project and keeps it out of the named tree',
                      [catalog_record(row) for row in listed]==[base] and listed[0][1]==title)
                deny('The catalog rejects a different app document','22023',
                     lambda:save({**document,'app':'crm'},base))
                deny('Assignment options reject two project selectors','22023',
                     lambda:one('SELECT webos_hiring.project_assignment_options(%s,%s,%s,%s)',team,path,base[0],token(base)))
            deny('An outsider cannot be assigned a task','42501',lambda:assign(base,outside))
            workers(worker); workers(second)
            if registered:
                workers(limited)
                deny('A command-only Team member without Hiring eligibility cannot receive an assignment',
                     '42501',lambda:assign(base,limited))
            check('Manager can choose from nine tasks and two eligible team workers',
                  len(options(base)['tasks'])==9 and len(options(base)['workers'])==2)
            a=assign(base,worker)
            check('Repeated assignment returns its original ID',assign(base,worker)==a)
            b=assign(base,worker,1)
        with session(outside):
            one('SELECT webos_teams.create_business(%s,%s)',elsewhere,'Other receiving business')
            collision=save(document)
            check('Same native names and IDs in a different business give no assigned work',my_tasks()==[] and collision[0]!=base[0])
            deny('Other business cannot complete an assignment','42501',lambda:complete(a,base))
            deny('Other business cannot manage the project','42501',lambda:options(collision))
        with session(worker):
            rows=my_tasks()
            check('Worker projection contains only two assigned labels, names, roles and revision tokens',
                  rows==[(team,ident,'Rowan Elm','Receiving clerk',t['title'],t['category'],False,token(base)) for ident,t in zip((a,b),tasks)])
            deny('Worker cannot read normalized candidate facts','42501',lambda:sql('TABLE webos_hiring.eligible_task'))
            deny('Worker cannot read private offers','42501',lambda:sql('TABLE webos_hiring.offer'))
            deny('Worker cannot reconstruct a private project using a known item ID','WF404',lambda:reopen(base))
            if catalog:
                check('Task grant does not list the manager’s Hiring project',
                      sql('SELECT * FROM webos_hiring.list_projects(NULL)').fetchall()==[])
                deny('A worker cannot save the manager’s catalog project','WF404',lambda:save(document,base))
            deny('Worker cannot complete in a different business','42501',lambda:complete(a,base,elsewhere))
        with session(manager):
            changed=deepcopy(document)
            changed['data']['candidates'][0]['notes']='Private manager note'
            newer=save(changed,base)
            deny('Assignment cannot use the manager’s stale edition','WF409',lambda:assign(base,second,2))
            if catalog:
                deny('The catalog rejects a stale manager save','WF409',lambda:save(document,base))
        with session(worker):
            deny('A newer manager edit prevents stale completion','WF409',lambda:complete(a,base))
            accepted=complete(a,newer)
            check('A repeated completion returns the same accepted revision',complete(a,newer)==accepted)
        with session(manager):
            current=(catalog_record(sql('SELECT * FROM webos_hiring.open_project(%s,NULL)',(base[0],)).fetchone())
                     if catalog else sql('SELECT * FROM webos_files.file_info(%s)',(path,)).fetchone())
            expected=deepcopy(changed)
            expected['data']['onboarding'][candidate]['tasks'][0]['done']=True
            check('Only the assigned Boolean changed across the whole private project',
                  accepted==token(current) and reopen(current)==expected and reopen(current)['files']==document['files'])
            later=deepcopy(expected)
            later['data']['jobs'][0]['location']='South Ridge'
            latest=save(later,current)
        with session(worker):
            check('Duplicate after an unrelated manager edit still returns the original receipt',complete(a,newer)==accepted)
            deny('Changing the base revision cannot reuse an accepted receipt','WF409',lambda:complete(a,latest))
        with session(manager):
            c=assign(latest,second,1,b)
            check('Reassignment produces a fresh ID',c!=b)
            deny('Old manager request cannot silently reassign the new worker','WF409',lambda:assign(latest,worker,1,b))
        with session(worker):
            deny('Reassignment cancels the previous recipient’s pending action','42501',lambda:complete(b,latest))
        with session(manager):
            workers(second,False); workers(second)
        with session(second):
            check('Rejoining alone does not restore old task access',my_tasks()==[])
            deny('Removed member cannot replay a previous assignment','42501',lambda:complete(c,latest))
        with session(manager):
            d=assign(latest,second,1)
            removed=deepcopy(later)
            removed['data']['onboarding'][candidate]['tasks'].pop(1)
            temporary=save(removed,latest)
            restored=save(later,temporary)
        with session(second):
            check('Deleting and recreating the same task ID does not revive an assignment',my_tasks()==[])
            deny('Recreated task requires a new assignment','42501',lambda:complete(d,restored))
        with session(manager):
            reopened=deepcopy(later)
            reopened['data']['onboarding'][candidate]['tasks'][0]['done']=False
            last=save(reopened,restored)
        with session(worker):
            deny('Reopened task cannot use the previous completion','42501',lambda:complete(a,newer))
        with session(manager):
            e=assign(last,worker)
            one('SELECT webos_hiring.remove_assignment(%s,%s)',team,e)
        with session(worker):
            check('Withdrawing one assignment removes worker access',my_tasks()==[])
        with session(outside):
            check('The colliding file retained every original field',reopen(collision)==document)
        r=sql('SELECT ordinal,actor FROM webos_files.revision WHERE (subject,id)=(%s,%s) ORDER BY ordinal',
              (manager[0],base[0])).fetchall()
        check('Exactly one owner-file revision records the worker as actor',
              [row for row in r if row[1]!=manager[0]]==[(3,worker[0])])
        check('The accepted receipt survives revocation and deletion of its active assignment',
              one('SELECT count(*) FROM webos_hiring.completion WHERE assignment=%s',a)==1)
        if generated:
            revision=sql("""SELECT r.codec,r.opaque_digest,r.digest=encode(sha256(c.bytes),'hex'),
                     NOT EXISTS(SELECT FROM webos_files.content b WHERE b.digest=r.digest),convert_from(c.bytes,'UTF8')
                FROM webos_files.revision r CROSS JOIN LATERAL (
                    SELECT webos_files.revision_bytes(r.subject,r.id,r.ordinal) AS bytes) c
                WHERE (r.subject,r.id,r.ordinal)=(%s,%s,%s)""",(manager[0],base[0],3)).fetchone()
            check('The assigned worker accepted one generated edition with the exact manager facts and no serialized copy',
                  revision[:4]==('hiring/1-json-1',None,True,True) and json.loads(revision[4])==expected)
        if catalog:
            check('The app project has no Files location',
                  not one('SELECT EXISTS(SELECT FROM webos_files.location WHERE (subject,id)=(%s,%s))',manager[0],base[0]))
        db.rollback()
    return checks
