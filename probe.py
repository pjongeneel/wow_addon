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


SCREEN = re.compile(r'^\s*\["V:(\d+)"\]\s*=\s*"(match|noline|mismatch|zero)\|(\d+)\|(\d+)\|(\d+)\|(\d+)",?\s*$')
MATCHED = re.compile(r'^\s*\["M:(\d+)"\]\s*=\s*"(\d+)\|(\d+)\|(\d+)",?\s*$')
BLOCKED = re.compile(r'^\s*\["X:(\d+)"\]\s*=\s*"(\d+)",?\s*$')


def vendor_screen(text, now):
    """Read independent evidence without treating a sellPrice field as a sale."""
    if '["screenVersion"]' not in text:
        return None  # Older standalone installations provide estimates only.
    builds = BUILD.findall(text)
    if len(builds) != 1 or not re.search(r'^\s*\["screenVersion"\]\s*=\s*1,?\s*$', text, re.M):
        return {}
    build = int(builds[0])
    rows, sales, blocks = {}, {}, set()
    for line in text.splitlines():
        if m := SCREEN.fullmatch(line):
            item, raw, tip, stamp, version = map(int, (m[1], m[3], m[4], m[5], m[6]))
            if not (version == build and 0 < item < 2**31 and 0 < stamp <= now and max(raw, tip) < 2**53):
                continue
            kind = m[2]
            if kind == "match" and (raw == 0 or tip != raw):
                continue
            rows[item] = dict(status=kind, raw=raw, tooltip=tip if kind != "noline" else None, timestamp=stamp)
        elif m := MATCHED.fullmatch(line):
            item, price, stamp, version = map(int, m.groups())
            if version == build and 0 < stamp <= now and 0 < price < 2**53:
                sales[item] = price
        elif m := BLOCKED.fullmatch(line):
            if int(m[2]) == build:
                blocks.add(int(m[1]))
    for item, price in sales.items():
        row = rows.get(item)
        if row and row["status"] == "match" and row["raw"] == price:
            row["status"] = "sold"
    for item in blocks:
        rows.setdefault(item, {})["status"] = "blocked"
    return rows


TIMING = re.compile(r'^\s*\["T:(\d+)"\]\s*=\s*"(\d+)\|(\d+)\|(\d+)\|(\d+)",?\s*$')
STACK = re.compile(r'^\s*\["K:(\d+)"\]\s*=\s*"(\d+)\|(\d+)",?\s*$')


def parse_times(text):
    """Only accept same-build numeric records. Never execute saved Lua."""
    times, stacks = {}, {}
    builds = BUILD.findall(text)
    if len(builds) != 1:
        return times, stacks
    build = int(builds[0])
    for line in text.splitlines():
        if m := TIMING.fullmatch(line):
            rid, item, spell, ms, version = map(int, m.groups())
            if version == build and 0 < ms <= 3600000 and all(0 < x < 2**31 for x in (rid, item, spell)):
                times[rid] = dict(item=item, spell=spell, ms=ms)
        elif m := STACK.fullmatch(line):
            item, size, version = map(int, m.groups())
            if version == build and 0 < item < 2**31 and 0 < size < 2**31:
                stacks[item] = size
    return times, stacks


def read_probe(cfg, *, include_screen=False, include_times=False):
    f = saved_file()
    if not f:
        result = ({}, {}, [], {}, None) if include_screen else ({}, {}, [], {})
        return (*result, {}, {}) if include_times else result
    data = f.read_text(encoding="utf-8-sig")
    checks, offers = parse(data, time.time(), cfg["verification_hours"]*3600, keep_sells=True)
    match = BUILD.search(data)
    if match:
        build = int(match[1])
        for item,price in vendor_bundle(build).items():
            checks.setdefault(str(item),dict(copper=price,timestamp=0,source="bundled",build=build))
    result = checks, offers, activity(data), parse_yields(data)
    if include_screen:
        result = (*result, vendor_screen(data, time.time()))
    return (*result, *parse_times(data)) if include_times else result


def vendor_csv(text, names, now, *, held_only=False):
    """Export a local review list with no player IDs, auction history or transactions."""
    screen = vendor_screen(text, now)
    versions = BUILD.findall(text)
    if screen is None or len(versions) != 1 or not re.search(r'^\s*\["screenVersion"\]\s*=\s*1,?\s*$', text, re.M):
        raise ValueError("Use /reload or log out with WoWGold 0.5.2 to save vendor checks.")
    build = int(versions[0])
    lookup = vendor_bundle(build)
    local, _ = parse(text, now, 0, keep_sells=True)
    lookup.update({int(key): row["copper"] for key, row in local.items()})
    catalog = (SOURCE / "Catalog.lua").read_text(encoding="utf-8-sig").split("G.vendor = {", 1)[1]
    refs = {int(k): int(p) for k, p in re.findall(r"^\[(\d+)\]=(\d+),$", catalog, re.M)}
    rows = []
    for item in set(refs) | set(lookup) | set(screen):
        row = screen.get(item, {})
        raw, tip = lookup.get(item), row.get("tooltip")
        status = row.get("status")
        if item == 5530:
            label = "Merchant refused"
        elif status == "blocked":
            label = "Manually blocked"
        elif raw == 0:
            label = "Zero item value"
        elif raw is None or row.get("raw") != raw:
            label = "Unresolved"
        else:
            label = {"sold": "Sale observed", "match": "Tooltip agrees",
                     "noline": "No sell line", "mismatch": "Price mismatch"}.get(status, "Unresolved")
        eligible = label in ("Tooltip agrees", "Sale observed")
        if held_only and eligible:
            continue
        name = names.get(item) or f"Item #{item}"
        if name.lstrip().startswith(("=", "+", "-", "@")):
            name = "'" + name
        rows.append((item, name, "Yes" if eligible else "No", label, raw, tip,
                     raw if eligible else None, refs.get(item), build))
    stream = io.StringIO()
    writer = csv.writer(stream)
    writer.writerow(["Item ID", "Item name", "Eligible", "Evidence", "Item data (copper)",
                     "Tooltip (copper)", "Optimizer payout (copper)", "Catalog (copper)", "WoW build"])
    writer.writerows(sorted(rows, key=lambda r: (r[2], r[3], -(r[4] or 0), r[1], r[0])))
    return "\ufeff" + stream.getvalue()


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
        if not row.get("qualifies", True) or row["profit"]<minimum or len(plans)>=10:
            continue
        lot = row if row.get("copper_per_hour") is not None else row.get("preferred_lot") or row.get("minimum_lot") or row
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
        timing = ""
        if lot.get("duration_ms"):
            timing = (", ms="+num(lot["duration_ms"])+", craftMs="+num(lot["craft_ms"])+
                      ", rate="+num(lot["copper_per_hour"]))
        plans.append("    {item="+num(lot["item"])+", units="+num(lot["units"])+
                     ", sell="+num(lot["sell"])+", spent="+num(lot["spent"])+
                     timing+", inputs={"+",".join(parts)+"}, steps={"+",".join(steps)+"}},")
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
