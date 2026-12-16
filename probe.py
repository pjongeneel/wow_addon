"""Optional user-installed add-on. Read numeric records, never execute saved Lua."""
from __future__ import annotations

import csv
import io
import os
from datetime import datetime, timezone
from pathlib import Path
import re
import shutil
import sys
import time

from market import DATA, ROOT, write

SOURCE = ROOT / "addon" / "WoWGoldProbe"


def game_folder():
    """Use the same client folder for installation, lookup and optional sync."""
    override = os.getenv("WOWGOLD_GAME")
    if override:
        return Path(override).expanduser()
    if sys.platform == "darwin":
        locations = [Path("/Applications"), Path.home() / "Applications"]
    else:
        locations = [Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")),
                     Path(os.environ.get("ProgramFiles", r"C:\Program Files"))]
    candidates = [root / "World of Warcraft" / "_forever_" for root in locations]
    return next((p for p in candidates if (p / "Interface" / "AddOns").is_dir()),
                candidates[0])


GAME = game_folder()
MARK = "-- WoWGold generated item IDs"
RECORD = re.compile(r'^\s*\["([BS]):(\d+)"\]\s*=\s*"(\d+(?:\|\d+){2,3})",?\s*$')
BUILD = re.compile(r'^\s*\["build"\]\s*=\s*"(\d+)",?\s*$', re.M)


def parse(text, now, ttl, *, keep_sells=False):
    checks, offers = {}, {}
    build = BUILD.search(text)
    if not build:
        return checks, offers
    for line in text.splitlines():
        match = RECORD.fullmatch(line)
        if not match:
            continue
        kind, item, payload = match.groups()
        values = list(map(int, payload.split("|")))
        if len(values) != (3 if kind=="S" else 4):
            continue
        price, ts, version = values[0], values[-2], values[-1]
        if version != int(build[1]) or not 0 < ts <= now or not 0 < int(item) < 2**31 or price >= 2**53:
            continue
        if now-ts > ttl and not (keep_sells and kind=="S"):
            continue
        if kind == "S":
            checks[item] = dict(copper=price,timestamp=ts,source="client",build=version)
        elif price and values[1]:
            offers[item] = dict(price=price,pack=values[1])
    return checks, offers


def saved_file(game=GAME):
    explicit = os.getenv("WOWGOLD_SAVED")
    if explicit:
        f = Path(explicit).expanduser()
        if not f.is_file():
            raise ValueError("WOWGOLD_SAVED file not found")
        return f
    paths = list((game/"WTF"/"Account").glob("*/SavedVariables/WoWGoldProbe.lua"))
    if len(paths)>1:
        raise ValueError("Multiple probe files. Set WOWGOLD_SAVED to your account's WoWGoldProbe.lua.")
    return paths[0] if paths else None


YIELD = re.compile(r'^\s*\["Y:(\d+)"\]\s*=\s*"(\d+)\|(\d+)\|(\d+)\|(\d+)",?\s*$')


def parse_yields(text):
    build = BUILD.search(text)
    result = {}
    if build:
        for line in text.splitlines():
            match = YIELD.fullmatch(line)
            if match:
                rid, item, low, high, version = map(int, match.groups())
                if version == int(build[1]) and rid > 0 and item > 0 and 0 < low <= high < 2**31:
                    result[str(rid)] = dict(item=item, min=low, max=high)
    return result


def vendor_bundle(build, path=SOURCE/"VendorPrices.lua"):
    """Read the generated numeric table only for a matching client build."""
    if not path.is_file():
        return {}
    text = path.read_text(encoding="utf-8-sig")
    if not re.search(rf'^G\.vendorBuild = "{int(build)}"$',text,re.M):
        return {}
    return {int(k): int(price) for k,price in re.findall(r"^\[(\d+)\]=(\d+),$",text,re.M)
            if 0 < int(k) < 2**31 and int(price) < 2**53}


def read_probe(cfg):
    f = saved_file()
    if not f:
        return {}, {}, [], {}
    data = f.read_text(encoding="utf-8-sig")
    checks, offers = parse(data, time.time(), cfg["verification_hours"]*3600, keep_sells=True)
    match = BUILD.search(data)
    if match:
        build = int(match[1])
        for item,price in vendor_bundle(build).items():
            checks.setdefault(str(item),dict(copper=price,timestamp=0,source="bundled",build=build))
    return checks, offers, activity(data), parse_yields(data)


EVENT = re.compile(r'^\s*\["L:(\d+)"\]\s*=\s*"(commodity|item|crafted|auction_cash|merchant_cash|sale_match)\|(\d+)\|(\d+)\|(-?\d+)\|(\d+)\|(\d+)",?\s*$')


def activity(text):
    events = []
    for line in text.splitlines():
        m = EVENT.fullmatch(line)
        if not m:
            continue
        slot, event, item, qty, copper, ts, seq = m.groups()
        if int(slot) != int(seq)%1000 or not 0 < int(ts) <= time.time()+300:
            continue
        events.append((int(seq),datetime.fromtimestamp(int(ts),timezone.utc).isoformat(),
                       event,int(item),int(qty),int(copper)))
    return sorted(events)


def save_activity(events, path):
    stream = io.StringIO()
    writer = csv.writer(stream)
    writer.writerow(["sequence","utc","event","item_id","quantity","copper_delta"])
    writer.writerows(events)
    write(path,stream.getvalue())


def watchlist(model, rows, minimum):
    # Export only numeric data, never arbitrary Lua or strings from the feed.
    def num(n):
        if type(n) is not int or n < 0:
            raise ValueError("Expected a non-negative integer in the game export")
        return str(n)
    plans = []
    ids = list(model.holds)
    for row in rows:
        if row["profit"]<minimum or len(plans)>=10:
            continue
        lot = row.get("preferred_lot") or row.get("minimum_lot") or row
        parts, steps = [], []
        ids.append(lot["item"])
        for x in lot["inputs"]:
            ids.append(x["id"])
            bill = sum(p*q for p,q in x["tiers"])
            parts.append("{"+",".join(map(num,[x["id"],x["auction"],x["npc"],bill]))+"}")
        for x in lot["steps"]:
            output = model.recipes[x["id"]].output
            ids.append(output)
            steps.append("{"+",".join(map(num,[output,x["crafts"]]))+"}")
        plans.append("    {item="+num(lot["item"])+", units="+num(lot["units"])+
                     ", sell="+num(lot["sell"])+", spent="+num(lot["spent"])+
                     ", inputs={"+",".join(parts)+"}, steps={"+",".join(steps)+"}},")
    ids.extend(r["item"] for r in rows[:70])
    ids.extend(k for k,o in model.asks.items() if model.payouts.get(k,0)>o["ask"])
    ids.extend([6450,8212,8193,10507,4455,18340,279271])
    ids = list(dict.fromkeys(ids))[:350]
    text = MARK+"\nlocal _, shared = ...\nshared.items = {"+", ".join(map(num,ids))+"}\n"
    text += "shared.snapshot = "+num(model.stamp//1000)+"\n"
    text += "shared.maxAge = "+num(model.cfg["stale_minutes"]*60)+"\n"
    text += "shared.plans = {\n"+"\n".join(plans)+"\n}\n"
    return text,len(ids)


def generate(model, rows, minimum):
    text,count = watchlist(model,rows,minimum)
    write(DATA/"Watchlist.lua",text)
    return count


def install(game=GAME):
    target = game/"Interface"/"AddOns"/SOURCE.name
    if game.name.lower()!="_forever_" or not target.parent.is_dir():
        raise ValueError("Set WOWGOLD_GAME to the _forever_ folder containing Interface/AddOns.")
    if target.exists():
        raise ValueError(f"{target} already exists. Leaving its contents untouched.")
    shutil.copytree(SOURCE,target,ignore=shutil.ignore_patterns(".DS_Store", "._*", "Thumbs.db"))
    return target


def sync(game=GAME, source=DATA/"Watchlist.lua"):
    target = game/"Interface"/"AddOns"/SOURCE.name/"Watchlist.lua"
    if not target.is_file() or not target.read_text(encoding="utf-8").startswith(MARK):
        raise ValueError("Install WoWGoldProbe first. No recognized watchlist found.")
    if not source.is_file():
        raise ValueError("Run a desktop scan first to generate a watchlist.")
    write(target,source.read_text(encoding="utf-8"))
