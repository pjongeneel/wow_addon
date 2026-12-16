"""Cross-check the two independent solvers with the current disk cache and a Lua 5.1 interpreter."""
from pathlib import Path
import subprocess
import sys
import tempfile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from engine import Model, solve
from market import Feed,ROOT,read


def compare(executable):
    feed=Feed(offline=True)
    m,cat=feed.load()
    cfg=read(ROOT/"settings.json")
    cfg.update(professions=[],known_recipe_ids=[],vendor_buys=True,vendor_offers={})
    db=Model(m,cat,cfg)
    expected=solve(db,feed,maximum=5000,minimum=20000,preferred=30000,budget=20000000)
    src=["local G={}",'assert(loadfile("addon/WoWGoldProbe/Catalog.lua"))("test",G)',
         'assert(loadfile("addon/WoWGoldProbe/Solver.lua"))("test",G)',
         "local books,sell,offers={},{},{}"]
    for id,curve in db.supply.items():
        if curve.count:
            counts = {}
            for p,n in curve.tiers(curve.count):
                counts[p]=counts.get(p,0)+n
            pairs=",".join(f"[{p}]={n}" for p,n in counts.items())
            src.append(f"books[{id}]=G.curve({{{pairs}}})")
    for id,price in db.payouts.items():
        if id not in db.holds:
            src.append(f"sell[{id}]={price}")
    for k,(p,q) in db.offers.items():
        src.append(f"offers[{k}]={{{p},{q}}}")
    src+=["local out=G.solve(books,sell,offers,{limit=5000,budget=20000000,minimum=20000,goal=30000})",
          "for _,g in ipairs(out) do print(g.item,g.best.n,g.best.net,g.first.n,g.preferred and g.preferred.n or 0) end"]
    with tempfile.TemporaryDirectory() as folder:
        test=Path(folder)/"compare.lua"
        test.write_text("\n".join(src),encoding="utf8")
        actual=subprocess.check_output([executable,str(test)],cwd=ROOT,text=True)
    a=sorted([list(map(int,line.split())) for line in actual.splitlines()])
    e=sorted([[r['item'],r['runs'],r['profit'],r['first'],r['preferred'] or 0]
              for r in expected if r['profit']>=20000])
    if a!=e:
        raise ValueError(f"Lua {a} != Python {e}")
    print(f"Both solvers agree on {len(e)} qualifying groups, {len(db.asks)} priced items and all threshold counts.")
    print(e)


if __name__=="__main__":
    compare(sys.argv[1] if len(sys.argv)>1 else "lua")
