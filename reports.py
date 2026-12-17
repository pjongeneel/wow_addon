"""A self-contained local report and a rolling SQLite history."""
from __future__ import annotations

import csv
from html import escape as esc
import io
import json
import sqlite3
import time

from engine import coins
from market import DATA, ROOT, LINK, write

OUT = ROOT / "reports"
DB = DATA / "history.sqlite3"


def yield_text(step):
    lo, hi = step["minimum_per_run"], step["maximum_per_run"]
    units = f"{lo}–{hi}" if hi and hi != lo else str(lo)
    return f'{units} per run ({step["source"]})'


def grade(r):
    source = "bundled client" if r.get("bundled") else "client or manual" if r["checked"] else "feed only"
    source = {"match": "tooltip agrees, sale untested", "sold": "sale observed"}.get(r.get("evidence"), source)
    if r["conflict"]:
        source += ", payout conflict"
    basis = "estimated depth" if r["approx"] else "quoted levels"
    steps = r["steps"]
    if any(s["source"]=="disputed catalog" for s in steps):
        basis += " / disputed yield"
    elif any(s["source"]!="client" for s in steps):
        basis += " / estimated yield"
    elif any(s["maximum_per_run"]!=s["minimum_per_run"] for s in steps):
        basis += " / minimum yield"
    elif steps:
        basis += " / client yield"
    return source + " / " + basis


def detail(r):
    plan = []
    for x in r["inputs"]:
        parts = []
        if x["auction"]:
            parts.append(f'{x["auction"]:,} AH')
        if x["npc"]:
            parts.append(f'{x["npc"]:,} NPC')
        plan.append(f'{x["name"]} x{x["need"]:,} ({", ".join(parts)}) = {coins(x["cost"])}')
    return plan


def timing(row):
    ms, rate = row.get("duration_ms"), row.get("copper_per_hour")
    if not ms or rate is None:
        return "Time unknown"
    secs = (ms + 999) // 1000
    return f"{rate//100/100:.2f}g/h · {secs//60}m {secs%60:02d}s est."


def console(info, rows, limit):
    o = info["options"]
    print(f'\nWoWGold | US Normal Alliance to NPC | {info["when"]} | {info["age"]} min old')
    if info["stale"]:
        print("STALE SNAPSHOT. Research only. Check live quotes.")
    print(f'{info["items"]:,} market rows | {info["recipes"]:,} eligible recipe records | '
          f'{info["books"]} detailed books | {info["checked"]} checked payouts')
    print(f'Minimum {coins(o["minimum"])} | Preferred {coins(o["preferred"])} | '
          f'Budget {coins(o["budget"]) if o["budget"] is not None else "uncapped"} per batch')
    print(f'Minimum {coins(o.get("hourly", 50000))}/h | Setup {o.get("setup_seconds", 120)}s per lot | Rank {o.get("rank","fast")}')
    print("Projections only. Recheck vendor values, yields, recipe access and full AH totals.")
    if info.get("focus"):
        print(f'{info["focus"]} #{info["focus_id"]} | NPC pays {coins(info["focus_sell"])} | '
              f'AH low {coins(info["focus_ask"]) if info["focus_ask"] else "unavailable"}')
    for warning in info["warnings"]:
        print("Warning:",warning)
    hits = [r for r in rows if r.get("qualifies", True) and r["profit"]>=o["minimum"]]
    print(f'{len(hits)} projected matches | {len(info["holds"])} vendor holds')
    view = rows if info.get("focus") else hits
    if not view:
        print("No matching lot within observed supply and filters. No trade assumed.")
    for r in view[:limit]:
        print(f'\n{r["name"]} #{r["item"]} / {r["profession"]} | {grade(r)}')
        print(f'  {r["runs"]:,} runs -> {r["units"]:,} units | cost {coins(r["spent"])} | '
              f'NPC {coins(r["payout"])} | net {coins(r["profit"])}')
        print("  "+timing(r)+("" if r.get("qualifies", True) else " · Below filters or missing timing. Research only."))
        if info.get("focus"):
            for line in detail(r):
                print("  ",line)
            for step in r["steps"]:
                print(f'   Craft {step["crafts"]}x {step["name"]} (recipe {step["id"]}) {yield_text(step)}')
        else:
            for key,label in [("minimum_lot","First qualifying"),("preferred_lot","First preferred")]:
                lot = r.get(key)
                if lot:
                    print(f'  {label}: {lot["runs"]:,} runs, cost {coins(lot["spent"])}, net {coins(lot["profit"])}')
    print("\nMarket data: "+LINK)


def remember(info, rows, model, path=DB):
    path.parent.mkdir(parents=True,exist_ok=True)
    with sqlite3.connect(path) as db:
        db.executescript("""
          CREATE TABLE IF NOT EXISTS quotes(
            stamp INTEGER, item INTEGER, ask INTEGER, listed INTEGER, payout INTEGER,
            checked INTEGER, PRIMARY KEY(stamp,item));
          CREATE TABLE IF NOT EXISTS scans(
            run INTEGER PRIMARY KEY, stamp INTEGER, snapshot TEXT, filters TEXT,
            qualifying INTEGER, best TEXT, net INTEGER);
        """)
        now = time.time_ns()
        cutoff = int((time.time()-29*86400)*1000)
        db.execute("DELETE FROM quotes WHERE stamp<?",(cutoff,))
        db.execute("DELETE FROM scans WHERE stamp<?",(cutoff,))
        if info["snapshot"] >= cutoff:
            db.executemany("INSERT OR REPLACE INTO quotes VALUES (?,?,?,?,?,?)", (
                (model.stamp, i, q["ask"],q["listed"],model.payouts.get(i) if i not in model.holds else None,
                 int(i in model.checked)) for i,q in model.asks.items()))
            hits = [r for r in rows if r.get("qualifies", True) and r["profit"]>=info["options"]["minimum"]]
            best = hits[0] if hits else None
            db.execute("INSERT INTO scans VALUES (?,?,?,?,?,?,?)",
                       (now,info["snapshot"],info["when"],json.dumps(info["options"]),len(hits),
                        best["name"] if best else None,best["profit"] if best else 0))
    db.close()


def history():
    if not DB.exists():
        print("No scans yet.")
        return
    with sqlite3.connect(DB) as db:
        for when,n,name,net in db.execute(
                "SELECT snapshot,qualifying,best,net FROM scans ORDER BY run DESC LIMIT 12"):
            print(f'{when} | {n} qualifying | {name or "no matches"} | {coins(net)} projected')
    db.close()


def csv_text(info, rows):
    stream = io.StringIO()
    out = csv.writer(stream)
    out.writerow(["snapshot_utc","market","item_id","item","profession","recipe_id","lot",
                  "runs","units","total_cost_c","unit_vendor_c","vendor_total_c","net_c",
                  "meets_minimum","price_check","depth","inputs","crafts","basis",
                  "duration_ms","craft_ms","copper_per_hour","meets_both_floors"])
    for row in rows:
        for kind,lot in [("smallest minimum",row.get("minimum_lot")),
                         ("smallest preferred",row.get("preferred_lot")),("ranked lot",row)]:
            if not lot:
                continue
            attrs = [info["when"],info["market"],lot["item"],lot["name"],lot["profession"],
                     lot["recipe"],kind,lot["runs"],lot["units"],lot["spent"],lot["sell"],
                     lot["payout"],lot["profit"],lot["profit"]>=info["options"]["minimum"],
                     "bundled" if lot.get("bundled") else "local" if lot["checked"] else "feed","estimated" if lot["approx"] else "quoted",
                     " | ".join(detail(lot)), " | ".join(f'{s["crafts"]} x {s["name"]} {yield_text(s)}' for s in lot["steps"]), grade(lot),
                     lot.get("duration_ms"), lot.get("craft_ms"), lot.get("copper_per_hour"), lot.get("qualifies")]
            out.writerow(["'"+x if isinstance(x,str) and x.lstrip().startswith(("=","+","-","@")) else x for x in attrs])
    return "\ufeff"+stream.getvalue()


def lot_html(lot, title, target, hourly=0):
    if lot.get("duration_ms"):
        target = max(target, (lot["duration_ms"] * hourly + 3599999) // 3600000)
    cap = lot["payout"]-lot["expenses"]-target
    roi = lot["profit"]*100/lot["spent"] if lot["spent"] else 0
    action = "crafts" if lot["steps"] else "purchases"
    lines = []
    for i in lot["inputs"]:
        parts = []
        if i["auction"]:
            parts.append(f'{i["auction"]:,} AH')
        if i["npc"]:
            p,n = i["offer"]
            parts.append(f'{i["npc"]:,} NPC at {coins(p)} per {n}')
        tiers = " · ".join(f"{qty:,} × {coins(price)}" for price,qty in i["tiers"])
        note = " (near-ask estimate)" if i["approx"] else ""
        levels = f'<small>{tiers}{note}</small>' if len(i["tiers"])<4 else (
            f'<details class="tiers"><summary>{len(i["tiers"])} price levels</summary><small>{tiers}{note}</small></details>')
        lines.append(f'<li><div><b>{esc(i["name"])}</b> · {" + ".join(parts)}{levels}</div><b>{coins(i["cost"])}</b></li>')
    if lot["expenses"]:
        lines.append(f'<li>Other expenses<b>{coins(lot["expenses"])}</b></li>')
    work = " → ".join(f'{s["crafts"]:,} × {esc(s["name"])} <small>#{s["id"]} · {esc(yield_text(s))}</small>' for s in lot["steps"])
    if work:
        work = '<p class="recipe">'+work+'</p>'
    return f'''<div class="lot"><h4>{esc(title)}</h4><small>{esc(grade(lot))}</small>
    <div class="price">{lot["runs"]:,} {action} <strong>+{coins(lot["profit"])}</strong></div>
    <p>{coins(lot["spent"])} spent · {roi:.1f}% return · {timing(lot)}</p>
    <ul>{"".join(lines)}</ul>{work}
    <p>NPC payout for {lot["units"]:,} × {coins(lot["sell"])} <b>{coins(lot["payout"])}</b></p>
    <p class="cap">Maximum shopping bill for {coins(target)} profit <b>{coins(cap) if cap>=0 else "unreachable"}</b></p></div>'''


def dashboard(info,rows):
    opts = info["options"]
    floor,goal = opts["minimum"],opts["preferred"]
    hourly = opts.get("hourly", 0)
    metric = {"fast": "Gold per hour", "best": "Total profit", "roi": "ROI", "afk": "AFK crafts by profit"}.get(opts.get("rank"),"Total profit")
    hits = [r for r in rows if r.get("qualifies", True) and r["profit"]>=floor]
    def line(r):
        lots = []
        for key,title,target in [("minimum_lot","Smallest qualifying lot",floor),
                                 ("preferred_lot","Smallest preferred lot",goal),
                                 (None,metric+" pick",floor)]:
            if key=="preferred_lot" and goal==floor:
                continue
            lot = r[key] if key else r
            if lot:
                lots.append(lot_html(lot,title,target,hourly))
        display = r
        lot_type = timing(r)
        badges = esc(grade(display))
        return f'''<details class="entry"><summary><div><b>{esc(r["name"])}</b>
        <small>{esc(r["profession"])} · #{r["item"]}</small></div>
        <div>{display["runs"]:,}<small>{lot_type}</small></div><div>{coins(display["spent"])}<small>Total cost</small></div>
        <div class="right"><strong>{coins(display["profit"])}</strong><small>{badges}</small></div></summary>
        <div class="lots">{"".join(lots)}</div></details>'''
    parts = [f'<h2>Ranked by {metric.lower()}<span>{len(hits)}</span></h2>']
    parts.extend(line(r) for r in hits)
    if not hits:
        parts.append('<p>No batch cleared both minimums with the available prices, timing and budget.</p>')
    holds = "".join(f'<li><span>{esc(h["name"])} · #{h["item"]}</span> {esc(h["why"])}</li>' for h in info["holds"])
    notes = list(info["warnings"])
    if info["truncated"]:
        notes.append(f'Route search was bounded for {len(info["truncated"])} complex recipes.')
    if info["stale"]:
        notes.append("Stale snapshot. Refresh before relying on these numbers.")
    alerts = "".join(f'<p class="warning">{esc(msg)}</p>' for msg in notes)
    mode = {"direct":"Direct sales","craft":"Crafting","all":"Direct sales and crafting"}[opts["mode"]]
    filters = esc(str(opts["prof"] or mode))+" · "+("Checked payouts only" if opts["verified"] else "All payout sources")
    budget = coins(opts["budget"]) if opts["budget"] is not None else "Uncapped"
    return (ROOT/"report_template.html").read_text(encoding="utf-8").replace("<!--BODY-->",f'''
    <header><div class="overline">WoWGold &nbsp; / &nbsp; US Normal · Alliance</div>
    <h1>Vendor opportunities</h1><p>Market snapshot · {info["when"]} &nbsp; / &nbsp; {filters}</p></header>
    <section class="strip"><div>Qualifying plans<b>{len(hits)}</b></div><div>Minimum net<b>{coins(floor)}</b></div>
    <div>Minimum hourly<b>{coins(hourly)}/h</b></div><div>Lot budget<b>{budget}</b></div></section>
    {alerts}
    <p class="notice">Projected gold only. Check live AH totals, NPC payouts and craft yields before buying.
    Includes {opts.get("setup_seconds",120)}s setup per batch plus estimated handling and all crafting steps. Goal {coins(goal)} is optional. Plans can compete for the same supplies.</p>
    {"".join(parts)}
    <details class="extra"><summary>Price checks required · {len(info["holds"])}</summary><ul>{holds}</ul></details>
    <footer>{info["items"]:,} market items · {info["recipes"]:,} eligible recipes · {info["books"]} detailed books · {info["checked"]} checked payouts
    <p>Up to {opts["maximum"]:,} final crafts or units per plan. Confirm recipe access, actual production speed and travel time. A tooltip match cannot guarantee a merchant will accept an item. Each lot uses its own best available sourcing route.</p>
    <p>Data from <a href="{LINK}">auctionhouse.tk.gg</a>, derived from Blizzard’s Battle.net API. Independent local analysis.</p></footer>''')


def save(info,rows,model):
    remember(info,rows,model)
    write(OUT/"latest.csv",csv_text(info,rows))
    write(OUT/"latest.json",json.dumps({"scan":info,"plans":rows},ensure_ascii=False,indent=2))
    write(OUT/"latest.html",dashboard(info,rows))
