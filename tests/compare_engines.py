"""Cross-check the two independent solvers with the current disk cache and a Lua 5.1 interpreter."""
from pathlib import Path
import subprocess
import sys
import tempfile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from engine import Model, solve
from market import Feed,ROOT,read


def compare(executable,rank):
    feed=Feed(offline=True)
    m,cat=feed.load()
    cfg=read(ROOT/"settings.json")
    cfg.update(professions=[],known_recipe_ids=[],vendor_buys=True,vendor_offers={})
    db=Model(m,cat,cfg)
    # Deterministic fixtures exercise the timing-aware winners in both
    # solvers even when the desktop has no 0.5.3 cache. Never publish them.
    db.times={rid:500+250*(rid%5) for rid in db.recipes}
    db.stacks={k:20 for k in db.payouts}
    expected=solve(db,feed,maximum=5000,minimum=20000,preferred=30000,budget=20000000,rank=rank)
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
    src+=["local times={} for rid in pairs(G.recipes) do times[rid]=500+250*(rid%5) end",
          "local out=G.solve(books,sell,offers,{limit=5000,budget=20000000,minimum=20000,goal=30000,"+
          "hourly=50000,setup=120,stackSize=function() return 20 end,times=times,rank='"+rank+"'})",
          "for _,g in ipairs(out) do print(g.item,g.pick.n,g.pick.net,g.first.n,g.preferred and g.preferred.n or 0,g.pick.ms,g.pick.rate) end"]
    with tempfile.TemporaryDirectory() as folder:
        test=Path(folder)/"compare.lua"
        test.write_text("\n".join(src),encoding="utf8")
        actual=subprocess.check_output([executable,str(test)],cwd=ROOT,text=True)
    a=sorted([list(map(int,line.split())) for line in actual.splitlines()])
    e=sorted([[r['item'],r['runs'],r['profit'],r['first'],r['preferred'] or 0,r['duration_ms'],r['copper_per_hour']]
              for r in expected if r['profit']>=20000])
    if a!=e:
        raise ValueError(f"Lua {a} != Python {e}")
    if not e:
        raise ValueError("No timed winners in cache, comparison would be inconclusive.")
    print(f"{rank}: Both solvers agree on {len(e)} groups, {len(db.asks)} priced items, durations, hourly rates and threshold counts.")
    print(e)


if __name__=="__main__":
    for rank in ("fast", "best", "roi", "afk"):
        compare(sys.argv[1] if len(sys.argv)>1 else "lua",rank)
