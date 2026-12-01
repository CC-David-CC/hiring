"""Compile the fixed Hiring schema to portable, reviewable PostgreSQL SQL."""
from pathlib import Path

from model import roots

schema = 'webos_hiring.'
here = Path(__file__).resolve().parent
out = []
emit = out.append
related = {'interview','scorecard','offer'}


def array(keys):
    return "ARRAY[" + ','.join(repr(k) for k in keys) + "]::text[]"


def shape(expr, children):
    lists = array(r.field for r in children if r.form == 'list')
    objects = array(r.field for r in children if r.form != 'list')
    return f'{schema}shape({expr},{lists},{objects})'


def create_table(r, owner):
    cols = [
        'row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY',
        f'parent bigint NOT NULL REFERENCES {schema}{owner}(row_id)',
    ]
    if r.form == 'list':
        cols += ['pos integer NOT NULL CHECK(pos>0)', 'UNIQUE(parent,pos)']
    elif r.form == 'map':
        cols += ["member text NOT NULL CHECK(member<>'')", 'UNIQUE(parent,member)']
    else:
        cols += ['UNIQUE(parent)']
    if r.scalar:
        cols += [f"body jsonb NOT NULL CHECK(jsonb_typeof(body)='{r.scalar}')"]
    else:
        cols += [f'body jsonb NOT NULL CHECK(body={shape("body",r.children)})']
    if r.key:
        cols += [f"native_id text GENERATED ALWAYS AS (body->>'{r.key}') STORED NOT NULL",
                 f"CHECK((jsonb_typeof(body->'{r.key}')='string' AND native_id ~ '^[A-Za-z0-9_-]{{1,64}}$') IS TRUE)",
                 'UNIQUE(parent,native_id)']
    if r.table == 'candidate':
        cols += ["job_id text GENERATED ALWAYS AS (body->>'jobId') STORED NOT NULL",
                 f'FOREIGN KEY(parent,job_id) REFERENCES {schema}job(parent,native_id)']
    if r.table in related:
        cols += ["candidate_id text GENERATED ALWAYS AS (body->>'candidateId') STORED NOT NULL",
                 f'FOREIGN KEY(parent,candidate_id) REFERENCES {schema}candidate(parent,native_id)',
                 "has_job boolean NOT NULL CHECK(NOT body?'jobId')"]
    if r.table == 'interview':
        cols += ['UNIQUE(parent,native_id,candidate_id)']
    if r.table == 'scorecard':
        cols += ["interview_id text GENERATED ALWAYS AS (body->>'interviewId') STORED",
                 f'FOREIGN KEY(parent,interview_id,candidate_id) REFERENCES {schema}interview(parent,native_id,candidate_id)']
    if r.table == 'onboarding':
        cols += [f'FOREIGN KEY(parent,member) REFERENCES {schema}candidate(parent,native_id)']
    if r.table == 'attachment':
        cols += ['digest text NOT NULL REFERENCES webos_files.content', 'CHECK(pos<=12)',
                 "CHECK((jsonb_typeof(body->'name')='string' AND length(body->>'name') BETWEEN 1 AND 80 AND (body->>'name') !~ '[/[:cntrl:]]' AND strpos(body->>'name',chr(92))=0) IS TRUE)",
                 "CHECK(NOT body?'size')"]
    cols += [f'CHECK(({check}) IS TRUE)' for check in r.checks]
    emit(f'CREATE TABLE {schema}{r.table} (\n    '+',\n    '.join(cols)+'\n);')
    for child in r.children:
        create_table(child, r.table)


def members(r):
    if r.form == 'list':
        return 'SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)'
    if r.form == 'map':
        return 'SELECT value,key FROM jsonb_each(source)'
    return 'SELECT source AS v'


def create_io(r):
    for child in r.children:
        create_io(child)
    # Each child is aggregated independently, preserving its own keys and order.
    wire = 'r.body'
    for child in r.children:
        expr = f'{schema}read_{child.table}(r.row_id)'
        wire += f"\n        || coalesce((SELECT jsonb_build_object('{child.field}',v) FROM (SELECT {expr} AS v) a WHERE v IS NOT NULL),'{{}}')"
    if r.table in related:
        wire += f" || CASE WHEN r.has_job THEN jsonb_build_object('jobId',(SELECT c.job_id FROM {schema}candidate c WHERE (c.parent,c.native_id)=(r.parent,r.candidate_id))) ELSE '{{}}' END"
    if r.table == 'attachment':
        wire += " || jsonb_build_object('size',(SELECT octet_length(c.bytes) FROM webos_files.content c WHERE c.digest=r.digest))"
    select = {'list': f'jsonb_agg({wire} ORDER BY r.pos)', 'map':f'jsonb_object_agg(r.member,{wire})', 'one':wire}[r.form]
    emit(f'''CREATE FUNCTION {schema}read_{r.table}(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT {select} FROM {schema}{r.table} r WHERE r.parent=owner
$$;''')
    names = ['parent','body']
    expr = 'v'
    if r.table in related:
        expr = "v-'jobId'"
    if r.table == 'attachment':
        expr = "v-'size'"
    values = ['owner', expr if r.scalar else shape(expr,r.children)]
    if r.form in ('list','map'):
        names.append('pos' if r.form == 'list' else 'member')
        values.append('n' if r.form == 'list' else 'key')
    if r.table in related:
        names.append('has_job')
        values.append("v?'jobId'")
    pre = ''
    if r.table == 'attachment':
        pre = f"""
        SELECT 'hiring-data/attachments/'||c.native_id||'/'||(v->>'id')||'-'||(v->>'name') INTO STRICT path
            FROM {schema}candidate c WHERE c.row_id=owner;
        payload:=decode(files->>path,'base64');
        IF payload IS NULL OR jsonb_typeof(files->path)<>'string' OR
           octet_length(payload) NOT BETWEEN 1 AND 10485760 OR
           v->'size' IS DISTINCT FROM to_jsonb(octet_length(payload)) THEN
            RAISE EXCEPTION 'Invalid candidate document' USING ERRCODE='22023';
        END IF;
        INSERT INTO webos_files.content(bytes) VALUES(payload) ON CONFLICT(digest) DO NOTHING;
"""
        names.append('digest')
        values.append("encode(sha256(payload),'hex')")
    src = members(r)
    if r.children or pre:
        iteration = ', n' if r.form=='list' else ', key' if r.form=='map' else ''
        write = f'FOR v{iteration} IN {src} LOOP{pre}\n        INSERT INTO {schema}{r.table}({",".join(names)}) VALUES({",".join(values)})'
        write += ' RETURNING row_id INTO stored;' if r.children else ';'
        for child in r.children:
            write += f"\n        PERFORM {schema}take_{child.table}(stored,v->'{child.field}',files);"
        write += '\n    END LOOP;'
        decl='#variable_conflict use_column\nDECLARE v jsonb; stored bigint; n integer; key text;'
        if pre:
            decl+=' path text; payload bytea;'
    else:
        aliases = 'v,n' if r.form=='list' else 'v,key' if r.form=='map' else 'v'
        write = f'INSERT INTO {schema}{r.table}({",".join(names)})\n        SELECT {",".join(values)} FROM ({src}) incoming({aliases});'
        decl=''
    emit(f'''CREATE FUNCTION {schema}take_{r.table}(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
{decl}
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    {write}
END;
$$;''')


def main():
    emit((here/'header.sql').read_text().rstrip())
    for r in roots:
        create_table(r,'snapshot')
    for r in roots:
        create_io(r)
    read = 's.data_shape'
    calls=[]
    for r in roots:
        read+=f"\n        || coalesce((SELECT jsonb_build_object('{r.field}',v) FROM (SELECT {schema}read_{r.table}(wanted) AS v) a WHERE v IS NOT NULL),'{{}}')"
        calls.append(f"    PERFORM {schema}take_{r.table}(s,data->'{r.field}',files);")
    tail=(here/'document.sql').read_text().replace('/* READ DATA */',read).replace('/* IMPORT DATA */','\n'.join(calls)).replace('/* DATA SHAPE */',shape('data',roots))
    emit(tail.rstrip())
    return '\n\n'.join(out)+'\n'


if __name__ == '__main__':
    (here.parent/'migrations/001_hiring.sql').write_text(main())
