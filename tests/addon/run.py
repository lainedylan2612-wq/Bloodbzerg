"""Tests de l'addon : python tests/addon/run.py (-v : tout afficher). À lancer après chaque changement Lua."""
import subprocess
import sys

from client import HERE, Client

TESTS = {"bloodberg": dict(history=True, ah=True), "terminal": dict(history=False, ah=False)}

if len(sys.argv) > 2 and sys.argv[1] == "--one":
    name = sys.argv[2]
    Client(**TESTS[name]).run(HERE / f"test_{name}.lua")
    sys.exit()

# un processus par test, en même temps
jobs = {n: subprocess.Popen([sys.executable, "-B", __file__, "--one", n], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        for n in TESTS}
bad = 0
for name, job in jobs.items():
    out = job.communicate()[0].decode("utf-8", "replace")
    ok = job.returncode == 0 and (name != "bloodberg" or "TOUT OK" in out)
    bad += not ok
    print(("OK     " if ok else "ÉCHEC  ") + name)
    if not ok or "-v" in sys.argv:
        print("\n".join(out.splitlines()[-400 if ok else -25:]))
sys.exit(1 if bad else 0)
