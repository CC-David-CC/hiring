import {el} from '../src/lib/dom.js';
import {openModal} from '../src/ui/modal.js';
import {toast} from '../src/ui/toast.js';
import {field} from '../src/ui/components.js';
import {stageLabel} from '../src/core/pipeline.js';

const jobLabels = { close:'Job closed', reopen:'Job reopened', archive:'Job archived', restore:'Job restored' };
const jobActions = { close:'Close job', reopen:'Reopen job', archive:'Archive job', restore:'Restore job' };

function decide({ title, confirm, run }) {
  const reason = el('input',{class:'input',maxlength:500,'aria-label':'Decision reason'});
  const error = el('p',{class:'form-error',role:'alert',hidden:true});
  const save = el('button',{class:'btn btn-primary',type:'button',async onClick(){
    save.disabled=true;
    try {
      if(!reason.value.trim()) throw Error('Enter a decision reason.');
      await run(reason.value.trim());
      modal.close();
    } catch(cause) {
      error.textContent=cause.message;
      error.hidden=false;
      save.disabled=false;
    }
  }},confirm);
  const modal = openModal({title,content:[field('Decision reason',reason),error],
    footer:[el('button',{class:'btn',type:'button',onClick:()=>modal.close()},'Cancel'),save]});
}

export function decideJob(store, job, action) {
  decide({ title:jobActions[action], confirm:jobActions[action], async run(reason) {
    await store.decideJob(job.id,action,reason);
    toast(jobLabels[action]);
  }});
}

export const jobActionLabel = action => jobActions[action];

export function decideCandidate(store, candidate, action) {
  const label = action==='reject'?'Reject candidate':'Record withdrawal';
  decide({ title:label,confirm:label, async run(reason) {
    await store.rejectCandidate(candidate.id,{reason,withdrawn:action==='withdraw'});
    toast(action==='reject'?'Candidate rejected':'Candidate withdrawn');
  }});
}

export function jobHistory(job) {
  return el('details',{},el('summary',{},'Job decisions'), job.decisions?.length
    ? el('ol',{},job.decisions.toReversed().map(entry=>el('li',{},jobLabels[entry.action], ' · ', entry.at, ' · ', entry.reason)))
    : el('p',{class:'muted'},'No job decisions recorded.'));
}

function candidateEvent(event,settings) {
  if(event.type==='created')return 'Added at '+stageLabel(event.stage,settings);
  if(event.type==='stage')return stageLabel(event.from,settings)+' → '+stageLabel(event.to,settings);
  if(event.type==='rejected')return 'Rejected';
  if(event.type==='withdrawn')return 'Withdrawn';
  if(event.type==='restored')return 'Restored to pipeline';
  return event.type ? event.type[0].toUpperCase()+event.type.slice(1) : 'Decision updated';
}

export function candidateHistory(candidate,settings) {
  return el('details',{},el('summary',{},'Candidate decisions'),
    el('ol',{},(candidate.history || []).toReversed().map(event=>el('li',{},
      candidateEvent(event,settings),' · ',event.at,event.reason?' · '+event.reason:null))));
}
