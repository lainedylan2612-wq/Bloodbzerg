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
import json
import math
import random
import statistics
from collections import defaultdict
from datetime import date, timedelta
from pathlib import Path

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


# ------------------------------------------------------------------ onglet Trading (acheter la nuit, revendre le soir)
# Un cycle = la nuit (21 h la veille -> 5 h, heure de Paris) puis la fin d'après-midi (15 h -> 21 h) du même jour.
# Gain du cycle = prix min médian du soir x 0,95 (commission) / prix min médian de la nuit - 1.
# Retenu : gain positif dans au moins 4 des 7 derniers cycles (5 hors consommables et composants), gain médian >= 3 %, >= 50 po échangées / jour, >= 10 pa.
# Prix de revente visé : médiane des 3 derniers soirs, sans dépasser le dernier soir (sinon, après un krach, il reste
# trop haut). Prix d'achat max : laisse 10 % net à ce prix de revente.
# Test du 18/12/2026, à l'aveugle (objets choisis avec les 7 jours d'avant, mesurés le lendemain, du 12 au 18/12) :
# 191 achats, 76 % gagnants, médiane +13 % net, perte de plus de 5 % dans 19 % des cas (pire : -43 %).
# Consommables : 70 % gagnants (84) ; leurs composants : 71 % (56) ; autres : 90 % (51, surtout des caisses de livraison).
# Même prix max sans choisir les objets : environ 56 %. Légèrement optimiste (réglages choisis sur ces mêmes jours),
# une seule période de marché : À REVÉRIFIER avec plus de recul.
NIGHT_CYCLES = 7
NIGHT_MIN_WINS = {1: 4, 2: 4, 3: 5}   # par nature (voir night_items) : plus exigeant hors consommables
NIGHT_MIN_GAIN = 0.03
NIGHT_MARGIN = 0.10
NIGHT_MIN_GOLD = 50 * 10000      # or échangé par jour (cuivre), sur 3 jours
NIGHT_MIN_PRICE = 1000           # 10 pa
NIGHT_MIN_SALES = 10             # ventes par soir (15 h -> 21 h)
NIGHT_BUY = (-3, 5)              # heures par rapport à minuit (Paris)
NIGHT_SELL = (15, 21)
NIGHT_MIN_OBS = (3, 2)           # relevés minimum : nuit, soir
# recette, quête, divers ; armes et armures (des variantes de valeur très différente partagent le même id)
NIGHT_SKIP_CLASSES = (2, 4, 9, 12, 15)

# consommables que le jeu range dans l'artisanat : runes, huiles et pierres d'arme
NIGHT_ALSO = {20520, 12662, 3824, 3829, 20744, 20745, 20746, 20747, 20748, 20749, 20750,
              2862, 2863, 2871, 7964, 12404, 18262, 3239, 3240, 3241, 7965, 12643}
NIGHT_NOT = "Waylaid Crate"      # caisses de livraison : « consommable » pour le jeu, rangées ici dans « autre »


def night_items(con):
    """{id: nature} : 1 = consommable, 2 = composant d'une recette de consommable (ou composant de ce composant),
    3 = autre. Les recettes viennent de bz/recipes.json (voir recipes.py)."""
    recipes = {int(k): v for k, v in
               json.loads((Path(__file__).parent / "recipes.json").read_text(encoding="utf-8")).items()}
    rows = con.execute("SELECT id, name, class_id, quality FROM items WHERE class_id IS NOT NULL").fetchall()
    cons = {r[0] for r in rows if (r[2] == 0 or r[0] in NIGHT_ALSO) and not (r[1] or "").startswith(NIGHT_NOT)}
    mats = {m for i in cons for m in recipes.get(i, ())}
    mats |= {m for i in mats for m in recipes.get(i, ())}
    return {r[0]: 1 if r[0] in cons else 2 if r[0] in mats else 3 for r in rows
            if r[3] != "POOR" and r[2] not in NIGHT_SKIP_CLASSES}


def night_trades(con, ah, now):
    """{id: (cycles gagnants sur 7, gain net médian, prix d'achat max, prix de revente visé, ventes par soir, nature)}.
    N'utilise que les relevés jusqu'à `now` (on peut donc rejouer le passé)."""
    # cycles terminés où l'HV a été relevée assez souvent (une panne de collecte ne vide pas la liste)
    scans = [r[0] for r in con.execute("SELECT ts FROM snapshots WHERE ah_key=? AND ts>? AND ts<=?",
                                       (ah, now - 12 * 86400, now))]
    today, days = datetime.fromtimestamp(now, TZ).date(), []
    for back in range(11):
        d0 = _ts(today - timedelta(days=back))
        if d0 + NIGHT_SELL[1] * 3600 > now:
            continue  # soirée pas terminée
        n = [sum(d0 + a * 3600 <= t < d0 + b * 3600 for t in scans) for a, b in (NIGHT_BUY, NIGHT_SELL)]
        if n[0] >= NIGHT_MIN_OBS[0] and n[1] >= NIGHT_MIN_OBS[1]:
            days.append(d0)
        if len(days) == NIGHT_CYCLES:
            break
    if len(days) < NIGHT_CYCLES:
        return {}
    kinds = night_items(con)
    buy, sell = defaultdict(lambda: defaultdict(list)), defaultdict(lambda: defaultdict(list))
    evening, sold3, price3, tonight = defaultdict(int), defaultdict(int), defaultdict(list), defaultdict(list)
    tonight0 = _ts(today) + NIGHT_SELL[0] * 3600
    if _ts(today) == days[0]:  # soirée du jour terminée : déjà dans les cycles
        tonight0 = now + 1
    for iid, ts, mn, sold in con.execute(
            """SELECT item_id, ts, min_unit, sold_qty_est FROM item_stats
               WHERE ah_key=? AND ts>=? AND ts<=? AND min_unit>0""",
            (ah, min(days[-1] + NIGHT_BUY[0] * 3600, now - 3 * 86400), now)):
        if iid not in kinds:
            continue
        for k, d0 in enumerate(days):
            h = (ts - d0) / 3600
            if NIGHT_BUY[0] <= h < NIGHT_BUY[1]:
                buy[iid][k].append(mn)
            elif NIGHT_SELL[0] <= h < NIGHT_SELL[1]:
                sell[iid][k].append(mn)
                evening[iid] += sold or 0
        if ts >= tonight0:
            tonight[iid].append(mn)
        if ts > now - 3 * 86400:
            sold3[iid] += sold or 0
            price3[iid].append(mn)
    out = {}
    for iid, b in buy.items():
        s = sell.get(iid, {})
        if any(len(b.get(k, ())) < NIGHT_MIN_OBS[0] or len(s.get(k, ())) < NIGHT_MIN_OBS[1]
               for k in range(NIGHT_CYCLES)) or not price3[iid]:
            continue
        price = statistics.median(price3[iid])
        if price < NIGHT_MIN_PRICE or sold3[iid] / 3 * price < NIGHT_MIN_GOLD:
            continue
        ev = [statistics.median(s[k]) for k in range(NIGHT_CYCLES)]
        gains = [ev[k] * AH_CUT / statistics.median(b[k]) - 1 for k in range(NIGHT_CYCLES)]
        wins, gain = sum(g > 0 for g in gains), statistics.median(gains)
        if wins < NIGHT_MIN_WINS[kinds[iid]] or gain < NIGHT_MIN_GAIN or evening[iid] / NIGHT_CYCLES < NIGHT_MIN_SALES:
            continue
        target = min(statistics.median(ev[:3]), ev[0])
        if len(tonight[iid]) >= NIGHT_MIN_OBS[1]:  # soirée en cours : un krach du jour compte tout de suite
            target = min(target, statistics.median(tonight[iid]))
        out[iid] = (wins, gain, target * AH_CUT / (1 + NIGHT_MARGIN), target, evening[iid] / NIGHT_CYCLES,
                    kinds[iid])
    return out


# ------------------------------------------------------------------ onglet Trading, groupe « En test »
# Rythme hebdomadaire : consommables et composants achetés le samedi (creux), revendus le mardi-mercredi (raids EU).
# Test du 18/12/2026, objets choisis sur 2 semaines et jugés sur la 3e : +17 % net en médiane et 72 % de gagnants pour
# les consommables, +9 % et 62 % pour les composants. Acheter le vendredi ou revendre le vendredi : perdant. Choisir des
# jours différents pour chaque objet : perdant aussi (-6 %), d'où un seul rythme pour tous.
# 3 semaines de recul seulement : À REVÉRIFIER, d'où « En test ».
WEEK_CYCLES = 3                  # cycles regardés ; ceux trop peu relevés sont ignorés
WEEK_MIN_CYCLES = 2
WEEK_MIN_OBS = 8                 # relevés minimum à l'achat et à la revente (les vieux jours n'en gardent qu'un)
WEEK_MIN_GAIN = 0.03             # gain net de CHACUN des cycles
WEEK_MAX = 80                    # les plus gros marchés seulement
WEEK_BUY, WEEK_SELL = (0,), (3, 4)  # jours comptés depuis le samedi
WEEK_MARGIN = 0.05               # marge nette minimum au prix d'achat max


def week_trades(con, ah, now):
    """{id: (gain net médian, gain net du moins bon cycle, prix d'achat max, revente visée, ventes par jour)}.
    Revente visée = niveau des 12 dernières heures x la hausse du moins bon des cycles, sans dépasser le dernier
    mardi-mercredi ; prix max = ce niveau, ou moins s'il ne laisse pas la marge minimum."""
    day, cycles = datetime.fromtimestamp(now, TZ).date(), []
    sat = day - timedelta(days=(day.weekday() - 5) % 7)
    while len(cycles) < WEEK_CYCLES:
        if _ts(sat + timedelta(days=WEEK_SELL[-1] + 1)) <= now:  # mercredi terminé
            cycles.append(sat)
        sat -= timedelta(days=7)
    kinds = {i for i, k in night_items(con).items() if k in (1, 2)}
    slot = {}
    for k, s in enumerate(cycles):
        for d, side in [(d, 0) for d in WEEK_BUY] + [(d, 1) for d in WEEK_SELL]:
            slot[s + timedelta(days=d)] = (k, side, d)
    prices = defaultdict(lambda: defaultdict(list))  # objet -> (cycle, achat/vente, jour) -> prix min
    recent, sold = defaultdict(list), defaultdict(int)
    for d, key in slot.items():
        a, b = _ts(d), _ts(d + timedelta(days=1))
        for iid, mn in con.execute("""SELECT item_id, min_unit FROM item_stats
                                      WHERE ah_key=? AND ts>=? AND ts<? AND min_unit>0""", (ah, a, b)):
            if iid in kinds:
                prices[iid][key].append(mn)
    for iid, ts, mn, s in con.execute("""SELECT item_id, ts, min_unit, sold_qty_est FROM item_stats
                                         WHERE ah_key=? AND ts>? AND ts<=? AND min_unit>0""", (ah, now - 7 * 86400, now)):
        if iid in kinds:
            sold[iid] += s or 0
            if ts > now - 12 * 3600:
                recent[iid].append(mn)
    out = {}
    for iid, p in prices.items():
        if not recent[iid]:
            continue
        ratios, last = [], None
        for k in range(WEEK_CYCLES):
            buy, sell = ([x for (c, sd, _), v in p.items() if c == k and sd == side for x in v] for side in (0, 1))
            if min(len(buy), len(sell)) >= WEEK_MIN_OBS:
                ratios.append(statistics.median(sell) / statistics.median(buy))
                last = last or statistics.median(sell)  # cycle le plus récent d'abord
        ref, per_day = statistics.median(recent[iid]), sold[iid] / 7
        if (len(ratios) < WEEK_MIN_CYCLES or min(ratios) * AH_CUT - 1 < WEEK_MIN_GAIN
                or ref < NIGHT_MIN_PRICE or per_day * ref < NIGHT_MIN_GOLD):
            continue
        target = min(ref * min(ratios), last)
        out[iid] = (statistics.median(ratios) * AH_CUT - 1, min(ratios) * AH_CUT - 1,
                    min(ref, target * AH_CUT / (1 + WEEK_MARGIN)), target, per_day)
    top = sorted(out, key=lambda i: -out[i][2] * out[i][4])[:WEEK_MAX]
    return {i: out[i] for i in top}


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
    La volatilité « 7 jours » (écart au niveau de la semaine) sert aux affaires : elle est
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
        out[iid] = (max(0.005, sigma_raw), ref48, kind, ratio,  # volatilité réelle
                    max(0.005, bs) if bs is not None else None)
    return out
