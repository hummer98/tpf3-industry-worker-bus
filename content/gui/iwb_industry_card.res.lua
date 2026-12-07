-- Industry Worker Bus: a section in the industry window with the button
-- that opens the dialog for that industry (iwb_industry_card.script.lua),
-- at the industry window's extension point (entity_window/industry/
-- industry_eow.script.tl IndustryEowExtensionPoint). Order 25: right after
-- base's boosters (20, where the workers' row is), before the stock (30)
-- (spec 3; AoM's sections are 34 and 36, IPD's 15).
function data()
	return {
		type = "react-plugin ::IndustryEowExtensionPoint",
		data = {
			filePath = "hummer_industry_worker_bus::/gui/iwb_industry_card.script@Plugin",
			condition = "hummer_industry_worker_bus::/gui/iwb_industry_card.script@condition",
			order = 25,
		},
	}
end
