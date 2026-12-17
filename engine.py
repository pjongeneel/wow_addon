"""Cost a single direct or crafted lot. All money is integer copper."""
from __future__ import annotations

from bisect import bisect_right
from collections import Counter, defaultdict
from dataclasses import dataclass
from fractions import Fraction
from itertools import islice
import re
import time

from market import positive

# Conflicting or outdated vendor data. Require fresh in-client evidence.
HOLD = {
    **{n: "Reported December dungeon drop repricing" for n in
       (273125, 273127, 273128, 273129, 273130, 273131)},
    **{n: "Public and client payouts disagreed in build 71427" for n in
       (1936, 1951, 10623, 16692, 16697, 263936, 273916)},
    18340: "Eidolon Talisman vendor prices disagree",
    279271: "Felblood Soul Bag vendor prices disagree",
}
LIMITED = {"mooncloth", "cured rugged hide", "refined deeprock salt",
           "arcanite bar", "legionite bar"}


def money(value):
    if type(value) is int and value >= 0:
        return value
    s = str(value).strip().lower().replace(" ", "")
    if not re.fullmatch(r"(?:(\d+)g)?(?:(\d+)s)?(?:(\d+)c)?", s) or not s:
        raise ValueError(f"Use whole amounts with units, e.g. 3g or 2g50s. Got {value!r}")
    return sum(int(n)*{"g":10000, "s":100, "c":1}[u]
               for n,u in re.findall(r"(\d+)([gsc])", s))


def coins(value):
    g, rest = divmod(abs(value), 10000)
    s, c = divmod(rest, 100)
    return ("-" if value < 0 else "") + (
        f"{g}g{s:02d}s{c:02d}c" if g else f"{s}s{c:02d}c" if s else f"{c}c")


@dataclass(frozen=True)
class Fill:
    cost: int
    auction: int
    npc: int
    approx: bool


class Supply:
    """A finite increasing book and optional vendor packs (total price, units)."""
    def __init__(self, levels, offer=None, approx_after=None):
        self.prices, self.ends, self.spends = [], [0], [0]
        for p, q in levels:
            if not positive(p) or not positive(q) or self.prices and p < self.prices[-1]:
                raise ValueError("Expected ascending positive price and quantity pairs")
            self.prices.append(p)
            self.ends.append(self.ends[-1]+q)
            self.spends.append(self.spends[-1]+p*q)
        self.offer, self.approx_after = offer, approx_after
        self.count = self.ends[-1]
        if offer:
            price, size = offer
            if not positive(price) or not positive(size):
                raise ValueError("Vendor pack must have a positive price and size")
            self.cheaper = sum(q for p,q in levels if p*size < price)

    def cost(self, units):
        if units > self.count:
            return None
        i = bisect_right(self.ends, units)-1
        if self.ends[i] == units:
            return self.spends[i]
        return self.spends[i]+(units-self.ends[i])*self.prices[i]

    def quote(self, units):
        if not self.offer:
            if units > self.count:
                return None
            used, bought, bill = units, 0, self.cost(units)
        else:
            # The convex AH cost switches slope at the vendor unit price.
            # Only the pack choices on either side of this point can minimize cost.
            price, size = self.offer
            ideal = max(0, units-self.cheaper)
            best = None
            for packs in {ideal//size, (ideal+size-1)//size}:
                used = max(0, units-packs*size)
                part = self.cost(used)
                if part is not None:
                    candidate = (part+packs*price, used, packs*size)
                    if best is None or candidate < best:
                        best = candidate
            bill, used, bought = best
        return Fill(bill, used, bought, self.approx_after is not None and used > self.approx_after)

    def tiers(self, units):
        return [(p, min(units, end)-start)
                for p,start,end in zip(self.prices, self.ends, self.ends[1:]) if units>start]


@dataclass(frozen=True)
class Recipe:
    id: int
    name: str
    prof: str
    output: int
    qty: int
    parts: tuple
    maximum: int | None = None
    source: str = "catalog"


@dataclass(frozen=True)
class Route:
    item: int
    steps: tuple = ()  # parent before children, one way to make each intermediate

    @property
    def yield_per(self):
        return self.steps[0].qty if self.steps else 1

    def bill(self, runs, relaxed=False):
        needs = Counter({self.item: runs*self.yield_per})
        work = {}
        for step in self.steps:
            units = needs.pop(step.output)
            crafts = Fraction(units, step.qty) if relaxed else (units+step.qty-1)//step.qty
            work[step.id] = crafts
            for i,n in step.parts:
                needs[i] += crafts*n
        return needs, work


def topological(root, chosen):
    seen, active, order = set(), set(), []
    def visit(item):
        if item in active:
            raise ValueError("Cycle")
        if item not in chosen or item in seen:
            return
        active.add(item)
        step = chosen[item]
        for k,_ in step.parts:
            visit(k)
        active.remove(item)
        seen.add(item)
        order.append(step)
    visit(root)
    return tuple(reversed(order))


def lot_time(units, stack, direct, setup_seconds, craft_ms):
    """Total time includes one trip, vendor stacks and individual AH buys."""
    stacks = (units + stack - 1) // stack
    return 1000 * (setup_seconds + 2 * stacks + (3 * units if direct and stack == 1 else 0)) + craft_ms


def score(gain, cost, elapsed, rank):
    if rank == "fast":
        return (Fraction(gain, elapsed), gain)
    if rank == "roi":
        return (Fraction(gain, max(1, cost)), gain)
    return (gain, -elapsed)


class Model:
    def __init__(self, m, catalog, cfg, checks=None, now=None, *, include_uncertain=False):
        self.stamp = m["t"]
        self.times = {}
        self.stacks = cfg.get("stack_sizes", {})
        self.cfg = cfg
        self.names, self.payouts, self.holds = {}, {}, {}
        self.checked, self.conflicts, self.bundled = set(), set(), set()
        self.asks, self.offers, self.supply, self.depth = {}, {}, {}, {}
        self.reasons = Counter()
        self.recipes, self.makers = {}, defaultdict(list)
        self.truncated = set()
        now = time.time() if now is None else now
        for it in list(catalog["items"].values())+m["items"]:
            k = it["id"]
            self.names[k] = it.get("name") or f"Item #{k}"
            if type(it.get("sell")) is int and it["sell"] >= 0:
                if k in self.payouts and self.payouts[k] != it["sell"]:
                    self.holds[k] = "Public NPC prices disagree"
                self.payouts[k] = it["sell"]
        public = self.payouts
        self.payouts = {k: p for k, p in public.items() if p > 0}
        for k,why in HOLD.items():
            if k in self.names:
                self.holds[k] = why
        for s,rec in (checks or {}).items():
            k = int(s)
            if k not in self.names:
                continue
            build_scoped = rec.get("source") in ("client","bundled") and positive(rec.get("build"))
            if rec["timestamp"] > now or (not build_scoped and now-rec["timestamp"] > cfg["verification_hours"]*3600):
                self.holds[k] = "Local price expired"
                continue
            self.holds.pop(k, None)
            price = rec["copper"]
            if k in public and price != public[k]:
                self.conflicts.add(k)
            if price == 0:
                self.holds[k] = "Client reports no vendor payout"
                self.payouts.pop(k, None)
            elif positive(price):
                if rec.get("source")=="bundled":
                    self.bundled.add(k)
                self.checked.add(k)
                self.payouts[k] = price
            else:
                raise ValueError("Invalid local price")
        # Apply after public, bundled, client and manual prices have merged.
        # Remove payouts only. These IDs can still be bought as ingredients.
        self.evidence = {}
        screen = cfg.get("vendor_screen")
        for k in list(self.payouts):
            if k == 5530:
                reason = "Blinding Powder was refused by merchants"
            elif screen is None:
                continue
            else:
                row = screen.get(k, {})
                status = row.get("status")
                if status in ("match", "sold") and row.get("raw") == row.get("tooltip") == self.payouts[k] and k in self.checked:
                    self.evidence[k] = status
                    continue
                reason = {"blocked": "Blocked in WoWGold", "noline": "No tooltip sell price",
                          "mismatch": "Tooltip and item prices differ", "zero": "Zero sell price"}.get(
                              status, "No matching tooltip check for this price")
            self.holds[k] = reason
            self.checked.discard(k)
            self.payouts.pop(k)
        if cfg["vendor_buys"]:
            # Only the explicit vendor list qualifies. An item's 'buy' field
            # often exists even where no merchant stocks that item.
            self.offers = {int(k):(p,1) for k,p in catalog["vendor"].items() if positive(p)}
            for key, offer in cfg["vendor_offers"].items():
                if offer is None:
                    self.offers.pop(int(key), None)
                else:
                    self.offers[int(key)] = (money(offer["price"]),offer["pack"])
        for it in m["items"]:
            o = dict(zip(m["f"],it["o"]))
            if not positive(o["ask"]) or not positive(o["listed"]):
                continue
            k = it["id"]
            self.asks[k] = o
            self.set_levels(k, None)
        for k,offer in self.offers.items():
            if k not in self.supply:
                self.supply[k] = Supply([],offer)
        include = set(cfg["known_recipe_ids"])
        excluded = set(cfg["exclude_recipe_ids"])
        profs = {p.casefold() for p in cfg["professions"]}
        for x in catalog["recipes"]:
            cat = (x["cat"] or "").casefold()
            key = str(x["id"])
            observed = cfg.get("client_yields", {}).get(key)
            if observed and observed["item"] != x["item"]:
                observed = None
            uncertain = not positive(x["qty"]) and not observed and key not in cfg.get("recipe_yields", {})
            gated = include_uncertain and type(x["qty"]) is float and x["qty"] > 0
            if "season of discovery" in cat:
                self.reasons["other game mode"] += 1
            elif not positive(x["item"]) or (uncertain and not gated) or not x["r"] or any(
                    not positive(k) or not positive(q) for k,q in x["r"]):
                self.reasons["missing or uncertain amounts"] += 1
            elif ("transmut" in cat or x["name"].casefold().startswith("transmute")
                  or x["name"].casefold() in LIMITED):
                self.reasons["limited production"] += 1
            elif ((include and x["id"] not in include) or x["id"] in excluded
                  or (profs and x["prof"].casefold() not in profs)):
                self.reasons["user filters"] += 1
            else:
                qty, high, source = x["qty"], None, "catalog"
                if observed:
                    qty, high, source = observed["min"], observed["max"], "client"
                    if not positive(qty) or not positive(high) or high < qty:
                        raise ValueError("Invalid client output range")
                elif key in cfg.get("recipe_yields", {}):
                    qty, source = cfg["recipe_yields"][key], "manual"
                    if not positive(qty):
                        raise ValueError("Use a positive integer for recipe output count")
                elif uncertain:
                    qty = 0  # Disabled in Lua until a learned schematic supplies a range.
                elif x["id"] == 2442:
                    source = "disputed catalog"
                r = Recipe(x["id"], x["name"], x["prof"], x["item"], qty,
                           tuple(map(tuple,x["r"])), high, source)
                timing = cfg.get("cast_times", {}).get(r.id)
                if timing and timing["item"] == r.output and positive(timing["ms"]):
                    self.times[r.id] = timing["ms"]
                self.recipes[r.id] = r
                self.makers[r.output].append(r)

    def set_levels(self, k, levels):
        o = self.asks[k]
        if levels is None:
            # Never assume every listed unit costs the minimum. Only one
            # at ask, then price the reported near-ask quantity at its ceiling.
            n = min(o["listed"], o.get("depth5") or 1)
            levels = [(o["ask"],1)]
            if n>1:
                levels.append(((105*o["ask"]+99)//100, n-1))
            self.depth[k] = "overview"
            curve = Supply(levels,self.offers.get(k),1)
        else:
            self.depth[k] = "levels"
            curve = Supply(levels,self.offers.get(k))
        self.supply[k] = curve

    def resolve(self, value):
        if value.isdecimal() and int(value) in self.names:
            return int(value)
        matches = [k for k,n in self.names.items() if n.casefold()==value.casefold()]
        if len(matches)==1:
            return matches[0]
        names = [f"{i} {n}" for i,n in self.names.items() if value.casefold() in n.casefold()]
        raise ValueError("Use an exact item name or ID. Matches: "+(", ".join(names[:12]) or "none"))

    def _routes(self, root):
        # Make or buy each intermediate as a whole. A single decision per
        # item ensures a shared ingredient can never spend cheap depth twice.
        def expand(chosen, bought, pending):
            if not pending:
                try:
                    order = topological(root.output,chosen)
                except ValueError:
                    return
                yield Route(root.output,order)
                return
            i = min(pending)
            left = pending-{i}
            if i in self.supply:
                yield from expand(chosen, bought|{i}, left)
            if len(chosen) >= 8:
                if i in self.makers:
                    self.truncated.add(root.id)
                return
            for step in self.makers.get(i,()):
                if step.prof!=root.prof:
                    continue
                new = {k for k,_ in step.parts} - chosen.keys() - bought - {i}
                yield from expand({**chosen, i:step},bought,left|new)
        yield from expand({root.output:root},set(),{k for k,_ in root.parts if k!=root.output})

    def candidates(self, mode="all", item=None, prof=None, verified=False):
        def valid(k):
            return (k in self.payouts and k not in self.holds and
                    (not verified or k in self.checked) and (item is None or item==k))
        if mode!="craft" and not prof:
            for k,o in self.asks.items():
                if valid(k) and (item or self.payouts[k]>o["ask"]):
                    yield Route(k)
        if mode!="direct":
            for step in self.recipes.values():
                if not valid(step.output) or (prof and prof.casefold()!=step.prof.casefold()):
                    continue
                for num,route in enumerate(islice(self._routes(step),65)):
                    if num==64:
                        self.truncated.add(step.id)
                        break
                    yield route

    def optimistic(self, route, maximum):
        """Upper bound for screening only. Fractional subcrafts, no price impact."""
        basket,_ = route.bill(1, relaxed=True)
        margin = self.payouts[route.item]*route.yield_per
        limit = maximum
        for k,n in basket.items():
            o = self.asks.get(k)
            options = [o["ask"]] if o else []
            if route.steps and k in self.offers:
                options.append(Fraction(*self.offers[k]))
            elif o:
                limit = min(limit, int(o["listed"]//n))
            if not options:
                return 0
            margin -= min(options)*n
        return int(margin*limit)

    def shortlist(self, routes, maximum, specific=False):
        ranked = []
        for route in routes:
            potential = self.optimistic(route,maximum)
            if not specific and potential<=0:
                continue
            needs,_ = route.bill(1,relaxed=True)
            # Prioritize requests with a chance of large profits inside depth5.
            visible = min([maximum]+[
                int((self.asks[k].get("depth5") or 1)//n)
                for k,n in needs.items() if k in self.asks and
                (not route.steps or k not in self.offers)])
            possible = min([maximum]+[int(self.asks[k]["listed"]//n) for k,n in needs.items()
                           if k in self.asks and (not route.steps or k not in self.offers)])
            score = potential * (visible+1) / (possible+1)
            ranked.append((score,route,needs))
        ranked.sort(key=lambda row:-row[0])
        return ranked

    def enrich(self, ranked, feed, requests):
        seen = set()
        for _,route,needs in ranked:
            for k in sorted(needs):
                if k in seen or k not in self.asks:
                    continue
                o = self.asks[k]
                if route.steps and k in self.offers and self.offers[k][1]==1 and self.offers[k][0]<=o["ask"]:
                    continue
                seen.add(k)
                levels = feed.book(k, self.stamp, o["ask"], requests if len(seen)<=requests else 0)
                if levels:
                    self.set_levels(k, levels)

    def evaluate(self, route, maximum, budget, expenses, minimum, preferred, qty=None,
                 *, hourly=50000, setup_seconds=120, rank="fast", diagnostic=False):
        """Compare all affordable integer batches before choosing a winning lot."""
        k = route.item
        payout = self.payouts[k]
        best, first, target, best_score = None, None, None, None
        direct = self.supply[k] if not route.steps else None
        stack = self.stacks.get(k, 1)
        timed = all(step.id in self.times for step in route.steps)
        if hourly and not timed and not diagnostic:
            return None
        if direct and direct.offer:
            direct = Supply(list(zip(direct.prices,[b-a for a,b in zip(direct.ends,direct.ends[1:])])),
                            approx_after=direct.approx_after)
        for runs in ([qty] if qty is not None else range(1,maximum+1)):
            needs, work = route.bill(runs)
            fills = {}
            spend = expenses
            for i,n in needs.items():
                offer = direct if direct else self.supply[i]
                f = offer.quote(n)
                if f is None:
                    break
                fills[i] = f
                spend += f.cost
            if len(fills) != len(needs) or (budget is not None and spend > budget):
                break
            units = runs * route.yield_per
            proceeds = payout * units
            gain = proceeds - spend
            craft_ms = sum(self.times.get(rid, 0)*count for rid,count in work.items())
            elapsed = lot_time(units, stack, direct is not None, setup_seconds, craft_ms)
            qualifies = gain >= minimum and (not hourly or timed and gain*3600000 >= hourly*elapsed)
            if qualifies:
                if qty is None and first is None:
                    first = runs
                if qty is None and gain>=preferred and target is None:
                    target = runs
            if qualifies or diagnostic or not hourly:
                # A diagnostic query can show a rejected lot but never displace
                # a qualifying alternative. Scans only publish qualifying lots.
                key = (qualifies, score(gain, spend, elapsed, rank))
                if best is None or key > best_score:
                    best_score = key
                    best = (gain, runs, spend, proceeds, needs, work, fills,
                            elapsed if timed else None, craft_ms if timed else None, qualifies)
            if direct and not qty and runs < direct.count and direct.prices[
                    bisect_right(direct.ends,runs)-1] >= payout:
                break
        return self.describe(route,best,first,target,expenses)

    def describe(self, route, best, first, target, expenses):
        if best is None:
            return None
        gain, runs, spend, proceeds, needs, work, fills, elapsed, craft_ms, qualifies = best
        k = route.item
        steps = [{"id":s.id, "name":s.name, "crafts":work[s.id], "output":s.qty*work[s.id],
                  "cast_ms":self.times.get(s.id), "minimum_per_run":s.qty, "maximum_per_run":s.maximum, "source":s.source}
                 for s in reversed(route.steps)]
        lines = []
        for i,f in sorted(fills.items()):
            curve = self.supply[i]
            lines.append(dict(id=i, name=self.names.get(i, f"Item #{i}"), need=needs[i],
                              auction=f.auction, npc=f.npc, cost=f.cost, approx=f.approx,
                              tiers=curve.tiers(f.auction), offer=curve.offer if f.npc else None))
        return dict(item=k, name=self.names[k], profession=route.steps[0].prof if steps else "Direct",
                    recipe=route.steps[0].id if steps else 0, runs=runs, units=runs*route.yield_per,
                    sell=self.payouts[k], spent=spend, payout=proceeds, profit=gain,
                    duration_ms=elapsed,craft_ms=craft_ms,qualifies=qualifies,
                    copper_per_hour=gain*3600000//elapsed if elapsed else None,
                    expenses=expenses, first=first, preferred=target, checked=k in self.checked,
                    conflict=k in self.conflicts, bundled=k in self.bundled, evidence=self.evidence.get(k),
                    approx=any(f.approx for f in fills.values()), steps=steps, inputs=lines)


def solve(model, feed, *, maximum, minimum, preferred, budget=None, expenses=0,
          mode="all", item=None, prof=None, verified=False, requests=0, qty=None,
          hourly=50000, setup_seconds=120, rank="fast"):
    if rank not in ("fast","best","roi","afk") or setup_seconds<1 or hourly<0:
        raise ValueError("Invalid time settings")
    if rank=="afk" and mode=="direct":
        raise ValueError("AFK ranking only considers crafts")
    routes = model.candidates("craft" if rank=="afk" else mode,item,prof,verified)
    def eligible_routes():
        for route in routes:
            if hourly and item is None:
                if model.optimistic(route, maximum)<minimum:
                    continue
                if any(step.id not in model.times for step in route.steps):
                    model.reasons["missing craft time"]+=1
                    continue
            yield route
    ranked = model.shortlist(eligible_routes(), maximum, item is not None)
    options = dict(hourly=hourly,setup_seconds=setup_seconds,rank=rank,diagnostic=item is not None)
    def order(row):
        return (row["qualifies"], score(row["profit"],row["spent"],row["duration_ms"] or 1,rank),
                -len(row["steps"]),-row["item"])
    model.enrich(ranked,feed,requests)
    winners = {}
    for _,route,_ in ranked:
        row = model.evaluate(route,maximum,budget,expenses,minimum,preferred,qty,**options)
        if row is None or (item is None and row["profit"]<=0):
            continue
        key = (row["item"],row["recipe"])
        previous = winners.get(key)
        if previous is None or order(row)>order(previous):
            winners[key] = row
        if qty is None:
            best = winners[key]
            for field, label in (("first","minimum_lot"), ("preferred","preferred_lot")):
                prior = previous.get(label) if previous else None
                if row[field] and (not prior or row[field]<=prior["runs"]):
                    lot = model.evaluate(route, maximum, budget, expenses, minimum, preferred, row[field], **options)
                    if prior and row[field]==prior["runs"] and prior["profit"]>=lot["profit"]:
                        lot = prior
                else:
                    lot = prior
                best[label] = lot
                best[field] = lot["runs"] if lot else None
    return sorted(winners.values(),key=order,reverse=True)
