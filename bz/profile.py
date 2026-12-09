"""Profil « meilleur moment pour vendre ».

Pour chaque objet : écart moyen de son prix min selon le jour de la semaine et le moment de la journée
(heure de Paris), plus l'activité des acheteurs. Le profil est cumulé jour après jour, avant que la
compaction (au-delà de 14 jours) n'efface le détail heure par heure : il devient plus fiable chaque semaine.

Pour chaque jour terminé J et chaque objet :
  référence = médiane du prix min sur les 7 jours finissant avec J
  chaque relevé de J ajoute log(prix min / référence) à sa case (jour de semaine, tranche de 6 h)
"""
import math
import statistics
from collections import defaultdict
from datetime import date, datetime, time as dtime, timedelta
from datetime import tzinfo


class _Paris(tzinfo):
    """Heure de Paris (règles européennes : été du dernier dimanche de mars au dernier dimanche
    d'octobre, à 1 h UTC). Repli quand la base des fuseaux n'est pas installée (Windows)."""
    @staticmethod
    def _last_sunday(year, month):
        d = datetime(year, month + 1, 1) - timedelta(days=1) if month < 12 else datetime(year, 12, 31)
        return d - timedelta(days=(d.weekday() + 1) % 7)

    def _summer(self, utc_naive):
        y = utc_naive.year
        return (self._last_sunday(y, 3).replace(hour=1) <= utc_naive
                < self._last_sunday(y, 10).replace(hour=1))

    def utcoffset(self, dt):  # dt local : approximation suffisante pour l'heure de passage
        return timedelta(hours=2 if self._summer(dt.replace(tzinfo=None) - timedelta(hours=1)) else 1)

    def fromutc(self, dt):
        utc = dt.replace(tzinfo=None)
        return (utc + timedelta(hours=2 if self._summer(utc) else 1)).replace(tzinfo=self)

    def dst(self, dt):
        return self.utcoffset(dt) - timedelta(hours=1)

    def tzname(self, dt):
        return "Europe/Paris"


try:
    from zoneinfo import ZoneInfo
    TZ = ZoneInfo("Europe/Paris")
except Exception:  # pas de base des fuseaux horaires (Windows sans le paquet tzdata)
    TZ = _Paris()
START = date(2026, 11, 30)   # premier jour avec des scans horaires réguliers
CLIP = 0.7                   # un relevé ne peut pas peser plus de x2 / /2 (annonces aberrantes)
MIN_SCANS_PER_DAY = 12       # jour trop troué (maintenance longue…) : ignoré
MAX_DAYS_PER_RUN = 20

SCHEMA = """
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS hour_profile (
    ah_key TEXT, item_id INTEGER,
    dow INTEGER,               -- 0 = lundi … 6 = dimanche (heure de Paris)
    band INTEGER,              -- 0 = nuit 0-6 h, 1 = matin 6-12 h, 2 = après-midi 12-18 h, 3 = soir 18-24 h
    n INTEGER,                 -- nombre de relevés
    sum_log REAL,              -- somme des log(prix min / référence)
    sold INTEGER,              -- ventes estimées cumulées
    PRIMARY KEY (ah_key, item_id, dow, band)
);
"""


def _ts(d):
    return int(datetime.combine(d, dtime(0), TZ).timestamp())


def _process_day(con, ah, day):
    d0, d1 = _ts(day), _ts(day + timedelta(days=1))
    scans = con.execute("SELECT COUNT(*) FROM snapshots WHERE ah_key=? AND ts>=? AND ts<?", (ah, d0, d1)).fetchone()[0]
    if scans < MIN_SCANS_PER_DAY:
        return 0
    window = defaultdict(list)
    today_rows = []
    for iid, ts, mn, sold in con.execute(
            """SELECT item_id, ts, min_unit, sold_qty_est FROM item_stats
               WHERE ah_key=? AND ts>=? AND ts<? AND min_unit>0""", (ah, d1 - 7 * 86400, d1)):
        window[iid].append(mn)
        if ts >= d0:
            today_rows.append((iid, ts, mn, sold or 0))
    ref = {iid: statistics.median(v) for iid, v in window.items()}
    cells = defaultdict(lambda: [0, 0.0, 0])
    for iid, ts, mn, sold in today_rows:
        t = datetime.fromtimestamp(ts, TZ)
        c = cells[(iid, t.weekday(), t.hour // 6)]
        c[0] += 1
        c[1] += max(-CLIP, min(CLIP, math.log(mn / ref[iid])))
        c[2] += sold
    with con:
        con.executemany(
            """INSERT INTO hour_profile VALUES (?,?,?,?,?,?,?)
               ON CONFLICT (ah_key, item_id, dow, band) DO UPDATE SET
                 n = n + excluded.n, sum_log = sum_log + excluded.sum_log, sold = sold + excluded.sold""",
            [(ah, iid, dow, band, n, s, sold) for (iid, dow, band), (n, s, sold) in cells.items()])
    return len(today_rows)


def update_profiles(con, ah, log=print):
    """Ajoute au profil les jours terminés pas encore pris en compte (heure de Paris)."""
    con.executescript(SCHEMA)
    key = f"profile_done_{ah}"
    row = con.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
    day = date.fromisoformat(row[0]) + timedelta(days=1) if row else START
    today = datetime.now(TZ).date()
    done = 0
    while day < today and done < MAX_DAYS_PER_RUN:
        n = _process_day(con, ah, day)
        with con:
            con.execute("INSERT OR REPLACE INTO settings VALUES (?, ?)", (key, day.isoformat()))
        log(f"Profil horaire : journée du {day:%d/%m} ajoutée ({n} relevés)" if n
            else f"Profil horaire : journée du {day:%d/%m} ignorée (trop peu de scans)")
        day += timedelta(days=1)
        done += 1


B36 = "0123456789abcdefghijklmnopqrstuvwxyz"
MIN_OBS = 72      # au moins ~3 jours de relevés pour exporter un profil
MIN_CELL = 3      # relevés minimum dans une case pour l'afficher


def export_profiles(con, ah, ids):
    """Profil compact par objet pour l'addon : "jours:grille:activité".
    grille = 28 caractères (lundi nuit, lundi matin, … dimanche soir) : écart de prix par rapport à la
             moyenne de l'objet, par pas de 2 % (base 36, 17 = 0 %), "_" = pas assez de relevés ;
    activité = 4 tranches horaires puis 7 jours : ventes par relevé / moyenne, en dixièmes (base 36)."""
    try:
        rows = con.execute("SELECT item_id, dow, band, n, sum_log, sold FROM hour_profile WHERE ah_key=?",
                           (ah,)).fetchall()
    except Exception:  # table pas encore créée
        return {}
    by = defaultdict(dict)
    for iid, dow, band, n, s, sold in rows:
        if iid in ids:
            by[iid][(dow, band)] = (n, s, sold)
    out = {}
    for iid, cells in by.items():
        total_n = sum(c[0] for c in cells.values())
        if total_n < MIN_OBS:
            continue
        good = {k: c for k, c in cells.items() if c[0] >= MIN_CELL}
        if not good:
            continue
        # centre les écarts : moyenne des cases (chaque case pèse pareil) = 0 %
        means = {k: c[1] / c[0] for k, c in good.items()}
        center = sum(means.values()) / len(means)
        grid = ""
        for dow in range(7):
            for band in range(4):
                m = means.get((dow, band))
                if m is None:
                    grid += "_"
                else:
                    pct = (math.exp(m - center) - 1) * 100
                    grid += B36[max(0, min(35, round(pct / 2) + 17))]
        sold_per = sum(c[2] for c in cells.values()) / total_n
        act = ""
        for group in [[(d, b) for d in range(7)] for b in range(4)] + [[(d, b) for b in range(4)] for d in range(7)]:
            n = sum(cells[k][0] for k in group if k in cells)
            s = sum(cells[k][2] for k in group if k in cells)
            act += "_" if not n or not sold_per else B36[max(0, min(35, round(s / n / sold_per * 10)))]
        out[iid] = f"{round(total_n / 24)}:{grid}:{act}"
    return out
