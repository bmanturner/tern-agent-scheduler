--!strict
-- Manager form mode (UX §4.11): the 9-row New job / Edit form as a `prefs` page in `main`, with a multi-line
-- Prompt editor card, a live schedule preview, a role picker (sheets) and Save / Save & run now.
-- This is the form's one entry point for the manager, sheets and tests; the work lives in the mgr_form_* modules:
-- rows (catalog), model (state, seed, snapshot), when (schedule and On event), only (Only when page), folder (folder
-- checks), valid (errors), sections (Job page rows), text (text editing), choice (other row changes), checks (Check
-- now), save, open, snapshot (reload), view, keys and mouse.

local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local When = require("./mgr_form_when")
local Only = require("./mgr_form_only")
local Folder = require("./mgr_form_folder")
local Valid = require("./mgr_form_valid")
local Sections = require("./mgr_form_sections")
local Text = require("./mgr_form_text")
local Choice = require("./mgr_form_choice")
local Save = require("./mgr_form_save")
local Open = require("./mgr_form_open")
local Snap = require("./mgr_form_snapshot")
local View = require("./mgr_form_view")
local Keys = require("./mgr_form_keys")
local Mouse = require("./mgr_form_mouse")

export type Seed = Model.Seed

local F = {}

F.CURRENT_BRANCH = Rows.CURRENT_BRANCH

F.dirty = Model.dirty
F.new = Model.new

F.on_input = When.on_input
F.sentence = When.sentence
F.preview = When.preview

F.only_when_input = Only.only_when_input
F.only_when_summary = Only.only_when_summary
F.time_label = Only.time_label
F.time_entries = Only.time_entries

F.refresh_roles = Folder.refresh_roles
F.refresh_branches = Folder.refresh_branches

F.input = Valid.input
F.errors = Valid.errors

F.sections = Sections.sections

F.edit_event = Text.edit_event

F.set_role = Choice.set_role
F.set_ask_role = Choice.set_ask_role
F.set_when = Choice.set_when
F.set_branch = Choice.set_branch
F.set_time = Choice.set_time

F.cancel = Save.cancel
F.request_cancel = Save.request_cancel
F.save = Save.save

F.open_new = Open.open_new
F.open_draft = Open.open_draft
F.open_edit = Open.open_edit

F.snapshot = Snap.snapshot
F.restore = Snap.restore

F.hints = View.hints
F.view = View.view

F.key = Keys.key

F.event = Mouse.event

-- Internal callers reach refresh_roles through F, so stubbing F.refresh_roles stubs it everywhere.
Folder.api = F

return F
