# Changelog

All notable changes to Auto Commuter Bus Line to Industry are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the mod uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The mod's
`revision` in `mod.json` is MAJOR * 10000 + MINOR * 100 + PATCH.

## [Unreleased]

## [1.3.0] - 2027-01-01

### Changed
- The dialog now picks the town first: the one with the bus stop that has the
  shortest way to the industry by road. Before, the number of residents and
  the straight-line distance counted, so a town across the water could be
  picked though its buses had to go a long way round. How many people a town
  has no longer matters. The stop in that town is then the one with the best
  balance of residents and distance (residents divided by the square of the
  distance by road). Lines already made keep their stops.
- The distance shown for the stop is the distance by road, also for a line
  that is already there.

## [1.2.0] - 2026-12-31

### Added
- A yellow note when the road depot the buses would come from is 2 km or more
  from the line's nearest stop, with the depot's name and the distance, in
  case you forgot to build one nearby. "Show depot" moves the camera to that
  depot. A new line is then made without buses, so that you can build a depot
  nearby first. To use the far depot anyway, press "Add buses".

### Fixed
- Long lines of text in the dialog wrap instead of being cut at its right
  edge.

## [1.1.0] - 2026-12-29

### Changed
- The dialog now picks the town bus stop with the best balance of residents
  and distance (residents divided by the square of the straight-line distance
  to the industry), instead of the nearest stop with at least one resident. A
  stop in a shopping street with a few residents no longer wins just because
  it is a little nearer. Lines already made keep their stops.
- The notes shown when no stop is linked by road say how many stops were
  checked.

## [1.0.1] - 2026-12-09

### Changed
- The mod is now called Auto Commuter Bus Line to Industry (it was Industry
  Worker Bus), so that the title says what it does. Nothing else changed.

## [1.0.0] - 2026-12-09

### Added
- A "Worker bus" section in the stop tab of the industry window (above other
  mods' station cards) with one button that opens a dialog for that industry.
  Shown only for an industry's own stop (not in a town stop's window), not for
  industries whose stop takes no buses (Fishing Grounds, Oil Platform and
  Sand Dredger) or that have no workplaces, not for another company's stop,
  and not in the map editor.
- The dialog picks the nearest bus stop of a town with residents in its range
  that is linked to the industry's own stop by road (up to 10 stops are
  looked at), and offers the buses on sale (the bus running at that stop, else
  the bus you bought last, else the quietest) and 1-4 buses (1 at each open).
- "Make the line": a two-stop bus line from that stop to the industry's own
  stop, and the buses. The line is kept in the savegame for the industry.
  When the line is made and every bus asked for is bought, the dialog closes
  and the new line's window opens (the industry window stays); otherwise the
  dialog stays with the reason.
- When the industry already has a bus line: its name, its buses by model and
  the oldest bus's age; "Add buses" and "Replace" (every bus, after a
  confirmation).
- On opening, the camera moves to the chosen stop and a blue circle is
  drawn on the ground around it (cleared when the dialog closes). The dialog
  opens right of the middle, beside the industry window, so that the stop
  stays in sight.
- Yellow notes when no stop has residents, when the nearest stops are not
  linked by road, and when no road depot reaches the line; no stop and no
  depot is ever built.
- Read-only commands for the remote probe (`state` by industry or by station
  group, `saved`, `errors`) that work without the dialog open, the last
  press's result kept after the dialog closed, and e2e commands (`open`, `choose`, `press`,
  `close`): docs/e2e.md.
- The dialog is 440 to 600 wide as its content asks (it grows to the left,
  beside the industry window), and the bus list is at most as wide as the
  widest dialog leaves it, so a long bus name no longer runs past the
  dialog's edge (a name longer than that is cut inside the list). The title
  is "Worker bus" only; the industry's name is the first line of the dialog,
  where a long one is not cut. The remote probe's `state` gives the dialog's
  measured sizes (`layout`): whether the bus list stays inside is judged
  against the dialog as drawn (the window's measured rectangle less its
  margins, at the UI scale read from its padding), and a size that cannot
  be read is listed as missing with no answer.
