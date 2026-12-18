"""Exporte la base en site statique (GitHub Pages) + Data.lua pour l'addon.

  python export.py            # écrit dans ./site
  python export.py --out dossier
"""
import argparse
import json
import shutil
import sys
import time
from collections import defaultdict
from pathlib import Path

from bz.api import ROOT
from bz.db import connect
from bz.profile import export_profiles
from bz.market import analyse, export_market, night_trades, shortages, week_trades

BUCKETS = 100  # les historiques d'objets sont regroupés en 100 fichiers (id % 100)
SITE_HISTORY_DAYS = 90


def dump(path: Path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")


def export(out: Path, db=None):
    import server  # réutilise exactement les requêtes du serveur local
    server.DB_PATH = db
    con = connect(db)

    if out.exists():
        shutil.rmtree(out)
    (out / "api").mkdir(parents=True)

    html = (ROOT / "static" / "index.html").read_text(encoding="utf-8")
    html = html.replace("<head>", "<head>\n<script>window.BZ_STATIC = true;</script>", 1)
    (out / "index.html").write_text(html, encoding="utf-8")
    (out / ".nojekyll").write_text("")

    meta = server.api_meta({})
    meta["generated"] = int(time.time())
    dump(out / "api" / "meta.json", meta)

    lua_houses = []
    for h in meta["houses"]:
        ah = h["key"]
        board = server.api_board({"ah": ah})
        dump(out / "api" / "board" / f"{ah}.json", board)
        if not board["ts"]:
            continue

        # historiques + carnets d'ordres, regroupés par paquet d'objets
        since = board["ts"] - SITE_HISTORY_DAYS * 86400
        buckets = defaultdict(dict)
        info = {r["id"]: r for r in con.execute("SELECT id, name, quality, icon FROM items")}
        for r in con.execute("""SELECT item_id, ts, min_unit, median_unit, qty, n_auctions, sold_qty_est
                                FROM item_stats WHERE ah_key=? AND ts>=? ORDER BY item_id, ts""", (ah, since)):
            e = buckets[r[0] % BUCKETS].setdefault(r[0], {"h": [], "b": []})
            e["h"].append(list(r[1:]))
        for r in con.execute("""SELECT item_id, unit_price, SUM(quantity), COUNT(*) FROM live_auctions
                                WHERE ah_key=? AND unit_price>0 GROUP BY item_id, unit_price
                                ORDER BY item_id, unit_price""", (ah,)):
            e = buckets[r[0] % BUCKETS].setdefault(r[0], {"h": [], "b": []})
            if len(e["b"]) < 60:
                e["b"].append(list(r[1:]))
        for b, items in buckets.items():
            for iid, e in items.items():
                i = info.get(iid)
                e["i"] = [i["name"], i["quality"], i["icon"]] if i else [None, None, None]
            dump(out / "api" / "items" / ah / f"{b}.json", items)

        board["min7"] = typical_min(con, ah, board["ts"])
        board["liq"] = liquidity(con, ah, board["ts"])
        board["prof"] = export_profiles(con, ah, {r["id"] for r in board["rows"]})
        board["ana"] = analyse(con, ah, board["ts"], {r["id"]: r["min"] for r in board["rows"]})
        board["market"] = export_market(con, ah)
        board["night"] = night_trades(con, ah, board["ts"])
        board["week"] = week_trades(con, ah, board["ts"])
        board["short"] = shortages(con, ah, board["ts"], board["liq"])
        lua_houses.append((h, board, addon_history(con, ah, board["ts"])))

    ids = set()
    for _, board, hist in lua_houses:
        ids.update(r["id"] for r in board["rows"])
        ids.update(hist)
    names = {r[0]: (r[1], QUALITY.get(r[2], 1)) for r in con.execute("SELECT id, name, quality FROM items")
             if r[0] in ids and r[1]}
    write_lua(out / "Data.lua", lua_houses, names)
    write_history_lua(out / "History.lua", lua_houses)
    con.close()
    return meta


def lua_str(s):
    return '"' + str(s or "").replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ") + '"'


ADDON_HISTORY_DAYS = 730
# finesse de la courbe selon l'âge du point : plus on remonte, plus les points sont espacés.
# L'historique est dans un addon à part (BZTerminal_History), chargé à la première ouverture d'un graphique :
# il ne ralentit pas la connexion, d'où le point par heure (la base garde les relevés horaires 21 jours).
ADDON_STEPS = ((14, 3600),           # 14 derniers jours : un point par heure
               (30, 6 * 3600),       # jusqu'à 30 jours : un point toutes les 6 h
               (90, 86400),          # jusqu'à 90 jours : un point par jour
               (365, 3 * 86400),     # jusqu'à 1 an : un point tous les 3 jours
               (None, 7 * 86400))    # au-delà : un point par semaine


def b36(n):
    n = int(n)
    s = ""
    while True:
        n, r = divmod(n, 36)
        s = "0123456789abcdefghijklmnopqrstuvwxyz"[r] + s
        if not n:
            return s


def typical_min(con, ah, now, days=7):
    """Prix min « habituel » : médiane des prix min relevés sur `days` jours (sert à repérer les affaires)."""
    mins = defaultdict(list)
    for iid, mn in con.execute("SELECT item_id, min_unit FROM item_stats WHERE ah_key=? AND ts>? AND min_unit>0",
                               (ah, now - days * 86400)):
        mins[iid].append(mn)
    out = {}
    for iid, v in mins.items():
        v.sort()
        n = len(v)
        out[iid] = v[n // 2] if n % 2 else (v[n // 2 - 1] + v[n // 2]) // 2
    return out


SPIKE_RATIO = 2   # un point plus de 2 fois au-dessus de ses deux voisins est un pic


def drop_spikes(rows):
    """Retire les pics isolés du prix (rows = [[ts, prix, stock], ...], modifié sur place).
    Quand quelqu'un rachète tout le stock, il ne reste qu'une poignée d'annonces hors de prix
    pendant une heure (ex. Fel Leather à 4 po au lieu de 0,11 po) : ce n'est pas le prix du marché.
    Un point plus de SPIKE_RATIO fois au-dessus de ses deux voisins reprend le prix du point
    précédent. Les creux sont gardés (ce sont de vraies affaires), le dernier point (prix actuel) aussi."""
    prices = [r[1] for r in rows]
    for i in range(1, len(rows) - 1):
        if prices[i] > SPIKE_RATIO * max(prices[i - 1], prices[i + 1]):
            rows[i][1] = rows[i - 1][1]


def addon_history(con, ah, now):
    """Historique compact par objet : "age:min:stock;..." en base 36, du plus ancien au plus récent.
    age = heures avant `now` ; créneaux de plus en plus larges avec l'âge (voir ADDON_STEPS).
    stock = unités en vente (médiane du créneau).
    Un champ vide reprend le point précédent : âge vide = 1 h de moins, prix ou stock vide = inchangé
    (les deux-points inutiles en fin de point sont retirés ; « ; ; » = une heure plus tard, rien n'a bougé)."""
    pts = defaultdict(dict)  # item -> créneau -> [ts_max, [prix min], [stock]]
    for iid, ts, mn, q in con.execute(
            """SELECT item_id, ts, min_unit, qty FROM item_stats
               WHERE ah_key=? AND ts>=? AND min_unit>0 ORDER BY ts""", (ah, now - ADDON_HISTORY_DAYS * 86400)):
        age = now - ts
        step = next(s for d, s in ADDON_STEPS if d is None or age < d * 86400)
        p = pts[iid].setdefault((step, ts // step), [ts, [], []])
        p[0] = ts
        p[1].append(mn)
        if q is not None:
            p[2].append(q)
    hist = {}
    for iid, buckets in pts.items():
        if len(buckets) < 2:
            continue
        rows = []
        for (step, _), (ts, mins, qtys) in sorted(buckets.items(), key=lambda kv: kv[1][0]):
            # créneaux courts : le plus bas ; créneaux longs : la médiane (niveau typique, pas un creux isolé)
            mn = min(mins) if step <= 86400 else sorted(mins)[len(mins) // 2]
            st = sorted(qtys)[len(qtys) // 2] if qtys else None
            rows.append([ts, mn, st])
        drop_spikes(rows)
        out = []
        pa = pm = ps = None
        for ts, mn, st in rows:
            age = round((now - ts) / 3600)
            fa = "" if pa is not None and age == pa - 1 else b36(age)
            fm = "" if mn == pm else b36(mn)
            fs = "" if st is None or st == ps else b36(st)
            out.append(fa + (":" + fm if fm or fs else "") + (":" + fs if fs else ""))
            pa, pm = age, mn
            if st is not None:
                ps = st
        hist[iid] = ";".join(out)
    return hist


def write_history_lua(path: Path, houses):
    """Historique des prix pour l'addon BZTerminal_History (chargé à la demande) :
    BZT_HIST = { generated, houses = { [hv] = { ts, hist = { [id] = "..." } } } } (format : addon_history)."""
    lines = ["-- Généré automatiquement par BZ Terminal, ne pas modifier.", "BZT_HIST = {",
             f"  generated = {int(time.time())},", "  houses = {"]
    for h, board, hist in houses:
        lines.append(f"    [{lua_str(h['key'])}] = {{ ts = {board['ts']}, hist = {{")
        for iid in sorted(hist):
            lines.append(f'      [{iid}]="{hist[iid]}",')
        lines.append("    } },")
    lines += ["  },", "}", ""]
    path.write_text("\n".join(lines), encoding="utf-8")

LIQ_DAYS = 7
SALES_FIX_TS = 1796570000  # 06/12/2026 : l'estimation des ventes ignore désormais les re-mises en vente


def liquidity(con, ah, now, days=LIQ_DAYS):
    """Liquidité par objet sur `days` jours : (note, ventes/jour, % de tranches de 6 h avec vente, stock moyen).
    Note : 0 = morte, 1 = lente, 2 = liquide, 3 = très liquide.
    Combine la régularité (part des tranches de 6 h avec au moins une vente) et la rotation
    (part du stock en vente qui part chaque jour)."""
    since = now - days * 86400
    if now - SALES_FIX_TS >= 86400:  # ventes estimées sans les re-mises en vente : seulement depuis le correctif
        since = max(since, SALES_FIX_TS)
        days = (now - since) / 86400
    slots = {ts // 21600 for (ts,) in con.execute("SELECT ts FROM snapshots WHERE ah_key=? AND ts>?", (ah, since))}
    if not slots:
        return {}
    active, sold, qty = defaultdict(set), defaultdict(int), defaultdict(list)
    for iid, ts, q, s in con.execute(
            "SELECT item_id, ts, qty, sold_qty_est FROM item_stats WHERE ah_key=? AND ts>?", (ah, since)):
        if s:
            active[iid].add(ts // 21600)
            sold[iid] += s
        if q:
            qty[iid].append(q)
    out = {}
    for iid in set(qty) | set(active):
        reg = len(active[iid]) / len(slots)
        stock = sum(qty[iid]) / len(qty[iid]) if qty[iid] else 0
        turn = sold[iid] / days / stock if stock else 0
        lvl = (3 if reg >= LIQ_REG[3] and turn >= LIQ_TURN[3] else
               2 if reg >= LIQ_REG[2] and turn >= LIQ_TURN[2] else
               1 if reg > 0 else 0)
        out[iid] = (lvl, sold[iid] / days, reg, stock)
    return out


LIQ_REG = {3: 0.80, 2: 0.50}    # seuils de régularité (part des tranches de 6 h avec au moins une vente)
LIQ_TURN = {3: 0.30, 2: 0.10}   # seuils de rotation (part du stock vendue par jour) ; recalibrés le 09/12


QUALITY = {"POOR": 0, "COMMON": 1, "UNCOMMON": 2, "RARE": 3, "EPIC": 4, "LEGENDARY": 5, "ARTIFACT": 6,
           "HEIRLOOM": 7}


def write_lua(path: Path, houses, names=None):
    """Données compactes pour l'addon : par objet {min, médiane, moy. médiane 7j, ventes 24h, min il y a 24h, min habituel 7j,
    liquidité 0-3, ventes/jour x10, % tranches 6 h avec vente, stock moyen,
    volatilité x1000, référence 48 h, affaire (1 décrochage / 2 baisse), stock vs 24 h x100 si >= x2, volatilité de la bande x1000, (16 : libre), pénurie : stock puis annonces en % de leur moyenne 7 j},
    l'indice du marché (market) et les noms {nom, qualité} pour la recherche.
    L'historique des prix (courbe) est à part : History.lua (voir write_history_lua)."""
    lines = ["-- Généré automatiquement par BZ Terminal, ne pas modifier.", "BZT_DATA = {",
             f"  generated = {int(time.time())},", "  names = {"]
    for iid in sorted(names or {}):
        name, q = names[iid]
        lines.append(f"    [{iid}]={{{lua_str(name)},{q}}},")
    lines += ["  },", "  houses = {"]
    for h, board, hist in houses:
        name = h["name"] or ""
        faction = "Horde" if "Horde" in name else "Alliance" if "Alliance" in name else "Neutral"
        mk = board.get("market")
        market = ""
        if mk:
            market = (f"market = {{ day = {lua_str(mk['day'])}, infl7 = {mk['infl7']:.1f}, lo = {mk['lo']:.1f}, "
                      f"hi = {mk['hi']:.1f}, up = {mk['up']:.0f}"
                      + (f", infl14 = {mk['infl14']:.1f}" if mk["infl14"] is not None else "") + " }, ")
        lines.append(f"    [{lua_str(h['key'])}] = {{ name = {lua_str(name)}, faction = {lua_str(faction)}, "
                     f"ts = {board['ts']}, {market}items = {{")
        min7, liq = board.get("min7", {}), board.get("liq", {})
        for r in board["rows"]:
            vals = [r["min"], r["med"], round(r["med7"]) if r["med7"] else None, r["sold24"], r["min_prev"],
                    min7.get(r["id"])]
            lq = liq.get(r["id"])
            # liquidité : note, ventes/jour x10, % de tranches de 6 h avec vente, stock moyen
            vals += [lq[0], round(lq[1] * 10), round(lq[2] * 100), round(lq[3])] if lq else [None] * 4
            # analyse : volatilité x1000, référence 48 h, affaire (1 décrochage, 2 baisse), stock vs 24 h x100,
            # volatilité de la bande grise x1000
            an = board.get("ana", {}).get(r["id"])
            if an:
                sigma, ref48, kind, ratio, bsig = an
                vals += [round(sigma * 1000), round(ref48) if ref48 else None, kind or None,
                         round(ratio * 100) if ratio and ratio >= 2 else None,
                         round(bsig * 1000) if bsig else None]
            # pénurie (voir bz/market.py shortages) : stock et annonces en % de la moyenne 7 j
            sh = board.get("short", {}).get(r["id"])
            if sh:
                vals += [None] * (16 - len(vals)) + [round(sh[0] * 100), round(sh[1] * 100)]
            while vals and vals[-1] is None:  # pas de « nil » inutiles en fin de liste
                vals.pop()
            lines.append(f"      [{r['id']}]={{{','.join('nil' if v is None else str(int(v)) for v in vals)}}},")
        lines.append("    }, prof = {")  # meilleur moment pour vendre (voir bz/profile.py)
        for iid, p in sorted(board.get("prof", {}).items()):
            lines.append(f'      [{iid}]="{p}",')
        # onglet Trading (voir bz/market.py night_trades) : cycles gagnants sur 7, gain net médian en pour mille,
        # prix d'achat max, prix de revente visé, ventes par soir, nature (1 consommable, 2 composant, 3 autre)
        lines.append("    }, night = {")
        for iid, (wins, gain, top, target, sales, kind) in sorted(board.get("night", {}).items()):
            lines.append(f"      [{iid}]={{{wins},{round(gain * 1000)},{int(top)},{round(target)},{round(sales)},{kind}}},")
        # onglet Trading, groupe « En test » (week_trades) : gain net médian puis du moins bon cycle (pour mille),
        # prix d'achat max, revente visée, ventes par jour
        lines.append("    }, week = {")
        for iid, (gain, worst, top, target, sales) in sorted(board.get("week", {}).items()):
            lines.append(f"      [{iid}]={{{round(gain * 1000)},{round(worst * 1000)},{int(top)},{round(target)},{round(sales)}}},")
        lines.append("    } },")
    lines += ["  },", "}", ""]
    path.write_text("\n".join(lines), encoding="utf-8")


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "site"))
    ap.add_argument("--db")
    args = ap.parse_args()
    t0 = time.time()
    meta = export(Path(args.out), args.db)
    print(f"Site exporté dans {args.out} ({len(meta['houses'])} HV, {time.time() - t0:.1f}s)")


if __name__ == "__main__":
    main()
