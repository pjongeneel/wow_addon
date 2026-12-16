"""Maintainer tool. Package offline recipe data once, with no player-side dependencies."""
from itertools import islice
import json
import re
from engine import Model
from market import DATA, ROOT, read, write
from probe import SOURCE


def encode(x):
    if type(x) is int and x>=0:
        return str(x)
    if isinstance(x,str) and re.fullmatch("[A-Za-z ]+",x):
        return json.dumps(x)
    if isinstance(x,(list,tuple)):
        return "{"+",".join(map(encode,x))+"}"
    raise ValueError(f"Unexpected value in recipe data: {x!r}")


def main():
    cat = read(DATA/"recipes.json")
    cfg = read(ROOT/"settings.json")
    # The game has its own in-client profession controls and budgets.
    cfg.update(professions=[],known_recipe_ids=[],vendor_buys=True,vendor_offers={})
    db = Model({"t":0,"items":[],"f":[]},cat,cfg)
    db.supply = dict.fromkeys(db.names)
    lines = ["-- WoWGold. Recipe data derived from Blizzard via https://auctionhouse.tk.gg/data/",
             "-- Only definitions and route choices. Prices and available quantities come from WoW.",
             "local _, G = ...", "G.recipes = {"]
    paths=[]
    for rid,r in sorted(db.recipes.items()):
        row = encode([r.output,r.qty,r.prof,[n for pair in r.parts for n in pair]])
        lines.append(f"[{rid}]={row},")
        for route in islice(db._routes(r),64):
            paths.append(encode([s.id for s in route.steps])+",")
    lines+=["}", "G.routes = {", *paths, "}", "G.shop = {"]
    lines += [f"[{encode(k)}]={encode(p)}," for k,(p,_) in sorted(db.offers.items())]
    lines+=["}", "G.hold = {"]
    lines += [f"[{encode(k)}]=true," for k in sorted(db.holds)]
    # Some held items are absent from the recipe catalog.
    from engine import HOLD
    lines += [f"[{encode(k)}]=true," for k in HOLD if k not in db.holds]
    lines+=["}", "G.professions = "+encode(sorted({r.prof for r in db.recipes.values()}))]
    write(SOURCE/"Catalog.lua","\n".join(lines)+"\n")
    print(f"Packaged {len(db.recipes)} recipes and {len(paths)} routes.")


if __name__=="__main__":
    main()
