# WoWGold 0.5.4

December 16, 2026 · WoW Forever · Interface 16001

[Download the installable add-on](https://github.com/pjongeneel/wow_addon/raw/refs/tags/v0.5.4/WoWGoldProbe.zip)

Extract the single WoWGoldProbe folder into the Forever client's Interface/AddOns directory with the game closed. Preserve a custom Watchlist.lua when updating. The new manifest includes Recipes.lua. Do not replace your WTF folder.

## Deciding whether a batch is worth it

- Every recommended batch must clear **2g net** and **5g per hour**. The 3g goal is optional. Rankings include hourly rate, total profit, ROI and crafts by net.
- The solver counts all intermediate crafts, available stock across price tiers, merchant packs, shopping time and vendor handling. It checks up to 50,000 units or final crafts. Unknown cast times keep a crafting path out of recommendations.
- The normal in-game budget is capped by the active character's balance. Use `/wgpreview 60g` to explore a different budget against the last scan. The preview is labeled, disables the shopping list and new scans, and clears on reload or `/wgpreview off`.
- A trade that falls short after live auction repricing is put on hold. These are independent vendor projections. The scanner never initiates trades.

## Recipe and merchant evidence

- The background worker matches recipe spells to catalog outputs and ingredients. It records client yield ranges and cast times. Use `/wgrecipes` for coverage or `/wgrecipes 4358` for one output.
- Log in on each crafter. **Account Learned** requires a single recorded character to know the complete route. The add-on checks the spellbook and preserves personal observations when generic background data omits ownership. Open your own unfiltered profession window if any recipes are missing.
- A positive item price requires an agreeing tooltip sell price. Missing lines, mismatches, unresolved data and known refusals are withheld. Blinding Powder remains excluded. `/wgvendors block ITEM_ID` records another refusal locally.
- **Tooltip only** is a projection. **Sale observed** requires matching inventory and money changes. Check the exact item and actual merchant acceptance before scaling up.

## Validation

Tested on Windows with WoW Forever build 71427. The live test covered background recipe and vendor checks, a full Stormwind auction scan, saved scan restoration, budget preview, five lot views, and the Account Learned filter. No purchase, vendor sale or craft was required. Timing samples from repeated casts and changed-price warnings are also covered by offline tests.
