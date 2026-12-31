# Agent notes

## Tern version

The plugin states one Tern version: the one it was most recently built and tested on. It is also the minimum: Tern refuses to load the plugin on an older release. Code and docs carry no notes about how older Tern versions behaved. When you build and test against a newer Tern, update all of these to that version together:

- `plugin.toml`, `min_tern_version`.
- `README.md`, the "Built and tested on Tern X" line under Install.
- `lib/runner.luau`, `setup_rows`: the `version_at_least` check on the Tern row and its "built and tested on" message. Settings › Setup flags an older `tern` command-line tool than the one running the plugin.
- `test/fake_tern.luau` and `test/runner_io.luau`: the fake `tern --version` output, so the tests run as the tested version.
- `tern.d.luau`: regenerate with `tern plugin types .`.

Then run `bun run test`, and name the version in the next `CHANGELOG.md` entry.

## Releasing

`tern plugin install` clones the tip of `main`, so whatever lands on `main` reaches users on their next update. Keep `main` releasable and CI (`.github/workflows/test.yml`) green.

1. Bump `version` in `plugin.toml` (semver; Tern only displays it).
2. Add a `CHANGELOG.md` section for it: user-facing changes under Added, Changed and Fixed, and the Tern version it was built and tested on. Call out anything users must act on.
3. Run `bun run test` and `bun run test:tern`. The second runs `test/scenarios/` in a real headless Tern; if the tested Tern version isn't the one installed, point `TERN_BIN` at that version's `tern` binary.
4. Commit, tag `vX.Y.Z`, push `main` and the tag.
5. `gh release create vX.Y.Z --title vX.Y.Z --notes-file <that section>`.

## Public contracts

The `script_create` intent and its reply ([docs/script-api.md](docs/script-api.md), summarised in the README's "From a script") are a public API that scripts and other agents depend on. Add fields only as optional ones, never rename or remove a field or change what one means, and bump `format` only for a breaking change. It is the only kind the file channel accepts. Windows talk to the host half with plugin messages (`lib/ops.luau`); those ops, Carly's internals and saved manager state are internal and may change, but keep saved state and manager args readable by the previous release.

## Window budget

Every window-half call has a 50 ms budget for the plugin's own Lua (native calls don't count, but one call may take at most ten budgets of CPU time and a hundred budgets of wall time, blocked native calls included). A call over it raises `tern: <hook> exceeded <n> ms` and Tern pauses that hook (every timer callback, say) for 5 s, doubling on repeats within 10 min, up to 5 min; `pcall` can't catch it. Keep timer passes far below it: the status pass logs anything over `const.WINDOW_SLOW_MS` (20 ms), and `window.luau` logs `budget` events and the status line shows *Agent Scheduler paused* while a hook is paused.

## Developing

The plugin is usually linked (`tern plugin link .`), and any write inside the package folder reloads it, including docs, `CHANGELOG.md` and scratch files. Put scratch output outside the repo, and expect a reload after every save while timing anything in a live window.

`bun run test:tern` (`test/tern.ts`) runs every `test/scenarios/*.txt` with `tern plugin test`, light then dark, and fails on a non-zero exit, a `failed to load`, `handler failed`, `exceeded` or `style sheet has errors` line, or a `compare` that differs. Pass names to run some: `bun run test:tern 04`. Keep scenarios hermetic:

- Write them in `test/scenarios/`, never directly in `test/` (the goldens are `.txt` too) or `tests/`.
- Start each with `ready` then `run "sleep 1" done`, so Tern's early self-reload lands before anything opens.
- Use `{{REPO}}`, `{{OLD}}` (the last release, `TAS_OLD_TAG`, extracted to temp) and `{{FIXTURES}}` instead of absolute paths, and keep files the scenario writes inside its headless home (`$HOME` in `run`) or temp.
- Never pass `--out` inside the repo, and never run `tern plugin test` on this plugin without the wrapper: plugin processes inherit the caller's environment, so they could reach your live Tern, your shell profile's omp and your desktop.
- `plugins expect` can't read sheets or form fields; check those with `expect-node` and `.pf-row[data-row='<id>']` selectors.
