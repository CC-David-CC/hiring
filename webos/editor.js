import '../src/styles/main.css';
import {el} from '../src/lib/dom.js';
import {createStore} from '../src/core/store.js';
import {createMemoryBackend} from '../src/core/backend.js';
import {buildBackup} from '../src/core/transfer.js';
import {stagesFrom} from '../src/core/pipeline.js';
import {openJobEditor} from '../src/ui/editors/job.js';
import {openCandidateEditor} from '../src/ui/editors/candidate.js';
import {openInterviewEditor} from '../src/ui/editors/interview.js';
import {openScorecardEditor} from '../src/ui/editors/scorecard.js';
import {openOfferEditor,openOfferLetter} from '../src/ui/editors/offer.js';
import {renderReports} from '../src/ui/views/reports.js';
import {renderOnboarding} from '../src/ui/views/onboarding.js';
import {toast} from '../src/ui/toast.js';

function button(text, action) {
  return el('button',{class:'btn',onClick:action},text);
}

window.mountJsonProject({app:'hiring',version:1,async prepare(doc,session) {
  const backend = createMemoryBackend(), store = createStore(backend);
  await store.init();
  if (doc) {
    try {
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
  function navigate(next) {
    view = ['reports','onboarding'].includes(next) ? next : 'pipeline';
    render();
  }
  const ctx = {store,ui:{},navigate,refresh:render};
  function render() {
    const {jobs,candidates,settings} = store.state;
    const root=document.querySelector('#app');
    const roleSections=jobs.map(job=>el('section',{class:'card'},
      el('div',{class:'card-header'},el('h2',{},job.title),button('Edit job',()=>openJobEditor(ctx,job))),
      el('div',{class:'card-body'},button('New candidate',()=>openCandidateEditor(ctx,null,{jobId:job.id})),
        candidates.filter(c=>c.jobId===job.id).map(person=>{
          const stage=el('select',{class:'select','aria-label':'Pipeline stage',onChange:e=>store.moveStage(person.id,e.target.value)},
            stagesFrom(settings).map(s=>el('option',{value:s.key,selected:s.key===person.stage},s.label)));
          const upload=el('input',{type:'file','aria-label':'Attach candidate document',async onChange(){
            const file=upload.files[0];if(!file)return;
            try {await store.addAttachment(person.id,{name:file.name,type:file.type,size:file.size,data:file});}
            catch(error){toast(error.message,'error');}
          }});
          return el('article',{class:'card-body'},el('h3',{},person.name),stage,button('Edit candidate',()=>openCandidateEditor(ctx,person)),
            el('details',{},el('summary',{},'Interviews, scorecards and offers'),
              button('Schedule interview',()=>openInterviewEditor(ctx,null,{candidateId:person.id})),
              store.state.interviews.filter(r=>r.candidateId===person.id).map(r=>button(r.date||'Proposed times',()=>openInterviewEditor(ctx,r))),
              button('Add scorecard',()=>openScorecardEditor(ctx,{candidate:person})),
              store.state.scorecards.filter(r=>r.candidateId===person.id).map(r=>button(r.author,()=>openScorecardEditor(ctx,{candidate:person,scorecard:r}))),
              button('Draft offer',()=>openOfferEditor(ctx,null,{candidateId:person.id})),
              store.state.offers.filter(r=>r.candidateId===person.id).map(r=>el('div',{},
                button('Edit offer',()=>openOfferEditor(ctx,r)),button('View offer letter',()=>openOfferLetter(ctx,r))))),
            el('label',{class:'field'},'Candidate documents',upload),
            (person.attachments??[]).map(item=>button(item.name,async()=>{
              const blob=await store.readAttachment(person.id,item.id),url=URL.createObjectURL(blob);
              el('a',{href:url,download:item.name}).click();setTimeout(()=>URL.revokeObjectURL(url),1000);
            })));
        }))));
    root.replaceChildren(el('header',{class:'page-header'},el('div',{},el('h1',{},'Hiring pipeline'),
      el('p',{class:'muted'},session.displayName)),button('New job',()=>openJobEditor(ctx))),el('nav',{class:'input-row'},button('Pipeline',()=>navigate('pipeline')),button('Reports',()=>navigate('reports')),
      button('Onboarding',()=>navigate('onboarding'))),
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
