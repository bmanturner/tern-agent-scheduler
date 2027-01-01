# Changelog

User-facing changes per release. Update with `tern plugin install github.com/bmanturner/tern-agent-scheduler --force`.

## 0.21.0 (2027-01-01)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update. Older versions ignore the new request kinds (`script_list`, `script_pause`, `script_resume`, `script_run_now`, `script_info`): they delete the file without a reply. A job with its own runs session opens its runs in the Settings session on 0.20.0 and earlier, and a job paused by a script shows there as paused, which **Resume** undoes.

### Added

- **Runs session** in the job form: the Tern session a job's runs open in, instead of the one in Settings. Runs open there even when Settings places runs in background tabs. The job's details show it. `script_create` (with the reply), job files, Carly and **Change a job…** can set it as `session`.
- `script_create` requests can set `notify` to `off` so Agent Scheduler sends no notifications about the job's runs (failed, paused after failures, waiting for you, results), for a tool that raises its own; `issues` is the default. The reply includes it, and the job's details say when it's off.
- Scripts control the jobs they made, by their `source`: `script_list` lists jobs with their state, `script_pause` pauses them (optionally stopping their runs in progress), `script_resume` resumes only what that source paused, and `script_run_now` starts a run and answers with its id. See docs/script-api.md.
- `script_info` answers with this version and every request kind and field it accepts, so a tool can check before relying on one.

### Changed

- A job a script paused shows **Paused by** `<source>` in the manager; **Resume** resumes it as any paused job.

## 0.20.0 (2027-01-01)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update. A job with extensions shows as needing fixing in 0.19.0 and earlier, so it never runs without them after a downgrade. Older versions ignore `script_runs` requests: they delete the file without a reply.

### Added

- Jobs can load omp extensions: a `script_create` request (or a job file) can list up to 8 with `extensions` (full paths to a file or folder), and each run starts omp with `-e <path>` for each, on top of the extensions omp finds itself, also when the job doesn't trust its folder. **Open run** and Tern's reopen keep them, the job's details list them under Agent, and the form keeps them when you edit or copy the job. A run whose extension is gone is blocked with the reason. The reply includes `extensions`.
- `script_runs` requests read a job's runs, by `job_id` or by the `source` that made the jobs, optionally `since` a time and up to a `limit`: each run's state and reason, times, cost, summary, and its omp `session_id` and session file, newest first. See docs/script-api.md.

## 0.19.0 (2027-01-01)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update. A job with an omp profile shows as needing fixing in 0.18.3 and earlier, so it never runs under the wrong profile after a downgrade.

### Added

- **Profile** in the job form: each job can run under one of your omp profiles (`~/.omp/profiles/<name>`), with that profile's logins, settings and roles. The role list, the **Ask an AI** check and your `APPEND_SYSTEM.md` follow the profile, and the job's details show it. Carly and **Change a job… › Change role** (`work @smol`) can set it too. A job whose profile is removed is blocked with the reason until you pick another.
- `script_create` requests can set `profile`, `approval` (no looser than your default approval) and `overlap` (`skip`, `queue` or `parallel`); the reply includes `profile` and `overlap`. Job files accept the same fields.

### Changed

- A role missing from a job's omp profile is reported with the profile's name.

## 0.18.3 (2027-01-01)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update.

### Changed

- Limits count every run of the day or week, including runs already dropped from history, so a run or spend limit can be reached sooner.
- A one-shot waits through **Pause all** and for a free slot instead of being used up. When it can run again, its **Missed runs** setting decides whether it still runs.
- The finished-tab limit and **After the run: Close** leave a tab open while you can see it, while its agent is working or waiting for you, or for 30 minutes after you last wrote in it. A tab you moved to a conversation outside the run's session folder is left alone.
- A deleted job's files are removed once no tab shows its chat, instead of 11 seconds after the delete.
- An answer you interrupt with Esc is no longer the run's result: the run fails with "Interrupted by user", as it already did when Esc came before any text.

### Fixed

- With no manager open, running jobs' session files are no longer re-read every 15 seconds.
- Reading roles in many folders no longer stops every job: the role cache drops folders not used in the last 30 minutes, then the oldest, and a cache that can't be saved never counts as an unwritable data folder.
- A run dropped from a job's history no longer comes back when its tab is closed.
- While Tern's state can't be read, Agent Scheduler asks again every 15 seconds instead of every 2.
- With no current state from Tern for a run, its answer ends it after a minute with nothing new instead of 15 seconds, so omp going on after a second look is no longer cut off.
- With no current state from Tern for a run, a run is no longer recorded as failed while omp retries a failed model request, or as finished just before omp answers a background job's result or another message it was sent. It waits up to three minutes for omp to go on.
- If you reply in a run's tab to its answer before Agent Scheduler has recorded it, the run keeps its own answer, cost and end time; your chat no longer replaces them.
- A one-shot whose run couldn't be recorded (data folder full) stays due and runs once it can, instead of turning itself off.
- A one-shot given a new time while its run waited for a slot runs once, at the new time.
- A job outside its hours or over its limits is skipped without starting omp or checking its folder.
- A run that waited to start uses the job as it is when it starts (approval, prompt, folder, role and limits), and checks its hours and limits again after a long wait.
- A run claimed just before Tern stopped is picked up again on the next start instead of being stuck as scheduled.
- Picking a one-shot's time again with the same words ("tomorrow 09:00") schedules it again; so does Carly or the palette on a finished one-shot.
- **Run anyway?** no longer opens after you've moved on; the reason appears in the status line instead.
- A finished run tab Tern couldn't close is no longer recorded as closed: a later try closes it, and the tab limit no longer closes a newer tab in its place.
- A finished run tab you can see beside the focused pane in a split is no longer closed by the tab limit or **After the run: Close**.
- A reload right after deleting a job no longer leaves its runs in **Recent** and its files on disk.
- **Open run** on a finished run whose tab has outlived its agent's own limit (the run's time limit plus a day) reopens the chat in a new tab instead of showing an agent that no longer answers.

Thanks to @LeuciRemi for these fixes (#6).

## 0.18.2 (2026-12-31)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update, and nothing changes in how it works: the code that runs jobs and the job form were reorganised into smaller modules.

## 0.18.1 (2026-12-31)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update.

### Fixed

- Moving the selection with the keyboard (`G`, `j`/`k`, `a`) now scrolls the manager to the selected row; before, it could select a row out of sight, with Delete or Resume offered for it.
- With **Pause all** on, job details now say **Ⅱ Paused (all jobs) · would run …** (or **events are skipped** for an event job) instead of "Active · next …".
- A folded results row no longer shows "finished" for a job whose newest run failed: it shows the failure and quotes the earlier summary as "latest before the failure".
- In Recent runs, a run started by an event shows **(event)** after its time and keeps its summary before the model; what started it moves to the expanded run card.
- On a new job, the suggested `weekdays 09:00` schedule is shown selected, so typing replaces it. Typing an event such as "when npm test fails" there now works, as 0.18.0 promised.

## 0.18.0 (2026-12-31)

Built and tested on Tern 1.0.8 and omp 19.9.1. Event jobs can't run on older versions of Agent Scheduler: 0.12.4 and later show them as needing fixing, and so does 0.12.3. Update Agent Scheduler on your other computers before giving their jobs event triggers; Quick add, the palette and Carly refuse an event trigger for a host older than 0.18.0 and say so.

### Added

- **On event:** **When** in the job form is now **Schedule** or **On event**. An event job runs each time another job's run fails, finishes or reports something; a command matching a pattern such as `npm test` or `pytest*` fails, succeeds or either in a terminal, optionally only one that took at least a few minutes; or an agent in a pane finishes, or has been waiting for you for a minute. **Where** limits it to the job's folder and the folders below it (default) or lets it react anywhere on the computer. The form shows the trigger as a sentence: "When `npm test` fails in ~/app", "After nightly-tests fails".
- **Guard rails for events:** a run starts about 30 seconds after the event, and events in those 30 seconds join it; after a run starts, more events are skipped for 5 minutes. Pause, Pause all, Only when and the running-jobs limit apply as for scheduled runs. Commands and agents in Agent Scheduler's own run tabs never trigger a job, a job can't follow itself, a loop of jobs following each other is refused when you save, and a chain stops after three jobs. Events that happen while Tern isn't running are lost, and command events need Tern's shell integration.
- **The run knows what happened:** its `trigger.md` holds the event's facts (the command line, exit status and duration; the agent's outcome and pane title; or the other job's outcome and summary), fenced as untrusted data, and never any pane output. An **Ask an AI** condition is told which event started the run.
- **Event jobs in the manager:** they wait under **Next runs** with their sentence where a countdown would go and the new state word **waiting for event**. Their details show the **Last event** that started a run and the **Last skipped** one, with why (cooldown, limit reached, Only when said no, paused, too many jobs in a chain), and a run an event started says so: "started by: `npm test` failed in pane 3, 14:02".
- **Type an event:** `when npm test fails`, `when an agent finishes here` or `after nightly-tests fails` works in the form's **Schedule** field (which switches to On event), in **Quick add…** (`when npm test fails: find the cause`) and in Carly's `when`.
- **New job from this pane's command…** in the palette opens the New job form for a job that runs when the focused pane's last command finishes again, in that pane's folder.
- **Carly, `script_create` and job files** take an optional `on` field for the trigger; Carly can also switch a job between a schedule and an event (`on = false` goes back to `when`). A `script_create` reply for an event job gives its sentence as `when`, `on its event` as `next`, and the trigger as `on`.

### Changed

- **Change a job…** offers **Change trigger** for an event job, which opens its Edit form; typing an event as a job's new schedule opens the Edit form with it filled in.
- **Carly** is told to give a job an event trigger rather than set up her own watch that runs it.
- **Widget card:** event jobs have no next run, so **Next up** lists only timed runs.
- **Job form:** the **Schedule** field's placeholder reads "weekdays 9am or when npm test fails", and typing an event there says "An event, not a schedule: Enter turns When to On event."

### Fixed

- Typing quickly into the job form, straight onto a field or right after Enter, could drop a character while the field took the focus.

## 0.17.0 (2026-12-31)

Built and tested on Tern 1.0.8 and omp 19.9.1. Nothing to do when you update. Turning on result notifications for a job on another computer needs Agent Scheduler 0.17.0 there; the palette and Carly say so.

### Added

- **Notify me when it has something to report:** a new job setting, in the job form's new **Results** group next to Quiet when nothing to report. A finished run sends a notification with its summary; click it to open the run, and it goes away once you've seen the run. With Quiet on, only runs that report something notify you, so a cheap **Your own check** condition plus these two settings gives a job that stays silent until something happens. With Quiet off, the row reads **Notify me after every finished run**. Also in **Change a job…** (Notify me of results), Carly and `script_create` (`notify_results`).
- **Header button "⚠ N needs you"** jumps to the next run waiting for you, like `a`.

### Changed

- **What needs attention comes first:** failures lead the new results at any count, and the manager opens on a run that needs you, else the newest failure, else the newest result.
- **Pause all is visible everywhere:** the header reads **All jobs paused**, a pinned line offers **Resume all**, and the next runs become **Paused: would run next** without countdowns.
- **A smaller dock:** Open, Run now, Edit, Pause and **More ▾** (Duplicate, Check conditions, Open prompt file, Delete); the manager's own actions sit behind **…**. On phones the dock is Open, Run now and More, and results wrap to two lines so their outcome stays visible. Every key works as before.
- **Delete is clearer:** the armed button reads **Delete *job*?**, and from a result or run row it says that the whole job goes, not just that run.
- **One set of state words** across the manager, the widget and the palette: needs you, running, queued, finished, quiet, failed, timed out, blocked, skipped, missed, stopped, paused, needs fixing.
- **Job details** show one line of totals ("5 runs · 4 finished · 1 failed") instead of tiles, list a run in progress on its own line with **Open run**, and keep "Latest result" for runs that ended.
- **Runs waiting for you** show their whole question, wrapped, at every width.
- **New results keep their edge** until you've selected them and moved on, or until you leave the manager after using it, instead of fading after three seconds.
- **Actions you take in the manager** report on its notice line instead of a toast.
- **Quick add** names the approval the job gets, and a Hands-off job's message says it runs commands and edits files as you. The placeholder names the default approval.
- **Widget card:** Run now takes two clicks (**Run now?**), rows use the shared state words, skipped bars are muted, and a job's strip appears once it has 5 runs.
- **Job form:** New job opens on Name without covering the page (start typing to edit), ↑↓ move out of a one-line edit, the footer shows only keys nothing else shows, and on phones the button reads **Save & run**.
- **Stop confirmation** accepts the Stop key (`x`) as well as `y` and Enter.
- **Clearer messages:** a job with an unreadable schedule quotes it ("“every other friday 5pm” isn't a schedule Agent Scheduler can read."), Quiet's hint no longer mentions `RESULT: [quiet]`, wording says "agent" except where it's really omp's setting, and dates read "Fri 1 Jan".
- **Settings** has no one-item sidebar, and its title fits on one line.
- **A manager key you moved or removed** in Settings › Keyboard no longer also works under its old key in a desktop window.
- **Contrast:** detail text on a selected row is darker, and with Increase Contrast the selection is a ring without a tint.

### Fixed

- The armed Delete on a result or run row kept its old label.
- Widget card: **Stop** no longer wraps onto its own line.

## 0.16.0 (2026-12-31)

Built and tested on Tern 1.0.8 and omp 19.9.1. Jobs that use the new spend cap or ignore their folder's omp settings can't run on older versions of Agent Scheduler: 0.12.4 and later show them as needing fixing, and so does 0.12.3. Update Agent Scheduler on your other computers before giving their jobs these settings.

### Added

- **Spend cap per job:** "Stop after spending $X" in the job's Safety settings. When a run reaches it, omp stops sending requests and the run is recorded as "Stopped at its $X spend cap". The request in flight can go past the cap. A capped stop doesn't count toward pausing a job after repeated failures, and **Open run** reopens it without the cap. Needs omp 18.13.0 or later.
- **Ignore this folder's omp settings** per job: the run ignores the folder's omp configuration, prompts, `.env` and code, and its AI check does too. Use it for folders you don't control. Needs omp 19.8.15 or later.
- **Palette commands:** Recent runs…, Open a job…, Pause or resume a job…, Stop a run… and Quick add…. Quick add takes one line such as `weekdays 9am: review open PRs` and adds the job in the focused pane's folder.
- **The manager's keys are Tern commands:** they're listed in Settings › Keyboard, where you can bind them to other keys, and the manager's buttons, menus and help show the keys you've bound.
- **Job files:** a `*.agent-job.json` file (the fields a script can send) opens as a filled-in New job form with **Open With › Agent Scheduler** in the Files pane, `tern open` or the system's Open With. Nothing is saved until you save it.
- **Links to jobs and runs:** Carly's answers and script replies include a link that opens the job or run, on the right computer. Links only open things; they never run anything.
- **Carly** can list a job's recent runs, open a new job as a draft for you to review instead of saving it, and set a spend cap or ignore a folder's omp settings. She's told to use her own watches to run a job when an agent finishes.
- Scripts can send `max_cost` and `untrusted_project` with `script_create`, and the reply has a `link`.

### Changed

- **AI checks** use omp's structured answers with omp 19.5.1 or later: the check gets only omp's read, grep and glob tools, with no web pages, MCP servers or extensions.
- New jobs no longer offer the `widget`, `tiny` and `memory` roles. Jobs that already use one keep it.
- Settings › Setup flags an omp too old for a job's settings and names the job; that job is blocked with "Needs omp X or later" instead of starting.

### Fixed

- Your `APPEND_SYSTEM.md` (the folder's, else your own) applies to scheduled runs again. The run instructions used to replace it.
- **Ask an AI** checks no longer time out after 60 s without an answer. omp was waiting for input that never came, so these checks blocked their runs and, three in a row, paused the job.
- The job form's "If your Mac was asleep" row is now **Missed runs**, and the Settings row is **Catch up missed runs within**. Tern showed "Mac" in lowercase in those labels.

## 0.15.0 (2026-12-31)

Built and tested on Tern 1.0.8. **Requires Tern 1.0.8 or later: update Tern first.** Tern 1.0.8 and later refuse to load this version on an older Tern and keep the copy you have. Tern 1.0.7 and older can't read that requirement and fail to load Agent Scheduler, so no jobs run until you update Tern.

### Added

- **Text fields edit like the rest of Tern:** click to place the caret, select, copy and cut, delete by word, move across wrapped lines, and undo. On phones, autocorrect and dictation work. With Tern's native composer editing turned off, the keys work as before.
- A field being edited has **Done** and **Revert** buttons, so you can finish or undo an edit without a keyboard.
- **Right-click a job, result or run** (or long-press on a touch screen) for its actions: Run now, Edit, Pause, Open run, Stop run and the rest.
- **The widget card** groups runs under Needs you, Running, Next up and Recent. Each running run shows how much of its time limit it has used, each recent job shows its last results as a strip, and clicking a row opens the job or run.
- A run due within the hour counts down live, and the manager's other times stay current.
- Looking at a run's tab in Tern, which clears its unread mark, marks the run seen in Agent Scheduler and takes back its notification. A run that still needs you keeps needing you. This covers runs on this computer; runs on other attached hosts are marked seen on their own computer.

### Changed

- **Settings is a full page** in the manager, with the same settings in the same order. `esc` or **Close** goes back.
- The manager fits narrow windows, phones and the web tab, and follows Tern's colours and **Increase Contrast** setting.
- Request files in Agent Scheduler's data folder are only for scripts (`script_create`). Any other kind left by an older version is deleted without being applied.

### Fixed

- A remote host's failures are announced here even when its clock differs from this computer's.
- Setup problems are listed one per line, and a few labels in the manager no longer run together or get cut off.
- A script polling for its reply never reads a half-written file.
- New runs, check scripts and **Open prompt file** wait until their files are on disk before starting.
- Undoing a prompt change that failed to save restores the previous prompt instead of keeping the new one.

## 0.14.0 (2026-12-30)

Built and tested on Tern 1.0.7. **Update Agent Scheduler on your other computers too:** windows see and act on a remote host's jobs only when that host runs 0.14 or later; older hosts show as out of date.

### Added

- **Every attached host in one place.** Notifications, the palette's job pickers and Carly cover every remote host you've attached in Tern that runs Agent Scheduler, naming the host ("nightly on devbox failed"). Each host still keeps its own jobs.
- **Agent Scheduler: Change a job…** in the palette pauses or resumes a job, renames it, or changes its schedule, role or quiet setting. Anything else opens the job in the manager with the change filled in, for you to save.
- **Carly can change jobs**, on any attached host: name, schedule, role, quiet results and pausing apply at once; approval mode, prompt, folder and conditions open the manager with the change filled in. Her job tools take an optional host.

### Changed

- Run now, pause, resume, stop and the other palette, widget and Carly actions apply at once and say what happened, such as "A run is already in progress.", instead of "Queued".
- Carly prompts can be as long as the manager allows.

### Fixed

- Clicking a remote host's Agent Scheduler widget opened that host's run that needs you, not this computer's.
- Saving a job in the manager writes only the fields you changed, so a change made meanwhile from the palette or Carly isn't undone; the save says when that happened.

## 0.13.0 (2026-12-30)

Built and tested on Tern 1.0.7.

### Added

- **Runs that need you are noticed with no Tern window open.** Agent Scheduler now follows Tern's own record of what each run is doing, so a run waiting for your approval is noticed, and a finished run is recorded within a second or two instead of up to 45 seconds later.
- A run that needs you says what it's waiting for, such as "Approve bash: git push", in the manager and in its notification.
- **Notifications come from Tern.** Clicking one opens the run's tab, or resumes the run if its tab is gone, and a notification is taken back once the run stops waiting or you've seen the failure. Tern's own **Needs attention** setting covers runs waiting for your approval, so you aren't told twice.
- **Settings › Limits › Keep awake during runs:** Off, While plugged in or Always. It keeps the computer awake while a run is in progress. New installs start with While plugged in; if you've used Agent Scheduler before, it stays off until you turn it on.
- **Settings › Setup › Runs after a restart** says whether jobs run after a restart before you open Tern, and how to turn on Tern's **Start at login** so they do.

### Changed

- **Agent Scheduler keeps Tern's session service running while it's installed**, so jobs keep running after you close every window. Tern's service no longer stops on its own while Agent Scheduler is installed.
- Scheduled runs start within about 2 seconds of their time, instead of up to 15 seconds late.
- Agent Scheduler does much less work in the background: it rewrites its status file only when something changed, and checks Tern's state once a minute while runs are in progress instead of every 15 seconds.
- Palette commands and the status segment are ready as soon as a window opens.
- On omp 19.4.2 and later, each run's conversation file is named after the run, so Agent Scheduler always reads the right one.

### Fixed

- A run whose tab disappeared while Tern was restarting is recorded as interrupted, not as closed by you.
- A script or AI check still running when Tern updated itself is stopped instead of running on.
- Scheduled runs no longer pay for omp's predictions of your next message, which nobody types into a scheduled run.

## 0.12.4 (2026-12-30)

Built and tested on Tern 1.0.7. **Update Tern to 1.0.7:** on an older Tern, Settings › Setup flags the Tern version. **On a PC keyboard** (Linux, or macOS with Tern's PC shortcuts), Tern's own shortcuts take all of Agent Scheduler's: bind your own in Settings › Keyboard.

### Fixed

- **Security:** runs set to "Ask before commands" or "Ask for everything" could run commands without asking when the job's folder, or your global omp settings, had bash pattern rules or allowed tools such as `debug`. Scheduled runs in those modes now ignore bash pattern rules and the folder's tool allowances, and ask.
- **Security:** an `@path` in a commit message, a check's output, a job's name or an image name made omp read that file and send it to the model, whatever the approval mode. Agent Scheduler now writes those as `＠`, so omp reads nothing. Your own prompt's `@` mentions work as before.
- Runs open as tabs in one **Scheduled runs** session again. On Tern 1.0.6 and later, naming the first run's tab renamed the session too, so every run opened a session of its own.
- After Tern restarts or updates, **Open run** goes to the run's tab instead of starting a second omp on the same conversation, and a run the restart cut off ends as interrupted, saying so.
- Time your computer spends asleep no longer counts toward a run's time limit, so a run doesn't wake up "timed out" or count toward the job pausing itself.
- A run's cost now counts every model request it made, including titles, recaps and subagents, not only the replies at the end of its conversation. Costs are higher than before, so spend limits in **Only when** can be reached sooner.
- With no Tern window open, finished run tabs over your limit are closed again, and Agent Scheduler stops checking Tern every few seconds.
- A run whose tab you parked is no longer recorded as closed by you.
- Unattended runs no longer stop in omp's plan review, and finished run tabs no longer spend money on recaps or cache warming.
- A run that couldn't start says why, such as "Tern's session service isn't reachable."
- Toasts name the shortcut that's actually bound, or the palette command when none is.
- The banner when Carly or a script creates a job follows the job's desktop notification setting.
- Retrying a launch no longer waits 15 seconds when the **Scheduled runs** session was closed or opened in the meantime.

### Added

- **Settings › Setup › Version** shows the Agent Scheduler version and commit; **Copy** puts them on the clipboard with Tern's and omp's versions, for bug reports.
- Updating backs up your jobs, settings, run history and job prompts into `backups/` in the data folder, keeping the last three. **Start fresh** moves damaged files there instead of deleting them.
- Data saved by a newer Agent Scheduler is left untouched, with a note to reinstall that version, instead of an offer to start fresh. 0.12.4 is the version to go back to; README › Your data says how.
- Agent Scheduler's palette commands have descriptions in Settings › Keyboard.

## 0.12.3 (2026-12-20)

Built and tested on Tern 1.0.0. **Update Tern to 1.0.0:** on an older Tern, Settings › Setup flags the Tern version.

### Fixed

- The Settings sheet, its key legend and the run detail card have their backgrounds again; Tern renamed the theme colors they used.

## 0.12.2 (2026-12-12)

Built and tested on Tern 0.9.53. **Update Tern to 0.9.53:** on an older Tern, Settings › Setup flags the Tern version.

### Changed

- Help's two key columns are the same width.
- Run results show `math`, `latex` and `tikz` code blocks as typeset math and drawings (Tern 0.9.53 renders them).

## 0.12.1 (2026-11-30)

Built and tested on Tern 0.9.40. **Update Tern to 0.9.40:** on an older Tern, Settings › Setup flags the Tern version.

### Changed

- Help, Conditions, "Run it now and watch?" and "Run anyway?" close when you click outside them. Stopping a run still needs an answer.

### Fixed

- Script and AI checks run with the same `PATH` as your terminal, so a check can use tools installed with bun, mise, nvm and the like.
- Agent Scheduler finds `omp` on that same `PATH`, without starting an interactive shell.

## 0.12.0 (2026-11-20)

Built and tested on Tern 0.9.29.

### Added

- Hover the **Agent Scheduler** widget for a card listing runs that need you, runs in progress, unseen failures and the next three runs. Its buttons open or stop a run, mark a failure seen, run a job now, or resume all jobs when they're paused.
- Rows in the manager glide to their new places when the list changes, such as a run moving from Now into the results when it finishes.

## 0.11.1 (2026-11-20)

Built and tested on Tern 0.9.29. **Update Tern to 0.9.29:** on an older Tern, Settings › Setup flags the Tern version.

### Fixed

- A run's result in the manager no longer offers **Run** on shell code blocks the agent wrote, so a click can't execute a command from an unattended run's output.

## 0.11.0 (2026-11-16)

Built and tested on Tern 0.9.24. **Update Tern to 0.9.24:** on an older Tern, Settings › Setup flags the Tern version, and script and AI checks can't start.

### Added

- The Agent Scheduler pane shows an error state on its tab, in the inbox and in the Agents widget while failed runs are unacknowledged ("Nightly review failed", "2 failed"), and clears it once you've seen them.

### Changed

- Script and AI checks stream their output instead of buffering all of it, and a check still running when the plugin reloads or turns off is stopped instead of left running.

## 0.10.1 (2026-11-16)

Built and tested on Tern 0.9.23. **Update Tern to 0.9.23:** on an older Tern, Settings › Setup flags the Tern version.

**On macOS, check Tern's permissions:** Tern 0.9.23 removed Tern Daemon, so scheduled runs now use Tern's own macOS permissions. If you gave Tern Daemon Full Disk Access, Local Network or Developer Tools, give them to Tern instead (palette › *Set up macOS permissions*). Otherwise, runs that work in protected folders or reach your local network can fail while you're away.

### Changed

- A script check's approval is now pinned with SHA-256 instead of a weaker checksum, so an edited script can't pass as the one you approved. Checks you approved before keep working; saving the job pins them the new way.

## 0.10.0 (2026-11-14)

Built and tested on Tern 0.9.21. **Update Tern to 0.9.21:** on an older Tern, Settings › Setup flags the Tern version.

### Changed

- The **Agent Scheduler** widget is now drawn by Tern's session service, so it stays current without a window polling for it and shows in windows attached from other computers. A window still shows *scheduler stalled* or *paused* itself.

### Fixed

- When Tern reopens a run's chat after a restart or in a fork, the chat keeps the run's approval mode and settings and doesn't send the prompt again.

## 0.9.0 (2026-11-12)

Built and tested on Tern 0.9.18. **Update Tern to 0.9.18:** on an older Tern, Settings › Setup flags the Tern version.

### Added

- An **Agent Scheduler** widget for Tern's widget bar (`tern-agent-scheduler/status`). Add it from the palette's **Edit widgets…**. It shows the same status the status line used to: the next run, runs in progress, and runs that need you or failed. Tern 0.9.17 replaced the status line with the widget bar, where plugin status only appears if your bar includes **Plugin segments**; that still works too.

## 0.8.0 (2026-11-10)

Built and tested on Tern 0.9.16. **Update Tern to 0.9.16:** on an older Tern, Settings › Setup flags the Tern version.

### Changed

- With several Tern windows, runs open in a window you use: a run you start from the manager, the palette or Carly opens in that window, and scheduled runs open in the window you last used Agent Scheduler from. They used to always go to the first window.
- After a plugin reload, a run whose launch was still finishing is picked up right away instead of on the next check.
- Run records are saved before the plugin reloads or is turned off.

### Fixed

- **Open run** (Enter or a double-click on a run) works when the run's tab is in another Tern window. It used to do nothing visible, or resume the session in a window you weren't looking at. When the tab is in your other window, the manager now says so.
- A run whose tab is in a window other than the first is no longer recorded as closed by you.
- When a run's tab can't be shown, the manager says why instead of doing nothing.

## 0.7.2 (2026-11-05)

Built and tested on Tern 0.9.12.

### Fixed

- A job's folder can have quotes, `$` or `!` in its name. The form used to refuse these folders; now it refuses only control characters, such as a newline.
- **Stop after** offers 6 and 8 hours, the limits the form already accepted.
- After a validation error in the job form, every field can still be reached: Tab and Shift-Tab leave the prompt editor with its text kept, and clicking another row finishes an open text edit.

Thanks to @roverdude24 for these fixes (#4).

## 0.7.1 (2026-11-05)

Built and tested on Tern 0.9.12. **Update Tern to 0.9.12:** on an older Tern, Settings › Setup flags the Tern version.

### Changed

- Agent Scheduler is now built and tested on Tern 0.9.12.

## 0.7.0 (2026-11-05)

Built and tested on Tern 0.9.9.

### Added

- Scripts, CI jobs and other agents can create jobs by writing a `script_create` request into the data folder and reading the reply. The fields and reply are a stable contract, and unknown fields are refused. See [From a script](README.md#from-a-script). Thanks to @roverdude24, whose #4 prompted it.
- Jobs made this way are active immediately with your default approval. The manager marks them `by <source>` (or `by script`), and a toast and a desktop notification name who scheduled them.

## 0.6.0 (2026-10-31)

Built and tested on Tern 0.9.9. **Update Tern to 0.9.9:** on an older Tern, Settings › Setup flags the Tern version.

### Added

- **Agent Scheduler: New job from selection…** in the palette opens the New job form with the selected text as the prompt.
- A timer button in the Files pane's toolbar starts a new job in the folder the pane shows.
- Job details show the run totals (runs, succeeded, failed, missed) as a row of tiles above the history.
- A run whose tab or session is closed is recorded as soon as Tern reports the session ended, instead of on the next check up to 15 seconds later.

### Changed

- The manager's buttons are Tern's own buttons, with keycaps, one highlighted action, and red for destructive ones.
- Dialogs have an icon in their title and their buttons in a footer bar; the conditions dialog names the job beside its title.
- The manager uses Tern's sans-serif face for its text.

## 0.5.0 (2026-10-28)

Built and tested on Tern 0.9.6. **Update Tern to 0.9.6:** on an older Tern, Settings › Setup flags the Tern version.

### Added

- **Agent Scheduler: Reload** in the palette reloads only this plugin, not every plugin.
- A run that starts waiting for you, goes idle or starts working again is noticed as soon as Tern reports it, instead of on the next check a few seconds later.

### Changed

- When Tern pauses the plugin for running too long, the status line says **Agent Scheduler paused** and clears itself when Tern resumes it. It used to say the plugin had stopped and ask you to reload every plugin.
- When the scheduler hasn't ticked for a while, the notice and Settings › Setup say it may resume on its own, and point to **Agent Scheduler: Reload** instead of reloading every plugin.

## 0.4.2 (2026-10-17)

Built and tested on Tern 0.9.2.

### Fixed

- A run whose last model request failed right at its time limit (omp reports "Deadline exceeded") is now recorded as stopped at the time limit and counts as a failure. It used to show as finished.

## 0.4.1 (2026-10-17)

Built and tested on Tern 0.9.2. **Update Tern to 0.9.2:** on an older Tern, the manager asks you to check setup and Settings › Status flags the Tern version.

### Added

- Carly can turn on **Quiet when nothing to report** when she creates a job (`quiet_ok = true`).
- A one-off time can start with `at`, as in `at 2026-10-20 09:00` or `at tomorrow 9am`, the way Carly writes her own scheduled tasks. When a schedule isn't understood, the suggestions now include a date.

### Changed

- With every request, Carly is told to use Agent Scheduler instead of her own scheduled tasks for agent work in a folder that repeats or takes longer than three minutes, how to call `job_add`, and to confirm a job's details with you first because she can't edit or delete it. Until now this was only in her help text, which she doesn't always get to read.
- Carly's help for `job_add` says the job goes live at once, that the run is already told to work unattended and end with a summary, and that a name is optional.

## 0.4.0 (2026-10-16)

Built and tested on Tern 0.9.0. **Update Tern to 0.9.0:** on an older Tern, the manager asks you to check setup and Settings › Status flags the Tern version.

### Added

- **Timeline**, the manager's new default view: results since you last looked, a **Now** rule, then each active job at its next run, with paused, manual-only and broken jobs at the bottom. A run in progress sits on the Now rule. When nothing is new, one line says so ("Nothing new since 08:00."), and on a first visit it names the first run. More than eight new results fold into one summary per job, with failures still listed one by one. **Settings › Display › Layout** brings back the **Classic job list**.
- In panes 150 columns or wider, a job's details sit beside the list and follow the selection. They call out the latest result and list each run on one line with its outcome, duration and cost.
- New results fade after three seconds, or stay highlighted until you mark them seen (**Settings › Display › New results**). `s` or **Mark all seen** clears them, and a failure marker stays on the job until its next success.
- **Time format**: Automatic (follows your system, with a 24-hour fallback), 12-hour or 24-hour, used for schedules, previews, notifications, the status line and Carly. Until now times were always 24-hour.
- **Agent Scheduler: Settings** in the palette.

### Changed

- Settings is one page, **Agent Scheduler Settings**, with Status, Display, Where runs start, Limits and Setup sections. **Status** says whether Agent Scheduler is ready to run jobs, lists each problem with what to do about it, and **Check again** checks in place. The Check setup dialog is gone; what it said about when jobs run is now in Help.
- In Settings, Time format and Layout are buttons (←/→ also switch them), number rows take a typed value after Enter, a rejected value stays in its field with the reason above it, and a changed setting shows a dot and **Reset**. Tab and Shift+Tab move between rows; a key legend sits at the bottom.
- Help (`?`) groups the keys into The selected job, Move and open, and All jobs, written the way you type them (`P` is shift+p).
- One look for every button in the manager, the job form and its dialogs, each with its key inside. The default action, the one Enter does, is highlighted.
- On the job form's **Only when** page, a condition that's off shows only its switch, and its settings appear when you turn it on (nothing you set is lost). **Check now** appears once a condition is on.
- With no jobs, the manager offers its examples under a "Start from an example" heading; Enter opens the selected one as a draft that's saved only when you save it.
- A job's history is one line per run instead of a chart.

### Fixed

- On Tern 0.9.0, a scheduled run no longer ends as "Closed by you." a few seconds after it starts while omp keeps running in its tab. Agent Scheduler didn't recognise its own run tabs in the shape Tern 0.9.0 lists them.
- Runs missed while your computer was asleep no longer count as failures.
- Schedules with a cron step read naturally ("Every 2 hours").
- Every run is listed at its start time, and countdowns round up to the minute.
- With window glass on, Settings no longer lets the job list show through.
- "Invalid job id." no longer ends in two periods.

## 0.3.2 (2026-10-13)

Built and tested on Tern 0.8.3.

### Fixed

- The manager no longer says "Agent Scheduler needs attention · Check setup" when nothing is wrong. Right after Tern reloaded the plugin, and right after your Mac woke, the scheduler's heartbeat looked stale for a second, and the manager kept showing that until you pressed a key in it. The heartbeat now only counts as stopped when the scheduler misses its tick while your Mac is awake, and an open manager redraws by itself whenever its setup checks change.

## 0.3.1 (2026-10-13)

Built and tested on Tern 0.8.3.

### Added

- **Ask an AI**, a fifth section on the Only when page: write a question, pick a model role (`@smol` by default), and before each due run omp answers run or skip after looking at the job's folder with read-only tools. It sees the job's facts and what the other conditions found, such as the new commits, and is asked last, so it only costs a model call when everything else says yes. A skip is listed in history with the model's reason (repeats on the same day fold into one row), a run passes the reason to the agent in `trigger.md`, and an answer it can't give blocks the run like a failing script. Its spend counts toward Limits.
- Carly can add the question when she creates a job (`only_when = {ask = "…", ask_model = "smol"}`)

## 0.3.0 (2026-10-12)

Built and tested on Tern 0.8.3.

### Added

- **Only when**, a second page in the job form: conditions a due run must meet, each with its own section and switch. Runs can wait for new commits on a branch (optionally in some folders), stay within days and hours or outside quiet hours, stop at a number of runs or an amount spent per day or week, or ask a script of yours. Runs that don't qualify are listed as skipped with the reason, repeats fold into one row, and nothing notifies you. A new-commits job gives the agent the new commits in an attached `trigger.md`.
- Your own check is approved when you save the job; a script changed afterwards blocks runs until you save the job again
- **Run now** checks a job's conditions first and asks **Run anyway?** when one says no
- **Check now** on the Only when page, and `i` in a job's details, show what each condition says right now without running anything; **Forget what it has seen** resets a new-commits job
- **Quiet when nothing to report**: the agent may end with `RESULT: [quiet]`, and the run is marked quiet instead of showing a summary
- Carly can set conditions when it creates a job (`only_when`, except your own check) and check a job's conditions (`job_check`)

### Changed

- A condition that can't be checked (not a git folder, a failing script) blocks the run and notifies you once; after three in a row the job pauses itself

## 0.2.3 (2026-10-12)

Built and tested on Tern 0.8.3 (macOS, and a Linux remote host).

### Added

- Images a prompt links to (`![](shot.png)` beside the prompt file, or a path such as `~/Desktop/shot.png`) are attached to every run, so the model sees them. Up to 10 per prompt, 20 MB each. An image that can't be attached doesn't stop the run: the agent is told which ones are missing, and the run's row in the job's details says how many weren't attached.

### Changed

- Settings › Setup expects Tern 0.8.3 and flags older versions
- Drafts opened with `ctrl+o` in the job form are kept beside the job prompts, so an image saved beside a draft still works after you save the job
- Images beside your prompts that no prompt has linked to for a week are cleaned up

### Fixed

- A run where omp stopped with an error now shows omp's error message instead of a generic "omp exited with status N"

## 0.2.2 (2026-10-12)

Built and tested on Tern 0.8.2.

### Added

- README: what works when Tern is attached to a remote host

### Fixed

- Every window and reload drew the same "random" ids, so two windows could collide on the requests they send the scheduler; ids now differ per window and per load
- **Open manager** and **New job…** in a remote host's session open that host's manager, in the focused pane's folder there, instead of focusing this computer's manager
- README: the Linux data folder is `~/.local/state/tern/plugin-data/tern-agent-scheduler/`

## 0.2.1 (2026-10-12)

Built and tested on Tern 0.8.2 (macOS, and Linux without a desktop window).

### Fixed

- Open manager has a shortcut on Linux: `ctrl+alt+shift+m`. Tern's Linux keys already use `ctrl+alt+shift+s`, so that shortcut was never bound there; it still works on macOS.

## 0.2.0 (2026-10-12)

Built and tested on Tern 0.8.2.

### Added

- Linux support: notifications through `notify-send`, Open data folder through `xdg-open`, and `tern` and omp found in the usual Linux locations
- Runs in progress show their model, tool calls, cost so far, running time and the tool in use; upcoming jobs due within the hour count down
- A job's detail shows a bar per recent run (red for failures), a runs, failures, median time and cost summary, and the prompt as Markdown
- If this window's background updates stop, the status line says so and a click reloads plugins (they stay stopped until then)

### Changed

- Runs finish as soon as omp reports the end of its turn instead of after six idle seconds, and a turn omp reports as failed fails the run
- Settings › Setup expects Tern 0.8.2 and flags older versions
- Carly lists a job she just created right away, reports a job with a run in progress as running, and `job_add` accepts named fields
- Pause and Pause all also stop runs still waiting to start
- Placement and bring-to-front settings apply to existing jobs

### Fixed

- One-shot jobs (`in 30m`, `tomorrow 8am`, a date) were cancelled as "Stopped by you" before they ran
- A provider error in the agent's last message is reported as a failure, not a success
- Missed-run bookkeeping survives long sleeps and clock changes
- Built-in omp roles such as `@default` and `@smol` no longer block jobs on a fresh omp setup
- A resumed run opened with Open run is no longer closed by the finished-tab limit
- A damaged `cache.json` no longer pauses every job, and damaged data offers Start fresh
- A save that fails rolls back instead of reporting success; undoing a delete restores the job's history
- False "stopped ticking" toasts after the computer wakes

## 0.1.0 (2026-10-11)

First release: scheduled omp runs from cron, presets, plain English or one-shot times, launched into a background Scheduled runs session; a manager with jobs and run history; palette commands, a status-line segment, toasts, macOS notifications and Carly tools.
