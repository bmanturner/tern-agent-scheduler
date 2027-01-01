# Creating jobs from a script

Scripts, CI jobs and other agents can create an Agent Scheduler job by dropping a request file into the plugin's data folder. Tern must be running. Agent Scheduler picks the request up on its next pass, usually within 2–3 seconds, deletes it, and answers in `replies/<reply>.json`.

This request and its reply are a stable, public format: fields are only ever added as optional ones, and `format` changes only for a breaking change.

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
| `overlap` | From 0.19: `skip`, `queue` or `parallel`, as saved. |
| `on` | Only for a job with an event trigger, from 0.18: the trigger as saved, with `job` as the followed job's ID. Its `when` is then the trigger in words, like ``When `npm test` fails in ~/app``, `next` is `on its event`, and `next_at` is missing. |

To have a person review a job before it's created, write the same fields to a [job file](../README.md#job-files) instead.

On failure, it's `{"format":1,"ok":false,"error":"..."}` with the message the form would show.

Read the reply right away. Replies are cleaned up by an hourly pass, between one and two hours after they're written.

## Request files

- Name request files `<digits>-<letters and digits>-<digits>.json`; they're applied in name order, and files with other names are ignored.
- Write them under another name first and rename them into place, as above, so a half-written file is never read.
- Files over 16 KiB are deleted without a reply, and so is a file that still isn't valid JSON after a minute.
- These are dropped without a reply: a request without a valid `reply`, and one whose `format` isn't `1` or whose `kind` isn't `script_create`.
