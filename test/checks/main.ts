// `bun run check`: the static checks. Prints one `file:line: …` line per problem, then `ok`, `FAIL` or `skip` per
// check, and exits 1 if any check fails. Checks that need the `tern` command skip when it isn't on PATH (as in CI).
//   typecheck     luau-lsp over host.luau, window.luau, blocks/*.luau and lib/*.luau against tern.d.luau
//   types         tern.d.luau equals what `tern plugin types` writes for the installed Tern
//   css-vars      every var(--x) in the package's sheets is set there or documented by Tern for plugins
//   tern-version  README, plugin.toml and tern.d.luau name lib/const.luau TESTED_TERN
import type { Result } from "./common";
import { cssVars } from "./css_vars";
import { ternVersion } from "./tern_version";
import { typecheck } from "./typecheck";
import { types } from "./types";

const checks: [string, () => Result | Promise<Result>][] = [
	["typecheck", typecheck],
	["types", types],
	["css-vars", cssVars],
	["tern-version", ternVersion],
];

let failed = 0;
for (const [name, run] of checks) {
	const { problems, skip } = await run();
	if (skip !== undefined) {
		console.log(`skip ${name}: ${skip}`);
		continue;
	}
	for (const p of problems) console.log(p);
	if (problems.length > 0) {
		failed++;
		console.log(`FAIL ${name}: ${problems.length} problem${problems.length === 1 ? "" : "s"}`);
	} else {
		console.log(`ok ${name}`);
	}
}
process.exit(failed > 0 ? 1 : 0);
