# Hiring for WebOS

Track open roles and move candidates through a pipeline. Open **Management → People & Projects → Hiring** to add a job, record a candidate, attach documents, and manage interviews, scorecards, offers, and onboarding.

Save a project in **Hiring** and reopen it from the app’s **Open** list. Signed-in edits commit the hiring records and accepted revision together. **Download** generates an editable `.hiring` backup from PostgreSQL. Import a backup in Hiring or open an existing `.hiring` file in **My files**. Original attachments retain their bytes. Anon projects are temporary within the guest session.

Managers can give existing team members individual onboarding tasks. The assignee sees the task and hire details required to complete it. The manager's full project stays private. [Hiring records and permissions](server/README.md)

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. The JavaScript editor mounts in the WebOS Desktop document host. [Integration and review notes](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/hiring) · [MIT license](LICENSE) · [Third-party notices](public/legal)
