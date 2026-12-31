# Architecture

How Agent Scheduler is put together today, for contributors and coding agents. The [README](../README.md) describes what users see; [AGENTS.md](../AGENTS.md) holds the working rules (Tern version, releasing, public contracts, window budget). The notes in [history/](history/README.md) explain past decisions but don't describe the current code.

## Two halves and the manager block

Tern runs a plugin in two Luau VMs, both declared in `plugin.toml`:

- **Host half** (`host.luau`), one per machine, inside Tern's session daemon. It defines the blocks listed under `[[blocks]]` in `plugin.toml` (a block whose module fails to load becomes a stub that shows the error), starts the `message` listener (`lib/ops.luau`), then loads the runner (`lib/runner.luau`): the clock that owns every job, run and data file. The host keeps running with no window open.
- **Window half** (`window.luau`), one per Tern window. It registers palette commands (`lib/commands.luau`), the status segment and toasts (`lib/status.luau`), Carly exports (`lib/carly.luau`) and the plugin's links (`lib/routes.luau`). It holds no job data of its own: it reads each host's published snapshot and sends requests to the host half. It does nothing on iOS.
- **Manager block** (`blocks/manager.luau`, styles in `manager.css`): the list, detail, form and Settings views. Blocks run in the host half, so the manager calls `lib/jobs.luau` and the runner in-process; the host is the single writer of every data file. Its views live in `lib/mgr_*.luau`. It also opens `*.agent-job.json` files (the `files` entry in `plugin.toml`) as a filled-in, unsaved New job form (`lib/jobfile.luau`).

## Module map

Host engine:

- `lib/runner.luau`: the clock. One pump every `PUMP_MS`: intents, then daemon events, then a slow tick (due scan, liveness, housekeeping, heartbeat), then advance runs (admission, timeouts, debounce), then flush dirty state. Also registers the host hooks (`reopen`, `pane_exited`, `widget_action`, `process_exit`, `unload`), publishes, and is the API every caller uses (the manager, the ops); the work it orchestrates lives in `lib/run_*.luau`:
  - `lib/run_state.luau`: the shared state (`S`: runs in flight, their tracking records, the pump's bookkeeping) and small helpers every `run_*` module uses (clock, logging, windows, closing a run's pane).
  - `lib/run_due.luau`: claims (persisted before anything acts on a run), the due scan and the cached next due time; restores in-flight runs at load.
  - `lib/run_launch.luau`: preflight, "Only when" conditions, overlap, the concurrency cap, catch-up spacing and the hand-off to the launch queue; relaunches lost launches.
  - `lib/run_track.luau`: liveness and reconcile against Tern's state, the pane cap, the daemon's event stream, and advancing runs (time limits, needs you, idle finish, no response, the session-tail rule).
  - `lib/run_finish.luau`: session facts per run (summary, cost, what omp waits for) and how a run ends (turn ended, time limit, spend cap, program exited).
  - `lib/run_live.luau`: the live view of a run in progress for manager rows and details.
  - `lib/run_outcome.luau`: `transition`, and what a terminal state sets off: the job's last run, streak, incident and auto-pause, notifications, "after a job" triggers, the after-run pane close.
  - `lib/run_clock.luau`: gaps, clock steps and sleep (a run's time limit counts time awake only).
  - `lib/run_house.luau`: hourly housekeeping (retention, trash, drafts, unlinked prompt images).
  - `lib/run_setup.luau`: the Settings › Setup rows and their re-check.
  - `lib/run_focus.luau`: showing a run's pane, or resuming its session in a new tab.
- `lib/jobs.luau`: jobs, per-job state, settings, prompt files and trash; create, update, delete.
- `lib/store.luau`: every file under the data folder: per-file write lanes, backup-then-write, size caps, format checks.
- `lib/ledger.luau`: run records per job, the allowed state transitions, reason sentences, retention.
- `lib/meta.luau`: `meta.json` and `backups/`.
- `lib/snapshot.luau`: the read model for windows (`snapshot.json`, kv `hot`).
- `lib/policy.luau`, `lib/schedule.luau`, `lib/cron.luau`: pure scheduling: due slots, catch-up, text to schedule record, cron in local time.
- `lib/cond_eval.luau`: evaluates "Only when" conditions and keeps their watermarks ([conditions.md](conditions.md)).
- `lib/triggers.luau`: event triggers (a job's `on`): queues events from its sources, matches them against jobs, drops the plugin's own run panes and a job's own events, stops job chains at depth 3, holds "needs you" for 60 s, debounces 30 s, applies the cooldown and claims runs with trigger `event`; its queue lives in `state.json`.
- `lib/launcher.luau`: the launch queue and every file and argv of a run.
- `lib/bins.luau`, `lib/roles.luau`: absolute `tern` and `omp` paths; omp model roles and folder approval allows per folder (both cached in `cache.json`).
- `lib/tern_state.luau`: the one reader of `tern ls --json` and `tern inspect --json`.
- `lib/daemon_events.luau`: the long-lived `tern events` child.
- `lib/session_tail.luau`: run facts (summary, cost, session file) read from omp's session JSONL.
- `lib/reopen.luau`: the host `reopen` filter.
- `lib/ops.luau`, `lib/intents.luau`: the host's operations and the script file channel.
- `lib/notify.luau`: notification decisions, dedupe and the host's own fallback banner.
- `lib/host_widget.luau`: the widget-bar widget, drawn by the host.
- `lib/keepawake.luau`: keeps the computer awake while runs are in flight.
- `lib/images.luau`, `lib/untrusted.luau`: prompt image staging; cleaning and fencing of text handed to a model as data.
- `lib/trigger_text.luau` (pure, either half): the words for a trigger ("When `npm test` fails in ~/app") and for the event that started a run.
- `lib/time_host.luau`: resolves the Automatic time format once and caches it.

Window half:

- `lib/link.luau`: requests to a host half over plugin messages.
- `lib/wsnap.luau`: each attached host's snapshot, cached per host.
- `lib/status.luau`: status segment, stall check, toasts, posting notices, marking runs seen.
- `lib/commands.luau`, `lib/carly.luau`, `lib/routes.luau`: palette commands, Carly exports, links and job-file opening.

Manager views (host half):

- `lib/mgr_common.luau`: shared state type and helpers.
- `lib/mgr_list.luau`, `lib/mgr_live.luau`, `lib/mgr_timeline.luau`: the list (classic and timeline layouts) with live run rows and countdowns.
- `lib/mgr_detail.luau`: one job's settings, prompt and recent runs.
- `lib/mgr_form.luau`, `lib/mgr_prefs.luau`, `lib/textfield.luau`: the New job / Edit form and its text fields. `mgr_form` is the form's one entry point; its work lives in `lib/mgr_form_*.luau`:
  - `rows` (row catalog), `model` (form state, seeds, the dirty snapshot, the ctrl+o draft), `when` (schedule preview and the On event rows), `only` (the Only when page), `folder` (folder, roles and branch checks), `valid` (errors by row);
  - `sections` (the Job page's rows), `text` (text editing), `choice` (switches, menus, steppers, pickers), `checks` (Check now), `save` (Save and cancel, changed fields only), `open` (New, drafts, Edit), `snapshot` (reload restore), `view`, `keys` and `mouse`.
- `lib/mgr_sheets.luau`: pickers, confirms, key help and the Settings page.
- `lib/mgr_actions.luau`, `lib/mgr_run.luau`, `lib/mgr_keys.luau`: job and run actions, Run now with a conditions check, single-key actions as rebindable block commands.
- `lib/mgr_history.luau`: per-job run counters that outlive ledger retention.

Shared and pure (loaded by either half, mostly without `tern`):

- `lib/const.luau` (every numeric constant, plus `TESTED_TERN`), `lib/validate.luau` (the one job validator), `lib/conditions.luau` (condition shapes and descriptions), `lib/fmt.luau` and `lib/timefmt.luau` (formatting), `lib/states.luau` (every state's word, glyph and tone, for the manager and the widget), `lib/cards.luau` (error cards), `lib/deeplink.luau` (job and run links), `lib/ids.luau`, `lib/manifest.luau` (reads `plugin.toml`), `lib/platform.luau` (macOS and Linux differences).

## Data files

Everything lives in the plugin's data folder (`tern.plugin.data`) on each host, written only by its host half through `lib/store.luau`:

| Path | Holds |
|---|---|
| `jobs.json` | Every job (`format`, `seq`, `jobs`), including ones this version can't load, written back unchanged |
| `state.json` | Per-job runtime state: cursors, condition watermarks, in-flight runs, manager counters |
| `settings.json` | Defaults, display, limits, manager layout, last looked |
| `cache.json` | Resolved binaries and roles; regenerable, so a damaged or newer one is just rebuilt |
| `prompts/<job id>.md` | Each job's prompt |
| `ledger/<job id>.jsonl` | Run history, one record per run |
| `runs/<job id>/<run id>/` | One run's files (see below) |
| `snapshot.json`, kv `hot` | What windows read; `hot` moves whenever the snapshot changes |
| `meta.json` | The version (and commit) that last used the folder |
| `backups/<version>-<unix>/` | Copies taken before an upgrade, and what Start fresh sets aside; the newest `BACKUPS_KEEP` are kept |
| `intents/`, `replies/` | The script file channel |
| `trash/`, `tmp/` | Deleted prompts; pid files for the events child and the keep-awake inhibitor |

Notices persist in kv `notices`.

Upgrade and downgrade rules:

- Structured files carry `format = 1`. A file with a higher `format` was written by a newer Agent Scheduler: it is never overwritten (except `cache.json`), and Settings › Setup says so. Bump `format` only for a change older versions can't read safely.
- A job that depends on a feature that limits or redirects its runs lists it in `requires` (`validate.sync_requires`, called by every save). A version that meets a name missing from its `validate.KNOWN_FEATURES` keeps the job but never runs it ("Made with a newer Agent Scheduler"). Add a new restricting field to both lists. A job with a restriction also gets a stored-only marker condition so 0.12.3, which predates `requires`, refuses it too.
- A new optional field that only adds behavior (such as `notify_results`) needs no `requires`: an older version ignores it and stays safe.
- On load, `meta.json` missing or older than this copy means an upgrade: the data is backed up, then `meta.json` records this version.
- `min_tern_version` in `plugin.toml` is the one Tern version the plugin is built and tested on; Tern refuses to load it on an older release.

## Launching runs

`lib/launcher.luau` runs one launch at a time from a FIFO queue. For each run it:

1. Writes the run folder `runs/<job>/<run>/`: `prompt.md` (the job's prompt, image links rewritten), `preamble.md` (the run's rules and limits, passed with `--append-system-prompt`), `trigger.md` when an event started the run or conditions collected context, `images/<n>.<ext>`, and `omp.yml`, the per-run settings overlay passed with `--config`. The overlay skips plan review and idle spending in every mode, turns the ask tool off for Hands-off, and neutralises the folder's own approval allows (`roles.approvals`).
2. Ensures the runs session (default "Scheduled runs") and starts `tern new tab|session --json --cwd <dir> --keep-open -- omp …`, then renames and focuses as the job asks.

The omp argv is `--model @<role> --approval-mode <mode> --max-time <limit + backstop> --session-dir <run>/session --append-system-prompt <run>/preamble.md --config <run>/omp.yml`, then `--max-cost` when the job has a spend cap, `--session-id` when pinned, `--allow-home` when the job allows its home folder, and finally `@<run>/prompt.md`, `@<run>/trigger.md` and one `@` per image. No user text enters argv: prompts travel as files, images under plugin-made names. Text the plugin writes for omp has every `@` mention defused (`untrusted.no_mentions`), and collected text is fenced as untrusted data.

An **untrusted run** (job setting `untrusted_project`) adds `--untrusted-project --cwd <folder>` and starts its pane in the run folder, so the project's own omp settings and `.env` are never read. Untrusted and spend-capped jobs are listed in `requires`.

## Tracking runs

A run moves `scheduled → launching → running ⇄ needs_input → finished | failed | timed_out | cancelled` (or `blocked`, `skipped`, `missed` before launch); `lib/ledger.luau` refuses any other transition, and facts are read before a run turns terminal.

- `lib/daemon_events.luau` keeps one `tern events --filter status_changed,pane_exited,pane_closed,pane_hibernated,pane_woke,client_connected,client_left,cwd_changed,title_changed` child for the plugin's lifetime, respawned with backoff. Each start resyncs every pane's agent state; while it runs, the daemon never stops for being idle, so runs carry on with every window closed.
- `lib/tern_state.luau` matches panes to runs (by the `@…/runs/<job>/<run>/prompt.md` argument or the session file omp reports) for liveness and after daemon restarts; the runner polls it every `INSPECT_S` while runs are in flight.
- `lib/session_tail.luau` reads omp's session file and subagent transcripts incrementally through `tail -c +<offset>`, for the summary, the last message and the total cost.
- `lib/reopen.luau`: when Tern reopens an omp chat whose session lives in a run folder, the chat comes back with the run's own flags and overlay, without the prompt (so it isn't sent again) and without `--session-id`.

## Event triggers

`lib/triggers.luau` matches events against jobs with an `on` trigger. Its sources only hand it events through `triggers.event`, which queues them; the host's pump matches them in `triggers.pump`.

- **Commands:** `host.luau` registers the host's `command_started`, `command_finished` and `cwd` events and passes them to `lib/daemon_events.luau`. `command_finished` has no folder, so each finish is paired with the same pane's last start, which carries `cwd`. A finish with no start heard is dropped, and so is the start of a pane that closed or exited.
- **Agents:** the `tern events` stream's `status_changed` becomes an agent state: `working`, `waiting` (`waiting_input`), `done` or `error` (`idle` with that outcome), or `idle`. The pane's folder and title come from the stream's `cwd_changed`/`title_changed`, the host's `cwd` event, a command start, or else `tern.pane.list()`. Only changes are sent: the replay a new child starts with repeats states already known, or gives a pane's first state, which isn't news.
- **Jobs:** the runner sends a job event after it records a run's outcome.

Every source uses one id space: the session daemon's pane ids are the ids `tern new`, `tern ls` and `tern inspect` print, the stream's `pane` and the host events' `pane`. Events carry `pane` as a number and `at` in `os.time()` seconds.

## Messaging between halves

A window reaches a host half only by plugin messages: `lib/link.luau` calls `cx.hosts:send` with `{v = 1, op = …, …fields}`, and the host's `message` hook (`ops.listen` in `lib/ops.luau`) answers exactly once with `{ok = true, rev, …}` or `{ok = false, code, error}`. `sync` returns the snapshot only when its `rev` moved; the other ops run jobs, pause, stop, focus, acknowledge notices, create jobs for Carly and the palette, and so on. Ops are internal and may change; there is no fallback to files, so a delivered but timed-out request is never applied twice.

The file channel (`intents/<t>-<win>-<seq>.json`, answered in `replies/<reply>.json`) accepts only `script_create`, the public script API in [script-api.md](script-api.md). It runs the same op as the message.

## Notifications

The host decides; a window posts. `lib/notify.luau` turns transitions into notices (needs you, failure, paused, and "<job> has something to report" for a finished, non-quiet run of a job with `notify_results`), dedupes them per run and transition, and stores them in the snapshot. A window (`lib/status.luau`) posts each with `cx:notify` or a toast, or skips a needs-you one that Tern's own Needs attention notification covers, then sends `notice_ack`. With no window, or no answer within `notify.FALLBACK_S`, the host posts the banner itself once (osascript or notify-send, title and text as argv). Clicking a notice opens the run; marking the run seen (opening it, or looking at its pane, `pane_alert_changed`) withdraws it.

## Remote hosts

Each host that has the plugin installed runs its own host half with its own data folder and jobs; nothing is shared between hosts. A window lists hosts with `cx.hosts:list()` (this machine first), keeps one snapshot per host (`lib/wsnap.luau`), and sends each request to the host it concerns. Toasts and notices for another host's runs name the host. Links carry `?host=<name>` for a remote job or run (`lib/deeplink.luau`). A host whose Agent Scheduler predates messages shows as out of date. `test/scenarios/05-remote.txt` exercises a loopback remote host.

## Window budget

Every window-half call has a 50 ms budget for the plugin's own Lua (4 ms for chrome formatters such as the status segment); a call over it makes Tern pause that hook, and `pcall` can't catch it (details in [AGENTS.md](../AGENTS.md#window-budget)). So the window half does little work: it reads snapshots the host prepared, the widget bar widget is drawn by the host (a window draws its own only for what the host can't say), a status pass slower than `const.WINDOW_SLOW_MS` is logged, and `window.luau` logs `budget` events and shows *Agent Scheduler paused* while a hook is paused. Heavy work (file reads, `tern` and `omp` calls, decoding) belongs in the host, whose calls get 2 s each (4 ms for the widget's `render`, which only reads an upvalue), and runs asynchronously through `tern.process.run` and off-thread `tern.fs` writes. The `reopen` filter must answer within 50 ms.

## Testing

- **Unit tests** (`bun run test`): `test/check.ts` runs every `test/t*.luau` and `test/runner_*.luau` through `test/run.ts`, which loads `lib/*.luau` and `blocks/*.luau` into a luau-web VM. `runner_*` tests get `test/fake_tern.luau` as the global `tern` (fake fs, processes, timers, kv, hosts); `test/fake_chicago.luau` is a fixed-zone clock. Output is compared with `test/golden/<name>.txt`; `bun test/check.ts --update` rewrites the goldens after an intended change. Saved data from old releases and sample job files live in `test/fixtures/`.
- **Tern scenarios** (`bun run test:tern`): `test/tern.ts` runs `test/scenarios/*.txt` with `tern plugin test` in a hermetic headless Tern, light then dark, and fails on load, handler, budget or style sheet errors and on a `compare` that differs. Scenarios also cover upgrading from and downgrading to the last release.
- **End to end** (`bun run test:e2e`): `test/e2e.ts` starts an isolated Tern session daemon under a temp root, installs a copy of the checkout as a plugin (upgrading from the last release tag), drives it through `script_create` files and `tern` calls, and checks runs, the ledger, notices, a daemon restart and the logs. omp is an offline stub by default; `TAS_E2E_REAL_OMP=1` with a provider API key uses the real omp with a cheap model. It takes a few minutes.
- **Static checks** (`bun run check`): `test/checks/main.ts` type-checks every Luau file against `tern.d.luau` with luau-lsp, checks that `tern.d.luau` matches what the installed Tern writes, that every CSS `var(--…)` is defined, and that the README, `plugin.toml`, `tern.d.luau` and `const.TESTED_TERN` name the same Tern version.
