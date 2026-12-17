# WoWGold on Windows · Codex handoff

**Goal** — Install the current version of [pjongeneel/wow_addon](https://github.com/pjongeneel/wow_addon) on this Windows PC, drive the live WoW Forever test, and report whether it works. Keep the checkout for future development. Read the full README before installing. Collect findings before making code changes.

The main character is a Leatherworker with roughly 20g. Prefer the main for the test. The mage was intended for Engineering but had empty profession slots at the last Mac check. Check the current in-game state. Leave profession training, purchases, crafting, selling, mail and spending to the player. Don't send chat messages. Use only the add-on commands and normal UI controls needed for the test. Let the player handle any sign-in or authenticator prompt.

## Baseline and architecture

The last release verified on Mac was **0.5.1**, [commit 8ae219d](https://github.com/pjongeneel/wow_addon/commit/8ae219d2f0708fb6d028c625de3ec0ca30b24723), on WoW Forever build **71427**. Windows has not been live-tested in this project session. Use the latest main branch and record its version. If it has advanced, check what changed before applying the baseline expectations below.

- The standalone Lua add-on reads live auction prices and quantities directly from WoW. It compares direct vendor sales with crafting routes, consumes successive price tiers, combines shared reagents, accounts for whole merchant packs and ranks minimum, goal and best lots. All money calculations use copper.
- The public catalog contains 8,446 NPC reference prices and 1,992 recipe definitions. Of those, 1,989 have usable integer estimates. Three fractional averages require client ranges. Learned minimum and maximum yields can override estimates throughout a route. The solver uses the minimum. A disputed quantity stays flagged until the client supplies a valid range.
- The release ships **8,240 client-checked NPC payouts** for build 71427. They include 8,176 matching catalog IDs and 64 additional IDs. The Mac run found 760 price disagreements. A local same-build check wins, followed by a same-build bundled check, then an eligible public estimate. Confirmed zero payouts override positive estimates. Holds and missing payouts cannot generate recommendations.
- An NPC payout is what the NPC pays the character. An NPC supply price is what the character pays the merchant. A supplier visit can capture discounts and pack sizes. An asterisk marks an estimated merchant price. Estimated yields, incomplete stock and item variants remain risks.
- Git transfers code and bundled data. Auction snapshots, account checks, learned professions, character settings, merchant visits and local verification progress stay on the machine that recorded them. No Mac session, external API, Python process or desktop watcher is needed to play.

## Install on Windows

1. Check whether the repository already exists. For a new checkout, run the following in an appropriate development directory.

   ~~~powershell
   git clone https://github.com/pjongeneel/wow_addon.git
   Set-Location -LiteralPath .\wow_addon
   ~~~

   For an existing checkout, inspect `git status -sb` and `git remote -v`. Preserve local edits. On a clean main branch use `git pull --ff-only`. Record `git rev-parse HEAD` and read `README.md`. A pull alone never updates the installed add-on.

2. Locate the actual **WoW Forever** installation. Check Battle.net’s game location and other drives if necessary. A common folder is `C:\Program Files (x86)\World of Warcraft\_forever_`. Verify it is the client the player launches. Leave Retail, Classic and unrelated add-ons alone. If needed, initialize the client’s folders by launching the game once. Coordinate a normal exit before replacing an active installation.

3. Copy the entire `addon\WoWGoldProbe` directory to `_forever_\Interface\AddOns\WoWGoldProbe`. The following is a fresh-install example from the repository root. Substitute the verified path. The guard prevents overwriting an existing installation.

   ~~~powershell
   $game = 'C:\Program Files (x86)\World of Warcraft\_forever_'
   $addons = Join-Path $game 'Interface\AddOns'
   $destination = Join-Path $addons 'WoWGoldProbe'
   $source = (Resolve-Path -LiteralPath '.\addon\WoWGoldProbe').Path
   if ((Split-Path -Path $game -Leaf) -ne '_forever_' -or
       -not (Test-Path -LiteralPath $addons -PathType Container)) {
       throw 'Check the Forever game location first.'
   }
   if (Test-Path -LiteralPath $destination) {
       throw 'Existing installation detected. Use the update procedure below.'
   }
   Copy-Item -LiteralPath $source -Destination $destination -Recurse -ErrorAction Stop
   ~~~

   **Existing installation** — Back up the installed WoWGoldProbe folder outside AddOns. Preserve any customized `Watchlist.lua`. Compare the installed files with the checkout, then update the add-on files in place. Keep all `WTF` and SavedVariables files untouched. Report any necessary Windows permission prompt. The optional `InstallAddon.cmd` and `python profit.py install-probe` installers require Python and intentionally refuse to overwrite an existing copy. Direct file copy works without Python.

4. Confirm the manifest is directly at `_forever_\Interface\AddOns\WoWGoldProbe\WoWGoldProbe.toc`. There must be only one WoWGoldProbe folder level. For 0.5.1 the nine files are the manifest and `Catalog.lua`, `VendorPrices.lua`, `Solver.lua`, `Watchlist.lua`, `Probe.lua`, `Plans.lua`, `Scanner.lua` and `Panel.lua`. Compare hashes to the checkout, reviewing any preserved watchlist difference separately.

   ~~~powershell
   Get-ChildItem -LiteralPath $source -File | ForEach-Object {
       $target = Join-Path $destination $_.Name
       if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
           throw "Missing installed file $target"
       }
       if ((Get-FileHash -LiteralPath $_.FullName).Hash -ne (Get-FileHash -LiteralPath $target).Hash) {
           Write-Warning "Review difference in $target"
       }
   }
   Get-Content -LiteralPath (Join-Path $destination 'WoWGoldProbe.toc')
   ~~~

## Drive the live test

Use the Windows session’s available computer-control tools. Check each visible result before proceeding. If computer control is unavailable, complete the file and offline checks and report the specific in-game steps that remain unverified. Do not claim a live pass based on offline tests.

1. **Load.** Open WoW Forever through Battle.net. At character selection, check that **WoWGold | Alliance vendor scanner** is enabled without a compatibility warning. Enter the character, look for the ready message and open `/wg`. Check for Lua errors, clipped text and working controls. If the add-on is missing, recheck the folder and restart the client so it discovers the manifest.
2. **Vendor database.** Run `/wgvendors`, `/wgcheck`, and `/wgcheck 5530`. Record build, local, bundled, catalog, conflicting and unresolved counts. On the same build a new Windows installation should use bundled prices while checking gaps. The Mac run had 270 unresolved IDs, including 243 Season of Discovery outputs. An incomplete counter alone does not establish an installation failure. A different game build triggers fresh verification. Let it finish. Avoid forcing a full `/wgvendors reverify` on every login. Use `/wgvendors retry` only to retry unresolved IDs or `/wgvendors 5530` to refresh one item. The worker yields during combat and foreground scans.
3. **Professions.** Open the character’s own Leatherworking panel, allow the data to load, and note one learned recipe’s output, minimum, maximum and required inputs. Compare the result with a corresponding WoWGold plan if one qualifies. If already trained, repeat for Engineering on the mage. Verify uncertain yields in-game before treating projections as reliable. If a supplier is accessible, open the merchant window and inspect an unlimited cash reagent’s pack size and total cost without buying. Recalculate after the visit.
4. **Auction scan.** Use US Normal Alliance in Stormwind, Ironforge or Darnassus. If a safe trip is impractical, let the player bring the character to the AH. Open an auctioneer. On a fresh installation run `/wgscan` once and leave the AH open until the read finishes. If a compatible recent scan already exists, start with `/wgrecalc`. Respect the 15-minute cooldown. Record time, row count, pricing coverage and any errors.
5. **Profitability.** Start with All, Min 2g, Goal 3g and blank Cap. Blank uses actual funds. A 20g cap can constrain a richer character but cannot increase a poorer character’s budget. Compare Direct, Learned and Leatherworking. All assumes recipe access. Zero matches can be correct. Temporarily try Min 5c and Goal 1s, click Recalculate, and verify the snapshot stays unchanged. Use `/wgverify` for unresolved candidates. Check the selected lot, `/wgplan 1` and `/wgnext`.
6. **Live cost.** Choose a direct lot and one multi-ingredient lot if available. Search for the exact item and quantity in the normal AH interface. Compare Blizzard’s quantity preview to the planned totals. **Do not press Buy.** All AH lines must have recent results within 60 seconds to display a complete bill. Check the revised cost, net, cap and minimum warnings. The old green snapshot projection can remain visible above an updated loss. Report the live result separately. Never add independent plans that compete for the same cheap listings.
7. **Persistence.** Once the vendor worker settles, leave the WoWGold panel open with a known item and lot selected. Note the original age and row count. Run `/reload` when safe. Check for **Saved scan**, the same selection if still eligible, original age, row count and cooldown. Run `/wgrecalc` and `/wgcheck` away from the AH. Previously resolved payouts should be reused. New or unresolved IDs, a pending background pass and a game patch can affect counts. The snapshot expires two hours after the original scan. Restore the original thresholds and scope when finished.

## Evidence and follow-up

The Mac baseline imported 237,529 usable buyout rows in about 44 seconds. It captured payouts for every one of 7,387 auction item IDs. Recalculation was visible within roughly 1.6 seconds. Those numbers are historical checks, not Windows pass thresholds. The earlier Blinding Powder opportunity can disappear. The market must be priced afresh.

Report the Windows install path, Git SHA, add-on version, game build, results of each check, any skipped tests and why, and the best currently supportable opportunities on the main’s actual balance. Include cost, payout, net, recipe access, yield basis, freshness and anything still estimated. Label projected gains clearly. Keep account identifiers and unrelated chat out of screenshots. Collect feedback before editing code.

Optional developer checks from the checkout are `python -m unittest -v`, `lua tests/game_smoke.lua` and `lua tests/vendor_smoke.lua` with Lua 5.1. The last Mac run passed 32 Python tests and both Lua suites. `python tests/compare_engines.py lua` requires cached desktop market data. The optional desktop scanner uses a separate hourly feed. Running it does not establish that the in-game AH works.

For future maintenance, edit the source under `addon/WoWGoldProbe`. The relevant files are `Probe.lua` for NPC checks, `Scanner.lua` for snapshots and professions, `Solver.lua` for batch calculations, `Plans.lua` for live totals and `Panel.lua` for presentation. Rebuild the ZIP with `python package_addon.py` after code changes. Save game observations with `/reload` or logout before intentionally exporting a new build’s prices with `python build_vendor_prices.py`. Never commit account files, personal settings or raw auction history.
