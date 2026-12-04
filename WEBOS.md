# Hiring on WebOS

This checkout imports src/hiring and the root LICENSE from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e. It retains the dependency lock and distributes the Lucide notices in public/legal. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000, and npm run build. The parent assembles dist with scripts/build_browser_project.mjs and the hiring-site viewer option.

The Office launcher and .hiring Files route load webos/index.mjs. The iframe uses the upstream job and candidate editors, pipeline stages, store and backup validator. The WebOS viewer's scoped-editor-storage.js supplies mountJsonProject, which tracks dirty snapshots and prepares a replacement model before activating it. Files owns the named document, accepted revision and account or temporary guest scope. The version 1 Hiring backup contains jobs, candidates, stage history and related upstream collections. A files map embeds the exact candidate attachment bytes and is checked against attachment paths and declared sizes on import. The pipeline starts empty.

The hosted workflow covers candidate intake, job editing, stages and candidate documents. Public recruitment sites, applicant links, calendar feeds, email and external signing are separate service candidates. The pipeline also opens the upstream interview scheduler, scorecards, draft offers and letter preview. Reports and onboarding run locally.

## Physical phone replay

1. In a disposable account open Management → People & Projects → Hiring, choose New job, enter a title and create it. Add a candidate, then choose Screening in Pipeline stage. Attach a test document.
2. Save a project in Hiring. Close the window, sign in again and open it from Hiring. Check the title, candidate, stage and attachment. Change the stage to Interview and save.
3. Open the same saved project in two windows. Save a change in one window and attempt a competing save in the other. Save the pending edit as another project. Reopen both and compare the two edits. Download one as `.hiring` and open it through My files.
4. In a new Anon tab create a job and save it to temporary Files. Reopen in the same tab. Open a fresh guest session and check the file and account files are absent.

Review candidates in the pipeline. Record a hire by moving to Hired, or use Reject candidate or Record withdrawal with a reason. The candidate decision history and local documents stay accessible after the outcome. Close a job once its active candidates are hired or have a recorded decision. Closed jobs can be reopened or archived. The archive keeps role decisions, candidate outcomes and attachments. Restore returns an archived job to Closed so that reopening remains a separate decision.

## Multi-location review

Set the role location, time zone and currency when creating a job. Local interview and offer editors default to the role’s time zone and currency. Reports can be filtered by location, role and rolling period. The CSV includes the role’s calendar date and the amount and original currency of each offer. Find candidates by name or email, or use the paged candidate list. To replay on a phone, create Tokyo and Los Angeles roles, book an interview and draft an offer at each site, record outcomes, and archive a closed role. Save and reopen through My files, restore the archived role to Closed, and explicitly reopen it if hiring resumes.

The registered Files reader stores accepted Hiring revisions in PostgreSQL. WebOS supplies the account session and the latest accepted revision. The hosted editor retains local interview scheduling, offer letters, attachments and onboarding. The build receipt comes from the host's existing `scripts/build_browser_project.mjs`, which runs the independent npm build and records the Git tree, dependency lock and asset hashes. [Database schema and revision contract](server/README.md)
