// End-to-end check for releases: this checkout as a plugin in a real, isolated Tern session daemon, upgraded from the
// last release, with runs launched, tracked, restarted and reopened.
// Usage: bun test/e2e.ts   (bun run test:e2e)
//
// Isolation: everything lives under a temp root in /tmp: the daemon's socket and state (TERN_DAEMON_SOCKET,
// TERN_CONFIG_DIR), its logs (STENCIL_LOG_DIR), HOME, TMPDIR, the XDG_* dirs, omp's agent dir (PI_CODING_AGENT_DIR) and
// an empty ZDOTDIR, so neither the daemon nor its panes read your ~/.omp, your logins or your shell profile. No
// variable of the caller's reaches them (API keys only with TAS_E2E_REAL_OMP=1). On macOS the daemon, its panes and the
// `tern` commands this runs go through sandbox-exec: no writes under your home folder, no reads of ~/.omp, no
// connection to the live daemon's socket, no osascript or open (no desktop banners), and, unless TAS_E2E_REAL_OMP=1,
// no network and no omp but the stub. It refuses to start when its socket isn't inside the temp root or is the live
// daemon's. On exit, Ctrl-C or a kill it stops that daemon and every process whose command line holds the temp root,
// and nothing else. The temp root is deleted when no step fails, else kept and printed.
//
// omp: by default the stub test/e2e/omp (free, offline, deterministic), through the plugin's omp_path setting.
// TAS_E2E_REAL_OMP=1 runs the real omp (TAS_E2E_OMP, else `omp` on PATH) for the runs that finish, with the pinned
// agent dir and TAS_E2E_MODEL (default anthropic/claude-haiku-5-5 when ANTHROPIC_API_KEY is set). It needs an API key
// in the environment (*_API_KEY) and never reads credential files; without one it says why and uses the stub. Runs held
// across the restart always use the stub.
//
// Each step prints PASS, FAIL, SKIP (can't be checked here, and why) or PEND (waits on work that hasn't landed, and
// what); any FAIL exits 1. TERN_BIN picks the tern binary (default: `tern` on PATH); TAS_OLD_TAG the release to upgrade
// from (default: the newest v* tag).
import { closeSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from "fs";
import { homedir } from "os";
import { basename, dirname, join } from "path";
import { $ } from "bun";

const repo = realpathSync(join(import.meta.dir, ".."));
const PLUGIN = "tern-agent-scheduler";
const STUB_COST = 0.0123; // what test/e2e/omp records for a run
const SIGNALS = ["failed to load", "handler failed", "exceeded", "style sheet has errors"];
const LUAU_ERROR = /[\w./-]+\.luau:\d+: |stack traceback/;

function die(msg: string): never {
	console.log(msg);
	process.exit(1);
}
const versionOf = (pkg: string) => readFileSync(join(pkg, "plugin.toml"), "utf8").match(/^version\s*=\s*"([^"]+)"/m)?.[1] ?? "";

// ---------- inputs ----------

const ternBin = process.env.TERN_BIN || Bun.which("tern") || "";
if (!ternBin || !existsSync(ternBin)) die("Tern wasn't found. Install it, or set TERN_BIN to the tern binary to test with.");
const binDir = dirname(realpathSync(ternBin));
const tags = (await $`git -C ${repo} tag --list ${"v*"} --sort=-v:refname`.quiet().nothrow()).stdout.toString();
const oldTag = process.env.TAS_OLD_TAG || tags.split("\n")[0].trim();
if (!oldTag) die("No release tag (v*) found to upgrade from. Fetch the tags, or set TAS_OLD_TAG.");
const newVersion = versionOf(repo);
const userHome = homedir();

let realOmp = "";
let realModel = "";
let realKeys: string[] = [];
let realWhyNot = "";
if (process.env.TAS_E2E_REAL_OMP === "1") {
	realKeys = Object.keys(process.env).filter((k) => /_API_KEY$/.test(k) && process.env[k]);
	realModel = process.env.TAS_E2E_MODEL || (process.env.ANTHROPIC_API_KEY ? "anthropic/claude-haiku-5-5" : "");
	const found = process.env.TAS_E2E_OMP || Bun.which("omp") || "";
	if (realKeys.length === 0) realWhyNot = "no *_API_KEY in the environment";
	else if (!realModel) realWhyNot = "set TAS_E2E_MODEL to a model your key can use";
	else if (!found || !existsSync(found)) realWhyNot = "omp wasn't found: set TAS_E2E_OMP";
	else realOmp = realpathSync(found);
}
const real = realOmp !== "";

// ---------- the temp root ----------

// Short and under /tmp: the socket's path must stay under macOS's 104 bytes.
const box = realpathSync(mkdtempSync("/tmp/tas-e2e-"));
const at = (...p: string[]) => join(box, ...p);
const mk = (...p: string[]) => {
	const d = at(...p);
	mkdirSync(d, { recursive: true });
	return d;
};
const home = mk("home");
const cfg = mk("cfg");
const logs = mk("logs");
const project = mk("work", "proj");
const stubDir = mk("bin");
const plugins = mk("cfg", "plugins");
const data = mk("cfg", "plugin-data", PLUGIN);
const agentDir = mk("agent");
const sock = at("d.sock");
const callsLog = at("omp-calls.log");
const stub = join(stubDir, "omp");

// ---------- isolation, checked before anything starts ----------

const liveSockets = [process.env.TERN_DAEMON_SOCKET, join(userHome, "Library/Application Support/Tern/daemon.sock")];
if (process.env.XDG_RUNTIME_DIR) liveSockets.push(join(process.env.XDG_RUNTIME_DIR, "tern", "daemon.sock"));
const live = liveSockets.filter((s): s is string => !!s);
// realpath fails on a socket itself, so only its folder is resolved.
const canon = (p: string) => (existsSync(dirname(p)) ? join(realpathSync(dirname(p)), basename(p)) : p);
const refuse = (why: string) => {
	rmSync(box, { recursive: true, force: true });
	die(`Refusing to start: ${why}`);
};
if (!/^\/(private\/)?tmp\/tas-e2e-[^/]+$/.test(box) || dirname(sock) !== box) refuse(`the daemon socket ${sock} isn't inside a temp root under /tmp.`);
if (live.some((s) => s === sock || canon(s) === sock)) refuse(`${sock} is the live daemon's socket.`);
if (existsSync(sock)) refuse(`${sock} already exists.`);

const env: Record<string, string> = {
	HOME: home,
	PATH: [stubDir, "/usr/bin", "/bin", "/usr/sbin", "/sbin", binDir].join(":"),
	USER: process.env.USER ?? "",
	LANG: "en_US.UTF-8",
	TMPDIR: mk("tmp"),
	TERN_CONFIG_DIR: cfg,
	TERN_DAEMON_SOCKET: sock,
	STENCIL_LOG_DIR: logs,
	SHELL: "/bin/zsh",
	ZDOTDIR: mk("zdot"),
	XDG_CONFIG_HOME: mk("xdg", "config"),
	XDG_DATA_HOME: mk("xdg", "data"),
	XDG_STATE_HOME: mk("xdg", "state"),
	XDG_CACHE_HOME: mk("xdg", "cache"),
	XDG_RUNTIME_DIR: mk("xdg", "run"),
	PI_CODING_AGENT_DIR: agentDir,
};
if (real) {
	env.TAS_E2E_REAL_OMP_BIN = realOmp;
	for (const k of realKeys) env[k] = process.env[k] ?? "";
	writeFileSync(join(agentDir, "config.yml"), `modelRoles:\n  default: ${realModel}\n  smol: ${realModel}\n`);
}

const q = (s: string) => JSON.stringify(s);
const SANDBOX = [
	"(version 1)",
	"(allow default)",
	`(deny file-write* (subpath ${q(userHome)}))`,
	`(deny file-read* (subpath ${q(join(userHome, ".omp"))}))`,
	'(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open"))',
	...live.map((s) => `(deny network-outbound (remote unix-socket (path-literal ${q(s)})))`),
	...(real
		? []
		: [
				"(deny network-outbound (remote ip))",
				`(deny process-exec (literal "/usr/local/bin/omp") (literal "/opt/homebrew/bin/omp") (literal ${q(join(userHome, ".local/bin/omp"))}) (subpath ${q(join(userHome, "Library/Application Support/Tern/omp"))}))`,
			]),
].join("\n");
const sandboxed = (argv: string[]) =>
	process.platform === "darwin" && existsSync("/usr/bin/sandbox-exec") ? ["/usr/bin/sandbox-exec", "-p", SANDBOX, ...argv] : argv;

// ---------- processes ----------

type Res = { code: number; stdout: string; stderr: string };
async function tern(args: string[], timeoutMs = 30_000): Promise<Res> {
	const p = Bun.spawn(sandboxed([ternBin, ...args]), { cwd: project, env, stdout: "pipe", stderr: "pipe" });
	const timer = setTimeout(() => p.kill("SIGKILL"), timeoutMs);
	const [stdout, stderr] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text()]);
	const code = await p.exited;
	clearTimeout(timer);
	return { code, stdout, stderr };
}
const said = (r: Res) => (r.stderr || r.stdout).trim().slice(0, 300);

async function waitFor(test: () => boolean | Promise<boolean>, ms: number, every = 500): Promise<boolean> {
	const end = Date.now() + ms;
	for (;;) {
		if (await test()) return true;
		if (Date.now() >= end) return false;
		await Bun.sleep(every);
	}
}

function pidsUnderBox(): { pid: number; cmd: string }[] {
	const out: { pid: number; cmd: string }[] = [];
	for (const line of Bun.spawnSync(["/bin/ps", "-axww", "-o", "pid=,command="]).stdout.toString().split("\n")) {
		const m = line.trim().match(/^(\d+)\s+(.*)$/);
		if (m && m[2].includes(box) && Number(m[1]) !== process.pid) out.push({ pid: Number(m[1]), cmd: m[2] });
	}
	return out;
}

let daemonRuns = 0;
async function startDaemon(): Promise<string> {
	daemonRuns += 1;
	const name = `daemon.${daemonRuns}.out`;
	const out = openSync(at(name), "a");
	Bun.spawn(sandboxed([ternBin, "daemon", "--socket", sock]), { cwd: project, env, stdout: out, stderr: out, stdin: "ignore" });
	closeSync(out);
	const ok = await waitFor(async () => existsSync(sock) && (await tern(["plugin", "list", "--json"])).code === 0, 20_000);
	if (!ok) return `the daemon didn't answer on ${sock} (see ${name})`;
	// The daemon's own word for where it listens: this socket, started fresh, not handed over from another daemon.
	const daemonLog = join(logs, "tern-daemon.log");
	const starts = () => (existsSync(daemonLog) ? readFileSync(daemonLog, "utf8").split("\n").filter((l) => l.includes("daemon started")) : []);
	await waitFor(() => starts().length >= daemonRuns, 10_000);
	const line = starts()[daemonRuns - 1];
	console.log(`  daemon ${daemonRuns}: ${line?.replace(/^.*?daemon started/, "started") ?? "no start line"}`);
	return line?.includes(`path=${sock} handed=false`) ? "" : `the daemon's log doesn't say it started on ${sock}: ${line}`;
}
async function stopDaemon() {
	await tern(["daemon", "stop", "--socket", sock], 20_000);
	await waitFor(() => !pidsUnderBox().some((p) => p.cmd.includes(` daemon --socket ${sock}`)), 15_000);
}

// Only the isolated daemon and processes whose command line holds the temp root.
let cleaned = false;
function cleanup(keep: boolean) {
	if (cleaned) return;
	cleaned = true;
	if (existsSync(sock)) Bun.spawnSync(sandboxed([ternBin, "daemon", "stop", "--socket", sock]), { env, cwd: project, timeout: 20_000 });
	for (const sig of ["SIGTERM", "SIGKILL"] as const) {
		const left = pidsUnderBox();
		if (left.length === 0) break;
		for (const p of left) {
			try {
				process.kill(p.pid, sig);
			} catch {}
		}
		Bun.sleepSync(1500);
	}
	const left = pidsUnderBox();
	if (left.length > 0) console.log(`Still running under ${box}: ${left.map((p) => p.pid).join(" ")}`);
	if (keep) console.log(`Kept: ${box} (logs/, daemon.*.out, omp-calls.log, cfg/plugin-data/${PLUGIN})`);
	else rmSync(box, { recursive: true, force: true });
}
for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"] as const) {
	process.on(sig, () => {
		console.log(`\n${sig}: stopping`);
		cleanup(true);
		process.exit(130);
	});
}

// ---------- steps ----------

type Status = "PASS" | "FAIL" | "SKIP" | "PEND";
const results: Status[] = [];
function report(name: string, status: Status, why = "") {
	results.push(status);
	console.log(`${status} ${name}${why ? `: ${why}` : ""}`);
}
class Pending extends Error {}
// A step's checks: check() failing is its FAIL, a thrown Pending its PEND.
async function step(name: string, body: () => Promise<void>) {
	try {
		await body();
		report(name, "PASS");
	} catch (e) {
		report(name, e instanceof Pending ? "PEND" : "FAIL", e instanceof Error ? e.message : String(e));
	}
}
function check(ok: unknown, why: string): asserts ok {
	if (!ok) throw new Error(why);
}

// ---------- what the plugin and the stub wrote ----------

// The plugin's own files, read as the shapes it writes them in.
type RunRec = {
	run_id: string;
	run_dir: string;
	state?: string;
	reason?: string;
	reason_code?: string;
	detail?: string;
	summary?: string;
	cost?: number;
	block?: string;
	session_file?: string;
	trigger?: string;
	notified?: Record<string, number>;
};
type Reply = { ok?: boolean; error?: string; job_id?: string; link?: string; next_at?: number; untrusted_project?: boolean };
type Pane = { pane?: string; args?: string[]; hibernated?: boolean; omp_session_file?: string };

const dataPath = (...p: string[]) => join(data, ...p);
function readJson<T>(p: string): T | undefined {
	try {
		return JSON.parse(readFileSync(p, "utf8")) as T;
	} catch {
		return undefined;
	}
}
// The newest record of the job's first scheduled run.
function runOf(jobId: string | undefined): RunRec | undefined {
	const p = dataPath("ledger", `${jobId}.jsonl`);
	if (!jobId || !existsSync(p)) return undefined;
	const runs = new Map<string, RunRec>();
	for (const line of readFileSync(p, "utf8").split("\n")) {
		try {
			const r = JSON.parse(line) as RunRec;
			if (typeof r.run_id === "string" && r.trigger !== "test") runs.set(r.run_id, r);
		} catch {}
	}
	return runs.values().next().value;
}
const runsOf = (jobId: string) =>
	readFileSync(dataPath("ledger", `${jobId}.jsonl`), "utf8")
		.split("\n")
		.filter((l) => l.trim())
		.map((l) => (JSON.parse(l) as RunRec).run_id);
const runDir = (r: RunRec) => dataPath(r.run_dir);
const ended = (r: RunRec | undefined) => ["finished", "failed", "timed_out", "cancelled"].includes(r?.state ?? "");

type Call = { kind: string; pwd: string; argv: string[] };
function stubCalls(): Call[] {
	if (!existsSync(callsLog)) return [];
	return readFileSync(callsLog, "utf8")
		.split("\n")
		.filter((l) => l)
		.map((l) => {
			const [kind, , pwd, args = ""] = l.split("\t");
			return { kind, pwd, argv: args.split("\x1f") };
		});
}
const launchesOf = (r: RunRec) => stubCalls().filter((c) => c.kind === "run" && c.argv.includes(`${runDir(r)}/session`)).length;

// `tern inspect --json`'s panes by id (ids kept as text).
async function panes(): Promise<Map<string, Pane>> {
	const r = await tern(["inspect", "--json"]);
	const out = new Map<string, Pane>();
	if (r.code !== 0) return out;
	const j = JSON.parse(r.stdout.replace(/("(?:id|pane)"\s*:\s*)(\d+)/g, '$1"$2"')) as { panes?: Pane[] };
	for (const p of j.panes ?? []) if (p.pane) out.set(p.pane, p);
	return out;
}

let seq = 0;
// Drops a script_create request (docs/script-api.md) and waits for its reply.
async function scriptCreate(fields: Record<string, unknown>): Promise<Reply> {
	const id = Array.from({ length: 12 }, () => "abcdefghijklmnopqrstuvwxyz0123456789"[Math.floor(Math.random() * 36)]).join("");
	mkdirSync(dataPath("intents"), { recursive: true });
	seq += 1;
	const f = dataPath("intents", `${Date.now()}-e2e-${seq}.json`);
	writeFileSync(`${f}.tmp`, JSON.stringify({ format: 1, kind: "script_create", reply: id, source: "e2e", ...fields }));
	renameSync(`${f}.tmp`, f);
	const reply = dataPath("replies", `${id}.json`);
	await waitFor(() => readJson(reply) !== undefined, 30_000);
	return readJson<Reply>(reply) ?? { ok: false, error: "no reply within 30 s" };
}

async function installPlugin(from: string) {
	const dest = join(plugins, PLUGIN);
	const staged = at(`stage-${Date.now()}`);
	await $`cp -R ${from} ${staged}`.quiet();
	rmSync(dest, { recursive: true, force: true });
	renameSync(staged, dest);
}

type Catalog = { plugins?: { id: string; version?: string; status?: unknown; paused?: unknown }[]; problems?: unknown[] };
async function catalog() {
	const r = await tern(["plugin", "list", "--json"]);
	const j = r.code === 0 ? (JSON.parse(r.stdout) as Catalog) : {};
	return { entry: j.plugins?.find((p) => p.id === PLUGIN), problems: j.problems ?? [] };
}

// ---------- main ----------

let failed = true;
try {
	console.log(`tern: ${ternBin} (${(await $`${ternBin} --version`.quiet().nothrow()).stdout.toString().trim()})`);
	console.log(`root: ${box}`);
	console.log(`daemon socket: ${sock} (live: ${live.join(", ")})`);
	console.log(`omp: ${real ? `real ${realOmp}, model ${realModel}` : "stub"}${realWhyNot ? ` (TAS_E2E_REAL_OMP=1 not used: ${realWhyNot})` : ""}`);
	console.log(`upgrade: ${oldTag} -> ${newVersion}`);

	// The packages: the release, and a copy of this checkout as it is now (tracked and untracked files, not ignored ones).
	const oldPkg = mk("pkg-old");
	await $`git -C ${repo} archive ${oldTag} | tar -x -C ${oldPkg}`.quiet();
	const oldVersion = versionOf(oldPkg);
	const newPkg = mk("pkg-new");
	for (const rel of (await $`git -C ${repo} ls-files -z --cached --others --exclude-standard`.quiet()).stdout.toString().split("\0")) {
		const src = join(repo, rel);
		if (!rel || !existsSync(src) || !statSync(src).isFile()) continue;
		mkdirSync(dirname(join(newPkg, rel)), { recursive: true });
		copyFileSync(src, join(newPkg, rel));
	}
	copyFileSync(join(repo, "test", "e2e", "omp"), stub);
	await $`chmod +x ${stub}`.quiet();

	// The plugin's settings: the stub as omp, room for every run at once, no keep-awake helper, no welcome.
	writeFileSync(
		dataPath("settings.json"),
		JSON.stringify({ format: 1, omp_path: stub, max_concurrent: 6, keep_awake: "off", welcomed: true, first_scheduled_toast_done: true }),
	);

	// The release, with a job made through the script API.
	await installPlugin(oldPkg);
	const started = await startDaemon();
	if (started) throw new Error(started);
	await waitFor(async () => (await catalog()).entry?.status === "ready", 20_000);
	const kept = await scriptCreate({ name: "e2e-kept", prompt: "Kept across the upgrade.", when: "weekdays 2am", folder: project });

	// This checkout over it.
	await installPlugin(newPkg);
	const reload = await tern(["plugin", "reload", PLUGIN], 70_000);

	await step("plugin from this checkout loads with no problems", async () => {
		const { entry, problems } = await catalog();
		check(reload.code === 0, `tern plugin reload exited ${reload.code}: ${said(reload)}`);
		check(entry, "the plugin isn't in the catalog");
		check(entry.status === "ready", `status ${JSON.stringify(entry.status)}`);
		check(entry.version === newVersion, `version ${entry.version}, expected ${newVersion}`);
		check(problems.length === 0, `problems: ${JSON.stringify(problems)}`);
		check(entry.paused === undefined, `paused over budget: ${JSON.stringify(entry.paused)}`);
	});

	await step(`upgrade from ${oldTag} keeps jobs and writes backups/`, async () => {
		check(kept.ok === true, `${oldTag} refused the script_create request: ${kept.error}`);
		const meta = () => readJson<{ version?: string }>(dataPath("meta.json"))?.version;
		check(await waitFor(() => meta() === newVersion, 20_000), `meta.json says ${meta()}, expected ${newVersion}`);
		const jobs = readJson<{ jobs?: { id: string; name: string }[] }>(dataPath("jobs.json"))?.jobs ?? [];
		check(jobs.some((j) => j.id === kept.job_id && j.name === "e2e-kept"), `job ${kept.job_id} (e2e-kept) is gone from jobs.json`);
		if (oldVersion === newVersion)
			throw new Pending(`jobs kept, but plugin.toml is still ${newVersion} like ${oldTag}, so no backup is due: bump the version for the release`);
		// The release's first load backs up the seeded settings as `unknown-…`; the upgrade's backup is named for the release.
		const backups = existsSync(dataPath("backups")) ? readdirSync(dataPath("backups")).filter((b) => b.startsWith(`${oldVersion}-`)) : [];
		check(backups.length > 0, `no backups/${oldVersion}-… folder`);
		check(existsSync(dataPath("backups", backups[0], "jobs.json")), `backups/${backups[0]} holds no jobs.json`);
	});

	// The runs' session, made first: its tab is the session's shown one, and panes there come back running after a
	// restart, while the runs' panes, in tabs of their own, come back asleep.
	writeFileSync(join(stubDir, "idle"), "#!/bin/bash\ntrap 'exit 0' HUP TERM\nwhile :; do sleep 1 & wait $!; done\n");
	await $`chmod +x ${join(stubDir, "idle")}`.quiet();
	const session = await tern(["new", "session", "Scheduled runs", "--json", "--cwd", project, "--keep-open", "--", join(stubDir, "idle")]);
	if (session.code !== 0) throw new Error(`tern new session exited ${session.code}: ${said(session)}`);

	// The jobs for the runs, all due in the same minute.
	const prompt = (name: string, hold = false) =>
		`${real && !hold ? "Reply with exactly one line, starting with RESULT:, saying the end-to-end check ran." : "End-to-end check."} E2E-NAME=${name}${hold ? " E2E-HOLD" : ""}`;
	const [basic, notifyJob, hold, untrusted] = await Promise.all([
		scriptCreate({ name: "e2e-basic", prompt: prompt("basic"), when: "in 1m", folder: project }),
		scriptCreate({ name: "e2e-notify", prompt: prompt("notify"), when: "in 1m", folder: project, notify_results: true }),
		scriptCreate({ name: "e2e-hold", prompt: prompt("hold", true), when: "in 1m", folder: project }),
		scriptCreate({ name: "e2e-untrusted", prompt: prompt("untrusted", true), when: "in 1m", folder: project, untrusted_project: true }),
	]);
	const notifyMissing = notifyJob.ok !== true && /notify_results/.test(String(notifyJob.error));

	await step("script_create creates a job and the reply has a link", async () => {
		const jobs = readJson<{ jobs?: { id: string }[] }>(dataPath("jobs.json"))?.jobs ?? [];
		for (const r of [basic, hold, untrusted]) {
			check(r.ok === true, `request refused: ${r.error}`);
			check(r.link === `tern-${PLUGIN}:job/${r.job_id}`, `link ${JSON.stringify(r.link)} for ${r.job_id}`);
			check(jobs.some((j) => j.id === r.job_id), `${r.job_id} isn't in jobs.json`);
		}
		check(untrusted.untrusted_project === true, "the reply doesn't echo untrusted_project");
		check(notifyMissing || notifyJob.ok === true, `the notify_results request was refused: ${notifyJob.error}`);
	});

	const due = Math.max(...[basic, notifyJob, hold, untrusted].map((r) => r.next_at ?? 0));
	const waitMs = Math.max(0, due * 1000 - Date.now()) + (real ? 180_000 : 60_000);
	console.log(`… waiting for the runs due at ${new Date(due * 1000).toLocaleTimeString()}`);

	await step("a run launches, is tracked and finishes with its summary and cost in the ledger", async () => {
		check(basic.ok, "no job");
		await waitFor(() => ended(runOf(basic.job_id)), waitMs, 1000);
		const r = runOf(basic.job_id);
		check(r, "the run never started");
		check(r.state === "finished", `run ${r.state}: ${r.reason ?? ""} ${r.detail ?? ""}`);
		check(r.block, "the run has no pane (no block in its record)");
		check(r.session_file?.startsWith(`${runDir(r)}/session/`), `session_file ${JSON.stringify(r.session_file)}`);
		if (real) {
			check(r.summary, "no summary");
			check((r.cost ?? 0) > 0, `cost ${JSON.stringify(r.cost)}`);
		} else {
			check(r.summary === "Stub run basic finished.", `summary ${JSON.stringify(r.summary)}`);
			check(Math.abs((r.cost ?? 0) - STUB_COST) < 1e-9, `cost ${JSON.stringify(r.cost)}, expected ${STUB_COST}`);
			check(launchesOf(r) === 1, `omp launched ${launchesOf(r)} times for the run`);
		}
	});

	await step("a run with notify_results posts its notice", async () => {
		if (notifyMissing) throw new Pending(`this checkout refuses notify_results (${notifyJob.error}); it lands with the setting`);
		await waitFor(() => ended(runOf(notifyJob.job_id)), waitMs, 1000);
		const r = runOf(notifyJob.job_id);
		check(r?.state === "finished", `run ${r?.state}: ${r?.reason ?? ""}`);
		// With no window attached the host posts the banner itself (osascript, which the sandbox stops), so its title
		// and text can't be read here; the run's record says it was sent, once per (run, transition).
		check(real ? r.summary : r.summary === "Stub run notify finished.", `summary ${JSON.stringify(r.summary)}`);
		check(r.notified?.result, `no result notice sent for ${r.run_id} (notified: ${JSON.stringify(r.notified)})`);
		const plain = runOf(basic.job_id);
		check(!plain?.notified?.result, "the run without notify_results sent a result notice too");
	});

	// A daemon restart with two runs in flight.
	const inFlight = await waitFor(
		() =>
			[hold, untrusted].every((j) => {
				const r = runOf(j.job_id);
				return r?.state === "running" && launchesOf(r) === 1;
			}),
		waitMs,
		1000,
	);
	await Bun.sleep(3000); // for Tern to take in the session file each omp reported
	const holdRun = runOf(hold.job_id);
	const untrustedRun = runOf(untrusted.job_id);
	let restartErr = "the held runs never got under way";
	if (inFlight) {
		await stopDaemon();
		restartErr = await startDaemon();
	}

	await step("daemon restart: no second omp and the run's pane is still recognised", async () => {
		check(!restartErr, restartErr);
		check(holdRun?.block, "no held run");
		await waitFor(async () => (await catalog()).entry?.status === "ready", 20_000);
		// the plugin settles the run once its liveness pass has seen the restarted pane
		await waitFor(() => runOf(hold.job_id)?.state !== "running", 60_000, 1000);
		const after = runOf(hold.job_id);
		check(after, "the run's record is gone");
		const p = (await panes()).get(holdRun.block);
		check(p, `pane ${holdRun.block} is gone after the restart`);
		check(p.hibernated === true, `pane ${holdRun.block} isn't asleep after the restart`);
		check(after.block === holdRun.block, `the run's pane changed: ${holdRun.block} -> ${after.block}`);
		check(
			after.state === "failed" && after.reason_code === "interrupted" && after.detail === "tern_restarted",
			`run ${after.state} ${after.reason_code} ${after.detail}, expected failed, interrupted, tern_restarted`,
		);
		check(launchesOf(after) === 1, `omp launched ${launchesOf(after)} times for the run`);
		check(!stubCalls().some((c) => c.kind === "resume" && c.argv.includes(`${runDir(after)}/session`)), "omp reopened the run's chat");
		const running = pidsUnderBox().filter((x) => x.cmd.includes(`${runDir(after)}/`));
		check(running.length === 0, `omp still runs for it: ${running.map((x) => x.pid).join(" ")}`);
		const others = runsOf(hold.job_id).filter((id) => id !== holdRun.run_id);
		check(others.length === 0, `another run started: ${others.join(" ")}`);
	});

	await step("untrusted run: after the restart its reopened command starts in the run dir", async () => {
		check(!restartErr, restartErr);
		check(untrustedRun?.block, "no untrusted run");
		const before = stubCalls().length;
		const w = await tern(["wake", untrustedRun.block]);
		check(w.code === 0, `tern wake ${untrustedRun.block} exited ${w.code}: ${said(w)}`);
		await waitFor(() => stubCalls().slice(before).some((c) => c.kind === "resume"), 20_000);
		const c = stubCalls().slice(before).find((x) => x.kind === "resume");
		check(c, "the woken pane started no omp");
		check(c.pwd === runDir(untrustedRun), `omp started in ${c.pwd}, expected the run dir ${runDir(untrustedRun)}`);
		const file = runOf(untrusted.job_id)?.session_file;
		check(file && c.argv.includes(file), `omp didn't get the run's session file ${file}: ${c.argv.join(" ")}`);
		check(c.argv.includes("--untrusted-project"), `omp reopened without --untrusted-project: ${c.argv.join(" ")}`);
	});

	report(
		"Reopen closed tab on an untrusted run",
		"SKIP",
		"no Tern window can attach to the isolated daemon without opening on your desktop: headless runs (tern serve, shot, plugin test) run their own panes and refuse a daemon, a web tab needs a browser and runs no window half, and a window launched from here can be handed to the Tern you have open",
	);

	await step("logs hold no plugin errors", async () => {
		const bad: string[] = [];
		check(statSync(join(logs, "tern-daemon.log")).size > 0, "the daemon wrote no log");
		const files = [...readdirSync(logs).map((f) => join(logs, f)), ...readdirSync(box).filter((f) => f.startsWith("daemon.")).map((f) => at(f))];
		for (const f of files) {
			for (const l of readFileSync(f, "utf8").split("\n")) {
				if (SIGNALS.some((s) => l.includes(s)) || LUAU_ERROR.test(l)) bad.push(`${f.slice(box.length + 1)}: ${l.slice(0, 300)}`);
			}
		}
		check(bad.length === 0, `${bad.length} line(s):\n  ${bad.slice(0, 20).join("\n  ")}`);
	});

	failed = results.includes("FAIL");
} catch (e) {
	console.log(`FAIL harness: ${e instanceof Error ? (e.stack ?? e.message) : String(e)}`);
} finally {
	cleanup(failed);
}
const count = (s: Status) => results.filter((r) => r === s).length;
console.log(`${failed ? "FAIL" : "ok"}: ${count("PASS")} passed, ${count("FAIL")} failed, ${count("SKIP")} skipped, ${count("PEND")} pending`);
process.exit(failed ? 1 : 0);
