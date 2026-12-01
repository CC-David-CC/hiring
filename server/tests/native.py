"""Check editable Hiring files under real Files roles on a private, rolled-back database."""
from base64 import b64encode
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import json
import secrets
import time
from uuid import uuid4

import psycopg


def interview_project(reference):
    doc = deepcopy(reference)
    data = doc['data']
    job, = data['jobs']
    first, = data['candidates']
    other = {**deepcopy(first), 'id':'candidate-b', 'name':'Kit Reed', 'stage':'interview',
             'history':[], 'tags':['North Ridge','Relief']}
    other.pop('attachments', None)
    data['candidates'].append(other)
    first['tags'] = ['North Ridge','Receiving']
    job['timeZone'] = 'Asia/Tokyo'
    interview, = data['interviews']
    interview.update(interviewers=['Desk manager','Warehouse worker'], timeZone='Europe/London')
    second = {**deepcopy(interview), 'id':'interview-b', 'candidateId':other['id'], 'status':'proposed',
              'slots':[{'date':'2026-12-09','start':'10:00','end':'10:30'},{'date':'2026-12-10','start':'11:00','end':'11:30'}]}
    second.update({k:second['slots'][0][k] for k in ('date','start','end')})
    data['interviews'].append(second)
    data['scorecards'] = [{'id':'score-a','candidateId':first['id'],'jobId':job['id'],'interviewId':interview['id'],
                           'author':'Desk manager','recommendation':'yes','ratings':{'skill':4,'pace':3},
                           'fields':[{'key':'skill','label':'Skill'},{'key':'pace','label':'Pace'}]}]
    data['offers'] = [{'id':'offer-a','jobId':job['id'],'candidateId':first['id'],'salary':5400000,'currency':'JPY',
                       'bonus':1000,'status':'draft','startDate':'2027-01-04'}]
    data['settings']['guides'] = [{'id':'guide-1','name':'Dock intake','types':['video','phone'],
                                    'stages':['screen','interview'],'questions':[{'id':'q1','text':'How do you count returns?'}]}]
    data['settings']['onboardingTemplates'] = [{'id':'clerk','name':'Receiving clerk','tasks':[{'title':'Read the receiving procedure'}],
                                                'jobIds':[job['id']],'departments':['Receiving','Shipping']}]
    raw = b'Fictional receiving qualification only.\n'
    file = {'id':'note','name':'Slip.txt','type':'text/plain','size':len(raw),'at':doc['exportedAt']}
    for person in (first, other):
        person['attachments'] = [deepcopy(file)]
        doc['files'][f"hiring-data/attachments/{person['id']}/note-Slip.txt"] = b64encode(raw).decode()
    return doc


def verify(database, projects, ddl=None, *, generated=False):
    if not database.startswith('webos_qa_hiring_'):
        raise ValueError('Expected a private Hiring database')
    checks = []
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
        if ddl:
            sql('SET LOCAL ROLE webos_live_migrator')
            sql(ddl)
            sql('RESET ROLE')
        epochs = sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()

        def account(enrolled):
            subject, session = 'user:'+str(uuid4()), str(uuid4())
            x, y = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (subject,'qahiring'+uuid4().hex[:12],'unused'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),session,subject,int(time.time())+600,x,y))
            if enrolled:
                sql("INSERT INTO webos_files.app_preview VALUES('hiring',%s)",(subject,))
            return (subject,session,x,y,*epochs)

        @contextmanager
        def actor(identity):
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                role = sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()
                assert role == (False,False)
                for key,value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),identity,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+key,value))
                if sql('SELECT webos_files.open_home()').fetchone() == ('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        def deny(label, code, fn):
            try:
                with db.transaction():
                    fn()
            except psycopg.Error as error:
                if error.sqlstate != code:
                    raise
            else:
                raise AssertionError(label)
            checks.append(label)

        filename = 'Receiving.hiring'
        def save(doc, prev=None, name=filename):
            raw=json.dumps(doc,ensure_ascii=False).encode()
            return sql('SELECT * FROM webos_files.accept_file(%s,%s,%s,%s,%s)',
                       ([name],prev[2] if prev else None,raw,sha256(raw).hexdigest(),
                        f'{prev[0]}.{prev[1]}' if prev else None)).fetchone()

        def reopen(rev,name=filename):
            return json.loads(sql('SELECT webos_hiring.open_native(%s,%s,%s)',([name],*rev[:2])).fetchone()[0])

        owner, outsider, ordinary = [account(enrolled) for enrolled in (True,True,False)]
        starter, reference = (projects['Hiring - '+k] for k in ('Start','Reference'))
        rich = interview_project(reference)
        with actor(owner):
            initial = save(starter)
            assert reopen(initial)==starter
            ref = save(reference,initial)
            assert reopen(ref)==reference
            checks.extend(['ZIP starter opens from accepted revision 1','ZIP reference opens from accepted revision 2'])
            approved = save(rich,ref)
            assert reopen(approved)==rich
            assert save(rich,approved)==approved
            checks.extend(['Interviews, feedback, pay, templates and exact candidate documents round-trip',
                           'Duplicate accepted write reuses the same edition'])
            if generated:
                deny('The Files role cannot load unchecked Hiring facts','42501',lambda:sql(
                    'SELECT webos_hiring.load_native(%s,%s,%s,%s)',(owner[0],approved[0],approved[1],'{}')))
            deny('Stale edit denied','WF409',lambda:save(starter,ref))
            draft = save(starter,name='Recovered.hiring')
            assert reopen(approved)==rich and reopen(draft,'Recovered.hiring')==starter
            checks.append('Newer project and recovered personal draft both reopen')
            deny('Runtime cannot query a raw candidate','42501',lambda:sql('TABLE webos_hiring.candidate'))
            deny('Runtime cannot export another edition','42501',lambda:sql('SELECT webos_hiring.export_native(1)'))
            def invalid(label, edit):
                bad=deepcopy(rich)
                edit(bad,bad['data'])
                deny(label,'22023',lambda:save(bad,approved))
            invalid('Other application',lambda d,x:d.update(app='records'))
            invalid('Unsupported version',lambda d,x:d.update(version=2))
            invalid('Duplicate opening',lambda d,x:x['jobs'].append(x['jobs'][0]))
            invalid('Candidate references absent opening',lambda d,x:x['candidates'][0].update(jobId='absent'))
            invalid('Same-name job on wrong interview',lambda d,x:x['interviews'][0].update(jobId='wrong'))
            invalid('Scorecard points to another candidate interview',lambda d,x:x['scorecards'][0].update(interviewId='interview-b'))
            invalid('Offer points to absent person',lambda d,x:x['offers'][0].update(candidateId='absent'))
            invalid('Orphan onboarding plan',lambda d,x:x['onboarding'].update(absent={'tasks':[]}))
            invalid('Duplicate onboarding task',lambda d,x:next(iter(x['onboarding'].values()))['tasks'].append(next(iter(x['onboarding'].values()))['tasks'][0]))
            invalid('Out of range score',lambda d,x:x['scorecards'][0]['ratings'].update(skill=6))
            invalid('Duplicate job closure',lambda d,x:x['jobs'][0]['decisions'][1].update(action='close'))
            invalid('Fractional yen offer',lambda d,x:x['offers'][0].update(salary=500.25))
            invalid('Fractional US cent offer',lambda d,x:x['offers'][0].update(currency='USD',salary=500.005))
            invalid('Text amount in a numerical salary field',lambda d,x:x['offers'][0].update(currency='GBP',salary='90071992547409.91'))
            invalid('Repeated proposed time',lambda d,x:x['interviews'][1]['slots'].__setitem__(1,x['interviews'][1]['slots'][0]))
            invalid('Interview ends before it starts',lambda d,x:x['interviews'][0].update(end='08:00'))
            invalid('Invalid interview zone',lambda d,x:x['interviews'][0].update(timeZone='Fictional/Island'))
            invalid('Impossible start date',lambda d,x:x['offers'][0].update(startDate='2027-02-29'))
            invalid('Missing candidate document',lambda d,x:d['files'].pop(next(iter(d['files']))))
            invalid('Extra unattached bytes',lambda d,x:d['files'].update(extra='YQ=='))
            invalid('Wrong document size',lambda d,x:x['candidates'][0]['attachments'][0].update(size=2))
            assert reopen(approved)==rich
            checks.append('Rejected imports leave the current project intact')
        with actor(owner):
            bulk = deepcopy(starter)
            bulk['data']['jobs'] = deepcopy(reference['data']['jobs'])
            person = rich['data']['candidates'][1]
            bulk['data']['candidates'] = [{**person,'id':f'person-{i}','name':f'Stockroom candidate {i}','attachments':[]} for i in range(1502)]
            sql("SET LOCAL statement_timeout='10s'")
            before=time.monotonic()
            stock=save(bulk,name='Recruitment drive.hiring')
            saved=time.monotonic()
            assert reopen(stock,'Recruitment drive.hiring')==bulk
            scale={'candidates':1502,'saveSeconds':round(saved-before,3),'openSeconds':round(time.monotonic()-saved,3)}
            checks.append('1,502 candidate project restores exactly within the normal ten-second SQL timeout')
        with actor(outsider):
            local=save(reference)
            assert reopen(local)==reference and local[0]!=approved[0]
            deny('Matching project and filename across accounts gives no access','WF409',lambda:reopen(approved))
        with actor(ordinary):
            deny('Ordinary account cannot create the preview file','42501',lambda:save(reference))
        sql("DELETE FROM webos_files.app_preview WHERE app='hiring' AND subject=%s",(owner[0],))
        with actor(owner):
            deny('Withdrawal denies open','42501',lambda:reopen(approved))
            deny('Withdrawal denies identical retry','42501',lambda:save(rich,approved))

        def edition(rev):
            return sql('SELECT row_id FROM webos_hiring.snapshot WHERE (subject,item,ordinal)=(%s,%s,%s)',
                       (owner[0],*rev[:2])).fetchone()[0]
        assert sql("SELECT webos_hiring.pay('90071992547409.91','GBP',true), webos_hiring.pay('1024.05','GBP',true)").fetchone()==(False,True)
        checks.append('Exact major-unit JSON numbers must survive the browser conversion to minor units')
        ref_id=edition(ref)
        facts=sql("""SELECT j.body->>'title',j.body->>'status',c.body->>'name',c.body->>'stage',
                    (SELECT count(*) FROM webos_hiring.interview i WHERE (i.parent,i.candidate_id)=(c.parent,c.native_id)),
                    (SELECT count(*) FROM webos_hiring.onboarding p JOIN webos_hiring.onboarding_task t ON t.parent=p.row_id
                      WHERE (p.parent,p.member)=(c.parent,c.native_id) AND t.body->'done'='false')
                    FROM webos_hiring.job j JOIN webos_hiring.candidate c ON (c.parent,c.job_id)=(j.parent,j.native_id)
                    WHERE j.parent=%s""",(ref_id,)).fetchall()
        assert facts==[('Receiving clerk','open','Rowan Elm','hired',1,9)]
        checks.append('Independent SQL matches Rowan, reopened role, interview and nine outstanding tasks')
        rich_id=edition(approved)
        counts=sql("""SELECT count(*),count(DISTINCT a.digest) FROM webos_hiring.attachment a
                      JOIN webos_hiring.candidate c ON a.parent=c.row_id WHERE c.parent=%s""",(rich_id,)).fetchone()
        assert counts==(2,1)
        if generated:
            revision=sql("""SELECT r.codec,r.opaque_digest,r.digest=encode(sha256(c.bytes),'hex'),
                     NOT EXISTS(SELECT FROM webos_files.content b WHERE b.digest=r.digest),convert_from(c.bytes,'UTF8')
                FROM webos_files.revision r CROSS JOIN LATERAL (
                    SELECT webos_files.revision_bytes(r.subject,r.id,r.ordinal) AS bytes) c
                WHERE (r.subject,r.id,r.ordinal)=(%s,%s,%s)""",(owner[0],*approved[:2])).fetchone()
            assert revision[:4]==('hiring/1-json-1',None,True,True) and json.loads(revision[4])==rich
            checks.append('The generated project matches its receipt and has no serialized Files content row')
        panel=sql("""SELECT i.native_id,count(DISTINCT p.row_id),count(DISTINCT s.row_id)
                     FROM webos_hiring.interview i LEFT JOIN webos_hiring.interviewer p ON p.parent=i.row_id
                     LEFT JOIN webos_hiring.interview_slot s ON s.parent=i.row_id WHERE i.parent=%s
                     GROUP BY i.native_id ORDER BY i.native_id""",(rich_id,)).fetchall()
        assert sorted((p,s) for _,p,s in panel)==[(2,0),(2,2)]
        checks.extend(['Two personal attachment references use one identical payload','Independent slots and panel members have the expected cardinalities'])
        db.rollback()
    return {'checks':checks,'total':len(checks),'scale':scale,'zipOutcome':facts,'attachmentReferencesAndPayloads':counts,
            'interviewParticipantsAndSlots':panel}
