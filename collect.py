"""Collecte les snapshots des HV WoW Forever et les stocke dans SQLite.

  python collect.py          # une passe
  python collect.py --loop   # vérifie toutes les 10 min, n'enregistre que les nouveaux snapshots

Endpoints : /data/wow/ruleset/{r}/auctions/{hv} + /commodities  (namespace dynamic-forever-eu)
"""
import argparse
import os
import sys
import time
import urllib.error
from concurrent.futures import ThreadPoolExecutor
from email.utils import parsedate_to_datetime

from bz.api import BlizzardAPI, load_env, retail_static_namespace, static_namespace
from bz.db import connect, ingest


def log(msg):
    print(time.strftime("[%H:%M:%S] ") + msg, flush=True)


class Source:
    def __init__(self):
        load_env()
        self.ns = os.environ.get("BZ_NAMESPACE")
        self.ruleset = os.environ.get("BZ_RULESET")
        self.houses = [int(x) for x in os.environ.get("BZ_AUCTION_HOUSES", "").split(",") if x.strip()]
        self.label = os.environ.get("BZ_REALM_NAME", "")
        if not self.ns or not self.ruleset or not self.houses:
            raise SystemExit("Config incomplète dans .env. Lance d'abord : python discover.py --save")
        self.base = f"/data/wow/ruleset/{self.ruleset}/auctions/"  # slash final obligatoire

    def key(self, ah):
        return f"r{self.ruleset}-{ah}"


def relocalize_items(api, con, ns, budget_s=900):
    """Si la langue a changé (ex. fr_FR -> en_GB), retraduit les noms des objets déjà connus.
    Reprend où il s'était arrêté si le passage est interrompu ; s'arrête après `budget_s` secondes."""
    con.execute("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT)")
    get = lambda k: (con.execute("SELECT value FROM settings WHERE key=?", (k,)).fetchone() or [None])[0]
    current = get("items_locale")
    if current is None and not con.execute("SELECT 1 FROM items LIMIT 1").fetchone():
        current = api.locale  # base neuve : rien à retraduire
    if current == api.locale:
        if get("items_locale") is None:
            with con:
                con.execute("INSERT OR REPLACE INTO settings VALUES ('items_locale', ?)", (api.locale,))
        return
    start = int(get("relocale_from") or 0)
    todo = [r[0] for r in con.execute("SELECT id FROM items WHERE id>? ORDER BY id", (start,))]
    log(f"Traduction des noms d'objets en {api.locale} : {len(todo)} restants…")
    namespaces = [static_namespace(ns), retail_static_namespace(ns)]

    def one(item_id):
        for sns in namespaces:
            try:
                j, _ = api.get(f"/data/wow/item/{item_id}", sns)
                return item_id, j.get("name")
            except urllib.error.HTTPError:
                continue
            except Exception:
                return item_id, None  # erreur réseau : on garde l'ancien nom
        return item_id, None

    t0, done = time.time(), 0
    with ThreadPoolExecutor(max_workers=8) as pool:
        for i in range(0, len(todo), 250):
            chunk = todo[i:i + 250]
            rows = [(name, iid) for iid, name in pool.map(one, chunk) if name]
            with con:
                con.executemany("UPDATE items SET name=? WHERE id=?", rows)
                con.execute("INSERT OR REPLACE INTO settings VALUES ('relocale_from', ?)", (str(chunk[-1]),))
            done += len(chunk)
            log(f"  {done}/{len(todo)} noms traduits")
            if time.time() - t0 > budget_s:
                log("  pause : la suite au prochain passage")
                return
    with con:
        con.execute("INSERT OR REPLACE INTO settings VALUES ('items_locale', ?)", (api.locale,))
        con.execute("DELETE FROM settings WHERE key='relocale_from'")
    log("Noms d'objets traduits.")


ITEM_INSERT = ("INSERT OR REPLACE INTO items (id, name, quality, icon, fetched_at, class_id, subclass_id) "
               "VALUES (?,?,?,?,?,?,?)")


def backfill_classes(api, con, ns, budget_s=120):
    """Classe / sous-classe des objets connus avant l'ajout de ces colonnes (recette, quête, divers…).
    Quelques milliers par passage ; reprend au passage suivant. -1 = fiche introuvable."""
    todo = [r[0] for r in con.execute("SELECT id FROM items WHERE class_id IS NULL ORDER BY id")]
    if not todo:
        return
    log(f"Classes d'objets : {len(todo)} à récupérer…")
    namespaces = [static_namespace(ns), retail_static_namespace(ns)]

    def one(item_id):
        for sns in namespaces:
            try:
                j, _ = api.get(f"/data/wow/item/{item_id}", sns)
                return ((j.get("item_class") or {}).get("id", -1), (j.get("item_subclass") or {}).get("id", -1), item_id)
            except urllib.error.HTTPError:
                continue
            except Exception:
                return None  # erreur réseau : on réessaiera
        return (-1, -1, item_id)

    t0, done = time.time(), 0
    with ThreadPoolExecutor(max_workers=8) as pool:
        for i in range(0, len(todo), 250):
            rows = [r for r in pool.map(one, todo[i:i + 250]) if r]
            with con:
                con.executemany("UPDATE items SET class_id=?, subclass_id=? WHERE id=?", rows)
            done += len(rows)
            if time.time() - t0 > budget_s:
                log(f"  {done}/{len(todo)} classes, la suite au prochain passage")
                return
    log(f"  {done}/{len(todo)} classes récupérées")


def fetch_items(api, con, ns):
    """Récupère nom / qualité / icône / classe des objets encore inconnus (repli sur le catalogue retail)."""
    relocalize_items(api, con, ns)
    backfill_classes(api, con, ns)
    missing = [r[0] for r in con.execute(
        "SELECT DISTINCT item_id FROM live_auctions WHERE item_id NOT IN (SELECT id FROM items)")]
    if not missing:
        return
    log(f"Récupération de {len(missing)} fiches objets (une seule fois, quelques minutes)…")
    namespaces = [static_namespace(ns), retail_static_namespace(ns)]

    def one(item_id):
        try:
            return lookup(item_id)
        except Exception as e:  # erreur réseau persistante : on réessaiera au prochain passage
            log(f"  objet {item_id} : {e!r}")
            return None

    def lookup(item_id):
        for sns in namespaces:
            try:
                j, _ = api.get(f"/data/wow/item/{item_id}", sns)
            except urllib.error.HTTPError:
                continue
            icon = None
            try:
                m, _ = api.get(f"/data/wow/media/item/{item_id}", sns)
                icon = next((a["value"] for a in m.get("assets", []) if a.get("key") == "icon"), None)
            except urllib.error.HTTPError:
                pass
            return (item_id, j.get("name"), (j.get("quality") or {}).get("type"), icon, int(time.time()),
                    (j.get("item_class") or {}).get("id", -1), (j.get("item_subclass") or {}).get("id", -1))
        return (item_id, f"Objet #{item_id}", None, None, int(time.time()), -1, -1)

    done = 0
    with ThreadPoolExecutor(max_workers=8) as pool:
        batch = []
        for row in pool.map(one, missing):
            done += 1
            if row is None:
                continue
            batch.append(row)
            if len(batch) >= 250:
                with con:
                    con.executemany(ITEM_INSERT, batch)
                batch = []
                log(f"  {done}/{len(missing)} objets")
        if batch:
            with con:
                con.executemany(ITEM_INSERT, batch)
    log("Fiches objets à jour.")


def collect_once(api, con, src):
    names = {}
    try:
        j, _ = api.get(src.base, src.ns)
        names = {h["id"]: h.get("name") for h in j.get("auctions", [])}
    except urllib.error.HTTPError as e:
        log(f"Index des HV : HTTP {e.code}")

    for ah in src.houses:
        key = src.key(ah)
        with con:
            con.execute("INSERT OR REPLACE INTO auction_houses VALUES (?,?,?,?,?)",
                        (key, int(src.ruleset), ah, names.get(ah, f"HV {ah}"), src.label))
        row = con.execute("SELECT last_modified FROM snapshots WHERE ah_key=? ORDER BY ts DESC LIMIT 1",
                          (key,)).fetchone()
        last = row[0] if row else None
        try:
            data, headers = api.get(f"{src.base}{ah}", src.ns, if_modified_since=last)
        except urllib.error.HTTPError as e:
            log(f"{key}: HTTP {e.code}")
            continue
        lm = headers.get("Last-Modified")
        if data is None or (lm and lm == last):
            log(f"{key}: pas de nouveau snapshot")
            continue
        auctions = list(data.get("auctions") or [])
        if "commodities" in data:  # les commodités (composants, conso…) sont servies à part
            try:
                c, _ = api.get(f"{src.base}{ah}/commodities", src.ns)
                auctions += c.get("auctions") or []
            except urllib.error.HTTPError as e:
                log(f"{key}: commodités HTTP {e.code}")
        ts = int(parsedate_to_datetime(lm).timestamp()) if lm else int(time.time())
        t0 = time.time()
        res = ingest(con, key, ts, auctions, lm)
        log(f"{key} ({names.get(ah, '')}): {res['auctions']} annonces, {res['items']} objets, "
            f"~{res['sold_est']} unités vendues depuis le dernier snapshot ({time.time() - t0:.1f}s)")
    fetch_items(api, con, src.ns)


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("--loop", action="store_true")
    ap.add_argument("--interval", type=int, default=600, help="secondes entre deux vérifications")
    args = ap.parse_args()

    src = Source()
    api = BlizzardAPI()
    con = connect()
    while True:
        try:
            collect_once(api, con, src)
        except Exception as e:  # on ne veut pas que la boucle meure pour une erreur réseau
            if not args.loop:
                raise
            log(f"Erreur : {e!r}")
        if not args.loop:
            break
        time.sleep(args.interval)


if __name__ == "__main__":
    main()
