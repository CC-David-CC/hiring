CREATE FUNCTION webos_hiring.export_native(wanted bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT s.header || jsonb_build_object('data', /* READ DATA */)
        || CASE WHEN s.has_files THEN jsonb_build_object('files',coalesce((
             SELECT jsonb_object_agg('hiring-data/attachments/'||c.native_id||'/'||a.native_id||'-'||(a.body->>'name'),
                                      replace(encode(b.bytes,'base64'),chr(10),''))
             FROM webos_hiring.candidate c JOIN webos_hiring.attachment a ON a.parent=c.row_id
             JOIN webos_files.content b ON b.digest=a.digest WHERE c.parent=wanted
        ),'{}')) ELSE '{}' END
    FROM webos_hiring.snapshot s WHERE s.row_id=wanted
$$;

CREATE FUNCTION webos_hiring.import_native(who text,file_id uuid,edition bigint) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s bigint; doc jsonb; data jsonb; files jsonb;
BEGIN
    SELECT row_id INTO s FROM webos_hiring.snapshot WHERE (subject,item,ordinal)=(who,file_id,edition);
    IF FOUND THEN RETURN s; END IF;
    SELECT convert_from(c.bytes,'UTF8')::jsonb INTO STRICT doc
      FROM webos_files.revision r JOIN webos_files.content c USING(digest)
      WHERE (r.subject,r.id,r.ordinal)=(who,file_id,edition);
    data:=doc->'data';
    files:=coalesce(doc->'files','{}');
    IF (doc->'app',doc->'version',jsonb_typeof(data),jsonb_typeof(files))
       IS DISTINCT FROM ('"hiring"'::jsonb,'1'::jsonb,'object'::text,'object'::text)
       OR (doc-ARRAY['app','version','projectId','exportedAt','files','data'])<>'{}'::jsonb
       OR (doc?'projectId' AND (jsonb_typeof(doc->'projectId')<>'string' OR btrim(doc->>'projectId')=''))
       OR (doc?'exportedAt' AND (jsonb_typeof(doc->'exportedAt')<>'string' OR NOT pg_input_is_valid(doc->>'exportedAt','timestamptz')))
       OR data-ARRAY['jobs','candidates','interviews','scorecards','offers','onboarding','settings']<>'{}'::jsonb
       OR EXISTS (SELECT FROM unnest(ARRAY['jobs','candidates','interviews','scorecards','offers']) k
                   WHERE jsonb_typeof(data->k) IS DISTINCT FROM 'array')
       OR (data?'onboarding' AND jsonb_typeof(data->'onboarding')<>'object')
       OR (data?'settings' AND jsonb_typeof(data->'settings')<>'object') THEN
        RAISE EXCEPTION 'Expected a Hiring project' USING ERRCODE='22023';
    END IF;
    INSERT INTO webos_hiring.snapshot(subject,item,ordinal,header,data_shape,has_files)
       VALUES(who,file_id,edition,doc-'data'-'files',/* DATA SHAPE */,doc?'files') RETURNING row_id INTO s;
/* IMPORT DATA */
    IF EXISTS(
        SELECT FROM webos_hiring.interview i
        CROSS JOIN LATERAL (SELECT count(*) AS n, count(DISTINCT (v.body->>'date',(v.body->>'start')::time,(v.body->>'end')::time)) AS unique_times,
             (array_agg(v.body ORDER BY v.body->>'date',(v.body->>'start')::time,v.pos))[1] AS first_slot
             FROM webos_hiring.interview_slot v WHERE v.parent=i.row_id) options
        WHERE i.parent=s AND CASE WHEN i.body->>'status'='proposed' THEN
              options.n<2 OR options.n<>options.unique_times OR
              (i.body->>'date',i.body->>'start',i.body->>'end') IS DISTINCT FROM
              (first_slot->>'date',first_slot->>'start',first_slot->>'end')
              ELSE options.n<>0 END
    ) THEN RAISE EXCEPTION 'Inconsistent interview options' USING ERRCODE='22023'; END IF;
    IF EXISTS(
        WITH zones AS (
            SELECT body->>'timeZone' AS z FROM webos_hiring.job WHERE parent=s
            UNION SELECT body->>'timeZone' FROM webos_hiring.candidate WHERE parent=s
            UNION SELECT body->>'timeZone' FROM webos_hiring.interview WHERE parent=s
            UNION SELECT body->>'timeZone' FROM webos_hiring.settings WHERE parent=s
        )
        SELECT FROM zones WHERE z<>'' AND NOT EXISTS (SELECT FROM pg_timezone_names WHERE lower(name)=lower(z))
    ) THEN RAISE EXCEPTION 'Unknown local time zone' USING ERRCODE='22023'; END IF;
    IF EXISTS(
        WITH actions AS (
            SELECT j.native_id,j.body AS job,d.body AS decision,d.body->>'action' AS action,
                   lag(d.body->>'action') OVER (PARTITION BY j.row_id ORDER BY d.pos) AS previous,
                   lead(d.pos) OVER (PARTITION BY j.row_id ORDER BY d.pos) IS NULL AS last
              FROM webos_hiring.job j JOIN webos_hiring.job_decision d ON d.parent=j.row_id WHERE j.parent=s
        )
        SELECT FROM actions WHERE previous IS NOT NULL AND NOT CASE action
            WHEN 'close' THEN previous='reopen' WHEN 'reopen' THEN previous IN ('close','restore')
            WHEN 'archive' THEN previous IN ('close','restore') WHEN 'restore' THEN previous='archive' END
            OR last AND NOT CASE action WHEN 'reopen' THEN coalesce(job->>'status','draft')<>'closed' AND job->>'archivedAt' IS NULL
                WHEN 'archive' THEN job->>'status'='closed' AND job->>'archivedAt' IS NOT DISTINCT FROM decision->>'at'
                ELSE job->>'status'='closed' AND job->>'archivedAt' IS NULL END
    ) THEN RAISE EXCEPTION 'Inconsistent opening decision' USING ERRCODE='22023'; END IF;
    IF webos_hiring.export_native(s) IS DISTINCT FROM doc THEN
        RAISE EXCEPTION 'Inconsistent Hiring fields or package contents' USING ERRCODE='22023';
    END IF;
    RETURN s;
END;
$$;

DO $$
DECLARE t regclass;
BEGIN
    FOR t IN SELECT oid::regclass FROM pg_class WHERE relnamespace='webos_hiring'::regnamespace AND relkind='r' LOOP
        EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY',t);
    END LOOP;
END;
$$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_hiring FROM PUBLIC;
COMMIT;
