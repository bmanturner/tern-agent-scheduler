# Agent Scheduler _(tern-agent-scheduler)_

[![test](https://github.com/bmanturner/tern-agent-scheduler/actions/workflows/test.yml/badge.svg)](https://github.com/bmanturner/tern-agent-scheduler/actions/workflows/test.yml)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/overview-dark.svg">
  <img alt="Agent Scheduler in three steps. Say when: three jobs, deps-audit on weekdays 9am, fix-tests when npm test fails, and staging-deploy on the cron schedule 0 16 * * 5. omp runs each in its own tab in the background: the fix-tests tab reads the failing test, edits the date helper, runs npm test and ends with a RESULT line. You hear back: deps-audit finished quiet with nothing to report, fix-tests finished with its summary, and staging-deploy needs you to approve git push origin release/2.4" src="docs/overview-light.svg">
</picture>

Scheduled [omp](https://github.com/can1357/oh-my-pi) agent runs for [Tern](https://stencil.so/tern): cron, presets, plain English, one-shot or on an event, each launched into its own tab while you keep working.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/manager-dark.png">
  <img alt="The Agent Scheduler manager's timeline: a &quot;1 needs you&quot; badge in the header, results since you last looked (a failed test run pinned first, a quiet audit and finished runs with their summaries) above the Now rule, then a run that needs you with the command it waits for you to approve, a run in progress with its latest message, model, tool calls, requests, cost and current tool, and the next runs, the first due within the hour with a live countdown; the dock below holds the selected job's actions, with the rest under More" src="docs/screenshots/manager-light.png">
</picture>

Write a prompt, pick a folder and say when ("weekdays 9am", "every 2h", `0 9 * * 1-5`). At that time Agent Scheduler starts omp in a background **Scheduled runs** session, watches it, and records how the run ended. Your focus never moves. The **Agent Scheduler** widget, toasts and desktop notifications tell you when something needs you or fails, and every run keeps its session so you can open it and carry on.

A job can also wait for something worth doing: new commits on a branch, working hours, a daily run or spend limit, a script of yours, or a model's answer to a question you write. Runs that don't qualify are skipped quietly and noted in the job's history.

Or it can run when something happens instead of on a schedule: a command fails in a terminal ("when `npm test` fails, find the cause"), an agent in a pane finishes or needs you, or another job ends.

- [Install](#install) ([The widget](#the-widget)), [Create a job](#create-a-job) ([Schedules](#schedules), [On event](#on-event), [Only when](#only-when))
- [The manager](#the-manager) ([Palette commands](#palette-commands)), [Settings](#settings), [Notifications](#notifications)
- [Carly](#carly), [From a script](#from-a-script) ([Job files](#job-files)), [Remote hosts](#remote-hosts)
- [Good to know](#good-to-know), [Your data](#your-data), [Develop](#develop), [License](#license)

## Install

Built and tested on Tern 1.0.8. Runs on macOS or Linux (not Windows yet) and needs [omp](https://github.com/can1357/oh-my-pi). On Linux, desktop notifications use `notify-send` (libnotify).

```sh
tern plugin install github.com/bmanturner/tern-agent-scheduler
```

> [!IMPORTANT]
> Jobs run while Tern's session service is running. While Agent Scheduler is installed, that service keeps running after you close every window, so jobs still run and runs that need you are still noticed; it stops on its own again once you turn Agent Scheduler off or uninstall it. After a restart nothing runs until you open Tern, unless **Start at login** is on in Tern's **Settings › Sessions**. A sleeping computer runs nothing, unless **Keep awake during runs** holds it awake for runs already in progress. Missed runs then follow each job's **Missed runs** setting.

| Keyboard | Open the manager |
| --- | --- |
| Apple keyboard | `ctrl+alt+shift+m` (or `ctrl+alt+shift+s`) |
| PC keymap (Linux, or macOS with **Use PC shortcuts**) | No default shortcut: run **Agent Scheduler: Open manager** from the palette, or bind your own in **Settings › Keyboard** |

With no jobs yet, the manager offers three examples to start from; Enter opens one in the New job form, and nothing is saved until you save it. To update, run the install command again with `--force`; [CHANGELOG.md](CHANGELOG.md) lists what changed.

### The widget

To see the scheduler in Tern's widget bar, open the palette's **Edit widgets…** and add **Agent Scheduler** (`tern-agent-scheduler/status`). It shows the next run, runs in progress, and runs that need you or failed; click it to open the manager, or the run that needs you. If your bar has **Plugin segments**, the same status also shows there.

Hover the widget for its card. It groups what's happening under four headings, each with a count:

- **⚠ Needs you:** runs waiting for you, and for how long.
- **● Running:** runs in progress, each with a bar of how much of its time limit it has used. The row turns amber past 80%.
- **Next up:** the next three runs. Event jobs have no next run, so they aren't listed.
- **Recent:** unseen failures, then the three jobs that ran last, each with its latest outcome and, once it has 5 runs or more, a strip of its recent ones. Green is finished, red failed or timed out, amber blocked or missed, and muted quiet, skipped or stopped; failures stand tallest, finished runs at half height, and skipped, missed and stopped runs lowest.

Needs you and Running list at most three runs, and the heading counts them all. Rows use the manager's [state words](#the-manager). Buttons open or stop a run, mark a failure seen, or run a job now; **Run now** takes two clicks, the first turning it into **Run now?** for 8 seconds. Click a row's name to open its run, or to open its job in a new manager tab.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/widget-card-dark.png">
  <img width="325" alt="The Agent Scheduler widget's hover card above the widget bar, grouped under Needs you, Running, Next up and Recent: a staging-deploy run that needs you, with Open; a running docs-link-check with its progress against the time limit, Open and Stop; the next three runs with Run now; and a failed nightly-tests with Open and Seen, then each job's latest result, with a strip of recent runs under the jobs that have five or more" src="docs/screenshots/widget-card-light.png">
</picture>

## Create a job

Press `n` in the manager, or run **Agent Scheduler: New job…** from the [palette](#palette-commands) (`ctrl+alt+shift+j` on an Apple keyboard). The folder starts as the focused pane's directory; the timer button in the Files pane's toolbar starts a job in the folder that pane shows. In the form, `ctrl+enter` saves, and `ctrl+shift+enter` saves and runs it once in front of you, so you can watch the first run.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/new-job-dark.png">
  <img alt="The New job form: name, prompt, When set to Schedule (the other choice is On event), a schedule typed as &quot;every friday 4pm&quot; with a preview of the next runs, Only when, Missed runs (what to do if the Mac was asleep), folder and role, with the Safety settings below" src="docs/screenshots/new-job-light.png">
</picture>

| Field | What it sets |
| --- | --- |
| Prompt | What the agent should do, in Markdown. `ctrl+o` opens it in an editor. Images it links to are attached to every run. |
| When | **Schedule** (default): the schedule ([Schedules](#schedules)), with a preview of the next three runs; `ctrl+p` picks a preset. **On event**: what starts the job instead ([On event](#on-event)). |
| Only when | Conditions a due run must meet, or it's skipped. **Change…** opens the [Only when](#only-when) page. |
| Missed runs | For runs missed while Tern wasn't running or your Mac was asleep: run once when you're back if under 3h late (default), run once however late, or skip them. Not shown for an event job. |
| Folder | Where every run starts. |
| Profile | The omp profile runs use (`omp --profile`): **Default** is omp's own, the others are the folders in `~/.omp/profiles/` that have an `agent/` folder. The role list and the **Ask an AI** check follow it. A job whose profile is later removed is blocked until you pick another. |
| Role | An omp model role such as `@default` or `@smol`, including your project's roles. |
| Runs session | The Tern session this job's runs open in, created when needed; empty (default) uses the session in Settings. A job with its own session opens its runs there even when Settings places runs in background tabs. |
| Approval | **Hands-off** (default), **Ask before commands** or **Ask for everything**. |
| Stop after | The time limit for one run, 5 minutes to 8 hours (default 30 minutes). A run that reaches it is stopped; time your computer spends asleep doesn't count. |
| Stop after spending | A spend cap for one run, such as $2 (default: no limit). omp stops sending requests once the run has spent it, and the run is recorded as *Stopped at its $2 spend cap*. The request in flight can still go past the cap, and a single request can cost more than a small cap. Reopening the run carries on without the cap. Needs omp 18.13.0 or later. |
| Ignore this folder's omp settings | Off by default. For code you don't trust: runs skip the omp settings, prompts, extensions and language servers the folder supplies, and your own omp settings still apply. Needs omp 19.8.15 or later. |
| Active | Off saves the job paused; you can still run it manually. |
| Quiet when nothing to report | In the **Results** group. The agent can say it has nothing to report; those runs show as ✓ quiet and stay silent. |
| Notify me when it has something to report | In the **Results** group. A run that finishes with something to report sends you its summary ([Notifications](#notifications)). While Quiet is off, the same setting reads **Notify me after every finished run**. |

Each run is told it is unattended and to end with a `RESULT:` line, which becomes the run's summary in the manager (`RESULT: [quiet]` when Quiet is on and there's nothing to report). Your `APPEND_SYSTEM.md` (the folder's `.omp/APPEND_SYSTEM.md`, else your own in `~/.omp/agent`, or in `~/.omp/profiles/<profile>/agent` for a job with a profile) still applies to scheduled runs.

When omp is older than a job's spend cap or folder setting needs, that job's runs don't start: each is recorded as blocked with the omp version it needs, and **Settings › Setup** flags omp. Older Agent Scheduler versions refuse to run such a job instead of running it without the cap.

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

### On event

Set **When** to **On event** and the job runs each time something happens, instead of on a schedule. A job has one or the other; switching a saved event job back to **Schedule** removes its trigger. The rows under **When** build a sentence that **When** shows as you change them:

| Event | What you pick | The job runs when | Sentence |
| --- | --- | --- | --- |
| **After a job** | **Job**: another of this computer's jobs. **Match**: Fails, Finishes, Reports something or Any of these. | A run of that job ends that way. Fails includes timing out, Finishes includes runs that report something, and Reports something means it finished and wasn't quiet. | "After nightly-tests fails" |
| **A command finishes** | **Command**: a pattern for the command line. **Match**: Fails (a non-zero exit), Succeeds (exit 0) or Either. **Took at least**: Any time (default) or 1 minute to 1 hour. | A matching command ends that way in a terminal pane. | "When `npm test` fails in ~/app" |
| **An agent finishes** | **Match**: Done, Error or Either. | An agent in a pane stops, done or on an error. | "When an agent finishes in ~/app" |
| **An agent needs you** | Nothing. | An agent in a pane has been waiting for your input for a full minute; one you answer sooner doesn't count. | "When an agent needs you anywhere" |

**Where**, for every event but After a job, is **This folder** (default: the job's folder and the folders below it, judged by the pane's folder) or **Anywhere** on this computer. A command pattern is matched against the whole command line, case included, with `*` standing for any text and `?` for one character: `npm test` matches only `npm test`, while `npm test*` also matches `npm test -- --watch`.

You can also type the trigger into **Schedule**: `when npm test fails`, `when pytest* fails after 5m`, `when an agent finishes here`, `when an agent needs you anywhere` or `after nightly-tests fails`. Confirm it and **When** switches to **On event** with the rows filled in.

- **A run starts about 30 seconds after the event.** More events for the job in those 30 seconds join that run instead of starting others, and the run is told how many followed.
- **Cooldown:** after a run starts, further events for the job are skipped for 5 minutes, as the **Event** row says. Carly, a script or a job file can set another (`cooldown_s`, 1 minute to 24 hours). Skipped events show in the job's details, not in the timeline.
- **Everything a scheduled run obeys still applies:** a paused job or **Pause all** skips the event, Only when conditions are checked, an event while the job's previous run is still going is skipped, and while as many jobs run as Settings allows, the run waits its turn. Approval, Stop after, the spend cap, the folder setting and result notifications work as for any run. An event that Only when or a limit skipped doesn't start the cooldown.
- **Runs never trigger runs through their tabs:** commands and agents in Agent Scheduler's own run tabs are ignored, during the run and for an hour after it. Only **After a job** follows runs. A job can't follow itself, saving one that would close a loop is refused with the loop named ("That would make a loop: weekly-report → nightly-tests → weekly-report."), and a chain stops after three jobs have followed one another: in A → B → C → D → E, E's run is skipped as *too many jobs in a chain*.
- **Events that happen while Tern isn't running are lost;** nothing catches up, and Missed runs doesn't apply. Command events need Tern's shell integration in that pane, and a command that was already running when Agent Scheduler loaded isn't seen. Only this computer's panes and jobs count ([Remote hosts](#remote-hosts)).
- **What the run is told:** the event's facts, in its `trigger.md`, fenced as untrusted data: the command line, exit status, duration, folder and pane; or the agent's outcome, pane title and folder; or the other job's name, outcome and summary. Never the pane's output. Its instructions say an event started it, and an **Ask an AI** condition is told which event.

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

For example, a nightly review that should only run after someone pushed: set **When** to `daily 02:00`, then on **Only when** turn on **New commits** and pick `main`. Nights with nothing new show up in history as one folded "Skipped N times" row. Skipped runs are quiet: they're listed in history with the reason, and nothing notifies you. A condition that can't be checked (not a git folder, a script that fails) blocks the run and tells you; after three in a row the job pauses. [docs/conditions.md](docs/conditions.md) covers each condition in detail, including the script protocol and how Ask an AI decides.

## The manager

Runs and jobs are described in the same words everywhere: needs you, running, queued, finished, quiet, failed, timed out, blocked, skipped, missed, stopped, paused, needs fixing and, for an event job between events, waiting for event. The header counts active and running jobs and shows the next run; runs that need you add a **⚠ N needs you** button there that jumps to the next one, as `a` does. The default **Timeline** lists:

- **New results** since you last looked, failures first at every count. More than eight fold into one summary per job, with failures still listed one by one. When nothing is new, one line says so ("Nothing new since 08:00.").
- A **Now** rule, with any run in progress on it. It only appears when something is above it or on it.
- **Each active job** at its next run, then paused, manual-only and broken jobs at the bottom. Event jobs follow the timed ones under **Next runs** and show their sentence ("When `npm test` fails in ~/app") where a countdown would go, or **waiting for event** in a narrow pane.

New results keep their edge until you select them and move on, or until you leave the manager after using it. Press `s` or click **Mark all seen** to clear them sooner. A failure marker stays on the job until its next success. **Pause all** (`P`) shows **All jobs paused** in the header, a pinned line with **Resume all**, and the next runs under **Paused: would run next**. A next run less than an hour away counts down live, and every other time in the manager is redrawn each minute.

At 150 columns or wider, the selected job's details sit beside the list; Enter moves to its runs and Escape returns to the jobs. In narrower panes, Enter opens the details full-width. Each window, phone or web tab showing the manager fits it to its own width: a narrow one puts the details under the list, and on a phone a result wraps to two lines: its time, name and outcome, then its summary.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/job-details-dark.png">
  <img alt="A wide manager with the timeline on the left and the selected job's details on the right: a one-line total of its runs (7 runs · 6 finished · 1 missed), its latest result, schedule, folder, agent and prompt, and one line per recent run with its outcome, summary, model, duration and cost" src="docs/screenshots/job-details-light.png">
</picture>

Job details show the totals on one line ("5 runs · 4 finished · 1 failed", with missed and skipped runs counted separately), a run in progress on its own line ("● Running since 09:19" with **Open run**), the latest result, the job's settings and prompt, and one line per recent run with its outcome, summary, model, duration and cost. Under **Pause all** the status line turns to the warning tone and reads **Ⅱ Paused (all jobs) · would run tomorrow 09:00**, or **Ⅱ Paused (all jobs) · events are skipped** for an event job.

An event job's details read **◇ Waiting for event**, show its sentence as **When**, and add **Last event** (the event that last started a run, and when, or *None yet*) and **Last skipped** (the last event it skipped, when, and why: cooldown, limit reached, Only when said no, paused or too many jobs in a chain). Only when reads *Always runs on the event* when no condition is on, and there's no Missed runs. A run an event started reads *(event)* after its time in Recent runs, and its expanded card says what started it: "Started by `npm test` failed in pane 3", with "and 2 more" when more events joined it.

The dock under the list holds the selected job's actions: Open, Run now, Edit, Pause and **More ▾** (Duplicate, Check conditions, Open prompt file and Delete); on a phone it's Open, Run now and More. What an action did shows on the manager's notice line rather than in a toast.

| Key | Does |
| --- | --- |
| `enter` | Open the job, or the tab of a run that needs you |
| `n` / `e` / `c` | New / edit / duplicate |
| `p` | Open the job's prompt in an editor |
| `r` | Run now |
| `x` | Stop the run in progress (confirm with `x`, `y` or `enter`) |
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

These keys are the same on both keymaps. Each is a command under **Agent Scheduler manager** in **Settings › Keyboard**, where you can rebind it; the manager's buttons, menus and help then show your key. They act only while the manager has focus, and never while you type in a text field. While the manager has focus, the palette lists them too. `j`/`k`, `g`/`G`, the arrows and `esc` move around and can't be rebound. In the browser and on iPhone and iPad the default keys work, but keys you bind don't.

Right-click a job, result or run, or long-press it on a phone or tablet, for a menu of the same actions with their keys: Open, Open run, Stop run, Run now, Edit, Pause or Resume, Duplicate, Check conditions, Open prompt file and Delete. A run in a job's details offers Open run (or Resume run), its last message and Stop run. Choosing Delete arms it, as the first `d` does, and the dock's button then reads **Delete *job*?**; choose it, or the menu's Confirm delete, to delete.

Text fields in the job form and in Settings open in a card and edit like any text field: click to place the caret, drag or `shift`+arrows to select, copy and cut, and `cmd+z` (`ctrl+z` on a PC keyboard) to undo. On a phone, autocorrect and dictation work in them too.

### Palette commands

| Palette command | Apple keyboard | PC keymap |
| --- | --- | --- |
| **Open manager** | `ctrl+alt+shift+m` (or `ctrl+alt+shift+s`) | none |
| **New job…** | `ctrl+alt+shift+j` | none |
| **New job from selection…** (the selected text becomes the prompt) | none | none |
| **Run a job now…** | `ctrl+alt+shift+r` | none |
| **Change a job…** (pause or resume, rename, change the schedule or role, allow quiet results, **Notify me of results** or **Don't notify me of results**; **Something else…**, such as approval, prompt, folder or Only when, opens the job's Edit form, saving nothing until you do; so do an event job's **Change trigger** and a new schedule typed as an event, like `when npm test fails`; delete jobs in the manager) | none | none |
| **Pause or resume a job…** | none | none |
| **Open a job…** (its details in the manager) | none | none |
| **Recent runs…** (runs in progress, then recent ones; opens the picked run as the widget's **Open** does) | none | none |
| **Stop a run…** (asks first, as the manager does) | none | none |
| **New job from this pane's command…** (the New job form for a job that runs when the focused pane's last command finishes again: that command as the pattern, in the pane's folder, matching failures if it last failed and any finish otherwise; nothing is saved until you save) | none | none |
| **Quick add…** (one line, such as `weekdays 9am: review open PRs` or `when npm test fails: find the cause`) | none | none |
| **Go to run that needs you** | `ctrl+alt+shift+a` | none |
| **Reload** (reloads only this plugin) | none | none |

On the PC keymap, Tern's own actions use these keys, so the commands have no default shortcuts. Bind your own in **Settings › Keyboard**; a key you bind there also wins on an Apple keyboard. Agent Scheduler's notices name whichever key is in effect.

**Quick add…** saves a job at once from one line: when it runs, a colon, then what the agent should do. When can be a schedule or an event, as you'd type it in the form ([On event](#on-event)): `when npm test fails: find the cause`, `after nightly-tests fails: summarise what broke`. It runs in the focused pane's folder, on that pane's host, with the same defaults as Carly's jobs: a name from the prompt, `@default`, and your default approval and limits. Its placeholder names the folder and the approval the job will get. A line it can't read says why, and nothing is saved. Once saved, a toast names the job and its approval ("Added standup · Hands-off"), then when it next runs and its folder, or an event job's sentence; for a Hands-off job it's a warning that starts with "Runs commands and edits files as you". To change anything else, open the job afterwards.

## Settings

Press `,` in the manager, or pick **Agent Scheduler: Settings** in the palette. Settings fills the manager's pane; `esc` or **Close** goes back.

| Section | What's there |
| --- | --- |
| Status | Whether Agent Scheduler is ready to run jobs, and what to fix if it isn't. It also says whether jobs run after a restart: they do only while Tern's **Start at login** is on. |
| Display | **Time format** (automatic, 12- or 24-hour, used everywhere including notifications and Carly), **Layout** (Timeline, or the **Classic job list** grouped into Needs you, Needs fixing, Running, Next runs and Paused & finished), and **New results** (fade once you've selected a result or left the manager, or stay until you mark all seen). |
| Where runs start | Which session runs appear in, its name, and whether it comes to the front. |
| Limits | How many jobs run at once (2); how many finished run tabs to keep (5: older ones are closed once you aren't using them, and their sessions can still be resumed); how late a missed run may still start; and **Keep awake during runs**: Off, While plugged in or Always. It holds your computer awake while a run is in progress (`caffeinate` on macOS, `systemd-inhibit` on Linux). New installs start at While plugged in; if you used Agent Scheduler before it existed, it's Off until you turn it on. |
| Setup | omp's path, if it's somewhere unusual, the data folder, and **Version**: the Agent Scheduler version and commit you're running. **Copy** puts them on the clipboard with Tern's and omp's versions, for bug reports. |

## Notifications

Notifications come from Tern, under its name. While Tern is the active app you get a toast instead, and with no Tern window open Agent Scheduler sends it itself. Click one to go to the run: Tern comes forward on its tab, or the run's session resumes in a new tab if that tab has closed. A notification is taken back once you answer the run or mark it seen.

| When | You get |
| --- | --- |
| A run waits for your approval or answer | Tern's own **Needs attention** notification (**Settings › Agents › Notifications**, on by default), so Agent Scheduler doesn't send a second one. Turn that off to get Agent Scheduler's, which reminds you once more after 30 minutes. |
| A run fails, times out or is blocked | One notification for the first failure in a row. After three in a row the job pauses itself and tells you. |
| A run stops at its spend cap | "*job* hit its spend cap". It doesn't count toward the three: the cap already limits what each run spends. |
| A run finishes, with **Notify me when it has something to report** (or **after every finished run**) on | "*job* has something to report", with the run's summary. Quiet runs don't send it. |

With **Quiet when nothing to report** and a cheap **Your own check** condition, that setting makes a job silent until something happens: most runs are skipped before omp starts, runs that find nothing end quiet, and the first with news alerts you.

## Carly

Ask Tern's assistant to create, list, run, pause or change jobs, or to check a job's conditions, for example *"Schedule a job called standup-notes in ~/Dev/app every weekday at 9am that summarises yesterday's commits, only when there are new commits on main."*

She lists every host's jobs, and a job she creates without a folder goes to the focused pane's host and folder. She can turn on **Quiet when nothing to report** and **Notify me when it has something to report**, and changes a job's name, schedule, event trigger, role, quiet results, result notifications and pause directly, and so does a change that only tightens a job: a new or lower spend cap (**Stop after $X**), or turning on the untrusted-project setting. For anything else, such as approval, prompt, folder, Only when, a higher cap, removing the cap or turning untrusted project off, she opens the manager's Edit form with the change filled in, and nothing changes until you save it there.

Ask her for a draft (*"draft a nightly test job for ~/Dev/app"*) and she opens the New job form filled in instead of creating the job; nothing is saved until you save it. She can also list a job's recent runs, with when each ran, how it went, a one-line summary and its cost.

She can give a job an event trigger ([On event](#on-event)) instead of a schedule, with `on` (*"when npm test fails in ~/Dev/app, have an agent find the cause"*), or switch a job between the two. A host older than 0.18.0 can't run event jobs, so she's told to update Agent Scheduler there first.

With each request, Agent Scheduler tells Carly to use it, rather than her own scheduled tasks, for agent work in a folder that repeats or takes longer than three minutes, and to confirm a job's details with you before creating it. For work each time a command fails, an agent finishes or another job ends, she's told to give the job an event trigger rather than set up a watch of her own that runs it.

What Carly tells you about a job or run comes with a link. Clicking it opens the job in the manager, or the run as its **Open** button does. Links only open things: they never run, change or approve a job, so one printed by a run's own output is safe to click.

> [!NOTE]
> Jobs Carly creates are active immediately with the default approval (Hands-off), and Carly can't delete them; delete them in the manager. You get a toast and a desktop notification, and the manager marks them `by Carly`.

## From a script

Scripts, CI jobs and other agents can create a job by dropping a JSON request file into the data folder (see [Your data](#your-data)), and read the answer from a reply file:

```json
{ "format": 1, "kind": "script_create", "reply": "k3x9a2bc7q1m", "source": "mytool",
  "name": "nightly-tests", "prompt": "Run the test suite and summarise any failures.",
  "when": "weekdays 2am", "folder": "~/Dev/app",
  "only_when": { "new_commits": true, "branch": "main" } }
```

As with Carly, the job is active immediately with your default approval. From 0.19 a request can also pick an omp `profile`, a stricter `approval` (never looser than your default) and `overlap` (`skip`, `queue` or `parallel`). From 0.20 it can list up to 8 omp `extensions` (full paths) that each run loads with `omp -e`; the job's details show them, and a run whose extension is gone is blocked. From 0.21 it can name the Tern `session` the job's runs open in (instead of the one in Settings; the form's **Runs session** row) and set `notify` to `off` so Agent Scheduler sends no notifications about its runs. To run it on an event instead ([On event](#on-event)), leave out `when` and add an optional `on` field (Agent Scheduler 0.18.0 and later; older versions refuse the request):

```json
"on": { "event": "command", "pattern": "npm test", "outcome": "failed" }
```

From 0.20 a `script_runs` request reads a job's runs, by `job_id` or by the `source` that made them: each run's state, reason, times, cost, summary and omp `session_id` and session file, newest first. A run's session id exists only once it starts, so this is how a script finds it:

```json
{ "format": 1, "kind": "script_runs", "reply": "q7w2e9r4t1y8", "source": "mytool", "limit": 5 }
```

From 0.21 a script controls the jobs it made (by its `source`): `script_list` lists jobs with their state, `script_pause` pauses them (the manager shows **Paused by** `<source>`, and its **Resume** still works), `script_resume` resumes only what that source paused, and `script_run_now` starts a run and answers with its `run_id`. `script_info` answers with the version and every kind and field it accepts:

```json
{ "format": 1, "kind": "script_info", "reply": "i5n3f8o2x7c1" }
```

[docs/script-api.md](docs/script-api.md) has a complete shell example, every field, the reply formats and the file naming rules.

Request files are only for scripts: `script_create`, `script_runs`, `script_list`, `script_pause`, `script_resume`, `script_run_now` and `script_info` are the kinds applied (older versions delete a kind they don't know without a reply). Tern windows talk to Agent Scheduler directly.

### Job files

To have someone review a job before it exists, write it to a file named `<anything>.agent-job.json`, with the same fields as a script request, `on` included, but without `format`, `kind`, `reply` and `expires`:

```json
{ "name": "nightly-tests", "prompt": "Run the test suite and summarise any failures.",
  "when": "weekdays 2am", "only_when": { "new_commits": true, "branch": "main" } }
```

`tern open nightly.agent-job.json`, Finder's **Open With › Tern**, clicking the file's path in a terminal, or **Open With › Agent Scheduler** in the Files pane opens it as the New job form, filled in. Nothing is saved until you press **Save**. Without `folder`, the job runs in the file's folder; `source` is ignored, since the job is yours once you save it. A field the form doesn't know, or one of the wrong type, shows an error naming the file instead. Opening the file from the palette or the Files pane, or dropping it on the window, still opens it as text, so you can edit it.

## Remote hosts

Jobs run on the machine the plugin is installed on. To schedule runs on a remote host you've attached in Tern, install the plugin there too (run the install command in a pane on that host). Each host keeps its own jobs and manager, which **Open manager** and **New job…** open while you're in one of that host's sessions.

Each host's event jobs react only to that host's own panes and jobs: a command or agent on devbox triggers devbox's jobs, never this computer's, and **After a job** follows a job on the same host. The pickers show another host's event jobs with their sentence, under that host. Quick add, **New job from this pane's command…**, **Change a job…** and Carly refuse an event trigger for a host that runs Agent Scheduler older than 0.18.0 and ask you to update it there first.

Notifications (which name the host, as in "nightly on devbox failed"), the widget card's actions, palette commands and Carly cover every attached host that runs Agent Scheduler 0.14.0 or later. The pickers group jobs and runs by host and act on that host; the card acts on the host whose card it is. The widget shows the focused pane's host when that host runs 0.10.0 or later. A host with an older Agent Scheduler shows as out of date (you're told once), and its runs don't show here until you update it there. Each host still notices when its own runs need you.

## Good to know

- **In the browser (`tern web serve`) and on iPhone and iPad,** the manager works, but palette commands, the widget, notices of runs that need you and Carly's job tools need a desktop Tern window.
- **With several Tern windows,** each window has its own sessions. A run you start (manager, palette or Carly) opens in that window's **Scheduled runs** session, and scheduled runs open in the window you last used Agent Scheduler from (the first window until you have). **Open run** shows a run's tab in whichever window holds it; a tab can't move between windows, so if it's in another window the manager says so. A run whose tab is gone reopens in the window you opened it from.
- **Agent Scheduler paused · it ran too long** in the widget means Tern paused one of the plugin's hooks for exceeding its time budget. It resumes on its own within seconds to minutes; click it to reload the plugin sooner.
- **scheduler stalled** means the scheduler hasn't ticked lately, so due runs aren't starting. If Tern paused it, it resumes on its own; otherwise run **Agent Scheduler: Reload** from the palette.

## Your data

Jobs, prompts and run history live in Tern's plugin data folder (**Settings › Setup › Data folder**): `~/Library/Application Support/Tern/plugin-data/tern-agent-scheduler/` on macOS, `~/.local/state/tern/plugin-data/tern-agent-scheduler/` on Linux. If its files are ever damaged, the manager offers **Start fresh**, which moves them into the folder's `backups/`. `intents/` and `replies/` hold script requests and their answers ([From a script](#from-a-script)). Any other kind of request there, such as one a window running an older version left during an update, is deleted without being applied.

`meta.json` in the data folder records which version of Agent Scheduler last used it; **Settings › Setup › Version** shows the one you're running. When you update, the new version copies your jobs, settings, run history and prompts into `backups/<previous version>-<time>/` as it starts (`unknown` for data from 0.12.3 or older). The three newest backups are kept.

> [!WARNING]
> Anything that can write to the data folder can create jobs or change what they run, including Hands-off ones. Keep it private to your user.

Agent Scheduler makes no network requests of its own; your runs use omp and whatever your prompts ask for. To uninstall, run `tern plugin remove tern-agent-scheduler`; delete the data folder to remove your jobs and history too. To go back to an earlier release, install 0.12.4:

```sh
git clone --branch v0.12.4 https://github.com/bmanturner/tern-agent-scheduler <dir> && tern plugin install <dir> --force
```

Go back no further than 0.12.4: 0.12.3 and older can't safely read data a newer version wrote. 0.12.4 lists a job that needs a newer version under **Needs fixing** instead of running it, and if a newer version saved the data in a new format, it pauses every job and changes nothing until you reinstall that version.

## Develop

You need [Bun](https://bun.sh):

```sh
git clone https://github.com/bmanturner/tern-agent-scheduler
cd tern-agent-scheduler
tern plugin link .   # Tern reloads the plugin when a file changes
bun install && bun run test
```

- `bun run test` runs the plugin's Luau against fake `tern` and `omp` binaries (no Tern needed) and compares the output with `test/golden/`; `--update` rewrites those after an intended change.
- `bun run test:tern` also runs the scenarios in `test/scenarios/` in a real, isolated headless Tern (set `TERN_BIN` to test with a Tern other than the one on your PATH).
- `bun run test:e2e` runs end-to-end checks on a throwaway Tern daemon with its own HOME and omp folder, never touching your Tern or omp setup.
- `bun run check` runs static checks: the Luau type check, that `tern.d.luau` is current, that the CSS uses only variables Tern supports, and that every place naming the Tern version agrees.

- **Host half** (`host.luau`, `lib/runner.luau`): the clock, launching, the widget-bar widget (`lib/host_widget.luau`), reopened run chats (`lib/reopen.luau`) and Only when checks (`lib/cond_eval.luau`).
- **Window half** (`window.luau`): palette commands, the status segment, run observation and Carly.
- **Manager** block: `blocks/manager.luau`, with `lib/mgr_*.luau` and `manager.css`.

[`docs/architecture.md`](docs/architecture.md) is the current overview; older design notes are kept in [`docs/history/`](docs/history/).

Bug reports and pull requests are welcome in [GitHub issues](https://github.com/bmanturner/tern-agent-scheduler/issues). CI runs `bun run test` and `bun run check` on every pull request and push to `main`, skipping the checks that need Tern.

## License

[MIT](LICENSE)
