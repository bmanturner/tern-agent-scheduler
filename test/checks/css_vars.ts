// Every var(--x) in the package's style sheets is set in the same sheet or is a custom property Tern documents for
// plugin sheets. The list comes from `tern docs styles/variables` at check time, so it follows the installed Tern.
import { readdirSync, readFileSync } from "fs";
import { join, relative } from "path";
import { NO_TERN, root, type Result } from "./common";

const PAGE = "styles/variables";
const SKIP_DIRS: Record<string, true> = { node_modules: true, test: true, docs: true, notes: true };

// Every `--name` the page writes in code spans, in its tables and its text. `--fill-1`…`--fill-4` spans expand;
// `--H…` hue roles expand to each hue the page names ("Each semantic hue H (`accent`, …)"); a `<token>` part
// (`--omp-<token>`) stands for any name part.
function documented(page: string): { names: Set<string>; patterns: RegExp[] } {
	const hues = [...(page.match(/hue H \(([^)]*)\)/)?.[1] ?? "").matchAll(/`([\w-]+)`/g)].map((m) => m[1]);
	const names = new Set<string>();
	const patterns: RegExp[] = [];
	for (const m of page.matchAll(/`--([\w-]*?)(\d+)`\s*…\s*`--([\w-]*?)(\d+)`/g)) {
		if (m[1] !== m[3]) continue;
		for (let i = Number(m[2]); i <= Number(m[4]); i++) names.add(`--${m[1]}${i}`);
	}
	for (const [, name] of page.matchAll(/`(--[^`\s]+)`/g)) {
		if (name.includes("<")) {
			patterns.push(new RegExp(`^${name.replace(/<[^>]*>/g, "\u0000").replace(/[^\w\u0000-]/g, "\\$&").replaceAll("\u0000", "[\\w-]+")}$`));
		} else if (name === "--H" || name.startsWith("--H-")) {
			for (const hue of hues) names.add(`--${hue}${name.slice(3)}`);
		} else {
			names.add(name);
		}
	}
	return { names, patterns };
}

function sheets(dir: string): string[] {
	const out: string[] = [];
	for (const e of readdirSync(dir, { withFileTypes: true })) {
		if (e.isDirectory()) {
			if (!e.name.startsWith(".") && !SKIP_DIRS[e.name]) out.push(...sheets(join(dir, e.name)));
		} else if (e.name.endsWith(".css")) {
			out.push(join(dir, e.name));
		}
	}
	return out.sort();
}

export function cssVars(): Result {
	const tern = Bun.which("tern");
	if (tern === null) return { problems: [], skip: NO_TERN };
	const proc = Bun.spawnSync([tern, "docs", PAGE]);
	const { names, patterns } = documented(proc.stdout.toString());
	if (proc.exitCode !== 0 || names.size === 0) {
		return { problems: [`manager.css:1: \`tern docs ${PAGE}\` gave no variable list: ${proc.stderr.toString().trim()}`] };
	}
	const problems: string[] = [];
	for (const file of sheets(root)) {
		// Comments become blank space of the same length, so offsets still map to the right lines.
		const css = readFileSync(file, "utf8").replace(/\/\*[\s\S]*?\*\//g, (c) => c.replace(/[^\n]/g, " "));
		const own = new Set([...css.matchAll(/(?<![\w-])(--[\w-]+)\s*:/g)].map((m) => m[1]));
		for (const m of css.matchAll(/var\(\s*(--[\w-]+)/g)) {
			const name = m[1];
			if (own.has(name) || names.has(name) || patterns.some((p) => p.test(name))) continue;
			const line = css.slice(0, m.index).split("\n").length;
			problems.push(`${relative(root, file)}:${line}: var(${name}) is neither set in this sheet nor listed by \`tern docs ${PAGE}\``);
		}
	}
	return { problems };
}
