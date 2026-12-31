// Runs test/scenarios/*.txt in a real headless Tern: `tern plugin test <repo> <scenarios…> --out <temp>`.
// Every scenario runs twice, light then dark. The environment is hermetic: a temp HOME, TMPDIR and
// TERN_CONFIG_DIR, a daemon socket that doesn't exist, system paths only, and an empty ZDOTDIR so Tern's
// login-shell PATH probe never reads your ~/.zshrc (and never finds your omp). No TERN_* variable from
// the caller reaches Tern, so running this from a Tern pane can't touch the live session.
// On macOS the run is wrapped in sandbox-exec so the plugin can't post desktop banners or open Finder. On Linux the
// environment alone keeps it off the desktop: with no DISPLAY, WAYLAND_DISPLAY, DBUS_SESSION_BUS_ADDRESS or
// XDG_RUNTIME_DIR, notify-send and xdg-open find no session. Headless Tern there needs a GPU or Mesa's software
// renderer (lavapipe, Debian/Ubuntu: mesa-vulkan-drivers); STENCIL_GPU and STENCIL_GPU_API pass through to pick one.
// Fails on a non-zero exit, a plugin load/handler/budget/style sheet error in stderr or tern-shot.log,
// or a `compare` that differs. Temp dirs are kept (and printed) on failure, deleted on success.
// Usage: bun test/tern.ts [name…]   (names filter test/scenarios by substring)
// TERN_BIN picks the binary (default: `tern` on PATH); TAS_OLD_TAG the release {{OLD}} extracts (default v0.12.3).
// Scenario templating: {{REPO}} the repo root, {{OLD}} an extraction of that release, {{FIXTURES}} test/fixtures.
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from "fs";
import { basename, dirname, join } from "path";
import { $ } from "bun";

const root = realpathSync(join(import.meta.dir, ".."));
const scenDir = join(root, "test", "scenarios");
const oldTag = process.env.TAS_OLD_TAG || "v0.12.3";
const TIMEOUT_MS = 10 * 60 * 1000;
const SIGNALS = ["failed to load", "handler failed", "exceeded", "style sheet has errors"];
// Later rules win; everything else stays allowed. A global omp is denied too, so Setup reads the same
// on every machine.
const SANDBOX = `(version 1)
(allow default)
(deny process-exec
	(literal "/usr/bin/osascript")
	(literal "/usr/bin/open")
	(literal "/usr/local/bin/omp")
	(literal "/opt/homebrew/bin/omp"))`;

function die(msg: string): never {
	console.log(msg);
	process.exit(1);
}

const bin = process.env.TERN_BIN || Bun.which("tern");
if (!bin || !existsSync(bin)) die("Tern wasn't found. Install it, or set TERN_BIN to the tern binary to test with.");
const binDir = dirname(realpathSync(bin));

const filters = process.argv.slice(2);
const scenarios = readdirSync(scenDir)
	.filter((f) => f.endsWith(".txt") && (filters.length === 0 || filters.some((n) => f.includes(n))))
	.sort();
if (scenarios.length === 0) die(`No scenarios match ${filters.join(" ")} in ${scenDir}.`);

// Short and under /tmp: Tern makes sockets inside TMPDIR, and macOS caps socket paths at 104 bytes.
const box = realpathSync(mkdtempSync("/tmp/tas-tern-"));
const dir = (name: string) => {
	const p = join(box, name);
	mkdirSync(p, { recursive: true });
	return p;
};
const home = dir("home");
const tmp = dir("tmp");
const config = dir("config");
const logs = dir("logs");
const zdot = dir("zdot");
const out = dir("out");
const scenOut = dir("scen");
const work = dir("work");

const texts = scenarios.map((f) => readFileSync(join(scenDir, f), "utf8"));
let old = "";
if (texts.some((t) => t.includes("{{OLD}}"))) {
	old = dir("old");
	try {
		await $`git -C ${root} archive ${oldTag} | tar -x -C ${old}`.quiet();
	} catch (e: unknown) {
		const why = e instanceof $.ShellError ? e.stderr.toString() : String(e);
		die(`Couldn't extract ${oldTag} for {{OLD}}: ${why.trim()}\nFetch the tag, or set TAS_OLD_TAG. Kept: ${box}`);
	}
}
const files = scenarios.map((f, i) => {
	const p = join(scenOut, f);
	writeFileSync(
		p,
		texts[i]
			.replaceAll("{{REPO}}", root)
			.replaceAll("{{OLD}}", old)
			.replaceAll("{{FIXTURES}}", join(root, "test", "fixtures")),
	);
	return p;
});

const env: Record<string, string> = {
	HOME: home,
	PATH: ["/usr/bin", "/bin", "/usr/sbin", "/sbin", binDir].join(":"),
	USER: process.env.USER ?? "",
	LANG: "en_US.UTF-8",
	TMPDIR: tmp,
	TERN_CONFIG_DIR: config,
	TERN_DAEMON_SOCKET: join(box, "none.sock"),
	STENCIL_LOG_DIR: logs,
	SHELL: "/bin/zsh",
	ZDOTDIR: zdot,
};
for (const k of ["STENCIL_GPU", "STENCIL_GPU_API"]) if (process.env[k]) env[k] = process.env[k];
let argv = [bin, "plugin", "test", root, ...files, "--out", out];
if (process.platform === "darwin" && existsSync("/usr/bin/sandbox-exec")) argv = ["/usr/bin/sandbox-exec", "-p", SANDBOX, ...argv];

console.log(`tern: ${bin}\nscenarios: ${scenarios.map((f) => basename(f, ".txt")).join(", ")}`);
const started = Date.now();
const proc = Bun.spawn(argv, { cwd: work, env, stdout: "pipe", stderr: "pipe" });
let timedOut = false;
const timer = setTimeout(() => {
	timedOut = true;
	proc.kill("SIGKILL");
}, TIMEOUT_MS);
const [stdout, stderr] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
const code = await proc.exited;
clearTimeout(timer);
writeFileSync(join(box, "stdout.txt"), stdout);
writeFileSync(join(box, "stderr.txt"), stderr);
const logPath = join(logs, "tern-shot.log");
const log = existsSync(logPath) ? readFileSync(logPath, "utf8") : "";

const reasons: string[] = [];
const bad: string[] = [];
const take = (src: string, text: string, test: (l: string) => boolean) => {
	const hit = text.split("\n").filter(test);
	for (const l of hit) bad.push(`${src}: ${l.length > 300 ? l.slice(0, 300) + "…" : l}`);
	return hit.length;
};
const signal = (l: string) => SIGNALS.some((s) => l.includes(s));
if (timedOut) reasons.push(`timed out after ${TIMEOUT_MS / 60000} min`);
if (code !== 0) {
	reasons.push(`exit ${code}`);
	take("stdout", stdout, (l) => l.startsWith("error:") || /run\(s\) failed/.test(l));
	take("stderr", stderr, (l) => l.startsWith("error:") || /run\(s\) failed/.test(l));
}
const logged = take("stderr", stderr, signal) + take("tern-shot.log", log, signal);
if (logged > 0) reasons.push(`${logged} plugin error line(s)`);
const differs = take("stdout", stdout, (l) => /\bdiffers\s*$/.test(l));
if (differs > 0) reasons.push(`${differs} compare(s) differ`);

const secs = ((Date.now() - started) / 1000).toFixed(1);
if (reasons.length === 0) {
	rmSync(box, { recursive: true, force: true });
	console.log(`ok: ${scenarios.length} scenario(s), light and dark, in ${secs}s`);
	process.exit(0);
}
console.log(`FAIL: ${reasons.join("; ")} (${secs}s)`);
for (const l of bad.slice(0, 40)) console.log(`  ${l}`);
if (bad.length > 40) console.log(`  … ${bad.length - 40} more`);
console.log(`Kept: ${box} (stdout.txt, stderr.txt, logs/tern-shot.log, out/ for the shots)`);
process.exit(1);
