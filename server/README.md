# Hiring projects in PostgreSQL

WebOS Files authenticates the account, checks the current revision and commits the Hiring facts and accepted edition in one transaction. An accepted edition is identified by owner, file ID and ordinal. An independent personal copy has its own edition sequence even when the project ID and all the bytes match. Runtime readers call `open_native(names,item,ordinal)` through the Files session. The migration owner alone reads the underlying relations directly. The database also checks current Hiring preview enrollment on import and open.

## Keys and reconstruction

| Fact | Determinant and independence |
| --- | --- |
| Opening and candidacy | Within one edition, a job ID determines one opening and a candidate ID determines one candidacy for one opening. Each position in the jobs or candidates array also identifies one row. Several candidates can apply to the same opening. |
| Interviews, offers and scorecards | Within an edition each source ID determines one row and its candidate. The candidate determines the opening. A native record that includes its job ID reconstructs that value through its candidate. A scorecard linked to an interview must belong to that particular candidate. |
| Candidate history, tags and evidence | History position identifies one event even if two events have the same timestamp. Tags and attachments have independent collections. A candidate and attachment ID determine an attachment. The digest points to exact Files content and the file size derives from the payload. |
| Panel and proposed times | Interview and panel position identify one participant. Interview and slot position identify one time option. The employer can list two panel members and two times without making four bookings. Confirmed interviews have a single time and a proposed interview must expose the earliest of at least two distinct options. |
| Rubrics, scoring and guides | A scorecard and dimension key determine a rating. Reviewer answers and the rubric snapshot have independent ordering. A guide has separate sets of applicable interview types, stages and ordered questions. |
| Hiring and onboarding | Edition and candidate determine the onboarding plan. Within a plan both task ID and position are unique. Template jobs, departments and task positions are independent. A completed task belongs to the particular hire and its plan. |
| Project and local settings | The authenticated project edition determines its settings. Stages, working days, templates and retired-stage labels are stored independently. Published-site and calendar metadata are inert local project values. |

Each table stores the single-valued native attributes for its row. A named child collection has its own relation and foreign key. The native shape retains empty collections, explicit nulls and omitted fields so they can be reconstructed exactly. Every capture compares the SQL export with the input before accepting the file. Original bytes and embedded document payloads use server-computed digests. Whole-minor-unit amounts use the file currency and must round-trip through the browser's numerical representation.

The domain declarations are in `schema/model.py`. Run `python3 -B server/schema/generate.py` from this checkout to regenerate the deterministic first migration. Apply the migrations in filename order through the host release process. The second migration binds the reader and revision checks to the existing Files service. The private SQL test uses the actual restricted Files role, the two receiving-clerk ZIP members and independent relational checks. It rolls back all test writes.

## Assigned onboarding tasks

A manager assigns a task from a specific saved edition to an existing worker in the same WebOS business. Each assignment has an opaque identifier and points to one immutable task row. That row identifies the original candidate, onboarding checklist, project and revision. The assignment references the existing team command grant. Removing the grant or the membership retires the assignment. Reassignment checks the previously displayed assignment identifier.

A separate completion fact pairs the assignment identifier and the actual task row at the time of completion with one accepted Files revision. All three are candidate keys. The revision supplies the actor, timestamp and byte digest. Keeping completed receipts independent of active assignments preserves the audit record across reassignment or revocation. Joining on the exact task row preserves which task a worker completed when several candidates or businesses have the same task labels. A project grant by itself exposes no Hiring document.

The worker sees the assigned person's name, role, task title, category, completion state and accepted revision. Completing the task changes one Boolean in the current native document. The Files capture checks the digest against that exact change. An unchanged assignment can return the original receipt on retry even after other edits. A removed or reopened task requires a fresh assignment. The private PostgreSQL test compares the entire reconstructed document and exercises a second business with colliding native identifiers.

Migration 004 registers `.hiring` with the WebOS generated Files codec. Manager saves and assigned worker completions validate the same reconstructed native document before Files accepts the revision. The Files download uses that edition's normalized facts, and earlier byte-backed editions remain available with their original checksum. Uploaded candidate attachments retain their original bytes. Worker completion uses the same existing granted command and receipt, and the worker cannot supply or read the owner's project contents.
