--!strict
-- lib/const.luau : every numeric constant of the engine (EN §0.4) plus plugin identity. Pure: no `tern`.
local policy = require("./policy")

local const = {
	-- identity
	PLUGIN_ID = "tern-agent-scheduler",
	MANAGER_KIND = "tern-agent-scheduler.manager",
	DISPLAY_NAME = "Agent Scheduler",
	SESSION_NAME_DEFAULT = "Scheduled runs",
	FIXED_POSITIONAL = "Run the scheduled job described in the attached file.",
	-- omp under a named profile starts through `env OMP_PROFILE=<p>`: Tern's `tern new` passes no environment
	ENV_BIN = "/usr/bin/env",
	-- The Tern release this version is built and tested on, and the oldest it loads on. plugin.toml's
	-- min_tern_version, README's "Built and tested on Tern" line and tern.d.luau match it (`bun run check`).
	TESTED_TERN = "1.0.8",

	-- clock and loops
	PUMP_MS = 2000,
	TICK_S = 15,
	LIVE_TAIL_S = 15, -- session-tail refresh cadence for the manager's live run rows
	CLOCK_SKEW_S = 20, -- wall and monotonic time apart by more than this across a pump: a clock change, or sleep
	INSPECT_S = 60, -- while runs are in flight and the daemon's event stream runs: `tern inspect` this often
	STATUS_REFRESH_S = 60,
	WINDOW_SLOW_MS = 20, -- a window timer pass this slow is logged (wall time; the 50 ms budget counts only our Lua, and Tern pauses a hook that runs over it)
	-- launch
	LAUNCH_TIMEOUT_MS = 15000,
	ORPHAN_WAIT_S = 20,
	NO_RESPONSE_S = 180,
	-- run limits
	MAXRUN_MIN_S = 300,
	MAXRUN_DEFAULT_S = 1800,
	MAXRUN_MAX_S = 28800,
	MAXRUN_GRACE_S = 60,
	MAXRUN_BACKSTOP_S = 86400, -- added to the limit for omp's own --max-time, which counts sleep: the host stops runs on awake time
	EXIT_NEAR_LIMIT_S = 15,
	-- observation thresholds
	NEEDS_INPUT_S = 10,
	NEEDS_INPUT_REMIND_S = 1800,
	FINISH_CONFIRM_S = 6,
	TAIL_QUIET_S = 60, -- unobserved: a completed answer with no new reply for this long ends the run
	TAIL_UNSETTLED_S = 180, -- the same after a model error, an interrupted answer or an injected message: omp may retry or go on
	LAST_MESSAGE_MAX = 4096,
	SUMMARY_MAX = 200,
	-- omp session files (lib/session_tail.luau)
	SESSION_READ_BYTES = 4194304, -- the most new bytes one read takes; a longer backlog takes several reads
	SESSION_LINE_MAX = 8388608, -- an unfinished line longer than this is dropped (its cost may then be missing)
	SESSION_OVERLAP_BYTES = 256, -- bytes before a file's read offset read again, to notice a rewritten file
	-- policy (defined in policy.luau)
	ONTIME_S = policy.ONTIME_S,
	MAX_SCAN = policy.MAX_SCAN,
	DEFAULT_WINDOW_S = policy.DEFAULT_WINDOW_S,
	CATCHUP_DEFAULT_S = 10800,
	CATCHUP_MIN_S = 900,
	CATCHUP_MAX_S = 604800,
	MAX_CONCURRENT_DEFAULT = 2,
	CAP_WAIT_S_DEFAULT = 600,
	CATCHUP_SPACING_S_DEFAULT = 30,
	RECHECK_AFTER_S = 600, -- a run still waiting this long after its checks passed checks its hours, limits and preflight again
	-- panes
	MAX_FINISHED_PANES = 5,
	MAX_FINISHED_PANES_MIN = 1,
	MAX_FINISHED_PANES_MAX = 20,
	PANE_QUIET_S = 1800, -- a finished run's pane the user wrote in this recently (after the run ended) is in use
	CAP_RECHECK_S = 300, -- the pane cap (and a deleted job's files) looks again this often while held back
	CAP_STREAM_WAIT_S = 60, -- after a load the pane cap waits at most this long for the event stream's first replay
	PURGE_SETTLE_S = 300, -- a deleted job's files go once two Tern listings this far apart both showed none of its panes
	-- storage / intents
	INTENT_RETRY_S = 60,
	INTENT_MAX_BYTES = 16384,
	ROLE_CACHE_S = 1800,
	-- additions
	MAX_JOBS = 50,
	CARLY_PROMPT_MAX = 12000,
	REPLY_TTL_S = 300,
	PROMPT_MAX = 65536,
	NAME_MAX = 40,
	UNDO_DELETE_S = 10,
	-- file caps (read caps; writes are capped at 90 %)
	CAP_SETTINGS = 65536,
	CAP_CACHE = 65536,
	CAP_JOBS = 262144,
	CAP_STATE = 262144,
	CAP_LEDGER = 131072,
	CAP_SNAPSHOT = 131072,
	WRITE_CAP_RATIO = 0.9,
	-- backups/ (lib/meta.luau)
	BACKUPS_KEEP = 3,
	BACKUP_FILE_MAX = 16777216, -- read cap per copied file; a file tern.fs can't read is copied by /bin/cp
	BACKUP_STEP_FILES = 16, -- files copied per timer tick, so a backup never holds the host for long
	BACKUP_STEP_MS = 20,
	-- omp extensions a job's runs load (`-e <path>`, docs/script-api.md)
	EXTENSIONS_MAX = 8,
	-- script_runs (docs/script-api.md): runs per reply, and each run's summary cut to this many bytes
	SCRIPT_RUNS_DEFAULT = 20,
	SCRIPT_RUNS_MAX = 50,
	SCRIPT_RUNS_SUMMARY_MAX = 500,
	-- script_list (docs/script-api.md): jobs per reply
	SCRIPT_LIST_MAX = 200,
}

-- The kinds an intent file may carry (lib/intents.luau): only scripts use files (docs/script-api.md). Windows send
-- plugin messages (lib/ops.luau), which never take these kinds.
const.INTENT_KINDS = {
	script_create = true,
	script_runs = true,
	script_list = true,
	script_pause = true,
	script_resume = true,
	script_run_now = true,
	script_info = true,
} :: { [string]: boolean }

-- Run states (EN §7.2)
const.TERMINAL = {
	finished = true,
	failed = true,
	timed_out = true,
	cancelled = true,
	skipped = true,
	missed = true,
	blocked = true,
} :: { [string]: boolean }

const.INFLIGHT = {
	scheduled = true,
	launching = true,
	running = true,
	needs_input = true,
} :: { [string]: boolean }

-- Each approval mode's name, as the manager's Approval row and every message about a job say it.
const.APPROVAL_LABEL = {
	yolo = "Hands-off",
	write = "Ask before commands",
	always_ask = "Ask for everything",
} :: { [string]: string }

return const
