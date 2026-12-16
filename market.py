"""One read-only US Normal Alliance feed, with explicit snapshot boundaries."""
from __future__ import annotations

import gzip
import json
import os
from pathlib import Path
import tempfile
import time
import urllib.request

HOUSE = "us-2-111"
BASE = "https://auctionhouse.tk.gg/api"
LINK = "https://auctionhouse.tk.gg/data/"
ROOT = Path(__file__).resolve().parent
DATA = ROOT / "data"


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def write(path, content):
    """Replace a complete file. Failed downloads must never truncate a cache."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", newline="",
                                     dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(content)
        except BaseException:
            f.close()
            tmp.unlink(missing_ok=True)
            raise
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def dump(path, data):
    write(path, json.dumps(data, ensure_ascii=False, separators=(",", ":")))


def get(endpoint):
    req = urllib.request.Request(BASE + endpoint, headers={
        "User-Agent": "WoWGold/0.1 (personal US Alliance vendor research)",
        "Accept-Encoding": "gzip", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as response:
        raw = response.read()
    if raw.startswith(b"\x1f\x8b"):
        raw = gzip.decompress(raw)
    return json.loads(raw)


def positive(x):
    return type(x) is int and x > 0


def check_house(obj):
    h = obj["house"]
    if (h["key"], h["region"], h["grp"], h["faction"], h["house"]) != (
            HOUSE, "us", 2, "alliance", 111):
        raise ValueError("Unexpected house. US Normal Alliance only.")


def check_market(obj):
    check_house(obj)
    if not positive(obj["t"]) or obj["t"] != obj["house"]["snapshot"]:
        raise ValueError("Missing or inconsistent Alliance timestamp")
    if obj["t"] > (time.time() + 300) * 1000:
        raise ValueError("Snapshot timestamp is in the future")
    fields = obj["f"]
    if not obj["items"] or not {"ask", "ask2", "depth5", "listed"} <= set(fields):
        raise ValueError("Incomplete auction overview")
    for it in obj["items"]:
        if not positive(it["id"]) or len(it["o"]) != len(fields):
            raise ValueError("Invalid auction overview row")


def check_recipes(obj):
    if not obj["recipes"] or not obj["items"] or not isinstance(obj["vendor"], dict):
        raise ValueError("Missing recipe or vendor table")
    for r in obj["recipes"]:
        if not {"id", "item", "qty", "prof", "name", "r", "cat"} <= r.keys():
            raise ValueError("Incomplete recipe record")


def check_book(obj, item, stamp, ask):
    check_house(obj)
    if obj["item"]["id"] != item or obj["bookT"] != stamp:
        raise ValueError("Item or timestamp differs from the market scan")
    book = obj["book"]
    if not book or book[0][0] != ask:
        raise ValueError("First price differs from the overview")
    previous = 0
    for price, units, listings in book:
        if not all(map(positive, (price, units, listings))) or price <= previous:
            raise ValueError("Invalid or unordered price levels")
        previous = price
    return [(p, n) for p, n, _ in book]


class Feed:
    def __init__(self, directory=DATA, offline=False):
        self.directory = directory
        self.offline = offline
        self.warnings = []
        self.attempts = 0

    def cached(self, name, endpoint, ttl, validator):
        path = self.directory / (name + ".json")
        old = None
        if path.is_file():
            old = read(path)
            validator(old)
            if self.offline or time.time() - path.stat().st_mtime < ttl:
                return old
        if self.offline:
            raise ValueError(f"Missing {path.name}. Run an online scan first.")
        try:
            data = get(endpoint)
            validator(data)
            if name == "market" and old and data["t"] < old["t"]:
                raise ValueError("Feed returned an older snapshot")
            dump(path, data)
            return data
        except (OSError, ValueError, KeyError, TypeError) as exc:
            if old is None:
                raise ValueError(f"Cannot load {name}: {exc}") from exc
            self.warnings.append(f"Refresh failed for {name}, using previous data ({exc}).")
            return old

    def load(self):
        market = self.cached("market", "/m/" + HOUSE, 3600, check_market)
        recipes = self.cached("recipes", "/recipes", 86400, check_recipes)
        return market, recipes

    def book(self, item, stamp, ask, max_requests):
        path = self.directory / f"book-{item}.json"
        if path.is_file():
            try:
                old = read(path)
                if old.get("bookT") == stamp:
                    return check_book(old, item, stamp, ask)
            except (KeyError, TypeError, ValueError, OSError) as exc:
                self.warnings.append(f"Ignoring unusable book for #{item} ({exc}).")
        if self.offline or self.attempts >= max_requests:
            return None
        if self.attempts:
            time.sleep(0.45)
        self.attempts += 1
        try:
            obj = get(f"/m/{HOUSE}/item/{item}?hours=1&v={stamp}")
            levels = check_book(obj, item, stamp, ask)
            # Only the observed prefix is priced. Never project the last tier forward.
            dump(path, {k: obj[k] for k in ("house", "item", "bookT", "book")})
            return levels
        except (ValueError, OSError, KeyError, TypeError) as exc:
            self.warnings.append(f"No matching book for #{item} ({exc}).")
            return None
