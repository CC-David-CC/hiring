import {toCSV} from '../lib/csv.js';
import {browserTimeZone} from '../lib/zones.js';
import {stageLabel} from './pipeline.js';

export function regionalReportCsv(jobs,candidates,offers,settings,{candidateIds=null}={}) {
  const roles=new Map(jobs.map(job=>[job.id,job]));
  const people=new Map(candidates.map(candidate=>[candidate.id,candidate]));
  const dates=new Map();
  const fields=(job,at)=>{
    const zone=job.timeZone||browserTimeZone()||'UTC';
    if(!dates.has(zone)) dates.set(zone,new Intl.DateTimeFormat('en',{timeZone:zone,
      calendar:'iso8601',numberingSystem:'latn',year:'numeric',month:'2-digit',day:'2-digit'}));
    const instant=new Date(at);
    const local=Number.isFinite(instant.getTime())
      ?Object.fromEntries(dates.get(zone).formatToParts(instant).map(part=>[part.type,part.value])):null;
    return [job.title,job.location,zone,at,local?`${local.year}-${local.month}-${local.day}`:''];
  };
  const rows=[['Record','Role','Location','Role time zone','Recorded timestamp','Role calendar date','Candidate','Stage or offer status','Outcome','Annual offer amount','Offer currency']];
  for(const candidate of candidates) {
    const job=roles.get(candidate.jobId);
    if(job&&(!candidateIds||candidateIds.has(candidate.id))) rows.push(['Candidate',...fields(job,candidate.createdAt),candidate.name,stageLabel(candidate.stage,settings),
      candidate.status==='active'&&candidate.stage==='hired'?'hired':candidate.status,'','']);
  }
  for(const offer of offers) {
    const job=roles.get(offer.jobId);
    const candidate=people.get(offer.candidateId);
    if(job&&candidate) rows.push(['Offer',...fields(job,offer.signedAt||offer.resolvedAt||offer.sentAt||offer.createdAt),
      candidate.name,offer.status,'',offer.salary,offer.currency]);
  }
  return '\ufeff'+toCSV(rows);
}
