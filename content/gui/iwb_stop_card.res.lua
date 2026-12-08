-- Industry Worker Bus: a section with the button that opens the dialog
-- (iwb_stop_card.script.lua), in the stop tab of an industry's window. That
-- tab's content is base's station window content (StationGroupWindowContent,
-- entity_window/station_group/station_group.tl), whose extension point is
-- StationGroupEowExtensionPoint (station_group_eow.d.tl 7): base puts no part
-- of its own there; the plugins stand after the notifications, before the
-- waiting halls and the terminals (station_group.tl 1553-1578) [ソース].
-- The user asked for the stop tab (2026-12-08, 「メニューの位置ですが、産業の
-- 停留所タブ側に出せますか？」「2. A」); the section left the industry tab.
--
-- The same content is a town stop's station window too: the plugin shows
-- itself only for an industry's own stop (pick.stopButton, in a join).
--
-- Order 40: before the other mods' station cards (IPD 50, AAT 90), so the
-- button stands at the top of the plugins' block.
function data()
	return {
		type = "react-plugin ::StationGroupEowExtensionPoint",
		data = {
			filePath = "hummer_industry_worker_bus::/gui/iwb_stop_card.script@Plugin",
			condition = "hummer_industry_worker_bus::/gui/iwb_stop_card.script@condition",
			order = 40,
		},
	}
end
