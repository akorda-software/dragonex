# Optional browser journeys

These tests run Chromium through Python Playwright against the real Phoenix
Endpoint on an ephemeral **loopback-only** port. They use the SQL Sandbox,
`ExAgent.Models.Test`, and exact dice, with no LLM or external HTTP requests.
They add no application routes and are excluded from the normal test suite.

Prerequisites: `python3`, the Python `playwright` package, and its Chromium
browser already installed. No npm or frontend build is needed. Opt in with:

```sh
MIX_ENV=test bin/dev test --include browser test/browser/death_save_journey_test.exs
MIX_ENV=test bin/dev test --include browser test/browser/party_sheets_test.exs
```

Run this with exclusive access to `dragonex_test`, just like the other DB
gates. Screenshots, a browser trace, and the assertion summary are retained in
the printed `/tmp/dragonex-browser-death-save-*` directory, including on failure.
`DRAGONEX_BROWSER_ARTIFACTS` can select another output directory.

The journey signs in through the normal form, opens a human at zero HP,
rejects a premature resolver closure, rolls a natural twenty, and pauses on a
scripted provider failure after the paid save. Reload and a real Game restart
preserve the one-HP result. Resuming through the browser replays the save
without another roll, heals with Second Wind, then checks pause, reload and a
second Game restart without duplicating dice, resources or the player's voice.

The starting injury and provider failure are controlled fixtures. This proves
the browser/LiveView/Game/persistence path, not real-provider obedience.

The first party sheet check opens the same companion by keyboard at 375 and 1440 px
and in the DM view. It checks inventory, XP, Arcane Recovery, the combat budget
and the position of the expanded card after initiative moves it between rails.

The second check uses hover, keyboard and touch to inspect a sheet, append
actions to the draft, reload the page and close the mobile drawer. It verifies
that these interactions leave the world and chronicle unchanged. Set
`DRAGONEX_BROWSER_ARTIFACTS` to save `chips-*.png` screenshots.

The third check keeps the clue journal open while the DM records a discovery,
an NPC leaves and initiative begins. It observes the brief highlights for
damage, healing and loot and confirms that reduced motion suppresses them.

The fourth checks a timed Bless tooltip, a weapon followed by a target, Dodge
and first aid. It verifies the local draft, the LiveView submit button and
the unchanged event count. It also opens and scrolls the journal at 375×667
and 640×360 to check that the input stays in view.
