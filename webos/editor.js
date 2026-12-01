import '../src/styles/main.css';
import {el} from '../src/lib/dom.js';
import {createStore} from '../src/core/store.js';
import {createMemoryBackend} from '../src/core/backend.js';
import {validateProject} from './validate.js';
import {buildBackup} from '../src/core/transfer.js';
import {isActive,isHired,stageLabel,stagesFrom} from '../src/core/pipeline.js';
import {openJobEditor} from '../src/ui/editors/job.js';
import {openCandidateEditor} from '../src/ui/editors/candidate.js';
import {openInterviewEditor} from '../src/ui/editors/interview.js';
import {openScorecardEditor} from '../src/ui/editors/scorecard.js';
import {openOfferEditor,openOfferLetter} from '../src/ui/editors/offer.js';
import {renderReports} from '../src/ui/views/reports.js';
import {renderOnboarding} from '../src/ui/views/onboarding.js';
import {toast} from '../src/ui/toast.js';
import {candidateHistory,decideCandidate,decideJob,jobActionLabel,jobHistory} from './decisions.js';

function button(text, action) {
  return el('button',{class:'btn',onClick:action},text);
}

window.mountJsonProject({app:'hiring',version:1,async prepare(doc,session) {
  const backend = createMemoryBackend(), store = createStore(backend);
  await store.init();
  if (doc) {
    try {
      validateProject(doc);
      await store.restoreBackup(doc);
      const files = doc.files ?? {};
      const paths = new Set();
      for (const person of store.state.candidates) {
        for (const item of person.attachments ?? []) {
          const path = 'hiring-data/attachments/'+person.id+'/'+item.id+'-'+item.name;
          if (typeof files[path] !== 'string' || paths.has(path)) throw Error();
          const data = Uint8Array.fromBase64(files[path]);
          if (data.length !== item.size) throw Error();
          await backend.writeFile(path,new Blob([data],{type:item.type}));
          paths.add(path);
        }
      }
      if (Object.keys(files).length !== paths.size) throw Error();
    } catch { throw Error('Invalid Hiring project or attachment.'); }
  }
  let unsubscribe;
  let view = 'pipeline';
  let candidateQuery = '';
  const candidatePages = new Map();
  function navigate(next) {
    view = ['reports','onboarding','archive'].includes(next) ? next : 'pipeline';
    render();
  }
  const ctx = {store,webos:true,ui:{},navigate,refresh:render};
  function render() {
    const {jobs,candidates,settings} = store.state;
    const root=document.querySelector('#app');
    const showRoles=view==='pipeline'||view==='archive';
    const candidatesByJob=new Map();
    const term=candidateQuery.trim().toLowerCase();
    if(showRoles) for(const candidate of candidates) {
      if(term && ![candidate.name,candidate.email].some(value=>value?.toLowerCase().includes(term))) continue;
      if(!candidatesByJob.has(candidate.jobId)) candidatesByJob.set(candidate.jobId,[]);
      candidatesByJob.get(candidate.jobId).push(candidate);
    }
    const roleSections=showRoles?jobs.filter(job=>Boolean(job.archivedAt)===(view==='archive')).map(job=>{
      const writable=job.status!=='closed' && !job.archivedAt;
      const actions=job.archivedAt?['restore']:job.status==='closed'?['reopen','archive']:['close'];
      const people=candidatesByJob.get(job.id)||[];
      const page=Math.min(candidatePages.get(job.id)||0,Math.max(0,Math.ceil(people.length/25)-1));
      const start=page*25;
      const end=Math.min(start+25,people.length);
      const step=(next)=>{candidatePages.set(job.id,next);render();};
      const status=job.archivedAt?'Archived':job.status==='closed'?'Closed':job.status==='draft'?'Draft':'Open';
      return el('section',{class:'card','data-job':job.id},
        el('div',{class:'card-header'},el('div',{},el('h2',{},job.title),el('p',{class:'muted'},status,
          job.location?' · '+job.location:null, job.timeZone?' · '+job.timeZone:null)),writable?button('Edit job',()=>openJobEditor(ctx,job)):null),
        el('div',{class:'card-body'},
          el('div',{class:'input-row'},
            writable?button('New candidate',()=>openCandidateEditor(ctx,null,{jobId:job.id})):null,
            actions.map(action=>button(jobActionLabel(action),()=>decideJob(store,job,action)))),
          jobHistory(job),
          el('p',{class:'candidate-count',role:'status'},people.length?`Showing ${start+1}–${end} of ${people.length} candidates`:'No candidates in this view.'),
          people.slice(start,end).map(person=>renderCandidate(person,settings,writable)),
          people.length>25?el('div',{class:'input-row'},
            el('button',{type:'button',class:'btn',disabled:!page,onClick:()=>step(page-1)},'Previous candidates'),
            el('button',{type:'button',class:'btn',disabled:end>=people.length,onClick:()=>step(page+1)},'Next candidates')):null));
    }):[];
    const search=el('input',{class:'input',type:'search','aria-label':'Find candidates',value:candidateQuery,placeholder:'Name or email'});
    const searchForm=el('form',{class:'input-row',onSubmit(event){
      event.preventDefault();
      candidateQuery=search.value;
      candidatePages.clear();
      render();
    }},search,el('button',{type:'submit',class:'btn'},'Find candidates'));

    function renderCandidate(person,settings,writable) {
      const active=isActive(person);
      const canEdit=writable&&active;
      const label=isHired(person)?'Hired':person.status==='rejected'?'Rejected':person.status==='withdrawn'?'Withdrawn':'Active';
      const stage=canEdit?el('select',{class:'select','aria-label':'Pipeline stage',async onChange(event){
        try {await store.moveStage(person.id,event.target.value);}
        catch(error){event.target.value=person.stage;toast(error.message,'error');}
      }},stagesFrom(settings).map(s=>el('option',{value:s.key,selected:s.key===person.stage},s.label)))
        :el('p',{class:'muted'},stageLabel(person.stage,settings));
      const decisions=canEdit?[
        button('Edit candidate',()=>openCandidateEditor(ctx,person)),
        button('Reject candidate',()=>decideCandidate(store,person,'reject')),
        button('Record withdrawal',()=>decideCandidate(store,person,'withdraw')),
      ]:writable?[
        button('Restore candidate',async()=>{try {await store.restoreCandidate(person.id);}catch(error){toast(error.message,'error');}}),
      ]:[];
      const upload=canEdit?el('input',{type:'file','aria-label':'Attach candidate document',async onChange(){
        const file=upload.files[0];if(!file)return;
        try {await store.addAttachment(person.id,{name:file.name,type:file.type,size:file.size,data:file});}
        catch(error){toast(error.message,'error');}
      }}):null;
      return el('article',{class:'card-body','data-candidate':person.id},el('h3',{},person.name),el('p',{},label),stage,
        el('div',{class:'input-row'},decisions),
        candidateHistory(person,settings),
        el('details',{},el('summary',{},'Interviews, scorecards and offers'),
          canEdit?button('Schedule interview',()=>openInterviewEditor(ctx,null,{candidateId:person.id})):null,
          store.state.interviews.filter(r=>r.candidateId===person.id).map(r=>canEdit
            ?button(r.date||'Proposed times',()=>openInterviewEditor(ctx,r))
            :el('p',{},r.date||'Proposed times',r.timeZone?' · '+r.timeZone:null)),
          canEdit?button('Add scorecard',()=>openScorecardEditor(ctx,{candidate:person})):null,
          store.state.scorecards.filter(r=>r.candidateId===person.id).map(r=>canEdit
            ?button(r.author,()=>openScorecardEditor(ctx,{candidate:person,scorecard:r}))
            :el('p',{},r.author,r.notes?' · '+r.notes:null)),
          canEdit?button('Draft offer',()=>openOfferEditor(ctx,null,{candidateId:person.id})):null,
          store.state.offers.filter(r=>r.candidateId===person.id).map(r=>el('div',{},
            canEdit?button('Edit offer',()=>openOfferEditor(ctx,r)):null,button('View offer letter',()=>openOfferLetter(ctx,r))))),
        upload?el('label',{class:'field'},'Candidate documents',upload):el('h4',{},'Candidate documents'),
        (person.attachments??[]).map(item=>button(item.name,async()=>{
          const blob=await store.readAttachment(person.id,item.id),url=URL.createObjectURL(blob);
          const link=el('a',{href:url,download:item.name});
          document.body.append(link);link.click();link.remove();
          setTimeout(()=>URL.revokeObjectURL(url),1000);
        })));
    }
    root.replaceChildren(el('header',{class:'page-header'},el('div',{},el('h1',{},'Hiring pipeline'),
      el('p',{class:'muted'},session.displayName)),button('New job',()=>{navigate('pipeline');openJobEditor(ctx);})),el('nav',{class:'input-row'},button('Pipeline',()=>navigate('pipeline')),button('Archived jobs',()=>navigate('archive')),button('Reports',()=>navigate('reports')),
      button('Onboarding',()=>navigate('onboarding'))),
      showRoles?searchForm:null,
      ...(view==='reports' ? renderReports(ctx) : view==='onboarding' ? renderOnboarding(ctx) : roleSections));
  }
  return {
    activate(changed){render();unsubscribe=store.subscribe(()=>{changed();render();});},
    dispose(){unsubscribe?.();},
    async snapshot(){
      const doc=structuredClone(buildBackup(store.state)),files={};
      for (const path of backend.filePaths()){
        const blob=await backend.readFile(path);
        files[path]=new Uint8Array(await blob.arrayBuffer()).toBase64();
      }
      return {...doc,files};
    }
  };
}});
