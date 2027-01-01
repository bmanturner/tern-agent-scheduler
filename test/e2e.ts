// End-to-end check for releases: this checkout as a plugin in a real, isolated Tern session daemon, upgraded from the
// last release, with runs launched, tracked, restarted and reopened.
// Usage: bun test/e2e.ts   (bun run test:e2e)
//
// Isolation: everything lives under a temp root in /tmp: the daemon's socket and state (TERN_DAEMON_SOCKET,
// TERN_CONFIG_DIR), its logs (STENCIL_LOG_DIR), HOME, TMPDIR, the XDG_* dirs, omp's agent dir (PI_CODING_AGENT_DIR) and
// a ZDOTDIR holding only an empty .zshrc (a zsh with no startup files at all gets no Tern shell integration, so no
// command events) and a .zshenv that skips Ubuntu's global compinit, so neither the daemon nor its panes read your
// ~/.omp, your logins or your shell profile. No
// variable of the caller's reaches them (API keys only with TAS_E2E_REAL_OMP=1). On macOS the daemon, its panes and the
// `tern` commands this runs go through sandbox-exec: no writes under your home folder, no reads of ~/.omp, no
// connection to the live daemon's socket, no osascript or open (no desktop banners), and, unless TAS_E2E_REAL_OMP=1,
// no network and no omp but the stub. On Linux they go through bubblewrap (bwrap, required there): the whole system
// read-only but the temp root, ~/.omp and the live daemon's socket hidden, notify-send replaced by a stub that logs its
// arguments (so the notice step can read the banner), xdg-open hidden, and, unless TAS_E2E_REAL_OMP=1, no network
// (a network namespace of its own) and no omp but the stub. It refuses to start when its socket isn't inside the temp
// root or is the live daemon's. On exit, Ctrl-C or a kill it stops that daemon and every process whose command line
// holds the temp root, and nothing else. The temp root is deleted when no step fails, else kept and printed.
//
// omp: by default the stub test/e2e/omp (free, offline, deterministic), through the plugin's omp_path setting.
// TAS_E2E_REAL_OMP=1 runs the real omp (TAS_E2E_OMP, else `omp` on PATH) for the runs that finish, with the pinned
// agent dir and TAS_E2E_MODEL (default anthropic/claude-haiku-5-5 when ANTHROPIC_API_KEY is set). It needs an API key
// in the environment (*_API_KEY) and never reads credential files; without one it says why and uses the stub. Runs held
// across the restart always use the stub.
//
// Event jobs (`on`): zsh panes in their folders run a failing command once and in a burst (Tern's shell integration
// reports command_started/finished), a script pane reports an agent's done as omp does (OSC 7501), and a job follows
// e2e-basic; at the end the data goes back to the release, which must show the event job as needing fixing, and
// forward again, which must keep its trigger.
//
// Each step prints PASS, FAIL, SKIP (can't be checked here, and why) or PEND (waits on work that hasn't landed, and
// what); any FAIL exits 1. TERN_BIN picks the tern binary (default: `tern` on PATH); TAS_OLD_TAG the release to upgrade
// from (default: the newest v* tag).
import { closeSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from "fs";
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
const notifyLog = at("notify-calls.log");
const notifyStub = at("notify-send");

// ---------- isolation, checked before anything starts ----------

const liveSockets = [
	process.env.TERN_DAEMON_SOCKET,
	join(userHome, "Library/Application Support/Tern/daemon.sock"),
	join(process.env.XDG_CONFIG_HOME || join(userHome, ".config"), "tern", "daemon.sock"),
];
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
const linux = process.platform === "linux";
const bwrap = linux ? Bun.which("bwrap") : null;
if (linux && !bwrap) refuse("bwrap (bubblewrap) isn't installed: on Linux it keeps the daemon off your home folder, your live daemon and the network.");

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
// Linux: everything read-only but the temp root (and /dev), then what must stay out of reach hidden: a folder under an
// empty tmpfs, a file under /dev/null (a socket there refuses connections, a program won't run).
const hide = (p: string) => (!existsSync(p) ? [] : statSync(p).isDirectory() ? ["--tmpfs", p] : ["--ro-bind", "/dev/null", p]);
const NOTIFY_SEND = ["/usr/bin/notify-send", "/usr/local/bin/notify-send"].filter((p) => existsSync(p));
const BWRAP = [
	"--ro-bind", "/", "/",
	"--dev-bind", "/dev", "/dev",
	"--bind", box, box,
	...hide(join(userHome, ".omp")),
	...live.flatMap(hide),
	...NOTIFY_SEND.flatMap((p) => ["--ro-bind", notifyStub, p]),
	...["/usr/bin/xdg-open", "/usr/local/bin/xdg-open"].flatMap(hide),
	...(real
		? []
		: [
				"--unshare-net",
				...["/usr/local/bin/omp", "/usr/bin/omp", join(userHome, ".local/bin/omp"), join(userHome, ".local/share/tern/omp")].flatMap(hide),
			]),
	"--",
];
const sandboxed = (argv: string[]) =>
	bwrap
		? [bwrap, ...BWRAP, ...argv]
		: process.platform === "darwin" && existsSync("/usr/bin/sandbox-exec")
			? ["/usr/bin/sandbox-exec", "-p", SANDBOX, ...argv]
			: argv;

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
	for (const line of Bun.spawnSync(["/bin/ps", "-A", "-ww", "-o", "pid=,command="]).stdout.toString().split("\n")) {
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
	session_name?: string;
	session_file?: string;
	session_id?: string;
	trigger?: string;
	created?: number;
	ended?: number;
	notified?: Record<string, number>;
};
type Reply = {
	ok?: boolean;
	error?: string;
	job_id?: string;
	link?: string;
	next_at?: number;
	untrusted_project?: boolean;
	extensions?: string[];
};
type CtlReply = {
	ok?: boolean;
	error?: string;
	paused?: string[];
	resumed?: string[];
	stopped?: string[];
	skipped?: { job_id: string; reason: string }[];
	jobs?: { job_id: string; enabled?: boolean; paused_reason?: string; paused_by?: string; next_at?: number }[];
};
type RunsReply = {
	ok?: boolean;
	error?: string;
	runs?: { run_id?: string; job_id?: string; state?: string; session_id?: string; session_file?: string; extensions?: string[] }[];
};
type JobState = { last_event?: { at?: number; text?: string; run_id?: string }; last_skipped?: { why?: string; text?: string; pane?: number } };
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
const runCount = (jobId: string | undefined) => (jobId && existsSync(dataPath("ledger", `${jobId}.jsonl`)) ? new Set(runsOf(jobId)).size : 0);
const jobState = (jobId: string | undefined) => readJson<{ jobs?: Record<string, JobState> }>(dataPath("state.json"))?.jobs?.[jobId ?? ""];
const storedJob = (jobId: string | undefined) =>
	readJson<{ jobs?: { id: string; on?: unknown; requires?: string[] }[] }>(dataPath("jobs.json"))?.jobs?.find((j) => j.id === jobId);
const snapshotJob = (jobId: string | undefined) =>
	readJson<{ jobs?: { id: string; on?: unknown; invalid?: string }[] }>(dataPath("snapshot.json"))?.jobs?.find((j) => j.id === jobId);
// JSON text with sorted keys: the plugin's encoder doesn't keep key order from one save to the next.
const canonical = (v: unknown): string =>
	v && typeof v === "object" && !Array.isArray(v)
		? `{${Object.keys(v)
				.sort()
				.map((k) => `${q(k)}:${canonical((v as Record<string, unknown>)[k])}`)
				.join(",")}}`
		: Array.isArray(v)
			? `[${v.map(canonical).join(",")}]`
			: JSON.stringify(v);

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

// The name of the Tern session whose tabs hold `block` (`tern inspect --json`), or undefined.
async function sessionOf(block: string | undefined): Promise<string | undefined> {
	if (!block) return undefined;
	const r = await tern(["inspect", "--json"]);
	if (r.code !== 0) return undefined;
	const j = JSON.parse(r.stdout.replace(/("id"\s*:\s*)(\d+)/g, '$1"$2"')) as { sessions?: { name?: string; tabs?: { blocks?: { id?: string }[] }[] }[] };
	for (const s of j.sessions ?? []) for (const t of s.tabs ?? []) if (t.blocks?.some((b) => b.id === String(block))) return s.name;
	return undefined;
}

let seq = 0;
// Drops a request of `kind` (docs/script-api.md) and waits for its reply.
async function scriptRequest<T extends { ok?: boolean; error?: string }>(kind: string, fields: Record<string, unknown>): Promise<T> {
	const id = Array.from({ length: 12 }, () => "abcdefghijklmnopqrstuvwxyz0123456789"[Math.floor(Math.random() * 36)]).join("");
	mkdirSync(dataPath("intents"), { recursive: true });
	seq += 1;
	const f = dataPath("intents", `${Date.now()}-e2e-${seq}.json`);
	writeFileSync(`${f}.tmp`, JSON.stringify({ format: 1, kind, reply: id, ...fields }));
	renameSync(`${f}.tmp`, f);
	const reply = dataPath("replies", `${id}.json`);
	await waitFor(() => readJson(reply) !== undefined, 30_000);
	return readJson<T>(reply) ?? ({ ok: false, error: "no reply within 30 s" } as T);
}
const scriptCreate = (fields: Record<string, unknown>) => scriptRequest<Reply>("script_create", { source: "e2e", ...fields });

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

// A tab in `dir` (zsh unless `argv` is given), its block id kept as text.
async function newTab(dir: string, argv: string[] = []): Promise<string> {
	const r = await tern(["new", "tab", "--json", "--cwd", dir, "--keep-open", ...(argv.length ? ["--", ...argv] : [])]);
	const block = r.stdout.match(/"block"\s*:\s*(\d+)/)?.[1];
	if (r.code !== 0 || !block) throw new Error(`tern new tab in ${dir} exited ${r.code}: ${said(r)}`);
	return block;
}
// A zsh tab in `dir` once its prompt is up: the prompt mark comes from Tern's shell integration, which command events
// need too.
async function shellTab(dir: string): Promise<string> {
	const block = await newTab(dir);
	const w = await tern(["wait", block, "--until", "prompt", "--timeout", "20"], 30_000);
	if (w.code !== 0) {
		const screen = (await tern(["capture", block])).stdout.trim().slice(-300);
		throw new Error(`pane ${block} showed no integrated shell prompt (tern wait exited ${w.code}: ${said(w)}); its screen: ${JSON.stringify(screen)}`);
	}
	return block;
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
	// The tern binary under test where the plugin looks for it on Linux, as Tern's installer links it there
	// (lib/platform.luau's tern_paths; macOS finds /Applications/Tern.app first).
	mkdirSync(join(home, ".local", "bin"), { recursive: true });
	symlinkSync(realpathSync(ternBin), join(home, ".local", "bin", "tern"));
	// Linux's banners: notify-send's arguments, one call per line (bwrap puts this over notify-send).
	writeFileSync(notifyStub, `#!/bin/sh\nprintf '%s\\037' "$@" >> ${q(notifyLog)}\nprintf '\\n' >> ${q(notifyLog)}\n`);
	await $`chmod +x ${notifyStub}`.quiet();
	let bannerWhyNot = "";
	if (linux && NOTIFY_SEND.length === 0) bannerWhyNot = "notify-send isn't installed (libnotify-bin), so the plugin posts no banner here";
	else if (linux) {
		Bun.spawnSync(sandboxed([NOTIFY_SEND[0], "e2e-probe"]), { env, cwd: project, timeout: 10_000 });
		if (!(existsSync(notifyLog) && readFileSync(notifyLog, "utf8").includes("e2e-probe")))
			bannerWhyNot = `the notify-send stub doesn't run in place of ${NOTIFY_SEND[0]}: an AppArmor profile for that path (Ubuntu's notify-send) confines it; \`sudo apparmor_parser -R /etc/apparmor.d/notify-send\` lifts it until the next boot`;
		rmSync(notifyLog, { force: true });
	}
	// For the event jobs: zsh panes get Tern's shell integration (an empty .zshrc of their own), a command that fails
	// with output the run must never see, and a pane where an agent reports working and then done (OSC 7501), in its
	// folder (OSC 7).
	writeFileSync(join(env.ZDOTDIR, ".zshrc"), "# test/e2e.ts: no startup files of yours\n");
	// Ubuntu's /etc/zsh/zshrc runs compinit, which under bwrap (where root's files belong to nobody) stops at an
	// "insecure directories" question instead of showing the prompt.
	writeFileSync(join(env.ZDOTDIR, ".zshenv"), "skip_global_compinit=1\n");
	writeFileSync(join(stubDir, "e2e-fail"), '#!/bin/bash\necho "E2E-PANE-OUTPUT $*"\nexit 3\n');
	writeFileSync(
		join(stubDir, "e2e-agent"),
		[
			"#!/bin/bash",
			"trap 'exit 0' HUP TERM",
			"printf '\\033]7;file://%s%s\\007' \"$(/bin/hostname)\" \"$(pwd -P)\"",
			"printf '\\033]0;e2e agent\\007'",
			"sleep 2",
			"printf '\\033]7501;state=working\\033\\\\'",
			"sleep 2",
			"printf '\\033]7501;state=done\\033\\\\'",
			'echo "E2E-PANE-OUTPUT agent done"',
			"while :; do sleep 1 & wait $!; done",
			"",
		].join("\n"),
	);
	await $`chmod +x ${join(stubDir, "e2e-fail")} ${join(stubDir, "e2e-agent")}`.quiet();

	// The plugin's settings: the stub as omp, room for every run at once, no keep-awake helper, no welcome.
	writeFileSync(
		dataPath("settings.json"),
		JSON.stringify({ format: 1, omp_path: stub, max_concurrent: 10, keep_awake: "off", welcomed: true, first_scheduled_toast_done: true }),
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
		// lib/meta.luau copies a backup a few files per timer tick, so its folder exists before jobs.json lands in it.
		const backups = () => (existsSync(dataPath("backups")) ? readdirSync(dataPath("backups")).filter((b) => b.startsWith(`${oldVersion}-`)) : []);
		const copied = await waitFor(() => backups().some((b) => existsSync(dataPath("backups", b, "jobs.json"))), 15_000, 250);
		const found = backups();
		check(found.length > 0, `no backups/${oldVersion}-… folder`);
		check(copied, `backups/${found[0]} holds no jobs.json after 15 s`);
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
	// An omp extension for e2e-ext's runs (`-e`): a module that registers nothing, so the real omp loads it too.
	const extFile = join(mk("work", "ext"), "e2e-ext.ts");
	writeFileSync(extFile, "export default function () {}\n");
	const [basic, notifyJob, hold, untrusted, extJob] = await Promise.all([
		scriptCreate({ name: "e2e-basic", prompt: prompt("basic"), when: "in 1m", folder: project }),
		scriptCreate({ name: "e2e-notify", prompt: prompt("notify"), when: "in 1m", folder: project, notify_results: true }),
		scriptCreate({ name: "e2e-hold", prompt: prompt("hold", true), when: "in 1m", folder: project }),
		scriptCreate({ name: "e2e-untrusted", prompt: prompt("untrusted", true), when: "in 1m", folder: project, untrusted_project: true }),
		scriptCreate({ name: "e2e-ext", prompt: prompt("ext"), when: "in 1m", folder: project, extensions: [extFile] }),
	]);
	const notifyMissing = notifyJob.ok !== true && /notify_results/.test(String(notifyJob.error));
	// 0.21: a recurring job with its own runs session, its run started by script_run_now (its first slot is hours away)
	// and held until a script_pause stops it, leaving the job paused by the script through the downgrade; and two jobs a
	// script pauses before their slots: the first slot passes without a launch, and script_resume before the second
	// lets that one run.
	const [ownSession, ctlFirst, ctlSecond] = await Promise.all([
		scriptCreate({ name: "e2e-own-session", prompt: prompt("own-session", true), when: "every 6h", folder: project, source: "e2e-session", session: "E2E own runs" }),
		scriptCreate({ name: "e2e-ctl-first", prompt: prompt("ctl-first"), when: "in 1m", folder: project, source: "e2e-ctl" }),
		scriptCreate({ name: "e2e-ctl-second", prompt: prompt("ctl-second"), when: "in 3m", folder: project, source: "e2e-ctl" }),
	]);
	const ctlPause = await scriptRequest<CtlReply>("script_pause", { source: "e2e-ctl" });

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

	// The event jobs, each in a folder of its own (both command jobs match the same command line: the folder tells them
	// apart), and the events, which they collect for 30 s before a run starts.
	const cmdDir = mk("work", "cmd");
	const burstDir = mk("work", "burst");
	const agentFolder = mk("work", "agent");
	// by its full path: the pane's shell builds its own PATH
	const failCmd = join(stubDir, "e2e-fail");
	const failing = { event: "command", pattern: "*/e2e-fail *", outcome: "failed" };
	const [evCmd, evBurst, evAgent, evChain] = await Promise.all([
		scriptCreate({ name: "e2e-on-command", prompt: prompt("on-command"), folder: cmdDir, on: failing }),
		scriptCreate({ name: "e2e-on-burst", prompt: prompt("on-burst"), folder: burstDir, on: failing }),
		// E2E-STATUS: the stub reports working and done from the run's own pane, which must not trigger the job again
		scriptCreate({ name: "e2e-on-agent", prompt: `${prompt("on-agent")} E2E-STATUS`, folder: agentFolder, on: { event: "agent_done", outcome: "finished" } }),
		scriptCreate({ name: "e2e-after-basic", prompt: prompt("after-basic"), folder: project, on: { event: "job", job: basic.job_id, outcome: "finished" } }),
	]);
	const evPanes: string[] = [];
	let cmdPane = "";
	let burstPane = "";
	let evSetup = "";
	try {
		cmdPane = await shellTab(cmdDir);
		evPanes.push(cmdPane);
		burstPane = await shellTab(burstDir);
		evPanes.push(burstPane);
		evPanes.push(await newTab(agentFolder, [join(stubDir, "e2e-agent")]));
		const ran = await tern(["run", cmdPane, `${failCmd} --flag`]);
		if (ran.code !== 0) throw new Error(`tern run ${cmdPane} exited ${ran.code}: ${said(ran)}`);
		for (let n = 1; n <= 5; n++) {
			const b = await tern(["run", burstPane, `${failCmd} burst ${n}`]);
			if (b.code !== 0) throw new Error(`tern run ${burstPane} exited ${b.code}: ${said(b)}`);
			await Bun.sleep(400);
		}
	} catch (e) {
		evSetup = e instanceof Error ? e.message : String(e);
	}

	const due = Math.max(...[basic, notifyJob, hold, untrusted, extJob].map((r) => r.next_at ?? 0));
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

	await step("script_create with a session: its run opens in that session", async () => {
		check(ownSession.ok === true, `request refused: ${ownSession.error}`);
		const started = await scriptRequest<{ ok?: boolean; error?: string; run_id?: string }>("script_run_now", { job_id: ownSession.job_id, source: "e2e-session" });
		check(started.ok === true && started.run_id, `script_run_now: ${JSON.stringify(started)}`);
		await waitFor(() => runOf(ownSession.job_id)?.state === "running", 60_000, 1000);
		const r = runOf(ownSession.job_id);
		check(r?.run_id === started.run_id, `the job's run ${r?.run_id} isn't the one script_run_now answered, ${started.run_id}`);
		check(r?.state === "running", `run ${r?.state}: ${r?.reason ?? ""} ${r?.detail ?? ""}`);
		check(r.session_name === "E2E own runs", `the run record's session_name ${JSON.stringify(r.session_name)}`);
		const name = await sessionOf(r.block);
		check(name === "E2E own runs", `its pane ${r.block} is in session ${JSON.stringify(name)}`);
		const stop = await scriptRequest<CtlReply>("script_pause", { source: "e2e-session", stop_running: true });
		check(stop.ok === true && stop.paused?.[0] === ownSession.job_id && stop.skipped?.length === 0, `script_pause: ${JSON.stringify(stop)}`);
		check(stop.stopped?.[0] === r.run_id, `stop_running didn't stop ${r.run_id}: ${JSON.stringify(stop.stopped)}`);
		await waitFor(() => runOf(ownSession.job_id)?.state === "cancelled", 20_000, 500);
		check(runOf(ownSession.job_id)?.state === "cancelled", `after stop_running: ${runOf(ownSession.job_id)?.state}`);
	});

	await step("script_pause by source: no launch at the slot; script_resume before the next slot", async () => {
		check(ctlFirst.ok === true && ctlSecond.ok === true, `requests refused: ${ctlFirst.error ?? ""} ${ctlSecond.error ?? ""}`);
		check(ctlPause.ok === true, `script_pause refused: ${ctlPause.error}`);
		check([ctlFirst.job_id, ctlSecond.job_id].every((id) => ctlPause.paused?.includes(id as string)), `paused: ${JSON.stringify(ctlPause.paused)}`);
		await waitFor(() => Date.now() / 1000 >= (ctlFirst.next_at ?? 0) + 30, 120_000, 1000);
		check(runCount(ctlFirst.job_id) === 0, `e2e-ctl-first launched while paused: ${runCount(ctlFirst.job_id)} run(s)`);
		const listed = await scriptRequest<CtlReply>("script_list", { source: "e2e-ctl" });
		check(
			listed.ok === true && listed.jobs?.length === 2 && listed.jobs.every((j) => j.enabled === false && j.paused_reason === "script" && j.paused_by === "e2e-ctl"),
			`script_list: ${JSON.stringify(listed)}`,
		);
		check(Date.now() / 1000 < (ctlSecond.next_at ?? 0) - 10, "too late to resume before e2e-ctl-second's slot");
		const resumed = await scriptRequest<CtlReply>("script_resume", { source: "e2e-ctl" });
		check(resumed.ok === true && resumed.resumed?.includes(ctlSecond.job_id as string), `script_resume: ${JSON.stringify(resumed)}`);
	});

	await step("a run with notify_results posts its notice", async () => {
		if (notifyMissing) throw new Pending(`this checkout refuses notify_results (${notifyJob.error}); it lands with the setting`);
		await waitFor(() => ended(runOf(notifyJob.job_id)), waitMs, 1000);
		const r = runOf(notifyJob.job_id);
		check(r?.state === "finished", `run ${r?.state}: ${r?.reason ?? ""}`);
		// With no window attached the host posts the banner itself (osascript on macOS, which the sandbox stops, so its
		// title and text can't be read there; Linux's banner is the next step). The run's record says it was sent, once
		// per (run, transition).
		check(real ? r.summary : r.summary === "Stub run notify finished.", `summary ${JSON.stringify(r.summary)}`);
		check(r.notified?.result, `no result notice sent for ${r.run_id} (notified: ${JSON.stringify(r.notified)})`);
		const plain = runOf(basic.job_id);
		check(!plain?.notified?.result, "the run without notify_results sent a result notice too");
	});

	await step("script_create with an extension: its run loads it with -e, and script_runs returns the run with its session id", async () => {
		check(extJob.ok === true, `request refused: ${extJob.error}`);
		check(extJob.extensions?.length === 1 && extJob.extensions[0] === extFile, `the reply's extensions: ${JSON.stringify(extJob.extensions)}`);
		await waitFor(() => ended(runOf(extJob.job_id)), waitMs, 1000);
		const r = runOf(extJob.job_id);
		check(r, "the run never started");
		check(r.state === "finished", `run ${r.state}: ${r.reason ?? ""} ${r.detail ?? ""}`);
		check(r.session_id, "the run has no session id in the ledger");
		const launch = stubCalls().find((c) => c.kind === "run" && c.argv.includes(`${runDir(r)}/session`));
		if (!real) {
			check(launch, "no omp launch logged for the run");
			const at = launch.argv.indexOf("-e");
			check(at > launch.argv.indexOf("--config") && launch.argv[at + 1] === extFile, `omp's arguments: ${launch.argv.join(" ")}`);
			check(launch.argv.includes("--session-id") && launch.argv[launch.argv.indexOf("--session-id") + 1] === r.session_id, "omp wasn't given the run's session id");
		}
		const byJob = await scriptRequest<RunsReply>("script_runs", { job_id: extJob.job_id });
		check(byJob.ok === true, `script_runs refused: ${byJob.error}`);
		const got = byJob.runs?.[0];
		check(got && byJob.runs?.length === 1 && got.run_id === r.run_id, `script_runs by job_id: ${JSON.stringify(byJob.runs)}`);
		check(got.session_id === r.session_id && got.session_file === r.session_file, `the run's session: ${JSON.stringify(got)}`);
		check(got.state === "finished" && got.extensions?.[0] === extFile, `the run's fields: ${JSON.stringify(got)}`);
		const bySource = await scriptRequest<RunsReply>("script_runs", { source: "e2e", limit: 50 });
		check(bySource.ok === true && bySource.runs?.some((x) => x.run_id === r.run_id), `script_runs by source misses the run: ${bySource.error ?? ""}`);
	});

	if (linux && bannerWhyNot) report("the notice's banner goes through notify-send", "SKIP", bannerWhyNot);
	else if (linux)
		await step("the notice's banner goes through notify-send", async () => {
			if (notifyMissing) throw new Pending("this checkout refuses notify_results");
			// the host posts it once no window has answered for notify.FALLBACK_S (10 s)
			const title = "Agent Scheduler · e2e-notify has something to report";
			const calls = () => (existsSync(notifyLog) ? readFileSync(notifyLog, "utf8").split("\n").filter((l) => l) : []).map((l) => l.split("\x1f"));
			await waitFor(() => calls().some((c) => c[2] === title), 30_000);
			const banner = calls().find((c) => c[2] === title);
			check(banner, `notify-send never posted ${JSON.stringify(title)} (calls: ${JSON.stringify(calls())})`);
			check(banner[0] === "--app-name=Agent Scheduler" && banner[1] === "--", `notify-send got ${JSON.stringify(banner)}`);
			check(real ? banner[3] : banner[3] === "Stub run notify finished.", `the banner's text is ${JSON.stringify(banner[3])}`);
			check(!calls().some((c) => c[2]?.includes("e2e-basic has something")), "e2e-basic, without notify_results, posted a result banner");
		});

	// An event run: started by the event, finished, and the only one of its job.
	const eventRun = async (j: Reply, what: string) => {
		check(!evSetup, evSetup);
		check(j.ok === true, `the ${what} job was refused: ${j.error}`);
		await waitFor(() => ended(runOf(j.job_id)), 90_000, 1000);
		const r = runOf(j.job_id);
		check(r, `no run started (its trigger state: ${JSON.stringify(jobState(j.job_id))})`);
		check(r.trigger === "event", `run trigger ${JSON.stringify(r.trigger)}, expected event`);
		check(r.state === "finished", `run ${r.state}: ${r.reason ?? ""} ${r.detail ?? ""}`);
		const mdPath = join(runDir(r), "trigger.md");
		check(existsSync(mdPath), `the run has no trigger.md in ${runDir(r)}`);
		const md = readFileSync(mdPath, "utf8");
		check(!md.includes("E2E-PANE-OUTPUT"), "trigger.md holds pane output");
		return { r, md };
	};

	await step("command event: a failing command in the folder starts one run, told the command line and status", async () => {
		const { md } = await eventRun(evCmd, "command");
		check(md.includes(`Command: ${failCmd} --flag`), `trigger.md doesn't name the command line:\n${md}`);
		check(md.includes("Exit status: 3"), `trigger.md doesn't give exit status 3:\n${md}`);
		check(!md.includes("More events like it"), "the burst in another folder was counted for it");
		check(runCount(evCmd.job_id) === 1, `${runCount(evCmd.job_id)} runs (the burst in another folder matched it?)`);
	});

	await step("job event: a job finishing starts the job that follows it, told its summary", async () => {
		const a = runOf(basic.job_id);
		check(a?.state === "finished", `e2e-basic's run ${a?.state}`);
		const { r, md } = await eventRun(evChain, "chained");
		check(md.includes("Job: e2e-basic"), `trigger.md doesn't name e2e-basic:\n${md}`);
		// a real omp's summary may span lines, which trigger.md runs together
		check(md.includes(real ? "Summary: " : `Summary: ${a.summary}`), `trigger.md doesn't hold e2e-basic's summary ${JSON.stringify(a.summary)}:\n${md}`);
		check((r.created ?? 0) >= (a.ended ?? 0), "the chained run started before e2e-basic's run ended");
		check(runCount(evChain.job_id) === 1, `${runCount(evChain.job_id)} runs`);
	});

	await step("agent event: an agent done in the folder starts one run; the run's own pane reporting done doesn't", async () => {
		const { r, md } = await eventRun(evAgent, "agent");
		check(md.includes("Agent outcome: finished"), `trigger.md doesn't give the agent's outcome:\n${md}`);
		check(md.includes(`Folder: ${agentFolder}`), `trigger.md doesn't give the folder ${agentFolder}:\n${md}`);
		// the run's pane said working and done as its omp ended (its run counts as observed); a match would have been
		// noted as skipped (cooldown) by now
		check(r.reason_code === "ok", `run reason ${r.reason_code}: its pane's status reports weren't seen`);
		await Bun.sleep(5000);
		const st = jobState(evAgent.job_id);
		check(st?.last_event?.run_id === r.run_id, `last_event ${JSON.stringify(st?.last_event)}`);
		check(!st?.last_skipped, `an event was matched after the run: ${JSON.stringify(st?.last_skipped)}`);
		check(runCount(evAgent.job_id) === 1, `${runCount(evAgent.job_id)} runs`);
	});

	await step("event burst: five failures start one run that counts them; another in the cooldown is skipped", async () => {
		const { md } = await eventRun(evBurst, "burst");
		check(md.includes(`Command: ${failCmd} burst 1`), `trigger.md doesn't describe the first failure:\n${md}`);
		check(md.includes("More events like it in the next 30 seconds: 4"), `trigger.md doesn't say 4 more followed:\n${md}`);
		const more = await tern(["run", burstPane, `${failCmd} burst 6`]);
		check(more.code === 0, `tern run ${burstPane} exited ${more.code}: ${said(more)}`);
		await waitFor(() => jobState(evBurst.job_id)?.last_skipped !== undefined, 20_000);
		const skipped = jobState(evBurst.job_id)?.last_skipped;
		check(skipped?.why === "cooldown", `last_skipped ${JSON.stringify(skipped)}, expected why cooldown`);
		await Bun.sleep(3000);
		check(runCount(evBurst.job_id) === 1, `${runCount(evBurst.job_id)} runs`);
	});

	// The event panes go before the restart, which would bring them back running.
	for (const p of evPanes) await tern(["close", p]);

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

	await step(`downgrade to ${oldTag}: the event job needs fixing there; back on ${newVersion} it keeps its trigger`, async () => {
		check(evCmd.ok === true, `the command job was refused: ${evCmd.error}`);
		const oldValidate = join(oldPkg, "lib", "validate.luau");
		if (existsSync(oldValidate) && /KNOWN_FEATURES\s*=\s*\{[^}]*\bon\s*=\s*true/.test(readFileSync(oldValidate, "utf8")))
			throw new Pending(`${oldTag} already knows event jobs; set TAS_OLD_TAG to a release before 0.18`);
		const before = storedJob(evCmd.job_id);
		check(before?.on, `jobs.json has no trigger for ${evCmd.job_id}`);
		check(before.requires?.includes("on"), `jobs.json's requires ${JSON.stringify(before.requires)} doesn't list on`);
		const runs = runCount(evCmd.job_id);
		const swap = async (pkg: string, version: string) => {
			await installPlugin(pkg);
			const r = await tern(["plugin", "reload", PLUGIN], 70_000);
			check(r.code === 0, `tern plugin reload (${version}) exited ${r.code}: ${said(r)}`);
			const up = await waitFor(async () => {
				const e = (await catalog()).entry;
				return e?.status === "ready" && e.version === version;
			}, 20_000);
			check(up, `${version} isn't ready: ${JSON.stringify((await catalog()).entry)}`);
		};
		await swap(oldPkg, oldVersion);
		await waitFor(() => typeof snapshotJob(evCmd.job_id)?.invalid === "string", 30_000);
		const there = snapshotJob(evCmd.job_id);
		check(there?.invalid, `${oldTag} doesn't show the event job as needing fixing: ${JSON.stringify(there)}`);
		check(/newer/i.test(there.invalid), `${oldTag} says ${JSON.stringify(there.invalid)}, not that a newer version made it`);
		check(runCount(evCmd.job_id) === runs, `${oldTag} ran the event job`);
		check(canonical(storedJob(evCmd.job_id)?.on) === canonical(before.on), `${oldTag} changed the stored trigger: ${JSON.stringify(storedJob(evCmd.job_id))}`);
		await swap(newPkg, newVersion);
		await waitFor(() => canonical(snapshotJob(evCmd.job_id)?.on) === canonical(before.on), 30_000);
		const back = snapshotJob(evCmd.job_id);
		check(canonical(back?.on) === canonical(before.on), `back on ${newVersion} the job's trigger is ${JSON.stringify(back?.on)}, was ${JSON.stringify(before.on)}`);
		check(back?.invalid === undefined, `back on ${newVersion} the job needs fixing: ${back?.invalid}`);
		check(canonical(storedJob(evCmd.job_id)?.on) === canonical(before.on), `jobs.json's trigger changed: ${JSON.stringify(storedJob(evCmd.job_id))}`);
	});

	report(
		"Reopen closed tab on an untrusted run",
		"SKIP",
		"no Tern window can attach to the isolated daemon without opening on your desktop: headless runs (tern serve, shot, plugin test) run their own panes and refuse a daemon, a web tab needs a browser and runs no window half, and a window launched from here can be handed to the Tern you have open",
	);

	await step("script_resume: the resumed job runs at its next slot", async () => {
		const wait = Math.max(0, (ctlSecond.next_at ?? 0) * 1000 - Date.now()) + (real ? 180_000 : 60_000);
		await waitFor(() => ended(runOf(ctlSecond.job_id)), wait, 1000);
		const r = runOf(ctlSecond.job_id);
		check(r?.state === "finished", `e2e-ctl-second: run ${r?.state ?? "never started"} ${r?.reason ?? ""}`);
	});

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
