# WoWGold

**Open the US Normal Alliance auction house, run `/wgscan` and compare the gold you could earn by selling directly to a vendor or crafting first.** The add-on handles the scan, vendor lookups, ingredient costs, batch selection and shopping list inside WoW Forever. Python, a desktop app, API keys, LLM access and third-party add-ons are unnecessary for this workflow.

## Install on Windows or macOS

The same Lua add-on runs inside WoW Forever. To install without Python, [download WoWGoldProbe.zip](https://github.com/pjongeneel/wow_addon/raw/refs/heads/main/WoWGoldProbe.zip) and extract the single `WoWGoldProbe` folder into the Forever client's `Interface/AddOns` directory. If you already have the project, you can copy [addon/WoWGoldProbe](addon/WoWGoldProbe) directly. Copy the folder containing the `.toc` file. Avoid nesting it inside a second folder with the same name.

| Platform | Typical game add-on folder | Optional installer from the project root |
| --- | --- | --- |
| Windows | `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns` | `python profit.py install-probe` or [InstallAddon.cmd](InstallAddon.cmd) |
| macOS | `/Applications/World of Warcraft/_forever_/Interface/AddOns` | `python3 profit.py install-probe` |

For a custom game location, use Battle.net's game folder option to find the right installation. Open the game once to initialize its folders. The Python installer checks the standard locations, including `~/Applications` on macOS. It refuses to overwrite an existing add-on. You can point the installer and the optional desktop scanner at the same custom location by setting `WOWGOLD_GAME` to the `_forever_` folder for that terminal session.

~~~powershell
# Windows PowerShell, from the repository folder
$env:WOWGOLD_GAME = 'D:\Games\World of Warcraft\_forever_'
python profit.py install-probe
~~~

~~~sh
# macOS Terminal, from the repository folder
export WOWGOLD_GAME="/Volumes/Games/World of Warcraft/_forever_"
python3 profit.py install-probe
~~~

**Testing changes on two machines.** Keep one checkout on each computer. Run `git pull --ff-only` before testing changes pushed from the other computer. Edit the source in `addon/WoWGoldProbe`. With the game closed, back up your installed add-on and copy changed files to the game's `WoWGoldProbe` folder. Preserve a custom `Watchlist.lua` if you use desktop sync. Settings and local game observations stay on each machine. A Git pull updates the checkout only. To rebuild the standalone archive after changing the add-on, run `python3 package_addon.py` on macOS or `python package_addon.py` on Windows.

## First session in WoW

1. Enable **WoWGold | Alliance vendor scanner** in the character select AddOns menu. If it is missing, check that the installed path ends in `AddOns/WoWGoldProbe/WoWGoldProbe.toc`.
2. Log in or use `/reload`. If WoW has not discovered the add-on, restart the client. Open your own profession panels once to let the add-on observe learned outputs where the client exposes them.
3. Visit **Stormwind, Ironforge or Darnassus** on US Normal Alliance. Open the auctioneer window yourself, then type `/wgscan`. You can also open `/wg` and click **Scan AH**. The panel is movable. Keep the auction house open while the scanner waits for data and reads rows.
4. The defaults are **Min 2g** and **Goal 3g**. For a character with little money, try **Min 5c**, **Goal 1s** and **Cap 40s53c**. Whole numbers still mean gold. A blank or zero cap uses your current money. The minimum can be as low as 1c. Cycle the scope button through **All**, **Direct**, **Learned** and the individual professions. Click **Recalculate** after editing amounts. It reuses the last completed scan.
5. Pick a result. The left list ranks by maximum projected batch profit. The right panel starts with the smallest batch that meets the goal or, failing that, the minimum. Cycle **Goal lot**, **Min lot** and **Best lot** to see the trade-off between gold invested, crafting time and profit.
6. **Check the quantities and final prices.** Use **Print full plan** for a long list. Search for each material in the normal AH window. For the selected lot, watch the panel compare each exact AH quantity against its planned bill. Once all AH lines have recent totals, it displays the new cost and projected net, including merchant purchases. The server’s final purchase quote can still change. A line marked NPC is purchased from a merchant. An asterisk means the program used the bundled reference price.
7. Buy only the batch you approve. Collect purchases from the mailbox. Follow the craft steps from top to bottom, check the actual output of a small test craft, and use the normal merchant window to sell. Keep equipment unequipped and undamaged if that matters to its sell price.
8. Leave the report open or type `/wg` again after leaving the AH. The most recent completed scan survives `/reload` and logout on this character for up to two hours from the original scan.

### Building the vendor database

**Version 0.5.0 starts checking NPC sell prices on login.** No auction house or merchant needs to be open. You can close the panel and play while the check runs. Open `/wg` to see the percentage complete, remaining items, differences from the public catalog and failed lookups. The counter covers the whole database. The NPC coverage line above it covers only candidates in the current scan and scope.

The 0.5.1 release includes 8,240 client sell prices for game build 71427. Of the 8,446 reference IDs, 8,176 returned a client value. An additional 64 IDs came from the game. The other 270 reference IDs remain unverified.

The add-on uses your same-build client prices first, then same-build client prices shipped in [VendorPrices.lua](addon/WoWGoldProbe/VendorPrices.lua). It falls back to public estimates for eligible unchecked items. A confirmed zero payout always wins. A client price that differs from the catalog is used with a warning. Actual sale amounts may depend on the exact item and its condition.

The worker skips completed IDs, picks up new items seen in auctions and checks up to eight IDs per 0.1-second tick with at most 32 outstanding background lookups. It yields to foreground scan work and combat. After three unsuccessful attempts, the item stays unresolved on this build. Logging in again skips those IDs. Use `/wgvendors retry` to try them again. A late successful response still clears the failure. Use **Pause** or **Resume** to control the background work. **Reverify** starts a fresh pass over every known ID. To recheck just one item after a hotfix, use `/wgvendors 2589`.

WoW writes local prices, pause state, discovered IDs and outstanding refresh requests on logout or `/reload`. A normal login resumes from those records. When the game build changes, the add-on rechecks old IDs and ignores stale bundled values. Updating the add-on alone keeps your checks. Completing the pass can rerank a recent saved snapshot without requesting new auctions or resetting its age.

This database covers the amount an NPC pays you. Merchant purchase costs, pack sizes, discounts and recipe outputs still need their own checks.

### Testing an update with real auction data

**Upgrading from 0.3.0 or later preserves a compatible scan.** A new add-on version does not expire it. If your last scan was on 0.2 or earlier, complete one `/wgscan` on the updated add-on because those versions only stored the auction prices in memory. Leave the panel open, copy your changed Lua files into the installed folder and run `/reload`. The panel should reopen, show **Saved scan** and keep the original scan age. WoWGold reruns the current calculator on the saved price levels and restores the selected item and lot size mode when still available. A normal login restores the data with the panel closed. Type `/wg` to see it.

Only `/wgscan` and **Scan AH** request a new auction snapshot. Reload, `/wgrecalc`, **Recalculate** and changing scope reuse the auction tiers and saved NPC prices. They apply the current code, settings, money, learned yields and supplier visits. Use `/wgverify` to check new candidates or retry missing NPC values against the same scan, even away from the auctioneer. Neither reloading nor recalculating renews the timestamp or resets the scan cooldown.

WoW writes the per-character `WoWGoldCharacter.scan` to [SavedVariables](https://warcraft.wiki.gg/wiki/Saved_Variables) during UI reload and logout. The snapshot contains item IDs, price tiers, quantities and validation metadata. The add-on ignores expired, malformed, wrong-market and incompatible client-build snapshots. A failed or interrupted scan preserves the last completed one. The data stays on the machine that recorded it. Before buying, check the current quote because other players can buy or cancel listings while you edit.

No other add-on needs to be changed. Disable WoWGold from the AddOns menu to stop using it.

### Native macros and commands

Put any single command in a normal WoW macro and drag it to an action bar if you want a keybind. The commands work directly in chat too.

| Command | What happens |
| --- | --- |
| `/wgscan` | Open the panel and request a full scan at the open Alliance AH. |
| `/wg` | Show or hide the panel. Use the panel for settings and the Stop button. |
| `/wgrecalc` | Rerank the last scan using saved prices and current money. No verification pass. |
| `/wgplan` | Print the numbered plans. This resets the chat shopping cursor. |
| `/wgplan 1` | Select the first plan and print its full shopping and crafting steps. |
| `/wgnext` | Read out the next shopping line. It advances the list without purchasing anything. |
| `/wgcheck` | Show coverage and status. Use `/wgcheck 2589` to inspect the client and catalog payouts for an item ID. |
| `/wgverify` | Look up qualifying estimates, holds and missing payouts, then rerank. This uses the same AH scan and cooldown. |
| `/wgvendors` | Report background progress, game build, local checks and bundled values. No scan required. |
| `/wgvendors pause` or `/wgvendors resume` | Pause or resume background requests. Already requested items can finish. |
| `/wgvendors retry` | Try incomplete lookups again, keeping all successful checks. |
| `/wgvendors reverify` | Check every known ID again, including previously confirmed prices. |
| `/wgvendors 2589` | Queue an individual item for a fresh client lookup. Inspect it with `/wgcheck 2589`. |

The add-on sends a read-only full-scan request, reads item and merchant values, and observes supported game events. You still initiate purchases, crafting, collecting mail and selling. No key generator, client-control program or unattended trading loop is included.

### How to read the in-game display

- **Direct** means buying an item on the Alliance AH and selling it to an NPC. A lot can contain hundreds of units. Individual auctions can require many more clicks than a commodity purchase of equal size.
- **Craft** means buying inputs, optionally crafting intermediates, and vendoring the output. One run means one final recipe execution. Intermediate work and multiple outputs appear separately.
- **All** is for discovery. It assumes recipe access. **Learned** keeps direct sales and requires each crafting step’s output to have been observed in your own profession window. If two recipes share an output, the add-on needs a matching ingredient list to distinguish them. Some client builds or recipes may return incomplete data. Check training, specialization, tools, cooldowns and actual reagents yourself.
- **NPC coverage** counts distinct outputs in scope. Local, bundled and public catalog counts include known zero payouts. Conflicts are a subset of the checked prices. Held and missing items are excluded. Use `/wgcheck ITEM_ID` to see both values in copper denominations.
- **NPC estimate**, **yield estimate**, **yield disputed** and **shop estimate** identify unconfirmed inputs. **NPC conflict** uses the client payout but keeps the warning. A range uses the minimum for the calculation. Print the plan for the yield of each step.
- **No qualifying batches** explains the active minimum, available money, stock, profession filters or incomplete data. Lower Min or adjust scope and recalculate without another full scan.
- A merchant visit records eligible unlimited cash offers and pack sizes for this character. Visit the supplier, then recalculate to apply the observed price. The in-game offer expires after 48 hours or a client build change.
- Your maximum shopping bill for a 3g target is the total NPC payout less 3g and any extra costs. If a material price increases, recheck the entire bill. Passing a thin-margin trade is a valid result.
- Buying several plans can consume the same low-priced stock. Every plan is independent. Do not add all projected gains together.

### Scan timing and limitations

The add-on uses [Forever’s C_AuctionHouse interface](https://github.com/Gethe/wow-ui-source/blob/forever/Interface/AddOns/Blizzard_APIDocumentationGenerated/AuctionHouseDocumentation.lua). The [full scan API](https://warcraft.wiki.gg/wiki/API_C_AuctionHouse.ReplicateItems) is rate limited. WoWGold waits 15 minutes between successful scan responses and also paces failed attempts. Other add-ons may share the server cooldown. A full scan can take several minutes. The scanner works in small chunks, stops waiting after ten minutes and does not retry in a loop. If the returned row count changes while being read, it discards that result.

After two hours the snapshot expires. Closing the AH before the market rows have been read cancels that scan. The cooldown may still apply. A changed total at purchase always takes precedence over the estimate.

The supported route is Alliance only. The add-on checks the player’s faction, capital map or zone, current region when available and known non-Normal game rules when available. These checks are proxies for the open house. Only scan on US Normal in one of the three listed cities. The separate desktop feed strictly checks house 111, region US and ruleset group 2.

The full scan groups auctions by base item ID and rounds the displayed buyout divided by quantity **up** to copper. Bid-only listings are skipped. It skips identifiable auctions owned by this character, but replicated ownership and variant information can be incomplete. The snapshot remains a projection. Random-suffix equipment, altered variants and ambiguous stacks require particular care.

### Checking a live shopping bill

Select a lot and manually search each ingredient. The panel and chat compare its planned quantity with a complete search, consuming the cheapest available units across all price tiers. For commodities the add-on subtracts your reported units. For individual auctions it counts single-item buyouts and skips account listings and bids. Ambiguous stock, partial results, suffix variants and insufficient supply prevent a complete comparison.

If you open Blizzard’s confirmation dialog, WoWGold can read a [server quote](https://github.com/Gethe/wow-ui-source/blob/forever/Interface/AddOns/Blizzard_AuctionHouseUI/Shared/Blizzard_AuctionHouseBuyDialog.lua) for the matching item and quantity. It never initiates a purchase. A live comparison is kept for at most 60 seconds per material. Changing lots, buying, closing the AH or recalculating clears the comparison. The saved scan stays unchanged.

**Verified inputs** means every AH line has a recent quantity total, the NPC payout was checked without a conflict, each merchant price was observed and each craft has a client yield. **Estimate** means some inputs still need checking. Both are projections. A recent observation can go out of date before purchase. Always check the final bill and exact item. The panel warns when the revised bill exceeds the cap or the projected net falls below Min.

## Pricing and batch selection

The first stage is vendor-first. There is no AH resale cut or posting deposit when the buyer is an NPC. The outcome still depends on obtaining the inputs, knowing the recipe, receiving the expected yield and verifying the merchant value.

~~~text
Direct net      = units × vendor sell value − total purchase cost
Crafted net     = total output × vendor sell value − all purchased inputs
Desktop net     = either calculation − optional fixed batch expenses
Target buy cap  = total vendor payout − desired profit − additional expenses
~~~

All money calculations use integer copper. There are 10,000 copper per gold. For example, a hypothetical 300 units at 1s each and 100 at 2s each cost 5g. Vendoring all 400 at 2s each returns 8g. The first 300 already earn 3g, so the calculator prefers that smaller lot on a tie.

### How the optimizer works

1. Build an ascending table of unit prices and quantities, including cumulative cost. Spend the cheapest available levels first. Never assume the cheapest unit price applies to every unit.
2. Enumerate direct purchases and alternative crafting routes. For each craftable intermediate, consider buying it or making the full requirement. Combine shared ingredients before pricing them so the same cheap units cannot be spent twice.
3. Round intermediate crafts up to whole runs. Charge the full bill for leftovers and give surplus zero resale credit. Compare AH inputs with known cash vendor offers, including buying a whole vendor pack when that costs less than the remaining AH quantity.
4. Discard routes whose theoretical best case cannot meet the economics. Evaluate whole-number batches up to the visible quantity, budget and configured limit. By default, search up to 5,000 units or final crafts per plan.
5. Show the first lot clearing Min, the first reaching Goal and the highest modeled profit. Each size can use a different route. The in-game cap is limited by the character’s money.

These results are optimal only within the evaluated alternatives and scan. Routes allow up to eight distinct crafted steps, at most 64 routes per final recipe, and same-profession intermediates. The solver can mix AH and vendor purchases but does not partly buy and partly manufacture the same intermediate. It does not yet allocate one shared budget over many plans, value time or existing inventory, model travel and training costs automatically, or sequence repeated purchases using proceeds from earlier batches.

### Recipe and price safety

The [catalog](addon/WoWGoldProbe/Catalog.lua) uses Blizzard-derived data from [auctionhouse.tk.gg](https://auctionhouse.tk.gg/data/). The public reference includes 8,446 per-unit NPC payouts in copper, 1,992 recipes and 5,720 routes. The reference snapshot is dated December 16, 2026 at 18:32 UTC. The in-game scanner gets auction prices and stock directly from WoW. It makes no web requests.

**Payouts.** A same-build [WoW item check](https://github.com/Gethe/wow-ui-source/blob/forever/Interface/AddOns/Blizzard_APIDocumentationGenerated/ItemDocumentation.lua) takes priority, even for zero. A matching build’s bundled client checks take precedence over public estimates. Known suspect IDs require a checked payout. Missing and zero payouts cannot produce a plan. A search for the exact variant and the merchant’s actual offer remain the final checks.

In addition to the background pass, each new scan prioritizes qualifying public estimates, held items and missing data. The add-on requests uncached items in small groups and handles `ITEM_DATA_LOAD_RESULT`. It bounds the wait and saves late successes for the next recalculation. Sell values are account-wide and reset on a game build change. Merchant costs and learned recipes are character-specific in game.

**Yields.** Open your own profession window, then recalculate. Matching [client schematics](https://github.com/Gethe/wow-ui-source/blob/forever/Interface/AddOns/Blizzard_APIDocumentationGenerated/TradeSkillUITypesDocumentation.lua) provide minimum and maximum output per craft. The solver uses the minimum throughout the route, including intermediate crafts, and displays the range. An observed craft count is a sample and does not establish a guaranteed yield. Older saved minima remain estimates until the full range is available.

Catalog integers are estimates. Recipe 2442 uses the feed’s four as a **disputed estimate** until the client supplies a range. Three recipes with fractional averages remain disabled until a valid whole-number range is available. The generator excludes Season of Discovery records, missing or nonpositive reagent amounts, unidentified outputs and selected limited-production recipes.

## Optional desktop scanner

Use this for advance planning, larger screens, historical comparison or running while WoW is closed. It uses Python 3.10 or newer and the standard library only. Tested here on Python 3.14. No pip install, web account, Battle.net credential or API subscription is needed. The optional desktop service depends on a free public **data** feed. All executable project code is local.

Run commands from the repository folder. On macOS, use `python3` for the `python` examples below. The `.cmd` launchers are Windows shortcuts.

~~~sh
# macOS Terminal
python3 profit.py scan
open reports/latest.html
~~~

| Windows shortcut | Result |
| --- | --- |
| [Scan.cmd](Scan.cmd) | Run once and open the HTML report in your browser. |
| [Watch.cmd](Watch.cmd) | Run in a visible console and refresh hourly. Check saved quotes and settings every ten seconds. Ctrl+C stops it. |
| [WatchWithProbe.cmd](WatchWithProbe.cmd) | Same watch, plus explicitly update an installed add-on’s generated Watchlist.lua. Optional. The game reads that file on login or UI reload. |

Open `reports/latest.html` after a scan. Refresh the browser after a new scan. Expand any row for its bill of materials, exact price levels where available and break-even budget. The report also lists smaller margins and held items below the results. Each machine needs one online scan before using `--offline`. Git ignores generated data and reports.

### Command line

~~~powershell
python profit.py scan
python profit.py scan --mode direct --budget 50g
python profit.py scan --profession Leatherworking --budget 100g --max-batch 1000
python profit.py scan --min-profit 2g --goal 3g --expenses 10s
python profit.py item "Wild Leather Leggings" --mode craft --qty 50
python profit.py item 6450 --mode direct
python profit.py scan --offline
python profit.py scan --verified-only
python profit.py history
python profit.py watch
~~~

- `scan` overwrites the latest local report and appends scan history. `item` looks up one name or ID and includes losing scenarios where the necessary inputs are available. Add `--qty` to evaluate a specific lot. Choose `--mode direct` or `--mode craft` to distinguish units from runs.
- `--offline` uses the disk cache. Online scans fetch market data at most once an hour under normal operation and cache the recipe catalog for a day. `--books 8` spends the detail budget on priority items, up to 30. Matching cached detail remains available with `--books 0`.
- The desktop source is [US Normal Alliance overview](https://auctionhouse.tk.gg/api/m/us-2-111) and [recipe catalog](https://auctionhouse.tk.gg/api/recipes). The overview is an hourly snapshot. For priority items the scanner fetches up to 60 price levels and checks that house, ID, first price and snapshot agree. It never extrapolates beyond the returned levels.
- Without a matching book the model permits one unit at the lowest ask and estimates the rest of the reported near-ask quantity at the ask plus 5%, rounded up. Estimated depth is labeled. Deeper opportunities may be missed. Desktop reports show a stale warning at the configured age at scan time. Check the displayed UTC timestamp when reopening an old report.
- `--verified-only` requires a same-build local or bundled client payout or a recent manual payout. It does not certify an AH purchase price, recipe output, access or actual profit. The default shows clearly marked feed-only data so the first run is useful.
- `--budget` is per lot. With no desktop cap the maximum example may require far more gold than you have. Use a budget to get realistic results. Set permanent defaults in [settings.json](settings.json). An empty profession or recipe list means no restriction. A recipe list must include needed subrecipes.

### Local quotes and automatic activity capture

`WoWGoldProbe` records client lookups in its own SavedVariables table. Open the merchant window to collect eligible NPC supplies and pack sizes. These prices can reflect a character discount. If you switch characters, check the supplier again. The desktop scanner imports fresh numeric records on the next scan. Saved Lua is parsed as inert text. The scanner never executes data from the game.

WoW writes SavedVariables on logout or `/reload`. Watch mode notices a new file and reprices the cached market. You do not have to enter every vendor price. If the add-on is absent you can still record a manual price, for example after checking the payout for one unit.

~~~powershell
python profit.py verify 6450 2s
python profit.py verify 6450 clear
python profit.py sync
~~~

A zero price temporarily marks an item unsellable. Fresh local checks override the feed. Desktop manual prices and merchant observations have a default validity window of 48 hours. The desktop scanner uses client payouts for the build in the account file and reads matching bundled values when a local check is missing. Desktop reports also import same-build recipe ranges and label the source of every crafting step. The add-on resets account-wide observations on a client build change. With multiple saved accounts, set `WOWGOLD_SAVED` to the particular `WTF\Account\<account>\SavedVariables\WoWGoldProbe.lua` file you want.

The probe keeps the last 1,000 observations from supported purchase, crafting and cash events. The next desktop scan writes `reports/activity.csv` if there are events. No credentials, chat text or buyer names are needed. Item and commodity events supply counts. An auction visit’s total cash change can include other actions. A merchant sale match requires decreases in inventory whose expected NPC value exactly equals the observed gold increase, with no added item types or increases. Mixed sessions may have only a cash entry. **Never add a sale match to its corresponding merchant cash line.** The two observations describe the same money. These events do not yet form a reconciled profit ledger.

### Packaging checked NPC sell prices

For a new release, wait for `/wgvendors` to finish, then use `/reload` or log out to write the account file. Run these commands from the checkout.

~~~sh
python3 build_vendor_prices.py
python3 package_addon.py
~~~

The exporter accepts `--saved PATH` or `WOWGOLD_SAVED` for a specific account file. It reads numeric sell records as text, filters invalid, future and wrong-build observations, and merges the results with the previous table only when the builds match. It reports actual coverage separately from the number of extra item IDs. The generated file contains the build number and item-to-copper pairs. No account details, auction snapshots, merchant discounts, timestamps, activity or character settings belong in the release. Missing IDs are checked on the next login. The public catalog generator runs separately and leaves this table intact.

### Files and maintenance

| File | Purpose |
| --- | --- |
| `addon/WoWGoldProbe/` | Self-contained game add-on. `Solver.lua` prices routes, `Scanner.lua` obtains market rows, `Panel.lua` renders the interface, `Probe.lua` observes events, `Plans.lua` handles chat and visible quotes. |
| `build_catalog.py` | Rebuild reference payouts, recipes and routes from cached `market.json` and `recipes.json` with `python3 build_catalog.py`. Use `--data-dir PATH` for a reviewed snapshot. Rebuild the ZIP after reviewing the generated changes. |
| `engine.py` and `market.py` | Desktop batch pricing, recipe graph, cache and Alliance-only network access. |
| `probe.py` | Saved data import, numeric list export and optional installation. The installer refuses to replace an existing folder. Sync changes only the generated list. |
| `reports.py` and `report_template.html` | Local expandable HTML, CSV, JSON and SQLite summaries. |
| `reports/latest.csv` and `reports/latest.json` | Analysis exports. Money fields use copper. The minimum, preferred and best rows are alternatives. |
| `data/history.sqlite3` | Rolling 29-day price and scan summaries, pruned when scanning. |
| `data/*.json` | Latest cached market, recipe data, partial books and optional manual payouts. Keep this directory local. |

In `settings.json`, amounts are strings such as `"1g25s"` or integer copper. Set `"vendor_buys": false` for an AH-input-only desktop run. Use `"vendor_offers": {"2321": {"price":"5s","pack":5}}` to model a locally checked pack, or `{"2321":null}` to disable that supplier. Optional recipe yield overrides use the catalog recipe ID and are labeled manual. Matching client ranges take priority. Personal overrides stay out of the distributed catalog. The in-game settings live separately on your character. Rebuilding the catalog is an explicit maintenance operation, and updating the project directory does not silently replace an installed copy.

### Testing

~~~powershell
python -m unittest -v
python profit.py scan
python profit.py scan --offline
~~~

For developers with the reference Lua 5.1 interpreter, run `lua tests/game_smoke.lua`, `lua tests/vendor_smoke.lua` and `python tests/compare_engines.py lua` from this directory. The smoke harness supplies simulated WoW events for scan restoration, asynchronous pricing, currency fields, exact shopping totals and variable yields. The cross-check compares the two engines against the same cached books and a 2,000g test budget. WoW supplies its own Lua interpreter during play.

Each new release needs a live smoke test. Start with a low cap, check that the full scan completes, compare one visible stack total, confirm one actual vendor price and one recipe yield, then check the saved activity after a UI reload. Verify that the panel reopens with the original scan age and can recalculate during cooldown. Check that a visited merchant’s pack price is the expected amount. If the API changes, confirm the TOC interface and review [the Forever UI definitions](https://github.com/Gethe/wow-ui-source/tree/forever/Interface/AddOns/Blizzard_APIDocumentationGenerated).

## Full development plan

| Stage | Outcome | Status |
| --- | --- | --- |
| 1. Alliance to vendor | Direct and crafted batches with a 2g minimum and 3g goal. Use in-game scans, observe prices, compare alternatives, keep transactions player-controlled. | Implemented first version, needs live validation |
| 2. Validate actual returns | Match purchases, intermediate consumption, final yields and merchant receipts. Account for leftovers, failed quotes, travel, partial purchases, discounts and time. Compare net gold per active minute, per trip, per press and per gold invested. | Observation hooks and local history implemented. Reconciliation remains |
| 3. Improve optimization | Use the character’s actual recipe data, exact variants and stock on hand. Mix manufacturing and buying part of an intermediate. Allocate one bankroll across multiple non-overlapping plans. Include cooldowns, one-time training costs, random yields, bag capacity and a time budget. | Planned |
| 4. Improve in-game execution | Add a player-approved next-search and purchase workflow with full-quantity quote caps. Stop on price jumps, incomplete data, a changed item or a timeout. Offer craft and vendor review without automated input. | Read-only macros and quote comparison available. Trade controls remain planned |
| 5. Optional Alliance resale | Model competition, turnover, realistic exit prices, a 5% selling cut where applicable and forfeited deposits. Compare vendoring, converting materials and crafting for resale. Replay historical scans before committing capital. Keep acquisition and sale observations separate. | Deferred |
| 6. Other opportunities | Examine profession cooldowns, NPC purchases for resale, disenchanting distributions and time-of-day patterns. Revisit Blackwater only if explicitly requested, with buying there and selling on Alliance as the earlier candidate route. | Out of the current scope |
| 7. Optional AI research | Use Codex or Claude for patch-note interpretation, changed-material alerts, outlier explanations and code review. Validate suggestions with numeric tests. Keep ordinary pricing deterministic and fully usable without any model call. | Deferred |

The criterion for scaling is repeatable realized profit that warrants the time spent. Empty results are useful. A large projected gross payout, high percentage margin or disappearance from the auction listings alone does not demonstrate a successful trade.
