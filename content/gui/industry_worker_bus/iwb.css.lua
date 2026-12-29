-- Industry Worker Bus: the styles of the dialog and the stop tab's
-- section. Selectors as base's stylesheets write them (Widget!class); no
-- "_" in a selector or a recipe name: TF3's CSS reads names as
-- [%a%d%-]+ and a rule with "_" silently matches nothing (tf3_kb gui.md,
-- tf3-kb 5f3beb24; spec 14 note). Colours by name from base's
-- default_colors.gres; the vanilla UI kit's values (tokens.css) when that
-- cannot be read (the unit tests).
local ssu = require "::/gui/main/stylesheetutil.lua"

function data()
	local result = {}
	local add = ssu.makeAdder(result)
	local C = { NeutralLight = { 0.702, 0.702, 0.702, 1 }, AccentDark = { 0.204, 0.325, 0.451, 1 } }
	pcall(function()
		local d = api.gui.genericRep.get(api.gui.genericRep.find("::/gui/main/default_colors.gres")).data
		for k in pairs(C) do
			if d[k] ~= nil then C[k] = d[k] end
		end
	end)
	-- Warning #daa520 (the guideline's yellow: a warning the player can act
	-- on); not in default_colors under that name in the kit's list
	local WARNING = { 0.855, 0.647, 0.125, 1 }

	-- the dialog: base's dialog width 440 at least, wider with its content up
	-- to 600 (the bus names: a long one ran the ComboBox past a dialog held
	-- at 440, the user's test play 2026-12-09). Base has windows that size
	-- between a min and a max the same way (debug.css.lua Window!debug-view
	-- 460..1260, internal.css.lua Window!camera-manager 700.., entity_window
	-- .css.lua the height up to 900 [ソース]); a MOD window that grew with
	-- its content's least width is on record (tf3_kb gui.md, BHP's, measured
	-- resizable) [計測], this one's is read by the e2e (layout).
	-- Not at the screen's middle: the camera puts the home stop and its mark
	-- there, and a dialog there hid them (E-20261208-iwb-second). Right of
	-- the middle, just left of the industry window: dialog.lua opens it at
	-- 1 / 0.5 with the anchor at its right middle, and the right margin keeps
	-- it off base's entity window (anchor top right, width 450, right margin
	-- 30: entity_window_sizes.lua WindowFullWidth, WindowMargins;
	-- entity_window.css.lua) with 15 between. So it grows to the left only.
	-- On a screen under about 1900 UI px wide it reaches the middle again.
	-- The numbers are sizes.lua's (layout.lua reads the drawn dialog with
	-- the same ones), required from the stylesheet as BHP's bhp.css.lua
	-- requires its geometry.lua (pcall there too). That such a require works
	-- in the stylesheet's state is not on record [推測: BHP's resize
	-- classes, made only when it works, are drawn]; the e2e reads it (the
	-- dialog 440..600 wide). Should it fail, the sizes' rules are left out
	-- (no second copy of the numbers here) and the rest still applies.
	local okZ, Z = pcall(require, "hummer_industry_worker_bus::/gui/industry_worker_bus/sizes.lua")
	if not okZ or type(Z) ~= "table" then
		print("[IWB] iwb.css.lua: sizes.lua not read, the dialog's sizes left out: " .. tostring(Z))
		Z = nil
	end
	if Z then add("Window!iwb-window", { minSize = { Z.WIN_MIN, -1 }, maxSize = { Z.WIN_MAX, -1 }, anchorPoint = { 1, 0.5 },
		margin = { Z.MARGIN[1], Z.MARGIN[2], Z.MARGIN[3], Z.MARGIN[4] } })
	add("Window!iwb-window Window::Content", { padding = { Z.PAD, Z.PAD, Z.PAD, Z.PAD } }) end
	add("TextView!iwb-text", { textAutoWrap = true })
	add("R::Component!iwb-row", { margin = { 4, 0, 4, 0 } })
	add("R::Component!iwb-row Button", { margin = { 0, 4, 0, 0 } })
	if Z then
		add("TextView!iwb-label", { minSize = { Z.LABEL, -1 } })
		add("ComboBox!iwb-bus", { minSize = { Z.BUS_MIN, -1 }, maxSize = { Z.BUS_MAX, -1 } })
		-- a line of its own, beside its colour's class: textAutoWrap alone
		-- did not wrap it, a long result ran on in one line and was cut at
		-- the right edge of the widest dialog. Base's and BHP's wrapping
		-- texts have a width too. A maxSize, so that a short line does not
		-- widen the dialog; a class apart, as the texts beside a label and
		-- in the buttons share the colours' classes
		add("TextView!iwb-wrap", { maxSize = { Z.TEXT_MAX, -1 } })
	end
	-- the notes and results (text.lua CLASS)
	add("TextView!iwb-warn", { color = WARNING, textAutoWrap = true })
	add("TextView!iwb-grey", { color = C.NeutralLight, textAutoWrap = true })
	add("TextView!iwb-plain", { textAutoWrap = true })
	-- the Segmented Control (guideline §15.1, the kit's tf3-segment): one
	-- group, no space between the buttons, every border AccentDark (the
	-- chosen one's too, so the outer line stays whole), as BHP's bhp-seg
	add("ToggleButtonGroup!iwb-seg > BoxLayout", { innerSpacing = { 0, 0 } })
	add("ToggleButtonGroup!iwb-seg ToggleButton", { padding = { 3, 4, 3, 4 }, minSize = { 32, -1 }, borderColor = C.AccentDark })
	add("ToggleButtonGroup!iwb-seg ToggleButton!checked", { borderColor = C.AccentDark })
	return result
end
