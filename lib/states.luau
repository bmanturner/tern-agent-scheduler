--!strict
-- Every state's word, glyph and tone: PRODUCT.md's vocabulary and DESIGN.md's glyph set, the one source for the
-- manager's list rows and details and the window's widget. No requires, so the window half can load it without the
-- job store. `tone` is a kit tone ("warning", "error", "accent", "muted"); "neutral" means no status colour (success
-- is a ✓ and neutral text). A state always shows its glyph and word, never its colour alone.

export type Look = { word: string, glyph: string, tone: string }

local LOOKS: { [string]: Look } = {
	needs_you = { word = "needs you", glyph = "⚠", tone = "warning" },
	running = { word = "running", glyph = "●", tone = "accent" },
	queued = { word = "queued", glyph = "○", tone = "muted" },
	finished = { word = "finished", glyph = "✓", tone = "neutral" },
	quiet = { word = "quiet", glyph = "✓", tone = "muted" },
	failed = { word = "failed", glyph = "✗", tone = "error" },
	timed_out = { word = "timed out", glyph = "✗", tone = "error" },
	blocked = { word = "blocked", glyph = "⚠", tone = "warning" },
	skipped = { word = "skipped", glyph = "↷", tone = "muted" },
	missed = { word = "missed", glyph = "◌", tone = "warning" },
	cancelled = { word = "stopped", glyph = "■", tone = "muted" },
	paused = { word = "paused", glyph = "Ⅱ", tone = "muted" },
	needs_fixing = { word = "needs fixing", glyph = "⚠", tone = "warning" },
	-- a job with an event trigger, between events (the list's Next runs and the details' status line)
	waiting_event = { word = "waiting for event", glyph = "◇", tone = "muted" },
}

local M = {}

function M.look(kind: string): Look
	return LOOKS[kind] or { word = (string.gsub(kind, "_", " ")), glyph = "·", tone = "muted" }
end

-- The look kind of a ledger run: needs_input is "needs_you", a run not started yet ("scheduled", "launching") is
-- "queued", a finished run that said it had nothing to report is "quiet".
function M.run_kind(run: any): string
	local s: string = run.state
	if s == "needs_input" then
		return "needs_you"
	elseif s == "scheduled" or s == "launching" then
		return "queued"
	elseif s == "finished" and (run.outcome_flag == "quiet" or run.quiet == true) then
		return "quiet"
	end
	return s
end

-- True for a run that has not ended yet (queued, running or waiting for the user).
function M.in_flight(run: any): boolean
	local k = M.run_kind(run)
	return k == "queued" or k == "running" or k == "needs_you"
end

return M
