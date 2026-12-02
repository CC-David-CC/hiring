function element(tag, text) {
  const node = document.createElement(tag);
  if (text != null) node.textContent = text;
  return node;
}

function button(text) {
  const node = element('button', text);
  node.type = 'button';
  return node;
}

function select(label, choices) {
  const field = element('label', label+' ');
  const control = element('select');
  for (const [value, text] of choices) {
    const option = element('option', text);
    option.value = value;
    control.append(option);
  }
  field.append(control);
  return {field, control};
}

export function installOnboarding(studio, context, signal) {
  const launcher = button('Onboarding assignments');
  studio.element.querySelector('.binary-studio-tools').append(launcher);
  launcher.addEventListener('click', open, {signal});

  function open() {
    const dialog = element('dialog');
    dialog.setAttribute('aria-label', 'Onboarding assignments');
    dialog.style.cssText = 'width:min(38rem,90vw);max-height:85dvh;overflow:auto;overflow-wrap:anywhere';
    const content = element('section'), status = element('p'), close = button('Close'), refresh = button('Refresh');
    status.setAttribute('role', 'status');
    dialog.append(element('h2','Onboarding assignments'),content,status,refresh,close);
    studio.element.append(dialog);
    dialog.showModal();
    const dismiss = () => dialog.close();
    close.onclick = dismiss;
    signal.addEventListener('abort', dismiss, {once:true});
    dialog.addEventListener('close', () => {
      signal.removeEventListener('abort', dismiss);
      dialog.remove();
      launcher.focus();
    }, {once:true});

    async function command(op, fields = {}) {
      function active() {
        if (!dialog.open || !context.valid() || signal.aborted) throw new DOMException('Session ended','AbortError');
      }
      active();
      const result = await context.files.request(op, {resource:'hiring', ...fields});
      active();
      return result;
    }

    let busy = false, businessId = '';
    async function run(work) {
      if (busy) return;
      busy = true;
      content.inert = true;
      refresh.disabled = true;
      status.textContent = '';
      try { await work(); }
      catch (error) {
        if (dialog.open && error.name !== 'AbortError') {
          status.textContent = error.status === 409 ? 'The task or assignment changed. Reopen the saved project and review the current task.'
            : error.status === 403 ? 'This account does not have access to this task or business.' : error.message;
        }
      } finally {
        busy = false;
        content.inert = false;
        refresh.disabled = false;
      }
    }

    function saved() {
      const file = studio.inspect();
      if (file.dirty || !file.acceptedRevision) return null;
      if (file.project) return {project:file.project, revision:file.acceptedRevision};
      return file.path ? {path:file.path, revision:file.acceptedRevision} : null;
    }

    function workerTask(task) {
      const section = element('section');
      section.append(element('h3',task.title),element('p',[task.person,task.role,task.category].filter(Boolean).join(' · ')));
      if (task.done) section.append(element('p','Completed'));
      else {
        const finish = button('Mark complete');
        finish.onclick = () => run(async () => {
          const accepted = await command('onboarding-complete', {business:task.business,assignment:task.assignment,revision:task.revision});
          await render();
          status.textContent = 'Completion saved at revision '+accepted.acceptedRevision+'.';
        });
        section.append(finish);
      }
      return section;
    }

    async function manage() {
      const file = saved();
      if (!file) {
        content.append(element('p','Save or open a Hiring project to assign its onboarding tasks.'));
        return;
      }
      const scope = {business:businessId,...file};
      const options = await command('onboarding-options', scope);
      if (!options.tasks.length) {
        content.append(element('p','This project has no eligible onboarding tasks.'));
        return;
      }
      const choice = select('Onboarding task', options.tasks.map((t,i) => [String(i),t.person+' · '+t.title]));
      const details = element('section');
      function showTask() {
        const task = options.tasks[Number(choice.control.value)];
        const worker = options.workers.find(w => w.id === task.worker);
        details.replaceChildren(element('p',(task.done ? 'Completed' : 'Open')+' · '+(worker?.name || 'Unassigned')));
        function current() {
          const now = saved();
          if (!now || now.project !== file.project || now.path !== file.path || now.revision !== file.revision) {
            throw Error('Reopen this saved Hiring project and refresh the task list.');
          }
        }
        if (!task.done && options.workers.length) {
          const to = select('Worker',options.workers.map(w => [w.id,w.name]));
          if (worker) to.control.value = worker.id;
          const assign = button('Assign task');
          assign.onclick = () => run(async () => {
            current();
            await command('onboarding-assign', {...scope,candidate:task.candidate,task:task.task,worker:to.control.value,previous:task.assignment});
            await render(); status.textContent = 'Task assigned.';
          });
          details.append(to.field,assign);
        } else if (!task.done) details.append(element('p','No enrolled workers in this business.'));
        if (task.assignment) {
          const remove = button('Remove assignment');
          remove.onclick = () => run(async () => {
            current();
            await command('onboarding-remove',{business:businessId,assignment:task.assignment});
            await render(); status.textContent = 'Assignment removed.';
          });
          details.append(remove);
        }
      }
      choice.control.onchange = showTask;
      content.append(choice.field,details);
      showTask();
    }

    async function render() {
      const {businesses,tasks} = await command('onboarding-list');
      content.replaceChildren();
      if (!businesses.length) { content.append(element('p','This account has no team memberships.')); return; }
      const business = select('Business',businesses.map(b => [b.id,b.name]));
      if (businesses.some(b => b.id === businessId)) business.control.value = businessId;
      businessId = business.control.value;
      business.control.onchange = () => run(async () => { businessId = business.control.value; await render(); });
      content.append(business.field);
      if (businesses.find(b => b.id === businessId).role === 'manager') await manage();
      else {
        const mine = tasks.filter(t => t.business === businessId);
        if (!mine.length) content.append(element('p','No onboarding tasks are assigned to you.'));
        for (const task of mine) content.append(workerTask(task));
      }
    }
    refresh.onclick = () => run(render);
    run(render);
  }
}
