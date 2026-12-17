"""Offline regression tests. No network, local game files or credentials required."""
import csv
import io
import itertools
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from build_catalog import sell_prices
import build_vendor_prices
from engine import Model, Supply, coins, money, solve
from market import Feed, check_market, check_book, dump, read
import package_addon
import probe
import profit
import reports

HOUSE = dict(key="us-2-111",region="us",grp=2,house=111,faction="alliance",snapshot=1000)


def rec(i,out,inputs,qty=1,prof="Tailoring",cat="Cloth"):
    return dict(id=i,name="Make "+str(out),prof=prof,item=out,qty=qty,r=inputs,cat=cat)


def setup(prices, payouts, recipes=(), offers=None, checks=None, **cfg):
    market = dict(t=1000,house=HOUSE.copy(),f=["ask","ask2","depth5","listed"],items=[])
    for k,levels in prices.items():
        amount = sum(n for _,n in levels)
        market["items"].append(dict(id=k,name="Item "+str(k),sell=payouts.get(k),
                                    o=[levels[0][0],None,amount,amount]))
    data = dict(items={str(k):dict(id=k,name="Item "+str(k),sell=price)
                       for k,price in payouts.items()}, recipes=list(recipes), vendor=offers or {})
    conf = dict(verification_hours=48,professions=[],known_recipe_ids=[],exclude_recipe_ids=[],
                vendor_buys=True,vendor_offers={})
    model = Model(market,data,{**conf,**cfg},checks,now=200000)
    for k,levels in prices.items():
        model.set_levels(k,levels)
    return model


def run(db, **opts):
    # These economic fixtures intentionally include sub-threshold margins.
    args=dict(maximum=1000,minimum=20000,preferred=30000,hourly=0,rank="best")
    return solve(db,Feed(offline=True),**{**args,**opts})


class Costs(unittest.TestCase):
    def test_money(self):
        for n in (0,1,100,9999,10000,1000000001):
            self.assertEqual(money(coins(n)),n)
        for s in ("", "-1g", "2.50g", "3", "abc", "2g1g"):
            with self.assertRaises(ValueError):
                money(s)

    def test_price_breaks(self):
        b = Supply([(4,3),(8,2),(9,5)])
        self.assertEqual([b.cost(n) for n in (1,3,4,5,10,11)], [4,12,20,28,73,None])
        self.assertEqual(b.tiers(4),[(4,3),(8,1)])

    def test_packs_vs_brute_force(self):
        levels=[(2,3),(5,5),(7,6),(12,2)]
        for size,price,q in itertools.product(range(1,9),range(1,31),range(1,41)):
            b=Supply(levels,(price,size))
            def quote(n):
                units=max(0,q-n*size)
                return (b.cost(units)+price*n,units,n*size)
            expected=min(quote(packs) for packs in range(q+1) if q-packs*size<=b.count)
            fill=b.quote(q)
            self.assertEqual((fill.cost,fill.auction,fill.npc),expected)

    def test_overview_counts_cheapest_once(self):
        db=setup({1:[(100,100)]},{1:103})
        db.asks[1]["depth5"]=3
        db.set_levels(1,None)
        self.assertEqual(db.supply[1].quote(3).cost,310)
        self.assertIsNone(db.supply[1].quote(4))
        self.assertTrue(db.supply[1].quote(3).approx)
        self.assertEqual(run(db)[0]["runs"],1)

    def test_alliance_only(self):
        m=dict(house=HOUSE.copy(),t=1000,items=[dict(id=1,o=[100,110,5,80])],
               f=["ask","ask2","depth5","listed"])
        check_market(m)
        for attr,bad in (("house",117),("grp",1),("region","eu"),("faction","neutral")):
            with self.assertRaises(ValueError):
                check_market({**m,"house":{**HOUSE,attr:bad}})

    def test_mismatched_depth_never_combined(self):
        book=dict(house=HOUSE,item={"id":1},bookT=1000,book=[[100,5,1]])
        self.assertEqual(check_book(book,1,1000,100),[(100,5)])
        for bad in (dict(bookT=999),dict(item={"id":2}),dict(book=[[90,3,2]]),
                    dict(book=[[100,1,1],[99,3,1]])):
            with self.assertRaises(ValueError):
                check_book({**book,**bad},1,1000,100)

    def test_cache_and_offline(self):
        with tempfile.TemporaryDirectory() as t, patch("market.get",return_value={"ok":True}) as get:
            f=Feed(Path(t))
            for _ in range(2):
                self.assertEqual(f.cached("demo","/",3600,lambda d:None),{"ok":True})
            self.assertEqual(get.call_count,1)
            with self.assertRaises(ValueError):
                Feed(Path(t),True).cached("missing","/",3600,lambda d:None)
            self.assertEqual(get.call_count,1)


class ReferenceData(unittest.TestCase):
    def test_vendor_catalog_preserves_zero_and_holds_conflicts(self):
        market = {"items":[dict(id=1, sell=0), dict(id=2, sell=200), dict(id=3, sell=None),
                           dict(id=4, sell=100, buy=500)]}
        catalog = {"items":{"2":dict(id=2, sell=201), "5":dict(id=5, sell=1)}}
        self.assertEqual(sell_prices(market, catalog), ({1:0, 4:100, 5:1}, {2}))
        for value in (-1, True, 1.25, "100"):
            with self.assertRaises(ValueError):
                sell_prices({"items":[dict(id=4, sell=value)]}, catalog)

    def test_numeric_bundle_is_build_bound_and_private(self):
        saved = """
        ["build"] = "71427",
        ["S:510"] = "9|190000|71427",
        ["S:511"] = "0|1000|71427",
        ["S:512"] = "44|190000|71428",
        ["S:513"] = "32|200001|71427",
        ["B:915"] = "99|10|190000|71427",
        ["S:514"] = "22|190000|71427", unexpected()
        ["S:0"] = "1|190000|71427",
        ["character"] = "Private",
        """
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"VendorPrices.lua"
            self.assertEqual(build_vendor_prices.export(saved,path,200000), (71427,{510:9,511:0}))
            original = path.read_bytes()
            for forbidden in (b"Private", b"190000", b"unexpected", b"915", b"514"):
                self.assertNotIn(forbidden, original)
            self.assertEqual(probe.vendor_bundle(71427,path), {510:9,511:0})
            self.assertFalse(probe.vendor_bundle(71428,path))
            build_vendor_prices.export(saved,path,200000)
            self.assertEqual(original, path.read_bytes())
            with self.assertRaises(ValueError):
                build_vendor_prices.export('["build"] = "71427",',path,200000)
            self.assertEqual(original,path.read_bytes())
            fresh = '["build"] = "71427",\n["S:510"] = "21|190000|71427",'
            self.assertEqual(build_vendor_prices.export(fresh,path,200000)[1], {510:21,511:0})
            self.assertEqual(build_vendor_prices.export(fresh.replace("71427","71428"),path,200000)[1], {510:21})

    def test_old_same_build_sells_survive_but_offers_expire(self):
        saved = '["build"] = "71427",\n["S:15"] = "5|1|71427",\n["B:17"] = "8|1|1|71427",'
        checks,offers = probe.parse(saved,200000,3600,keep_sells=True)
        self.assertEqual(checks["15"]["copper"], 5)
        self.assertFalse(offers)
        self.assertEqual(run(setup({15:[(2,3)]},{15:4},checks=checks))[0]["profit"],9)
        bundle = {"15":dict(copper=0,timestamp=0,source="bundled",build=71427)}
        self.assertEqual(run(setup({15:[(2,3)]},{15:4},checks=bundle)), [])

    def test_local_payout_wins_over_matching_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)/"WoWGoldProbe.lua"
            path.write_text('["build"] = "71427",\n["S:15"] = "0|1|71427",')
            with patch("probe.saved_file", return_value=path), patch("probe.vendor_bundle",return_value={15:10,16:55}):
                checks = probe.read_probe(dict(verification_hours=48))[0]
            self.assertEqual(checks["15"]["copper"],0)
            self.assertEqual(checks["16"]["source"],"bundled")

    def test_vendor_screen_gates_direct_and_crafted_outputs_only(self):
        ids = (1, 2, 3, 4, 5530)
        checks = {str(k): dict(copper=125, timestamp=199999, source="client", build=71427) for k in ids}
        text = """
        ["build"] = "71427",
        ["screenVersion"] = 1,
        ["V:1"] = "noline|125|0|190000|71427",
        ["V:2"] = "match|125|125|190000|71427",
        ["V:3"] = "mismatch|125|80|190000|71427",
        ["V:4"] = "match|125|125|190000|71427",
        ["X:4"] = "71427",
        ["V:5530"] = "match|125|125|190000|71427",
        """
        screen = probe.vendor_screen(text, 200000)
        db = setup({k: [(1, 10)] for k in ids}, {k: 125 for k in ids},
                   [rec(101, 2, [(1, 2)]), rec(102, 3, [(1, 2)])], checks=checks, vendor_screen=screen)
        results = run(db, minimum=1)
        self.assertEqual({(r["item"], r["recipe"]) for r in results}, {(2, 0), (2, 101)})
        self.assertTrue(all("sale untested" in reports.grade(r) for r in results))
        self.assertEqual(run(setup({5530: [(1, 10)]}, {5530: 125}, checks=checks), minimum=1), [])

    def test_wrong_build_or_bad_tooltip_evidence_never_unlocks_a_price(self):
        text = """
        ["build"] = "71427",
        ["screenVersion"] = 1,
        ["V:1"] = "match|125|125|190000|71428",
        ["V:2"] = "match|125|125|200001|71427",
        ["V:3"] = "match|125|124|190000|71427",
        ["V:4"] = "match|125|125|190000|71427", unexpected()
        ["V:5"] = "match|125|125|190000|71427",
        ["M:5"] = "125|190002|71427",
        """
        screen = probe.vendor_screen(text, 200000)
        self.assertEqual(list(screen), [5])
        self.assertEqual(screen[5]["status"], "sold")
        checks = {"5": dict(copper=126, timestamp=199999)}
        self.assertFalse(run(setup({5: [(1, 10)]}, {5: 125}, checks=checks, vendor_screen=screen), minimum=1))

    def test_vendor_export_excludes_account_data_and_rejects_missing_lines(self):
        text = """
        ["build"] = "71427",
        ["screenVersion"] = 1,
        ["private"] = "Not for export",
        ["S:5530"] = "125|1000|71427",
        ["V:5530"] = "noline|125|0|1000|71427",
        ["S:4358"] = "30|1000|71427",
        ["V:4358"] = "match|30|30|1000|71427",
        """
        export = probe.vendor_csv(text, {4358: "=test"}, 2000)
        self.assertNotIn("Not for export", export)
        rows = {r[0]: r for r in csv.reader(io.StringIO(export))}
        self.assertEqual(rows["5530"][2:7], ["No", "Merchant refused", "125", "", ""])
        self.assertEqual(rows["4358"][1:7], ["'=test", "Yes", "Tooltip agrees", "30", "30", "30"])
        held = probe.vendor_csv(text, {}, 2000, held_only=True)
        self.assertFalse(any(r[0]=="4358" for r in csv.reader(io.StringIO(held))))

    def test_output_ranges_from_saved_build(self):
        text = """
        ["build"] = "71427",
        ["Y:101"] = "201|2|4|71427",
        ["Y:102"] = "202|3|3|71000",
        ["Y:103"] = "203|0|2|71427",
        ["Y:104"] = "204|4|3|71427",
        ["Y:105"] = "205|1|1|71427", do_something()
        """
        self.assertEqual(probe.parse_yields(text), {"101":{"item":201,"min":2,"max":4}})

    def test_client_minima_flow_through_subcrafts_and_reports(self):
        observed = {"1":dict(item=2, min=2, max=5), "2":dict(item=3, min=1, max=4)}
        recipes = [rec(1,2,[(1,3)],2.5), rec(2,3,[(2,5)],4)]
        db = setup({1:[(10,500)]},{3:100},recipes,client_yields=observed)
        lot = run(db, item=3, qty=3)[0]
        self.assertEqual((lot["units"],lot["spent"],lot["profit"]), (3,240,60))
        self.assertEqual(lot["steps"][0]["crafts"], 8)
        self.assertIn("minimum yield", reports.grade(lot))
        self.assertIn("1–4 per run (client)", reports.lot_html(lot,"Test",10))
        observed["1"]["item"] = 999
        self.assertEqual(run(setup({1:[(10,500)]},{3:100},recipes,client_yields=observed)), [])

    def test_public_quantity_is_estimated_and_dispute_labeled(self):
        db = setup({1:[(5,100)]}, {2:100}, [rec(2442,2,[(1,2)],4)])
        lot = run(db, item=2, qty=3)[0]
        self.assertEqual(lot["units"], 12)
        self.assertIn("disputed yield", reports.grade(lot))
        self.assertNotIn("2442", profit.settings()["recipe_yields"])

    def test_conflicting_client_payout_is_labeled(self):
        db = setup({1936:[(1,5)]},{1936:1113})
        self.assertEqual(run(db), [])
        db = setup({1936:[(1,5)]},{1936:1113},checks={"1936":dict(copper=1291,timestamp=199999)})
        lot = run(db)[0]
        self.assertEqual(lot["sell"], 1291)
        self.assertIn("payout conflict", reports.grade(lot))


class Batches(unittest.TestCase):
    def test_volume_profit_no_cut_and_fixed_cost(self):
        db=setup({1:[(90,300),(100,200),(210,100)]},{1:200})
        r=run(db,expenses=100)[0]
        self.assertEqual((r["runs"],r["spent"],r["profit"]),(500,47100,52900))
        self.assertEqual((r["first"],r["preferred"]),(183,274))
        self.assertEqual(r["preferred_lot"]["profit"],30040)
        self.assertEqual(run(db,budget=9100,expenses=100)[0]["runs"],100)
        self.assertEqual(run(db,maximum=50)[0]["profit"],5500)

    def test_named_item_can_return_a_loss(self):
        db=setup({1:[(250,5)]},{1:200})
        self.assertEqual(run(db),[])
        self.assertEqual(run(db,item=1,qty=2)[0]["profit"],-100)
        self.assertEqual(run(db,item=1,qty=6),[])

    def test_direct_never_uses_shop_as_source(self):
        db=setup({1:[(200,4)]},{1:250},offers={"1":2})
        self.assertEqual(run(db)[0]["profit"],200)
        self.assertEqual(run(db)[0]["inputs"][0]["npc"],0)

    def test_nested_crafts_and_vendor(self):
        db=setup({1:[(50,200)],2:[(200,20)]},{3:900},
                 [rec(1,2,[(1,4)],2),rec(2,3,[(2,3),(4,1)],2)],offers={"4":10})
        r=run(db,item=3,qty=3)[0]
        self.assertEqual(r["units"],6)
        self.assertEqual([s["crafts"] for s in r["steps"]],[5,3])
        self.assertEqual((r["spent"],r["profit"]),(1030,4370))
        self.assertEqual(r["inputs"][1]["npc"],3)
        self.assertEqual(run(db,item=3,qty=3,budget=1029),[])

    def test_aggregate_shared_depth_and_remainder(self):
        db=setup({1:[(100,1),(350,5)]},{5:1000},[
            rec(1,2,[(1,1)],2),rec(2,3,[(2,1)]),rec(3,4,[(2,1)]),
            rec(4,5,[(1,1),(3,1),(4,1)])])
        r=run(db,item=5,qty=1)[0]
        self.assertEqual(r["spent"],450)
        self.assertEqual(r["inputs"][0]["need"],2)
        self.assertEqual(r["steps"][0]["crafts"],1)

    def test_alternative_routes_minimum_and_best(self):
        db=setup({1:[(20,1)],2:[(60,100)]},{3:100},[
            rec(1,2,[(1,1)]),rec(2,3,[(2,1)])])
        r=run(db,item=3,minimum=65,preferred=90)[0]
        self.assertEqual((r["runs"],r["profit"]),(100,4000))
        self.assertEqual(r["minimum_lot"]["runs"],1)
        self.assertEqual(r["preferred_lot"]["runs"],3)

    def test_cycle_and_gaps(self):
        db=setup({1:[(200,10)]},{2:800,3:500},[
            rec(1,2,[(1,1)]),rec(2,1,[(2,1)]),rec(3,3,[(10,1)])])
        self.assertEqual(len(run(db)),1)
        self.assertEqual(run(db,item=3),[])

    def test_profession_recipe_filters(self):
        recipes=[rec(1,3,[(1,1)]),rec(2,4,[(1,1)],prof="Mining"),
                 rec(3,5,[(1,1)],cat="SEASON OF DISCOVERY"),
                 rec(4,6,[(1,0)]),rec(5,7,[(1,2)],2.5),rec(6,8,[(1,2)],cat="Lesser Transmutations")]
        db=setup({1:[(30,5)]},{k:300 for k in range(3,9)},recipes,known_recipe_ids=[1])
        self.assertEqual([r["recipe"] for r in run(db)],[1])
        self.assertEqual(run(db,prof="Mining"),[])
        self.assertEqual(db.reasons["missing or uncertain amounts"],2)

    def test_held_payout_and_expiry(self):
        data={273131:[(3000,10)]}
        prices={273131:25000}
        self.assertEqual(run(setup(data,prices)),[])
        for ts,p,n in ((199999,5000,1),(199999,0,0),(1,5000,0)):
            db=setup(data,prices,checks={"273131":{"copper":p,"timestamp":ts}})
            self.assertEqual(len(run(db,verified=True)),n)
        self.assertEqual(run(setup({1:[(2,3)]},{1:4}),verified=True),[])


class HourlyFilters(unittest.TestCase):
    def ranked(self,db,**kw):
        params=dict(maximum=50000,budget=600000,minimum=20000,preferred=30000)
        return solve(db,Feed(offline=True),**{**params,**kw})

    def test_production_settings_and_migration(self):
        args=profit.arguments(["scan"])
        opts=profit.options(args,profit.settings())
        self.assertEqual((opts["minimum"],opts["preferred"],opts["hourly"],opts["budget"]),
                         (20000,30000,50000,600000))
        self.assertEqual((opts["maximum"],opts["setup_seconds"],opts["rank"]),(50000,120,"fast"))
        for flag,val in (("--min-profit","1g99s99c"),("--min-hourly","4g99s99c"),("--setup-seconds","0")):
            with self.assertRaises(ValueError):
                profit.options(profit.arguments(["scan",flag,val]),profit.settings())

    def test_rate_and_net_are_independent_inclusive_requirements(self):
        def sim(cost,ms):
            return self.ranked(setup({1:[(cost,1)]},{2:20100},[rec(99,2,[(1,1)])],
                                     cast_times={99:dict(item=2,ms=ms)}))
        exact=sim(100,1318000)[0]
        self.assertEqual((exact["profit"],exact["duration_ms"],exact["copper_per_hour"]),(20000,1440000,50000))
        self.assertIsNone(exact["preferred_lot"])
        self.assertFalse(sim(100,1318001))
        self.assertFalse(sim(101,1))
        self.assertFalse(self.ranked(setup({1:[(40,10)]},{1:80})))

    def test_volume_rate_tail_and_roi(self):
        db=setup({1:[(50,20000)]},{1:52},stack_sizes={1:200})
        big=self.ranked(db)[0]
        self.assertEqual((big["runs"],big["spent"],big["profit"],big["first"]),(12000,600000,24000,10000))
        self.assertEqual(big["duration_ms"],240000)
        self.assertEqual(self.ranked(db,maximum=5000),[])
        self.assertEqual(self.ranked(db,budget=499999),[])
        self.assertEqual(self.ranked(db,rank="afk"),[])
        db=setup({1:[(300,100),(499,500)]},{1:500})
        self.assertEqual(self.ranked(db)[0]["runs"],100)
        self.assertEqual(self.ranked(db,rank="roi")[0]["runs"],100)
        best=self.ranked(db,rank="best")[0]
        self.assertEqual((best["runs"],best["profit"]),(266,20166))
        self.assertGreaterEqual(best["copper_per_hour"],50000)
        self.assertEqual(self.ranked(db,hourly=120000),[])

    def test_all_steps_and_dynamite(self):
        db=setup({2835:[(6,1000)],2589:[(24,1000)]},{4358:30},
                 [rec(2413,4357,[(2835,1)]),rec(2414,4358,[(4357,1),(2589,1)],2)],
                 cast_times={2413:dict(item=4357,ms=5125),2414:dict(item=4358,ms=5125)},
                 stack_sizes={4358:20},stale_minutes=120)
        self.assertEqual(self.ranked(db),[])
        lot=self.ranked(db,item=4358,qty=1000)[0]
        self.assertEqual((lot["profit"],lot["craft_ms"],lot["duration_ms"],lot["copper_per_hour"]),
                         (30000,10250000,10570000,10217))
        self.assertFalse(lot["qualifies"])
        db.times.pop(2413)
        unknown=self.ranked(db,item=4358,qty=1000)[0]
        self.assertIsNone(unknown["copper_per_hour"])
        self.assertFalse(unknown["qualifies"])
        self.assertNotIn("item=4358,",probe.watchlist(db,[dict(lot,minimum_lot=None,preferred_lot=None)],20000)[0])

    def test_buy_instead_of_craft_when_faster(self):
        db=setup({1:[(1,120)],2:[(100,90)]},{3:1000},[rec(1,2,[(1,1)],2),rec(2,3,[(2,3)])],
                 cast_times={1:dict(item=2,ms=120000),2:dict(item=3,ms=1000)})
        lot=self.ranked(db)[0]
        self.assertEqual([s["id"] for s in lot["steps"]],[2])
        self.assertEqual((lot["runs"],lot["craft_ms"]),(30,30000))
        db.times.pop(1)
        self.assertEqual(self.ranked(db)[0]["craft_ms"],30000)

    def test_build_scoped_times_and_stack_records(self):
        text = """
        ["build"] = "71427",
        ["T:2413"] = "4357|3918|5125|71427",
        ["T:2414"] = "4358|3919|5125|71426",
        ["T:12"] = "112|113|0|71427",
        ["T:13"] = "113|114|1|71427",unexpected()
        ["K:4358"] = "20|71427",
        ["K:4357"] = "20|71426",
        """
        times,stacks=probe.parse_times(text)
        self.assertEqual(times,{2413:dict(item=4357,spell=3918,ms=5125)})
        self.assertEqual(stacks,{4358:20})
        self.assertFalse(self.ranked(setup({1:[(5,100)]},{3:500},[rec(2413,3,[(1,1)])],cast_times=times)))


class Integration(unittest.TestCase):
    def test_mac_location_and_override(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {}, clear=True), \
             patch.object(probe.sys, "platform", "darwin"), patch.object(Path, "home", return_value=Path(tmp)):
            # Simulate a Mac without relying on the host's filesystem layout.
            base = Path(tmp) / "Applications"
            game = base / "World of Warcraft" / "_forever_"
            with patch.object(Path, "is_dir", return_value=False):
                self.assertEqual(probe.game_folder(), Path("/Applications/World of Warcraft/_forever_"))
            (game / "Interface" / "AddOns").mkdir(parents=True)
            with patch.object(Path, "is_dir", lambda p: p == game / "Interface" / "AddOns"):
                self.assertEqual(probe.game_folder(), game)
            os.environ["WOWGOLD_GAME"] = str(game)
            self.assertEqual(probe.install(probe.game_folder()), game / "Interface" / "AddOns" / "WoWGoldProbe")
            self.assertTrue((game / "Interface" / "AddOns" / "WoWGoldProbe" / "WoWGoldProbe.toc").is_file())
            saved = game / "WTF" / "Account" / "Example" / "SavedVariables" / "WoWGoldProbe.lua"
            saved.parent.mkdir(parents=True)
            saved.touch()
            self.assertEqual(probe.saved_file(probe.game_folder()), saved)
            os.environ["WOWGOLD_GAME"] = str(Path(tmp) / "External Volume" / "_forever_")
            self.assertEqual(probe.game_folder(), Path(os.environ["WOWGOLD_GAME"]))

    def test_packaged_addon_matches_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            built = Path(tmp) / "test.zip"
            package_addon.package(destination=built)
            with zipfile.ZipFile(built) as current, zipfile.ZipFile(package_addon.ARCHIVE) as published:
                self.assertEqual(set(current.namelist()), set(published.namelist()))
                self.assertIn("WoWGoldProbe/WoWGoldProbe.toc", current.namelist())
                for name in current.namelist():
                    self.assertEqual(current.read(name), published.read(name), name)

    def test_plan_is_numeric_and_exports_preferred_lot(self):
        db=setup({1:[(5,200)]},{2:40},[rec(100,2,[(1,2)])],stale_minutes=120)
        rows=run(db,minimum=60,preferred=90)
        db.names[2]='untrusted input'
        data,count=probe.watchlist(db,rows,60)
        self.assertIn("item=2, units=3, sell=40, spent=30",data)
        self.assertIn("inputs={{1,6,0,30}}",data)
        self.assertIn("steps={{2,3}}",data)
        self.assertNotIn("untrusted",data)
        self.assertGreaterEqual(count,2)
        self.assertNotIn("item=2,",probe.watchlist(db,rows,500000)[0])

    def test_activity_is_sorted_and_numeric(self):
        lua = """["L:2"] = "merchant_cash|0|0|1200|100000|2",
        ["L:1"] = "auction_cash|0|0|-1000|90000|1",
        ["L:3"] = "sale_match|837|1|1200|100000|3",
        ["L:4"] = "crafted|837|1|0|100000|4006",
        ["L:5"] = "arbitrary|837|1|0|100000|5",
        """
        events = probe.activity(lua)
        self.assertEqual([x[2] for x in events],["auction_cash","merchant_cash","sale_match"])
        self.assertEqual(events[0][-1],-1000)
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/"activity.csv"
            probe.save_activity(events,path)
            self.assertEqual(len(path.read_text().splitlines()),4)

    def test_probe_parses_data_only(self):
        lua='''WoWGoldProbeDB = {
        ["build"] = "71234",
        ["S:21151"] = "50|199999|71234",
        ["B:1179"] = "125|5|199999|71234",
        ["B:111"] = "1|0|199999|71234",
        ["S:111"] = "999|199999|71235",
        ["S:222"] = "200|12|71234",
        ["S:333"] = "7|200002|71234",
        ["S:444"] = "1|199999|71234", do_something()
        }'''
        checked,offers=probe.parse(lua,200000,3600)
        self.assertEqual(list(checked),["21151"])
        self.assertEqual(offers,{"1179":{"price":125,"pack":5}})

    def test_probe_opt_in_copy_in_temp_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            game=Path(temp)/"_forever_"
            (game/"Interface"/"AddOns").mkdir(parents=True)
            p=probe.install(game)
            self.assertTrue((p/"Probe.lua").exists())
            with self.assertRaises(ValueError):
                probe.install(game)
            sample=Path(temp)/"Watchlist.lua"
            sample.write_text(probe.MARK+"\n-- test")
            probe.sync(game,sample)
            self.assertEqual((p/"Watchlist.lua").read_text(),sample.read_text())
            (p/"Watchlist.lua").write_text("not ours")
            with self.assertRaises(ValueError):
                probe.sync(game)

    def test_args_and_defaults(self):
        self.assertEqual(profit.arguments([]).cmd,"scan")
        cfg=profit.settings()
        args=profit.arguments(["item","123","--qty","55","--budget","2g","--mode","direct"])
        self.assertEqual(profit.options(args,cfg)["budget"],20000)
        with self.assertRaises(ValueError):
            profit.options(profit.arguments(["scan","--max-batch","-1"]),cfg)

    def test_safe_exports(self):
        model=setup({1:[(10,4)]},{1:100})
        model.names[1]="=unsafe <script>"
        rows=run(model,minimum=5,preferred=8)
        info=dict(when="time",market="Alliance",options=dict(minimum=5,preferred=8,
            maximum=1000,mode="all",prof=None,verified=False,budget=None),
            warnings=[],truncated=[],holds=[],items=1,recipes=0,books=1,checked=0,stale=False)
        page=reports.dashboard(info,rows)
        self.assertIn("&lt;script&gt;",page)
        self.assertNotIn("=unsafe <script>",page)
        csvrows=list(csv.reader(io.StringIO(reports.csv_text(info,rows))))
        self.assertEqual(csvrows[1][3],"'=unsafe <script>")


if __name__=="__main__":
    unittest.main()
