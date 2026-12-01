import {validateBackup} from '../src/core/transfer.js';
import {validateInterview, validateSlots, normalizeSlots} from '../src/core/interviews.js';
import {validateOffer} from '../src/core/offers.js';
import {exactPay} from '../src/lib/pay.js';
import {isSafeId} from '../src/lib/id.js';

function indexRows(rows, label) {
  const indexed = new Map();
  for (const row of rows) {
    if (typeof row?.id !== 'string' || !isSafeId(row.id) || indexed.has(row.id)) {
      throw new Error('Invalid or repeated ' + label + ' ID.');
    }
    indexed.set(row.id, row);
  }
  return indexed;
}

export function validateProject(project) {
  const errors = validateBackup(project);
  if (errors.length || project.version !== 1) throw new Error(errors[0] || 'Unknown Hiring version.');
  const {jobs, candidates, interviews, scorecards, offers, onboarding} = project.data;
  indexRows(jobs, 'job');
  const people = indexRows(candidates, 'candidate');
  const meetings = indexRows(interviews, 'interview');
  indexRows(scorecards, 'scorecard');
  indexRows(offers, 'offer');
  for (const job of jobs) {
    for (const amount of [job.salaryMin, job.salaryMax]) {
      if (amount != null && !exactPay(amount, job.currency)) throw new Error('Invalid job pay range.');
    }
  }
  for (const collection of [interviews, scorecards, offers]) {
    for (const row of collection) {
      const person = people.get(row.candidateId);
      if (!person || (Object.hasOwn(row, 'jobId') && row.jobId !== person.jobId)) {
        throw new Error('The record refers to an unknown candidate or a different job.');
      }
    }
  }
  for (const interview of interviews) {
    const errors = validateInterview(interview);
    if (errors.length) throw new Error(errors[0]);
    if (interview.status === 'proposed') {
      const slotErrors = validateSlots(interview.slots);
      if (slotErrors.length) throw new Error(slotErrors[0]);
      const [first] = normalizeSlots(interview.slots);
      if (['date','start','end'].some(key => interview[key] !== first[key])) throw new Error('Invalid proposed time.');
    } else if (interview.slots?.length) throw new Error('A scheduled interview still has proposed times.');
  }
  for (const card of scorecards) {
    if (card.interviewId != null && meetings.get(card.interviewId)?.candidateId !== card.candidateId) {
      throw new Error('The scorecard refers to a different interview.');
    }
  }
  for (const offer of offers) {
    const problems = validateOffer(offer);
    if (problems.length) throw new Error(problems[0]);
  }
  for (const [person,plan] of Object.entries(onboarding ?? {})) {
    if (!people.has(person) || !Array.isArray(plan?.tasks)) throw new Error('Invalid onboarding plan.');
    indexRows(plan.tasks, 'onboarding task');
  }
}
