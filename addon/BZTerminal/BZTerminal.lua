-- BZ Terminal : prix de l'HV en jeu (infobulle + fenêtre de recherche avec courbe des prix).
-- Données : BZT_DATA (Data.lua), régénéré toutes les heures par GitHub Actions et
-- téléchargé par la tâche Windows. Un /reload charge la dernière version.
--
-- BZT_DATA.names[id]        = { nom, qualité }
-- Compteur de farm : /bz farm (chrono, or ramassé, valeur des objets lootés, or par heure)
-- BZT_DATA.houses[key]      = { name, faction, ts, items = {...} }  (courbes : BZT_HIST, voir « historique »)
--   items[id] = { min, médiane, médiane 7j, ventes 24h, min il y a 24h, prix min habituel 7j,  (cuivre/unité)
--                 liquidité 0-3, ventes/jour x10, % des tranches de 6 h avec vente, stock moyen }

local TITLE = "|cffffa028BZ Terminal|r"
local GREY, GREEN, RED, AMBER = "|cff808080", "|cff3ddc84", "|cffff4d4d", "|cffffa028"
local DEAL_RATIO = 0.7 -- prix min <= 70 % du prix min habituel (7 j) => affaire
local MAX_RECENT = 20

local house, saved

-- ===================================================================== utilitaires

local GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
local SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
local COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"
local STAR_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_1"
local STAR = "|T" .. STAR_TEX .. ":0|t"

local function money(c)
  if not c then return GREY .. "—|r" end
  c = floor(c + 0.5)
  local g, s, cu = floor(c / 10000), floor(c % 10000 / 100), c % 100
  if g >= 100 then return g .. GOLD end
  if g > 0 then return format("%d%s %02d%s", g, GOLD, s, SILVER) end
  if s > 0 then return format("%d%s %02d%s", s, SILVER, cu, COPPER) end
  return cu .. COPPER
end

-- prix complet (po, pa, pc), pour comparer des annonces très proches
local function moneyFull(c)
  c = floor((c or 0) + 0.5)
  local g, s, cu = floor(c / 10000), floor(c % 10000 / 100), c % 100
  if g > 0 then return format("%d%s %02d%s %02d%s", g, GOLD, s, SILVER, cu, COPPER) end
  if s > 0 then return format("%d%s %02d%s", s, SILVER, cu, COPPER) end
  return cu .. COPPER
end

local function ageText(ts)
  local m = floor((time() - ts) / 60)
  if m < 0 then m = 0 end
  if m < 60 then return m .. " min" end
  return format("%d h %02d", floor(m / 60), m % 60)
end

local function pickHouse()
  if type(BZT_DATA) ~= "table" or type(BZT_DATA.houses) ~= "table" then return nil end
  local faction, first = UnitFactionGroup("player"), nil
  for _, h in pairs(BZT_DATA.houses) do
    first = first or h
    if h.faction == faction then return h end
  end
  return first
end

-- prix max d'achat du motif nuit/jour : jamais plus de 1,25 fois le prix habituel (médiane des 7 derniers jours), pour ne pas
-- acheter au sommet d'une hausse. Rejoué du 12 au 18/12/2026 : 75 -> 79 % de gagnants, pertes de plus de 5 % : 19 -> 16 %.
local function capNight(h)
  for id, n in pairs(h and h.night or {}) do
    local e = h.items[id]
    if e and e[6] and e[6] > 0 then n[3] = math.min(n[3], floor(e[6] * 1.25)) end
  end
  return h
end

local function getHouse()
  house = house or pickHouse()
  return house
end

local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local QCOL = { [0] = "|cff9d9d9d", "|cffffffff", "|cff1eff00", "|cff0070dd", "|cffa335ee", "|cffff8000",
               "|cffe6cc80", "|cff00ccff" }

local function nameOf(id)
  local n = type(BZT_DATA) == "table" and BZT_DATA.names and BZT_DATA.names[id]
  if n then return n[1], n[2] end
  local name, _, q = getInfo(id)
  if not name and C_Item and C_Item.RequestLoadItemDataByID then
    C_Item.RequestLoadItemDataByID(id) -- le jeu répondra par GET_ITEM_INFO_RECEIVED
  end
  return name or ("Objet #" .. id), q or 1
end

local function coloredName(id)
  local n, q = nameOf(id)
  return (QCOL[q] or QCOL[1]) .. n .. "|r"
end

local function itemIcon(id)
  return (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id))
      or (GetItemIcon and GetItemIcon(id)) or "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function itemLink(id)
  local _, link = getInfo(id)
  return link
end

local function entry(id)
  return house and house.items[id]
end

-- affaire : prix min actuel <= 70 % du prix min habituel (médiane des prix min sur 7 j), objet qui se vend
-- liquidité sur 7 jours (calculée par l'export) : 0 = morte, 1 = lente, 2 = liquide, 3 = très liquide
local LIQ = { [0] = { "Morte", "|cffff5555" }, [1] = { "Lente", "|cffffa028" },
              [2] = { "Liquide", "|cffa8e070" }, [3] = { "Très liquide", "|cff40d040" } }

local function liquid(e) -- l'objet se revend-il ? (repli sur les ventes 24 h si l'info manque)
  if e[7] then return e[7] >= 2 end
  return e[4] and e[4] > 0
end

local AH_CUT = 0.95 -- commission de l'HV

-- affaire : 1 = décrochage (chute récente anormale vs sa volatilité), 2 = baisse continue, nil = rien.
-- Renvoie aussi le prix de référence (prix normal récent) pour calculer le gain.
-- Données anciennes sans analyse : repli sur l'ancienne règle (prix min < 70 % du prix habituel).
local function dealInfo(e)
  if not (e and e[1] and liquid(e)) then return nil end
  if e[11] then -- analyse présente (volatilité exportée)
    if e[13] == 1 or e[13] == 2 then return e[13], e[12] or e[6] end
    return nil
  end
  if e[6] and e[6] > 0 and e[1] <= e[6] * DEAL_RATIO then return 1, e[6] end
end

-- onglet Trading : objets souvent moins chers la nuit (21h-5h) qu'en fin d'après-midi (15h-21h), heure de Paris.
-- Calculé par l'export (bz/market.py night_trades) :
-- house.night[id] = { cycles gagnants sur 7, gain net médian (‰), prix d'achat max, prix de revente visé, ventes par soir,
--                    nature : 1 consommable, 2 composant de consommable, 3 autre }
local NS = { COL = "|cffb48cff", SHARE = 0.1,
             KINDS = { "Consommables", "Composants de consommables", "Autres objets" } } -- SHARE : part des ventes d'un soir qu'on peut revendre sans casser le prix

function NS.of(id) return house and house.night and house.night[id] end

-- est-ce le moment d'acheter ? (nuit, relevé récent, prix sous le maximum)
function NS.buyNow(id)
  local n, e = NS.of(id), entry(id)
  local h = date("*t").hour
  return n and e and e[1] and e[1] <= n[3] and (h >= 21 or h < 5) and time() - house.ts < 3 * 3600 or false
end

function NS.qty(n) return math.max(1, floor(n[5] * NS.SHARE)) end

-- le plan en clair (badge de la fiche)
function NS.text(n)
  return format("Gagnant %d jours sur 7 en achetant la nuit (21h-5h) pour revendre entre 15h et 21h : %+.0f %% net en "
    .. "médiane. Achat max %s, revente visée %s, environ %d unité%s au plus par nuit. Pas vendu à 21h : baisse le prix, "
    .. "ne garde pas.", n[1], n[2] / 10, money(n[3]), money(n[4]), NS.qty(n), NS.qty(n) > 1 and "s" or "")
end

-- groupe « En test » : achat le samedi, revente mardi-mercredi (bz/market.py week_trades) :
-- house.week[id] = { gain net médian (‰), gain de la moins bonne semaine (‰), prix d'achat max, revente visée, ventes par jour }
function NS.week(id) return house and house.week and house.week[id] end

function NS.weekTooltip(tooltip, id)
  local n = NS.week(id)
  if not n then return end
  local q = math.max(1, floor(n[5] * 0.05))
  tooltip:AddLine(" ")
  tooltip:AddDoubleLine(NS.COL .. "En test : samedi > mercredi|r", "2-3 semaines de recul", 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Acheter (samedi) au plus à", GREEN .. money(n[3]) .. "|r", 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Revendre (lundi à mercredi) vers", money(n[4]), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Gain net : moins bonne semaine / médiane", format("%+.0f %% / %+.0f %%", n[2] / 10, n[1] / 10), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Quantité max conseillée", format("%d  %s(~%s vendus par jour)|r", q, GREY, NS.short(n[5])), 1, 1, 1, 1, 1, 1)
  tooltip:AddLine(GREY .. "Prix recalculés à chaque scan. Motif pas encore confirmé : petites quantités.|r", 1, 1, 1, true)
end

function NS.tooltip(tooltip, id)
  local n = NS.of(id)
  if not n then return end
  tooltip:AddLine(" ")
  tooltip:AddDoubleLine(NS.COL .. "Trading|r", format("gagnant %d jours sur 7", n[1]), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Acheter (21h-5h) au plus à", GREEN .. money(n[3]) .. "|r", 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Revendre (15h-21h) vers", money(n[4]), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Gain net médian sur 7 jours", format("%+.0f %%", n[2] / 10), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Quantité max conseillée", format("%d  %s(~%s vendus par soir)|r", NS.qty(n), GREY, NS.short(n[5])), 1, 1, 1, 1, 1, 1)
end

-- ===================================================================== historique (addon à part)
-- Les courbes sont dans l'addon BZTerminal_History (History.lua), chargé seulement à la première
-- ouverture d'un graphique : la connexion et le /reload restent légers.
-- BZT_HIST.houses[clé de l'HV] = { ts, hist = { [id] = "age:min:stock;..." } } (base 36) ;
-- un champ vide reprend le point précédent (âge vide = 1 h plus tard, prix / stock vides = inchangés).
local HIST = { ADDON = "BZTerminal_History" }

-- charge l'addon d'historique (une seule tentative par session) ; renvoie l'HV de BZT_HIST ou nil
function HIST.get(h)
  if type(BZT_HIST) ~= "table" and not HIST.tried then
    HIST.tried = true
    local load = (C_AddOns and C_AddOns.LoadAddOn) or LoadAddOn
    local enable = (C_AddOns and C_AddOns.EnableAddOn) or EnableAddOn
    if load then
      local ok, why = load(HIST.ADDON)
      if not ok and why == "DISABLED" and enable then -- désactivé dans la liste des addons : on le réactive
        enable(HIST.ADDON)
        ok, why = load(HIST.ADDON)
      end
      HIST.why = not ok and why or nil
    end
  end
  if type(BZT_HIST) ~= "table" or type(BZT_HIST.houses) ~= "table" then return nil end
  for key, hh in pairs(type(BZT_DATA) == "table" and BZT_DATA.houses or {}) do
    if hh == h then return BZT_HIST.houses[key] end
  end
end

-- pourquoi il n'y a pas de courbe (affiché dans le graphique), nil si l'historique est bien chargé
function HIST.problem()
  if type(BZT_HIST) == "table" or not HIST.tried or not ((C_AddOns and C_AddOns.LoadAddOn) or LoadAddOn) then return nil end
  if HIST.why == "MISSING" then
    return "Historique pas encore installé : relance complètement le jeu (un /reload ne suffit pas la 1re fois)."
  end
  if not HIST.why then return "Historique pas encore téléchargé : attends la prochaine mise à jour puis /reload." end
  return "Historique indisponible (addon « BZ Terminal - Historique » : " .. tostring(HIST.why) .. ")."
end

function HIST.parse(hh, id)
  local s = hh.hist and hh.hist[id]
  if not s then return nil end
  local pts, age, mn, stock = {}, nil, nil, nil
  for seg in (s .. ";"):gmatch("([^;]*);") do
    local a, m, st = seg:match("^(%w*):?(%w*):?(%w*)$")
    if a then
      if a ~= "" then age = tonumber(a, 36) elseif age then age = age - 1 end
      if m ~= "" then mn = tonumber(m, 36) end
      if st ~= "" then stock = tonumber(st, 36) end
      if age and mn then pts[#pts + 1] = { t = hh.ts - age * 3600, min = mn, med = mn, stock = stock } end
    end
  end
  return pts
end

-- stock au dernier scan et moyenne des 7 jours d'avant ; nil si l'objet n'était pas en vente ou trop peu de relevés
function HIST.stock(pts, ts)
  local last = pts and pts[#pts]
  if not (last and last.stock and last.t >= ts - 1800) then return nil end
  local sum, n = 0, 0
  for i = 1, #pts - 1 do
    local p = pts[i]
    if p.stock and p.t >= ts - 7 * 86400 then sum, n = sum + p.stock, n + 1 end
  end
  return last.stock, n >= 24 and sum > 0 and sum / n or nil
end

-- 950 -> 950, 12345 -> 12,3k
function HIST.short(n)
  if n >= 1e6 then return (format("%.1fM", n / 1e6):gsub("%.", ",")) end
  if n >= 1e4 then return (format("%.1fk", n / 1e3):gsub("%.", ",")) end
  return format("%d", math.floor(n + 0.5))
end

NS.short = HIST.short

local function parseHistory(h, id)
  local hh = HIST.get(h)
  if hh then return HIST.parse(hh, id) end
  -- ancien format (historique dans Data.lua)
  local s = h.hist and h.hist[id]
  if not s then return nil end
  local pts = {}
  for seg in s:gmatch("[^;]+") do -- "age:min:med:stock" (med et stock facultatifs)
    local age, mn, med, stock = seg:match("^(%w+):(%w+):?(%w*):?(%w*)")
    if age then
      local m = tonumber(mn, 36)
      pts[#pts + 1] = { t = h.ts - tonumber(age, 36) * 3600, min = m, med = med ~= "" and tonumber(med, 36) or m,
                        stock = stock ~= "" and tonumber(stock, 36) or nil }
    end
  end
  return pts
end

-- profil « quand vendre » : prof[id] = "jours:grille 28 car.:activité 11 car." (voir bz/profile.py)
local B36 = "0123456789abcdefghijklmnopqrstuvwxyz"
local function parseProfile(h, id)
  local s = h.prof and h.prof[id]
  if not s then return nil end
  local days, grid, act = s:match("^(%d+):(%w+):([%w_]+)$")
  if not days then days, grid, act = s:match("^(%d+):([%w_]+):([%w_]+)$") end
  if not days then return nil end
  local p = { days = tonumber(days), cell = {}, actBand = {}, actDow = {} }
  for i = 1, 28 do
    local c = grid:sub(i, i)
    local v = B36:find(c, 1, true)
    p.cell[i] = v and (v - 1 - 17) * 2 or nil -- écart en % par rapport à la moyenne de l'objet
  end
  for i = 1, 11 do
    local v = B36:find(act:sub(i, i), 1, true)
    v = v and (v - 1) / 10 or nil
    if i <= 4 then p.actBand[i] = v else p.actDow[i - 4] = v end
  end
  return p
end

-- recherche insensible à la casse et aux accents
local ACC = { ["à"] = "a", ["â"] = "a", ["ä"] = "a", ["é"] = "e", ["è"] = "e", ["ê"] = "e", ["ë"] = "e",
              ["î"] = "i", ["ï"] = "i", ["ô"] = "o", ["ö"] = "o", ["ù"] = "u", ["û"] = "u", ["ü"] = "u",
              ["ç"] = "c", ["œ"] = "oe", ["À"] = "a", ["Â"] = "a", ["É"] = "e", ["È"] = "e", ["Ê"] = "e",
              ["Î"] = "i", ["Ô"] = "o", ["Û"] = "u", ["Ç"] = "c", ["Œ"] = "oe" }
local function norm(s)
  s = s:gsub("[\195\197][\128-\191]", ACC):gsub("\226\128\153", "'") -- accents, apostrophe typographique
  return (s:gsub("[A-Z]", string.lower))                            -- minuscules (ASCII seulement : sûr)
end

local function initSaved()
  if not saved then
    if type(BZT_SAVED) ~= "table" then BZT_SAVED = {} end
    saved = BZT_SAVED
    saved.fav = saved.fav or {}
    saved.recent = saved.recent or {}
    saved.days = saved.days or 7
    saved.favClosed = saved.favClosed or {}   -- catégories de favoris repliées
    saved.dealClosed = saved.dealClosed or {} -- catégories d'affaires repliées
    saved.refClosed = nil                     -- ancien onglet Refuges
    saved.nightClosed = saved.nightClosed or {} -- catégories de l'onglet Trading repliées
    saved.flip = saved.flip or {}               -- achats suivis pour la revente (voir « achat-revente »)
  end
  return saved
end

-- ===================================================================== achat-revente (achats suivis)
-- saved.flip[id] = { qty = unités encore à revendre, cost = ce qu'elles t'ont coûté au total,
--                    log = { {t = date, q = quantité, u = prix unitaire, sold = true si c'est une vente}, ... } }
-- Seuls les achats faits pendant que le suivi est ALLUMÉ (bouton au-dessus de l'HV) sont enregistrés.

local FL = {}

-- prix de revente minimum pour ne rien perdre : l'HV garde 5 %, donc il faut vendre au moins prix / 0,95
function FL.breakEven(unit) return math.ceil(unit / AH_CUT) end

function FL.of(id)
  local f = initSaved().flip[id]
  return f and f.qty and f.qty > 0 and f or nil
end

function FL.avg(f) return f.cost / f.qty end

-- gain net si tout le stock suivi était vendu au prix min du dernier scan (après les 5 % de l'HV) ;
-- nil si l'objet n'est pas en vente en ce moment
function FL.nowGain(id, f)
  local e = entry(id)
  if not (e and e[1]) then return nil end
  return e[1] * AH_CUT * f.qty - f.cost
end

-- archive des ventes suivies : { {t = date, id, q = quantité, b = prix d'achat u., s = prix de vente u., g = gain net}, ... }
function FL.archive()
  local s = initSaved()
  s.flipArch = s.flipArch or {}
  return s.flipArch
end

function FL.add(id, qty, total)
  if not (id and qty and qty > 0 and total and total > 0) then return end
  local fl = initSaved().flip
  local f = fl[id] or { qty = 0, cost = 0, log = {} }
  fl[id] = f
  f.qty, f.cost = f.qty + qty, f.cost + total
  table.insert(f.log, { t = time(), q = qty, u = floor(total / qty + 0.5) })
  while #f.log > 30 do table.remove(f.log, 1) end
  return f
end

-- tu as revendu (ou retiré) `qty` unités : le stock baisse, le prix moyen des restantes ne change pas
-- unit / gain : prix de vente unitaire et gain net (connus quand la vente vient d'un courrier de l'HV)
function FL.sold(id, qty, unit, gain)
  local f = FL.of(id)
  if not f then return end
  qty = math.min(qty or f.qty, f.qty)
  if qty <= 0 then return end
  local avg = FL.avg(f)
  f.qty = f.qty - qty
  f.cost = f.qty > 0 and avg * f.qty or 0
  table.insert(f.log, { t = time(), q = qty, sold = true, u = unit, g = gain })
  while #f.log > 30 do table.remove(f.log, 1) end
  if f.qty <= 0 then initSaved().flip[id] = nil end
end

-- lignes d'infobulle : stock suivi, prix moyen, seuil de revente, derniers achats
function FL.tooltip(tooltip, id)
  local f = FL.of(id)
  if not f then return end
  local avg = FL.avg(f)
  tooltip:AddLine(" ")
  tooltip:AddDoubleLine(AMBER .. "Achat-revente|r", format("%d en stock", f.qty), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Prix d'achat moyen", money(avg), 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine("Revendre au moins à", GREEN .. money(FL.breakEven(avg)) .. "|r", 1, 1, 1, 1, 1, 1)
  local now, e = FL.nowGain(id, f), entry(id)
  tooltip:AddDoubleLine("Si vendu au dernier scan" .. (e and e[1] and (" (" .. money(e[1]) .. ")") or ""),
                        now and (FL.signed(now) .. " " .. FL.pct(now, f.cost)) or GREY .. "pas en vente|r", 1, 1, 1, 1, 1, 1)
  tooltip:AddDoubleLine(GREY .. "+10 % / +20 % de gain|r",
                        GREY .. money(FL.breakEven(avg * 1.1)) .. " / " .. money(FL.breakEven(avg * 1.2)) .. "|r", 1, 1, 1, 1, 1, 1)
  local n = 0
  for i = #f.log, 1, -1 do
    local l = f.log[i]
    n = n + 1
    if n > 4 then break end
    local d = date("*t", l.t)
    tooltip:AddDoubleLine(GREY .. format("%02d/%02d %02dh%02d", d.day, d.month, d.hour, d.min) .. "|r",
                          GREY .. (l.sold and (l.u and format("vendu %d x %s ", l.q, money(l.u)) .. FL.signed(l.g)
                                                   or format("vendu %d", l.q))
                                   or format("acheté %d x %s", l.q, money(l.u))) .. "|r",
                          1, 1, 1, 1, 1, 1)
  end
end

-- % de gain sur le prix d'achat : (+52 %) en vert, (-8 %) en rouge
function FL.pct(gain, cost)
  if not (gain and cost and cost > 0) then return "" end
  local p = gain / cost * 100
  return format("%s(%+d %%)|r", p < 0 and RED or GREEN, p < 0 and -floor(-p + 0.5) or floor(p + 0.5))
end

-- gain (vert, +) ou perte (rouge, -)
function FL.signed(c)
  if not c then return "" end
  return c < 0 and (RED .. "-" .. money(-c) .. "|r") or (GREEN .. "+" .. money(c) .. "|r")
end

-- ===================================================================== infobulle

local done = setmetatable({}, { __mode = "k" }) -- infobulles déjà traitées (remis à zéro quand elles se vident)

local diag, diagSource = false, nil -- /bz diag : explique dans le chat ce qui se passe à chaque infobulle

local function hasOurLine(tooltip)
  local name = tooltip:GetName()
  for i = 1, tooltip:NumLines() do
    local fs = name and _G[name .. "TextLeft" .. i]
    local t = fs and fs:GetText()
    if t and t:find("BZ Terminal", 1, true) then return true end
  end
  return false
end

local function addPrices(tooltip, itemID)
  done[tooltip] = true
  local e = itemID and getHouse() and house.items[itemID]
  if diag and tooltip == GameTooltip then
    print(TITLE .. " diag : objet " .. tostring(itemID) .. " via " .. tostring(diagSource or "Blizzard")
      .. (not getHouse() and " | pas de données" or e and e[1] and " | en vente" or " | pas en vente"))
  end
  if not e or not e[1] then return end -- pas en vente : rien dans l'infobulle
  -- une seule ligne : fraîcheur des données + prix min actuel (détails : Alt+clic)
  tooltip:AddDoubleLine(TITLE .. GREY .. " · il y a " .. ageText(house.ts) .. "|r", money(e[1]), 1, 1, 1, 1, 1, 1)
  tooltip:Show()
  if diag and tooltip == GameTooltip and C_Timer then
    C_Timer.After(0.5, function()
      if tooltip:IsShown() then
        print(TITLE .. " diag : 0,5 s après, ligne " .. (hasOurLine(tooltip) and "toujours là" or "EFFACÉE par un autre addon")
          .. " (" .. tooltip:NumLines() .. " lignes)")
      end
    end)
  end
end

local function itemIDFromTooltip(tooltip, data)
  if data and data.id then return data.id end
  local _, link = tooltip:GetItem()
  return link and tonumber(link:match("item:(%d+)"))
end

local hoverID -- objet de l'infobulle survolée (pour Alt+clic n'importe où, y compris dans l'HV)

-- HV ouvert : les infobulles de tes objets suivis montrent aussi le prix d'achat et le seuil de revente
function FL.inAH() return AuctionHouseFrame and AuctionHouseFrame:IsShown() or false end

local function onItemTooltip(tooltip, id)
  if tooltip == GameTooltip then hoverID = id end
  addPrices(tooltip, id)
  if id and tooltip == GameTooltip and FL.inAH() and FL.of(id) then
    FL.tooltip(tooltip, id)
    tooltip:Show()
  end
end

if TooltipDataProcessor and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
    if tooltip.IsForbidden and tooltip:IsForbidden() then return end
    onItemTooltip(tooltip, itemIDFromTooltip(tooltip, data))
  end)
else
  for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
    tt:HookScript("OnTooltipSetItem", function(self) onItemTooltip(self, itemIDFromTooltip(self)) end)
  end
end
GameTooltip:HookScript("OnHide", function() hoverID = nil end)

-- Filet de sécurité : si un autre addon (ex. Auctionator et sa valeur de désenchantement) plante ou
-- coupe la chaîne avant nous, on ajoute notre ligne à l'affichage suivant de l'infobulle.
for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
  tt:HookScript("OnTooltipCleared", function(self) done[self] = nil end)
  tt:HookScript("OnUpdate", function(self)
    if done[self] or (self.IsForbidden and self:IsForbidden()) then return end
    done[self] = true
    local ok, id = pcall(itemIDFromTooltip, self)
    if ok and id then diagSource = "filet"; onItemTooltip(self, id); diagSource = nil end
  end)
end

local function status()
  if not getHouse() then
    print(TITLE .. " : aucune donnée. Ouvre le lanceur BZ Terminal, puis fais /reload.")
    return
  end
  local n = 0
  for _ in pairs(house.items) do n = n + 1 end
  print(format("%s : %s, %d objets, données d'il y a %s. %s/bz|r pour chercher un objet.",
               TITLE, house.name or "?", n, ageText(house.ts), AMBER))
  if time() - house.ts > 2 * 3600 then
    print(TITLE .. " : données de plus de 2 h. Fais /reload ; si ça persiste, ouvre le lanceur BZ Terminal.")
  end
end

-- ===================================================================== courbe

local C_MIN = { 1, 0.63, 0.16, 1 }
local DOW_SHORT = { "Dim", "Lun", "Mar", "Mer", "Jeu", "Ven", "Sam" } -- date("*t").wday : 1 = dimanche

local function dayLabel(t, withHour)
  local d = date("*t", t)
  return format("%s %02d/%02d", DOW_SHORT[d.wday], d.day, d.month) .. (withHour and format(" %02dh%02d", d.hour, d.min) or "")
end

local function pointText(p, now)
  -- l'heure est toujours affichée au survol, quelle que soit la période du graphique
  local s = now and "Maintenant" or dayLabel(p.t, true)
  if p.stock then s = s .. GREY .. format(" · stock %s|r", BreakUpLargeNumbers and BreakUpLargeNumbers(p.stock) or p.stock) end
  if p.bu and p.bd then
    local tag = p.min < p.bd and (GREEN .. " · sous la zone|r") or p.min > p.bu and (RED .. " · au-dessus|r") or ""
    s = s .. tag
  end
  return s
end

-- réserve d'objets graphiques réutilisés d'un dessin à l'autre
local function pooled(ch, pool, n, create)
  local list = ch[pool]
  local o = list[n]
  if not o then
    o = create()
    list[n] = o
  end
  o:Show()
  return o
end

local function hidePool(ch, pool)
  for _, o in ipairs(ch[pool]) do o:Hide() end
end

-- défilement dans le passé (vues 48 h et 7 j) : on ne remonte pas plus loin que là où la courbe reste lisible
-- (un point par heure sur 14 jours, puis un toutes les 6 h jusqu'à 30 jours : voir ADDON_STEPS dans export.py)
HIST.REACH = { [2] = 14, [7] = 30 } -- durée affichée -> âge maximum, en jours

local function createChart(parent, w, h)
  local ch = { w = w, h = h, lines = {}, raw = {}, fills = {}, vgrid = {}, vlabels = {}, ylabels = {}, axis = {}, bars = {} }
  -- conteneur pour tout masquer d'un coup (courbe + étiquettes hors du cadre)
  local wrap = CreateFrame("Frame", nil, parent)
  wrap:SetAllPoints(parent)
  ch.wrap = wrap
  parent = wrap
  local c = CreateFrame("Frame", nil, parent)
  c:SetSize(w, h)
  ch.frame = c
  local bg = c:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(1, 1, 1, 0.03)

  for i = 1, 3 do -- repères horizontaux + prix (bas, milieu, haut)
    local y = h * (i - 1) / 2
    local g = c:CreateTexture(nil, "BORDER")
    g:SetColorTexture(1, 1, 1, 0.06)
    g:SetSize(w, 1)
    g:SetPoint("BOTTOMLEFT", 0, y)
    local label = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    label:SetPoint("RIGHT", c, "BOTTOMLEFT", -6, y)
    label:SetJustifyH("RIGHT")
    ch.ylabels[i] = label
    ch.ylabelY = ch.ylabelY or {}
    ch.ylabelY[i] = y
    ch.axis[#ch.axis + 1], ch.axis[#ch.axis + 2] = g, label
  end

  local legend = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  -- légende à gauche (courte) et texte du point survolé à droite : chacun sa zone, jamais de chevauchement
  legend:SetPoint("BOTTOMLEFT", c, "TOPLEFT", 0, 5)
  legend:SetWidth(w * 0.36)
  legend:SetJustifyH("LEFT")
  legend:SetWordWrap(false)
  ch.legend = legend
  ch.axis[#ch.axis + 1] = legend
  ch.info = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  ch.info:SetPoint("BOTTOMRIGHT", c, "TOPRIGHT", 0, 5)
  ch.info:SetWidth(w * 0.64 - 6)
  ch.info:SetJustifyH("RIGHT")
  ch.info:SetWordWrap(false)
  ch.empty = c:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  ch.empty:SetPoint("CENTER")
  -- échelle des barres de stock (à droite, en haut de la zone des barres)
  ch.stockMax = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  ch.stockMax:SetJustifyH("RIGHT")

  ch.cursor = c:CreateTexture(nil, "OVERLAY") -- repère vertical au survol
  ch.cursor:SetColorTexture(1, 1, 1, 0.25)
  ch.cursor:SetSize(1, h)
  ch.dot = c:CreateTexture(nil, "OVERLAY")   -- point sur la courbe (survol, ou dernier prix)
  ch.dot:SetSize(7, 7)
  ch.dot:SetColorTexture(1, 0.8, 0.4, 1)

  -- bornes de la zone normale au point survolé : petits repères sur la courbe, sans prix sur l'axe
  ch.band = {}
  for i = 1, 2 do
    local tick = c:CreateTexture(nil, "OVERLAY")
    tick:SetColorTexture(0.85, 0.85, 0.85, 0.9)
    tick:SetSize(11, 1)
    ch.band[i] = tick
  end
  ch.price = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  ch.price:SetJustifyH("RIGHT")
  ch.price:SetTextColor(unpack(C_MIN))
  ch.priceTick = c:CreateTexture(nil, "OVERLAY")
  ch.priceTick:SetColorTexture(unpack(C_MIN))
  ch.priceTick:SetSize(6, 2)
  local function hideBand()
    for _, tick in ipairs(ch.band) do tick:Hide() end
    ch.price:Hide(); ch.priceTick:Hide()
    for _, l in ipairs(ch.ylabels) do l:SetAlpha(1) end
  end
  ch.hideBand = hideBand

  local function showPoint(p, now)
    ch.dot:ClearAllPoints()
    ch.dot:SetPoint("CENTER", c, "BOTTOMLEFT", ch.sx(p.t), ch.sy(p.min))
    ch.dot:Show()
    ch.info:SetText(pointText(p, now))
    hideBand()
    local clamp = function(v) return math.max(0, math.min(h, v)) end
    local x, y = ch.sx(p.t), clamp(ch.sy(p.min))
    if p.bu and p.bd then
      for i, v in ipairs({ p.bu, p.bd }) do
        ch.band[i]:ClearAllPoints()
        ch.band[i]:SetPoint("CENTER", c, "BOTTOMLEFT", x, clamp(ch.sy(v)))
        ch.band[i]:Show()
      end
    end
    -- prix de la courbe sur l'axe ; les prix fixes qui le chevauchent s'effacent
    ch.priceTick:ClearAllPoints()
    ch.priceTick:SetPoint("LEFT", c, "BOTTOMLEFT", 0, y)
    ch.priceTick:Show()
    ch.price:ClearAllPoints()
    ch.price:SetPoint("RIGHT", c, "BOTTOMLEFT", -6, y)
    ch.price:SetText(money(p.min))
    ch.price:Show()
    for i, l in ipairs(ch.ylabels) do l:SetAlpha(math.abs(ch.ylabelY[i] - y) < 12 and 0 or 0.6) end
  end
  ch.showPoint = showPoint

  -- défilement : glisser la courbe, ou molette (vers le haut = plus ancien)
  ch.back, ch.maxBack = 0, 0 -- recul actuel et recul possible, en secondes
  local function scrollTo(back)
    back = math.max(0, math.min(ch.maxBack, floor(back / 3600 + 0.5) * 3600))
    if back == ch.back then return end
    ch.back = back
    ch.redraw()
  end
  ch.scrollTo = scrollTo
  local function cursorX() return GetCursorPosition() / c:GetEffectiveScale() end
  c:SetScript("OnMouseDown", function(_, btn)
    if btn == "LeftButton" and ch.maxBack > 0 then ch.drag = { x = cursorX(), back = ch.back, t = 0 } end
  end)
  c:SetScript("OnMouseUp", function() ch.drag = nil end)
  c:SetScript("OnHide", function() ch.drag = nil end)
  c:SetScript("OnMouseWheel", function(_, delta)
    scrollTo(ch.back + delta * (ch.days == 2 and 6 or 24) * 3600)
  end)
  local home = CreateFrame("Button", nil, c, "UIPanelButtonTemplate")
  home:SetSize(88, 18)
  home:SetPoint("TOPRIGHT", -2, -2)
  home:SetText("Maintenant")
  home:SetScript("OnClick", function() scrollTo(0) end)
  home:Hide()
  ch.home = home

  c:SetScript("OnUpdate", function(self)
    local drag = ch.drag
    if drag then
      if not IsMouseButtonDown("LeftButton") then
        ch.drag = nil -- relâché hors du graphique
      elseif GetTime() - drag.t >= 0.04 then -- 25 dessins par seconde au plus, et seulement si la vue a bougé
        drag.t = GetTime()
        scrollTo(drag.back + (cursorX() - drag.x) / w * ch.days * 86400)
      end
    end
    local view = ch.view
    if not view or #view < 2 or not self:GetLeft() then return end
    if not self:IsMouseOver() then
      if ch.cursor:IsShown() then
        ch.cursor:Hide()
        showPoint(view[#view], ch.back == 0)
      end
      return
    end
    local x = GetCursorPosition() / self:GetEffectiveScale() - self:GetLeft()
    local best, bd = view[1], math.huge
    for _, p in ipairs(view) do
      local d = math.abs(ch.sx(p.t) - x)
      if d < bd then best, bd = p, d end
    end
    ch.cursor:ClearAllPoints()
    ch.cursor:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", ch.sx(best.t), 0)
    ch.cursor:Show()
    showPoint(best)
  end)
  return ch
end

-- zone normale (bandes de volatilité) : médiane glissante sur 48 h du prix min, ± 2 écarts types
local function addBands(view, sigma)
  for i, p in ipairs(view) do
    local w = {}
    for j = i, 1, -1 do
      if view[j].t < p.t - 48 * 3600 then break end
      w[#w + 1] = view[j].min
    end
    table.sort(w)
    local c = #w % 2 == 1 and w[(#w + 1) / 2] or (w[#w / 2] + w[#w / 2 + 1]) / 2
    p.bu, p.bd = c * math.exp(2 * sigma), c * math.exp(-2 * sigma)
  end
end

-- repères de temps, selon la durée affichée :
--   ≤ 3 j : un trait par minuit (« Lun 7 ») et des traits discrets à 6 h, 12 h, 18 h
--   ≤ 10 j : un trait par minuit, le jour écrit au milieu (« Lun 7 »)
--   ≤ 45 j : un trait par minuit (plus marqué le lundi), les lundis écrits (« Lun 07/12 »)
--   ≤ 200 j : un trait par lundi (plus marqué le 1er du mois), les mois écrits (« 1 janv. »)
--   au-delà : un trait par mois, un mois écrit sur deux ou trois (l'année en janvier)
local MONTHS = { "janv.", "févr.", "mars", "avr.", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc." }

local function drawDays(ch, t0, t1)
  local span = (t1 - t0) / 86400
  local d = date("*t", t0)
  -- vue courte (≤ 3 j) : on part du minuit d'avant, pour placer aussi les heures du premier jour
  local day = { year = d.year, month = d.month, day = d.day + (span <= 3 and 0 or 1), hour = 0 }
  local n, nl, guard = 0, 0, 0
  local function label(at, text)
    nl = nl + 1
    local l = pooled(ch, "vlabels", nl, function()
      return ch.wrap:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    end)
    l:SetText(text)
    l:ClearAllPoints()
    l:SetPoint("TOP", ch.frame, "BOTTOMLEFT", ch.sx(at), -4)
  end
  while guard < 800 do
    guard = guard + 1
    local m = time(day)
    if m >= t1 then break end
    local dd = date("*t", m)
    local monday, first = dd.wday == 2, dd.day == 1
    local alpha
    if m < t0 then alpha = nil
    elseif span <= 10 then alpha = 0.08
    elseif span <= 45 then alpha = monday and 0.09 or 0.03
    elseif span <= 200 then alpha = first and 0.10 or (monday and 0.03 or nil)
    else alpha = first and 0.07 or nil end
    if alpha then
      n = n + 1
      local g = pooled(ch, "vgrid", n, function()
        local tex = ch.frame:CreateTexture(nil, "BORDER")
        tex:SetWidth(1)
        return tex
      end)
      g:SetColorTexture(1, 1, 1, alpha)
      g:ClearAllPoints()
      g:SetPoint("BOTTOMLEFT", ch.frame, "BOTTOMLEFT", ch.sx(m), 0)
      g:SetHeight(ch.h)
    end
    if span <= 3 then
      -- ≤ 3 j : le jour à minuit, puis 6 h / 12 h / 18 h (traits plus discrets)
      for k = 0, 3 do
        local at = m + k * 21600
        if at >= t0 and at <= t1 then
          label(at, k == 0 and format("%s %d", DOW_SHORT[dd.wday], dd.day) or (k * 6 .. " h"))
          if k > 0 then
            n = n + 1
            local g = pooled(ch, "vgrid", n, function()
              local tex = ch.frame:CreateTexture(nil, "BORDER")
              tex:SetWidth(1)
              return tex
            end)
            g:SetColorTexture(1, 1, 1, 0.035)
            g:ClearAllPoints()
            g:SetPoint("BOTTOMLEFT", ch.frame, "BOTTOMLEFT", ch.sx(at), 0)
            g:SetHeight(ch.h)
          end
        end
      end
    elseif span <= 10 then
      if m + 43200 < t1 then
        local md = date("*t", m + 43200)
        label(m + 43200, format("%s %d", DOW_SHORT[md.wday], md.day))
      end
    elseif span <= 45 then
      if monday then label(m, format("Lun %02d/%02d", dd.day, dd.month)) end
    elseif first and (span <= 200 or (span <= 400 and dd.month % 2 == 1) or (span > 400 and dd.month % 3 == 1)) then
      -- ≤ 200 j : chaque mois ; ≤ 400 j : un mois sur deux ; au-delà : un sur trois (janvier toujours)
      label(m, (span <= 200 and "1 " or "") .. MONTHS[dd.month] .. ((dd.month == 1 and span > 200) and (" " .. dd.year) or ""))
    end
    day.day = day.day + 1
    local nd = date("*t", time(day)) -- normalise (fin de mois)
    day = { year = nd.year, month = nd.month, day = nd.day, hour = 0 }
  end
end

-- vues longues : regroupe les relevés en tranches égales (3 pixels au moins par tranche). Sinon les points
-- horaires récents, à moins d'un pixel les uns des autres, se superposent. Prix et stock : médiane de la tranche.
-- Le dernier point (prix actuel) est gardé tel quel.
local SLOTS = { 3, 6, 12, 24, 72, 168, 336, 720 } -- heures
function HIST.group(view, w)
  local hours = (view[#view].t - view[1].t) / 3600
  if hours <= 240 then return view end -- jusqu'à 10 jours : tous les points
  local step = SLOTS[#SLOTS]
  for _, s in ipairs(SLOTS) do
    if hours / s * 3 <= w then step = s break end
  end
  step = step * 3600
  local function median(v)
    table.sort(v)
    return v[math.ceil(#v / 2)]
  end
  local out, last, i = {}, view[#view], 1
  while i < #view do
    local slot, t, mins, stocks, n = floor((last.t - view[i].t) / step), 0, {}, {}, 0
    while i < #view and floor((last.t - view[i].t) / step) == slot do
      local p = view[i]
      t, n, mins[#mins + 1], stocks[#stocks + 1] = t + p.t, n + 1, p.min, p.stock
      i = i + 1
    end
    if slot > 0 or #out == 0 then -- la dernière tranche est représentée par le prix actuel
      out[#out + 1] = { t = t / n, min = median(mins), stock = median(stocks) }
    end
  end
  out[#out + 1] = last
  return out
end

-- courbe lissée : { {x, y}, ... } en pixels, un point tous les 3 pixels.
-- 1) moyenne pondérée des relevés voisins (gaussienne de SMOOTH_PX pixels) : efface le zigzag d'heure en heure ;
-- 2) interpolation cubique monotone entre ces points : arrondie, sans jamais dépasser les valeurs voisines.
-- Le dernier point reste sur le vrai prix (le prix actuel).
HIST.SMOOTH_PX = 5
function HIST.smooth(view, sx, sy)
  local x, y, raw, n = {}, {}, {}, 0
  for _, p in ipairs(view) do
    local px = sx(p.t)
    if n == 0 or px > x[n] then n = n + 1 end -- deux relevés au même endroit : le dernier compte
    x[n], raw[n] = px, sy(p.min)
  end
  local reach = 3 * HIST.SMOOTH_PX
  for i = 1, n do
    local sum, wsum = raw[i], 1
    for dir = -1, 1, 2 do
      local j = i + dir
      while x[j] and math.abs(x[j] - x[i]) <= reach do
        local w = math.exp(-0.5 * ((x[j] - x[i]) / HIST.SMOOTH_PX) ^ 2)
        sum, wsum, j = sum + w * raw[j], wsum + w, j + dir
      end
    end
    y[i] = sum / wsum
  end
  y[n] = raw[n]
  if n < 2 then return {} end
  local d, m = {}, {} -- pentes des segments, puis tangentes (Fritsch-Carlson)
  for i = 1, n - 1 do d[i] = (y[i + 1] - y[i]) / (x[i + 1] - x[i]) end
  m[1], m[n] = d[1], d[n - 1]
  for i = 2, n - 1 do m[i] = d[i - 1] * d[i] > 0 and 2 * d[i - 1] * d[i] / (d[i - 1] + d[i]) or 0 end
  local out = { { x[1], y[1] } }
  for i = 1, n - 1 do
    local h = x[i + 1] - x[i]
    local steps = math.max(1, math.ceil(h / 3))
    for k = 1, steps do
      local u = k / steps
      local u2, u3 = u * u, u * u * u
      out[#out + 1] = { x[i] + u * h, (2 * u3 - 3 * u2 + 1) * y[i] + (u3 - 2 * u2 + u) * h * m[i]
                                      + (3 * u2 - 2 * u3) * y[i + 1] + (u3 - u2) * h * m[i + 1] }
    end
  end
  return out
end

-- trace une suite de points {x, y} (pixels) avec les traits de la réserve `pool`
function HIST.drawLine(ch, pool, path, thickness, alpha)
  for i = 2, #path do
    local l = pooled(ch, pool, i - 1, function() return ch.frame:CreateLine(nil, "ARTWORK") end)
    l:SetThickness(thickness)
    l:SetColorTexture(C_MIN[1], C_MIN[2], C_MIN[3], alpha)
    l:SetStartPoint("BOTTOMLEFT", ch.frame, path[i - 1][1], path[i - 1][2])
    l:SetEndPoint("BOTTOMLEFT", ch.frame, path[i][1], path[i][2])
  end
end

-- dessine les `days` derniers jours (moins le recul choisi en défilant) ; renvoie la variation du prix min sur la période
local renderChart
function renderChart(ch, pts, days, sigma)
  local first, last = pts and pts[1], pts and pts[#pts]
  local key = last and table.concat({ days, #pts, first.t, first.min, last.t, last.min }, ":")
  if ch.key0 ~= key then ch.key0, ch.back, ch.drag = key, 0, nil end -- autre objet, autre durée ou nouvelles données
  local reach = first and HIST.REACH[days]
  ch.days = days
  ch.maxBack = reach and math.max(0, floor((math.min(reach * 86400, house.ts - first.t) - days * 86400) / 3600) * 3600) or 0
  ch.back = math.min(ch.back, ch.maxBack)
  ch.redraw = function() renderChart(ch, pts, days, sigma) end
  ch.frame:EnableMouse(ch.maxBack > 0)
  ch.frame:EnableMouseWheel(ch.maxBack > 0)
  ch.home:SetShown(ch.back > 0)
  -- days = 0 : tout l'historique
  hidePool(ch, "lines"); hidePool(ch, "raw"); hidePool(ch, "fills"); hidePool(ch, "vgrid"); hidePool(ch, "vlabels"); hidePool(ch, "bars")
  ch.stockMax:Hide()
  ch.cursor:Hide()
  ch.dot:Hide()
  ch.hideBand()
  local tmax = house.ts - ch.back
  local view, tmin = {}, days > 0 and tmax - days * 86400 or -math.huge
  for _, p in ipairs(pts or {}) do
    if p.t >= tmin and (ch.back == 0 or p.t <= tmax) then view[#view + 1] = p end
  end
  if #view >= 2 then view = HIST.group(view, ch.w) end
  ch.view = view
  local ok = #view >= 2
  for _, w in ipairs(ch.axis) do w:SetShown(ok) end
  if not ok then
    ch.info:SetText("")
    ch.empty:SetText(#(pts or {}) >= 2 and (ch.back > 0 and "Pas assez de relevés à ces dates." or "Pas assez de points sur " .. days .. " jours.")
                     or (not pts and HIST.problem()) or "Pas encore d'historique pour cet objet.")
    ch.empty:Show()
    return nil
  end
  ch.empty:Hide()

  -- zone normale : notion court terme (48 h), seulement sur les vues ≤ 31 jours
  local span = (view[#view].t - view[1].t) / 86400
  ch.hourly = span <= 10
  if span > 31 then sigma = nil end
  local smax = 0
  for _, p in ipairs(view) do if p.stock and p.stock > smax then smax = p.stock end end
  ch.legend:SetText(AMBER .. "—|r prix" .. (sigma and "   |TInterface\\Buttons\\WHITE8X8:8:8:0:0:8:8:0:8:0:8:110:110:110|t zone" or "")
    .. (smax > 0 and "   |TInterface\\Buttons\\WHITE8X8:8:8:0:0:8:8:0:8:0:8:90:130:200|t stock" or ""))
  if sigma then addBands(view, sigma) else
    for _, p in ipairs(view) do p.bu, p.bd = nil, nil end
  end
  local lo, hi = math.huge, 0
  for _, p in ipairs(view) do
    lo, hi = math.min(lo, p.min, p.bd or p.min), math.max(hi, p.min, p.bu or p.min)
  end
  local pad = (hi - lo) * 0.08
  if pad == 0 then pad = math.max(1, hi * 0.1) end
  lo, hi = math.max(0, lo - pad), hi + pad
  local t0, t1 = view[1].t, view[#view].t
  if ch.back > 0 then t0, t1 = tmin, tmax end -- échelle fixe : la courbe glisse sans s'étirer
  ch.sx = function(t) return (t - t0) / (t1 - t0) * ch.w end
  ch.sy = function(v) return (v - lo) / (hi - lo) * ch.h end

  for i, label in ipairs(ch.ylabels) do
    -- seulement le bas et le haut de l'échelle (le prix du milieu n'apportait rien et encombrait)
    label:SetText(i == 2 and "" or money(floor(lo + (hi - lo) * (i - 1) / 2 + 0.5)))
  end
  drawDays(ch, t0, t1)

  -- stock en vente : barres bleutées dans le bas du graphique (30 % de la hauteur = le plus gros stock affiché)
  if smax > 0 then
    local bh = ch.h * 0.3
    for i, p in ipairs(view) do
      if p.stock then
        local x = ch.sx(p.t)
        local xl = i > 1 and (ch.sx(view[i - 1].t) + x) / 2 or x
        local xr = i < #view and (x + ch.sx(view[i + 1].t)) / 2 or x
        local b = pooled(ch, "bars", i, function()
          local tex = ch.frame:CreateTexture(nil, "BORDER")
          tex:SetColorTexture(0.35, 0.5, 0.8, 0.3)
          return tex
        end)
        b:ClearAllPoints()
        b:SetPoint("BOTTOMLEFT", ch.frame, "BOTTOMLEFT", xl, 0)
        b:SetSize(math.max(1, xr - xl - 1), math.max(1, p.stock / smax * bh))
      end
    end
    ch.stockMax:ClearAllPoints()
    ch.stockMax:SetPoint("BOTTOMRIGHT", ch.frame, "BOTTOMRIGHT", -2, bh + 1) -- dans le cadre (pas de marge à droite)
    ch.stockMax:SetText(BreakUpLargeNumbers and BreakUpLargeNumbers(smax) or tostring(smax))
    ch.stockMax:Show()
  end

  -- zone normale : remplissage gris entre les bandes
  if sigma then
    for i = 2, #view do
      local a, b = view[i - 1], view[i]
      local f = pooled(ch, "fills", i - 1, function()
        local tex = ch.frame:CreateTexture(nil, "BORDER")
        tex:SetColorTexture(1, 1, 1, 0.09)
        return tex
      end)
      local x0, x1 = ch.sx(a.t), ch.sx(b.t)
      local yb, yt = ch.sy((a.bd + b.bd) / 2), ch.sy((a.bu + b.bu) / 2)
      f:ClearAllPoints()
      f:SetPoint("BOTTOMLEFT", ch.frame, "BOTTOMLEFT", x0, yb)
      f:SetSize(math.max(1, x1 - x0), math.max(1, yt - yb))
    end
  end

  -- prix min : relevés réels en trait fin et pâle (les creux restent visibles), courbe lissée par-dessus
  if ch.frame.CreateLine then
    local path = {}
    for i, p in ipairs(view) do path[i] = { ch.sx(p.t), ch.sy(p.min) } end
    HIST.drawLine(ch, "raw", path, 1, 0.35)
    HIST.drawLine(ch, "lines", HIST.smooth(view, ch.sx, ch.sy), 2, 1)
  else -- client sans lignes : des points
    for i = 2, #view do
      local l = pooled(ch, "lines", i - 1, function()
        local tex = ch.frame:CreateTexture(nil, "ARTWORK")
        tex:SetSize(3, 3)
        return tex
      end)
      l:SetColorTexture(unpack(C_MIN))
      l:ClearAllPoints()
      l:SetPoint("CENTER", ch.frame, "BOTTOMLEFT", ch.sx(view[i].t), ch.sy(view[i].min))
    end
  end
  ch.showPoint(view[#view], ch.back == 0)
  return (view[#view].min / view[1].min - 1) * 100
end

-- ===================================================================== quand vendre
local DOWS = { "Lun", "Mar", "Mer", "Jeu", "Ven", "Sam", "Dim" }
local DOW_LONG = { "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche" }
local BANDS = { "Nuit 0-6 h", "Matin 6-12 h", "Après-midi 12-18 h", "Soir 18-24 h" }
local BAND_LONG = { "la nuit (0-6 h", "le matin (6-12 h", "l'après-midi (12-18 h", "le soir (18-24 h" }
local WHEN_MIN_SPREAD = 4    -- écart (%) en dessous duquel on ne conseille rien
local WHEN_DOW_DAYS = 21     -- jours de relevés avant de conseiller un jour de la semaine

local function pctShort(v)
  if not v then return GREY .. "·|r" end
  return format("%s%+d %%|r", v > 0 and GREEN or v < 0 and RED or "|cffcccccc", v)
end

-- moyenne des cases disponibles d'une ligne ou d'une colonne
local function marginal(p, dow, band)
  local s, n = 0, 0
  for d = 1, 7 do
    for b = 1, 4 do
      local v = p.cell[(d - 1) * 4 + b]
      if v and (not dow or d == dow) and (not band or b == band) then s, n = s + v, n + 1 end
    end
  end
  return n > 0 and s / n or nil
end

local function bestWorst(values, count)
  local best, worst
  for i = 1, count do
    local v = values[i]
    if v then
      if not best or v > values[best] then best = i end
      if not worst or v < values[worst] then worst = i end
    end
  end
  return best, worst
end

local function renderWhen(w, id)
  local p = parseProfile(house, id)
  for _, c in ipairs(w.cells) do c.bg:Hide(); c.txt:SetText("") end
  if not p then
    w.advice:SetText(GREY .. "Pas encore assez de relevés pour cet objet (il faut qu'il soit en vente régulièrement).|r")
    w.act:SetText("")
    w.rel:SetText("")
    return
  end
  for i = 1, 28 do
    local v, c = p.cell[i], w.cells[i]
    if v then
      local k = math.min(1, math.abs(v) / 15) -- couleur pleine à ±15 %
      if v >= 0 then c.bg:SetColorTexture(0.24, 0.86, 0.52, 0.08 + 0.5 * k)
      else c.bg:SetColorTexture(1, 0.3, 0.3, 0.08 + 0.5 * k) end
      c.bg:Show()
    end
    c.txt:SetText(pctShort(v))
  end
  -- conseil : moment de la journée (toutes semaines confondues), puis jour si assez de recul
  local bandV, dowV = {}, {}
  for b = 1, 4 do bandV[b] = marginal(p, nil, b) end
  for d = 1, 7 do dowV[d] = marginal(p, d, nil) end
  local lines = {}
  local bb, bw = bestWorst(bandV, 4)
  if bb and bandV[bb] - bandV[bw] >= WHEN_MIN_SPREAD then
    lines[#lines + 1] = format("Moment de la journée : plutôt %s, %s), éviter %s, %s).", BAND_LONG[bb],
                               pctShort(floor(bandV[bb] + 0.5)), BAND_LONG[bw], pctShort(floor(bandV[bw] + 0.5)))
  else
    lines[#lines + 1] = "Moment de la journée : pas d'écart notable, vends quand tu veux."
  end
  if p.days >= WHEN_DOW_DAYS then
    local db, dw = bestWorst(dowV, 7)
    if db and dowV[db] - dowV[dw] >= WHEN_MIN_SPREAD then
      lines[#lines + 1] = format("Jour : plutôt le %s (%s), éviter le %s (%s).", DOW_LONG[db],
                                 pctShort(floor(dowV[db] + 0.5)), DOW_LONG[dw], pctShort(floor(dowV[dw] + 0.5)))
    else
      lines[#lines + 1] = "Jour : pas d'écart notable entre les jours de la semaine."
    end
  else
    lines[#lines + 1] = GREY .. "Jour de la semaine : conseil disponible après 3 semaines de relevés.|r"
  end
  w.advice:SetText(table.concat(lines, "\n"))
  local parts = {}
  for b = 1, 4 do
    local v = p.actBand[b]
    parts[#parts + 1] = format("%s %s", BANDS[b]:match("^(%S+)"), v and format("x%.1f", v) or "·")
  end
  w.act:SetText("Acheteurs (ventes vs moyenne) : " .. table.concat(parts, "   "))
  w.rel:SetText(GREY .. format("Basé sur ~%d jours de relevés. Les cases montrent le prix min habituel à ce moment-là, "
    .. "comparé à la moyenne de l'objet.%s|r", p.days, p.days < 14 and " Encore peu de recul : à prendre avec prudence." or ""))
end

local function createWhen(parent, w, h)
  local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
  f:SetSize(w, h)
  f:SetFrameLevel((parent:GetFrameLevel() or 1) + 20)
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0.05, 0.05, 0.05, 1) -- masque la courbe dessous
  local W = { frame = f, cells = {} }
  local LABEL_W, CELL_H = 44, 22
  local cw = (w - LABEL_W) / 4
  for b = 1, 4 do
    local l = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    l:SetPoint("TOP", f, "TOPLEFT", LABEL_W + (b - 0.5) * cw, -2)
    l:SetText(BANDS[b])
  end
  for d = 1, 7 do
    local y = -18 - (d - 1) * (CELL_H + 2)
    local l = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l:SetPoint("LEFT", f, "TOPLEFT", 2, y - CELL_H / 2)
    l:SetText(DOWS[d])
    for b = 1, 4 do
      local c = {}
      c.bg = f:CreateTexture(nil, "ARTWORK")
      c.bg:SetSize(cw - 3, CELL_H)
      c.bg:SetPoint("TOPLEFT", LABEL_W + (b - 1) * cw, y)
      c.txt = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      c.txt:SetPoint("CENTER", c.bg, "CENTER")
      W.cells[(d - 1) * 4 + b] = c
    end
  end
  local yTxt = -18 - 7 * (CELL_H + 2) - 6
  W.advice = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  W.advice:SetPoint("TOPLEFT", 2, yTxt)
  W.advice:SetPoint("RIGHT", f, "RIGHT", -2, 0)
  W.advice:SetJustifyH("LEFT")
  W.act = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  W.act:SetPoint("TOPLEFT", W.advice, "BOTTOMLEFT", 0, -6)
  W.act:SetPoint("RIGHT", f, "RIGHT", -2, 0)
  W.act:SetJustifyH("LEFT")
  W.rel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  W.rel:SetPoint("TOPLEFT", W.act, "BOTTOMLEFT", 0, -6)
  W.rel:SetPoint("RIGHT", f, "RIGHT", -2, 0)
  W.rel:SetJustifyH("LEFT")
  f:Hide()
  return W
end

-- ===================================================================== fenêtre principale

local W, H = 800, 470
local LW = 300               -- largeur de la colonne de gauche (recherche)
local ROWS, ROW_H = 13, 24
local main                   -- la fenêtre (créée à la première ouverture)
local index                  -- tous les objets connus : { id, key (nom normalisé) }

local function buildIndex()
  index = {}
  local seen = {}
  local function add(id)
    if not seen[id] then
      seen[id] = true
      index[#index + 1] = { id = id, key = norm((nameOf(id))) }
    end
  end
  if BZT_DATA.names then for id in pairs(BZT_DATA.names) do add(id) end end
  for id in pairs(house.items) do add(id) end
  if house.hist then for id in pairs(house.hist) do add(id) end end
end

local function search(text)
  local q = norm(text)
  local words = {}
  for w in q:gmatch("%S+") do words[#words + 1] = w end
  q = table.concat(words, " ")
  local num, res = tonumber(q), {}
  if #words == 0 then return res end
  for _, it in ipairs(index) do
    local ok = true
    for _, w in ipairs(words) do
      if not it.key:find(w, 1, true) then ok = false break end
    end
    if ok or it.id == num then
      local s = it.key:find(q, 1, true)
      local score = it.id == num and 0 or s == 1 and 1 or (s and it.key:sub(s - 1, s - 1) == " ") and 2 or 3
      local e = house.items[it.id]
      res[#res + 1] = { id = it.id, score = score, listed = e and e[1] and 0 or 1, vol = e and e[4] or 0, key = it.key }
    end
  end
  table.sort(res, function(a, b)
    if a.score ~= b.score then return a.score < b.score end
    if a.listed ~= b.listed then return a.listed < b.listed end
    if a.vol ~= b.vol then return a.vol > b.vol end
    return a.key < b.key
  end)
  return res
end

local refreshList, selectItem -- déclarées plus bas

local function addRecent(id)
  local r = initSaved().recent
  for i = #r, 1, -1 do
    if r[i] == id then table.remove(r, i) end
  end
  table.insert(r, 1, id)
  while #r > MAX_RECENT do table.remove(r) end
end

local function toggleFav(id)
  local fav = initSaved().fav
  fav[id] = not fav[id] or nil
  refreshList(true)
  if main.current == id then selectItem(id, true) end
end

-- favoris regroupés par type d'objet du jeu (ordre d'affichage, puis noms en français)
local CLASS_ORDER = { 7, 0, 9, 5, 4, 2, 3, 1, 6, 11, 12, 13, 15 }
local CLASS_NAME = { [0] = "Consommables", [1] = "Sacs", [2] = "Armes", [3] = "Gemmes", [4] = "Armures",
                     [5] = "Composants", [6] = "Projectiles", [7] = "Artisanat", [9] = "Recettes", [11] = "Carquois",
                     [12] = "Quête", [13] = "Clés", [15] = "Divers" }
local getInstant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant

local function classOf(id)
  local cls = getInstant and select(6, getInstant(id))
  return CLASS_NAME[cls] and cls or 15 -- inconnu -> Divers
end

-- lignes regroupées par type d'objet : un titre repliable par catégorie, puis ses lignes (ordre conservé).
-- byRank : catégories dans l'ordre de leur meilleur résultat (recherche) au lieu de l'ordre fixe
local function addGrouped(out, rows, closed, byRank)
  local groups, order = {}, {}
  for _, r in ipairs(rows) do
    local c = classOf(r.id)
    if not groups[c] then
      groups[c] = {}
      order[#order + 1] = c
    end
    table.insert(groups[c], r)
  end
  for _, c in ipairs(byRank and order or CLASS_ORDER) do
    local g = groups[c]
    if g then
      out[#out + 1] = { header = c, text = format("%s%s %s|r %s(%d)|r", AMBER, closed[c] and "+" or "-",
                                                 CLASS_NAME[c], GREY, #g) }
      if not closed[c] then
        for _, r in ipairs(g) do out[#out + 1] = r end
      end
    end
  end
end

-- contenu de la liste selon l'onglet : { {id=, right=texte de droite} ou {header=classe, text=}, ... }
local function listItems()
  local tab, out = main.tab, {}
  local function priceOf(id)
    local e = entry(id)
    return e and e[1] and money(e[1]) or GREY .. "pas en vente|r"
  end
  if tab == "fav" then
    local ids = {}
    for id in pairs(initSaved().fav) do ids[#ids + 1] = id end
    local total = #ids
    table.sort(ids, function(a, b) return norm((nameOf(a))) < norm((nameOf(b))) end)
    local rows = {}
    for _, id in ipairs(ids) do rows[#rows + 1] = { id = id, right = priceOf(id) } end
    addGrouped(out, rows, initSaved().favClosed)
    main.count:SetText(total == 0 and GREY .. "Aucun favori : clic droit sur un objet pour l'ajouter.|r"
                       or total .. " favori" .. (total > 1 and "s" or "") .. GREY .. " · clic sur une catégorie pour la replier|r")
  elseif tab == "flip" then
    local rows, invested, n, potGain, potCost = {}, 0, 0, 0, 0
    for id, f in pairs(initSaved().flip) do
      if f.qty and f.qty > 0 then
        -- gain si tout le stock était vendu au prix min du dernier scan (après les 5 % de l'HV)
        local gain = FL.nowGain(id, f)
        local right
        if gain then
          right = format("%dx  %s %s", f.qty, FL.signed(gain), FL.pct(gain, f.cost))
          potGain, potCost = potGain + gain, potCost + f.cost
        else
          right = format("%dx  %spas en vente|r", f.qty, GREY)
        end
        rows[#rows + 1] = { id = id, gain = gain, right = right }
        invested, n = invested + f.cost, n + 1
      end
    end
    -- les plus gros gains en haut, les pertes en bas, les objets pas en vente à la fin
    table.sort(rows, function(a, b)
      if (a.gain ~= nil) ~= (b.gain ~= nil) then return a.gain ~= nil end
      if a.gain and b.gain and a.gain ~= b.gain then return a.gain > b.gain end
      return a.id < b.id
    end)
    local total, nSales = 0, 0
    for _, a in ipairs(FL.archive()) do total, nSales = total + a.g, nSales + 1 end
    -- première ligne : ouvre l'archive de tous les gains
    out[1] = { action = FL.gainsToggle, text = format("%s> Archive des gains|r  %s", AMBER,
                                                      nSales > 0 and (FL.signed(total) .. GREY .. format(" · %d vente%s|r", nSales, nSales > 1 and "s" or ""))
                                                      or GREY .. "aucune vente encore|r") }
    out[2] = { action = function() FL.manualPrompt() end, text = AMBER .. "+ Ajouter un achat fait sans le suivi|r" }
    for _, r in ipairs(rows) do out[#out + 1] = r end
    main.count:SetText(n == 0 and GREY .. "Aucun achat suivi : allume « Suivi revente » au-dessus de l'HV.|r"
      or format("%d objet%s · investi %s · si vendu : %s %s", n, n > 1 and "s" or "", money(invested),
                FL.signed(potGain), FL.pct(potGain, potCost)))
  elseif tab == "night" then
    local list, now = {}, {}
    for id, n in pairs(house.night or {}) do
      local r = { id = id, wins = n[1], gain = n[2],
                  right = format("%s%s|r %s%+.0f%% %d/7|r", NS.buyNow(id) and GREEN .. "<= " or "<= ", money(n[3]), GREY, n[2] / 10, n[1]) }
      list[#list + 1] = r
    end
    -- les plus réguliers d'abord, puis les meilleurs gains
    table.sort(list, function(a, b)
      if a.wins ~= b.wins then return a.wins > b.wins end
      if a.gain ~= b.gain then return a.gain > b.gain end
      return a.id < b.id
    end)
    local rest, closed = {}, initSaved().nightClosed
    for _, r in ipairs(list) do table.insert(NS.buyNow(r.id) and now or rest, r) end
    if #now > 0 then -- prix déjà sous le maximum, et c'est la nuit
      out[1] = { header = "nowClosed", text = format("%s%s À acheter maintenant|r %s(%d)|r", GREEN,
                                                     closed.nowClosed and "+" or "-", GREY, #now) }
      if not closed.nowClosed then for _, r in ipairs(now) do out[#out + 1] = r end end
    end
    for kind, label in ipairs(NS.KINDS) do
      local g = {}
      for _, r in ipairs(rest) do if NS.of(r.id)[6] == kind then g[#g + 1] = r end end
      if #g > 0 then
        local key = "kind" .. kind
        local shut = closed[key]
        out[#out + 1] = { header = key, text = format("%s%s %s|r %s(%d)|r", AMBER, shut and "+" or "-", label, GREY, #g) }
        if not shut then for _, r in ipairs(g) do out[#out + 1] = r end end
      end
    end
    -- en bas : motif hebdomadaire encore à l'essai, triés par le gain de la moins bonne semaine
    local week = {}
    for id, n in pairs(house.week or {}) do
      week[#week + 1] = { id = id, week = true, worst = n[2],
                          right = format("<= %s %s%+.0f%%|r", money(n[3]), GREY, n[2] / 10) }
    end
    if #week > 0 then
      table.sort(week, function(a, b) if a.worst ~= b.worst then return a.worst > b.worst end return a.id < b.id end)
      out[#out + 1] = { header = "weekClosed", text = format("%s%s En test : samedi > mercredi|r %s(%d)|r", NS.COL,
                                                             closed.weekClosed and "+" or "-", GREY, #week) }
      if not closed.weekClosed then for _, r in ipairs(week) do out[#out + 1] = r end end
    end
    main.count:SetText(not house.night and GREY .. "Données pas encore disponibles : attends la prochaine mise à jour.|r"
      or #list == 0 and GREY .. "Aucun objet assez régulier en ce moment.|r"
      or format("%d objet%s · achat 21h-5h, revente 15h-21h", #list, #list > 1 and "s" or ""))
  elseif tab == "deals" then
    -- décrochages : par gain net par unité (après commission)
    local drops, slides, shorts = {}, {}, {}
    for id, e in pairs(house.items) do
      local kind, ref = dealInfo(e)
      if e[17] and e[1] then shorts[#shorts + 1] = { id = id, gold = (e[8] or 0) * e[1], stock = e[17] } end
      if kind == 1 then
        drops[#drops + 1] = { id = id, gain = ref * AH_CUT - e[1], pct = (1 - e[1] / ref) * 100 }
      elseif kind == 2 then
        slides[#slides + 1] = { id = id, gold = (e[8] or 0) * e[1] }
      end
    end
    table.sort(drops, function(a, b) if a.gain ~= b.gain then return a.gain > b.gain end return a.id < b.id end)
    local closed = initSaved().dealClosed
    -- pénuries (voir bz/market.py shortages) : groupe ouvert par défaut, en tête ; gros marchés d'abord
    if #shorts > 0 then
      table.sort(shorts, function(a, b) if a.gold ~= b.gold then return a.gold > b.gold end return a.id < b.id end)
      local shut = closed.shortClosed
      out[#out + 1] = { header = "shortClosed", text = format("%s%s Pénurie : le prix remonte souvent|r %s(%d)|r", GREEN,
                                                             shut and "+" or "-", GREY, #shorts) }
      if not shut then
        for _, sh in ipairs(shorts) do
          out[#out + 1] = { id = sh.id, right = priceOf(sh.id) .. format(" %sstock %d%%|r", GREEN, sh.stock) }
        end
      end
    end
    local rows = {}
    for _, d in ipairs(drops) do
      rows[#rows + 1] = { id = d.id, right = priceOf(d.id) .. format(" %s-%d%%|r", GREEN, floor(d.pct + 0.5)) }
    end
    addGrouped(out, rows, closed) -- par type ; dans chaque type : les plus gros gains par unité d'abord
    -- baisses continues : pas des occasions d'achat (le prix peut continuer de chuter) : groupe à part, replié
    if #slides > 0 then
      table.sort(slides, function(a, b) return a.gold > b.gold end)
      local open = closed.slideOpen
      out[#out + 1] = { header = "slideOpen", text = format("%s%s En baisse : prudence|r %s(%d)|r", AMBER,
                                                           open and "-" or "+", GREY, #slides) }
      if open then
        for _, s in ipairs(slides) do
          out[#out + 1] = { id = s.id, right = priceOf(s.id) .. " " .. AMBER .. "baisse|r" }
        end
      end
    end
    main.count:SetText(#drops + #slides + #shorts == 0 and GREY .. "Pas d'affaire repérée pour l'instant.|r"
                       or format("%s%d pénurie%s|r · %s%d décrochage%s|r · %s%d en baisse|r %s(groupe en bas)|r",
                                 GREEN, #shorts, #shorts > 1 and "s" or "", GREEN, #drops,
                                 #drops > 1 and "s" or "", AMBER, #slides, GREY))
  else
    local text = main.search:GetText() or ""
    if text:find("%S") then
      local rows = {}
      for _, r in ipairs(search(text)) do rows[#rows + 1] = { id = r.id, right = priceOf(r.id) } end
      addGrouped(out, rows, main.searchClosed, true) -- catégorie du meilleur résultat en premier
      main.count:SetText(#rows == 0 and GREY .. "Aucun objet trouvé.|r"
                         or #rows .. " résultat" .. (#rows > 1 and "s" or ""))
    else
      for _, id in ipairs(initSaved().recent) do out[#out + 1] = { id = id, right = priceOf(id) } end
      main.count:SetText(#out == 0 and GREY .. "Tape le nom d'un objet (même partiel, sans accents).|r"
                         or "Consultés récemment")
    end
  end
  return out
end

local function updateRows()
  local list, fav = main.list, initSaved().fav
  for i, row in ipairs(main.rows) do
    local it = list[main.offset + i]
    row.header = it and it.header or false
    row.action = it and it.action or false
    row.week = it and it.week or false
    if it and (it.header or it.action) then -- titre de catégorie (favoris) ou ligne-bouton (archive)
      row.id = nil
      row.icon:SetTexture(nil)
      row.name:SetText(it.text)
      row.right:SetText("")
      row.sel:Hide()
      row.cur:SetShown(main.offset + i == main.cursor)
      row:Show()
    elseif it then
      row.id = it.id
      row.icon:SetTexture(itemIcon(it.id))
      row.name:SetText((fav[it.id] and STAR .. " " or "") .. coloredName(it.id))
      row.right:SetText(it.right)
      row.sel:SetShown(it.id == main.current)
      row.cur:SetShown(main.offset + i == main.cursor)
      row:Show()
    else
      row.id = nil
      row:Hide()
    end
  end
  local maxOff = math.max(0, #list - ROWS)
  main.scroll:SetShown(maxOff > 0)
  main.scroll.guard = true
  main.scroll:SetMinMaxValues(0, maxOff)
  main.scroll:SetValue(main.offset)
  main.scroll.guard = false
end

function refreshList(keepOffset)
  main.list = listItems()
  if not keepOffset then
    main.offset, main.cursor = 0, 1
    -- curseur sur le premier objet (pas sur un titre de catégorie) : Entrée ouvre le meilleur résultat
    for i, it in ipairs(main.list) do
      if not (it.header or it.action) then main.cursor = i; break end
    end
  end
  main.offset = math.max(0, math.min(main.offset, #main.list - ROWS))
  main.cursor = math.max(1, math.min(main.cursor, #main.list))
  updateRows()
end

-- périodes de la courbe (days = 0 : tout l'historique)
local PERIODS = {
  { days = 2, label = "48 h", w = 46 },
  { days = 7, label = "7 j", w = 46 },
  { days = 30, label = "30 j", w = 46 },
  { days = 90, label = "90 j", w = 46 },
  { days = 365, label = "1 an", w = 46 },
  { days = 0, label = "Tout", w = 46 },
}

-- volatilité de la bande grise : e[15] (écart au niveau des 48 h) ; à défaut e[11] ; au moins ±6 %
local function bandSigma(e)
  local s = e and (e[15] or e[11])
  return s and math.max(s, 30) / 1000
end

local function setTab(tab)
  main.tab = tab
  for k, b in pairs(main.tabs) do b:SetEnabled(k ~= tab) end
  refreshList()
end

local function moveCursor(delta)
  local n = #main.list
  if n == 0 then return end
  main.cursor = math.max(1, math.min(n, main.cursor + delta))
  if main.cursor <= main.offset then main.offset = main.cursor - 1 end
  if main.cursor > main.offset + ROWS then main.offset = main.cursor - ROWS end
  updateRows()
end

function selectItem(id, keepRecent)
  local d = main.detail
  main.current = id
  if not keepRecent then addRecent(id) end
  d.none:Hide()
  d.box:Show()
  d.icon:SetTexture(itemIcon(id))
  d.name:SetText(coloredName(id))
  d.star:GetNormalTexture():SetDesaturated(not saved.fav[id])
  d.star:SetAlpha(saved.fav[id] and 1 or 0.35)

  local e = entry(id)
  local pts = parseHistory(house, id)

  -- chiffres clés : une question par case ; couleurs du point de vue de l'acheteur (vert = bas, rouge = haut)
  local selling = e and e[1]
  -- 1. combien ça coûte ?
  d.v[1]:SetText(selling and money(e[1]) or GREY .. "pas en vente|r")
  d.s[1]:SetText("")
  -- 2. cher ou pas ?
  local usual = e and e[6] and e[6] > 0 and e[6]
  local gap = selling and usual and (e[1] / usual - 1) * 100
  d.v[2]:SetText(usual and money(usual) .. (gap and format(" %s%+.0f%%|r", gap <= -5 and GREEN or gap >= 5 and RED or GREY, gap) or "")
                 or GREY .. "—|r")
  d.s[2]:SetText("")
  -- 3. le stock est-il plus bas ou plus haut que d'habitude ?
  local now, avg = HIST.stock(pts, house.ts)
  local share = selling and now and avg and now / avg * 100
  d.v[3]:SetText(share and format("%s%.0f %%|r", share < 80 and GREEN or share > 125 and RED or GREY, share) or GREY .. "—|r")
  d.s[3]:SetText(share and format("%s%s (moy. %s)|r", GREY, HIST.short(now), HIST.short(avg)) or "")
  -- 4. en combien de temps le stock actuel part-il ?
  local perDay = e and e[8] and e[8] / 10
  local left = GREY .. "—|r"
  if perDay and perDay <= 0 then
    left = GREY .. "aucune vente|r"
  elseif perDay and selling and now then
    local n = now / perDay
    left = n > 30 and "> 30 jours" or n >= 2 and format("~%.0f jours", n)
           or n >= 1 / 24 and format("~%.0f h", n * 24) or "< 1 h"
  end
  d.v[4]:SetText(left)
  d.s[4]:SetText(perDay and perDay > 0 and format("%s%s vendus/j|r", GREY, perDay < 1 and "< 1" or "~" .. HIST.short(perDay)) or "")

  -- badges courts ; le détail est dans l'infobulle (survol)
  local chips, tips = {}, {}
  local kind, ref = dealInfo(e)
  if kind == 1 then
    local pct = floor((1 - e[1] / ref) * 100 + 0.5)
    chips[#chips + 1] = format("%sDécrochage -%d %%|r", GREEN, pct)
    tips[#tips + 1] = { GREEN .. "Décrochage|r", format("%d %% sous son prix normal des dernières 48 h. Gain ~%s par unité "
      .. "si tu le revends à ce prix (après les 5 %% de commission).", pct, money(ref * AH_CUT - e[1])) }
  elseif kind == 2 then
    chips[#chips + 1] = AMBER .. "Baisse continue|r"
    tips[#tips + 1] = { AMBER .. "Baisse continue|r", "Le prix baisse depuis plusieurs jours : il peut continuer. Prudence avant d'acheter." }
  end
  if e and e[17] then
    chips[#chips + 1] = GREEN .. "Pénurie|r"
    tips[#tips + 1] = { GREEN .. "Pénurie|r", format("Stock à %d %% de sa moyenne des 7 jours, %d %% des annonces habituelles, "
      .. "et le prix n'a pas encore monté. Test du 11/12 : le prix a couvert la commission 24 h plus tard dans 3 cas sur 4 "
      .. "(perte de plus de 5 %% dans moins d'un cas sur 10). Peu de recul : à confirmer.", e[17], e[18] or 0) }
  end
  local ns = NS.of(id)
  if ns then
    chips[#chips + 1] = format("%sTrading %d/7|r", NS.COL, ns[1])
    tips[#tips + 1] = { NS.COL .. "Trading|r", NS.text(ns) }
  end
  if e and e[14] then
    chips[#chips + 1] = format("%sStock x%.1f / 24 h|r", RED, e[14] / 100)
    tips[#tips + 1] = { RED .. "Afflux de stock|r", format("%.1f fois plus d'unités en vente qu'il y a 24 h. "
      .. "Historiquement, le prix baisse dans plus d'un cas sur deux le lendemain.", e[14] / 100) }
  end
  if not (e and e[1]) then chips[#chips + 1] = GREY .. "Aucune enchère en ce moment|r" end
  d.sub:SetText(table.concat(chips, GREY .. "   |   |r"))
  d.tips = tips

  -- périodes : on ne propose que celles qui montrent plus que la précédente
  local oldest = pts and pts[1] and (house.ts - pts[1].t) / 86400 or 0
  local avail, prev = {}, nil
  for i, pd in ipairs(PERIODS) do
    local ok = i <= 2 or oldest > PERIODS[i - 1].days * 1.1
    avail[i] = ok
    d.periodBtn[i]:SetShown(ok)
    if ok then
      d.periodBtn[i]:ClearAllPoints()
      if prev then d.periodBtn[i]:SetPoint("LEFT", prev, "RIGHT", 4, 0) else d.periodBtn[i]:SetPoint("TOPLEFT", 0, -112) end
      prev = d.periodBtn[i]
    end
  end
  d.bWhen:ClearAllPoints()
  d.bWhen:SetPoint("LEFT", prev, "RIGHT", 12, 0)
  -- période choisie ; si elle n'est pas disponible ou n'a pas assez de points, la plus proche qui convient
  local days = saved.days
  local sel
  for i, pd in ipairs(PERIODS) do
    if pd.days == days then sel = i end
  end
  sel = sel or 1
  while sel > 1 and not avail[sel] do sel = sel - 1 end
  local function count(dd)
    local n = 0
    for _, p in ipairs(pts or {}) do
      if dd == 0 or p.t >= house.ts - dd * 86400 then n = n + 1 end
    end
    return n
  end
  while sel < #PERIODS and avail[sel + 1] and count(PERIODS[sel].days) < 2 do sel = sel + 1 end
  if sel == 1 and count(PERIODS[1].days) < 2 then sel = 2 end
  days = PERIODS[sel].days
  local when = saved.view == "when"
  for i, b in ipairs(d.periodBtn) do b:SetEnabled(when or i ~= sel) end
  d.bWhen:SetEnabled(not when)
  d.chart.wrap:SetShown(not when)
  if not when then renderChart(d.chart, pts, days, bandSigma(e)) end
  d.when.frame:SetShown(when)
  if when then renderWhen(d.when, id) end
  updateRows()
end

local function setDays(days)
  initSaved().days = days
  saved.view = "chart"
  if main.current then selectItem(main.current, true) end
end

-- Maj+clic : envoie l'objet là où un lien est attendu (chat ouvert, recherche de l'HV ou d'Auctionator)
local function sendLink(id)
  local link = itemLink(id)
  if not link then return end
  main.inserting = true -- notre propre lien : ne pas relancer de recherche dans le terminal
  -- notre champ de recherche ne doit pas garder le clavier, sinon l'HV et Auctionator ignorent le lien
  if main.search:HasFocus() then main.search:ClearFocus() end
  if ChatFrameUtil and ChatFrameUtil.InsertLink then
    ChatFrameUtil.InsertLink(link)
  elseif ChatEdit_InsertLink then
    ChatEdit_InsertLink(link)
  end
  main.inserting = false
  -- filet : si le chat n'est pas ouvert, on remplit nous-mêmes la recherche de l'HV de Blizzard
  local chatOpen = ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()
  local name = nameOf(id)
  if chatOpen or not name or (AuctionatorShoppingFrame and AuctionatorShoppingFrame:IsVisible()) then return end
  local sb = AuctionHouseFrame and AuctionHouseFrame:IsVisible() and AuctionHouseFrame.SearchBar
  if sb and sb.SearchBox and sb.SearchBox.SetText then
    sb.SearchBox:SetText(name)
  elseif BrowseName and BrowseName:IsVisible() then -- ancienne HV
    BrowseName:SetText(name)
  end
end

local function toggleGroup(c)
  local s = initSaved()
  local closed = main.tab == "deals" and s.dealClosed or main.tab == "night" and s.nightClosed
                 or main.tab == "search" and main.searchClosed or s.favClosed
  closed[c] = not closed[c] or nil
  refreshList(true)
end

-- clic droit dans l'onglet Revente : « combien en as-tu vendu ? » (prérempli avec tout le stock)
function FL.askSold(id)
  local f = FL.of(id)
  if not (f and StaticPopupDialogs and StaticPopup_Show) then return end
  StaticPopupDialogs.BZT_FLIP_SOLD = StaticPopupDialogs.BZT_FLIP_SOLD or {
    text = "%s\n\nVendu hors HV (échange direct, sans les 5 %%) : quantité puis prix reçu par unité,\n"
      .. "ex. « 2 150po », ou pour tout le lot « 2 300po total ».\n\n"
      .. "Quantité seule : retirée du suivi sans compter de gain.",
    button1 = "Valider", button2 = "Annuler", hasEditBox = true, timeout = 0, whileDead = true,
    hideOnEscape = true, preferredIndex = 3,
    OnShow = function(self, data)
      local eb = self.editBox or self.EditBox
      eb:SetText(tostring(FL.of(data) and FL.of(data).qty or "") .. " ")
      eb:HighlightText()
    end,
    OnAccept = function(self, data)
      local eb = self.editBox or self.EditBox
      local text = eb:GetText()
      local q = tonumber(text:match("^%s*(%d+)%s*$"))
      if q and q > 0 then
        FL.sold(data, floor(q))
        print(format("%s : %d x %s retiré%s du suivi (sans gain compté).", TITLE, q, coloredName(data), q > 1 and "s" or ""))
      else
        FL.directSale(text, data)
      end
      if main and main:IsShown() then refreshList(true) end
    end,
    EditBoxOnEnterPressed = function(self)
      local p = self:GetParent()
      StaticPopupDialogs.BZT_FLIP_SOLD.OnAccept(p, p.data)
      p:Hide()
    end,
  }
  StaticPopup_Show("BZT_FLIP_SOLD", coloredName(id), nil, id)
end

local function rowClick(row, button)
  if row.header then return toggleGroup(row.header) end
  if row.action then return row.action() end
  local id = row.id
  if not id then return end
  if button == "RightButton" then
    if main.tab == "flip" then return FL.askSold(id) end
    return toggleFav(id)
  end
  if IsShiftKeyDown() then return sendLink(id) end
  if IsControlKeyDown() then
    local link = itemLink(id)
    if link and DressUpItemLink then DressUpItemLink(link) end
    return
  end
  for i, r in ipairs(main.rows) do
    if r == row then main.cursor = main.offset + i end
  end
  selectItem(id)
end

local function showItemTooltip(owner, id)
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  if GameTooltip.SetItemByID then GameTooltip:SetItemByID(id) else GameTooltip:SetHyperlink("item:" .. id) end
  GameTooltip:Show()
end

local function button(parent, text, w, h, onClick)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(w, h)
  b:SetText(text)
  b:SetScript("OnClick", onClick)
  return b
end

-- poignée en bas à droite : tirer agrandit / rétrécit toute la fenêtre (mise à l'échelle, 60 % à 180 %).
-- Le coin haut-gauche reste en place ; la taille est gardée dans saved[key] et la position dans saved[posKey].
local function addSizeGrip(f, key, posKey)
  local s = initSaved()
  if s[key] then f:SetScale(s[key]) end
  local g = CreateFrame("Button", nil, f)
  g:SetSize(16, 16)
  g:SetPoint("BOTTOMRIGHT", -3, 3)
  g:SetFrameLevel((f:GetFrameLevel() or 1) + 10)
  g:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  g:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  g:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
  local drag
  local function cursorX() return GetCursorPosition() / UIParent:GetEffectiveScale() end
  g:SetScript("OnMouseDown", function()
    drag = { x = cursorX(), scale = f:GetScale(), w = f:GetWidth() * f:GetScale() }
  end)
  g:SetScript("OnMouseUp", function() drag = nil end)
  g:SetScript("OnUpdate", function()
    if not drag then return end
    local old = f:GetScale()
    local new = math.max(0.6, math.min(1.8, drag.scale * (drag.w + cursorX() - drag.x) / drag.w))
    if math.abs(new - old) < 0.005 then return end
    local left, top = f:GetLeft(), f:GetTop()
    f:SetScale(new)
    if left and top then -- garde le coin haut-gauche au même endroit de l'écran
      f:ClearAllPoints()
      f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * old / new, top * old / new)
      if posKey then s[posKey] = { "TOPLEFT", "BOTTOMLEFT", left * old / new, top * old / new } end
    end
    s[key] = new
  end)
  g:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Tirer pour agrandir ou rétrécir")
    GameTooltip:AddLine(GREY .. "Double-clic : taille normale|r", 1, 1, 1)
    GameTooltip:Show()
  end)
  g:SetScript("OnLeave", function() GameTooltip:Hide() end)
  g:SetScript("OnDoubleClick", function()
    local old, left, top = f:GetScale(), f:GetLeft(), f:GetTop()
    f:SetScale(1)
    s[key] = nil
    if left and top then
      f:ClearAllPoints()
      f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * old, top * old)
      if posKey then s[posKey] = { "TOPLEFT", "BOTTOMLEFT", left * old, top * old } end
    end
  end)
  return g
end

local function createMain()
  initSaved()
  local f = CreateFrame("Frame", "BZTerminalMain", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  main = f
  f:SetSize(W, H)
  local pos = saved.pos
  if pos then f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else f:SetPoint("CENTER") end
  f:SetFrameStrata("HIGH")
  f:SetToplevel(true)
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    saved.pos = { p, rp, x, y }
  end)
  if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    f:SetBackdropColor(0.03, 0.03, 0.03, 0.96)
    f:SetBackdropBorderColor(1, 0.63, 0.16, 0.9)
  end
  tinsert(UISpecialFrames, "BZTerminalMain") -- Échap ferme la fenêtre
  addSizeGrip(f, "scale", "pos")
  CreateFrame("Button", nil, f, "UIPanelCloseButton"):SetPoint("TOPRIGHT", 2, 2)

  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 14, -12)
  title:SetText(AMBER .. "BLOODBERG TERMINAL|r")
  -- à droite : bouton Recharger (charge le dernier scan copié sur le PC), puis marché + fraîcheur des données
  f.reload = button(f, "Recharger", 82, 20, function() ReloadUI() end)
  f.reload:SetPoint("TOPRIGHT", -30, -9)
  f.reload:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Charger le dernier scan")
    GameTooltip:AddLine("Blizzard publie un scan par heure (vers hh:18) ; il arrive sur ton PC dans la demi-heure "
      .. "qui suit, mais le jeu ne le lit "
      .. "qu'au rechargement de l'interface (comme /reload).", 1, 1, 1, true)
    GameTooltip:AddLine(GREY .. "Le bouton n'apparaît que quand le scan affiché a plus de 70 min : le suivant "
      .. "est alors très probablement disponible.|r", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  f.reload:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.fresh = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.fresh:SetPoint("RIGHT", f.reload, "LEFT", -10, 0)
  f.fresh:SetJustifyH("RIGHT")
  -- survol de l'en-tête : détail de l'indice du marché (inflation)
  local mkHover = CreateFrame("Frame", nil, f)
  mkHover:SetAllPoints(f.fresh)
  mkHover:EnableMouse(true)
  mkHover:SetScript("OnEnter", function(self)
    local mk = house.market
    if not mk then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Inflation du serveur")
    GameTooltip:AddDoubleLine("Sur 7 jours", format("%+.1f %%", mk.infl7), 1, 1, 1, 1, 1, 1)
    GameTooltip:AddDoubleLine("Fourchette fiable à 90 %", format("%+.1f %% à %+.1f %%", mk.lo, mk.hi), 1, 1, 1, 1, 1, 1)
    if mk.infl14 then GameTooltip:AddDoubleLine("Sur 14 jours", format("%+.1f %%", mk.infl14), 1, 1, 1, 1, 1, 1) end
    GameTooltip:AddDoubleLine("Objets du panier en hausse", format("%d %%", mk.up), 1, 1, 1, 1, 1, 1)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(GREY .. "Évolution du prix médian des 300 objets les plus échangés, entre le " .. (mk.day or "?")
      .. " et 7 jours avant (médiane des objets). Calculé une fois par jour, jamais recalculé ensuite.|r", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  mkHover:SetScript("OnLeave", function() GameTooltip:Hide() end)

  -- ---------- colonne de gauche : recherche + liste
  local sb = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
  f.search = sb
  sb:SetSize(LW - 8, 22)
  sb:SetPoint("TOPLEFT", 20, -42)
  sb:SetAutoFocus(false)
  sb:SetMaxLetters(60)
  local ph = sb:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  ph:SetPoint("LEFT", 2, 0)
  ph:SetText("Rechercher un objet...")
  sb:SetScript("OnTextChanged", function(self)
    ph:SetShown(self:GetText() == "")
    f.searchClosed = {} -- nouvelle recherche : tout déplié
    if f.tab ~= "search" then
      f.tab = "search"
      for k, b in pairs(f.tabs) do b:SetEnabled(k ~= "search") end
    end
    refreshList()
  end)
  sb:SetScript("OnEnterPressed", function()
    local it = f.list[f.cursor]
    if it and it.header then toggleGroup(it.header) elseif it and it.action then it.action() elseif it then selectItem(it.id) end
  end)
  sb:SetScript("OnEscapePressed", function(self)
    if self:GetText() ~= "" then self:SetText("") else self:ClearFocus(); f:Hide() end
  end)
  sb:SetScript("OnArrowPressed", function(_, key)
    if key == "UP" then moveCursor(-1) elseif key == "DOWN" then moveCursor(1) end
  end)
  sb:SetScript("OnTabPressed", function()
    local order = { search = "fav", fav = "deals", deals = "night", night = "flip", flip = "search" }
    setTab(order[f.tab] or "search")
  end)

  f.tabs = {
    search = button(f, "Recherche", 62, 20, function() setTab("search"); sb:SetFocus() end),
    fav = button(f, STAR .. " Favoris", 60, 20, function() setTab("fav") end),
    deals = button(f, "Affaires", 56, 20, function() setTab("deals") end),
    night = button(f, "Trading", 56, 20, function() setTab("night") end),
    flip = button(f, "Revente", 56, 20, function() setTab("flip") end),
  }
  for _, b in pairs(f.tabs) do
    if b.SetNormalFontObject and GameFontNormalSmall then
      b:SetNormalFontObject(GameFontNormalSmall)
      b:SetHighlightFontObject(GameFontHighlightSmall)
      b:SetDisabledFontObject(GameFontDisableSmall)
    end
  end
  f.tabs.search:SetPoint("TOPLEFT", 14, -70)
  f.tabs.fav:SetPoint("LEFT", f.tabs.search, "RIGHT", 3, 0)
  f.tabs.deals:SetPoint("LEFT", f.tabs.fav, "RIGHT", 3, 0)
  f.tabs.night:SetPoint("LEFT", f.tabs.deals, "RIGHT", 3, 0)
  f.tabs.flip:SetPoint("LEFT", f.tabs.night, "RIGHT", 3, 0)
  f.tabs.flip:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Achat-revente")
    GameTooltip:AddLine("Les achats faits pendant que « Suivi revente » est allumé (bouton au-dessus de l'HV), "
      .. "avec le prix minimum de revente pour couvrir ton prix d'achat et les 5 % de l'HV.", 1, 1, 1, true)
    GameTooltip:AddLine(GREY .. "Vert : le prix actuel de l'HV te fait gagner. Rouge : tu vendrais à perte.\n"
      .. "Clic droit sur un objet quand tu l'as revendu.|r", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  f.tabs.flip:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.tabs.night:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Acheter la nuit, revendre le soir")
    GameTooltip:AddLine("Objets souvent moins chers entre 21h et 5h qu'entre 15h et 21h (heure de Paris) : gagnants au moins "
      .. "4 jours sur les 7 derniers, commission de 5 % comprise. Consommables d'abord, puis les composants de leurs recettes.", 1, 1, 1, true)
    GameTooltip:AddLine("Le prix affiché est le maximum à payer. Répartis ton or sur plusieurs objets sans lien entre eux : "
      .. "un flacon et ses plantes baissent souvent ensemble.", 1, 1, 1, true)
    GameTooltip:AddLine(NS.COL .. "En test|r (en bas) : acheter le samedi, revendre avant mercredi soir. Le % est celui de la "
      .. "moins bonne des dernières semaines.", 1, 1, 1, true)
    GameTooltip:AddLine(GREY .. "Test du 12 au 18/12 : 3 achats sur 4 gagnants, mais 1 sur 5 a perdu plus de 5 %. Peu de recul : à confirmer.|r", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  f.tabs.night:SetScript("OnLeave", function() GameTooltip:Hide() end)

  f.count = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.count:SetPoint("TOPLEFT", 16, -98)
  f.count:SetWidth(LW)
  f.count:SetJustifyH("LEFT")

  local list = CreateFrame("Frame", nil, f)
  list:SetPoint("TOPLEFT", 12, -114)
  list:SetSize(LW, ROWS * ROW_H)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    f.offset = math.max(0, math.min(#f.list - ROWS, f.offset - delta * 3))
    updateRows()
  end)
  f.rows = {}
  for i = 1, ROWS do
    local row = CreateFrame("Button", nil, list)
    row:SetSize(LW - 14, ROW_H)
    row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row.sel = row:CreateTexture(nil, "BACKGROUND")
    row.sel:SetAllPoints()
    row.sel:SetColorTexture(1, 0.63, 0.16, 0.22)
    row.cur = row:CreateTexture(nil, "BORDER")
    row.cur:SetAllPoints()
    row.cur:SetColorTexture(1, 1, 1, 0.07)
    row.hl = row:CreateTexture(nil, "HIGHLIGHT")
    row.hl:SetAllPoints()
    row.hl:SetColorTexture(1, 1, 1, 0.1)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ROW_H - 4, ROW_H - 4)
    row.icon:SetPoint("LEFT", 2, 0)
    row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.right:SetPoint("RIGHT", -4, 0)
    row.right:SetJustifyH("RIGHT")
    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetPoint("RIGHT", row.right, "LEFT", -6, 0)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    row:SetScript("OnClick", rowClick)
    row:SetScript("OnEnter", function(self)
      if not self.id then return end
      showItemTooltip(self, self.id)
      -- onglet Revente : prix d'achat, seuil de revente et historique (HV ouvert : déjà dans l'infobulle)
      if f.tab == "flip" and FL.of(self.id) then
        if not FL.inAH() then
          FL.tooltip(GameTooltip, self.id)
          GameTooltip:Show()
        end
      elseif self.week and f.tab == "night" then -- groupe « En test »
        NS.weekTooltip(GameTooltip, self.id)
        GameTooltip:Show()
      elseif f.tab == "night" and NS.of(self.id) then -- onglet Trading : le plan d'achat et de revente
        NS.tooltip(GameTooltip, self.id)
        GameTooltip:Show()
      end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.rows[i] = row
  end

  local sc = CreateFrame("Slider", nil, f)
  f.scroll = sc
  sc:SetOrientation("VERTICAL")
  sc:SetPoint("TOPRIGHT", list, "TOPRIGHT", 0, 0)
  sc:SetSize(8, ROWS * ROW_H)
  sc:SetValueStep(1)
  local track = sc:CreateTexture(nil, "BACKGROUND")
  track:SetAllPoints()
  track:SetColorTexture(1, 1, 1, 0.05)
  local thumb = sc:CreateTexture(nil, "OVERLAY")
  thumb:SetColorTexture(1, 0.63, 0.16, 0.7)
  thumb:SetSize(8, 30)
  sc:SetThumbTexture(thumb)
  sc:SetScript("OnValueChanged", function(self, v)
    if self.guard then return end
    f.offset = floor(v + 0.5)
    updateRows()
  end)

  local sep = f:CreateTexture(nil, "BORDER")
  sep:SetColorTexture(1, 0.63, 0.16, 0.25)
  sep:SetSize(1, H - 50)
  sep:SetPoint("TOPLEFT", LW + 20, -40)

  -- ---------- colonne de droite : fiche de l'objet
  local d = {}
  f.detail = d
  local X = LW + 34                      -- début de la colonne de droite
  local RW = W - X - 16                  -- sa largeur
  d.none = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  d.none:SetPoint("CENTER", f, "TOPLEFT", X + RW / 2, -H / 2)
  d.none:SetText("Cherche un objet à gauche,\nou fais Alt+clic sur un objet en jeu.")
  d.box = CreateFrame("Frame", nil, f)
  d.box:SetPoint("TOPLEFT", X, -40)
  d.box:SetSize(RW, H - 50)
  d.box:Hide()
  local B = d.box

  local iconBtn = CreateFrame("Button", nil, B)
  iconBtn:SetSize(38, 38)
  iconBtn:SetPoint("TOPLEFT", 0, 0)
  d.icon = iconBtn:CreateTexture(nil, "ARTWORK")
  d.icon:SetAllPoints()
  iconBtn:SetScript("OnEnter", function(self) if f.current then showItemTooltip(self, f.current) end end)
  iconBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
  iconBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  iconBtn:SetScript("OnClick", function()
    if not f.current then return end
    if IsShiftKeyDown() then
      sendLink(f.current)
    elseif IsControlKeyDown() and DressUpItemLink then
      local link = itemLink(f.current)
      if link then DressUpItemLink(link) end
    end
  end)

  d.star = CreateFrame("Button", nil, B)
  d.star:SetSize(22, 22)
  d.star:SetPoint("TOPRIGHT", -24, -2)
  d.star:SetNormalTexture(STAR_TEX)
  d.star:SetScript("OnClick", function() if f.current then toggleFav(f.current) end end)
  d.star:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText(saved.fav[f.current] and "Retirer des favoris" or "Ajouter aux favoris")
    GameTooltip:Show()
  end)
  d.star:SetScript("OnLeave", function() GameTooltip:Hide() end)

  d.name = B:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  d.name:SetPoint("TOPLEFT", iconBtn, "TOPRIGHT", 10, -2)
  d.name:SetPoint("RIGHT", d.star, "LEFT", -8, 0)
  d.name:SetJustifyH("LEFT")
  d.name:SetWordWrap(false)
  d.sub = B:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  d.sub:SetPoint("TOPLEFT", d.name, "BOTTOMLEFT", 0, -5)
  d.sub:SetPoint("RIGHT", B, "RIGHT", 0, 0)
  d.sub:SetJustifyH("LEFT")
  d.sub:SetWordWrap(false)
  -- survol des badges : explication complète
  local subHover = CreateFrame("Frame", nil, B)
  subHover:SetAllPoints(d.sub)
  subHover:EnableMouse(true)
  subHover:SetScript("OnEnter", function(self)
    if not (d.tips and #d.tips > 0) then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
    for i, tip in ipairs(d.tips) do
      if i > 1 then GameTooltip:AddLine(" ") end
      GameTooltip:AddLine(tip[1])
      GameTooltip:AddLine(tip[2], 1, 1, 1, true)
    end
    GameTooltip:Show()
  end)
  subHover:SetScript("OnLeave", function() GameTooltip:Hide() end)

  d.v, d.s = {}, {}
  local labels = { "Prix actuel", "Prix moyen 7j", "Stock vs moy. 7 j", "Stock vendu en" }
  -- colonnes : la 2e (prix + %) est plus large
  local colX = { 0, RW * 0.215, RW * 0.5, RW * 0.755, RW }
  for i, txt in ipairs(labels) do
    local l = B:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    l:SetPoint("TOPLEFT", colX[i], -54)
    l:SetText(txt)
    local v = B:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    v:SetPoint("TOPLEFT", l, "BOTTOMLEFT", 0, -3)
    d.v[i] = v
    local s = B:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    s:SetPoint("TOPLEFT", v, "BOTTOMLEFT", 0, -2)
    d.s[i] = s
    for _, fs in ipairs({ l, v, s }) do -- jamais par-dessus la case voisine
      fs:SetWidth(colX[i + 1] - colX[i] - 6)
      fs:SetJustifyH("LEFT")
      fs:SetWordWrap(false)
    end
  end
  local sep = B:CreateTexture(nil, "BORDER")
  sep:SetColorTexture(1, 1, 1, 0.08)
  sep:SetPoint("TOPLEFT", 0, -102)
  sep:SetSize(RW, 1)
  -- survol des cases 1 à 3 : ce que le chiffre veut dire
  for i, tip in ipairs({
    { "Prix actuel", "Prix de l'annonce la moins chère au dernier scan." },
    { "Prix moyen 7j", "Prix typique des 7 derniers jours ; le % compare le prix actuel à celui-ci.\n"
      .. GREEN .. "Vert|r : au moins 5 % moins cher. " .. RED .. "Rouge|r : au moins 5 % plus cher." },
    { "Stock en vente", "Unités en vente au dernier scan, comparées à la moyenne des 7 derniers jours.\n"
      .. GREEN .. "Vert|r : sous 80 %, le prix a plutôt tendance à monter. "
      .. RED .. "Rouge|r : au-dessus de 125 %, il a plutôt tendance à baisser." },
  }) do
    local h = CreateFrame("Frame", nil, B)
    h:SetPoint("TOPLEFT", colX[i], -50)
    h:SetSize(colX[i + 1] - colX[i], 50)
    h:EnableMouse(true)
    h:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine(tip[1])
      GameTooltip:AddLine(tip[2], 1, 1, 1, true)
      GameTooltip:Show()
    end)
    h:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end
  -- survol de la case 4 : vitesse de vente et liquidité
  local lqHover = CreateFrame("Frame", nil, B)
  lqHover:SetPoint("TOPLEFT", colX[4], -50)
  lqHover:SetSize(colX[5] - colX[4], 50)
  lqHover:EnableMouse(true)
  lqHover:SetScript("OnEnter", function(self)
    local e = f.current and entry(f.current)
    if not (e and e[7]) then return end
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Vitesse de vente")
    GameTooltip:AddLine("Temps pour vendre tout le stock en vente, au rythme actuel et sans nouvelle annonce.", 1, 1, 1, true)
    if LIQ[e[7]] then GameTooltip:AddDoubleLine("Liquidité", LIQ[e[7]][2] .. LIQ[e[7]][1] .. "|r", 1, 1, 1) end
    if e[8] then
      local perDay = e[8] / 10
      GameTooltip:AddDoubleLine("Unités vendues (estimation)", (perDay < 1 and "< 1" or format("~%d", floor(perDay + 0.5))) .. " / jour",
                                1, 1, 1, 1, 1, 1)
      GameTooltip:AddDoubleLine("Vendu dans", e[9] .. " % des tranches de 6 h", 1, 1, 1, 1, 1, 1)
      GameTooltip:AddDoubleLine("Stock moyen en vente", tostring(e[10]), 1, 1, 1, 1, 1, 1)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(GREY .. "Très liquide : ventes dans 80 % des tranches et 30 % du stock vendu par jour.\n"
      .. "Liquide : 50 % des tranches et 10 % du stock par jour. Lente : quelques ventes. Morte : aucune.\n"
      .. "Les ventes sont estimées (annonces disparues hors re-mises en vente).|r", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  lqHover:SetScript("OnLeave", function() GameTooltip:Hide() end)

  -- onglets du graphique (l'onglet actif est grisé)
  d.periodBtn = {}
  for i, pd in ipairs(PERIODS) do
    local b = button(B, pd.label, pd.w, 20, function() setDays(pd.days) end)
    b:SetPoint("TOPLEFT", (i - 1) * 50, -112)
    d.periodBtn[i] = b
  end
  d.b48, d.b7, d.b30 = d.periodBtn[1], d.periodBtn[2], d.periodBtn[3]
  d.bWhen = button(B, "Quand vendre", 100, 20, function()
    saved.view = "when"
    if f.current then selectItem(f.current, true) end
  end)
  d.bWhen:SetPoint("LEFT", d.periodBtn[2], "RIGHT", 12, 0)

  local CL = 64                          -- marge gauche pour les prix de l'axe
  d.chart = createChart(B, RW - CL, H - 50 - 156 - 20)
  d.chart.frame:SetPoint("TOPLEFT", CL, -156)
  d.when = createWhen(B, RW, H - 50 - 138)
  d.when.frame:SetPoint("TOPLEFT", 0, -138)

  f.tab, f.offset, f.cursor, f.list, f.searchClosed = "search", 0, 1, {}, {}
  for k, b in pairs(f.tabs) do b:SetEnabled(k ~= "search") end
  -- en-tête droit : marché + âge des données (mis à jour toutes les 10 s) ; Recharger en orange si > 20 min
  local function header()
    local mk = house.market
    -- un scan par heure (vers hh:18) : au-delà de 70 min, le suivant est très probablement sur le PC
    local due = time() - house.ts > 70 * 60
    f.fresh:SetText((mk and mk.infl7 and format("%sMarché %+.0f %% / 7 j|r   ", mk.infl7 >= 0 and AMBER or GREEN, mk.infl7) or "")
      .. (due and AMBER or GREY) .. "Scan il y a " .. ageText(house.ts) .. "|r")
    f.reload:SetShown(due)
    f.fresh:ClearAllPoints()
    if due then f.fresh:SetPoint("RIGHT", f.reload, "LEFT", -10, 0)
    else f.fresh:SetPoint("TOPRIGHT", f, "TOPRIGHT", -34, -14) end
  end
  f:SetScript("OnShow", header)
  local tick = 0
  f:SetScript("OnUpdate", function(_, dt)
    tick = tick + dt
    if tick < 10 then return end
    tick = 0
    header()
  end)
  f:Hide()
  return f
end

local function openMain(opts)
  if not getHouse() then return status() end
  if not main then
    createMain()
    buildIndex()
  end
  opts = opts or {}
  main:Show()
  main:Raise()
  if opts.tab then
    setTab(opts.tab)
  elseif opts.text then
    main.search:SetText(opts.text)
    main.tab = "search"
    for k, b in pairs(main.tabs) do b:SetEnabled(k ~= "search") end
    refreshList()
  else
    refreshList(true)
  end
  if opts.id then selectItem(opts.id) end
  if opts.focus then main.search:SetFocus() end
end

local function openItem(id)
  openMain({ text = (nameOf(id)), id = id })
end

function BZT_Toggle()
  if main and main:IsShown() then main:Hide() else openMain({ focus = true }) end
end
BINDING_HEADER_BZTERMINAL = "BZ Terminal"
BINDING_NAME_BZTERMINAL_TOGGLE = "Ouvrir / fermer la recherche"

-- ===================================================================== compteur de farm
-- Chrono + or gagné pendant qu'il tourne : pièces ramassées + objets lootés, chaque objet valant
-- le plus haut entre son prix HV (prix min du dernier scan) et son prix chez le marchand
-- (objets gris : prix marchand uniquement).

local WATCH_TEX = "Interface\\Icons\\INV_Misc_PocketWatch_01"
local farm -- la fenêtre (créée à la première ouverture)
local lastMoney

local function F() -- état sauvegardé : survit aux /reload et déconnexions
  local s = initSaved()
  s.farm = s.farm or { elapsed = 0, coins = 0, items = {} }
  return s.farm
end

local function farmElapsed()
  local f = F()
  return f.elapsed + (f.since and (time() - f.since) or 0)
end

local function chronoText(sec)
  sec = floor(sec)
  return format("%02d:%02d:%02d", floor(sec / 3600), floor(sec % 3600 / 60), sec % 60)
end

-- valeur unitaire d'un objet : max(prix HV, prix marchand) ; renvoie valeur, "HV"/"vendeur"
-- (objets gris : toujours le prix marchand)
local function unitValue(id)
  local _, _, quality, _, _, _, _, _, _, _, vendor = getInfo(id)
  if quality == 0 then return vendor, "vendeur" end
  local e = getHouse() and house.items[id]
  local ah = e and (e[1] or e[6]) -- prix min actuel (dernier scan), comme dans la fiche
  if ah and ah > (vendor or 0) then return ah, "HV" end
  return vendor, "vendeur"
end

local function farmTotals()
  local f, items, n = F(), 0, 0
  for id, count in pairs(F().items) do
    local v = unitValue(id)
    items = items + (v or 0) * count
    n = n + count
  end
  return f.coins, items, n
end

-- les échanges d'or avec un marchand, la boîte aux lettres, l'HV ou un joueur ne sont pas du farm
local function trading()
  for _, name in ipairs({ "MerchantFrame", "MailFrame", "TradeFrame", "AuctionHouseFrame", "AuctionFrame",
                          "AuctionatorShoppingFrame" }) do
    local fr = _G[name]
    if fr and fr.IsVisible and fr:IsVisible() then return true end
  end
  return false
end

-- "Vous recevez le butin : %sx%d." -> motif Lua (fonctionne dans toutes les langues du jeu)
local function lootPattern(fmt)
  if type(fmt) ~= "string" then return nil end
  fmt = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
  fmt = fmt:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
  return "^" .. fmt .. "$"
end
local LOOT_MULTI, LOOT_ONE = lootPattern(LOOT_ITEM_SELF_MULTIPLE), lootPattern(LOOT_ITEM_SELF)

local function onLoot(msg)
  local link, n
  if LOOT_MULTI then link, n = msg:match(LOOT_MULTI) end
  if not link and LOOT_ONE then link = msg:match(LOOT_ONE) end
  local id = link and tonumber(link:match("item:(%d+)"))
  if not id then return end
  local items = F().items
  items[id] = (items[id] or 0) + (tonumber(n) or 1)
end

local function farmRefresh()
  if not farm or not farm:IsShown() then return end
  local f = F()
  local sec = farmElapsed()
  local coins, items, n = farmTotals()
  local total = coins + items
  farm.chrono:SetText(chronoText(sec))
  farm.state:SetText(f.since and (GREEN .. "en cours|r") or (GREY .. "en pause|r"))
  farm.v.coins:SetText(money(coins))
  farm.l.items:SetText(format("Objets (%d)", n))
  farm.v.items:SetText(money(items))
  farm.v.hour:SetText(sec >= 60 and money(total / sec * 3600) or GREY .. "—|r")
  farm.toggle:SetText(f.since and "Pause" or (sec > 0 and "Reprendre" or "Démarrer"))
end

local function farmStart()
  local f = F()
  if f.since then return end
  f.since = time()
  lastMoney = GetMoney()
  farmRefresh()
end

local function farmPause()
  local f = F()
  if not f.since then return end
  f.elapsed, f.since = f.elapsed + (time() - f.since), nil
  farmRefresh()
end

local function farmReset()
  local s = initSaved()
  local running = s.farm and s.farm.since
  s.farm = { elapsed = 0, coins = 0, items = {}, since = running and time() or nil }
  lastMoney = GetMoney()
  farmRefresh()
end

local function itemsTooltip(owner)
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip:AddLine("Objets ramassés")
  local list = {}
  for id, count in pairs(F().items) do
    local v, src = unitValue(id)
    list[#list + 1] = { id = id, n = count, v = (v or 0) * count, src = src }
  end
  table.sort(list, function(a, b) return a.v > b.v end)
  for i = 1, math.min(15, #list) do
    local it = list[i]
    GameTooltip:AddDoubleLine(coloredName(it.id) .. GREY .. " x" .. it.n .. "|r",
                              money(it.v) .. GREY .. " " .. it.src .. "|r", 1, 1, 1, 1, 1, 1)
  end
  if #list > 15 then GameTooltip:AddLine(GREY .. "… et " .. (#list - 15) .. " autres|r") end
  if #list == 0 then GameTooltip:AddLine(GREY .. "Rien pour l'instant.|r") end
  GameTooltip:AddLine(GREY .. "Valeur : prix min HV du dernier scan ou prix marchand, le plus haut (gris : marchand).|r", 1, 1, 1, true)
  GameTooltip:Show()
end

local function buildFarm()
  local f = CreateFrame("Frame", "BZTerminalFarm", UIParent, "BackdropTemplate")
  f:SetSize(240, 150)
  f:SetFrameStrata("MEDIUM")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    F().pos = { p, rp, x, y }
  end)
  if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    f:SetBackdropColor(0.05, 0.05, 0.05, 0.92)
    f:SetBackdropBorderColor(1, 0.63, 0.16, 0.6)
  end
  local pos = F().pos
  if pos then f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else f:SetPoint("CENTER", 300, 100) end

  local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  title:SetPoint("TOPLEFT", 10, -8)
  title:SetText(TITLE .. GREY .. " · farm|r")
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetSize(22, 22)
  close:SetPoint("TOPRIGHT", -2, -2)

  local watch = f:CreateTexture(nil, "ARTWORK")
  watch:SetSize(28, 28)
  watch:SetPoint("TOPLEFT", 10, -26)
  watch:SetTexture(WATCH_TEX)
  f.chrono = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
  f.chrono:SetPoint("LEFT", watch, "RIGHT", 8, 0)
  f.state = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.state:SetPoint("RIGHT", f, "TOPRIGHT", -12, -40)

  f.l, f.v = {}, {}
  local rows = { { "coins", "Or ramassé" }, { "items", "Objets" }, { "hour", "Par heure" } }
  for i, r in ipairs(rows) do
    local y = -62 - (i - 1) * 18
    local l = f:CreateFontString(nil, "OVERLAY", i == 3 and "GameFontNormal" or "GameFontHighlightSmall")
    l:SetPoint("TOPLEFT", 12, y)
    l:SetText(r[2])
    local v = f:CreateFontString(nil, "OVERLAY", i == 3 and "GameFontHighlight" or "GameFontHighlightSmall")
    v:SetPoint("TOPRIGHT", -12, y)
    f.l[r[1]], f.v[r[1]] = l, v
  end
  -- survol de la ligne « Objets » : détail des objets ramassés
  local hover = CreateFrame("Frame", nil, f)
  hover:SetPoint("TOPLEFT", 8, -77)
  hover:SetPoint("TOPRIGHT", -8, -77)
  hover:SetHeight(18)
  hover:EnableMouse(true)
  hover:SetScript("OnEnter", itemsTooltip)
  hover:SetScript("OnLeave", function() GameTooltip:Hide() end)

  f.toggle = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.toggle:SetSize(105, 22)
  f.toggle:SetPoint("BOTTOMLEFT", 10, 9)
  f.toggle:SetScript("OnClick", function() if F().since then farmPause() else farmStart() end end)
  local reset = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  reset:SetSize(105, 22)
  reset:SetPoint("BOTTOMRIGHT", -10, 9)
  reset:SetText("Remettre à zéro")
  reset:SetScript("OnClick", farmReset)

  local acc = 0
  f:SetScript("OnUpdate", function(_, dt)
    acc = acc + dt
    if acc >= 1 then acc = 0; farmRefresh() end
  end)
  f:SetScript("OnShow", function() F().shown = true; farmRefresh() end)
  f:SetScript("OnHide", function() F().shown = false end)
  return f
end

function BZT_FarmToggle()
  farm = farm or buildFarm()
  if farm:IsShown() then farm:Hide() else farm:Show() end
end
BINDING_NAME_BZTERMINAL_FARM = "Compteur de farm (afficher / masquer)"

-- bouton rond au bord de la minimap : clic = compteur de farm, clic droit = recherche, glisser = déplacer
local minimapBtn

local function placeMinimapButton()
  local a = math.rad(initSaved().mmAngle or 200)
  local r = Minimap:GetWidth() / 2 + 5
  minimapBtn:ClearAllPoints()
  minimapBtn:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function buildMinimapButton()
  if minimapBtn or not Minimap then return end
  local b = CreateFrame("Button", "BZTerminalMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetSize(18, 18)
  icon:SetTexture(WATCH_TEX)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetPoint("TOPLEFT", 7, -6)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")

  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:SetScript("OnClick", function(_, btn)
    if btn == "RightButton" then BZT_Toggle() else BZT_FarmToggle() end
  end)
  b:RegisterForDrag("LeftButton")
  b:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local px, py = GetCursorPosition()
      local s = Minimap:GetEffectiveScale()
      initSaved().mmAngle = math.deg(math.atan2(py / s - my, px / s - mx))
      placeMinimapButton()
    end)
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine(TITLE)
    GameTooltip:AddLine("Clic : compteur de farm", 1, 1, 1)
    GameTooltip:AddLine("Clic droit : recherche d'objets", 1, 1, 1)
    GameTooltip:AddLine(GREY .. "Glisser : déplacer autour de la minimap|r")
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  minimapBtn = b
  placeMinimapButton()
  b:SetShown(not initSaved().mmHidden)
end

local farmEv = CreateFrame("Frame")
farmEv:RegisterEvent("PLAYER_LOGIN")
farmEv:RegisterEvent("PLAYER_LOGOUT")
farmEv:RegisterEvent("PLAYER_MONEY")
farmEv:RegisterEvent("CHAT_MSG_LOOT")
farmEv:SetScript("OnEvent", function(_, event, msg)
  if event == "PLAYER_LOGIN" then
    lastMoney = GetMoney()
    local f = F()
    if f.since then f.since = time() end -- le chrono ne compte pas le temps déconnecté
    if f.shown then BZT_FarmToggle() end
    buildMinimapButton()
  elseif event == "PLAYER_LOGOUT" then
    local f = F()
    if f.since then f.elapsed, f.since = f.elapsed + (time() - f.since), time() end -- repris au retour
  elseif event == "PLAYER_MONEY" then
    local now = GetMoney()
    local delta = now - (lastMoney or now)
    lastMoney = now
    if delta > 0 and F().since and not trading() then F().coins = F().coins + delta; farmRefresh() end
  elseif event == "CHAT_MSG_LOOT" and F().since and type(msg) == "string" then
    onLoot(msg)
    farmRefresh()
  end
end)


local AHC = C_AuctionHouse

-- ===================================================================== auto-refresh de la page HV
-- Bouton au-dessus de l'HV : rafraîchit toutes les N s la page affichée (liste de recherche, objet, composant).
-- Il s'ARRÊTE dès que tu touches à un achat : quantité tapée ou cliquée, ligne d'annonce
-- sélectionnée ou fenêtre de confirmation.
local auto = { on = false, PERIOD = 5 }

function auto.label(reason)
  local b = auto.btn
  if not b then return end
  if auto.on then
    local left = math.max(0, math.ceil((auto.next or 0) - GetTime()))
    b:SetText(format("Auto-refresh : ON (%d s)", left))
  else
    b:SetText(reason and ("Auto-refresh : arrêté (" .. reason .. ")") or "Auto-refresh : OFF")
  end
end

function auto.stop(reason)
  if not auto.on then return end
  auto.on = false
  auto.label(reason)
  if reason then print(format("%s : auto-refresh arrêté (%s).", TITLE, reason)) end
end

function auto.ahFrame(name)
  local ah = AuctionHouseFrame
  local f = ah and ah[name]
  if f and f.IsShown and f:IsShown() then return f end
end

-- page d'Auctionator affichée à l'écran (nil sinon, ou si Auctionator n'est pas installé)
function auto.ator(name)
  local f = _G[name]
  if f and f.IsVisible and f:IsVisible() then return f end
end

-- Auctionator crée ses pages à la première ouverture de l'HV : on s'y accroche dès qu'elles existent
function auto.hookAtor()
  local shop, com = _G.AuctionatorShoppingFrame, _G.AuctionatorBuyCommodityFrame
  if shop and shop.DoSearch and not auto.atorShop then
    auto.atorShop = true
    hooksecurefunc(shop, "DoSearch", function(_, terms, options) -- pour pouvoir relancer la même recherche
      if terms and #terms > 0 then auto.terms, auto.options = terms, options end
    end)
  end
  local box = com and com.DetailsContainer
  if box and not auto.atorCom then
    auto.atorCom = true
    if box.Quantity then box.Quantity:HookScript("OnEditFocusGained", function() auto.stop("quantité") end) end
    if box.BuyButton then box.BuyButton:HookScript("OnClick", function() auto.stop("achat") end) end
  end
end

-- achat en cours dans Auctionator ?
function auto.atorBuying()
  local com = auto.ator("AuctionatorBuyCommodityFrame")
  if com then
    if com.waitingForPurchase then return "achat en cours" end
    for _, name in ipairs({ "FinalConfirmationDialog", "QuantityCheckConfirmationDialog", "WidePriceRangeWarningDialog" }) do
      if com[name] and com[name]:IsShown() then return "confirmation d'achat" end
    end
    local q = com.DetailsContainer and com.DetailsContainer.Quantity
    if q and q:HasFocus() then return "quantité" end
    -- quantité changée en cliquant une ligne d'annonce
    local item, qty = com.expectedItemID, com.selectedQuantity
    if auto.atorItem == item and auto.atorQty ~= qty then return "quantité" end
    auto.atorItem, auto.atorQty = item, qty
  end
  local it = auto.ator("AuctionatorBuyItemFrame")
  if it and it.BuyDialog and it.BuyDialog:IsShown() then return "confirmation d'achat" end
end

-- rafraîchit la page d'Auctionator. nil = Auctionator pas affiché, false = pas prêt (on réessaie), true = fait
function auto.atorRefresh()
  local f = auto.ator("AuctionatorBuyCommodityFrame") or auto.ator("AuctionatorBuyItemFrame")
  if f then
    f:Search()
    return true
  end
  local shop = auto.ator("AuctionatorShoppingFrame")
  if not shop then return nil end
  if shop.searchRunning then return false end -- recherche pas finie : on attend
  for _, d in ipairs(shop.dialogs or {}) do
    if d:IsShown() then return false end -- fenêtre d'édition de liste ouverte : on ne touche à rien
  end
  if auto.terms then shop:DoSearch(auto.terms, auto.options) end
  return true
end

-- quelque chose est en train d'être acheté : on arrête
function auto.buying()
  local ah = AuctionHouseFrame
  if not ah then return end
  local why = auto.atorBuying()
  if why then return why end
  if ah.BuyDialog and ah.BuyDialog:IsShown() then return "confirmation d'achat" end
  local c = auto.ahFrame("CommoditiesBuyFrame")
  local box = c and c.BuyDisplay and c.BuyDisplay.QuantityInput and c.BuyDisplay.QuantityInput.InputBox
  if box and box.HasFocus and box:HasFocus() then return "quantité" end
  local it = auto.ahFrame("ItemBuyFrame")
  local bo = it and it.BuyoutFrame and it.BuyoutFrame.BuyoutButton
  if bo and bo.IsEnabled and bo:IsEnabled() then return "annonce sélectionnée" end
end

-- accroche une seule fois les actions d'achat de l'HV : la moindre touche arrête l'auto-refresh
function auto.hooks()
  if auto.hooked or not AuctionHouseFrame then return end
  auto.hooked = true
  local function hook(obj, script, reason, userOnly)
    if obj and obj.HookScript then
      pcall(obj.HookScript, obj, script, function(_, user)
        if not userOnly or user then auto.stop(reason) end
      end)
    end
  end
  local ah = AuctionHouseFrame
  local bd = ah.CommoditiesBuyFrame and ah.CommoditiesBuyFrame.BuyDisplay
  local qi = bd and bd.QuantityInput
  if qi then
    hook(qi.InputBox, "OnEditFocusGained", "quantité")
    hook(qi.InputBox, "OnTextChanged", "quantité", true)
    hook(qi.MaxButton, "OnClick", "quantité")
  end
  if bd then hook(bd.BuyButton, "OnClick", "achat") end
  hook(ah.BuyDialog, "OnShow", "confirmation d'achat")
  local it = ah.ItemBuyFrame
  if it then
    hook(it.BuyoutFrame and it.BuyoutFrame.BuyoutButton, "OnClick", "achat")
    hook(it.BidFrame and it.BidFrame.BidButton, "OnClick", "enchère")
  end
end

-- rafraîchit la page affichée avec le bouton « actualiser » de l'HV elle-même
function auto.refresh()
  if AHC and AHC.IsThrottledMessageSystemReady and not AHC.IsThrottledMessageSystemReady() then return false end
  local done = auto.atorRefresh()
  if done ~= nil then return done end
  for _, name in ipairs({ "CommoditiesBuyFrame", "ItemBuyFrame", "BrowseResultsFrame" }) do
    local f = auto.ahFrame(name)
    local rb = f and f.ItemList and f.ItemList.RefreshFrame and f.ItemList.RefreshFrame.RefreshButton
    if rb then
      if rb.IsEnabled and not rb:IsEnabled() then return false end
      rb:Click()
      return true
    end
  end
  return true -- onglet Vendre / Enchères : rien à rafraîchir, on réessaie au prochain tour
end

function auto.toggle()
  if auto.on then auto.stop() auto.label() return end
  auto.hooks()
  auto.hookAtor()
  auto.atorItem, auto.atorQty = nil, nil
  auto.on = true
  auto.next = GetTime() + (initSaved().autoPeriod or auto.PERIOD)
  auto.label()
end

function auto.open()
  if not AuctionHouseFrame then return end
  if not auto.btn then
    local b = button(AuctionHouseFrame, "Auto-refresh : OFF", 190, 22, auto.toggle)
    _G.BZTerminalAutoRefresh = b
    -- au-dessus de l'HV, en haut à droite (en bas, les onglets d'Auctionator et d'autres addons le cachaient)
    b:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", 0, 2)
    local acc = 0
    b:SetScript("OnUpdate", function(_, dt)
      acc = acc + dt
      if acc < 0.1 then return end
      acc = 0
      auto.hookAtor()
      if not auto.on then return end
      local why = auto.buying()
      if why then auto.stop(why) return end
      if GetTime() >= (auto.next or 0) and auto.refresh() then
        auto.next = GetTime() + (initSaved().autoPeriod or auto.PERIOD)
      end
      auto.label()
    end)
    auto.btn = b
  end
  auto.on = false
  auto.btn:Show()
  auto.label()
end

-- ===================================================================== suivi des achats pour la revente
-- Bouton « Suivi revente » au-dessus de l'HV, éteint à chaque ouverture : tu l'allumes avant les achats à suivre.
-- Composants : prix total donné par le serveur avant la confirmation. Objets : on mesure l'or dépensé.
local track = { on = false, auctions = {}, nAuc = 0 }

function track.label()
  local b = track.btn
  if b then b:SetText(track.on and (GREEN .. "Suivi revente : ON|r") or "Suivi revente : OFF") end
end

function track.set(on)
  track.on = on and true or false
  if not track.on then track.pend = nil end
  track.label()
end

function track.log(id, qty, total)
  local f = FL.add(id, qty, total)
  if not f then return end
  local unit = total / qty
  print(format("%s : suivi revente, %d x %s à %s → revends au moins à %s%s|r (stock suivi : %d)", TITLE, qty,
               coloredName(id), money(unit), GREEN, money(FL.breakEven(unit)), f.qty))
  if main and main:IsShown() and main.tab == "flip" then refreshList(true) end
end

-- annonces d'objets vues dans l'HV : pour savoir quel objet (et combien) un achat par numéro d'annonce concerne
function track.auctionsOf(key)
  if not (AHC.GetNumItemSearchResults and AHC.GetItemSearchResultInfo) or type(key) ~= "table" then return end
  if track.nAuc > 3000 then track.auctions, track.nAuc = {}, 0 end
  for i = 1, AHC.GetNumItemSearchResults(key) or 0 do
    local r = AHC.GetItemSearchResultInfo(key, i)
    if r and r.auctionID and not track.auctions[r.auctionID] then
      track.auctions[r.auctionID] = { id = key.itemID, buyout = r.buyoutAmount, qty = r.quantity or 1 }
      track.nAuc = track.nAuc + 1
    end
  end
end

if AHC and hooksecurefunc then
  if AHC.StartCommoditiesPurchase then
    hooksecurefunc(AHC, "StartCommoditiesPurchase", function(id, q) track.start = { id = id, q = q } end)
  end
  if AHC.ConfirmCommoditiesPurchase then
    hooksecurefunc(AHC, "ConfirmCommoditiesPurchase", function(id, q)
      if not track.on then return end
      local s = track.start
      track.pend = { id = id, q = q, total = s and s.id == id and s.q == q and s.total or nil,
                     money = GetMoney(), at = GetTime() }
    end)
  end
  if AHC.PlaceBid then
    hooksecurefunc(AHC, "PlaceBid", function(auctionID, amount)
      local a = track.on and track.auctions[auctionID]
      if not (a and a.buyout and amount and amount >= a.buyout) then return end -- enchère : pas suivie
      track.pend = { id = a.id, q = a.qty, item = true, money = GetMoney(), at = GetTime() }
    end)
  end
end

-- événements de l'HV utiles au suivi (appelé en tête du gestionnaire d'événements plus bas)
function track.event(event, a, b)
  if event == "ITEM_SEARCH_RESULTS_UPDATED" then
    track.auctionsOf(a)
  elseif event == "COMMODITY_PRICE_UPDATED" then
    if track.start then track.start.total = b end
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    local p = track.pend
    if p and not p.item then
      if p.total then track.log(p.id, p.q, p.total); track.pend = nil
      else p.waitMoney = true end -- prix total inconnu : on prend l'or dépensé
    end
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    if track.pend and not track.pend.item then track.pend = nil end
  elseif event == "PLAYER_MONEY" then
    local p = track.pend
    if not (p and (p.item or p.waitMoney)) then return end
    if GetTime() - p.at > 60 then track.pend = nil return end
    local spent = p.money - GetMoney()
    if spent > 0 then
      track.pend = nil
      track.log(p.id, p.q, spent)
    end
  end
end

function track.open()
  if not AuctionHouseFrame or not auto.btn then return end
  if not track.btn then
    local b = button(AuctionHouseFrame, "Suivi revente : OFF", 160, 22, function() track.set(not track.on) end)
    _G.BZTerminalTrack = b
    b:SetPoint("RIGHT", auto.btn, "LEFT", -4, 0)
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:AddLine("Suivi des achats pour la revente")
      GameTooltip:AddLine("Allumé : chaque achat (prix immédiat) est noté avec son prix, et tu vois dans l'onglet "
        .. "« Revente » du terminal à quel prix minimum le revendre (5 % de l'HV compris).", 1, 1, 1, true)
      GameTooltip:AddLine(GREY .. "S'éteint à chaque fermeture de l'HV : seuls les achats que tu choisis sont suivis.|r",
                          1, 1, 1, true)
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    track.btn = b
  end
  track.btn:Show()
  track.set(false)
end

-- ===================================================================== ventes lues dans la boîte aux lettres
-- Chaque vente à l'HV envoie un courrier « Vente réussie » avec sa facture : objet, quantité, prix, commission.
-- À l'ouverture de la boîte, les factures des objets suivis sont comptées une seule fois (même si le
-- courrier reste dans la boîte) : le stock suivi baisse et le gain réel est noté.
-- direct = vente hors HV (échange entre joueurs) : pas de commission, marquée « hors HV » dans l'archive
function FL.sale(id, q, total, cut, direct)
  local f = FL.of(id)
  if not f or q <= 0 then return end
  local n = math.min(q, f.qty)
  local avg = FL.avg(f)
  local gain = (total - cut) * n / q - avg * n -- ce que tu touches, moins ce que ces unités t'ont coûté
  local s = initSaved()
  s.flipProfit = (s.flipProfit or 0) + gain
  -- archive permanente des ventes (gardée même quand l'objet n'est plus suivi)
  local arch = FL.archive()
  arch[#arch + 1] = { t = time(), id = id, q = n, b = floor(avg + 0.5), s = floor(total / q + 0.5), g = floor(gain + 0.5),
                      h = direct or nil }
  while #arch > 3000 do table.remove(arch, 1) end
  FL.sold(id, n, total / q, gain)
  if FL.gains and FL.gains:IsShown() then FL.gainsRender() end
  print(format("%s : %s, %d x %s à %s → gain %s %s (stock suivi restant : %d)", TITLE,
               direct and "vente hors HV" or "vente suivie", n, coloredName(id),
               money(total / q), FL.signed(gain), FL.pct(gain, avg * n), FL.of(id) and FL.of(id).qty or 0))
end

-- vente faite hors HV : « quantité prix » (prix par unité, ou « total » pour tout le lot), sans commission
-- /bz vente <Maj+clic sur l'objet> 2 150po   ou   clic droit sur l'objet dans l'onglet Revente
function FL.directSale(args, id)
  local usage = TITLE .. " : vente hors HV = quantité puis prix reçu par unité (ou ajoute « total »). "
    .. "Ex. : |cffffd100/bz vente [Objet] 2 150po|r ou |cffffd100/bz vente [Objet] 2 300po total|r "
    .. "(ou clic droit sur l'objet dans l'onglet Revente)."
  local name, qty, total = FL.parseLot(args)
  if not id and name then id = FL.idByName(name) end
  if not (id and qty and total) then print(usage) return end
  local f = FL.of(id)
  if not f then print(TITLE .. " : " .. coloredName(id) .. " n'est pas dans tes achats suivis.") return end
  if qty > f.qty then
    print(format("%s : tu n'as que %d x %s en suivi, vente comptée pour %d (prix réparti).", TITLE, f.qty, coloredName(id), f.qty))
  end
  FL.sale(id, qty, total, 0, true)
  if main and main:IsShown() and main.tab == "flip" then refreshList(true) end
end

-- ===================================================================== achat ajouté à la main
-- /bz ajout <Maj+clic sur l'objet> <quantité> <prix unitaire>
-- prix : « 3po50 », « 3g50s », « 50pa », « 2po 10pa 5pc », ou un nombre seul = pièces d'or (« 3,5 » = 3po50)
function FL.parseMoney(s)
  s = (s or ""):lower():gsub(",", "."):gsub("%s+", "")
  if s == "" then return nil end
  if s:find("^[%d.]+$") then
    local po = tonumber(s)
    return po and floor(po * 10000 + 0.5)
  end
  local total, used, last = 0, 0, nil
  for num, unit in s:gmatch("([%d.]+)(%a*)") do
    local v = tonumber(num)
    local mult = (unit == "po" or unit == "g" or unit == "o") and 10000
                 or (unit == "pa" or unit == "s" or unit == "a") and 100
                 or (unit == "pc" or unit == "c" or unit == "b") and 1
                 -- nombre sans unité après une autre : l'unité suivante (« 3po50 » = 3po 50pa)
                 or (unit == "" and (last == 10000 and 100 or last == 100 and 1))
    if not (v and mult) then return nil end
    total, used, last = total + v * mult, used + #num + #unit, mult
  end
  if used ~= #s then return nil end
  return total > 0 and floor(total + 0.5) or nil
end

-- annule le dernier achat ajouté à la main (pour l'objet donné, sinon le dernier ajouté)
function FL.manualUndo(id)
  local s = initSaved()
  id = id or s.flipLastManual
  if not (id and FL.of(id)) then -- pas d'objet précis : l'ajout manuel le plus récent, tous objets confondus
    local bestT
    for fid, fl in pairs(s.flip) do
      for _, l in ipairs(fl.log or {}) do
        if l.manual and not l.sold and (not bestT or l.t > bestT) then id, bestT = fid, l.t end
      end
    end
  end
  local f = id and FL.of(id)
  if f then
    for i = #f.log, 1, -1 do
      local l = f.log[i]
      if l.manual and not l.sold then
        local cost = l.c or l.u * l.q
        table.remove(f.log, i)
        f.qty, f.cost = f.qty - l.q, f.cost - cost
        if f.qty <= 0 then s.flip[id] = nil end
        if s.flipLastManual == id then s.flipLastManual = nil end
        print(format("%s : ajout annulé, %d x %s à %s retirés du suivi.", TITLE, l.q, coloredName(id), money(cost / l.q)))
        if main and main:IsShown() and main.tab == "flip" then refreshList(true) end
        return
      end
    end
  end
  print(TITLE .. " : aucun ajout manuel à annuler" .. (id and (" pour " .. coloredName(id)) or "") .. ".")
end

-- « [nom] quantité prix [total] » → nom (ou nil), quantité, prix total du lot ; nil si illisible
-- (le lien d'objet est retiré ; « total »/« tot » = le prix donné est celui de tout le lot)
function FL.parseLot(args)
  local rest = (args or ""):gsub("|c%x+|H.-|h.-|h|r", ""):gsub("|H.-|h.-|h", "")
  local isTotal = false
  rest = rest:gsub("%s+[Tt][Oo][Tt][Aa]?[Ll]?%s*$", function() isTotal = true return "" end)
  rest = rest:gsub("^(.-%d+%s+)[Tt][Oo][Tt][Aa]?[Ll]?%s+", function(a) isTotal = true return a end)
  local name, qty, price = rest:match("^%s*(.-)%s*(%d+)%s+(%S.-)%s*$")
  local paid = FL.parseMoney(price)
  qty = tonumber(qty)
  if not (qty and qty > 0 and paid) then return nil end
  return name ~= "" and name or nil, qty, isTotal and paid or paid * qty
end

-- nom tapé (sans faute, majuscules indifférentes) → id
function FL.idByName(name)
  if not (type(BZT_DATA) == "table" and BZT_DATA.names) then return nil end
  local want = name:gsub("[%[%]]", ""):lower()
  for nid, n in pairs(BZT_DATA.names) do
    if type(n) == "table" and n[1] and n[1]:lower() == want then return nid end
  end
end

function FL.manualAdd(args, id)
  local usage = TITLE .. " : tape |cffffd100/bz ajout|r puis Maj+clic sur l'objet, la quantité et le prix payé "
    .. "(par unité, ou ajoute « total »). Ex. : |cffffd100/bz ajout [Runecloth Bag] 20 3po|r ou "
    .. "|cffffd100/bz ajout [Runecloth Bag] 38 30po50 total|r. Erreur : |cffffd100/bz ajout annuler|r"
  if (args or ""):gsub("|c%x+|H.-|h.-|h|r", ""):gsub("|H.-|h.-|h", ""):lower():find("^%s*annul") then
    return FL.manualUndo(id)
  end
  local name, qty, total = FL.parseLot(args)
  if not id and name then id = FL.idByName(name) end
  if not (id and qty and total) then print(usage) return end
  local unit = total / qty
  local f = FL.add(id, qty, total)
  if not f then print(usage) return end
  f.log[#f.log].manual, f.log[#f.log].c = true, total
  initSaved().flipLastManual = id
  print(format("%s : achat ajouté à la main, %d x %s pour %s en tout (%s l'unité) → revends au moins à %s%s|r l'unité "
               .. "(stock suivi : %d). Erreur ? |cffffd100/bz ajout annuler|r", TITLE, qty, coloredName(id), money(total),
               money(unit), GREEN, money(FL.breakEven(unit)), f.qty))
  if main and main:IsShown() and main.tab == "flip" then refreshList(true) end
end

-- ligne de l'onglet Revente : prépare la commande dans le chat (il reste à Maj+cliquer l'objet)
function FL.manualPrompt()
  local open = ChatFrame_OpenChat or (ChatFrameUtil and ChatFrameUtil.OpenChat)
  if open then open("/bz ajout ") end
  print(TITLE .. " : Maj+clic sur l'objet (sacs), puis la quantité et le prix payé par unité, et Entrée. "
    .. "Ex. : |cffffd100/bz ajout [Runecloth Bag] 20 3po|r. Prix de tout le lot : ajoute « total », "
    .. "ex. |cffffd100/bz ajout [Runecloth Bag] 38 30po50 total|r")
end

-- ===================================================================== archive des gains (fenêtre)
-- Totaux (aujourd'hui, 7 j, 30 j, tout), stock encore en cours, puis la liste par jour ou vente par vente.
local GAIN_ROWS = 16

function FL.gainsRender()
  local g = FL.gains
  if not g then return end
  local arch, now = FL.archive(), time()
  local d = date("*t", now)
  local today = time({ year = d.year, month = d.month, day = d.day, hour = 0 })
                or now - (d.hour * 3600 + d.min * 60 + d.sec) -- minuit aujourd'hui
  local sum = { 0, 0, 0, 0 }
  local cnt = { 0, 0, 0, 0 }
  local spent = { 0, 0, 0, 0 } -- prix d'achat des unités vendues (base du % de gain)
  local limits = { today, now - 7 * 86400, now - 30 * 86400, -math.huge }
  local best
  for _, a in ipairs(arch) do
    for k = 1, 4 do
      if a.t >= limits[k] then sum[k], cnt[k], spent[k] = sum[k] + a.g, cnt[k] + 1, spent[k] + a.b * a.q end
    end
    if not best or a.g > best.g then best = a end
  end
  local function line(label, k)
    return format("%s%s :|r %s %s  %s(%d vente%s)|r", GREY, label, FL.signed(sum[k]), FL.pct(sum[k], spent[k]),
                  GREY, cnt[k], cnt[k] > 1 and "s" or "")
  end
  g.sum:SetText(table.concat({ line("Aujourd'hui", 1), line("7 derniers jours", 2), line("30 derniers jours", 3),
                               line("Depuis le début", 4) }, "\n"))
  -- stock encore à revendre : ce qu'il vaudrait vendu au prix actuel de l'HV (après les 5 %)
  local cost, value, known = 0, 0, true
  for id, f in pairs(initSaved().flip) do
    if f.qty and f.qty > 0 then
      local e = entry(id)
      cost = cost + f.cost
      if e and e[1] then value = value + e[1] * AH_CUT * f.qty else known = false end
    end
  end
  g.open:SetText(cost > 0 and format("En stock : investi %s · vaudrait %s au prix actuel (%s)%s", money(cost), money(value),
                                     FL.signed(value - cost), known and "" or GREY .. " · certains objets pas en vente|r")
                 or GREY .. "Aucun stock en cours.|r")
  g.best:SetText(best and format("%sMeilleure vente :|r %d x %s  %s %s", GREY, best.q, coloredName(best.id),
                                 FL.signed(best.g), FL.pct(best.g, best.b * best.q)) or "")
  -- liste : par jour, ou chaque vente (les plus récentes en haut)
  local list = {}
  if g.mode == "days" then
    local days, order = {}, {}
    for _, a in ipairs(arch) do
      local k = date("%Y%m%d", a.t)
      if not days[k] then days[k] = { t = a.t, g = 0, n = 0, c = 0 }; order[#order + 1] = k end
      days[k].g, days[k].n, days[k].c = days[k].g + a.g, days[k].n + 1, days[k].c + a.b * a.q
    end
    table.sort(order, function(x, y) return x > y end)
    for _, k in ipairs(order) do
      local x = days[k]
      local dd = date("*t", x.t)
      list[#list + 1] = { left = format("%s %02d/%02d/%d", DOW_SHORT[dd.wday], dd.day, dd.month, dd.year),
                          right = FL.signed(x.g) .. " " .. FL.pct(x.g, x.c) .. GREY .. format("  %d vente%s|r", x.n, x.n > 1 and "s" or "") }
    end
  else
    for i = #arch, 1, -1 do
      local a = arch[i]
      local dd = date("*t", a.t)
      list[#list + 1] = { id = a.id,
                          left = format("%s%02d/%02d %02dh%02d|r  %d x %s%s", GREY, dd.day, dd.month, dd.hour, dd.min, a.q,
                                        coloredName(a.id), a.h and (GREY .. " · hors HV|r") or ""),
                          right = format("%s%s → %s|r  %s %s", GREY, money(a.b), money(a.s), FL.signed(a.g), FL.pct(a.g, a.b * a.q)) }
    end
  end
  g.list = list
  g.offset = math.max(0, math.min(g.offset or 0, #list - GAIN_ROWS))
  for i, row in ipairs(g.rows) do
    local it = list[g.offset + i]
    row.id = it and it.id or false
    if it then
      row.left:SetText(it.left)
      row.right:SetText(it.right)
      row:Show()
    else
      row:Hide()
    end
  end
  g.empty:SetShown(#list == 0)
  g.bDays:SetEnabled(g.mode ~= "days")
  g.bSales:SetEnabled(g.mode == "days")
end

function FL.gainsToggle()
  if not FL.gains then
    local f = CreateFrame("Frame", "BZTerminalGains", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetSize(470, 150 + GAIN_ROWS * 18 + 20)
    f:SetPoint("CENTER", 0, 40)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    if f.SetBackdrop then
      f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                      edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
      f:SetBackdropColor(0.03, 0.03, 0.03, 0.97)
      f:SetBackdropBorderColor(1, 0.63, 0.16, 0.9)
    end
    tinsert(UISpecialFrames, "BZTerminalGains") -- Échap ferme
    addSizeGrip(f, "gainsScale")
    CreateFrame("Button", nil, f, "UIPanelCloseButton"):SetPoint("TOPRIGHT", 2, 2)
    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 14, -12)
    title:SetText(AMBER .. "Archive des gains|r" .. GREY .. "  · achat-revente suivi|r")
    f.sum = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    f.sum:SetPoint("TOPLEFT", 16, -40)
    f.sum:SetJustifyH("LEFT")
    f.open = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.open:SetPoint("TOPLEFT", 16, -104)
    f.open:SetJustifyH("LEFT")
    f.best = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.best:SetPoint("TOPLEFT", 16, -120)
    f.best:SetJustifyH("LEFT")
    f.bDays = button(f, "Par jour", 80, 20, function() f.mode = "days"; f.offset = 0; FL.gainsRender() end)
    f.bDays:SetPoint("TOPRIGHT", -100, -40)
    f.bSales = button(f, "Ventes", 80, 20, function() f.mode = "sales"; f.offset = 0; FL.gainsRender() end)
    f.bSales:SetPoint("LEFT", f.bDays, "RIGHT", 4, 0)
    local list = CreateFrame("Frame", nil, f)
    list:SetPoint("TOPLEFT", 12, -140)
    list:SetSize(446, GAIN_ROWS * 18)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
      f.offset = math.max(0, math.min(#(f.list or {}) - GAIN_ROWS, (f.offset or 0) - delta * 3))
      FL.gainsRender()
    end)
    f.rows = {}
    for i = 1, GAIN_ROWS do
      local r = CreateFrame("Button", nil, list)
      r:SetSize(446, 18)
      r:SetPoint("TOPLEFT", 0, -(i - 1) * 18)
      local hl = r:CreateTexture(nil, "HIGHLIGHT")
      hl:SetAllPoints()
      hl:SetColorTexture(1, 1, 1, 0.08)
      r.right = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      r.right:SetPoint("RIGHT", -4, 0)
      r.right:SetJustifyH("RIGHT")
      r.left = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      r.left:SetPoint("LEFT", 4, 0)
      r.left:SetPoint("RIGHT", r.right, "LEFT", -8, 0)
      r.left:SetJustifyH("LEFT")
      r.left:SetWordWrap(false)
      r:SetScript("OnEnter", function(self) if self.id then showItemTooltip(self, self.id) end end)
      r:SetScript("OnLeave", function() GameTooltip:Hide() end)
      r:SetScript("OnClick", function(self) if self.id then openItem(self.id) end end)
      f.rows[i] = r
    end
    f.empty = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    f.empty:SetPoint("TOP", list, "TOP", 0, -30)
    f.empty:SetText("Aucune vente archivée pour l'instant.\nLes ventes des objets suivis sont lues à l'ouverture de ta boîte aux lettres.")
    f.mode, f.offset = "sales", 0 -- chaque revente d'abord ; « Par jour » pour le résumé
    f:Hide()
    FL.gains = f
  end
  if FL.gains:IsShown() then FL.gains:Hide() else FL.gains:Show(); FL.gainsRender() end
end

function FL.scanMail()
  if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxInvoiceInfo) then return end
  local s = initSaved()
  local byName = {}
  for id, f in pairs(s.flip) do
    local n = f.qty and f.qty > 0 and nameOf(id)
    if n then byName[n] = id end
  end
  if not next(byName) then return end
  s.flipSeen = s.flipSeen or {}
  local seen, now, changed, dup = s.flipSeen, time(), false, {}
  for i = 1, GetInboxNumItems() or 0 do
    local daysLeft = select(7, GetInboxHeaderInfo(i))
    local typ, itemName, _, bid, _, _, cut, _, _, _, count = GetInboxInvoiceInfo(i)
    local id = typ == "seller" and itemName and byName[itemName]
    if id and bid and bid > 0 and daysLeft then
      -- une facture = objet + quantité + prix + date d'expiration du courrier (stable, à 5 min près)
      -- + son rang parmi les factures identiques (deux ventes pareilles en même temps comptent deux fois)
      local slot = floor((now + daysLeft * 86400) / 300)
      local base = format("%s|%d|%d|%d", itemName, count or 1, bid, slot)
      dup[base] = (dup[base] or 0) + 1
      local function k(sl) return format("%s|%d|%d|%d#%d", itemName, count or 1, bid, sl, dup[base]) end
      if not (seen[k(slot)] or seen[k(slot - 1)] or seen[k(slot + 1)]) then
        seen[k(slot)] = now
        FL.sale(id, count or 1, bid, cut or 0)
        changed = true
      end
    end
  end
  for k, t in pairs(seen) do
    if now - t > 32 * 86400 then seen[k] = nil end -- les courriers expirent après 30 jours
  end
  if changed and main and main:IsShown() and main.tab == "flip" then refreshList(true) end
end

FL.mail = CreateFrame("Frame")
for _, e in ipairs({ "MAIL_SHOW", "MAIL_INBOX_UPDATE" }) do pcall(FL.mail.RegisterEvent, FL.mail, e) end
FL.mail:SetScript("OnEvent", function() FL.scanMail() end)
-- « Tout ouvrir » / prendre l'or d'un courrier : on relit les factures juste avant qu'il disparaisse
if hooksecurefunc then
  for _, fn in ipairs({ "TakeInboxMoney", "AutoLootMailItem", "TakeInboxItem", "DeleteInboxItem" }) do
    if _G[fn] then hooksecurefunc(fn, function() pcall(FL.scanMail) end) end
  end
end

-- événements de l'HV : auto-refresh et suivi des achats
local ahEv = CreateFrame("Frame")
if AHC then
  for _, e in ipairs({ "COMMODITY_PRICE_UPDATED", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
                       "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "ITEM_SEARCH_RESULTS_UPDATED",
                       "ITEM_SEARCH_RESULTS_ADDED", "PLAYER_MONEY" }) do
    pcall(ahEv.RegisterEvent, ahEv, e)
  end
end
ahEv:SetScript("OnEvent", function(_, event, a, b)
  -- paquet d'annonces supplémentaire : traité comme une mise à jour
  if event == "ITEM_SEARCH_RESULTS_ADDED" then event = "ITEM_SEARCH_RESULTS_UPDATED" end
  track.event(event, a, b)
  if event == "AUCTION_HOUSE_SHOW" then
    auto.open()
    track.open()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    auto.stop()
    if track.pend and (track.pend.item or track.pend.waitMoney) then
      -- achat d'objet pas encore débité : on garde l'attente quelques secondes, le suivi s'éteint après
      track.on = false; track.label()
    else
      track.set(false)
    end
  end
end)

-- ===================================================================== déclencheurs

-- Alt+clic sur un objet. Deux déclencheurs (le premier arrivé gagne, l'autre est ignoré) :
--  1. clic Alt n'importe où pendant qu'une infobulle d'objet est affichée (sacs, HV, métiers…)
--  2. clic Alt « classique » du jeu (liens dans le chat, etc.)
local lastID, lastAt = nil, 0

local function altOpen(id)
  if not id or not IsAltKeyDown() or IsShiftKeyDown() or IsControlKeyDown() then return end
  local now = GetTime()
  if id == lastID and now - lastAt < 0.5 then return end
  lastID, lastAt = id, now
  openItem(id)
end

local mouse = CreateFrame("Frame")
if pcall(mouse.RegisterEvent, mouse, "GLOBAL_MOUSE_DOWN") then
  mouse:SetScript("OnEvent", function(_, _, btn)
    if btn == "LeftButton" and hoverID and GameTooltip:IsShown() then altOpen(hoverID) end
  end)
end

if HandleModifiedItemClick then
  hooksecurefunc("HandleModifiedItemClick", function(link)
    if type(link) == "string" then altOpen(tonumber(link:match("item:(%d+)"))) end
  end)
end

-- Maj+clic sur un objet (sacs, chat…) pendant que la recherche est active : ouvre sa fiche
if ChatEdit_InsertLink then
  hooksecurefunc("ChatEdit_InsertLink", function(link)
    if main and main:IsShown() and not main.inserting and main.search:HasFocus() and type(link) == "string" then
      local id = tonumber(link:match("item:(%d+)"))
      if id then
        main.search:SetText((nameOf(id)))
        selectItem(id)
      end
    end
  end)
end

-- /bz                 ouvre / ferme la fenêtre
-- /bz <texte>         recherche
-- /bz <lien d'objet>  fiche de l'objet
-- /bz affaires | trading | favoris | statut | farm
SLASH_BZTERMINAL1 = "/bz"
SlashCmdList.BZTERMINAL = function(msg)
  msg = (msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local cmd = msg:lower()
  local id = tonumber(msg:match("item:(%d+)"))
  if cmd:find("^h ") or cmd == "h" then -- ancienne commande /bz h
    msg = msg:sub(3)
    id = id or tonumber(msg)
  end
  if cmd:find("^ajout") then
    FL.manualAdd((msg:gsub("^%S+%s*", "")), id)
  elseif cmd:find("^vente") then
    FL.directSale((msg:gsub("^%S+%s*", "")), id)
  elseif id then
    if getHouse() then openItem(id) else status() end
  elseif msg == "" then
    BZT_Toggle()
  elseif cmd:find("^aff") or cmd == "deals" then
    openMain({ tab = "deals" })
  elseif cmd == "trading" or cmd:find("^nuit") then
    openMain({ tab = "night" })
  elseif cmd:find("^fav") then
    openMain({ tab = "fav" })
  elseif cmd:find("^gain") or cmd:find("^archive") then
    FL.gainsToggle()
  elseif cmd:find("^revente") or cmd:find("^suivi") then
    openMain({ tab = "flip" })
  elseif cmd == "farm" or cmd == "gold" then
    BZT_FarmToggle()
  elseif cmd == "minimap" then
    local s = initSaved()
    s.mmHidden = not s.mmHidden
    buildMinimapButton()
    if minimapBtn then minimapBtn:SetShown(not s.mmHidden) end
    print(TITLE .. " : bouton de la minimap " .. (s.mmHidden and "masqué (/bz minimap pour le remettre)" or "affiché"))
  elseif cmd == "diag" then
    diag = not diag
    print(TITLE .. " diag " .. (diag and "activé : survole des objets puis refais /bz diag pour arrêter" or "désactivé"))
  elseif cmd:find("^son") then -- son de l'alerte snipe : /bz son <numéro>, /bz son pour l'écouter
    local bb = select(2, pcall(function() return BZTerminalBloodberg and BZTerminalBloodberg.bloodberg end))
    local n = tonumber(cmd:match("(%d+)"))
    if n then initSaved().bbSound = n end
    if type(bb) == "table" then bb.sound() else print(TITLE .. " : ouvre d'abord l'hôtel des ventes pour écouter le son.") end
  elseif cmd:find("^auto") then
    local n = tonumber(cmd:match("(%d+)"))
    if n then initSaved().autoPeriod = math.max(2, n) end
    print(format("%s : auto-refresh de l'HV toutes les %d s (/bz auto <secondes> pour changer)", TITLE,
                 initSaved().autoPeriod or auto.PERIOD))
  elseif cmd == "statut" or cmd == "status" then
    status()
  else
    openMain({ text = msg, focus = true })
  end
end

-- partagé avec Bloodberg.lua (onglet de l'hôtel des ventes)
do
  local BZ = select(2, ...)
  if BZ then
    for k, v in pairs({ money = money, GREY = GREY, GREEN = GREEN, RED = RED, AMBER = AMBER, AH_CUT = AH_CUT, NS = NS, FL = FL,
                        HIST = HIST, entry = entry, getHouse = getHouse, getInfo = getInfo, dealInfo = dealInfo, classOf = classOf,
                        coloredName = coloredName, itemIcon = itemIcon, ageText = ageText, button = button, saved = initSaved,
                        showItemTooltip = showItemTooltip, track = track, altOpen = altOpen,
                        createChart = createChart, renderChart = renderChart, parseHistory = parseHistory, bandSigma = bandSigma }) do BZ[k] = v end
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
local pendingNames = false
ev:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    initSaved()
    house = capNight(pickHouse())
    status()
  elseif main and main:IsShown() and not pendingNames then
    -- un nom d'objet vient d'arriver du serveur : on rafraîchit la liste (au plus 2 fois par seconde)
    pendingNames = true
    local after = C_Timer and C_Timer.After or function(_, fn) fn() end
    after(0.5, function()
      pendingNames = false
      if main:IsShown() then
        updateRows()
        if main.current then main.detail.name:SetText(coloredName(main.current)) end
      end
    end)
  end
end)
