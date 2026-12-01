BEGIN;

-- The normalized edition and its accepted Files revision commit together.
ALTER TABLE webos_hiring.snapshot ALTER CONSTRAINT snapshot_subject_item_ordinal_fkey
    DEFERRABLE INITIALLY DEFERRED;

-- Maintain the same relational field, interview and lifecycle validation for
-- generated projects and the previously accepted byte-backed editions.
CREATE FUNCTION webos_hiring.load_native(who text,file_id uuid,edition bigint,doc jsonb) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE s bigint; data jsonb; files jsonb;
BEGIN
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
       VALUES(who,file_id,edition,doc-'data'-'files',webos_hiring.shape(data,ARRAY['jobs','candidates','interviews','scorecards','offers']::text[],ARRAY['onboarding','settings']::text[]),doc?'files') RETURNING row_id INTO s;
    PERFORM webos_hiring.take_job(s,data->'jobs',files);
    PERFORM webos_hiring.take_candidate(s,data->'candidates',files);
    PERFORM webos_hiring.take_interview(s,data->'interviews',files);
    PERFORM webos_hiring.take_scorecard(s,data->'scorecards',files);
    PERFORM webos_hiring.take_offer(s,data->'offers',files);
    PERFORM webos_hiring.take_onboarding(s,data->'onboarding',files);
    PERFORM webos_hiring.take_settings(s,data->'settings',files);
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
    RETURN s;
END;
$$;

CREATE OR REPLACE FUNCTION webos_hiring.import_native(who text,file_id uuid,edition bigint) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE s bigint; doc jsonb;
BEGIN
    SELECT row_id INTO s FROM webos_hiring.snapshot WHERE (subject,item,ordinal)=(who,file_id,edition);
    IF FOUND THEN RETURN s; END IF;
    doc:=convert_from(webos_files.revision_bytes(who,file_id,edition),'UTF8')::jsonb;
    s:=webos_hiring.load_native(who,file_id,edition,doc);
    IF webos_hiring.export_native(s) IS DISTINCT FROM doc THEN
        RAISE EXCEPTION 'Inconsistent Hiring fields or package contents' USING ERRCODE='22023';
    END IF;
    RETURN s;
END;
$$;

-- Storage checks the exact reconstructed document before accepting the revision.
CREATE FUNCTION webos_hiring.write_edition(who text,file_id uuid,edition bigint,doc jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
BEGIN
    PERFORM webos_hiring.load_native(who,file_id,edition,doc);
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR no_data_found OR too_many_rows THEN
    RAISE EXCEPTION 'Invalid Hiring project' USING ERRCODE='22023';
END;
$$;

CREATE FUNCTION webos_hiring.read_edition(who text,file_id uuid,edition bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog SET jit=off AS $$
    SELECT webos_hiring.export_native(s.row_id) FROM webos_hiring.snapshot s
    WHERE (s.subject,s.item,s.ordinal)=(who,file_id,edition)
$$;

-- A worker supplies the task and expected revision. The server derives the
-- one allowed checkbox change from the current manager edition.
CREATE OR REPLACE FUNCTION webos_hiring.complete_task(team uuid,assignment_id uuid,expected text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text; a webos_hiring.assignment; issued webos_hiring.eligible_task; t webos_hiring.eligible_task;
    entry webos_files.current_entry; accepted_token text; bytes_out bytea; new_ref bigint; new_digest text; spec webos_files.project_codec;
BEGIN
    PERFORM pg_advisory_xact_lock(4831,0);
    who:=webos_teams.actor('replace');
    PERFORM webos_hiring.admit(who);
    SELECT * INTO a FROM webos_hiring.assignment WHERE (business,id,worker)=(team,assignment_id,who);
    IF NOT FOUND THEN RAISE EXCEPTION 'Assignment unavailable' USING ERRCODE='42501'; END IF;
    PERFORM webos_hiring.task_project(team,a.project,'read');
    PERFORM webos_hiring.task_project(team,a.project,'replace');
    PERFORM FROM webos_hiring.assignment WHERE id=a.id FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Assignment unavailable' USING ERRCODE='42501'; END IF;
    SELECT accepted.token INTO accepted_token FROM webos_hiring.completion r
        JOIN webos_exchange.revision_info accepted ON accepted.revision=r.accepted
        JOIN webos_hiring.eligible_task prior ON prior.row_id=r.prior_task
        WHERE r.assignment=a.id AND expected=prior.item::text||'.'||prior.ordinal::text;
    IF FOUND THEN RETURN accepted_token; END IF;
    SELECT * INTO STRICT issued FROM webos_hiring.eligible_task WHERE row_id=a.issued_task;
    SELECT * INTO STRICT entry FROM webos_files.current_entry WHERE (subject,id)=(issued.subject,issued.item);
    SELECT * INTO t FROM webos_hiring.eligible_task WHERE (subject,item,ordinal,candidate,task)=
        (entry.subject,entry.id,entry.ordinal,issued.candidate,issued.task);
    IF NOT FOUND OR t.identity IS DISTINCT FROM issued.identity OR t.done OR expected IS DISTINCT FROM entry.id::text||'.'||entry.ordinal::text THEN
        RAISE EXCEPTION 'Onboarding task changed. Review its current revision.' USING ERRCODE='WF409';
    END IF;
    SELECT * INTO STRICT spec FROM webos_files.project_codec WHERE codec='hiring/1-json-1';
    bytes_out:=webos_files.write_generated(spec,entry.subject,entry.id,entry.ordinal+1,webos_hiring.completed_document(t));
    PERFORM webos_files.check_quota(entry.subject,octet_length(bytes_out)-entry.size,0);
    new_digest:=encode(sha256(bytes_out),'hex');
    SET CONSTRAINTS webos_exchange.file_revision_owner_subject_item_ordinal_fkey DEFERRED;
    new_ref:=webos_exchange.reference(entry.subject,entry.id,entry.ordinal+1);
    INSERT INTO webos_hiring.completion VALUES(a.id,t.row_id,new_ref);
    INSERT INTO webos_files.revision(subject,id,ordinal,digest,actor,accepted_at,codec,export_size)
        VALUES(entry.subject,entry.id,entry.ordinal+1,new_digest,who,clock_timestamp(),spec.codec,octet_length(bytes_out));
    SET CONSTRAINTS webos_exchange.file_revision_owner_subject_item_ordinal_fkey IMMEDIATE;
    RETURN entry.id::text||'.'||(entry.ordinal+1)::text;
END;
$$;

CREATE OR REPLACE FUNCTION webos_hiring.accept_revision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE edition bigint;
BEGIN
    IF TG_TABLE_NAME='revision' THEN
        IF NEW.codec IS DISTINCT FROM 'hiring/1-json-1'
           AND NOT EXISTS(SELECT FROM webos_files.location WHERE (subject,id)=(NEW.subject,NEW.id) AND lower(name) LIKE '%.hiring')
           AND NOT EXISTS(SELECT FROM webos_files.preview_item WHERE (subject,id,app)=(NEW.subject,NEW.id,'hiring'))
           THEN RETURN NEW; END IF;
        edition:=NEW.ordinal;
        PERFORM webos_hiring.admit(coalesce(NEW.actor,NEW.subject));
        IF NEW.actor<>NEW.subject AND NOT EXISTS(
            SELECT FROM webos_hiring.completion r JOIN webos_hiring.assignment a ON a.id=r.assignment
            JOIN webos_exchange.file_revision f ON f.revision=r.accepted
            JOIN webos_hiring.eligible_task t ON t.row_id=r.prior_task
            WHERE (f.owner_subject,f.item,f.ordinal,a.worker)=(NEW.subject,NEW.id,NEW.ordinal,NEW.actor)
              AND (t.subject,t.item,t.ordinal)=(NEW.subject,NEW.id,NEW.ordinal-1)
              AND NEW.digest=encode(sha256(convert_to(webos_hiring.completed_document(t)::text,'UTF8')),'hex')) THEN
            RAISE EXCEPTION 'Onboarding completion receipt required' USING ERRCODE='42501';
        END IF;
    ELSE
        IF (lower(NEW.name) NOT LIKE '%.hiring' AND NOT EXISTS(SELECT FROM webos_files.preview_item
               WHERE (subject,id,app)=(NEW.subject,NEW.id,'hiring')))
           OR EXISTS(SELECT FROM webos_files.item WHERE (subject,id)=(NEW.subject,NEW.id) AND directory) THEN RETURN NEW; END IF;
        PERFORM webos_hiring.admit(NEW.subject);
        SELECT max(ordinal) INTO edition FROM webos_files.revision WHERE (subject,id)=(NEW.subject,NEW.id);
    END IF;
    IF edition IS NULL THEN RETURN NEW; END IF;
    IF EXISTS(SELECT FROM webos_files.revision r WHERE (r.subject,r.id,r.ordinal)=(NEW.subject,NEW.id,edition)
               AND r.codec IS NOT NULL AND r.codec<>'hiring/1-json-1') THEN
        RAISE EXCEPTION 'File belongs to another application' USING ERRCODE='22023';
    END IF;
    PERFORM webos_hiring.import_native(NEW.subject,NEW.id,edition);
    INSERT INTO webos_files.versioned_item VALUES(NEW.subject,NEW.id) ON CONFLICT DO NOTHING;
    INSERT INTO webos_files.preview_item VALUES(NEW.subject,NEW.id,'hiring') ON CONFLICT DO NOTHING;
    IF NOT EXISTS(SELECT FROM webos_files.preview_item WHERE (subject,id,app)=(NEW.subject,NEW.id,'hiring')) THEN
        RAISE EXCEPTION 'File belongs to another application' USING ERRCODE='22023';
    END IF;
    PERFORM webos_hiring.retire_changed_assignments(NEW.subject,NEW.id,edition);
    RETURN NEW;
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR no_data_found OR too_many_rows THEN
    RAISE EXCEPTION 'Invalid Hiring project' USING ERRCODE='22023';
END;
$$;

INSERT INTO webos_files.project_codec(codec,app,function_schema,writer,reader)
    VALUES('hiring/1-json-1','hiring','webos_hiring','write_edition','read_edition');
INSERT INTO webos_files.project_extension VALUES('.hiring','hiring/1-json-1');
REVOKE ALL ON FUNCTION webos_hiring.load_native(text,uuid,bigint,jsonb),
    webos_hiring.write_edition(text,uuid,bigint,jsonb),webos_hiring.read_edition(text,uuid,bigint) FROM PUBLIC;
COMMIT;
