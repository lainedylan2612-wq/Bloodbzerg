"""Recettes de WoW Forever (API Blizzard) -> bz/recipes.json : {id de l'objet fabriqué: [ids des composants]}.

  python recipes.py     # à relancer après un patch qui ajoute des recettes (environ 1 min)

Sert à l'onglet Nuit-soir : consommables et composants de leurs recettes (bz/market.py night_items).
Les quantités ne sont pas gardées : l'API est parfois en retard sur les correctifs de Blizzard.
"""
import json
import sys
import urllib.error
from concurrent.futures import ThreadPoolExecutor

from bz.api import ROOT, BlizzardAPI, static_namespace

OUT = ROOT / "bz" / "recipes.json"


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    api = BlizzardAPI()
    import os
    ns = static_namespace(os.environ["BZ_NAMESPACE"])
    get = lambda path: api.get(path, ns)[0]
    ids = {}
    for p in get("/data/wow/profession/index")["professions"]:
        for t in get(f"/data/wow/profession/{p['id']}").get("skill_tiers", []):
            for c in get(f"/data/wow/profession/{p['id']}/skill-tier/{t['id']}").get("categories", []):
                for r in c.get("recipes", []):
                    ids[r["id"]] = p["name"]

    def one(rid):
        try:
            return rid, get(f"/data/wow/recipe/{rid}")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return rid, None
            raise

    made, count, bad = {}, {}, 0
    with ThreadPoolExecutor(max_workers=8) as pool:
        for rid, r in pool.map(one, sorted(ids)):
            item = (r or {}).get("crafted_item") or {}
            mats = [x["reagent"]["id"] for x in (r or {}).get("reagents", []) if x.get("reagent")]
            if not item.get("id") or not mats:
                bad += 1
                continue
            made.setdefault(item["id"], set()).update(mats)
            count[ids[rid]] = count.get(ids[rid], 0) + 1
    if len(made) < 500:
        raise SystemExit(f"Seulement {len(made)} recettes lues : fichier inchangé.")
    OUT.write_text("{\n" + ",\n".join(f'"{k}":{json.dumps(sorted(v))}' for k, v in sorted(made.items())) + "\n}\n",
                   encoding="utf-8")
    print(f"{len(ids)} recettes, {len(made)} objets fabriqués, {bad} sans objet ou composant : {count}")


if __name__ == "__main__":
    main()
