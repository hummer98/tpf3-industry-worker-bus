-- Industry Worker Bus: the dialog (spec 4) and the camera and the mark
-- (spec 9), in react's Lua state. What it shows and what its buttons do
-- are session.lua's; this file draws them and talks to the game where
-- only the window can (the window container, the camera, the mark).
--
-- A MOD window (builtin.Window, closed by its title's × only), not base's
-- DialogWindow: that one's text is one TextView, with no place for the
-- ComboBox and the Segmented Control (spec 4.1, 15.1 the filled point 3).
-- One at a time (addSingletonWindow; a new open replaces it).
--
-- Threads: recipe bodies may run on worker threads, where a game call
-- crashed TF3 (remote probe KNOWN_BEHAVIOR.md), so the bodies only read
-- session's tables. The game is read and changed in clicks, in value
-- changes and in joins (the main thread): open() decides there.
local P = "hummer_industry_worker_bus::/gui/industry_worker_bus/"

local function build()
	local builtin = ug_require "::/gui/main/builtin.lua"
	local react = ug_require "::/gui/main/react.lua"
	local session = require(P .. "session.lua")
	local text = require(P .. "text.lua")
	local read = require(P .. "game_read.lua")
	local buildMod = require(P .. "game_build.lua")
	local store = require(P .. "store.lua")
	local guard = require(P .. "guard.lua")
	local bridge = require(P .. "bridge.lua")
	local replaceDialog = require(P .. "replace_dialog.lua")
	local markMod = require(P .. "mark.lua")
	local layoutMod = require(P .. "layout.lua")
	local T = text.T
	local V, H = builtin.type.Orientation.Vertical, builtin.type.Orientation.Horizontal

	local WINDOW_ID = "iwb-dialog"
	-- the mark, drawn one of two ways (MARK.how):
	-- "zone": one zone circle on the ground at the stop, as BHP's hover
	--   circle (bus_hub_planner/ui.lua hoverZone). Not yet seen in the game:
	--   BHP calls it, but no record shows the circle on the map.
	-- "points": api.util.debug.draw's points, a dot and a ring (mark.lua).
	--   Seen in the game (E-20261208-iwb-first), one point being too small at
	--   the camera distance the dialog keeps (E-20261208-iwb-second).
	-- "points" stays so that one constant takes the mark back if the e2e
	-- finds no circle.
	-- (a table, so the unit tests can draw both ways)
	local MARK = { how = "zone" }
	-- the zone's own key: BHP's is "hummer_bhp_hover"
	local MARK_KEY = "hummer_iwb_mark"
	-- the points' layer mask (1, 2 and 4 looked the same, tf3_kb gui.md)
	local MARK_LAYER = 1
	-- base's Info #2d68c4, near (spec 9); the zone see-through as BHP's
	local MARK_COLOR = { 0.18, 0.41, 0.77, 0.4 }
	-- the zone's radius: this share of the camera's distance, clamped (m), so
	-- the circle has about the same size on the screen at any zoom (1800 ->
	-- 72 m)
	local MARK_SHARE, MARK_MIN, MARK_MAX = 0.04, 25, 200
	local function zoneRadius(distance)
		local d = (type(distance) == "number" and distance == distance) and distance or 0
		return math.max(MARK_MIN, math.min(MARK_MAX, d * MARK_SHARE))
	end

	-- the camera and the mark (spec 9). Main thread (open and close run in
	-- a click or a join), as the camera's calls, so not queued again.
	local view = {}
	-- the camera to x, y: { sent, read, error }, and its distance
	local function moveCamera(x, y)
		local out, distance = {}, nil
		local okC, err = pcall(function()
			local cam = api.gui.camera
			local cd = cam.getCameraData()
			distance = cd.z
			-- x and y only: the distance, the angle and the pitch as they are
			-- (spec 15.1 the filled point 24)
			cam.setCameraData(api.type.Vec5f.new(x, y, cd.z, cd.w, cd.q))
			out.sent = { x = x, y = y }
			local back = cam.getCameraData()
			out.read = { x = back.x, y = back.y }
		end)
		if not okC then out.error = tostring(err) end
		return out, distance
	end
	-- the camera alone, the mark left where it is ("車庫を見る")
	function view.look(x, y)
		local out = moveCamera(x, y)
		return out
	end
	function view.show(x, y, z)
		local camera, distance = moveCamera(x, y)
		local out = { camera = camera, mark = {} }
		if MARK.how == "points" then
			local pts, radius = markMod.points(x, y, z, distance)
			local okM, errM = pcall(function()
				local color = api.type.Vec3f.new(MARK_COLOR[1], MARK_COLOR[2], MARK_COLOR[3])
				for _, q in ipairs(pts) do
					api.util.debug.draw.point(api.type.Vec3f.new(q.x, q.y, q.z), color, MARK_LAYER)
				end
			end)
			out.mark = { how = "points", drawn = okM, center = { x = x, y = y }, radius = radius, layer = MARK_LAYER,
				points = #pts, why = not okM and tostring(errM) or nil }
			return out
		end
		local r = zoneRadius(distance)
		local okM, errM = pcall(function()
			api.gui.mission.setZoneCircle(MARK_KEY, api.type.Vec2f.new(x, y), r, true,
				api.type.Vec4f.new(MARK_COLOR[1], MARK_COLOR[2], MARK_COLOR[3], MARK_COLOR[4]), false, false)
		end)
		out.mark = { how = "zone", drawn = okM, key = MARK_KEY, center = { x = x, y = y }, radius = r,
			why = not okM and tostring(errM) or nil }
		return out
	end
	function view.clear()
		if MARK.how == "points" then
			pcall(function() api.util.debug.draw.clear(MARK_LAYER) end)
		else
			pcall(function() api.gui.mission.removeZone(MARK_KEY) end)
		end
	end

	-- the builder as session.lua calls it
	local deps = { R = read, B = buildMod, store = store, T = T, view = view, log = read.log }
	-- the map editor, asked on the main thread (open runs in a click or a join)
	local function editor() return read.isMapEditor() end

	-- the open dialog's game context and the window api it is on
	local opened = nil
	-- the body's redraw (set by the body on each draw)
	local redraw = function() end

	local function changed()
		pcall(redraw)
		pcall(bridge.write)
	end

	local function windowsOf(gameCtx)
		local w = nil
		pcall(function() w = gameCtx.windowContainer:get():getApi() end)
		return w
	end

	local function txt(s, class)
		return builtin.TextView{ meta = { class = class or "iwb-text, font-scale-body" }, text = tostring(s or "") }
	end
	local function row(children, class)
		return builtin.Component{ meta = { class = class or "iwb-row" },
			layout = builtin.BoxLayout{ orientation = H, children = children } }
	end
	-- a text on a row of its own: any may be long (a name, a sentence), so
	-- it wraps at the widest dialog (iwb-wrap)
	local function textLine(s, class)
		return row({ txt(s, (class or "iwb-text") .. ", iwb-wrap, font-scale-body") })
	end
	local function round10(d)
		if type(d) ~= "number" or d ~= d then return "?" end
		return string.format("%d", math.floor(d / 10 + 0.5) * 10)
	end

	-- the dialog's close (below)
	local close

	-- The line's window, as base's line manager opens it ("open the line
	-- window": react.fireEvent(nil, "selectEntity", { entity, stack = true }),
	-- line_vehicle_mgmt/manager_window.tl 2270-2281 [ソース]). stack: the
	-- other windows (the industry window) stay. Whether the event works when
	-- sent from a command's answer (finish runs in the callback) is not on
	-- record [推測]: the e2e looks (spec 7.1 5). { sent, why }.
	local function openLineWindow(line)
		local ok, err = pcall(react.fireEvent, nil, "selectEntity", { entity = line, stack = true })
		return { sent = ok, line = line, why = not ok and tostring(err) or nil }
	end

	-- The end of a press (session's onDone): a "路線を作る" that went well
	-- (session.closesAfter, s.openLine) closes the dialog and then opens the
	-- new line's window (spec 7.1 5, the user's 「1. A」 2026-12-08); else the
	-- dialog is drawn again with its result.
	local function afterPress(s)
		if s and s.openLine and s == session.current() then
			local line = s.openLine
			s.openLine = nil
			close()
			local w = openLineWindow(line)
			local r = session.lastResult()
			if r then
				r.closed = true
				r.lineWindow = w
			end
			if not w.sent then read.log("linewindow", "the line window did not open: " .. tostring(w.why)) end
			changed()
			return
		end
		changed()
	end

	-- "置き換える": base's confirmation dialog first (spec 7.3). After
	-- (when called by the remote probe's press): "置き換える" pressed too.
	local function askReplace(s, alsoConfirm)
		local r = session.press(s, "replace", deps, afterPress)
		if not r.asked then return r end
		local windows = opened and windowsOf(opened.gameCtx)
		local d = { title = T("IWB_TITLE"), text = s.confirm.text,
			ok = T("IWB_REPLACE_OK"), cancel = T("IWB_REPLACE_CANCEL") }
		local asked = s.confirm
		local shown = replaceDialog.open(windows, d, function()
			session.confirmReplace(s, deps, afterPress, asked)
			changed()
		end, function()
			session.cancelReplace(s)
			changed()
		end)
		changed()
		if not shown then
			session.cancelReplace(s)
			changed()
			return { sent = false, why = "noconfirm" }
		end
		local confirm = { text = r.confirm.text, n = r.confirm.n, model = r.confirm.model }
		if alsoConfirm then
			replaceDialog.confirm()
			return { sent = true, confirm = confirm }
		end
		return { asked = true, confirm = confirm }
	end

	local function press(which, alsoConfirm)
		local s = session.current()
		if not s then return { sent = false, why = "closed" } end
		if which == "replace" then return askReplace(s, alsoConfirm) end
		if which == "showdepot" then
			local r = session.showDepot(s, deps)
			changed()
			return r
		end
		local r = session.press(s, which, deps, afterPress)
		changed()
		return r
	end

	-- The read port's layout (spec 11, docs/e2e.md): the window's, the
	-- content's and the ComboBox's node refs, set as they are drawn, and
	-- what was last measured (written to the report only when it changes).
	local nodes = {}
	local measured = nil
	local WINDOW_SIZE_ID = WINDOW_ID

	-- a node ref's rectangle as the game gives it (getPosition(0, 0) and
	-- (1, 1)), nil when it cannot be read. An expired ref is not read (as
	-- BHP's nodeRect; an expired state's old() logged a traceback even in
	-- pcall, IWB-D)
	local function rectOf(refWrap)
		if not refWrap then return nil end
		local expired = false
		pcall(function() expired = refWrap.hasExpired ~= nil and refWrap:hasExpired() == true end)
		if expired then return nil end
		local ok, r = pcall(function()
			local n = refWrap:get()
			if n == nil then return nil end
			local a, b = n:getPosition(0, 0), n:getPosition(1, 1)
			return { x0 = a.x, y0 = a.y, x1 = b.x, y1 = b.y }
		end)
		return ok and r or nil
	end

	-- Reads the open dialog's sizes (main thread: the bridge's poll).
	-- Returns true when they differ from the last read (to be written).
	local function measure()
		if not opened then
			local had = measured ~= nil
			measured = nil
			return had
		end
		local raw = { window = rectOf(nodes.window), content = rectOf(nodes.content), bus = rectOf(nodes.bus),
			title = nodes.title, industryLine = nodes.industryLine }
		pcall(function()
			local v = api.gui.camera.getSize()
			raw.viewport = { w = v.x, h = v.y }
		end)
		-- as the game gives it, for the kb only (its unit on this window is
		-- not known, IWB-2; layout.lua judges nothing on it)
		pcall(function()
			local v = api.gui.byId.getSize(WINDOW_SIZE_ID)
			raw.windowSizeRaw = { x = v.x, y = v.y }
		end)
		local r = layoutMod.report(raw)
		if layoutMod.same(r, measured) then return false end
		measured = r
		return true
	end

	local Body = react.RegisterRecipe("IwbDialogBody", function(p)
		local rev = react.useState(0)
		-- the ComboBox's node ref for the read port's layout: a hook, so made
		-- on every draw in the same place; put on the one ComboBox only (one
		-- ref on two widgets reloaded the UI, tf3_kb gui.md)
		local busRef = nil
		if react.useRef and react.ref then
			local okR, r = pcall(react.useRef, nil)
			if okR then busRef = r end
		end
		nodes.bus = busRef
		-- the body's own node (its BoxLayout, the window's content) for the
		-- read port's layout: base reads a content recipe's useSelfRef the
		-- same way (entity windows' content_card.useShowCalloutOnRight,
		-- construction.tl 3976). In a plain recipe, not the wrapper: there
		-- useSelfRef gave 0 (IWB-2)
		if react.useSelfRef then
			local okS, r = pcall(react.useSelfRef)
			nodes.content = okS and r or nil
		end
		-- a closed body's state is expired, and its old() then writes a stack
		-- traceback to the log even inside pcall (IWB-D, E-20261208-iwb-second):
		-- close() and open() drop this redraw, and an expired one does nothing
		-- (base checks hasExpired before old() the same way, construction.tl 4623)
		redraw = function()
			if rev:hasExpired() then return end
			rev:set(rev:old() + 1)
		end
		-- the probe's commands are taken while the dialog is open too
		bridge.host(react, function() return opened and opened.gameCtx or nil end)
		local ok, out = guard.call("render IwbDialogBody", function()
			local s = session.current()
			if not s then return builtin.BoxLayout{ orientation = V, children = {} } end
			local ev = s.ev or {}
			local children = {}
			local function add(x) children[#children + 1] = x end
			local notes = s.notes or {}
			-- 0. the industry: its name is not in the title (a long one was
			-- cut there, the user's test play 2026-12-09), so on the first line
			local industryLine = s.industryName and s.industryName ~= "" and T("IWB_INDUSTRY", { industry = s.industryName })
				or nil
			nodes.industryLine = industryLine
			if industryLine then add(textLine(industryLine)) end
			if ev.mode == "new" or ev.mode == "existing" then
				local h = ev.homeStop
				-- 1. the stop
				if h then
					add(textLine(T("IWB_STOP", { stop = h.name, n = h.residents or 0, d = round10(h.dist) })))
				end
				-- 2. the bus
				local list = ev.busChoice and ev.busChoice.list or {}
				if #list > 0 then
					local items, value = {}, 1
					for i, b in ipairs(list) do
						items[#items + 1] = builtin.ComboBoxItem{ value = i,
							content = txt(T("IWB_BUS_ITEM", { name = b.name, cap = b.capacity })) }
						if b.model == s.model then value = i end
					end
					local params = { meta = { class = "iwb-bus" }, items = items, value = value,
						onValueChange = guard.wrap("bus IwbDialog", function(i)
							local b = list[i]
							if b and session.choose(s, b.model, nil) then changed() end
						end) }
					local combo = busRef and builtin.ComboBox(react.ref(busRef), params) or builtin.ComboBox(params)
					add(row({ txt(T("IWB_BUS"), "iwb-label, font-scale-body"), combo }))
				else
					add(row({ txt(T("IWB_BUS"), "iwb-label, font-scale-body"), txt(T("IWB_NO_BUS_MODEL"), text.classOf("IWB_NO_BUS_MODEL") .. ", font-scale-body") }))
				end
				-- 3. the count (1-4, 1 at each open)
				local buttons = {}
				for _, c in ipairs(session.COUNTS) do buttons[#buttons + 1] = { meta = {}, content = txt(tostring(c)) } end
				add(row({ txt(T(ev.mode == "existing" and "IWB_COUNT_ADD" or "IWB_COUNT"), "iwb-label, font-scale-body"),
					builtin.ToggleButtonGroup{ meta = { class = "iwb-seg" }, buttons = buttons, selected = s.count,
						onValueChange = guard.wrap("count IwbDialog", function(i)
							if session.choose(s, nil, i) then changed() end
						end) } }))
				-- 4. the line
				local ex = ev.existingLine
				if ex then
					add(textLine(T("IWB_LINE", { line = ex.name or "?" })))
					for _, m in ipairs(ex.models or {}) do add(textLine(T("IWB_LINE_MODEL", { model = m.name, n = m.n }))) end
					if ex.oldest then add(textLine(T("IWB_LINE_OLDEST", { age = ex.oldest.age }))) end
				end
			end
			-- 5. the notes (the grey "no bus on sale" stands on the bus row)
			for _, n in ipairs(notes) do
				if n.key ~= "IWB_NO_BUS_MODEL" or not (ev.mode == "new" or ev.mode == "existing") then
					add(textLine(T(n.key, n.values), text.classOf(n.key)))
					-- (never disabled: looking is harmless while an answer is awaited)
					if n.show == "depot" then
						add(row({ builtin.Button{ meta = { class = "secondary" }, content = txt(T("IWB_FARDEPOT_SHOW")),
							onClick = guard.wrap("press showdepot", function() press("showdepot") end) } }))
					end
				end
			end
			-- 6. the buttons
			if ev.mode == "new" or ev.mode == "existing" then
				local tips = { nobus = T("IWB_NO_BUS_MODEL"), nothing = T("IWB_TIP_NOTHING") }
				-- the shown buttons in order, from session (IWB-C: not a table
				-- literal with nils in it, where ipairs stopped at the first)
				local bs = {}
				for _, d in ipairs(session.buttonRow(s)) do
					local which = d.which
					bs[#bs + 1] = builtin.Button{ meta = { class = d.class, enabled = d.enabled, tooltip = tips[d.why] },
						content = txt(T(d.key)), onClick = guard.wrap("press " .. which, function() press(which) end) }
				end
				add(row(bs))
			end
			-- 7. the result
			if s.result then add(textLine(T(s.result.key, s.result.values), text.classOf(s.result.key))) end
			return builtin.BoxLayout{ orientation = V, children = children }
		end)
		if not ok then
			return builtin.BoxLayout{ orientation = V, children = { txt(T("IWB_UI_ERROR", { why = guard.shortError(out) }), "iwb-warn, iwb-wrap") } }
		end
		return out
	end)

	local Window = nil

	-- Closes the dialog (its ×, the probe's close, a "路線を作る" that went
	-- well): the replace question and the mark go with it (spec 9). Main
	-- thread (a click, a join, or a command's answer).
	close = function()
		local windows = opened and windowsOf(opened.gameCtx)
		if windows then
			replaceDialog.close(windows)
			if Window then pcall(windows.removeAllWindows, Window) end
		end
		local had = session.close(deps)
		opened = nil
		measured = nil
		nodes = {}
		changed()
		-- the body is gone with the window: its redraw must not run again
		-- (a second guard: redraw's hasExpired check alone keeps old() off)
		redraw = function() end
		return had
	end

	Window = react.RegisterWrapperRecipe("IwbDialog", builtin.Window, function(p)
		-- the window's own node for the read port's layout: a ref put on the
		-- builtin.Window itself, as on the ComboBox (react.lua makes the node
		-- ref of the widget it is handed to, 303-339). The wrapper's
		-- useSelfRef read (0, 0) for every corner (IWB-2 [計測]). A hook, so
		-- made on every draw; guarded: no read is worth the window
		local winRef = nil
		if react.useRef and react.ref then
			local okR, r = pcall(react.useRef, nil)
			if okR then winRef = r end
		end
		nodes.window = winRef
		local onClose = guard.wrap("close IwbDialog", close)
		-- the title without the industry's name (on the body's first line):
		-- with it a long name was cut at 440, and a window grown to 600
		-- would still cut a long English one (spec 4.1)
		local title = T("IWB_TITLE")
		nodes.title = title
		local params = { meta = { class = "iwb-window" }, id = WINDOW_ID,
			title = title, closable = true, movable = true,
			onClose = onClose, content = builtin.BoxLayout{ orientation = V, children = { Body{} } },
			initialX = 1, initialY = 0.5, autoFocusOnBecomingVisible = true }
		return winRef and builtin.Window(react.ref(winRef), params) or builtin.Window(params)
	end)

	-- Opens the dialog for an industry (the section's button, the probe's
	-- open). Main thread. Returns the dialog's report.
	local function open(gameCtx, industry)
		local windows = windowsOf(gameCtx)
		if not windows then error("no window container") end
		-- the old body's redraw goes before its window does (IWB-D); the new
		-- body sets its own when it is drawn
		redraw = function() end
		-- the old window's nodes go with it (the new body and window set
		-- their own when drawn), so the poll does not read them meanwhile
		nodes = {}
		measured = nil
		windows.removeAllWindows(Window)
		replaceDialog.close(windows)
		deps.isEditor = editor()
		local s = session.open(industry, deps)
		s.industryName = read.name(industry)
		opened = { gameCtx = gameCtx, serial = s.serial }
		-- one small value that changes with each open (BHP's ui.open)
		windows.addSingletonWindow(Window, { serial = s.serial })
		pcall(windows.moveSingletonWindowToFront, Window)
		if type(s.ev.ms) == "number" and s.ev.ms > require(P .. "pick.lua").SLOW_MS then
			read.log("slow" .. tostring(industry), string.format("deciding for industry %d took %d ms", industry,
				math.floor(s.ev.ms + 0.5)))
		end
		changed()
		return session.report(s)
	end

	-- what the remote probe's commands run (bridge.lua)
	bridge.setController({
		open = function(gameCtx, industry)
			if type(industry) ~= "number" then return nil, "no industry" end
			return open(gameCtx, industry)
		end,
		choose = function(model, count)
			local s = session.current()
			if not s then return nil, "no dialog open" end
			if model ~= nil then
				local found = false
				for _, b in ipairs(s.ev.busChoice and s.ev.busChoice.list or {}) do
					if b.model == model then found = true end
				end
				if not found then return nil, "model " .. tostring(model) .. " is not in the list (busChoice.list)" end
			end
			local c = session.choose(s, model, count)
			changed()
			return { changed = c, dialog = session.report(s) }
		end,
		press = function(which)
			if not session.current() then return nil, "no dialog open" end
			local r = press(which, true)
			r.dialog = session.report(session.current())
			return r
		end,
		close = function()
			return { closed = close() }
		end,
		snapshot = function()
			local s = session.current()
			-- lastResult from the session, not the dialog: kept after the
			-- dialog closed (a "路線を作る" that went well closes it)
			return { dialog = session.report(s), dialogs = session.count(), view = s and s.view or nil,
				lastResult = session.lastResult(), layout = measured }
		end,
		measure = measure,
	})

	return { open = open, close = close, Window = Window, view = view, deps = deps, mark = MARK, measure = measure,
		nodes = function() return nodes end }
end

local module = nil
return {
	get = function()
		if not module then module = build() end
		return module
	end,
}
