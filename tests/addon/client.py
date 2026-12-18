"""Charge l'addon dans un faux client WoW (Lua 5.1), avec les données figées de fixture/."""
import gzip
import json
import sys
from pathlib import Path

HERE = Path(__file__).parent
ADDON = HERE.parent.parent / "addon" / "BZTerminal"
sys.path.insert(0, str(HERE / ".deps"))
sys.stdout.reconfigure(encoding="utf-8")
try:
    from lupa import lua51
except ImportError:
    sys.exit("Il manque lupa : python -m pip install --target tests/addon/.deps lupa")


def read(path):
    if path.suffix == ".gz":
        return gzip.decompress(path.read_bytes()).decode("utf-8")
    return path.read_text(encoding="utf-8")


class Client:
    """history : charge aussi les courbes ; ah : faux hôtel des ventes."""

    def __init__(self, history=True, ah=True, before_addon=""):
        self.lua = lua51.LuaRuntime(encoding="utf-8")
        self.ns = self.lua.table()
        self.run(HERE / "mock.lua")
        classes = {int(k): v for k, v in json.loads(read(HERE / "fixture" / "classes.json.gz")).items()}
        self.lua.globals().CLS = self.lua.table_from(classes)
        self.run(HERE / "fixture" / "Data.lua.gz")
        self.lua.execute("for _, h in pairs(BZT_DATA.houses) do H = h end "
                         "time = function(t) if t then return os.time(t) end return H.ts + 600 end")
        if ah:
            self.run(HERE / "mock_ah.lua")
        if before_addon:
            self.lua.execute(before_addon)
        if history:
            self.run(HERE / "fixture" / "History.lua.gz")
        self.run(ADDON / "BZTerminal.lua")
        if ah:
            self.run(ADDON / "Bloodberg.lua")
        self.lua.globals().BZNS = self.ns
        self.lua.execute("OUT = print")

    def run(self, path):
        chunk = self.lua.globals().loadstring(read(path), "@" + path.name)
        if isinstance(chunk, tuple):
            raise SystemExit(f"{path.name} : {chunk[1]}")
        chunk("BZTerminal", self.ns)
