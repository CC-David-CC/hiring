import {createAppProjectStore,mountBinaryStudio} from './binary-studio.mjs';
import {installBusinessRegisters} from './business-books.mjs';
import manifest from './app.json' with {type:'json'};

const projectStore = createAppProjectStore({resource:manifest.id,name:manifest.name,maxBytes:128*1024*1024});

export function mount(host) {
  const studio = mountBinaryStudio(host, {
    name:manifest.name, extension:manifest.extension, openExtensions:[manifest.extension],
    browserSession:true, scopedStorage:true, projectStore,
  });
  if (host.session().public.kind === 'registered') {
    const controller = new AbortController();
    const dispose = studio.dispose;
    studio.dispose = () => { controller.abort(); dispose(); };
    studio.ready.then(async () => {
      const context = await host.storage.workspaceFileContext();
      if (controller.signal.aborted || !context.valid()) return;
      const {installStaffPlacement} = await import('./staff-placement.mjs');
      installStaffPlacement(studio,context,controller.signal,'hiring');
      const {installOnboarding} = await import('./native/onboarding-assignments.mjs');
      await installOnboarding(studio, context, controller.signal);
    }).catch(error => {
      if (!controller.signal.aborted && ![403,404].includes(error.status)) console.warn('Onboarding assignments unavailable.',error.message);
    });
  }
  return installBusinessRegisters(studio, host, 'hiring');
}
