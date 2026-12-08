# Industry Worker Bus

Draft: the README and the mod.io description are written with aom-text before the first release.

A Transport Fever 3 mod. A "Worker bus" section in the stop tab of the industry window opens a
small dialog that runs a bus line from the nearest town bus stop with residents in its range to the industry's own
stop, and buys the buses, so that people choose the industry as their workplace.

- The stop: the nearest stop of a town whose range holds at least one resident and that is linked
  to the industry by road.
- The bus: the bus already running at that stop, else the bus you bought last, else the quietest
  bus on sale. 1-4 buses (1 each time the dialog opens).
- When the line is made with all its buses, the dialog closes and the new line's window opens.
- An industry that already has a bus line: add buses to it, or replace all its buses.
- No stop and no depot is built. Buses need a road depot connected to the line.

Start it in a new game; adding it to a game in progress is not recommended.

## Development

- Unit tests: `luajit tests/run.lua`
- The e2e commands (remote probe): docs/e2e.md
- The spec is kept outside this repository.

License: MIT.
