"""Installe l'addon et télécharge les dernières données (Data.lua) depuis GitHub Pages."""
import gzip
import json
import os
import shutil
import ssl
import time
import urllib.error
import urllib.request
from pathlib import Path

from .api import ROOT

CONFIG = ROOT / "launcher.json"
ADDON_SRC = ROOT / "addon" / "BZTerminal"
HIST_SRC = ROOT / "addon" / "BZTerminal_History"
SITE_URL = "https://lainedylan2612-wq.github.io/Bloodbzerg/"
REPO = "lainedylan2612-wq/Bloodbzerg"
BACKUP_DIR = ROOT / "data" / "sauvegardes"   # copie locale des sauvegardes GitHub (hors du dépôt)
BACKUP_EVERY_DAYS, BACKUP_KEEP = 7, 4
WOW_CANDIDATES = [
    Path(r"C:\Program Files (x86)\World of Warcraft\_forever_"),
    Path(r"C:\Program Files\World of Warcraft\_forever_"),
] + [Path(f"{d}:\\") / sub / "_forever_" for d in "CDEFG"
     for sub in ("World of Warcraft", r"Games\World of Warcraft", r"Program Files (x86)\World of Warcraft")]


def load_config():
    try:
        return json.loads(CONFIG.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def save_config(cfg):
    CONFIG.write_text(json.dumps(cfg, indent=2, ensure_ascii=False), encoding="utf-8")


def find_wow():
    for p in WOW_CANDIDATES:
        if (p / "Interface").is_dir() or (p / "Wow.exe").exists():
            return p
    return None


def wow_path():
    """Dossier _forever_ : celui de launcher.json, sinon détection automatique (mémorisée)."""
    cfg = load_config()
    p = cfg.get("wow_path")
    if p and Path(p).is_dir():
        return Path(p)
    found = find_wow()
    if found:
        cfg["wow_path"] = str(found)
        save_config(cfg)
    return found


def _ssl_context():
    """Certificats de certifi si disponibles (le magasin Windows est parfois incomplet), sinon ceux du système."""
    try:
        import certifi
        return ssl.create_default_context(cafile=certifi.where())
    except Exception:
        return ssl.create_default_context()


SSL_CTX = _ssl_context()


def fetch(url, timeout=60):
    req = urllib.request.Request(url, headers={"User-Agent": "BZ-Terminal-Sync", "Cache-Control": "no-cache",
                                               "Accept-Encoding": "gzip"})
    with urllib.request.urlopen(req, timeout=timeout, context=SSL_CTX) as r:
        body = r.read()
        return gzip.decompress(body) if r.headers.get("Content-Encoding") == "gzip" else body


def backup_local(log=print):
    """Une fois par semaine, copie sur ce PC la dernière sauvegarde de la base publiée sur GitHub
    (Release « sauvegarde-AAAA-MM-JJ »). Garde les BACKUP_KEEP plus récentes."""
    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    files = sorted(BACKUP_DIR.glob("auctions-*.db.gz"))
    if files and time.time() - files[-1].stat().st_mtime < BACKUP_EVERY_DAYS * 86400:
        return
    releases = json.loads(fetch(f"https://api.github.com/repos/{REPO}/releases?per_page=50"))
    releases = sorted((r for r in releases if r.get("tag_name", "").startswith("sauvegarde-")),
                      key=lambda r: r["tag_name"], reverse=True)
    asset = next((a for r in releases[:1] for a in r.get("assets", []) if a.get("name") == "auctions.db.gz"), None)
    if not asset:
        return
    dest = BACKUP_DIR / f"auctions-{releases[0]['tag_name'].removeprefix('sauvegarde-')}.db.gz"
    if not dest.exists():
        req = urllib.request.Request(asset["browser_download_url"], headers={"User-Agent": "BZ-Terminal-Sync"})
        with urllib.request.urlopen(req, timeout=900, context=SSL_CTX) as r:
            data = r.read()
        if data[:2] != bytes((0x1F, 0x8B)):  # pas un fichier gzip : on ne garde pas
            raise RuntimeError("sauvegarde téléchargée invalide")
        tmp = dest.with_suffix(".tmp")
        tmp.write_bytes(data)
        os.replace(tmp, dest)
        log(f"Sauvegarde de la base copiée sur ce PC : {dest.name} ({len(data) // 1_000_000} Mo).")
    else:
        os.utime(dest)  # déjà là : on repousse la prochaine vérification d'une semaine
    for old in sorted(BACKUP_DIR.glob("auctions-*.db.gz"))[:-BACKUP_KEEP]:
        old.unlink()


def run(log=print, wow=None):
    """Met à jour l'addon. Retourne meta.json du site (ou lève une exception)."""
    wow = wow or wow_path()
    if not wow:
        raise RuntimeError("dossier WoW Forever introuvable (choisis-le dans le lanceur)")
    dest = wow / "Interface" / "AddOns" / "BZTerminal"
    dest.mkdir(parents=True, exist_ok=True)
    fresh = not (dest / "BZTerminal.toc").exists()
    for f in ADDON_SRC.iterdir():
        if f.name != "Data.lua":
            shutil.copy2(f, dest / f.name)
    if fresh:
        log(f"Addon installé dans {dest}")
    # historique des prix : addon à part, chargé à la première ouverture d'un graphique
    hdest = wow / "Interface" / "AddOns" / HIST_SRC.name
    hdest.mkdir(parents=True, exist_ok=True)
    hfresh = not (hdest / f"{HIST_SRC.name}.toc").exists()
    for f in HIST_SRC.iterdir():
        # History.lua du dépôt = fichier vide : posé seulement s'il n'y en a pas encore (sinon erreur au chargement)
        if f.name != "History.lua" or not (hdest / f.name).exists():
            shutil.copy2(f, hdest / f.name)
    if hfresh and not fresh:
        log("Historique des prix installé : relance complètement le jeu une fois (un /reload ne suffit pas).")

    meta = json.loads(fetch(SITE_URL + "api/meta.json"))
    h = (meta.get("houses") or [{}])[0]
    ts = h.get("last_ts")
    when = time.strftime("%d/%m %H:%M", time.localtime(ts)) if ts else "?"

    # ne retélécharge Data.lua (plusieurs Mo) que si GitHub a publié une nouvelle version
    stamp = dest / "Data.version"
    version = str(meta.get("generated", ""))
    try:
        backup_local(log)
    except Exception as e:  # la copie locale ne doit jamais bloquer la mise à jour de l'addon
        log(f"Copie locale de la sauvegarde impossible pour l'instant : {e!r}")

    if (not fresh and not hfresh and (dest / "Data.lua").exists() and (hdest / "History.lua").exists()
            and stamp.exists() and stamp.read_text() == version):
        log(f"Déjà à jour (HV du {when}).")
        return meta

    # les deux fichiers sont téléchargés avant d'en remplacer un : ils restent de la même version
    data = fetch(SITE_URL + "Data.lua", timeout=180)
    try:
        hist = fetch(SITE_URL + "History.lua", timeout=300)
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        hist = b""  # site pas encore régénéré avec l'historique à part : l'ancien Data.lua le contient encore
    for folder, name, body in ((hdest, "History.lua", hist), (dest, "Data.lua", data)):
        if not body:
            continue
        tmp = folder / (name + ".tmp")
        tmp.write_bytes(body)
        os.replace(tmp, folder / name)
    stamp.write_text(version)

    log(f"Données à jour (HV du {when}, {len(data) // 1024} Ko + historique {len(hist) // 1024} Ko)."
        + ("  Lance le jeu : l'addon est prêt." if fresh else "  En jeu : /reload"))
    return meta
