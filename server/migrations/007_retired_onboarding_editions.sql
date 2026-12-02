BEGIN;

-- The accepted side of a completion is already an Exchange reference.
-- Keep the exact base task and the issuance backing any current assignment.
CREATE VIEW webos_hiring.receipt_editions AS
SELECT DISTINCT s.subject,s.item,s.ordinal
FROM webos_hiring.completion c JOIN webos_hiring.onboarding_task t ON t.row_id=c.prior_task
JOIN webos_hiring.onboarding o ON o.row_id=t.parent JOIN webos_hiring.snapshot s ON s.row_id=o.parent;
REVOKE ALL ON webos_hiring.receipt_editions FROM PUBLIC;

CREATE FUNCTION webos_hiring.purge_editions(editions bigint[]) RETURNS text[]
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE jobs bigint[]; screens bigint[]; candidates bigint[]; pools bigint[];
    interviews bigint[]; cards bigint[]; plans bigint[]; settings bigint[];
    guides bigint[]; templates bigint[]; hours bigint[]; digests text[];
BEGIN
    SELECT array_agg(row_id) INTO jobs FROM webos_hiring.job WHERE parent=ANY(editions);
    SELECT array_agg(row_id) INTO screens FROM webos_hiring.screening_question WHERE parent=ANY(jobs);
    SELECT array_agg(row_id) INTO candidates FROM webos_hiring.candidate WHERE parent=ANY(editions);
    SELECT array_agg(row_id) INTO pools FROM webos_hiring.pool_entry WHERE parent=ANY(candidates);
    SELECT array_agg(row_id) INTO interviews FROM webos_hiring.interview WHERE parent=ANY(editions);
    SELECT array_agg(row_id) INTO cards FROM webos_hiring.scorecard WHERE parent=ANY(editions);
    SELECT array_agg(row_id) INTO plans FROM webos_hiring.onboarding WHERE parent=ANY(editions);
    SELECT array_agg(row_id) INTO settings FROM webos_hiring.settings WHERE parent=ANY(editions);
    SELECT array_agg(row_id) INTO guides FROM webos_hiring.interview_guide WHERE parent=ANY(settings);
    SELECT array_agg(row_id) INTO templates FROM webos_hiring.onboarding_template WHERE parent=ANY(settings);
    SELECT array_agg(row_id) INTO hours FROM webos_hiring.working_hours WHERE parent=ANY(settings);

    WITH removed AS (
        DELETE FROM webos_hiring.attachment WHERE parent=ANY(candidates) RETURNING digest
    )
    SELECT array_agg(DISTINCT digest) INTO digests FROM removed;
    DELETE FROM webos_hiring.guide_answer WHERE parent=ANY(cards);
    DELETE FROM webos_hiring.score_rubric WHERE parent=ANY(cards);
    DELETE FROM webos_hiring.score WHERE parent=ANY(cards);
    DELETE FROM webos_hiring.scorecard WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.interviewer WHERE parent=ANY(interviews);
    DELETE FROM webos_hiring.interview_slot WHERE parent=ANY(interviews);
    DELETE FROM webos_hiring.interview WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.offer WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.onboarding_task WHERE parent=ANY(plans);
    DELETE FROM webos_hiring.onboarding WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.pool_tag WHERE parent=ANY(pools);
    DELETE FROM webos_hiring.pool_entry WHERE parent=ANY(candidates);
    DELETE FROM webos_hiring.candidate_event WHERE parent=ANY(candidates);
    DELETE FROM webos_hiring.candidate_tag WHERE parent=ANY(candidates);
    DELETE FROM webos_hiring.screening_answer WHERE parent=ANY(candidates);
    DELETE FROM webos_hiring.followup WHERE parent=ANY(candidates);
    DELETE FROM webos_hiring.candidate WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.screening_option WHERE parent=ANY(screens);
    DELETE FROM webos_hiring.screening_question WHERE parent=ANY(jobs);
    DELETE FROM webos_hiring.job_rubric WHERE parent=ANY(jobs);
    DELETE FROM webos_hiring.job_decision WHERE parent=ANY(jobs);
    DELETE FROM webos_hiring.job WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.stage WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.retired_stage WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.guide_question WHERE parent=ANY(guides);
    DELETE FROM webos_hiring.guide_type WHERE parent=ANY(guides);
    DELETE FROM webos_hiring.guide_stage WHERE parent=ANY(guides);
    DELETE FROM webos_hiring.interview_guide WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.template_task WHERE parent=ANY(templates);
    DELETE FROM webos_hiring.template_job WHERE parent=ANY(templates);
    DELETE FROM webos_hiring.template_department WHERE parent=ANY(templates);
    DELETE FROM webos_hiring.onboarding_template WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.email_template WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.working_day WHERE parent=ANY(hours);
    DELETE FROM webos_hiring.working_hours WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.reminder_settings WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.calendar_feed WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.publish_site WHERE parent=ANY(settings);
    DELETE FROM webos_hiring.settings WHERE parent=ANY(editions);
    DELETE FROM webos_hiring.snapshot WHERE row_id=ANY(editions);
    RETURN digests;
END;
$$;

CREATE FUNCTION webos_hiring.purge_private_project(who text, file_id uuid) RETURNS text[]
LANGUAGE sql SET search_path=pg_catalog AS $$
    SELECT webos_hiring.purge_editions(array_agg(row_id))
    FROM webos_hiring.snapshot WHERE (subject,item)=(who,file_id);
$$;

CREATE FUNCTION webos_hiring.purge_unreferenced_editions(who text, file_id uuid, protected bigint[])
RETURNS TABLE(ordinals bigint[], attachments text[], pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE editions bigint[];
BEGIN
    -- Expiry closes work in progress. Keep the issuance backing a completed
    -- assignment for a worker who still holds that exact grant.
    DELETE FROM webos_hiring.assignment a USING webos_teams.project p
    WHERE (a.business,a.project)=(p.business,p.project) AND (p.owner_subject,p.item,p.kind)=(who,file_id,'hiring')
      AND NOT EXISTS(SELECT FROM webos_hiring.completion c WHERE c.assignment=a.id);
    SELECT array_agg(r.ordinal),array_agg(s.row_id) FILTER (WHERE s.row_id IS NOT NULL)
    INTO ordinals,editions
    FROM webos_files.revision r LEFT JOIN webos_hiring.snapshot s
      ON (s.subject,s.item,s.ordinal)=(r.subject,r.id,r.ordinal)
    WHERE (r.subject,r.id)=(who,file_id) AND NOT r.ordinal=ANY(protected)
      AND NOT EXISTS(SELECT FROM webos_hiring.onboarding o JOIN webos_hiring.onboarding_task t ON t.parent=o.row_id
           JOIN webos_hiring.assignment a ON a.issued_task=t.row_id WHERE o.parent=s.row_id);
    attachments:=webos_hiring.purge_editions(editions);
    pending:=false;
    RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION webos_hiring.purge_editions(bigint[]),webos_hiring.purge_private_project(text,uuid),
    webos_hiring.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;
INSERT INTO webos_files.private_project_cleanup(app,function_schema,function_name,edition_function,receipt_editions,capture_full_project)
VALUES('hiring','webos_hiring','purge_private_project','purge_unreferenced_editions','webos_hiring.receipt_editions',false);

CREATE OR REPLACE FUNCTION webos_hiring.my_tasks()
RETURNS TABLE(business uuid,assignment uuid,person text,role text,title text,category text,done boolean,revision text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog AS $$
DECLARE who text:=webos_teams.actor('read'); grant_row record;
BEGIN
    PERFORM webos_hiring.admit(who);
    FOR grant_row IN SELECT DISTINCT a.business,a.project FROM webos_hiring.assignment a WHERE a.worker=who LOOP
        BEGIN
            PERFORM webos_hiring.task_project(grant_row.business,grant_row.project,'read');
        EXCEPTION WHEN insufficient_privilege THEN CONTINUE; END;
        RETURN QUERY SELECT a.business,a.id,t.person,t.role,t.title,t.category,t.done,t.item::text||'.'||t.ordinal::text
            FROM webos_hiring.assignment a JOIN webos_hiring.eligible_task issued ON issued.row_id=a.issued_task
            JOIN webos_hiring.current_project f ON (f.subject,f.id)=(issued.subject,issued.item)
            JOIN webos_hiring.eligible_task t ON (t.subject,t.item,t.ordinal,t.candidate,t.task)=
                (f.subject,f.id,f.ordinal,issued.candidate,issued.task)
            WHERE (a.business,a.project,a.worker)=(grant_row.business,grant_row.project,who) AND t.identity=issued.identity
            ORDER BY t.person,t.pos;
    END LOOP;

    -- A current assignment grants only the original signed checklist line.
    -- Retired accounts cannot supply new working editions or accept commands.
    RETURN QUERY
    WITH allowed AS MATERIALIZED (
        SELECT a.id,a.business AS team,c.accepted,p.owner_subject,p.item,
               prior.candidate,prior.task
        FROM webos_hiring.assignment a
        JOIN webos_hiring.completion c ON c.assignment=a.id
        JOIN webos_teams.project p ON (p.business,p.project)=(a.business,a.project)
        JOIN webos_teams.project_grant g ON (g.business,g.project,g.subject,g.command)=(a.business,a.project,a.worker,a.command)
        JOIN webos_teams.member m ON (m.business,m.subject)=(g.business,g.subject)
        JOIN webos_ledger.retired expired ON expired.subject=p.owner_subject
        JOIN webos_hiring.eligible_task prior ON prior.row_id=c.prior_task
        WHERE a.worker=who AND p.kind='hiring' AND (prior.subject,prior.item)=(p.owner_subject,p.item)
        FOR SHARE OF a,p,g,m
    )
    SELECT a.team,a.id,t.person,t.role,t.title,t.category,t.done,r.token
    FROM allowed a JOIN webos_exchange.revision_info r ON (r.revision,r.subject,r.id)=(a.accepted,a.owner_subject,a.item)
    JOIN webos_files.revision accepted ON (accepted.subject,accepted.id,accepted.ordinal,accepted.actor)=(r.subject,r.id,r.ordinal,who)
    JOIN webos_hiring.eligible_task t ON (t.subject,t.item,t.ordinal,t.candidate,t.task)=(r.subject,r.id,r.ordinal,a.candidate,a.task)
    ORDER BY t.person,t.pos;
END;
$$;

COMMIT;
