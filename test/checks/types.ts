// The committed tern.d.luau is what `tern plugin types` writes for the installed Tern. Runs it on a temp copy of
// the package, so the checkout is never written.
import { copyFileSync, mkdtempSync, readFileSync, rmSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";
import { NO_TERN, root, type Result } from "./common";

export function types(): Result {
	const tern = Bun.which("tern");
	if (tern === null) return { problems: [], skip: NO_TERN };
	const dir = mkdtempSync(join(tmpdir(), "tas-types-"));
	try {
		copyFileSync(join(root, "plugin.toml"), join(dir, "plugin.toml"));
		const proc = Bun.spawnSync([tern, "plugin", "types", dir]);
		if (proc.exitCode !== 0) return { problems: [`tern.d.luau:1: \`tern plugin types\` failed: ${proc.stderr.toString().trim()}`] };
		const want = readFileSync(join(dir, "tern.d.luau"), "utf8").split("\n");
		const have = readFileSync(join(root, "tern.d.luau"), "utf8").split("\n");
		let i = 0;
		while (i < want.length && want[i] === have[i]) i++;
		if (i === want.length && want.length === have.length) return { problems: [] };
		const version = Bun.spawnSync([tern, "--version"]).stdout.toString().trim();
		return { problems: [`tern.d.luau:${i + 1}: differs from what ${version} writes; run \`tern plugin types .\``] };
	} finally {
		rmSync(dir, { recursive: true, force: true });
	}
}
