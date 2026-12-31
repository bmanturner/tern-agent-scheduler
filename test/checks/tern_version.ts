// The plugin names one Tern version (AGENTS.md, "Tern version"): lib/const.luau TESTED_TERN. README's "Built and
// tested on Tern X" line, plugin.toml's min_tern_version and any version tern.d.luau states must equal it, and the
// code and the fake `tern --version` read the constant instead of spelling a version.
import { readFileSync } from "fs";
import { join } from "path";
import { root, type Result } from "./common";

// Every match of `re` (which must have the g flag) in `file`, with its 1-based line.
function find(file: string, re: RegExp): { line: number; m: RegExpMatchArray }[] {
	const text = readFileSync(join(root, file), "utf8");
	return [...text.matchAll(re)].map((m) => ({ line: text.slice(0, m.index).split("\n").length, m }));
}

export function ternVersion(): Result {
	const consts = find("lib/const.luau", /^\s*TESTED_TERN\s*=\s*"([^"]*)"/gm);
	if (consts.length !== 1) return { problems: [`lib/const.luau:1: expected one TESTED_TERN = "X.Y.Z", found ${consts.length}`] };
	const tested = consts[0].m[1];
	const problems: string[] = [];
	const expect = (file: string, re: RegExp, what: string, required: boolean) => {
		const hits = find(file, re);
		if (hits.length === 0 && required) problems.push(`${file}:1: no ${what} (lib/const.luau TESTED_TERN is ${tested})`);
		for (const { line, m } of hits) {
			if (m[1] !== tested) problems.push(`${file}:${line}: ${what} says ${m[1]}, lib/const.luau TESTED_TERN is ${tested}`);
		}
	};
	expect("README.md", /Built and tested on Tern (\d+(?:\.\d+)*)/g, '"Built and tested on Tern X" line', true);
	expect("plugin.toml", /^min_tern_version\s*=\s*"([^"]*)"/gm, "min_tern_version", true);
	expect("tern.d.luau", /\bTern v?(\d+\.\d+\.\d+)/gi, "a Tern version", false);
	for (const file of ["lib/runner.luau", "lib/run_setup.luau", "test/fake_tern.luau", "test/runner_io.luau"]) {
		for (const { line, m } of find(file, /\btern v?\d+\.\d+\.\d+/gi)) {
			problems.push(`${file}:${line}: "${m[0]}" spells a Tern version; use lib/const.luau TESTED_TERN`);
		}
	}
	return { problems };
}
