-- Industry Worker Bus: the dialog's sizes in UI px, in one place. The
-- stylesheet (iwb.css.lua) draws with them and layout.lua reads the drawn
-- dialog with them (the window's node ref holds its right margin, IWB-2
-- [計測 E-20261209-iwb-layout]), so a number changed here changes both.
-- Pure Lua: no game call (the stylesheet's state loads it too; BHP's
-- bhp.css.lua loads its geometry.lua and section.lua the same way, in a
-- pcall).
local sizes = {}

-- base's entity window: anchored top right, width 450, right margin 30
-- (entity_window_sizes.lua WindowFullWidth, WindowMargins;
-- entity_window.css.lua) [ソース]; the dialog keeps GAP off it
sizes.ENTITY_W, sizes.ENTITY_MARGIN, sizes.GAP = 450, 30, 15
-- the dialog: base's dialog width 440 at least, wider with its content up
-- to 600; the padding of its content; the label's width; the row's gap
sizes.WIN_MIN, sizes.WIN_MAX, sizes.PAD, sizes.LABEL, sizes.ROW_GAP = 440, 600, 8, 90, 10
-- the dialog's margin { top, right, bottom, left }: the right one keeps it
-- off the entity window
sizes.MARGIN = { 0, sizes.ENTITY_MARGIN + sizes.ENTITY_W + sizes.GAP, 0, 0 }
-- the ComboBox at most what the widest dialog has beside the label (its
-- padding, the label, a gap for the row's spacing)
sizes.BUS_MIN = 300
sizes.BUS_MAX = sizes.WIN_MAX - 2 * sizes.PAD - sizes.LABEL - sizes.ROW_GAP
-- a line of text of its own at most what the widest dialog's padding leaves
sizes.TEXT_MAX = sizes.WIN_MAX - 2 * sizes.PAD

return sizes
