# Agent Scheduler _(tern-agent-scheduler)_

[![test](https://github.com/bmanturner/tern-agent-scheduler/actions/workflows/test.yml/badge.svg)](https://github.com/bmanturner/tern-agent-scheduler/actions/workflows/test.yml)

Scheduled [omp](https://github.com/can1357/oh-my-pi) agent runs for [Tern](https://stencil.so/tern): cron, presets, plain English or one-shot, each launched into its own tab while you keep working.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/manager-dark.png">
  <img alt="The Agent Scheduler manager's timeline: results since you last looked (a failed test run, a quiet audit and finished runs with their summaries) above the Now rule, a run in progress below it with its latest message, model, tool calls, requests, cost and current tool, then the next runs, the first due within the hour with a live countdown, and a paused job" src="docs/screenshots/manager-light.png">
</picture>

Write a prompt, pick a folder and say when ("weekdays 9am", "every 2h", `0 9 * * 1-5`). At that time Agent Scheduler starts omp in a background **Scheduled runs** session, watches it, and records how the run ended. Your focus never moves. The **Agent Scheduler** widget, toasts and desktop notifications tell you when something needs you or fails, and every run keeps its session so you can open it and carry on.

A job can also wait for something worth doing: new commits on a branch, working hours, a daily run or spend limit, a script of yours, or a model's answer to a question you write. Runs that don't qualify are skipped quietly and noted in the job's history.

- [Install](#install)
- [Create a job](#create-a-job): [Schedules](#schedules), [Only when](#only-when)
- [The manager](#the-manager): [Settings](#settings), [Carly](#carly), [From a script](#from-a-script)
- [Good to know](#good-to-know)
- [Your data](#your-data)
- [Develop](#develop)
- [License](#license)

## Install

Built and tested on Tern 1.0.8. Runs on macOS or Linux (not Windows yet) and needs [omp](https://github.com/can1357/oh-my-pi). On Linux, desktop notifications use `notify-send` (libnotify).

> [!IMPORTANT]
> Jobs run while Tern's session service is running. While Agent Scheduler is installed, that service doesn't stop on its own, even after you close every window. After a restart nothing runs until you open Tern, unless **Start at login** is on in Tern's **Settings › Sessions**. A sleeping computer runs nothing, unless **Keep awake during runs** holds it awake for runs already in progress. Missed runs then follow each job's **Missed runs** setting.

```sh
tern plugin install github.com/bmanturner/tern-agent-scheduler
```

| Keyboard | Open the manager |
| --- | --- |
| Apple keyboard | `ctrl+alt+shift+m` (or `ctrl+alt+shift+s`) |
| PC keymap (Linux, or macOS with **Use PC shortcuts**) | No default shortcut: run **Agent Scheduler: Open manager** from the palette, or bind your own in **Settings › Keyboard** |

With no jobs yet, the manager offers three examples to start from; Enter opens one in the New job form, and nothing is saved until you save it. To update, run the install command again with `--force`; [CHANGELOG.md](CHANGELOG.md) lists what changed.

To see the scheduler in Tern's widget bar, open the palette's **Edit widgets…** and add **Agent Scheduler** (`tern-agent-scheduler/status`). It shows the next run, runs in progress, and runs that need you or failed; click it to open the manager, or the run that needs you. If your bar has **Plugin segments**, the same status also shows there.

Hover the widget for its card. It groups what's happening under four headings, each with a count:

- **Needs you:** runs waiting for you, and for how long.
- **Running:** runs in progress, each with a bar of how much of its time limit it has used. The row turns amber past 80%.
- **Next up:** the next three runs.
- **Recent:** unseen failures, then a strip of recent outcomes for each of the three jobs that ran last. Green is ok, red failed, amber skipped or missed, and grey stopped; failures also stand tallest and skipped runs lowest.

Needs you and Running list at most three runs, and the heading counts them all. Buttons open or stop a run, mark a failure seen, or run a job now. Click a row's name to open its run, or to open its job in a new manager tab, on the host whose card it is.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/widget-card-dark.png">
  <img width="325" alt="The Agent Scheduler widget's hover card above the widget bar: a running docs-link-check with its progress against the time limit, Open and Stop; the next three runs with Run now; and recent results, a failed nightly-tests with Open and Seen, then each job's latest result above a strip of its recent runs" src="docs/screenshots/widget-card-light.png">
</picture>

## Create a job

| Keyboard | New job |
| --- | --- |
| Apple keyboard | `n` in the manager, or `ctrl+alt+shift+j` anywhere |
| PC keymap | `n` in the manager, or **Agent Scheduler: New job…** from the palette; bind your own key in **Settings › Keyboard** |

The folder starts as the focused pane's directory.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/new-job-dark.png">
  <img alt="The New job form: name, prompt, a schedule typed as &quot;every friday 4pm&quot; with a preview of the next runs, Only when, what to do if the Mac was asleep, folder and role, with the Safety settings below" src="docs/screenshots/new-job-light.png">
</picture>

| Field | What it sets |
| --- | --- |
| Prompt | What the agent should do, in Markdown. `ctrl+o` opens it in an editor. Images it links to are attached to every run. |
| When | The schedule, with a preview of the next three runs. `ctrl+p` picks a preset. |
| Only when | Conditions a due run must meet, or it's skipped. **Change…** opens the Only when page (see below). |
| Missed runs | For runs missed while Tern wasn't running or your Mac was asleep: run once when you're back if under 3h late (default), run once however late, or skip them. |
| Folder | Where every run starts. |
| Role | An omp model role such as `@default` or `@smol`, including your project's roles. |
| Approval | **Hands-off** (default), **Ask before commands** or **Ask for everything**. |
| Stop after | The time limit for one run, 5 minutes to 8 hours (default 30 minutes). |
| Stop after spending | A spend cap for one run, such as $2 (default: no limit). omp stops sending requests once the run has spent it, and the run is recorded as *Stopped at its $2 spend cap*. The request in flight can still go past the cap, and a single request can cost more than a small cap. Reopening the run carries on without the cap. Needs omp 18.13.0 or later. |
| Ignore this folder's omp settings | Off by default. For code you don't trust: runs skip the omp settings, prompts, extensions and language servers the folder supplies, and your own omp settings still apply. Needs omp 19.8.15 or later. |
| Quiet when nothing to report | Lets the agent end with `RESULT: [quiet]` when there's nothing worth reading; those runs are marked quiet in the history. |

Each run is told it is unattended and to end with a `RESULT:` line, which becomes the run's summary in the manager. Your `APPEND_SYSTEM.md` (the folder's `.omp/APPEND_SYSTEM.md`, else your own in `~/.omp/agent`) still applies to scheduled runs.

When omp is older than a job's spend cap or folder setting needs, that job's runs don't start: each is recorded as blocked with the omp version it needs, and **Settings › Setup** flags omp. Older Agent Scheduler versions refuse to run such a job instead of running it without the cap.

`ctrl+enter` saves. `ctrl+shift+enter` saves and runs it once in front of you, so you can watch the first run.

> [!WARNING]
> Hands-off runs commands and edits files as you, with your credentials, while you're away. Only use it for prompts you'd trust unattended. The other two modes wait for you, and the run shows as **needs you** until you answer in its tab. Scheduled runs in those modes ignore bash pattern rules from the repo and from your global omp settings, so they always ask before running commands.

### Schedules

| You type | It means |
| --- | --- |
| `weekdays 9am`, `daily 09:00`, `hourly` | Every weekday / every day at 09:00; every hour |
| `mon,thu 18:30`, `every friday 4pm` | Those weekdays at that time |
| `monthly on the 1st 9am` | The 1st of each month |
| `every 15m`, `every 2h` | A fixed interval (5 minutes at least) |
| `in 30m`, `tomorrow 8am`, `2026-10-14 15:00`, `at 2026-10-14 15:00` | Once |
| `0 9 * * 1-5`, `@daily` | Standard cron |
| `manual` | Only when you press Run now |

Times are local, and daylight-saving changes are handled.

### Only when

The form's second page, **Only when**, has one section per kind of condition. Each is off until you turn it on, and a due run starts only if every condition that's on says yes:

| Section | A due run starts only when |
| --- | --- |
| New commits | The branch you pick (or the folder's current one) has commits since the last successful run, optionally only in some folders. The agent gets the new commits in an attached `trigger.md`. |
| Time | It's on the days and between the times you pick, or, as quiet hours, outside them. |
| Limits | The job is under that many runs or that much spend today, or this week. |
| Your own check | Your script says yes. |
| Ask an AI | A model you pick reads your question, looks at the job's folder (read-only) and answers run. It's checked last, so it's only asked when everything else says yes. With omp 19.5.1 or newer it gets only omp's read, grep and glob tools, with no web pages, MCP servers or extensions. |

Once a condition is on, **Check now** at the top of the page runs every condition that's on without starting anything, and shows each answer in a **Right now** row under that condition. **Run now** checks them too and asks **Run anyway?** when one says no.

For example, a nightly review that should only run after someone pushed: set **When** to `daily 02:00`, then on **Only when** turn on **New commits** and pick `main`. Nights with nothing new show up in history as one folded "Skipped N times" row.

Skipped runs are quiet: they're listed in history with the reason, and nothing notifies you. A condition that can't be checked (not a git folder, a script that fails) blocks the run and tells you; after three in a row the job pauses. [docs/conditions.md](docs/conditions.md) covers each condition in detail, including the script protocol and how Ask an AI decides.

## The manager

The default **Timeline** lists:

- **New results** since you last looked. More than eight fold into one summary per job, with failures still listed one by one. When nothing is new, one line says so ("Nothing new since 08:00.").
- A **Now** rule, with any run in progress on it. It only appears when something is above it or on it.
- **Each active job** at its next run, then paused, manual-only and broken jobs at the bottom.

New results fade three seconds after you open the manager. Press `s` or click **Mark all seen** to clear them sooner. A failure marker stays on the job until its next success.

At 150 columns or wider, the selected job's details sit beside the list; Enter moves to its runs and Escape returns to the jobs. In narrower panes, Enter opens the details full-width. Each window, phone or web tab showing the manager fits it to its own width: a narrow one puts the details under the list and shortens rows to the job's name and time.

A next run less than an hour away counts down live, and every other time in the manager is redrawn each minute.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/job-details-dark.png">
  <img alt="A wide manager with the timeline on the left and the selected job's details on the right: run totals (runs, succeeded, failed, missed), its latest result, schedule, folder, role and prompt, and one line per run with its outcome, model, summary, duration and cost" src="docs/screenshots/job-details-light.png">
</picture>

Job details show the run totals (runs, succeeded, failed and missed, counted separately), the latest result, the job's settings and prompt, and one line per recent run with its outcome, duration and cost.

| Key | Does |
| --- | --- |
| `enter` | Open the job, or the tab of a run that needs you |
| `n` / `e` / `c` | New / edit / duplicate |
| `p` | Open the job's prompt in an editor |
| `r` | Run now |
| `x` | Stop the run in progress |
| `i` | Check the job's conditions now |
| `h` | Show the job's runs |
| `o` | Open the run's tab, or resume its session if the tab is gone |
| `m` | In a job's runs, show or hide the selected run's last message |
| `a` | Jump to the next run that needs you |
| `space` | Pause or resume |
| `P` | Pause or resume all jobs |
| `d` `d` | Delete (`u` undoes it for 10 s) |
| `s` | Mark all results seen |
| `,` | Settings |
| `?` | Help: every key, and when jobs run |

These keys are the same on an Apple keyboard and the PC keymap. Each one is a command in **Settings › Keyboard**, under **Agent Scheduler manager**, so you can bind a different key to it there; the manager's buttons, menus and help then show your key. They act only while the manager has focus, and never while you type in a text field. While the manager has focus, the palette lists them too. `j`/`k`, `g`/`G`, the arrows and `esc` move around and can't be rebound. In the browser and on iPhone and iPad the default keys work, but keys you bind don't.

Text fields in the job form and in Settings open in a card and edit like any text field: click to place the caret, drag or `shift`+arrows to select, copy and cut, and `cmd+z` (`ctrl+z` on a PC keyboard) to undo. On a phone, autocorrect and dictation work in them too.

Right-click a job, result or run, or long-press it on a phone or tablet, for a menu of the same actions with their keys: Open, Open run, Stop run, Run now, Edit, Pause or Resume, Duplicate, Check conditions, Open prompt file and Delete. A run in a job's details offers Open run (or Resume run), its last message and Stop run. Choosing Delete arms it, as the first `d` does; choose Confirm delete to delete.

From anywhere in Tern, the palette has these **Agent Scheduler** commands. The Files pane's toolbar has a timer button that starts a new job in the folder it shows.

| Palette command | Apple keyboard | PC keymap |
| --- | --- | --- |
| **Open manager** | `ctrl+alt+shift+m` (or `ctrl+alt+shift+s`) | none |
| **New job…** | `ctrl+alt+shift+j` | none |
| **New job from selection…** (the selected text becomes the prompt) | none | none |
| **Run a job now…** | `ctrl+alt+shift+r` | none |
| **Change a job…** (pause or resume, rename, change the schedule or role, allow quiet results; **Something else…** opens the job's Edit form) | none | none |
| **Pause or resume a job…** | none | none |
| **Open a job…** (its details in the manager) | none | none |
| **Recent runs…** (runs in progress, then recent ones; opens the picked run as the widget's **Open** does) | none | none |
| **Stop a run…** (asks first, as the manager does) | none | none |
| **Quick add…** (one line, such as `weekdays 9am: review open PRs`) | none | none |
| **Go to run that needs you** | `ctrl+alt+shift+a` | none |
| **Reload** (reloads only this plugin) | none | none |

The job and run pickers list the jobs or runs on every attached host that runs Agent Scheduler, grouped by host, and act on that host. Changes to anything else, such as approval, prompt, folder or Only when, open the manager's Edit form with the change filled in; nothing is saved until you save. Deleting a job is done in the manager.

**Quick add…** saves a job at once from one line: when it runs, a colon, then what the agent should do. It runs in the focused pane's folder, on that pane's host, with the same defaults as Carly's jobs: a name from the prompt, `@default`, and your default approval and limits. A line it can't read says why, and nothing is saved. To change anything else, open the job afterwards.

On the PC keymap (Linux, or macOS with **Use PC shortcuts**), Tern's own actions use these keys, so the commands have no default shortcuts. Bind your own in **Settings › Keyboard**; a key you bind there also wins on an Apple keyboard. Agent Scheduler's notices name whichever key is in effect.

### Settings

Press `,` in the manager, or pick **Agent Scheduler: Settings** in the palette. Settings fills the manager's pane; `esc` or **Close** goes back.

| Section | What's there |
| --- | --- |
| Status | Whether Agent Scheduler is ready to run jobs, and what to fix if it isn't. |
| Display | **Time format** (automatic, 12- or 24-hour, used everywhere including notifications and Carly), **Layout** (Timeline, or the **Classic job list** grouped into Needs you, Needs fixing, Running, Upcoming and Paused & finished), and **New results** (fade, or stay until marked seen). |
| Where runs start | Which session runs appear in, its name, and whether it comes to the front. |
| Limits | How many jobs run at once (2), how many finished run tabs to keep (5), how late a missed run may still start, and **Keep awake during runs**: Off, While plugged in or Always. It holds your computer awake while a run is in progress (`caffeinate` on macOS, `systemd-inhibit` on Linux). New installs start at While plugged in; if you used Agent Scheduler before it existed, it's Off until you turn it on. |
| Setup | omp's path, if it's somewhere unusual, the data folder, and **Version**: the Agent Scheduler version and commit you're running. **Copy** puts them on the clipboard with Tern's and omp's versions, for bug reports. **Status** also says whether jobs run after a restart: they do only while Tern's **Start at login** is on. |

### Carly

Ask Tern's assistant to create, list, run, pause or change jobs, or to check a job's conditions, for example *"Schedule a job called standup-notes in ~/Dev/app every weekday at 9am that summarises yesterday's commits, only when there are new commits on main."* Carly can also turn on **Quiet when nothing to report**.

Carly works on any attached host that runs Agent Scheduler. She lists every host's jobs, and a job she creates without a folder goes to the focused pane's host and folder. She changes a job's name, schedule, role, quiet results and pause directly, and so does a change that only tightens a job: a new or lower spend cap (**Stop after $X**), or turning on the untrusted-project setting. For anything else, such as approval, prompt, folder, Only when, a higher cap, removing the cap or turning untrusted project off, she opens the manager's Edit form with the change filled in, and nothing changes until you save it there.

Ask her for a draft (*"draft a nightly test job for ~/Dev/app"*) and she opens the New job form filled in instead of creating the job; nothing is saved until you save it. She can also list a job's recent runs, with when each ran, how it went, a one-line summary and its cost.

With each request, Agent Scheduler tells Carly to use it, rather than her own scheduled tasks, for agent work in a folder that repeats or takes longer than three minutes, and to confirm a job's details with you before creating it. To run a job when something happens, such as an agent finishing, she sets up her own watch whose prompt runs the job; the job itself still runs from Agent Scheduler, in its folder, with its own settings.

What Carly tells you about a job or run comes with a link. Clicking it opens the job in the manager, or the run as its **Open** button does. Links only open things: they never run, change or approve a job, so one printed by a run's own output is safe to click.

> [!NOTE]
> Jobs Carly creates are active immediately with the default approval (Hands-off), and Carly can't delete them; delete them in the manager. You get a toast and a desktop notification, and the manager marks them `by Carly`.

### From a script

Scripts, CI jobs and other agents can create a job by dropping a JSON request file into the data folder (see [Your data](#your-data)), and read the answer from a reply file:

```json
{ "format": 1, "kind": "script_create", "reply": "k3x9a2bc7q1m", "source": "mytool",
  "name": "nightly-tests", "prompt": "Run the test suite and summarise any failures.",
  "when": "weekdays 2am", "folder": "~/Dev/app",
  "only_when": { "new_commits": true, "branch": "main" } }
```

As with Carly, the job is active immediately with your default approval. [docs/script-api.md](docs/script-api.md) has a complete shell example, every field, the reply format and the file naming rules.

Request files are only for scripts creating jobs: `script_create` is the one kind applied. Tern windows talk to Agent Scheduler directly.

### Job files

To have someone review a job before it exists, write it to a file named `<anything>.agent-job.json`, with the same fields as a script request but without `format`, `kind`, `reply` and `expires`:

```json
{ "name": "nightly-tests", "prompt": "Run the test suite and summarise any failures.",
  "when": "weekdays 2am", "only_when": { "new_commits": true, "branch": "main" } }
```

`tern open nightly.agent-job.json`, Finder's **Open With › Tern**, clicking the file's path in a terminal, or **Open With › Agent Scheduler** in the Files pane opens it as the New job form, filled in. Nothing is saved until you press **Save**. Without `folder`, the job runs in the file's folder; `source` is ignored, since the job is yours once you save it. A field the form doesn't know, or one of the wrong type, shows an error naming the file instead. Opening the file from the palette or the Files pane, or dropping it on the window, still opens it as text, so you can edit it.

## Good to know

- **Tern's session service keeps running while Agent Scheduler is installed,** so jobs keep running, and runs that need you are still noticed, after you close every Tern window. It stops on its own again once you turn Agent Scheduler off or uninstall it.
- **In the browser (`tern web serve`) and on iPhone and iPad,** the manager works, but palette commands, the widget, notices of runs that need you and Carly's job tools need a desktop Tern window.
- **With several Tern windows,** each window has its own sessions. A run you start (manager, palette or Carly) opens in that window's **Scheduled runs** session, and scheduled runs open in the window you last used Agent Scheduler from (the first window until you have). **Open run** shows a run's tab in whichever window holds it; a tab can't move between windows, so if it's in another window the manager says so. A run whose tab is gone reopens in the window you opened it from.
- **Remote hosts:** jobs run on the machine the plugin is installed on. To schedule runs on a remote host you've attached in Tern, install the plugin there too (run the install command in a pane on that host). It keeps its own jobs and manager, which **Open manager** and **New job…** open while you're in one of that host's sessions, and the widget shows the jobs of the host your focused pane is on when that host runs Agent Scheduler 0.10.0 or later.
- **Every attached host:** notifications, the widget card's actions, palette commands and Carly cover every attached host that runs Agent Scheduler 0.14.0 or later. Each host keeps its own jobs. Toasts and notifications for another host's runs name the host ("nightly on devbox failed").
- **Remote host limits:** a host with an older Agent Scheduler shows as out of date (you're told once), and its runs don't show here until you update it there. Each host still notices when its own runs need you.
- **Notifications** come from Tern, under its name, when a run needs you, fails, times out or is blocked, or a job pauses itself. Click one to go to the run: Tern comes forward on its tab, or the run's session resumes in a new tab if that tab has closed. While Tern is the active app you get a toast instead. When a run is waiting for your approval or answer, Tern's own **Needs attention** notification (**Settings › Agents › Notifications**, on by default) tells you, so Agent Scheduler doesn't send a second one; turn that setting off to get Agent Scheduler's instead. A notification is taken back once you answer the run or mark the failure seen. With no Tern window open, Agent Scheduler sends the notification itself (with `notify-send` on Linux).
- **Failures:** a run that hits its time limit is stopped. Time your computer spends asleep doesn't count toward that limit. After three failures in a row the job pauses itself and tells you. A run stopped at its spend cap tells you too, but doesn't count toward the three: the cap already limits what each run spends.
- **Finished run tabs:** the 5 most recent are kept and older ones are closed (**Settings › Limits** changes the number); their sessions can still be resumed.
- **Agent Scheduler paused · it ran too long** in the widget means Tern paused one of the plugin's hooks for exceeding its time budget. It resumes on its own within seconds to minutes; click it to reload the plugin sooner.
- **scheduler stalled** means the scheduler hasn't ticked lately, so due runs aren't starting. If Tern paused it, it resumes on its own; otherwise run **Agent Scheduler: Reload** from the palette.

## Your data

Jobs, prompts and run history live in Tern's plugin data folder (**Settings › Setup › Data folder**): `~/Library/Application Support/Tern/plugin-data/tern-agent-scheduler/` on macOS, `~/.local/state/tern/plugin-data/tern-agent-scheduler/` on Linux. If its files are ever damaged, the manager offers **Start fresh**, which moves them into the folder's `backups/`.

`intents/` and `replies/` hold script requests and their answers ([From a script](#from-a-script)). Any other kind of request there, such as one a window running an older version left during an update, is deleted without being applied.

`meta.json` in the data folder records which version of Agent Scheduler last used it; **Settings › Setup › Version** shows the one you're running. When you update, the new version copies your jobs, settings, run history and prompts into `backups/<previous version>-<time>/` as it starts (`unknown` for data from 0.12.3 or older). The three newest backups are kept.

> [!WARNING]
> Anything that can write to the data folder can create jobs or change what they run, including Hands-off ones. Keep it private to your user.

Agent Scheduler makes no network requests of its own; your runs use omp and whatever your prompts ask for.

To go back to an earlier release, install 0.12.4:

```sh
git clone --branch v0.12.4 https://github.com/bmanturner/tern-agent-scheduler <dir> && tern plugin install <dir> --force
```

Go back no further than 0.12.4: 0.12.3 and older can't safely read data a newer version wrote. 0.12.4 lists a job that needs a newer version under **Needs fixing** instead of running it, and if a newer version saved the data in a new format, it pauses every job and changes nothing until you reinstall that version.

To uninstall, run `tern plugin remove tern-agent-scheduler`. Delete the data folder to remove your jobs and history too.

## Develop

You need [Bun](https://bun.sh) for the tests; they run the plugin's Luau against fake `tern` and `omp` binaries, so they don't need Tern itself.

```sh
git clone https://github.com/bmanturner/tern-agent-scheduler
cd tern-agent-scheduler
tern plugin link .   # Tern reloads the plugin when a file changes
bun install && bun run test
```

Tests compare output against the files in `test/golden/`; `bun run test --update` rewrites them after an intended change.

`bun run test:tern` also runs the scenarios in `test/scenarios/` in a real, isolated headless Tern (set `TERN_BIN` to test with a Tern other than the one on your PATH).

- **Host half** (`host.luau`, `lib/runner.luau`): the clock, launching, the widget-bar widget (`lib/host_widget.luau`), reopened run chats (`lib/reopen.luau`) and Only when checks (`lib/cond_eval.luau`).
- **Window half** (`window.luau`): palette commands, the status segment, run observation and Carly.
- **Manager** block: `blocks/manager.luau`, with `lib/mgr_*.luau` and `manager.css`.

[`docs/design/architecture.md`](docs/design/architecture.md) is the overview; the rest of the design notes are in [`docs/design/`](docs/design/).

Bug reports and pull requests are welcome in [GitHub issues](https://github.com/bmanturner/tern-agent-scheduler/issues). CI runs `bun run test` on every pull request.

## License

[MIT](LICENSE)
