# Creating jobs from a script

Scripts, CI jobs and other agents can create an Agent Scheduler job by dropping a request file into the plugin's data folder. Tern must be running. Agent Scheduler picks the request up on its next pass, usually within 2–3 seconds, deletes it, and answers in `replies/<reply>.json`. From 0.20 a script can also [read a job's runs](#reading-a-jobs-runs) the same way, and from 0.21 [list, pause, resume and run its jobs](#controlling-your-jobs) and [ask what this version accepts](#what-this-version-accepts).

These requests and their replies are a stable, public format: fields are only ever added as optional ones, and `format` changes only for a breaking change.

```sh
D="$HOME/Library/Application Support/Tern/plugin-data/tern-agent-scheduler"   # macOS
# D="$HOME/.local/state/tern/plugin-data/tern-agent-scheduler"                # Linux
ID=$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 12)
F="$D/intents/$(date +%s)000-mytool-1.json"
cat >"$F.tmp" <<EOF
{ "format": 1, "kind": "script_create", "reply": "$ID", "source": "mytool",
  "name": "nightly-tests", "prompt": "Run the test suite and summarise any failures.",
  "when": "weekdays 2am", "folder": "~/Dev/app",
  "only_when": { "new_commits": true, "branch": "main" } }
EOF
mv "$F.tmp" "$F"
for _ in $(seq 20); do [ -f "$D/replies/$ID.json" ] && break; sleep 0.5; done
cat "$D/replies/$ID.json"
```

## The request

The request is one JSON object:

| Field | |
| --- | --- |
| `format` | `1` |
| `kind` | `"script_create"` |
| `reply` | Required. Exactly 12 lowercase letters and digits; names the reply file. Make it unique per request: nothing checks, and a reused ID overwrites the earlier reply. |
| `prompt`, `when`, `folder` | Required. What the agent should do, the schedule as you'd type it in the form, and the project folder (a full path or `~/…`). Your home folder itself is refused; pick a project folder. A request with `on` leaves out `when`. |
| `on` | Optional object, from 0.18: run the job on an event instead of a schedule, described below. A request can't have both `on` and `when`. Earlier versions refuse the field. |
| `name` | Optional. When missing, it's made from the prompt's first five words, with `-2`, `-3` and so on added if that name is taken. |
| `role` | Optional omp role, e.g. `@smol`; `@default` when missing. |
| `profile` | Optional, from 0.19. The omp profile runs use (`omp --profile <name>`): a folder in `~/.omp/profiles/` that has an `agent/` folder inside. `default` or missing: omp's default profile. A profile that doesn't exist is refused, and the role must exist in that profile. Earlier versions refuse the field. |
| `approval` | Optional, from 0.19. `always_ask` (**Ask for everything**), `write` (**Ask before commands**) or `yolo` (**Hands-off**). It can't be looser than your default approval in Settings (`always_ask` is the strictest, `yolo` the loosest); a looser one is refused. Your default when missing. Earlier versions refuse the field. |
| `overlap` | Optional, from 0.19. What a run that comes due while the job's previous run is still going does: `skip` (the default), `queue` (it waits for that run to end) or `parallel` (it starts anyway). Earlier versions refuse the field. |
| `extensions` | Optional, from 0.20. A list of up to 8 omp extensions each run loads (`omp -e <path>`), on top of the ones omp finds itself: full paths or `~/…`, each a file or a folder (omp reads a folder's `omp.extensions` manifest or its `index.*`), each listed once. A path that doesn't exist is refused. They also load for a job with `untrusted_project`: they're yours, not the folder's. A run whose extension is gone when it starts is blocked with the reason. An empty list is the same as none. Agent Scheduler 0.19 and earlier show such a job as needing fixing instead of running it without them, and refuse the field. |
| `session` | Optional, from 0.21. The Tern session the job's runs open in, 1–40 letters, digits, spaces, `.`, `_` or `-` (the rule for **Session name** in Settings, under **Where runs start**). It's created when a run needs it. Runs open there even when Settings places runs in background tabs. Empty or missing: the session in Settings (**Scheduled runs** by default). Earlier versions refuse the field; a job saved with it opens its runs in their Settings session on 0.20 and earlier. |
| `notify` | Optional, from 0.21. `"issues"` (the default) or `"off"`: whether Agent Scheduler sends its own notifications about the job's runs (failed, paused after failures, waiting for you, and `notify_results`' results). With `"off"` it sends none, for a tool that raises its own. Earlier versions refuse the field. |
| `quiet_ok` | Optional `true` or `false`: **Quiet when nothing to report**. |
| `notify_results` | Optional, from 0.17. `true` or `false`: **Notify me when it has something to report**. With `true`, each run that finishes and isn't quiet sends a notification titled `<job name> has something to report` with the run's summary. Earlier versions refuse the field. |
| `only_when` | Optional object, described below. |
| `max_cost` | Optional, from 0.16. A spend cap in US dollars, `0.01` to `1000`: each run stops sending model requests once it has spent this. The request in flight can still go past it. Needs omp 18.13.0 or later; with an older omp the job's runs don't start. Earlier versions refuse the field. |
| `untrusted_project` | Optional, from 0.16. `true` runs ignore the settings, prompts, extensions and language servers the folder gives omp, for code you don't trust. Needs omp 19.8.15 or later; with an older omp the job's runs don't start. Earlier versions refuse the field. |
| `source` | Optional. Your tool's name, 1–24 letters, digits, `-` or `_`; the manager marks the job `by <source>` (`by script` without one). |
| `expires` | Optional unix seconds. A request still waiting after that is refused instead of applied late. |

Any other field is refused, so a typo can't quietly make a job you didn't ask for. The job is active immediately, with your default approval (**Hands-off** unless you've changed it in Settings) unless the request asks for a stricter one. You get a toast and a desktop notification, as with Carly.

### `only_when`

Every key is optional, and an unknown key is refused like an unknown top-level field.

| Key | |
| --- | --- |
| `new_commits` | `true` or `false`: run only when the branch has new commits. |
| `branch` | The branch to watch; the folder's current branch when missing. |
| `folders` | Only count commits touching these folders: a list, or comma-separated text. |
| `days` | `weekdays`, `weekends`, `every day` (or `daily`), or days such as `mon,wed`. |
| `from`, `to` | Times of day such as `09:00` or `6pm`. |
| `quiet_hours` | `true` runs outside `from`–`to` instead of inside it. |
| `max_runs`, `max_usd`, `per` | Run or spend limit, per `day` or `week`. |
| `ask`, `ask_model` | A question for a model to answer before each run, and the role it uses. |

See [conditions.md](conditions.md) for how each condition behaves.

### `on`

The job runs each time the event happens on this computer, instead of on a schedule. Events that happen while Tern isn't running are lost; nothing catches up. An unknown key is refused.

| Key | |
| --- | --- |
| `event` | Required. `"job"`: another job's run ended. `"command"`: a command finished in a terminal (needs Tern's shell integration). `"agent_done"`: an agent in a Tern pane finished. `"agent_needs_you"`: an agent in a Tern pane has been waiting for you for a minute. |
| `job` | For `"job"`, required: the job it follows, by its ID or its name. Not the job itself, and not one that would close a loop of jobs following each other. |
| `outcome` | For `"job"`: `"failed"`, `"finished"`, `"reported"` (finished and not quiet) or `"any"`. For `"command"`: `"failed"` (a non-zero exit), `"finished"` (exit 0) or `"any"`. For `"agent_done"`: `"failed"` (ended in an error), `"finished"` or `"any"`. |
| `pattern` | For `"command"`, required: the command line to match, up to 200 bytes, with `*` as a wildcard, e.g. `npm test` or `pytest*`. |
| `min_ms` | For `"command"`: only commands that took at least this many milliseconds. |
| `scope` | Not for `"job"`. `"folder"` (the default): only events in the job's folder and the folders below it. `"anywhere"`: on the whole computer. |
| `cooldown_s` | After a run starts, events for the job are skipped for this many seconds, 60 or more; 300 when missing. |

```json
"on": { "event": "command", "pattern": "npm test", "outcome": "failed" }
```

## The reply

On success, the reply is `{"format":1,"ok":true,...}` with `job_id`, `name`, `when`, `next` (text), `next_at` (unix seconds; missing for manual-only jobs), `folder`, `role`, `approval`, `only_when`, `quiet_ok` and `source`, and, from 0.16, `link`.

| Field | |
| --- | --- |
| `link` | Optional. A link to the new job, `tern-tern-agent-scheduler:job/<job_id>`. Following it in Tern (for example as an OSC 8 hyperlink your tool prints in a pane) opens the job in the manager; it never runs or changes the job. Missing from older versions' replies. |
| `max_cost`, `untrusted_project` | Only when the request set them, from 0.16: the spend cap as saved (rounded to cents), and `true`. |
| `notify_results` | Only when it is on, from 0.17: `true`. |
| `profile` | Only for a job that runs under a named omp profile, from 0.19: its name. |
| `extensions` | Only for a job with extensions, from 0.20: their full paths, as saved. |
| `session` | Only for a job with its own runs session, from 0.21: its name, as saved. |
| `notify` | From 0.21: `issues` or `off`, as saved. |
| `overlap` | From 0.19: `skip`, `queue` or `parallel`, as saved. |
| `on` | Only for a job with an event trigger, from 0.18: the trigger as saved, with `job` as the followed job's ID. Its `when` is then the trigger in words, like ``When `npm test` fails in ~/app``, `next` is `on its event`, and `next_at` is missing. |

To have a person review a job before it's created, write the same fields to a [job file](../README.md#job-files) instead.

On failure, it's `{"format":1,"ok":false,"error":"..."}` with the message the form would show.

Read the reply right away. Replies are cleaned up by an hourly pass, between one and two hours after they're written.

## Reading a job's runs

From 0.20, a `script_runs` request reads a job's runs: their state, how they ended and their omp session, for example to follow a run in the session's file or resume it with `omp --resume <session_id>`. A run's session id is made when it starts, so the `script_create` reply can't carry it: ask for the job's runs once it has run. It only reads Agent Scheduler's run history; it never starts, stops or changes anything.

Agent Scheduler 0.19 and earlier delete a `script_runs` request without a reply, so give up waiting after a few seconds.

```sh
# D: the data folder, as in the first example
ID=$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 12)
F="$D/intents/$(date +%s)000-mytool-1.json"
echo '{ "format": 1, "kind": "script_runs", "reply": "'"$ID"'", "source": "mytool", "limit": 5 }' >"$F.tmp"
mv "$F.tmp" "$F"
for _ in $(seq 20); do [ -f "$D/replies/$ID.json" ] && break; sleep 0.5; done
cat "$D/replies/$ID.json"
```

| Field | |
| --- | --- |
| `format` | `1` |
| `kind` | `"script_runs"` |
| `reply` | Required, as for `script_create`. |
| `job_id` | The job whose runs to read, as `script_create`'s reply gave it. Any job, whoever made it. |
| `source` | Every job a `script_create` request with this `source` made. With `job_id` too: that job, only if that source made it. A request needs `job_id`, `source` or both. |
| `since` | Optional unix seconds: only runs created or ended at or after it. |
| `limit` | Optional, 1 to 50 runs; 20 when missing. |
| `expires` | Optional unix seconds, as for `script_create`. |

Any other field is refused. The reply is `{"format":1,"ok":true,"runs":[...]}`, newest first (by when the run ended, else started, else was created), with at most `limit` runs. Each run has:

| Field | |
| --- | --- |
| `run_id`, `job_id`, `job_name` | The run, its job, and the job's name when the run was made. |
| `state` | `scheduled`, `launching`, `running`, `needs_input`, `finished`, `failed`, `timed_out`, `cancelled`, `skipped`, `missed` or `blocked`. |
| `reason_code` | Why it's in that state, once it has a reason, e.g. `ok`, `agent_failed`, `user_stop` or `extension_missing`. The manager shows the same reason in words. |
| `trigger` | `schedule`, `catchup`, `manual` (**Run now**), `event` or `test`. |
| `slot`, `created` | Unix seconds: the time it was due, and when the record was made. |
| `started`, `ended` | Unix seconds, once it started or ended. |
| `session_id` | omp's session id, once omp has one: from launch with omp 19.4.2 or later, else once omp wrote the session file. |
| `session_file` | The full path of omp's session file, once Agent Scheduler has read it. |
| `profile`, `extensions` | Only when the run used them: the omp profile's name, and the extensions' full paths. |
| `cost` | US dollars the run spent, once known. |
| `summary` | The run's result (its `RESULT:` line, or what it last said), cut to 500 characters. |

```json
{ "format": 1, "ok": true, "runs": [
  { "run_id": "r_ab12cd34_1791961200", "job_id": "j_ab12cd34", "job_name": "nightly-tests",
    "state": "finished", "reason_code": "ok", "trigger": "schedule",
    "slot": 1791961200, "created": 1791961200, "started": 1791961203, "ended": 1791961562,
    "session_id": "6f0c1d2e-7a4b-4c1d-9e2f-3a5b6c7d8e9f",
    "session_file": "/Users/me/Library/Application Support/Tern/plugin-data/tern-agent-scheduler/runs/j_ab12cd34/r_ab12cd34_1791961200/session/2026-10-13T07-00-03-000Z_6f0c1d2e-7a4b-4c1d-9e2f-3a5b6c7d8e9f.jsonl",
    "cost": 0.41, "summary": "All 212 tests pass." } ] }
```

On failure, it's `{"format":1,"ok":false,"error":"..."}`: `No job <job_id>.` for a job that doesn't exist (or no longer does), `No job <job_id> from <source>.` when that source didn't make it, or `Give job_id or source.` A `source` that made no jobs gets an empty `runs` list.

## Controlling your jobs

From 0.21, four more kinds act on the jobs a script made. `script_list` reads any job; `script_pause`, `script_resume` and `script_run_now` act only on jobs a `script_create` request with the same `source` made (a request without `source`: jobs a script made without one). Each takes `format`, `kind`, `reply` and `expires` as `script_create` does, and refuses any other field than those below. Agent Scheduler 0.20 and earlier delete these requests without a reply, so give up waiting after a few seconds.

```json
{ "format": 1, "kind": "script_pause", "reply": "p4s8e2r6t0y9", "source": "mytool" }
```

| Kind | Fields | Reply (`{"format":1,"ok":true,...}`) |
| --- | --- | --- |
| `script_list` | `job_id` and `source`, both optional: one job, the jobs `source` made (both: that job, only if that source made it), or, with neither, every job. | `jobs`: at most 200, in the manager's order. |
| `script_pause` | `job_id` or `source` (one of them or both); `stop_running`: `true` also stops their runs in progress, as the manager's **Stop** does, including runs of jobs it skips (a one-shot's run goes on after the job has finished, and a job the user paused may still have a run going). | `paused`: the job ids now paused by you (a job you had already paused too); `skipped`: `{job_id, reason}` for each job left as it was; `stopped`: with `stop_running`, the run ids stopped. |
| `script_resume` | `job_id` or `source`. | `resumed`: the job ids resumed; `skipped`: `{job_id, reason}` for each job left as it was. |
| `script_run_now` | `job_id`, required; `source`. | `run_id`: the run just started, as `script_runs` lists it. |

`script_pause` pauses a job with the reason `script` and remembers your `source`: the manager shows it under Paused as **Paused by** `<source>` (**Paused by a script** without one), and the user's **Resume** resumes it as usual. A running run isn't stopped unless you ask. `script_resume` resumes only jobs a `script_pause` with the same `source` paused, so it never undoes the user's own pause, a pause after failures or one for its conditions. A skipped job's `reason` is `active` (not paused), `finished` (a one-shot that has run), `user`, `failures`, `conditions`, `blocked`, or `script` (paused by another source). `script_run_now` starts a run as the manager's **Run now** does, a paused job's too, and is refused as it is: `All jobs are paused. Resume them to run this one.`, `A run is already in progress.`, or the data folder can't be written.

Each `script_list` job has:

| Field | |
| --- | --- |
| `job_id`, `name`, `when` | The job, its name, and its schedule or trigger in words. |
| `source` | The `source` that made it; missing for a job a person or Carly made, or a script without one. |
| `enabled` | `false` while it's paused. |
| `paused_reason` | While paused: `user`, `script`, `failures`, `conditions` or `blocked`; missing for a finished one-shot. |
| `paused_by` | With `paused_reason` `script`: the `source` that paused it, when it had one. |
| `finished` | `true` for a one-shot that has run. |
| `on` | Only for a job with an event trigger: the trigger as saved. |
| `next_at` | Unix seconds of its next run, while it's active and timed. |
| `profile`, `session` | Only when set: its omp profile and its runs session. |
| `last_run` | Once it has run: `{run_id, state, ended}`. |

On failure, the reply is `{"format":1,"ok":false,"error":"..."}`: `No job <job_id>.`, `Job <job_id> wasn't made by <source>.` (or `by a script without a source.`), `Give job_id or source.`, `Give job_id.`, or the **Run now** refusal. A `source` that made no jobs gets empty lists.

## What this version accepts

From 0.21, a `script_info` request (only `format`, `kind`, `reply` and `expires`) answers with what this Agent Scheduler accepts, so a tool can check it before relying on a field:

```json
{ "format": 1, "ok": true, "version": "0.21.0",
  "kinds": ["script_create", "script_info", "script_list", "script_pause", "script_resume", "script_run_now", "script_runs"],
  "fields": { "script_create": ["approval", "expires", "extensions", "folder", "format", "kind", "max_cost", "name", "notify", "..."],
              "script_pause": ["expires", "format", "job_id", "kind", "reply", "source", "stop_running"] } }
```

`kinds` and each kind's `fields` (every field it accepts, in name order) come from the same tables Agent Scheduler checks requests against. Agent Scheduler 0.20 and earlier delete a `script_info` request without a reply: treat a missing reply after a few seconds as "older than 0.21". `tern plugin list --json` also reports the installed version.

## Request files

- Name request files `<digits>-<letters and digits>-<digits>.json`; they're applied in name order, and files with other names are ignored.
- Write them under another name first and rename them into place, as above, so a half-written file is never read.
- Files over 16 KiB are deleted without a reply, and so is a file that still isn't valid JSON after a minute.
- These are dropped without a reply: a request without a valid `reply`, and one whose `format` isn't `1` or whose `kind` isn't one this version accepts: `script_create`, `script_runs` (from 0.20), `script_list`, `script_pause`, `script_resume`, `script_run_now` and `script_info` (from 0.21).
