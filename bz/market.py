"""Outils d'analyse de marché : volatilité et affaires, choc d'offre, inflation du serveur.

Inflation (stable par construction) :
  pour chaque jour terminé J (heure de Paris), on prend un panier fixe pour ce calcul : les objets les plus
  échangés qui ont au moins 12 relevés le jour J et le jour J-7. Pour chacun, le rapport entre sa médiane
  des prix ce jour-là et celle de J-7. L'inflation sur 7 jours = la MÉDIANE de ces rapports.
  - comparaison directe J / J-7 (pas de chaînage jour par jour, qui dérive quand les prix bougent peu) ;
  - médiane des objets : quelques objets qui s'envolent ou s'effondrent ne la font pas bouger ;
  - prix médian des annonces (plus calme que le prix min) ;
  - valeur enregistrée une fois par jour et jamais recalculée : la série ne « bouge » pas après coup ;
  - fourchette de confiance à 90 % (rééchantillonnage du panier) : on sait à quel point s'y fier.
"""
import math
import random
import statistics
from collections import defaultdict
from datetime import date, timedelta

from .profile import START, TZ, _ts, datetime

BASKET = 300            # objets les plus échangés retenus pour l'indice
MIN_OBS = 12            # relevés minimum par objet et par jour
MIN_BASKET = 100        # en dessous, le jour n'est pas assez fiable : ignoré

SCHEMA = """
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS market_index (
    ah_key TEXT, day TEXT,           -- jour (heure de Paris)
    infl7 REAL,                      -- log(prix / prix 7 jours avant), médiane du panier
    n INTEGER,                       -- objets dans le panier
    lo REAL, hi REAL,                -- fourchette de confiance à 90 % de infl7
    up REAL,                         -- part des objets du panier en hausse de plus de 2 %
    PRIMARY KEY (ah_key, day)
);
"""


def _day_medians(con, ah, day):
    d0, d1 = _ts(day), _ts(day + timedelta(days=1))
    p = defaultdict(list)
    for iid, v in con.execute("""SELECT item_id, median_unit FROM item_stats
                                 WHERE ah_key=? AND ts>=? AND ts<? AND median_unit>0""", (ah, d0, d1)):
        p[iid].append(v)
    return {i: statistics.median(v) for i, v in p.items() if len(v) >= MIN_OBS}


def update_market(con, ah, log=print):
    con.executescript(SCHEMA)
    key = f"market_done_{ah}"
    row = con.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
    day = date.fromisoformat(row[0]) + timedelta(days=1) if row else START + timedelta(days=7)
    today = datetime.now(TZ).date()
    while day < today:
        now_p, old_p = _day_medians(con, ah, day), _day_medians(con, ah, day - timedelta(days=7))
        common = [i for i in now_p if i in old_p]
        sold = dict(con.execute("""SELECT item_id, SUM(sold_qty_est) FROM item_stats
                                   WHERE ah_key=? AND ts>=? AND ts<? GROUP BY item_id""",
                                (ah, _ts(day - timedelta(days=6)), _ts(day + timedelta(days=1)))))
        basket = sorted(common, key=lambda i: -(sold.get(i) or 0))[:BASKET]
        with con:
            if len(basket) >= MIN_BASKET:
                rel = [math.log(now_p[i] / old_p[i]) for i in basket]
                infl = statistics.median(rel)
                rng = random.Random(day.toordinal())  # reproductible
                boot = sorted(statistics.median(rng.choices(rel, k=len(rel))) for _ in range(300))
                lo, hi = boot[15], boot[284]
                up = sum(r > 0.02 for r in rel) / len(rel)
                con.execute("INSERT OR REPLACE INTO market_index VALUES (?,?,?,?,?,?,?)",
                            (ah, day.isoformat(), infl, len(basket), lo, hi, up))
                log(f"Indice du marché : {day:%d/%m} {(math.exp(infl) - 1) * 100:+.1f} % sur 7 j "
                    f"[{(math.exp(lo) - 1) * 100:+.1f} ; {(math.exp(hi) - 1) * 100:+.1f}] ({len(basket)} objets)")
            else:
                log(f"Indice du marché : {day:%d/%m} ignoré (panier trop petit : {len(basket)})")
            con.execute("INSERT OR REPLACE INTO settings VALUES (?, ?)", (key, day.isoformat()))
        day += timedelta(days=1)


def export_market(con, ah):
    """{"infl7": %, "infl14": %, "series": [(jour, % sur 7 j), ...]} ou None."""
    try:
        rows = con.execute("SELECT day, infl7, lo, hi, up FROM market_index WHERE ah_key=? ORDER BY day",
                           (ah,)).fetchall()
    except Exception:
        return None
    if not rows:
        return None
    by = {r[0]: r[1] for r in rows}
    last = date.fromisoformat(rows[-1][0])
    infl14 = None
    prev = by.get((last - timedelta(days=7)).isoformat())
    if prev is not None:
        infl14 = (math.exp(rows[-1][1] + prev) - 1) * 100
    pct = lambda v: (math.exp(v) - 1) * 100
    return {"day": rows[-1][0], "infl7": pct(rows[-1][1]), "infl14": infl14,
            "lo": pct(rows[-1][2]), "hi": pct(rows[-1][3]), "up": rows[-1][4] * 100,
            "series": [(r[0], pct(r[1])) for r in rows[-60:]]}


# ------------------------------------------------------------------ refuges contre l'inflation
# Un refuge doit avoir SUIVI le marché, deux semaines d'affilée (chaque semaine compte séparément) :
# sa hausse sur la semaine >= 60 % de celle du marché (en baisse : pas plus de 40 % pire que lui),
# et pas plus du double + 5 points (un objet qui s'envole n'est pas un refuge : il peut retomber aussi vite).
# Niveau d'une semaine = médiane des prix min relevés sur 24 h ; marché = médiane des 300 objets les plus
# échangés (même mesure). Filtres : vrai marché (>= 50 po échangées / jour), >= 10 pa pièce (sinon le prix
# avance par paliers de 1 pc), ni gris ni recette / quête / divers, volatilité <= 15 %.
REFUGE_FOLLOW = 0.6
REFUGE_MIN_GOLD = 50 * 10000     # or échangé par jour (cuivre)
REFUGE_MIN_PRICE = 1000          # 10 pa
REFUGE_MAX_VOL = 0.15
REFUGE_OVER = 0.05                # marge au-dessus du double de la hausse du marché
REFUGE_SKIP_CLASSES = (9, 12, 15)  # recette, quête, divers (classes de l'API Blizzard)
REFUGE_MIN_OBS = 3               # relevés minimum dans chaque fenêtre de 24 h (3 scans/jour au début de la base)


def refuges(con, ah, now, current, liq, ana):
    """({id: hausse sur 14 j}, hausse du marché sur 14 j) ; ({}, None) si pas assez de recul.
    current = {id: prix min actuel} ; liq = liquidity() ; ana = analyse()."""
    windows = ((now - 14 * 86400, now - 13 * 86400), (now - 7.5 * 86400, now - 6.5 * 86400), (now - 86400, now + 1))
    obs = [defaultdict(list) for _ in windows]
    for iid, ts, mn in con.execute("""SELECT item_id, ts, min_unit FROM item_stats
                                      WHERE ah_key=? AND ts>=? AND min_unit>0""", (ah, windows[0][0])):
        for k, (a, b) in enumerate(windows):
            if a <= ts < b:
                obs[k][iid].append(mn)
    lvl = {i: [statistics.median(o[i]) for o in obs] for i in obs[0]
           if all(len(o.get(i, ())) >= REFUGE_MIN_OBS for o in obs)}
    sold = {i: (v[1] if v else 0) for i, v in liq.items()}
    basket = sorted(lvl, key=lambda i: -sold.get(i, 0))[:BASKET]
    if len(basket) < MIN_BASKET:
        return {}, None
    mk = [statistics.median(lvl[i][k + 1] / lvl[i][k] - 1 for i in basket) for k in (0, 1)]
    skip = {r[0] for r in con.execute("SELECT id FROM items WHERE quality='POOR' OR class_id IN (%s)"
                                      % ",".join("?" * len(REFUGE_SKIP_CLASSES)), REFUGE_SKIP_CLASSES)}
    out = {}
    for iid, (p0, p1, p2) in lvl.items():
        cur = current.get(iid)
        if not cur or cur < REFUGE_MIN_PRICE or iid in skip:
            continue
        lq, an = liq.get(iid), ana.get(iid)
        if not lq or lq[1] * cur < REFUGE_MIN_GOLD or not an or an[0] > REFUGE_MAX_VOL:
            continue
        weeks = (p1 / p0 - 1, p2 / p1 - 1)
        # chaque semaine : au moins 60 % de la hausse du marché, au plus le double (+5 points) : suivre, pas s'envoler
        if all(mk[k] - (1 - REFUGE_FOLLOW) * abs(mk[k]) <= weeks[k] <= mk[k] + abs(mk[k]) + REFUGE_OVER
               for k in (0, 1)):
            out[iid] = p2 / p0 - 1
    return out, (1 + mk[0]) * (1 + mk[1]) - 1


# ------------------------------------------------------------------ pénurie (choc d'offre)
# Test du 11/12/2026 (11 jours de relevés horaires, 5,5 jours testables, une seule période d'inflation) :
# consommable dont le stock est tombé sous 50 % de sa moyenne 7 j, avec moins de 30 % des annonces habituelles
# et un prix pas encore monté (≤ +5 % vs 7 j) → rentable 24 h plus tard (hausse > 5,3 %, commission couverte)
# dans 76 % des cas, perte de plus de 5 % dans 8 %. À REVÉRIFIER avec plus de recul (voir la mémoire du projet).
SHORT_STOCK = 0.5       # stock en vente / moyenne 7 j
SHORT_SELLERS = 0.3     # annonces / moyenne 7 j
SHORT_MAX_RISE = 0.05   # prix (médiane du min sur 3 h) vs médiane des 7 j : pas encore monté
SHORT_MIN_GOLD = 50 * 10000
SHORT_MIN_OBS = 100     # relevés sur 7 j
SHORT_MIN_AGE = 5 * 86400


def shortages(con, ah, now, liq):
    """{id: (stock / moyenne 7 j, annonces / moyenne 7 j)} des consommables en pénurie (règle ci-dessus).
    Seuls les objets encore en vente au dernier relevé comptent (sinon rien à acheter)."""
    cons = {r[0] for r in con.execute("SELECT id FROM items WHERE class_id=0")}
    rows = defaultdict(list)
    for iid, ts, mn, q, na in con.execute(
            """SELECT item_id, ts, min_unit, qty, n_auctions FROM item_stats
               WHERE ah_key=? AND ts>=? AND min_unit>0 ORDER BY ts""", (ah, now - 7 * 86400)):
        if iid in cons:
            rows[iid].append((ts, mn, q or 0, na or 0))
    out = {}
    for iid, v in rows.items():
        if len(v) < SHORT_MIN_OBS + 1 or v[-1][0] < now - 1800:
            continue
        past, cur = v[:-1], v[-1]
        avg_q = sum(x[2] for x in past) / len(past)
        avg_n = sum(x[3] for x in past) / len(past)
        if avg_q <= 0 or avg_n <= 0:
            continue
        r, nr = cur[2] / avg_q, cur[3] / avg_n
        if r >= SHORT_STOCK or nr >= SHORT_SELLERS:
            continue
        recent = [x[1] for x in v if x[0] >= now - 3 * 3600]
        before = [x[1] for x in v if x[0] < now - 3 * 3600]
        if not recent or not before:
            continue
        price = statistics.median(recent)
        if price / statistics.median(before) - 1 > SHORT_MAX_RISE:
            continue
        lq = liq.get(iid)
        if not lq or lq[1] * price < SHORT_MIN_GOLD:
            continue
        first = con.execute("SELECT MIN(ts) FROM item_stats WHERE ah_key=? AND item_id=?", (ah, iid)).fetchone()[0]
        if first is None or now - first < SHORT_MIN_AGE:  # objet trop récent dans la base : moyenne 7 j incomplète
            continue
        out[iid] = (r, nr)
    return out


# ------------------------------------------------------------------ volatilité, affaires, choc d'offre

SIGMA_FLOOR = 0.05      # volatilité minimale (5 %) : un objet ultra stable ne déclenche pas d'affaire pour 1 pc
Z_DEAL = 2.0            # « anormalement bas » = 2 écarts types sous la référence
AH_CUT = 0.95           # commission de l'HV
DEAL_KIND = {"decrochage": 1, "baisse": 2}


def band_sigma(pts):
    """Volatilité « de la bande » : écart typique de chaque relevé à son niveau des 48 h précédentes
    (médiane des tranches de 6 h). Un changement de palier ne pèse que le temps que ce niveau le rattrape,
    au lieu de gonfler toute la semaine comme l'écart au niveau moyen des 7 jours."""
    slots = defaultdict(list)
    for t, m in pts:
        slots[t // 21600].append(math.log(m))
    smed = {k: statistics.median(v) for k, v in slots.items()}
    res = []
    for t, m in pts:
        k = t // 21600
        ref = [smed[j] for j in range(k - 8, k) if j in smed]
        if len(ref) >= 3:
            res.append(math.log(m) - statistics.median(ref))
    if len(res) < 12:
        return None
    c = statistics.median(res)
    return 1.4826 * statistics.median(abs(x - c) for x in res)


def analyse(con, ah, now, current):
    """Pour chaque objet en vente : (volatilité, référence 48 h, type d'affaire, rapport de stock sur 24 h,
    volatilité de la bande). current = {id: prix min actuel}.
    La volatilité « 7 jours » (écart au niveau de la semaine) sert aux affaires et aux refuges : elle est
    prudente après un changement de palier (testé : meilleures affaires). La bande grise de la courbe utilise
    band_sigma, qui ne s'emballe pas quand le prix change durablement de niveau."""
    mins, qty = defaultdict(list), defaultdict(list)
    for iid, ts, mn, q in con.execute(
            """SELECT item_id, ts, min_unit, qty FROM item_stats
               WHERE ah_key=? AND ts>? AND min_unit>0 ORDER BY ts""", (ah, now - 7 * 86400)):
        mins[iid].append((ts, mn))
        qty[iid].append((ts, q or 0))
    out = {}
    for iid, cur in current.items():
        pts = mins.get(iid)
        if not cur or not pts or len(pts) < 24:
            continue
        logs = [math.log(m) for _, m in pts]
        med = statistics.median(logs)
        sigma_raw = 1.4826 * statistics.median(abs(x - med) for x in logs)  # écart type robuste
        sigma = max(SIGMA_FLOOR, sigma_raw)
        ref7 = math.exp(med)
        last48 = [m for t, m in pts if t > now - 48 * 3600 and t < now]
        ref48 = statistics.median(last48) if len(last48) >= 6 else None
        kind = 0
        if ref48:
            z7 = (math.log(cur) - med) / sigma
            z48 = (math.log(cur) - math.log(ref48)) / sigma
            if z48 <= -Z_DEAL and z7 <= -Z_DEAL and ref48 * AH_CUT > cur:
                kind = DEAL_KIND["decrochage"]      # chute récente d'un prix jusque-là normal
            elif z7 <= -Z_DEAL and ref48 < ref7 * 0.85:
                # bas par rapport à la semaine mais déjà bas depuis 48 h : vérifie que c'est une vraie pente
                days = defaultdict(list)
                for t, m in pts:
                    days[(now - t) // 86400].append(m)
                daily = [statistics.median(days[k]) for k in sorted(days, reverse=True)]  # du plus ancien au récent
                if len(daily) >= 5 and statistics.median(daily[-3:]) < statistics.median(daily[:3]) * 0.85:
                    kind = DEAL_KIND["baisse"]
        # choc d'offre : stock actuel vs il y a ~24 h
        ratio = None
        q = qty.get(iid) or []
        if q:
            q_now = q[-1][1]
            old = [v for t, v in q if now - 27 * 3600 <= t <= now - 21 * 3600]
            if old and statistics.median(old) >= 10:
                ratio = q_now / statistics.median(old)
        bs = band_sigma(pts)
        out[iid] = (max(0.005, sigma_raw), ref48, kind, ratio,  # volatilité réelle (refuges)
                    max(0.005, bs) if bs is not None else None)
    return out
