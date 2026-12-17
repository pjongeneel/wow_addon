"""WoWGold entry point. Run 'python profit.py --help' or simply 'python profit.py'."""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
from pathlib import Path
import sqlite3
import sys
import time

from engine import Model, coins, money, solve
from market import DATA, ROOT, Feed, dump, read, positive, write
import probe
import reports


def arguments(argv):
    main = argparse.ArgumentParser(description="WoW Forever | US Normal Alliance | vendor exits")
    commands = main.add_subparsers(dest="cmd",required=True)
    for command,helptext in (("scan","Rank vendor lots and build the local report"),
                             ("item","Compare one exact output or direct item"),
                             ("watch","Recheck hourly and on new probe exports until Ctrl+C")):
        p = commands.add_parser(command,help=helptext)
        if command=="item":
            p.add_argument("name",help="Exact item name or item ID, e.g. 8212")
            p.add_argument("--qty",type=int,help="Specific final craft count or direct units")
        else:
            p.add_argument("--sync",action="store_true",help="Update a previously installed probe watchlist")
        p.add_argument("--mode",choices=["direct","craft","all"],default="all")
        p.add_argument("--profession",help="One crafting profession, e.g. Leatherworking")
        p.add_argument("--min-profit",help="Whole copper/silver/gold, e.g. 2g50s")
        p.add_argument("--goal",help="Preferred profit, e.g. 3g")
        p.add_argument("--min-hourly", help="Minimum projected net per hour, e.g. 5g")
        p.add_argument("--setup-seconds", type=int, help="Shopping, mail and travel allowance per lot")
        p.add_argument("--rank", choices=["fast","best","roi","afk"], help="Gold/hour, net, ROI or crafts by net")
        p.add_argument("--budget",help="Maximum total cost per lot, e.g. 50g")
        p.add_argument("--max-batch",type=int,help="Maximum final crafts or direct units")
        p.add_argument("--expenses",help="Fixed expense per batch, e.g. 10s")
        p.add_argument("--books",type=int,help="Depth lookups for the highest-priority items (0-30)")
        p.add_argument("--limit",type=int,default=10,help="Number of console results")
        p.add_argument("--verified-only",action="store_true",help="Require a client, same-build bundled or recent manual payout")
        p.add_argument("--offline",action="store_true",help="Never contact the data service")
    p = commands.add_parser("verify",help="Record a manually confirmed NPC sell price per unit")
    p.add_argument("id",type=int)
    p.add_argument("price",help="Per unit, e.g. 1g15s85c, 0c for unsellable, or clear")
    p = commands.add_parser("vendors", help="Export the saved vendor eligibility table without a new scan")
    p.add_argument("--held-only", action="store_true", help="Only write excluded and unresolved items")
    commands.add_parser("history",help="Last 12 recorded full scans")
    commands.add_parser("install-probe",help="Opt in to installing the read-only addon")
    commands.add_parser("sync",help="Copy the generated item list to an installed probe")
    if not argv or (argv[0].startswith("-") and argv[0] not in ("--help","-h")):
        argv = ["scan",*argv]
    return main.parse_args(argv)


def settings():
    cfg = read(ROOT/"settings.json")
    for name in ("professions","known_recipe_ids","exclude_recipe_ids"):
        if not isinstance(cfg[name],list):
            raise ValueError(name+" must be a JSON list")
    if not all(isinstance(p,str) for p in cfg["professions"]):
        raise ValueError("Use profession names")
    if not all(positive(k) for k in cfg["known_recipe_ids"]+cfg["exclude_recipe_ids"]):
        raise ValueError("Use positive numeric recipe IDs")
    for field in ("stale_minutes","verification_hours","max_batch"):
        if not positive(cfg[field]):
            raise ValueError(field+" must be a positive integer")
    if type(cfg["vendor_buys"]) is not bool:
        raise ValueError("vendor_buys must be true or false")
    return cfg


def options(args, cfg):
    def amount(flag,field):
        val = getattr(args,flag,None)
        if val is None:
            val = cfg[field]
        return money(val) if val is not None else None
    minimum = amount("min_profit","minimum_profit")
    goal = amount("goal","preferred_profit")
    hourly = amount("min_hourly","minimum_per_hour")
    setup = cfg["setup_seconds"] if args.setup_seconds is None else args.setup_seconds
    rank = args.rank or cfg["ranking"]
    if minimum is None or minimum < 20000 or hourly is None or hourly < 50000:
        raise ValueError("Recommendation minimums are 2g per lot and 5g per hour")
    if not positive(setup) or setup > 86400 or rank not in ("fast", "best", "roi", "afk"):
        raise ValueError("Choose a valid ranking and 1 to 86400 seconds of setup time")
    maximum = cfg["max_batch"] if args.max_batch is None else args.max_batch
    lookups = cfg["book_requests"] if args.books is None else args.books
    qty = getattr(args,"qty",None)
    if not positive(maximum) or not positive(args.limit) or qty is not None and not positive(qty):
        raise ValueError("Batch size, quantity and limit must be positive")
    if qty is not None and qty>maximum:
        raise ValueError("Quantity exceeds max batch. Raise --max-batch explicitly.")
    if type(lookups) is not int or not 0<=lookups<=30:
        raise ValueError("Use between 0 and 30 new item books")
    if args.mode=="direct" and args.profession:
        raise ValueError("Direct sales do not use professions")
    if minimum is None or goal is None or cfg["batch_expenses"] is None:
        raise ValueError("Profit thresholds and batch expenses are required")
    return dict(maximum=maximum,minimum=minimum,preferred=max(goal,minimum),
                budget=amount("budget","budget"),expenses=amount("expenses","batch_expenses"),
                mode=args.mode,prof=args.profession,verified=args.verified_only,
                requests=lookups,qty=qty,hourly=hourly,setup_seconds=setup,rank=rank)


def manual():
    return read(DATA/"manual.json") if (DATA/"manual.json").exists() else {}


def record_price(args):
    if not positive(args.id):
        raise ValueError("Enter the item's numeric ID")
    checks = manual()
    key = str(args.id)
    if args.price.casefold()=="clear":
        checks.pop(key,None)
    else:
        checks[key] = dict(copper=money(args.price),timestamp=int(time.time()),source="manual")
    dump(DATA/"manual.json",checks)
    print(f"Updated #{key}. Run another scan to apply.")


def timestamp(ms):
    return datetime.fromtimestamp(ms/1000,timezone.utc).strftime("%Y-%m-%d %H:%M UTC")


def run(args, *, cached_only=False):
    cfg = settings()
    opts = options(args,cfg)
    feed = Feed(offline=args.offline or cached_only)
    m, cat = feed.load()
    (checks, offers, events, cfg["client_yields"], cfg["vendor_screen"],
     cfg["cast_times"], cfg["stack_sizes"]) = probe.read_probe(cfg, include_screen=True, include_times=True)
    if cfg["vendor_screen"] is None:
        feed.warnings.append("No 0.5.2 tooltip cache. Desktop figures are unscreened research estimates.")
    if events and args.cmd != "item":
        probe.save_activity(events,reports.OUT/"activity.csv")
        print(f"Probe activity: {len(events)} observations. Cash rows can overlap sale matches.")
    # Restrict automatic vendor offers to known cash reagents. This avoids
    # accidental assumptions about merchant-only currencies or limited goods.
    discovered = {k:o for k,o in offers.items() if k in cat["vendor"]}
    cfg["vendor_offers"] = {**discovered,**cfg["vendor_offers"]}
    for k,x in manual().items():
        if k not in checks or x["timestamp"] > checks[k]["timestamp"]:
            checks[k] = x
    model = Model(m,cat,cfg,checks)
    if args.profession and not any(r.prof.casefold()==args.profession.casefold()
                                   for r in model.recipes.values()):
        raise ValueError("No enabled recipes for that profession. Check the spelling and settings.")
    if args.cmd=="item":
        k = opts["item"] = model.resolve(args.name)
        if k in model.holds:
            raise ValueError(f"{model.names[k]} #{k} is on hold. {model.holds[k]}. Verify in game.")
        if k not in model.payouts:
            raise ValueError(f"No known vendor payout for {model.names[k]} #{k}")
    else:
        opts["item"] = None
    # Each scan has a bounded number of new detail downloads. On repeated
    # runs reuse all matching books, even when the allowance is zero.
    rows = solve(model,feed,**opts)
    if model.reasons["missing craft time"]:
        feed.warnings.append(f'{model.reasons["missing craft time"]} candidate routes lack cast times. '
                             'Open your profession and use /reload to save the measurements.')
    age = max(0,int((time.time()-model.stamp/1000)//60))
    summary = dict(snapshot=model.stamp,when=timestamp(model.stamp),
                   stale=age>=cfg["stale_minutes"],age=age,
                   items=len(m["items"]),recipes=len(model.recipes),books=sum(
                       v=="levels" for v in model.depth.values()),checked=len(model.checked),
                   checks=len(checks),offers=len(discovered),excluded=dict(model.reasons),
                   warnings=feed.warnings, options=opts, truncated=sorted(model.truncated),
                   holds=[dict(item=i,name=model.names[i],why=why) for i,why in model.holds.items()],
                   market="US Normal Alliance",all_professions=not cfg["professions"] and not args.profession,
                   known_only=bool(cfg["known_recipe_ids"]))
    if args.cmd=="item":
        summary.update(focus=model.names[k],focus_id=k,focus_sell=model.payouts[k],
                       focus_ask=model.asks.get(k,{}).get("ask"))
    reports.console(summary,rows,args.limit)
    if args.cmd!="item":
        reports.save(summary,rows,model)
        count = probe.generate(model,rows,opts["minimum"])
        if args.sync:
            probe.sync()
        print(f"Report: {reports.OUT/'latest.html'}")
        print(f"Probe list: {count} item IDs"+(" (synced)" if args.sync else " (local project copy)"))
    return summary,rows


def watch(args):
    print("Watching for new local quotes and hourly data. Leave open, Ctrl+C to stop.")
    def signature():
        paths=[ROOT/"settings.json",DATA/"manual.json",probe.saved_file()]
        return tuple(p.stat().st_mtime_ns if p and p.exists() else None for p in paths)
    previous = None
    next_poll = 0
    while True:
        now = time.monotonic()
        status = signature()
        if now>=next_poll or status!=previous:
            local = now<next_poll
            try:
                run(args,cached_only=local)
            except (OSError,ValueError,TypeError,KeyError,sqlite3.Error) as exc:
                print("Check failed:",exc,file=sys.stderr)
            previous = status
            if not local:
                path = DATA/"market.json"
                due = path.stat().st_mtime+3600-time.time() if path.exists() else 3600
                next_poll = now+(due+5 if 0<due<=3600 else 3600)
        time.sleep(10)


def export_vendors(held_only=False):
    saved = probe.saved_file()
    if not saved:
        raise ValueError("No vendor cache found. Use /reload after the add-on finishes.")
    names = {}
    if (DATA/"recipes.json").is_file():
        names.update({int(k): v.get("name") for k, v in read(DATA/"recipes.json")["items"].items()})
    if (DATA/"market.json").is_file():
        names.update({x["id"]: x.get("name") for x in read(DATA/"market.json")["items"]})
    contents = probe.vendor_csv(saved.read_text(encoding="utf-8-sig"), names, time.time(), held_only=held_only)
    path = reports.OUT / ("vendor_holds.csv" if held_only else "vendor_checks.csv")
    write(path, contents)
    print("Vendor checks exported to", path)


def main(argv=None):
    args = arguments(sys.argv[1:] if argv is None else argv)
    if args.cmd=="verify":
        record_price(args)
    elif args.cmd=="vendors":
        export_vendors(args.held_only)
    elif args.cmd=="history":
        reports.history()
    elif args.cmd=="watch":
        watch(args)
    elif args.cmd=="install-probe":
        print("Installed:",probe.install())
    elif args.cmd=="sync":
        probe.sync()
        print("Watchlist copied. Reload the UI or log in to read it.")
    else:
        run(args)


if __name__=="__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nStopped.")
    except (OSError,ValueError,KeyError,TypeError,sqlite3.Error) as e:
        print("WoWGold:",e,file=sys.stderr)
        sys.exit(1)
