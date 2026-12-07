-- Industry Worker Bus: the styles of the dialog and the industry window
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

	-- the dialog: base's dialog width 440, its middle at the screen's middle
	-- (dialog.lua places it at 0.5 / 0.5; guideline §12.2)
	add("Window!iwb-window", { minSize = { 440, -1 }, maxSize = { 440, -1 }, anchorPoint = { 0.5, 0.5 } })
	add("Window!iwb-window Window::Content", { padding = { 8, 8, 8, 8 } })
	add("TextView!iwb-text", { textAutoWrap = true })
	add("R::Component!iwb-row", { margin = { 4, 0, 4, 0 } })
	add("R::Component!iwb-row Button", { margin = { 0, 4, 0, 0 } })
	add("TextView!iwb-label", { minSize = { 90, -1 } })
	add("ComboBox!iwb-bus", { minSize = { 300, -1 } })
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
