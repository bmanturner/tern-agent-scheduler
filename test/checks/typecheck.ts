// Luau type check of the plugin's sources against Tern's definitions (tern.d.luau), the way Tern's docs set up
// luau-lsp (guides/debugging, "Type-checking with luau-lsp"). Uses a pinned luau-lsp release, downloaded on first
// use into ~/.cache/tern-agent-scheduler (or $XDG_CACHE_HOME); LUAU_LSP names a binary to use instead.
import { chmodSync, existsSync, mkdirSync, readdirSync, rmSync } from "fs";
import { homedir } from "os";
import { join } from "path";
import { root, type Result } from "./common";

const VERSION = "1.71.0";

function asset(): string {
	if (process.platform === "darwin") return "luau-lsp-macos.zip";
	if (process.platform === "linux") return process.arch === "arm64" ? "luau-lsp-linux-arm64.zip" : "luau-lsp-linux-x86_64.zip";
	throw new Error(`no luau-lsp download for ${process.platform}; set LUAU_LSP to a luau-lsp ${VERSION} binary`);
}

async function luauLsp(): Promise<string> {
	if (process.env.LUAU_LSP) return process.env.LUAU_LSP;
	const dir = join(process.env.XDG_CACHE_HOME || join(homedir(), ".cache"), "tern-agent-scheduler", `luau-lsp-${VERSION}`);
	const bin = join(dir, "luau-lsp");
	if (existsSync(bin)) return bin;
	mkdirSync(dir, { recursive: true });
	const url = `https://github.com/JohnnyMorganz/luau-lsp/releases/download/${VERSION}/${asset()}`;
	console.log(`downloading ${url}`);
	const res = await fetch(url);
	if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
	const zip = join(dir, "luau-lsp.zip");
	await Bun.write(zip, res);
	const unzip = Bun.spawnSync(["unzip", "-o", "-q", zip, "-d", dir]);
	rmSync(zip);
	if (unzip.exitCode !== 0) throw new Error(`unzip ${url}: ${unzip.stderr.toString()}`);
	chmodSync(bin, 0o755);
	return bin;
}

export async function typecheck(): Promise<Result> {
	const files = ["host.luau", "window.luau"];
	for (const dir of ["blocks", "lib"]) {
		for (const f of readdirSync(join(root, dir)).sort()) if (f.endsWith(".luau")) files.push(`${dir}/${f}`);
	}
	const proc = Bun.spawnSync([await luauLsp(), "analyze", "--platform=standard", "--definitions=@tern=tern.d.luau", ...files], { cwd: root });
	// One finding is a `file(line,col): Kind: message` line followed by indented or bare continuation lines.
	const problems: string[] = [];
	for (const line of (proc.stdout.toString() + proc.stderr.toString()).split("\n")) {
		if (line.trim() === "" || line.startsWith("[INFO]")) continue;
		const m = line.match(/^(\S.*?)\((\d+),(\d+)\): (.*)$/);
		if (m) problems.push(`${m[1]}:${m[2]}:${m[3]}: ${m[4].trim()}`);
		else if (problems.length > 0) problems[problems.length - 1] += ` ${line.trim()}`;
		else problems.push(`tern.d.luau:1: luau-lsp: ${line.trim()}`);
	}
	if (proc.exitCode !== 0 && problems.length === 0) problems.push(`tern.d.luau:1: luau-lsp analyze exited with ${proc.exitCode}`);
	return { problems };
}
