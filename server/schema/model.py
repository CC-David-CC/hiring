"""Native Hiring document relationships. Each entry becomes a separate SQL relation."""
from dataclasses import dataclass


@dataclass
class Relation:
    table: str
    field: str
    form: str = 'list'
    key: str | None = None
    children: tuple = ()
    checks: tuple = ()
    scalar: str | None = None


def strings(table, field):
    return Relation(table, field, scalar='string')


def required_text(key):
    return f"jsonb_typeof(body->'{key}')='string' AND btrim(body->>'{key}')<>''"


def optional_enum(key, values):
    return f"NOT body?'{key}' OR body->>'{key}' IN ({','.join(repr(v) for v in values)})"


job = Relation('job', 'jobs', key='id', children=(
    Relation('job_decision', 'decisions', checks=(required_text('at'), required_text('reason'),"length(body->>'reason')<=500 AND pg_input_is_valid(body->>'at','timestamptz')",
        "body->>'action' IN ('close','reopen','archive','restore')")),
    Relation('job_rubric', 'ratingFields', key='key'),
    Relation('screening_question', 'screeningQuestions', key='id', children=(strings('screening_option', 'options'),)),
), checks=(required_text('title'), optional_enum('status', ('draft','closed','open')),
    "webos_hiring.pay(body->'salaryMin',body->>'currency',false) AND webos_hiring.pay(body->'salaryMax',body->>'currency',false)",
    "body->>'salaryMin' IS NULL OR body->>'salaryMax' IS NULL OR (body->>'salaryMin')::numeric <= (body->>'salaryMax')::numeric",
    "body->>'closesOn' IS NULL OR webos_hiring.business_day(body->>'closesOn')" ))
candidate = Relation('candidate', 'candidates', key='id', children=(
    Relation('candidate_event', 'history', checks=(required_text('at'),required_text('type'))),
    strings('candidate_tag', 'tags'), Relation('screening_answer', 'answers'),
    Relation('followup', 'followups', key='id'), Relation('attachment', 'attachments', key='id'),
    Relation('pool_entry','pool','one',children=(strings('pool_tag','tags'),)),
), checks=(required_text('name'),required_text('jobId'),optional_enum('status',('active','rejected','withdrawn'))))
interview = Relation('interview','interviews',key='id',children=(
    strings('interviewer','interviewers'),Relation('interview_slot','slots',checks=('webos_hiring.interval_valid(body)',)),
), checks=(required_text('candidateId'),optional_enum('status',('scheduled','proposed')), 'webos_hiring.interval_valid(body)'))
scorecard = Relation('scorecard','scorecards',key='id',children=(
    Relation('score','ratings','map',scalar='number',checks=("body IN ('1','2','3','4','5')",)),
    Relation('score_rubric','fields',key='key'),Relation('guide_answer','guideAnswers'),
), checks=(required_text('candidateId'),optional_enum('recommendation',('yes','no','strong_yes','strong_no'))))
offer = Relation('offer','offers',key='id', checks=(required_text('candidateId'),
    optional_enum('status',('draft','sent','signed','declined','withdrawn')),
    "webos_hiring.pay(body->'salary',body->>'currency',true) AND webos_hiring.pay(body->'bonus',body->>'currency',false)",
    "webos_hiring.business_day(body->>'startDate')",
    "body->>'expires' IS NULL OR webos_hiring.business_day(body->>'expires') AND body->>'expires' <= body->>'startDate'" ))
onboarding = Relation('onboarding','onboarding','map',children=(
    Relation('onboarding_task','tasks',key='id',checks=(required_text('title'),"jsonb_typeof(body->'done')='boolean'")),))
settings = Relation('settings','settings','one',children=(
    Relation('stage','stages',key='key'), Relation('retired_stage','retiredStages','map',scalar='string'),
    Relation('interview_guide','guides',key='id',children=(Relation('guide_question','questions',key='id'),
        strings('guide_type','types'),strings('guide_stage','stages'))),
    Relation('onboarding_template','onboardingTemplates',key='id',children=(
        Relation('template_task','tasks'), strings('template_job','jobIds'),strings('template_department','departments'))),
    Relation('email_template','emailTemplates','map'),Relation('working_hours','workingHours','one',children=(
        Relation('working_day','days',scalar='number',checks=("body IN ('0','1','2','3','4','5','6')",)),)),
    Relation('reminder_settings','reminders','one'),Relation('calendar_feed','calendarFeed','one'),
    Relation('publish_site','publishSite','one'),
))
roots=(job,candidate,interview,scorecard,offer,onboarding,settings)
