# Agent notes

## Tern version

The plugin states one Tern version: the one it was most recently built and tested on. It is also the minimum: Tern refuses to load the plugin on an older release. Code and docs carry no notes about how older Tern versions behaved. When you build and test against a newer Tern, update all of these to that version together:

- `lib/const.luau`, `TESTED_TERN`. Settings › Setup (`setup_rows` in `lib/run_setup.luau`) flags a `tern` command-line tool older than this, and the fake `tern --version` in `test/fake_tern.luau` prints it, so the tests run as the tested version.
- `plugin.toml`, `min_tern_version`.
- `README.md`, the "Built and tested on Tern X" line under Install.
- `tern.d.luau`: regenerate with `tern plugin types .`.

Then run `bun run test` and `bun run check`, and name the version in the next `CHANGELOG.md` entry. CI's Tern job installs the version in `min_tern_version`, so it follows the bump. `bun run check` fails when the README line, `min_tern_version` or a version in `tern.d.luau` differs from `TESTED_TERN`, when `tern.d.luau` differs from what the installed Tern writes, or when the code spells a Tern version instead of reading the constant.

## Releasing

`tern plugin install` clones the tip of `main`, so whatever lands on `main` reaches users on their next update. Keep `main` releasable and CI green. CI has two workflows, on pushes to `main` and on pull requests:

- `test.yml` (Ubuntu, fast): `bun run test` and `bun run check`; its `types` and `css-vars` checks skip there, having no Tern.
- `tern.yml`, two jobs that install Tern at `min_tern_version` with `https://stencil.so/tern.sh --version`, run `bun run check` and fail if `types` or `css-vars` skips, then `bun run test:tern`:
  - `scenarios` (macOS, about two minutes of job time): every scenario (`{{OLD}}` the wrapper's default v0.12.3), then the scenarios that load `{{OLD}}` again with `TAS_OLD_TAG` set to the newest `v*` tag other than `plugin.toml`'s version. On failure it uploads the kept output (stdout, stderr, `tern-shot.log`, the shots, the templated scenarios) as the `tern-scenarios` artifact.
  - `linux` (Ubuntu, about five minutes): the Linux code paths (notify-send, systemd-inhibit, the XDG autostart entry and data paths) in a real Tern. It apt-installs `zsh` (the tests' shell), `mesa-vulkan-drivers` (lavapipe: headless Tern on a machine with no GPU stops with "no GPU adapter" without it), `libnotify-bin` and `bubblewrap`, then runs every scenario and `bun run test:e2e` upgrading from the newest `v*` tag other than `plugin.toml`'s version. On failure it uploads the kept scenario and e2e output as the `tern-linux` artifact.

1. Bump `version` in `plugin.toml` (semver; Tern only displays it).
2. Add a `CHANGELOG.md` section for it: user-facing changes under Added, Changed and Fixed, and the Tern version it was built and tested on. Call out anything users must act on.
3. Run `bun run test` and `bun run test:tern`. The second runs `test/scenarios/` in a real headless Tern; if the tested Tern version isn't the one installed, point `TERN_BIN` at that version's `tern` binary.
4. Commit, tag `vX.Y.Z`, push `main` and the tag.
5. `gh release create vX.Y.Z --title vX.Y.Z --notes-file <that section>`.

## Public contracts

The `script_create`, `script_runs`, `script_list`, `script_pause`, `script_resume`, `script_run_now` and `script_info` intents and their replies ([docs/script-api.md](docs/script-api.md), summarised in the README's "From a script") are a public API that scripts and other agents depend on. Add fields only as optional ones, never rename or remove a field or change what one means, and bump `format` only for a breaking change. They are the only kinds the file channel accepts (`const.INTENT_KINDS`), and `script_info` lists them with their field tables, so a new kind or field appears there by itself. Windows talk to the host half with plugin messages (`lib/ops.luau`); those ops, Carly's internals and saved manager state are internal and may change, but keep saved state and manager args readable by the previous release.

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

Before a release, run `bun run test:e2e` (`test/e2e.ts`) instead of trying things by hand on a throwaway daemon. It takes about three minutes, mostly waiting for runs it schedules a minute out, and checks in a real Tern session daemon of its own: this checkout loads, upgrading from the last release (`TAS_OLD_TAG`, default the newest `v*` tag) keeps jobs and writes `backups/`, `script_create` replies with a link, a run is launched, tracked and finished with its summary and cost in the ledger, a `notify_results` run sends its notice, a job with an extension launches omp with `-e` and `script_runs` returns its run with the session id, a job with its own `session` opens its run there and `script_pause` with `stop_running` stops it, a job `script_pause` paused by source doesn't launch at its slot and one `script_resume` resumed runs at its next, event jobs run once for a failing command in their folder, after the job they follow and when an agent finishes there (not for their own run's pane), a burst of events makes one run and a later one is skipped for the cooldown, a daemon restart starts no second omp and keeps the run's pane, an untrusted run's reopened chat starts in its run dir, the release shows an event job as needing fixing and coming back keeps its trigger, and the logs hold no plugin errors. Each step prints PASS, FAIL, SKIP (can't be checked there, and why) or PEND (waits on work that hasn't landed, and what); any FAIL exits 1.

- Isolation: the daemon's socket and state, its logs, `HOME`, `TMPDIR`, the `XDG_*` dirs, omp's agent dir (`PI_CODING_AGENT_DIR`) and a `ZDOTDIR` holding only an empty `.zshrc` (so panes get Tern's shell integration, which command events need) and a `.zshenv` that skips Ubuntu's global `compinit` (under bwrap it stops at an "insecure directories" question) all live under a temp root in `/tmp`, and no variable of yours reaches the daemon or its panes. On macOS everything it starts runs under `sandbox-exec`: no writes under your home folder, no reads of `~/.omp`, no connection to your live daemon's socket, no desktop banners. On Linux it needs `bwrap` (bubblewrap) and runs everything under it: the system read-only but the temp root, `~/.omp`, your live daemon's socket, `xdg-open` and any global omp hidden, a network namespace of its own (no network) unless `TAS_E2E_REAL_OMP=1`, and `notify-send` swapped for a stub that logs each banner, so the notice step checks the banner itself there. The plugin finds the `tern` under test as `~/.local/bin/tern` in the temp home, where Tern's Linux installer links it. It refuses to start if its socket would be the live one, stops only its own daemon and processes whose command line holds the temp root (also on Ctrl-C), deletes the root when nothing failed and keeps it, printed, when something did.
- omp is the stub `test/e2e/omp` by default: offline, free and deterministic, with no network allowed. `TAS_E2E_REAL_OMP=1` runs the real omp (`TAS_E2E_OMP`, else `omp` on `PATH`) for the runs that finish, with the pinned agent dir and `TAS_E2E_MODEL` (default `anthropic/claude-haiku-5-5` when `ANTHROPIC_API_KEY` is set). It needs an API key in the environment and never reads your logins or credential files; without one it says why and uses the stub.
- Reopen closed tab needs a window, and no window can attach to the isolated daemon without opening on your desktop, so the run reports it as SKIP: check it by hand.
