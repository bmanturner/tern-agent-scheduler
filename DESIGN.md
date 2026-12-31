---
name: Agent Scheduler
description: Scheduled omp agent runs inside Tern, drawn entirely in Tern's own view kit and theme.
colors:
  text-primary: "var(--t1)"
  text-secondary: "var(--t2)"
  text-meta: "var(--t3)"
  hairline: "var(--l2)"
  hairline-strong: "var(--l3)"
  hairline-max: "var(--l4)"
  card: "var(--bg-4)"
  wash: "var(--fill-2)"
  accent: "var(--accent)"
  accent-ink: "var(--accent-ink)"
  accent-fill: "var(--accent-fill)"
  accent-tint-strong: "var(--accent-tint-strong)"
  accent-ring: "var(--accent-ring)"
  live: "var(--live)"
  live-tint: "var(--live-tint)"
  live-tint-strong: "var(--live-tint-strong)"
  bad: "var(--bad)"
  bad-tint: "var(--bad-tint)"
  bad-border: "var(--bad-border)"
  bad-fill: "var(--bad-fill)"
  bad-fill-hover: "var(--bad-fill-hover)"
  warn: "var(--warn)"
  warn-ink: "var(--warn-ink)"
  ok: "var(--ok)"
  on-fill: "#fff"
  grad-ink: "var(--grad-ink)"
typography:
  body:
    fontFamily: "var(--sans)"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: "18px"
  detail-title:
    fontFamily: "var(--sans)"
    fontSize: "17px"
    fontWeight: 650
  button-label:
    fontFamily: "var(--sans)"
    fontSize: "12.5px"
    fontWeight: 500
  group-heading:
    fontFamily: "var(--sans)"
    fontSize: "12px"
    fontWeight: 550
    lineHeight: "16px"
  numeral:
    fontFamily: "var(--mono)"
    fontFeature: "tnum"
  now-pill:
    fontFamily: "var(--mono)"
    fontWeight: 600
    fontFeature: "tnum"
  keycap:
    fontFamily: "var(--mono)"
    fontSize: "11px"
    fontWeight: 500
    lineHeight: "18px"
rounded:
  key: "4px"
  chip: "var(--r-chip)"
  ctl: "var(--r-ctl)"
  card: "var(--r-card)"
spacing:
  gap-xs: "2px"
  gap-sm: "6px"
  gap-md: "10px"
  gap-lg: "16px"
  row-y: "7px"
  block: "12px"
  card: "16px"
  dock-groups: "20px"
components:
  list-row:
    rounded: "{rounded.ctl}"
    padding: "7px 0"
  list-row-picked:
    backgroundColor: "{colors.accent-tint-strong}"
    rounded: "{rounded.ctl}"
  countdown-row:
    textColor: "{colors.text-primary}"
    rounded: "{rounded.ctl}"
    padding: "7px 8px 7px 10px"
  countdown-row-hover:
    backgroundColor: "{colors.wash}"
  live-row:
    backgroundColor: "{colors.live-tint}"
    rounded: "{rounded.ctl}"
    padding: "0 8px 0 14px"
  now-pill:
    backgroundColor: "{colors.accent-fill}"
    textColor: "{colors.on-fill}"
    typography: "{typography.now-pill}"
    rounded: "{rounded.chip}"
    padding: "3px 9px"
  needs-you-count:
    textColor: "{colors.warn-ink}"
    typography: "{typography.button-label}"
    rounded: "{rounded.ctl}"
    height: "22px"
  detail-card:
    backgroundColor: "{colors.card}"
    rounded: "{rounded.card}"
    padding: "{spacing.card}"
  latest-result:
    rounded: "{rounded.ctl}"
    padding: "10px 12px"
  latest-result-failed:
    backgroundColor: "{colors.bad-tint}"
    rounded: "{rounded.ctl}"
    padding: "10px 12px"
  detail-settings:
    backgroundColor: "{colors.wash}"
    rounded: "{rounded.ctl}"
    padding: "{spacing.block}"
  keycap:
    backgroundColor: "{colors.wash}"
    textColor: "{colors.text-secondary}"
    typography: "{typography.keycap}"
    rounded: "{rounded.key}"
    padding: "0 5px"
  button-default:
    backgroundColor: "{colors.wash}"
    textColor: "{colors.text-secondary}"
    typography: "{typography.button-label}"
    rounded: "{rounded.ctl}"
    padding: "0 10px"
    height: "28px"
  button-primary:
    textColor: "{colors.grad-ink}"
    typography: "{typography.button-label}"
    rounded: "{rounded.ctl}"
    padding: "0 10px"
    height: "28px"
  button-quiet:
    textColor: "{colors.text-secondary}"
    typography: "{typography.button-label}"
    rounded: "{rounded.ctl}"
    padding: "0 10px"
    height: "28px"
  button-danger:
    textColor: "{colors.bad}"
    typography: "{typography.button-label}"
    rounded: "{rounded.ctl}"
    padding: "0 10px"
    height: "28px"
  button-delete-armed:
    backgroundColor: "{colors.bad-fill}"
    textColor: "{colors.on-fill}"
    typography: "{typography.button-label}"
    rounded: "{rounded.ctl}"
    padding: "0 10px"
    height: "28px"
  button-delete-armed-hover:
    backgroundColor: "{colors.bad-fill-hover}"
---

# Design System: Agent Scheduler

## Overview

**Creative North Star: "The Logbook at the Now Line"**

The manager reads like a ship's log kept by Tern itself: what ran since you last looked sits above a single accent line marked with the current time, and what runs next sits below it, in time order. Everything is a plain row in Tern's own list, in Tern's own type and theme colours. The plugin owns no palette, no font, no logo and no chrome of its own; its only additions are a handful of marks that say *new*, *failed*, *running*, *needs you*, *picked* and *now*, each drawn with one of Tern's hue roles and each repeated in a glyph or a word.

This is an Operate surface (the approved surface brief is `.impeccable/briefs/manager.md`). Restraint is the craft: the timeline answers "what happened, what needs me, what's next" before any authoring control appears, the job details are one flat card beside the list, and every action is a Tern button or menu entry that shows its key. Wherever the kit already has a component (list `item`, `agent` row, `prefs` page, `picker`, `overlay`, `menu`, `kv`, `button`, widget card), the manager uses it; `manager.css` only adjusts metrics the kit has no prop for, and its header comment lists each kit-internal class it touches and why.

Rejected outright: a separate brand or palette, hex colours in sheets, charts, stat tiles or count badges in the manager (the run-duration bar chart and the totals strip were removed), inline expanding rows, full-row status washes, glows, and a follower overlay for selection.

**Key Characteristics:**
- Theme-following: every colour is a Tern variable or a kit `tone`, so light, dark, any user theme and Increase Contrast work without plugin rules.
- Sans for words, mono with tabular figures for every time, duration and cost.
- Flat: one tonal card, hairlines and inset rings; no drop shadows of the plugin's own.
- Status is a glyph plus a word plus (optionally) a tone, from one shared table (`lib/states.luau`), never colour alone.
- Keyboard-first and pointer-complete: each key has a button or menu entry, and each of those shows its key.

## Colors

The palette is Tern's: neutral text steps and hairlines, with four semantic hues (accent, live, bad, warn, plus ok in the widget) used only to mean something.

All values in the frontmatter are Tern variable names, not colours: Tern writes them per theme and appearance (`/tmp/tern-docs-1.0.8/styles/variables.md`). Read the role, never the kit's default hex. There are two literals, both white text on a fill role that guarantees 4.5:1 against `#fff`: the now pill on `--accent-fill` and the armed Delete button on `--bad-fill`.

### Primary
- **Accent** (`--accent`): the now rule's 1px line, the left-edge marker on a fresh result (`[data-role='tas.new']`), and the picked row's ring under Increase Contrast. Strokes and edges only, never text.
- **Accent ink** (`--accent-ink`): coloured text, used for one thing: the countdown of a run due within 5 minutes (`tas.countdown-soon`, and the `accent mono` value span in `lib/mgr_list.luau` and `lib/mgr_live.luau`).
- **Accent fill** (`--accent-fill`): the ground of the "now · 22:40" pill; Tern's primary button gradient is the only other filled accent on screen.
- **Selection wash and ring** (`--accent-tint-strong`, `--accent-ring`): the picked row (`[data-mark='pick']`), identical at rest and hovered. On the wash, the row's detail and muted text step up from `--t3` to `--t2`.

### Secondary
- **Live** (`--live`, `--live-tint`, `--live-tint-strong`): runs in flight. A 6px pulsing dot and a left-to-right `--live-tint` gradient wash on `tas.live-row`; the kit's `agent` row carries the rest. The status line's single-run segment uses the kit's `pending` tone, which is `--live`.
- **Bad** (`--bad`, `--bad-tint`, `--bad-border`): failure. The left-edge marker on a fresh failed result (`tas.new-failed`), and the "Latest result" block when the last run failed (`tas.latest-failed`). Elsewhere failure is the kit's `error` tone on a span or icon.
- **Bad fill** (`--bad-fill`, `--bad-fill-hover`): one use, the armed Delete in the list dock and the details dock alike ("Delete nightly-tests?", `tas.delete-armed`), the only filled danger button.
- **Warn** (`--warn`, via the `warning` tone): needs you, blocked, missed, needs fixing, unsafe settings (the Approval row's warning hint), "All jobs paused", and dock notices such as the two-press delete prompt.
- **Warn ink** (`--warn-ink`): the ⚠ glyph that replaces the kit's hollow ring on a needs-you `agent` row, and the header's "⚠ 1 needs you" button (`tas.needs-count`).
- **Ok** (`--ok`, via the `ok` tone): only the widget's spark strip bars for finished runs. The manager marks success with a ✓ glyph and neutral text instead.

### Neutral
- **Text steps** (`--t1`, `--t2`, `--t3`): names and body in `--t1`; times, durations and costs in `--t2` (`.sf-t-mono`, `.sf-t-num`, `.sf-elapsed`), kept at `--t2` rather than `--t3` so they hold up in light themes; the quiet line ("Nothing new since 08:00.") and help group headings in `--t3`.
- **Card and wash** (`--bg-4`, `--fill-2`): the job details card is `--bg-4`; the recessed settings block, keycaps and hovered countdown rows are `--fill-2`.
- **Hairlines** (`--l2`, `--l3`, `--l4`): `--l2` for the latest-result outline, keycap rings and the help hairline; `--l3` for the details card edge; `--l4` replaces both under Increase Contrast.

### Named Rules
**The Role Not Value Rule.** A colour in `manager.css` is always `var(--role)`: pick `--H`, `--H-ink`, `--H-fill`, `--H-tint`, `--H-tint-strong`, `--H-border` or `--H-ring` by what is painted, and never mix a base hue yourself. The file's first comment states this; any hex other than `#fff` on `--accent-fill` or `--bad-fill` fails review.

**The Mark Not Wash Rule.** Status colours the edge, the glyph or the word, not the row. New results get a 2px left bar, not a tint; failure gets a tinted block only once, in the details card's latest-result callout. The live row's wash is the one exception, because it is a single row on the now line.

## Typography

**UI font:** `--sans` (Tern's UI stack). The manager block is defined with `font = "sans"` (`blocks/manager.luau`), so its regions draw in the kit's sans region face.
**Numeral font:** `--mono` with tabular figures, for times, durations, costs, counts in the now pill and keycaps.

Sizes are Tern design pixels: every region is zoomed by the user's UI font size over 13, so they scale with Tern's own interface. Emphasis is a weight step, not a colour: `strong` for job names and titles, `muted` for meta.

### Hierarchy
- **Detail title** (650, 17px): the job name atop the details card (`tas.detail-title`). The only size above body that the plugin sets.
- **Body** (400, 13px/18px): rows, kv facts, dialog copy, dock text. Job names in rows are `strong`; separators and meta are `muted`.
- **Button label** (500, 12.5px): kit buttons and menu triggers; keys follow as a quieter suffix.
- **Group heading** (550, 12px/16px, `--t3`): help dialog groups ("The selected job", "Move and open", "When jobs run"). Small and muted so the keys carry the weight.
- **Section rule** (body, `muted`, centred in a kit `rule`): timeline sections "You last looked Tue 29 Dec 18:30", "Running", "Next runs" ("Paused: would run next" under Pause all), "Paused & needs fixing". The Classic layout uses the same sentence-case rule with a fold arrow and a count: "▾ Needs you · 3".
- **Numerals** (mono, tabular, `--t2`): "Wed 02:00", "8m 51s · $0.07", "tomorrow 09:00 · in 9h 20m". Counting values roll with `-stencil-text-effect: numeric` (300ms).
- **Keycap** (mono 500, 11px/18px): help dialog keys and inline `key` spans in hints ("⏎ jumps to the run's tab.").

### Named Rules
**The Two Faces Rule.** Words in sans, numbers that change in mono with tabular figures. A time in sans or a job name in mono is wrong.

## Layout

The manager is a block with three regions: `main` (timeline, details, forms), `dock` (actions and context) and `layer` (dialogs). Tern spaces nodes with `gap` props (`xs` 2px, `sm` 6px, `md` 10px, `lg` 16px); the plugin never sets margins between nodes except the few metrics in `manager.css`.

- **Timeline column** (`tas.timeline`, `lib/mgr_list.luau`): a `col` with `gap = "sm"`. Header line, the Pause all line when it applies, optional quiet line, results, now rule, Needs you, Running, Next runs, Paused & needs fixing. Sections with no rows are not drawn.
- **Split** (`tas.split`): at 150 columns or more (`C.SPLIT_COLS`, `lib/mgr_common.luau`) the details card sits beside the timeline, `gap = "lg"`, each side `flex: 1 1 56ch`; narrower, Enter opens the details full width. The row wraps, so a narrow viewer of a wide pane stacks details under the timeline.
- **Width tiers** (`C.tier`): 100+ columns shows everything, 80–99 drops the folder, 60–79 drops the role chip and cost, under 60 keeps name and value.
- **Container queries** on `.sf-main` (`container-type: inline-size`): under 560px run rows drop model, request count and cost; under 480px settings and form rows stack each control under its label at full width; under 420px a job row is name plus time (the time keeping at least 40%), and a result row becomes two lines, time, glyph, name and outcome word over the summary, with the day and the duration dropped.
- **Dock** (`tas.dock-actions`, its own size container): a context line, then the selected job's group and the manager's group, 6px apart inside a group and 20px between groups, wrapping with a 6px row gap. Under 480px the dock is Open, Run now and one More menu holding everything else (`tas.dock-phone`), plus Undo while it lasts.
- **Forms and Settings**: full-page kit `prefs` nodes that fill `main` and scroll their own document. Settings is one page, so its nav list is hidden. The edit card moves to the page's foot when the edited row is one of the first two.
- **Help dialog**: a grid of `minmax(260px, 1fr)` columns, gap 18px by 32px, dropping to one column when narrow; one 50px key column in every group so descriptions align.

## Elevation & Depth

Flat with tonal layering. The plugin adds no drop shadow anywhere; depth comes from one `--bg-4` card on the pane, a `--fill-2` recess inside it, and hairlines. Floating surfaces (pickers, menus, dialogs, the field edit card, the widget card) are Tern's glass, supplied by the kit.

**Shadow Vocabulary** (all inset rings, used as edges, not lift):
- `inset 0 0 0 1px var(--accent-ring)`: the picked row's ring.
- `inset 0 0 0 1px var(--l2)`: keycap ring in the help dialog.
- Increase Contrast only: `inset 0 0 0 2px var(--accent)` on the picked row (with no wash), `inset 2px 0 0 var(--live)` as the live row's edge, `inset 0 0 0 1px var(--l3)` around the settings block, `--l4` keycap rings.

### Named Rules
**The Washes Become Edges Rule.** Under `prefers-contrast: more`, every tint the manager draws turns into a solid edge: the picked row drops its wash for a 2px ring, fresh-result bars go 4px, a failed latest result gets a full `--bad` border, live rows get an edge, the now line goes 2px, and badge text turns `--t1`. A new tint needs its contrast edge in the same change.

## Shapes

Tern's radius scale, by what the thing is: `--r-ctl` for anything row-like or block-like inside a card (list rows, countdown rows, live row, latest result, settings block), `--r-card` for the details card, `--r-chip` for the now pill, 4px for keycaps, a circle for the live dot. `--r-panel` belongs to the kit's sheets and is never set by the plugin.

Borders are 1px hairlines (`--l2`, `--l3`) or the 2px left-edge status marker that every list row reserves as `border-left: 2px solid transparent`, so marking a row never shifts its text.

## Components

### State vocabulary
*One table for every state's word, glyph and tone.* (`lib/states.luau`, used by the list, the details and the widget)
- ⚠ needs you (warning), ● running (accent), ○ queued (muted), ✓ finished (no tone), ✓ quiet (muted), ✗ failed and ✗ timed out (error), ⚠ blocked (warning), ↷ skipped (muted), ◌ missed (warning), ■ stopped (muted), Ⅱ paused (muted), ⚠ needs fixing (warning), ◇ waiting for event (muted).
- An event job between events is waiting for event: its row in Next runs shows its trigger sentence ("When `npm test` fails in ~/app") where a countdown would go, in sans and `muted`, with the `bolt` icon.
- A run's look comes from `run_kind`: waiting for input is needs you, scheduled or launching is queued, a finished run that reported nothing is quiet.

### Header and Pause all
*One line that says how things stand.* (`header_node`, `paused_all_line`, `lib/mgr_list.luau`)
- "Agent Scheduler   6 active · 1 running · next 35m": the name `strong`, the counts `muted`. Runs waiting for you add a `sm` button "⚠ 1 needs you" in `--warn-ink` that selects the next of them.
- Under Pause all the header reads "All jobs paused" (warning) "· 7 jobs · 1 running", and a pinned line below it says "Ⅱ Nothing starts until you resume. Running jobs keep going." (warning) beside a `sm` "Resume all" button. Next runs becomes "Paused: would run next": the same rows in order, each with the pause icon and "paused", no countdowns.

### Timeline result row
*A log entry: when, what, how it ended, in one line.* (`T.result`, `lib/mgr_timeline.luau`)
- Kit `item`: label "Wed 02:00  ✗ nightly-tests · failed" (the day `muted mono`, the time mono, glyph and name `strong`, the state word in the state's tone or `muted`), detail is the first line of the summary or reason (`error` when failed), value "8m 51s · $0.07" with the duration `muted mono` and the cost mono.
- Failures lead the results; the rest follow in time order toward now.
- **Fresh** (`tas.new`): 2px `--accent` left edge; **fresh failure** (`tas.new-failed`): 2px `--bad` edge. A result stays fresh until the user has selected it and moved on, and the results a visit showed count as seen when the user leaves the manager after a key or a click in it; the edge then fades over 600ms (`var(--out)`). Under Settings › New results "Stay until marked seen", only Mark all seen clears them ("All results marked seen.").
- Backlog over about 8 results folds to one row per job: "84 runs since Mon: 70 finished, 12 skipped, 2 failed, shown above · latest “…”"; failures and needs-you keep their own rows. The folded row's glyph and word are the job's newest result; when that is a pinned failure, the quote reads "latest before the failure “…”" and stays muted, with no red edge.

### Now rule and pill
*The one horizontal accent in the manager.* (`tas.now-rule`, `tas.now-pill`)
- A 1px `--accent` line across the column, 12px margin above and below, at least 24px tall, with a filled pill "now · 22:40" 10px from the left edge.
- Drawn only when results sit above it or runs are in progress at it. When nothing is new, a single `--t3` quiet line takes its place at the same height.

### Job row and countdown row
*The next run, right-aligned and never truncated.* (`item_node`, `lib/mgr_list.luau`; `countdown_row`, `lib/mgr_live.luau`)
- Kit `item`: icon (`clock`, `bolt` for an event job, `x-circle` in `error` tone while the last run failed, `pause`, `check` for a finished one-shot, `shield-alert` for a job that needs fixing), name `strong`, role chip, creator mark ("by Carly", or ✦ and ⚙ when narrow), detail "Weekdays at 09:00 · ✓ 09:00 · ~/Dev/acme/web" in `muted` ("✗ Previous failure" while an earlier failure is unacknowledged), value "tomorrow 09:00 · in 10h 20m" in mono.
- The value column never shrinks (`.sf-item-value { flex: none; max-width: none }`); detail ellipsizes first, then the label.
- Under an hour away the row becomes `tas.soon`, a row drawn with an item's exact metrics whose "in 38m 05s" is a Tern `elapsed` node that ticks itself. Under 5 minutes the countdown switches to `--accent-ink`. Hover: `--fill-2`.
- Paused rows say "paused", "paused after failures" (`error`) or "finished"; manual-only rows say "manual"; rows that need fixing say "needs fixing" in the `warning` tone and keep their reason at every width.

### Live run row
*The only moving thing at rest.* (`tas.live-row`, the kit `agent` node in `lib/mgr_live.luau`)
- Spans the column; `--live-tint` gradient fading to transparent; a 6px `--live` dot pulsing opacity 1 → .4 → 1 over 3s; the agent's latest line, role chip, creator mark, model, tool count, request count, cost and elapsed timer at the right edge, inside the pick ring. A running row on the timeline adds a "next 18:00" badge.
- Queued runs show "Queued" or "Starting…" with the kit's pending status.
- Needs you: the `warning` tone, a ⚠ in `--warn-ink` in place of the kit's hollow ring (which a queued run also draws), a "needs you · 4m" badge, and what omp is waiting for (the approval and its command, or the question) clamped to two lines (`tas.needs-you-question`).

### Picked row
*Selection is an accent wash plus a ring, never colour alone.* (`[data-mark='pick']`)
- `--accent-tint-strong` with a 1px `--accent-ring` inset ring, the same at rest and hovered, with the row's detail text at `--t2`. Under Increase Contrast the wash goes and only a 2px `--accent` ring remains. Selection moves natively with the kit list; rows glide to new positions through `transition = "layout"` and per-row `motionKey`s.

### Job details card
*One flat card that answers "is this job healthy?".* (`D.view`, `lib/mgr_detail.luau`)
- `tas.detail`: `--bg-4`, 1px `--l3` border, `--r-card`, 16px padding. Order: title; status line ("○ Active · next tomorrow 09:00", "Ⅱ Paused" or "✓ Finished", `muted`; under Pause all "Ⅱ Paused (all jobs) · would run tomorrow 09:00", or "Ⅱ Paused (all jobs) · events are skipped" for an event job, in `warning`); a run in flight on its own line ("● Running since 09:19" in the state's tone, with a `sm` "Open run" button, `tas.detail-live`); totals as one `muted` line ("5 runs · 4 finished · 1 failed", zero counts left out); the latest-result block; settings kv in a `--fill-2` recess (When, Folder, Agent, Only when, Missed runs, and Spend cap or Folder settings when set); prompt preview kv with an "Open prompt file" `sm` button; "Recent runs" rule ("· latest 50 of 84" when trimmed); run list.
- An event job's status line is "◇ Waiting for event"; its When is the trigger sentence, followed by "Last event" (phrase, then the time in mono, or "None yet") and "Last skipped" (phrase, time, then the reason in `muted`: cooldown, limit reached, Only when said no, paused, too many jobs in a chain); Only when reads "Always runs on the event" and Missed runs is left out. A run an event started reads "(event)" after its time in the run row; its expanded card leads with "Started by `npm test` failed in pane 3" in `muted` ("and 2 more" when the debounce folded events in), with no time, since the row has it.
- **Latest result** (`tas.latest`): the newest run that ended. 1px `--l2` outline, "✓ Latest result · finished · 09:00" `strong` over the summary `muted`. Failed (`tas.latest-failed`): `--bad-tint` ground, `--bad-border` edge, both lines in `error`.
- **Run row** (`tas.run-row`): "✓ yesterday 09:00 (manual)" in mono, then the state word and detail `muted`, the summary before the model so a narrow row cuts the model first ("finished · “3 open PRs…” · claude-sonnet-5-6"); the row takes the state's tone; the value is the duration (and cost at wider tiers), or the time so far for a run still going. Empty list: "Never run. Press R to run it now."

### Buttons, menus and dock
*One button look everywhere; scope comes from grouping, not styling.*
- Kit `button` (`C.action_button`, `lib/mgr_common.luau`) with keycaps from the user's key bindings. `primary` for the action the view exists for (Open, Save, Use example, Run now in a dialog, Done in a field card); `default` for most actions; `danger` for Stop run, Start fresh and Delete in the details; `quiet` for Cancel, Close, Keep, Back and Revert. Less frequent actions live in kit `menu`s whose entries show the same labels and keycaps, Delete last after a separator and marked danger.
- **List dock** (`row_badges`, `lib/mgr_list.luau`): the job group is Open (`primary`), Run now, Edit, Pause or Resume, and More ▾ (Duplicate, Check conditions when the job has any, Open prompt file, Delete). The manager group is New job, Undo while it lasts, and the kit's square quiet … menu trigger (Mark all seen when something is unseen, Settings, Help, then Pause all or Resume all).
- **Delete** arms on the first press: the dock line says "Press D again to delete nightly-tests, or esc to keep it." (or "…the whole job nightly-tests, not just this run…" from a result) in `warning`, and a filled "Delete nightly-tests?" button (`tas.delete-armed`, `#fff` on `--bad-fill`, label from `C.delete_label`) appears so the second press is one click. The details dock arms Delete the same way.
- **Context line** above the buttons: "<job> · selected job" (or "· runs selected · esc returns to jobs"), "Next: deps-audit in 35m (Wed 30 Dec 08:00)", a notice for 6 seconds in its own tone, a data or setup problem in `warning` with its fix, or, in the details, what Enter will do for the picked run ("⏎ jumps to the run's tab."). The list has no separate hint row: the buttons show their keys.
- **Details dock** (full width): Open run or Resume run (`primary`) when a run is picked, Run now, Check conditions, Edit, Pause, Delete (`danger`; armed, the same filled "Delete nightly-tests?" as the list dock), then Back (`quiet`, esc).

### Form rows (job form and Settings)
*Tern's settings page, unchanged in look.* (`F.view`, `lib/mgr_form.luau`; `settings_page`, `lib/mgr_sheets.luau`; row model in `lib/mgr_prefs.luau`)
- Kit `prefs` node: pages with icons (Job `timer`, Only when `funnel`), a lead sentence ("Run an agent on a schedule.", "Change this job. Saved changes apply from its next run."), sections (Job, Safety, an untitled Active row, Results; Settings: Status, Display, Where runs start, Limits, Setup), rows of label, hint and control. Controls are the kit's `text`, `choice`, `switch`, `number`, `multi`, `action` and `keys`.
- **When** is a segmented Schedule / On event row. On event's hint is the live trigger sentence, the lead reads "Run an agent when something happens.", and the Schedule text row is replaced by Event (menu), then Job (menu) or Command (mono text), Match (menu), Took at least (number stepper, "Any time"), and Where (segmented This folder / Anywhere, not for After a job). Missed runs is hidden.
- A row's `warning` shows in the `warning` tone (the Approval row: "Hands-off runs commands and edits files as you, with your credentials, while you're away."). Focus is the kit's accent ring; changed rows use the kit's `changed` mark.
- Text rows edit in a glass **field card** (`C.field_card`): title (with the row's hint or problem), a field in the row's face (mono only for mono rows), then Done or Save (`primary sm`) and Revert or Cancel (`quiet sm`, esc), then the field's other keys ("⇥ next"). Labels for commands that open more end in "…" ("Change…").
- **Form dock** (`tas.form-dock`): a status line only when there is something to say (a notice, "Discard changes? esc again", or "Fix: " plus the failing rows, in `warning`); Save (`primary`, `default` while invalid), Save & run now (its caveat is the tooltip), Cancel (`quiet`); then a hint row only for keys nothing else shows ("↑↓ move · ←→ change · ⏎ edit"; on narrow panes, where buttons drop their keycaps, "^⏎ save · esc cancel").

### Sheets and dialogs
*Modal glass from the kit, small and plainly worded.* (`lib/mgr_sheets.luau`)
- **Pickers** (roles, schedule presets, times, branches): the kit `picker` with search, rows and a Cancel (esc) action.
- **Dialogs** (`dialog()` over the kit `overlay`): head phrased as a question with an icon ("Stop nightly-tests?" `stop`, "Run it now and watch?" `play`, "Run anyway?" `warn`), one muted body sentence, a right-aligned foot with the quiet way out first and the decisive action second.
- **Help** (`help_node`): key groups as `dl` grids with keycaps, a hairline, then "When jobs run" in two `--t2` paragraphs; foot note "Change the keys in Settings › Keyboard."
- **Error card** (`cards.error`, `lib/cards.luau`): kit card in `error` tone with a `warn` icon, the message, an optional mono detail, and copyable fix commands as `code` lines.

### Status line and widget card
*The manager's summary when the manager isn't open.* (`lib/status.luau`, `lib/host_widget.luau`)
- Status segment: icon plus short text plus tone: `warn` error "scheduler stalled · last tick 4m ago", `warn` warning "setup needed", `bell` warning for needs you, `x-circle` error for unseen failures, `activity` pending "docs-link-check · 23s" for one run or `activity` accent "2 running", `timer` "next: deps-audit in 35m" (accent under 5 minutes, else muted). Under Pause all there is no next run.
- Hover card, narrow, rows without labels: alert rows first (stalled `error`, setup `warn`, "All jobs paused" `warn` with Resume all), then groups under headings with counts, the heading led by its state glyph where it has one: "⚠ Needs you" (`warn` rows "<job> · needs you · 4m", Open), "● Running" (accent rows "<job> · 23s of 30m" with a meter of the time limit that turns `warn` at 80%; Open, Stop), "Next up" (`muted` rows "<job> · 23:15", Run now; timed runs only, never event jobs), "Recent" (unseen failures from the last 7 days "✗ <job> · failed" in `error` with Open and Seen, then one row per recently run job, "✓ <job> · finished 13h ago" in the state's tone).
- **Two-step Run now**: the first click turns the row's button into a selected "Run now?" for 8 seconds; the second starts the run.
- **Spark strips** appear on a Recent job row once it has 5 runs (up to 12 runs, 3 jobs). Bar height says the outcome without colour: failed, timed out and blocked full height; finished and quiet half; skipped, missed and stopped a quarter. Bar tone is the state's, except that finished bars are `ok`, the one place success is coloured; skipped, quiet and stopped bars are muted, missed and blocked `warn`, failures `error`.
- Row text links to its run or job; job names clip first, never the state or the time.

### Motion
- Row edge fade 600ms and background 180ms on `var(--out)`; live dot pulse 3s on `var(--ease)`; numeric text roll 300ms; layout glide on the timeline (kit default duration).
- `prefers-reduced-motion: reduce` and Tern's `.sf-still` stop every animation, transition, text effect and follow in the manager; `.sf-paused` and `.sf-covered` pause animations.

## Do's and Don'ts

### Do:
- **Do** paint with Tern role variables and kit `tone`s only (`var(--accent)`, `var(--bad-tint)`, `tone = "warning"`), scoped under `.sf-main[data-surface='plugin.tern-agent-scheduler.manager']`.
- **Do** take every state's glyph, word and tone from `lib/states.luau` and show the glyph and the word together: ⚠ needs you, ● running, ○ queued, ✓ finished, ✓ quiet, ✗ failed, ✗ timed out, ⚠ blocked, ↷ skipped, ◌ missed, ■ stopped, Ⅱ paused, ⚠ needs fixing, ◇ waiting for event.
- **Do** set times, durations and costs in mono with tabular figures in `--t2`, and write them concretely: "09:00", "tomorrow 09:00", "Mon 09:00", "12 Oct 09:00", "in 3h 20m", "8m 51s · $0.07", following the user's Time format setting.
- **Do** separate facts with " · " and keep copy in sentence case with no exclamation marks or emoji; say what happened, then what to do ("Saved data is damaged, so jobs are paused. Start fresh moves it to the backups folder, or open the data folder to repair it by hand.").
- **Do** show every action as a kit button or menu entry with its keycaps, give every key one of those, and show a hint row only for keys nothing else shows.
- **Do** make a destructive or costly action take two steps that name their target ("Delete nightly-tests?", "Run now?").
- **Do** reserve the 2px transparent left edge on any new row kind so a status marker never shifts its text, and add its Increase Contrast edge in the same change.
- **Do** use kit components first and touch a kit-internal class only with a comment in `manager.css` saying why no prop does the job.

### Don't:
- **Don't** write a hex colour, a `light-dark()` pair or a `color-mix()` of a base hue in `manager.css`; the only literal is `#fff` on `--accent-fill` or `--bad-fill`.
- **Don't** tint whole rows by status, add charts, stat tiles or count badges to the manager, or make rows expand inline.
- **Don't** add drop shadows or glows; the now line is a plain 1px rule (the old 8px glow was invisible).
- **Don't** let the value column (next run, countdown, duration and cost) shrink or truncate; the detail goes first.
- **Don't** use `--accent` for text; coloured text is `--accent-ink`, and it marks only a run under 5 minutes away.
- **Don't** start runs in front or move focus to them; the manager points to a run and the user goes there.
