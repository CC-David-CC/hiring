BEGIN;
CREATE SCHEMA webos_hiring;
CREATE FUNCTION webos_hiring.shape(v jsonb, arrays text[], objects text[]) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
DECLARE fields jsonb; k text; value jsonb; kind text;
BEGIN
    IF jsonb_typeof(v)<>'object' THEN RAISE EXCEPTION 'Expected a Hiring record' USING ERRCODE='22023'; END IF;
    fields:=v;
    FOR k,value IN SELECT * FROM jsonb_each(v) LOOP
        kind:=jsonb_typeof(value);
        IF kind='null' THEN CONTINUE; END IF;
        IF k=ANY(arrays) AND kind='array' THEN fields:=jsonb_set(fields,ARRAY[k],'[]');
        ELSIF k=ANY(objects) AND kind='object' THEN fields:=jsonb_set(fields,ARRAY[k],'{}');
        ELSIF k=ANY(arrays) OR k=ANY(objects) OR kind IN ('array','object') THEN
            RAISE EXCEPTION 'Invalid Hiring field %',k USING ERRCODE='22023';
        END IF;
    END LOOP;
    RETURN fields;
END;
$$;
CREATE FUNCTION webos_hiring.business_day(v text) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
    SELECT v ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' AND pg_input_is_valid(v,'date')
$$;
CREATE FUNCTION webos_hiring.pay(amount jsonb, currency text, positive boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET extra_float_digits=3 AS $$
    SELECT CASE WHEN amount IS NULL OR amount='null' THEN NOT positive
        WHEN jsonb_typeof(amount)<>'number' OR currency IS NULL OR
             currency NOT IN ('USD','EUR','GBP','CAD','AUD','CHF','SEK','INR','JPY') THEN false
        ELSE (amount::numeric>0 OR NOT positive AND amount::numeric=0)
          AND amount::numeric=(amount::numeric::double precision)::text::numeric
          AND amount::numeric=trunc(amount::numeric,CASE WHEN currency='JPY' THEN 0 ELSE 2 END)
          AND abs(amount::numeric)*CASE WHEN currency='JPY' THEN 1 ELSE 100 END <= 9007199254740991 END
$$;
CREATE TABLE webos_hiring.snapshot (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    subject text NOT NULL, item uuid NOT NULL, ordinal bigint NOT NULL,
    header jsonb NOT NULL, data_shape jsonb NOT NULL, has_files boolean NOT NULL,
    UNIQUE(subject,item,ordinal), FOREIGN KEY(subject,item,ordinal) REFERENCES webos_files.revision
);
CREATE FUNCTION webos_hiring.interval_valid(v jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT CASE WHEN (v->>'start') ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$'
                 AND (v->>'end') ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$'
            THEN webos_hiring.business_day(v->>'date') AND (v->>'end')::time > (v->>'start')::time
            ELSE false END
$$;

CREATE TABLE webos_hiring.job (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['decisions','ratingFields','screeningQuestions']::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    CHECK((jsonb_typeof(body->'title')='string' AND btrim(body->>'title')<>'') IS TRUE),
    CHECK((NOT body?'status' OR body->>'status' IN ('draft','closed','open')) IS TRUE),
    CHECK((webos_hiring.pay(body->'salaryMin',body->>'currency',false) AND webos_hiring.pay(body->'salaryMax',body->>'currency',false)) IS TRUE),
    CHECK((body->>'salaryMin' IS NULL OR body->>'salaryMax' IS NULL OR (body->>'salaryMin')::numeric <= (body->>'salaryMax')::numeric) IS TRUE),
    CHECK((body->>'closesOn' IS NULL OR webos_hiring.business_day(body->>'closesOn')) IS TRUE)
);

CREATE TABLE webos_hiring.job_decision (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.job(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    CHECK((jsonb_typeof(body->'at')='string' AND btrim(body->>'at')<>'') IS TRUE),
    CHECK((jsonb_typeof(body->'reason')='string' AND btrim(body->>'reason')<>'') IS TRUE),
    CHECK((length(body->>'reason')<=500 AND pg_input_is_valid(body->>'at','timestamptz')) IS TRUE),
    CHECK((body->>'action' IN ('close','reopen','archive','restore')) IS TRUE)
);

CREATE TABLE webos_hiring.job_rubric (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.job(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'key') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'key')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.screening_question (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.job(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['options']::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.screening_option (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.screening_question(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.candidate (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['history','tags','answers','followups','attachments']::text[],ARRAY['pool']::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    job_id text GENERATED ALWAYS AS (body->>'jobId') STORED NOT NULL,
    FOREIGN KEY(parent,job_id) REFERENCES webos_hiring.job(parent,native_id),
    CHECK((jsonb_typeof(body->'name')='string' AND btrim(body->>'name')<>'') IS TRUE),
    CHECK((jsonb_typeof(body->'jobId')='string' AND btrim(body->>'jobId')<>'') IS TRUE),
    CHECK((NOT body?'status' OR body->>'status' IN ('active','rejected','withdrawn')) IS TRUE)
);

CREATE TABLE webos_hiring.candidate_event (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.candidate(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    CHECK((jsonb_typeof(body->'at')='string' AND btrim(body->>'at')<>'') IS TRUE),
    CHECK((jsonb_typeof(body->'type')='string' AND btrim(body->>'type')<>'') IS TRUE)
);

CREATE TABLE webos_hiring.candidate_tag (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.candidate(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.screening_answer (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.candidate(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.followup (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.candidate(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.attachment (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.candidate(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    digest text NOT NULL REFERENCES webos_files.content,
    CHECK(pos<=12),
    CHECK((jsonb_typeof(body->'name')='string' AND length(body->>'name') BETWEEN 1 AND 80 AND (body->>'name') !~ '[/[:cntrl:]]' AND strpos(body->>'name',chr(92))=0) IS TRUE),
    CHECK(NOT body?'size')
);

CREATE TABLE webos_hiring.pool_entry (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.candidate(row_id),
    UNIQUE(parent),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['tags']::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.pool_tag (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.pool_entry(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.interview (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['interviewers','slots']::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    candidate_id text GENERATED ALWAYS AS (body->>'candidateId') STORED NOT NULL,
    FOREIGN KEY(parent,candidate_id) REFERENCES webos_hiring.candidate(parent,native_id),
    has_job boolean NOT NULL CHECK(NOT body?'jobId'),
    UNIQUE(parent,native_id,candidate_id),
    CHECK((jsonb_typeof(body->'candidateId')='string' AND btrim(body->>'candidateId')<>'') IS TRUE),
    CHECK((NOT body?'status' OR body->>'status' IN ('scheduled','proposed')) IS TRUE),
    CHECK((webos_hiring.interval_valid(body)) IS TRUE)
);

CREATE TABLE webos_hiring.interviewer (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.interview(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.interview_slot (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.interview(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    CHECK((webos_hiring.interval_valid(body)) IS TRUE)
);

CREATE TABLE webos_hiring.scorecard (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['fields','guideAnswers']::text[],ARRAY['ratings']::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    candidate_id text GENERATED ALWAYS AS (body->>'candidateId') STORED NOT NULL,
    FOREIGN KEY(parent,candidate_id) REFERENCES webos_hiring.candidate(parent,native_id),
    has_job boolean NOT NULL CHECK(NOT body?'jobId'),
    interview_id text GENERATED ALWAYS AS (body->>'interviewId') STORED,
    FOREIGN KEY(parent,interview_id,candidate_id) REFERENCES webos_hiring.interview(parent,native_id,candidate_id),
    CHECK((jsonb_typeof(body->'candidateId')='string' AND btrim(body->>'candidateId')<>'') IS TRUE),
    CHECK((NOT body?'recommendation' OR body->>'recommendation' IN ('yes','no','strong_yes','strong_no')) IS TRUE)
);

CREATE TABLE webos_hiring.score (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.scorecard(row_id),
    member text NOT NULL CHECK(member<>''),
    UNIQUE(parent,member),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='number'),
    CHECK((body IN ('1','2','3','4','5')) IS TRUE)
);

CREATE TABLE webos_hiring.score_rubric (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.scorecard(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'key') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'key')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.guide_answer (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.scorecard(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.offer (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    candidate_id text GENERATED ALWAYS AS (body->>'candidateId') STORED NOT NULL,
    FOREIGN KEY(parent,candidate_id) REFERENCES webos_hiring.candidate(parent,native_id),
    has_job boolean NOT NULL CHECK(NOT body?'jobId'),
    CHECK((jsonb_typeof(body->'candidateId')='string' AND btrim(body->>'candidateId')<>'') IS TRUE),
    CHECK((NOT body?'status' OR body->>'status' IN ('draft','sent','signed','declined','withdrawn')) IS TRUE),
    CHECK((webos_hiring.pay(body->'salary',body->>'currency',true) AND webos_hiring.pay(body->'bonus',body->>'currency',false)) IS TRUE),
    CHECK((webos_hiring.business_day(body->>'startDate')) IS TRUE),
    CHECK((body->>'expires' IS NULL OR webos_hiring.business_day(body->>'expires') AND body->>'expires' <= body->>'startDate') IS TRUE)
);

CREATE TABLE webos_hiring.onboarding (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    member text NOT NULL CHECK(member<>''),
    UNIQUE(parent,member),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['tasks']::text[],ARRAY[]::text[])),
    FOREIGN KEY(parent,member) REFERENCES webos_hiring.candidate(parent,native_id)
);

CREATE TABLE webos_hiring.onboarding_task (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.onboarding(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id),
    CHECK((jsonb_typeof(body->'title')='string' AND btrim(body->>'title')<>'') IS TRUE),
    CHECK((jsonb_typeof(body->'done')='boolean') IS TRUE)
);

CREATE TABLE webos_hiring.settings (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.snapshot(row_id),
    UNIQUE(parent),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['stages','guides','onboardingTemplates']::text[],ARRAY['retiredStages','emailTemplates','workingHours','reminders','calendarFeed','publishSite']::text[]))
);

CREATE TABLE webos_hiring.stage (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'key') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'key')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.retired_stage (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    member text NOT NULL CHECK(member<>''),
    UNIQUE(parent,member),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.interview_guide (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['questions','types','stages']::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.guide_question (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.interview_guide(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.guide_type (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.interview_guide(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.guide_stage (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.interview_guide(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.onboarding_template (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['tasks','jobIds','departments']::text[],ARRAY[]::text[])),
    native_id text GENERATED ALWAYS AS (body->>'id') STORED NOT NULL,
    CHECK((jsonb_typeof(body->'id')='string' AND native_id ~ '^[A-Za-z0-9_-]{1,64}$') IS TRUE),
    UNIQUE(parent,native_id)
);

CREATE TABLE webos_hiring.template_task (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.onboarding_template(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.template_job (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.onboarding_template(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.template_department (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.onboarding_template(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='string')
);

CREATE TABLE webos_hiring.email_template (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    member text NOT NULL CHECK(member<>''),
    UNIQUE(parent,member),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.working_hours (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    UNIQUE(parent),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY['days']::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.working_day (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.working_hours(row_id),
    pos integer NOT NULL CHECK(pos>0),
    UNIQUE(parent,pos),
    body jsonb NOT NULL CHECK(jsonb_typeof(body)='number'),
    CHECK((body IN ('0','1','2','3','4','5','6')) IS TRUE)
);

CREATE TABLE webos_hiring.reminder_settings (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    UNIQUE(parent),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.calendar_feed (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    UNIQUE(parent),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE TABLE webos_hiring.publish_site (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent bigint NOT NULL REFERENCES webos_hiring.settings(row_id),
    UNIQUE(parent),
    body jsonb NOT NULL CHECK(body=webos_hiring.shape(body,ARRAY[]::text[],ARRAY[]::text[]))
);

CREATE FUNCTION webos_hiring.read_job_decision(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.job_decision r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_job_decision(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.job_decision(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_job_rubric(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.job_rubric r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_job_rubric(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.job_rubric(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_screening_option(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.screening_option r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_screening_option(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.screening_option(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_screening_question(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('options',v) FROM (SELECT webos_hiring.read_screening_option(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') ORDER BY r.pos) FROM webos_hiring.screening_question r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_screening_question(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.screening_question(parent,body,pos) VALUES(owner,webos_hiring.shape(v,ARRAY['options']::text[],ARRAY[]::text[]),n) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_screening_option(stored,v->'options',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_job(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('decisions',v) FROM (SELECT webos_hiring.read_job_decision(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('ratingFields',v) FROM (SELECT webos_hiring.read_job_rubric(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('screeningQuestions',v) FROM (SELECT webos_hiring.read_screening_question(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') ORDER BY r.pos) FROM webos_hiring.job r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_job(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.job(parent,body,pos) VALUES(owner,webos_hiring.shape(v,ARRAY['decisions','ratingFields','screeningQuestions']::text[],ARRAY[]::text[]),n) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_job_decision(stored,v->'decisions',files);
        PERFORM webos_hiring.take_job_rubric(stored,v->'ratingFields',files);
        PERFORM webos_hiring.take_screening_question(stored,v->'screeningQuestions',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_candidate_event(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.candidate_event r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_candidate_event(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.candidate_event(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_candidate_tag(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.candidate_tag r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_candidate_tag(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.candidate_tag(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_screening_answer(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.screening_answer r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_screening_answer(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.screening_answer(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_followup(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.followup r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_followup(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.followup(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_attachment(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body || jsonb_build_object('size',(SELECT octet_length(c.bytes) FROM webos_files.content c WHERE c.digest=r.digest)) ORDER BY r.pos) FROM webos_hiring.attachment r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_attachment(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text; path text; payload bytea;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        SELECT 'hiring-data/attachments/'||c.native_id||'/'||(v->>'id')||'-'||(v->>'name') INTO STRICT path
            FROM webos_hiring.candidate c WHERE c.row_id=owner;
        payload:=decode(files->>path,'base64');
        IF payload IS NULL OR jsonb_typeof(files->path)<>'string' OR
           octet_length(payload) NOT BETWEEN 1 AND 10485760 OR
           v->'size' IS DISTINCT FROM to_jsonb(octet_length(payload)) THEN
            RAISE EXCEPTION 'Invalid candidate document' USING ERRCODE='22023';
        END IF;
        INSERT INTO webos_files.content(bytes) VALUES(payload) ON CONFLICT(digest) DO NOTHING;

        INSERT INTO webos_hiring.attachment(parent,body,pos,digest) VALUES(owner,webos_hiring.shape(v-'size',ARRAY[]::text[],ARRAY[]::text[]),n,encode(sha256(payload),'hex'));
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_pool_tag(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.pool_tag r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_pool_tag(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.pool_tag(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_pool_entry(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT r.body
        || coalesce((SELECT jsonb_build_object('tags',v) FROM (SELECT webos_hiring.read_pool_tag(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') FROM webos_hiring.pool_entry r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_pool_entry(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v IN SELECT source AS v LOOP
        INSERT INTO webos_hiring.pool_entry(parent,body) VALUES(owner,webos_hiring.shape(v,ARRAY['tags']::text[],ARRAY[]::text[])) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_pool_tag(stored,v->'tags',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_candidate(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('history',v) FROM (SELECT webos_hiring.read_candidate_event(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('tags',v) FROM (SELECT webos_hiring.read_candidate_tag(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('answers',v) FROM (SELECT webos_hiring.read_screening_answer(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('followups',v) FROM (SELECT webos_hiring.read_followup(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('attachments',v) FROM (SELECT webos_hiring.read_attachment(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('pool',v) FROM (SELECT webos_hiring.read_pool_entry(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') ORDER BY r.pos) FROM webos_hiring.candidate r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_candidate(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.candidate(parent,body,pos) VALUES(owner,webos_hiring.shape(v,ARRAY['history','tags','answers','followups','attachments']::text[],ARRAY['pool']::text[]),n) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_candidate_event(stored,v->'history',files);
        PERFORM webos_hiring.take_candidate_tag(stored,v->'tags',files);
        PERFORM webos_hiring.take_screening_answer(stored,v->'answers',files);
        PERFORM webos_hiring.take_followup(stored,v->'followups',files);
        PERFORM webos_hiring.take_attachment(stored,v->'attachments',files);
        PERFORM webos_hiring.take_pool_entry(stored,v->'pool',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_interviewer(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.interviewer r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_interviewer(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.interviewer(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_interview_slot(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.interview_slot r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_interview_slot(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.interview_slot(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_interview(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('interviewers',v) FROM (SELECT webos_hiring.read_interviewer(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('slots',v) FROM (SELECT webos_hiring.read_interview_slot(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') || CASE WHEN r.has_job THEN jsonb_build_object('jobId',(SELECT c.job_id FROM webos_hiring.candidate c WHERE (c.parent,c.native_id)=(r.parent,r.candidate_id))) ELSE '{}' END ORDER BY r.pos) FROM webos_hiring.interview r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_interview(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.interview(parent,body,pos,has_job) VALUES(owner,webos_hiring.shape(v-'jobId',ARRAY['interviewers','slots']::text[],ARRAY[]::text[]),n,v?'jobId') RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_interviewer(stored,v->'interviewers',files);
        PERFORM webos_hiring.take_interview_slot(stored,v->'slots',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_score(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_object_agg(r.member,r.body) FROM webos_hiring.score r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_score(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.score(parent,body,member)
        SELECT owner,v,key FROM (SELECT value,key FROM jsonb_each(source)) incoming(v,key);
END;
$$;

CREATE FUNCTION webos_hiring.read_score_rubric(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.score_rubric r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_score_rubric(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.score_rubric(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_guide_answer(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.guide_answer r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_guide_answer(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.guide_answer(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_scorecard(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('ratings',v) FROM (SELECT webos_hiring.read_score(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('fields',v) FROM (SELECT webos_hiring.read_score_rubric(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('guideAnswers',v) FROM (SELECT webos_hiring.read_guide_answer(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') || CASE WHEN r.has_job THEN jsonb_build_object('jobId',(SELECT c.job_id FROM webos_hiring.candidate c WHERE (c.parent,c.native_id)=(r.parent,r.candidate_id))) ELSE '{}' END ORDER BY r.pos) FROM webos_hiring.scorecard r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_scorecard(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.scorecard(parent,body,pos,has_job) VALUES(owner,webos_hiring.shape(v-'jobId',ARRAY['fields','guideAnswers']::text[],ARRAY['ratings']::text[]),n,v?'jobId') RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_score(stored,v->'ratings',files);
        PERFORM webos_hiring.take_score_rubric(stored,v->'fields',files);
        PERFORM webos_hiring.take_guide_answer(stored,v->'guideAnswers',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_offer(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body || CASE WHEN r.has_job THEN jsonb_build_object('jobId',(SELECT c.job_id FROM webos_hiring.candidate c WHERE (c.parent,c.native_id)=(r.parent,r.candidate_id))) ELSE '{}' END ORDER BY r.pos) FROM webos_hiring.offer r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_offer(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.offer(parent,body,pos,has_job)
        SELECT owner,webos_hiring.shape(v-'jobId',ARRAY[]::text[],ARRAY[]::text[]),n,v?'jobId' FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_onboarding_task(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.onboarding_task r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_onboarding_task(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.onboarding_task(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_onboarding(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_object_agg(r.member,r.body
        || coalesce((SELECT jsonb_build_object('tasks',v) FROM (SELECT webos_hiring.read_onboarding_task(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')) FROM webos_hiring.onboarding r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_onboarding(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, key IN SELECT value,key FROM jsonb_each(source) LOOP
        INSERT INTO webos_hiring.onboarding(parent,body,member) VALUES(owner,webos_hiring.shape(v,ARRAY['tasks']::text[],ARRAY[]::text[]),key) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_onboarding_task(stored,v->'tasks',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_stage(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.stage r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_stage(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.stage(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_retired_stage(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_object_agg(r.member,r.body) FROM webos_hiring.retired_stage r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_retired_stage(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.retired_stage(parent,body,member)
        SELECT owner,v,key FROM (SELECT value,key FROM jsonb_each(source)) incoming(v,key);
END;
$$;

CREATE FUNCTION webos_hiring.read_guide_question(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.guide_question r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_guide_question(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.guide_question(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_guide_type(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.guide_type r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_guide_type(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.guide_type(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_guide_stage(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.guide_stage r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_guide_stage(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.guide_stage(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_interview_guide(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('questions',v) FROM (SELECT webos_hiring.read_guide_question(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('types',v) FROM (SELECT webos_hiring.read_guide_type(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('stages',v) FROM (SELECT webos_hiring.read_guide_stage(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') ORDER BY r.pos) FROM webos_hiring.interview_guide r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_interview_guide(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.interview_guide(parent,body,pos) VALUES(owner,webos_hiring.shape(v,ARRAY['questions','types','stages']::text[],ARRAY[]::text[]),n) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_guide_question(stored,v->'questions',files);
        PERFORM webos_hiring.take_guide_type(stored,v->'types',files);
        PERFORM webos_hiring.take_guide_stage(stored,v->'stages',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_template_task(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.template_task r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_template_task(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.template_task(parent,body,pos)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_template_job(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.template_job r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_template_job(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.template_job(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_template_department(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.template_department r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_template_department(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.template_department(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_onboarding_template(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body
        || coalesce((SELECT jsonb_build_object('tasks',v) FROM (SELECT webos_hiring.read_template_task(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('jobIds',v) FROM (SELECT webos_hiring.read_template_job(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('departments',v) FROM (SELECT webos_hiring.read_template_department(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') ORDER BY r.pos) FROM webos_hiring.onboarding_template r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_onboarding_template(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v, n IN SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n) LOOP
        INSERT INTO webos_hiring.onboarding_template(parent,body,pos) VALUES(owner,webos_hiring.shape(v,ARRAY['tasks','jobIds','departments']::text[],ARRAY[]::text[]),n) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_template_task(stored,v->'tasks',files);
        PERFORM webos_hiring.take_template_job(stored,v->'jobIds',files);
        PERFORM webos_hiring.take_template_department(stored,v->'departments',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_email_template(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_object_agg(r.member,r.body) FROM webos_hiring.email_template r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_email_template(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.email_template(parent,body,member)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]),key FROM (SELECT value,key FROM jsonb_each(source)) incoming(v,key);
END;
$$;

CREATE FUNCTION webos_hiring.read_working_day(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT jsonb_agg(r.body ORDER BY r.pos) FROM webos_hiring.working_day r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_working_day(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.working_day(parent,body,pos)
        SELECT owner,v,n FROM (SELECT v,n::integer FROM jsonb_array_elements(source) WITH ORDINALITY a(v,n)) incoming(v,n);
END;
$$;

CREATE FUNCTION webos_hiring.read_working_hours(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT r.body
        || coalesce((SELECT jsonb_build_object('days',v) FROM (SELECT webos_hiring.read_working_day(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') FROM webos_hiring.working_hours r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_working_hours(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v IN SELECT source AS v LOOP
        INSERT INTO webos_hiring.working_hours(parent,body) VALUES(owner,webos_hiring.shape(v,ARRAY['days']::text[],ARRAY[]::text[])) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_working_day(stored,v->'days',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.read_reminder_settings(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT r.body FROM webos_hiring.reminder_settings r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_reminder_settings(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.reminder_settings(parent,body)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]) FROM (SELECT source AS v) incoming(v);
END;
$$;

CREATE FUNCTION webos_hiring.read_calendar_feed(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT r.body FROM webos_hiring.calendar_feed r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_calendar_feed(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.calendar_feed(parent,body)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]) FROM (SELECT source AS v) incoming(v);
END;
$$;

CREATE FUNCTION webos_hiring.read_publish_site(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT r.body FROM webos_hiring.publish_site r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_publish_site(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$

BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    INSERT INTO webos_hiring.publish_site(parent,body)
        SELECT owner,webos_hiring.shape(v,ARRAY[]::text[],ARRAY[]::text[]) FROM (SELECT source AS v) incoming(v);
END;
$$;

CREATE FUNCTION webos_hiring.read_settings(owner bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT r.body
        || coalesce((SELECT jsonb_build_object('stages',v) FROM (SELECT webos_hiring.read_stage(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('retiredStages',v) FROM (SELECT webos_hiring.read_retired_stage(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('guides',v) FROM (SELECT webos_hiring.read_interview_guide(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('onboardingTemplates',v) FROM (SELECT webos_hiring.read_onboarding_template(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('emailTemplates',v) FROM (SELECT webos_hiring.read_email_template(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('workingHours',v) FROM (SELECT webos_hiring.read_working_hours(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('reminders',v) FROM (SELECT webos_hiring.read_reminder_settings(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('calendarFeed',v) FROM (SELECT webos_hiring.read_calendar_feed(r.row_id) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('publishSite',v) FROM (SELECT webos_hiring.read_publish_site(r.row_id) AS v) a WHERE v IS NOT NULL),'{}') FROM webos_hiring.settings r WHERE r.parent=owner
$$;

CREATE FUNCTION webos_hiring.take_settings(owner bigint,source jsonb,files jsonb) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
#variable_conflict use_column
DECLARE v jsonb; stored bigint; n integer; key text;
BEGIN
    IF source IS NULL OR source='null'::jsonb THEN RETURN; END IF;
    FOR v IN SELECT source AS v LOOP
        INSERT INTO webos_hiring.settings(parent,body) VALUES(owner,webos_hiring.shape(v,ARRAY['stages','guides','onboardingTemplates']::text[],ARRAY['retiredStages','emailTemplates','workingHours','reminders','calendarFeed','publishSite']::text[])) RETURNING row_id INTO stored;
        PERFORM webos_hiring.take_stage(stored,v->'stages',files);
        PERFORM webos_hiring.take_retired_stage(stored,v->'retiredStages',files);
        PERFORM webos_hiring.take_interview_guide(stored,v->'guides',files);
        PERFORM webos_hiring.take_onboarding_template(stored,v->'onboardingTemplates',files);
        PERFORM webos_hiring.take_email_template(stored,v->'emailTemplates',files);
        PERFORM webos_hiring.take_working_hours(stored,v->'workingHours',files);
        PERFORM webos_hiring.take_reminder_settings(stored,v->'reminders',files);
        PERFORM webos_hiring.take_calendar_feed(stored,v->'calendarFeed',files);
        PERFORM webos_hiring.take_publish_site(stored,v->'publishSite',files);
    END LOOP;
END;
$$;

CREATE FUNCTION webos_hiring.export_native(wanted bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT s.header || jsonb_build_object('data', s.data_shape
        || coalesce((SELECT jsonb_build_object('jobs',v) FROM (SELECT webos_hiring.read_job(wanted) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('candidates',v) FROM (SELECT webos_hiring.read_candidate(wanted) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('interviews',v) FROM (SELECT webos_hiring.read_interview(wanted) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('scorecards',v) FROM (SELECT webos_hiring.read_scorecard(wanted) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('offers',v) FROM (SELECT webos_hiring.read_offer(wanted) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('onboarding',v) FROM (SELECT webos_hiring.read_onboarding(wanted) AS v) a WHERE v IS NOT NULL),'{}')
        || coalesce((SELECT jsonb_build_object('settings',v) FROM (SELECT webos_hiring.read_settings(wanted) AS v) a WHERE v IS NOT NULL),'{}'))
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
