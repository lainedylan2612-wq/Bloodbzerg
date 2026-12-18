-- Onglet « Bloodberg » dans l'hôtel des ventes : snipe des objets à acheter la nuit et revendre le jour (Snipe jour)
-- ou à acheter le samedi et revendre avant mercredi soir (Snipe semaine),
-- mise en vente conseillée, et « Ordres » : objet, prix max et quantité choisis par le joueur, surveillés comme un snipe.
-- Un addon ne peut ni vendre ni acheter seul : tout est préparé ici, chaque mise en vente et chaque achat demande un clic.
-- Les prix affichés viennent toujours d'une lecture en direct de l'HV ; Data.lua ne sert qu'au conseil.
local BZ = select(2, ...)
local AHC = C_AuctionHouse
if not (BZ and BZ.money and AHC and AHC.SendSearchQuery) then return end

local money, GREY, GREEN, RED, AMBER = BZ.money, BZ.GREY, BZ.GREEN, BZ.RED, BZ.AMBER
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local ROWS, ROW_H, BOOK = 16, 24, 6 -- BOOK : lignes visibles des annonces (molette pour la suite)
local FRESH = 60         -- au-delà (secondes), un prix lu est trop vieux pour mettre en vente
local TTL_CURRENT, TTL_SELL, TTL_WATCH = 15, 180, 3 -- relecture : objet choisi, sacs, objets surveillés
local SELL_SHARE = 0.25  -- part des ventes d'une journée qu'on met en vente à la fois
local SKIP_HOURS = 2     -- annonces bradées ignorées si elles partent en moins de 2 h de ventes
-- objets surveillés : ceux de l'onglet Trading (achat la nuit, revente 15h-21h) les plus réguliers et faciles à écouler
local MIN_WINS = 5       -- liste principale : gagnants au moins 5 jours sur 7
local LOW_WINS = 4       -- deuxième liste, moins régulière : 4 jours sur 7 (silencieuse par défaut)
local WEEK_SHARE = 0.05  -- objets de la semaine : 5 % des ventes d'une journée
local ORDER_SHARE = 0.05 -- quantité proposée pour un ordre : 5 % des ventes d'une journée
local ODDS_DAYS = 14     -- chances d'un ordre : jours d'historique regardés (un relevé par heure)
local MAX_LOT = 200      -- jamais plus de 200 unités d'un objet à la fois
local MIN_LOT = 10000    -- le lot conseillé doit viser au moins 1 po de gain net
local BATCH = 50         -- objets lus par requête groupée (prix le plus bas seulement)
local MIN_GAIN = 5000    -- pas d'alerte pour un achat qui rapporterait moins de 50 pa au total
local MUTE = 1800        -- après « Ignorer » ou un achat : silence 30 min, sauf si le prix baisse encore de 5 %
local HOURS = { 2, 8, 24 }
local CHART_DAYS = { { 2, "48 h" }, { 7, "7 j" }, { 30, "30 j" } }

local B = { live = {}, bags = {}, list = {}, signals = {}, view = "signals", offset = 0, tries = {}, good = 0, goodWeek = 0, goodOrders = 0, find = "", muted = {}, low = {}, custom = {} }
BZ.Bloodberg = B

-- ===================================================================== lecture en direct

local function ready() return not AHC.IsThrottledMessageSystemReady or AHC.IsThrottledMessageSystemReady() end

-- annonces d'un objet, du moins cher au plus cher : { {p = prix unitaire, q = unités des autres, mine = les miennes}, ... }
function B.read(key, commodity)
  local asks, n = {}, 0
  local byPrice = {}
  local function add(p, q, own, auctionID)
    if not p or p <= 0 then return end
    local a = byPrice[p]
    if not a then a = { p = p, q = 0, mine = 0 }; byPrice[p] = a; asks[#asks + 1] = a end
    a.q, a.mine = a.q + q - own, a.mine + own
    if auctionID and own == 0 then a.auction = a.auction or auctionID end
  end
  if commodity then
    n = AHC.GetNumCommoditySearchResults(key.itemID) or 0
    for i = 1, n do
      local r = AHC.GetCommoditySearchResultInfo(key.itemID, i)
      if r then add(r.unitPrice, r.quantity, r.containsOwnerItem and min(r.numOwnerItems or r.quantity, r.quantity) or 0) end
    end
  else
    n = AHC.GetNumItemSearchResults(key) or 0
    for i = 1, n do
      local r = AHC.GetItemSearchResultInfo(key, i)
      if r then add(r.buyoutAmount, r.quantity or 1, r.containsOwnerItem and (r.quantity or 1) or 0, r.auctionID) end
    end
  end
  table.sort(asks, function(a, b) return a.p < b.p end)
  return asks, n
end

function B.age(id) return B.live[id] and GetTime() - B.live[id].t or math.huge end

-- prochain objet à relire : l'objet choisi, puis les sacs et les signaux (la page affichée d'abord)
function B.nextQuery()
  local now = GetTime()
  local function due(id, ttl) return B.age(id) > ttl and now >= (B.tries[id] or 0) end
  -- alertes ouvertes : leurs annonces sont relues souvent (celle affichée d'abord)
  if B.alert and due(B.alert.id, 8) then return B.alert.id end
  for _, a in ipairs(B.alerts or {}) do if due(a.id, 15) then return a.id end end
  if B.current and due(B.current, TTL_CURRENT) then return B.current end
  local function scan(list, ttl) -- le relevé le plus ancien d'abord : chacun passe à son tour
    local best, old
    for _, it in ipairs(list) do
      local a = B.age(it.id)
      if due(it.id, ttl) and (not old or a > old) then best, old = it.id, a end
    end
    return best
  end
  -- objets surveillés : le détail des annonces seulement si le prix le plus bas (lecture groupée) est sous le max
  for _, it in ipairs(B.signals) do
    local lo, l = B.low[it.id], B.live[it.id]
    if B.isOpen(it) and B.watched(it) and lo and lo.p and lo.p <= it.top and now >= (B.tries[it.id] or 0) and (not l or l.t < lo.t and (l.low ~= lo.p or now - l.t > 60)) then
      return it.id
    end
  end
  return B.view == "sell" and scan(B.bags, TTL_SELL) or B.nextBatch() or scan(B.bags, TTL_SELL)
end

-- les objets surveillés lus il y a le plus longtemps, nil si tout est frais
function B.nextBatch()
  if not AHC.SearchForItemKeys then return nil end
  local now, due, new, seen, n = GetTime(), {}, false, {}, 0
  for _, it in ipairs(B.signals) do
    local lo, skip = B.low[it.id], seen[it.id] or not B.watched(it)
    if not skip then seen[it.id], n = true, n + 1 end
    if not skip and (not lo or now - lo.t > TTL_WATCH) then due[#due + 1] = { id = it.id, t = lo and lo.t or 0 }; new = new or not lo end
  end
  -- paquet incomplet : on attend qu'il se remplisse, sauf pour un objet jamais lu
  if #due == 0 or not new and #due < min(BATCH, n) and now - (B.batchAt or 0) < TTL_WATCH then return nil end
  table.sort(due, function(a, b) if a.t ~= b.t then return a.t < b.t end return a.id < b.id end)
  local ids = {}
  for i = 1, min(BATCH, #due) do ids[i] = due[i].id end
  return ids
end

function B.sendBatch(ids)
  local keys, asked = {}, {}
  for i, id in ipairs(ids) do keys[i], asked[id] = AHC.MakeItemKey(id), true end
  B.pending = { batch = asked, t = GetTime() }
  B.batchAt = GetTime()
  AHC.SearchForItemKeys(keys, { { sortOrder = 0, reverseSort = false } })
end

function B.onBatch()
  local p = B.pending
  if not (p and p.batch) then return end
  local results, any, seen = AHC.GetBrowseResults() or {}, false, {}
  for _, r in ipairs(results) do
    local id = r.itemKey and r.itemKey.itemID
    if id and p.batch[id] then
      any = true
      if r.minPrice and r.minPrice > 0 and (r.totalQuantity or 1) > 0 then seen[id] = min(seen[id] or math.huge, r.minPrice) end
    end
  end
  if not any and #results > 0 then return end -- réponse à la recherche de quelqu'un d'autre
  B.pending = nil
  for id in pairs(p.batch) do B.low[id] = { p = seen[id], t = GetTime() } end
  B.refresh()
  B.checkAlert()
end

-- prix le plus bas lu après le détail, et au-dessus du max (ou plus en vente) : il n'y a plus rien à prendre
function B.gone(s)
  local lo, l = B.low[s.id], B.live[s.id]
  return lo and (not l or lo.t > l.t) and (not lo.p or lo.p > s.top), lo and lo.p
end

-- souris sur un bouton d'achat ou de vente : on suspend les lectures, pour que l'HV soit libre au moment du clic
function B.aiming()
  local w, f = B.popup, B.frame
  if w and w:IsShown() and w.ok:IsMouseOver() then return B.alert and B.age(B.alert.id) < 15 end
  return f.post:IsShown() and f.post:IsMouseOver() and B.current and B.age(B.current) < FRESH - 10
end

function B.query()
  if B.aiming() then return end
  if B.pending and GetTime() - B.pending.t < 5 then return end
  if B.posting or B.buy or not ready() then return end
  B.pending = nil
  local id = B.nextQuery()
  if not id then return end
  if type(id) == "table" then return B.sendBatch(id) end
  B.tries[id] = GetTime() + 3 -- pas de réponse : on passe aux autres et on revient
  local key = AHC.MakeItemKey(id)
  local info = AHC.GetItemKeyInfo(key) -- pas encore connu du client : il le demande au serveur, on réessaiera
  if not info then return end
  B.pending = { id = id, t = GetTime() }
  AHC.SendSearchQuery(key, { { sortOrder = info.isCommodity and 0 or 4, reverseSort = false } }, true)
end

function B.onResults(key, commodity)
  local id = key.itemID
  local p = B.pending
  if not (p and p.id == id) and not B.live[id] then return end
  if p and p.id == id then B.pending = nil end
  local asks, n = B.read(key, commodity)
  if n == 0 then -- réponse vide alors que tout n'est pas arrivé : on redemandera
    local full = commodity and AHC.HasFullCommoditySearchResults or AHC.HasFullItemSearchResults
    if full and not full(commodity and id or key) then return end
  end
  B.live[id] = { asks = asks, t = GetTime(), commodity = commodity, low = B.low[id] and B.low[id].p }
  B.refresh()
  B.checkAlert()
end

-- ===================================================================== conseil de vente

local KIND = { -- ordre dans la liste, étiquette
  fast = { 1, GREEN .. "VENDS VITE|r" }, sell = { 2, GREEN .. "VENDS|r" }, load = { 3, GREY .. "lecture...|r" },
  none = { 4, AMBER .. "À TOI DE VOIR|r" }, wait = { 5, AMBER .. "ATTENDS|r" }, loss = { 6, RED .. "À PERTE|r" },
  vendor = { 7, RED .. "MARCHAND|r" }, posted = { 8, GREY .. "déjà en vente|r" },
}

-- prix, quantité et conseil pour `count` unités de l'objet `id` ; asks = annonces lues en direct
function B.plan(id, count, asks, hour)
  local e = BZ.entry(id) or {}
  local usual, daily = e[6], (e[8] or 0) / 10
  local p, why = {}, {}
  local mine = 0
  for _, a in ipairs(asks) do mine = mine + a.mine end
  local first = asks[1]
  if first then
    -- petites annonces bradées : ignorées si elles partent vite, sans jamais viser plus haut que le prix habituel
    local pick, ahead, skipped = 1, 0, 0
    for i = 2, #asks do
      ahead = ahead + asks[i - 1].q
      if asks[i - 1].mine > 0 or ahead > daily * SKIP_HOURS / 24 or not usual or asks[i].p > usual then break end
      if asks[i].p >= first.p * 1.03 then pick, skipped = i, ahead end
    end
    local a = asks[pick]
    p.price = a.mine > 0 and a.p or max(1, a.p - 1) -- jamais sous ma propre annonce
    if pick > 1 then
      local s = skipped > 1 and "s" or ""
      why[#why + 1] = format("%d unité%s bradée%s dès %s ignorée%s : ça part en moins de %d h.", skipped, s, s, money(first.p), s, SKIP_HOURS)
    end
  else
    p.price = usual or e[1]
    why[#why + 1] = p.price and "Personne n'en vend : prix habituel proposé." or "Personne n'en vend et aucun prix connu : à toi de le fixer."
  end
  -- quantité : ce qui peut se vendre dans la journée, moins ce que j'ai déjà en vente
  local cap = daily > 0 and max(1, ceil(daily * SELL_SHARE)) or count
  local f = BZ.FL.of(id)
  if f then cap = min(cap, f.qty) end -- pas plus que le stock suivi : le reste du sac est à toi
  p.qty = max(1, min(count, cap - mine))
  p.mine = mine
  if not p.price then p.kind = "none"; p.why = table.concat(why, " ") return p end

  local n, wk, wday = BZ.NS.of(id), BZ.NS.week(id), B.wday()
  local ratio = usual and usual > 0 and p.price / usual or nil
  local be = f and BZ.FL.breakEven(BZ.FL.avg(f))
  local vendor = select(11, BZ.getInfo(id)) or 0
  p.breakEven = be
  if vendor > 0 and p.price * BZ.AH_CUT <= vendor then
    p.kind = "vendor"
    table.insert(why, 1, format("Un marchand PNJ t'en donne %s, autant ou plus que l'HV.", money(vendor)))
  elseif mine > 0 and mine >= cap then
    p.kind = "posted"
    table.insert(why, 1, format("Tu en as déjà %d en vente, ça suffit pour l'instant : garde le reste.", mine))
  elseif be and p.price < be then
    p.kind = "loss"
    table.insert(why, 1, format("Tu l'as payé %s : il faut %s pour ne rien perdre.", money(BZ.FL.avg(f)), money(be)))
  elseif wk and f and (wday == 7 or wday == 1) and wk[4] >= p.price * 1.05 and not (ratio and ratio >= 1.2) then
    p.kind = "wait"
    table.insert(why, 1, format("Motif de la semaine (en test) : revends plutôt lundi à mercredi, vers %s. Pas plus tard.", money(wk[4])))
  elseif n and not (hour >= 15 and hour < 21) and n[4] >= p.price * 1.05 and not (ratio and ratio >= 1.2) then
    p.kind = "wait"
    table.insert(why, 1, format("Trading : revends plutôt entre 15h et 21h, vers %s (gagnant %d jours sur 7).", money(n[4]), n[1]))
  elseif ratio and ratio >= 1.05 then
    -- mesuré sur 8 jours (consommables, composants, sacs) : au-dessus du prix habituel, le prix médian
    -- des 24 h suivantes est plus bas de 5 % (x1,05 à 1,2), 11 % (x1,2 à 1,5) ou 24 % (x1,5 et plus)
    local drop = ratio >= 1.5 and 24 or ratio >= 1.2 and 11 or 5
    p.kind = "fast"
    table.insert(why, 1, format("Prix %d %% au-dessus de l'habituel : en général il perd environ %d %% en 24 h.",
                                floor((ratio - 1) * 100 + 0.5), drop))
  else
    p.kind = "sell"
    if ratio and ratio <= 0.85 then -- même mesure : sous le prix habituel, attendre 24 h donne 0 % en médiane
      why[#why + 1] = format("Prix %d %% sous l'habituel, mais attendre 24 h ne rapporte rien en général.", floor((1 - ratio) * 100 + 0.5))
    end
  end
  if e[7] == 0 then why[#why + 1] = "Se vend rarement." end
  if not BZ.entry(id) then why[#why + 1] = "Objet absent de nos relevés : seul le prix en direct compte." end
  if #why == 0 then why[1] = "Prix normal." end
  p.why = table.concat(why, " ")
  return p
end

-- prix anormal : il faudra un deuxième clic
function B.suspicious(id, price, plan)
  local e = BZ.entry(id)
  local usual = e and e[6]
  if plan and plan.breakEven and price < plan.breakEven then return "sous ton achat" end
  if usual and price < usual * 0.6 then return "très bas" end
  if usual and price > usual * 3 then return "très haut" end
  local l = B.live[id]
  if l and l.asks[1] and price < l.asks[1].p * 0.8 then return "très bas" end
end

-- ===================================================================== sacs

-- seulement les objets suivis dans « Revente » (achetés pour être revendus), pas le reste des sacs
function B.scanBags()
  local C, byId, out = C_Container, {}, {}
  for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or 5) do
    for slot = 1, C.GetContainerNumSlots(bag) or 0 do
      local it = C.GetContainerItemInfo(bag, slot)
      if it and it.itemID and not it.isBound and BZ.FL.of(it.itemID) then
        local id = it.itemID
        local class = BZ.classOf(id)
        local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
        -- armes et armures : plusieurs versions sous le même numéro, donc pas de prix fiable ici
        if class ~= 2 and class ~= 4 and AHC.IsSellItemValid(loc, false) then
          local b = byId[id]
          if not b then b = { id = id, count = 0, loc = loc }; byId[id] = b; out[#out + 1] = b end
          b.count = b.count + (it.stackCount or 1)
        end
      end
    end
  end
  B.bags = out
end

function B.bagOf(id) for _, b in ipairs(B.bags) do if b.id == id then return b end end end

-- ===================================================================== signaux d'achat

-- objets au motif « moins cher la nuit, plus cher l'après-midi », avec le prix à ne pas dépasser (calculés par l'export,
-- voir night_trades dans bz/market.py) ; le prix réel est ensuite lu en direct
function B.buildSignals()
  local h, out = BZ.getHouse(), {}
  for id, n in pairs(h and h.night or {}) do
    local qty = min(BZ.NS.qty(n), MAX_LOT)
    if n[1] >= LOW_WINS and n[3] > 0 and (n[4] * BZ.AH_CUT - n[3]) * qty >= MIN_LOT then
      out[#out + 1] = { id = id, top = floor(n[3]), target = n[4], qty = qty, low = n[1] < MIN_WINS,
                        why = format("Achat la nuit, revente 15h-21h : gagnant %d/7, %s vendus par soir.", n[1], BZ.HIST.short(n[5])) }
    end
  end
  for id, n in pairs(h and h.week or {}) do -- rythme hebdomadaire (week_trades dans bz/market.py)
    local qty = min(floor(n[5] * WEEK_SHARE), MAX_LOT)
    if qty > 0 and n[3] > 0 and (n[4] * BZ.AH_CUT - n[3]) * qty >= MIN_LOT then
      out[#out + 1] = { id = id, week = true, top = floor(n[3]), target = n[4], qty = qty, low = BZ.classOf(id) ~= 0,
                        why = format("Achat samedi, revente avant mercredi soir : %+.0f %% net la moins bonne semaine.", n[2] / 10) }
    end
  end
  for id, o in pairs(B.orders()) do
    out[#out + 1] = { id = id, order = true, top = o.top, target = B.resale(id), qty = o.qty,
                      why = format("Ton ordre : %d sur %d déjà achetés, %s au plus.", o.got, o.qty, money(o.top)) }
  end
  -- un objet peut être dans plusieurs listes : ton ordre passe d'abord, puis le jour, puis la semaine
  local function rank(x) return x.order and 1 or x.week and 3 or 2 end
  table.sort(out, function(a, b) if a.id ~= b.id then return a.id < b.id end return rank(a) < rank(b) end)
  B.signals = out
end

function B.wday() return date("*t").wday end -- 1 = dimanche, 7 = samedi

-- objets de la semaine : achetés le samedi seulement (le vendredi, le prix continue en général de baisser)
function B.isOpen(s) return not s.week or B.wday() == 7 end

-- relu en boucle ? la liste de la semaine ne l'est que le samedi, ou quand sa page est affichée
function B.watched(s)
  if s.order then return B.want(s) > 0 end
  return B.isOpen(s) or B.view == "week"
end

-- ===================================================================== ordres d'achat

-- ordres du joueur, gardés d'une session à l'autre : [id] = { top, qty, got = unités achetées, cost = payé, t = date }
function B.orders()
  local sv = BZ.saved()
  sv.bbOrders = sv.bbOrders or {}
  return sv.bbOrders
end

-- prix de revente attendu : motif de la journée, sinon de la semaine, sinon prix habituel
function B.resale(id)
  local n, w, e = BZ.NS.of(id), BZ.NS.week(id), BZ.entry(id)
  return n and n[4] or w and w[4] or e and e[6] or nil
end

-- relevés des 14 derniers jours
function B.recent(id)
  local h = BZ.getHouse()
  if not h then return {} end
  local key = id .. ":" .. h.ts
  if B.recentKey ~= key then
    B.recentKey, B.recentPts = key, {}
    for _, p in ipairs(BZ.parseHistory(h, id) or {}) do
      if p.t >= h.ts - ODDS_DAYS * 86400 then table.insert(B.recentPts, p) end
    end
  end
  return B.recentPts
end

-- combien de jours ce prix a été vu : jours atteints, jours relevés, dernière fois, prix le plus bas
function B.odds(id, top)
  local days, hits, n, hit, last, low = {}, {}, 0, 0, nil, nil
  for _, p in ipairs(B.recent(id)) do
    local d = date("%Y%m%d", p.t)
    if not days[d] then days[d], n = true, n + 1 end
    if p.min <= top then
      if not hits[d] then hits[d], hit = true, hit + 1 end
      last = p.t
    end
    low = low and min(low, p.min) or p.min
  end
  return hit, n, last, low
end

-- prix max proposé : celui du motif jour ou semaine, sinon un prix bas mais courant (dépassé 4 fois sur 5 depuis 7 jours)
function B.suggest(id)
  local n, w, h, e = BZ.NS.of(id), BZ.NS.week(id), BZ.getHouse(), BZ.entry(id)
  if n or w then return floor((n or w)[3]) end
  local v = {}
  for _, p in ipairs(B.recent(id)) do if p.t >= h.ts - 7 * 86400 then v[#v + 1] = p.min end end
  table.sort(v)
  return v[ceil(#v / 5)] or e and (e[6] or e[1]) or nil
end

-- où en est le prix : écart avec l'habituel (7 jours), et évolution des 3 derniers jours par rapport à 5-8 jours avant
function B.level(id, unit)
  local e, h = BZ.entry(id), BZ.getHouse()
  if not (e and e[6] and e[6] > 0) then return "" end
  local key = id .. ":" .. h.ts
  B.trends = B.trends or {}
  if B.trends[key] == nil then
    local new, old = {}, {}
    for _, p in ipairs(B.recent(id)) do
      local age = (h.ts - p.t) / 86400
      if age <= 3 then new[#new + 1] = p.min elseif age >= 5 and age <= 8 then old[#old + 1] = p.min end
    end
    table.sort(new)
    table.sort(old)
    B.trends[key] = #new >= 10 and #old >= 10 and new[ceil(#new / 2)] / old[ceil(#old / 2)] - 1 or false
  end
  local gap, trend = (unit / e[6] - 1) * 100, B.trends[key]
  return format("%s%+.0f %%|r %svs habituel 7 j|r", gap <= -5 and GREEN or gap >= 5 and RED or "", gap, GREY)
    .. (trend and format("%s · tendance|r %s%+.0f %%|r", GREY, trend >= 0.3 and AMBER or "", trend * 100) or "")
end

function B.ordersChanged()
  B.buildSignals()
  B.checkAlert()
  B.refresh()
end

-- lit la saisie : prix, quantité
function B.orderInput()
  local f = B.frame
  local q = tonumber((f.oQty:GetText() or ""):match("^%s*(%d+)%s*$"))
  return BZ.FL.parseMoney(f.oPrice:GetText()), q and q > 0 and q or nil
end

function B.placeOrder()
  local id, top, qty = B.current, B.orderInput()
  if not id then return end
  if not top or not qty then return B.say(RED .. "Écris un prix (ex. 1po 30pa) et une quantité.|r") end
  local ref, key = B.resale(id), id .. ":" .. top .. ":" .. qty
  if ref and top > ref * 1.5 and B.confirm ~= key then -- 130 tapé au lieu de 1po 30
    B.confirm = key
    return B.say(format("%sPrix très haut :|r %s l'unité, l'habituel est %s. Reclique pour confirmer.", AMBER, money(top), money(ref)))
  end
  local all = B.orders()
  local o = all[id]
  if not o or o.got >= o.qty then o = { got = 0, cost = 0, t = time() } end -- un ordre rempli repart de zéro
  o.top, o.qty = top, qty
  all[id] = o
  B.edited, B.confirm, B.muted[id] = false, nil, nil
  B.say(format("%sOrdre placé :|r %d x %s à %s au plus%s", GREEN, qty, BZ.coloredName(id), money(top),
               BZ.saved().bbAlerts == false and RED .. " (alertes OFF : il ne sonnera pas)|r" or ""))
  B.ordersChanged()
end

function B.removeOrder()
  local id = B.current
  if not (id and B.orders()[id]) or B.buy and B.buy.id == id then return end
  B.orders()[id] = nil
  B.edited = false
  B.say("Ordre supprimé : " .. BZ.coloredName(id))
  B.ordersChanged()
end

-- un achat sous le prix de l'ordre le remplit, quelle que soit l'alerte d'où il vient ; renvoie l'ordre
function B.fillOrder(id, q, total)
  local o = B.orders()[id]
  if not o or o.got >= o.qty or total / q > o.top then return nil end
  o.got, o.cost = o.got + q, o.cost + total
  return o
end

-- objets dont le nom contient le texte cherché, les plus vendus d'abord (armes et armures exclues : plusieurs versions
-- de valeur différente sous le même numéro)
function B.search(textFind)
  local out, names = {}, type(BZT_DATA) == "table" and BZT_DATA.names or {}
  local want = textFind:lower()
  for id, n in pairs(names) do
    local e = type(n) == "table" and n[1] and n[1]:lower():find(want, 1, true) and BZ.entry(id)
    local class = e and BZ.classOf(id)
    if e and class ~= 2 and class ~= 4 then
      out[#out + 1] = { id = id, pick = true, best = e[1], rank = n[1]:lower() == want and 0 or 1, value = e[8] or 0 }
    end
  end
  return out
end

function B.openOrder(id)
  B.setView("orders")
  B.select(id)
end

-- unités disponibles sous le prix max, prix le plus bas ; nil = pas encore lu
function B.check(s)
  if not B.isOpen(s) then
    local lo = B.low[s.id]
    if lo then return 0, lo.p end
    return nil
  end
  local gone, low = B.gone(s)
  if gone then return 0, low end
  local l = B.live[s.id]
  if not l then return nil end
  local n, best = 0, nil
  for _, a in ipairs(l.asks) do
    if a.q > 0 then
      best = best or a.p
      if a.p <= s.top then n = n + a.q end
    end
  end
  return n, best
end

-- ===================================================================== alerte et achat (snipe)

-- unités encore à acheter pour compléter le lot (le stock suivi non revendu compte)
function B.want(s)
  if s.manual then return s.qty end
  if s.order then
    local o = B.orders()[s.id]
    return o and o.qty - o.got or 0
  end
  local f = BZ.FL.of(s.id)
  return s.qty - (f and f.qty or 0)
end

-- `want` unités au plus, de la moins chère à la plus chère, jamais au-dessus du prix max
local function fill(s, l, want)
  local q, total, auction = 0, 0, nil
  for _, a in ipairs(l.asks) do
    if a.p > s.top or q >= want then break end
    if a.q > 0 then
      local n = l.commodity and min(a.q, want - q) or 1
      q, total, auction = q + n, total + n * a.p, a.auction
      if not l.commodity then break end -- objet non empilable : annonce par annonce
    end
  end
  return q, total, auction
end

-- ce qu'il faut acheter tout de suite pour cet objet : { id, q, unit, total, target, auction }, nil = rien ;
-- custom = quantité tapée dans l'alerte (l'affaire est toujours jugée sur la quantité conseillée)
function B.snipe(s, custom)
  local l, want = B.live[s.id], B.want(s)
  if not l or want <= 0 or not B.isOpen(s) or B.gone(s) then return nil end
  local q, total, auction = fill(s, l, want)
  if s.manual and not l.commodity then -- l'annonce cliquée, pas la moins chère
    q = 0
    for _, a in ipairs(l.asks) do if a.p == s.top and a.q > 0 then q, total, auction = 1, a.p, a.auction end end
  end
  if q == 0 or not s.order and not s.manual and s.target * BZ.AH_CUT * q - total < MIN_GAIN or not l.commodity and not auction then return nil end
  local advised = q
  if custom and l.commodity then q, total = fill(s, l, custom) end
  return { id = s.id, q = q, total = total, unit = total / q, target = s.target, top = s.top, why = s.why, signal = s,
           advised = advised, short = custom and l.commodity and q < custom, first = select(2, fill(s, l, 1)),
           commodity = l.commodity, auction = not l.commodity and auction or nil }
end

function B.isMuted(id, unit)
  local x = B.muted[id]
  return x and GetTime() - x.t < MUTE and unit > x.p * 0.95
end

-- bruit du bouchon de pêche ; à défaut, un autre son de pêche puis l'alerte de raid
function B.sound()
  local kit = SOUNDKIT or {}
  for _, n in pairs({ BZ.saved().bbSound or 3355, kit.FISHING_REEL_IN or 3407, kit.RAID_WARNING or 8959 }) do
    if PlaySound(n, "Master") then return end
  end
end

-- appelé à chaque prix lu : refait la liste des alertes. Une affaire partie disparaît, une meilleure est mise à jour ;
-- les nouvelles s'ajoutent à la fin (la plus rentable d'abord) sans remplacer celle qui est affichée.
function B.checkAlert()
  if B.buy then return end
  local old, known, list, fresh, seen = B.alert, {}, {}, {}, {}
  for _, a in ipairs(B.alerts or {}) do known[a.id] = a end
  local watch = { B.manual } -- l'annonce cliquée passe avant tout, même alertes coupées
  if BZ.saved().bbAlerts ~= false then for _, s in ipairs(B.signals) do watch[#watch + 1] = s end end
  do
    for _, s in ipairs(watch) do
      local a = (s.manual or s.week or s.order or not s.low or BZ.saved().bbAlerts == "all") and not seen[s.id] and B.snipe(s, B.custom[s.id])
      if s.manual and not a and B.live[s.id] then B.manual = nil end -- plus rien à ce prix
      if a and (s.manual or not B.isMuted(a.id, a.unit)) then
        seen[a.id] = true -- un objet des deux listes ne donne qu'une alerte
        a.gain = ((a.target or 0) * BZ.AH_CUT - a.unit) * a.q
        local k = known[a.id]
        if k then
          a.order = k.order
          a.better = a.first < k.first * 0.99 and GetTime() + 15 or k.better -- prix encore plus bas : signalé 15 s
          list[#list + 1] = a
        else
          fresh[#fresh + 1] = a
        end
      end
    end
  end
  for id in pairs(B.custom) do -- alerte terminée : la quantité tapée est oubliée
    if not seen[id] and B.live[id] then B.custom[id] = nil end
  end
  table.sort(fresh, function(a, b) if a.gain ~= b.gain then return a.gain > b.gain end return a.id < b.id end)
  for _, a in ipairs(fresh) do
    B.alertOrder = (B.alertOrder or 0) + 1
    a.order = B.alertOrder
    list[#list + 1] = a
  end
  table.sort(list, function(a, b) return a.order < b.order end)
  B.alerts, B.alert = list, nil
  local show = B.focus or old and old.id
  B.focus = nil
  for i, a in ipairs(list) do if a.id == show then B.alert, B.alertIdx = a, i end end
  if not B.alert and #list > 0 then -- celle affichée n'existe plus : on passe à la suivante
    B.alertIdx = max(1, min(B.alertIdx or 1, #list))
    B.alert = list[B.alertIdx]
  end
  if old and known[old.id] and (not B.alert or B.alert.id ~= old.id) and not B.isMuted(old.id, old.unit) then
    B.say(GREY .. "Affaire partie :|r " .. BZ.coloredName(old.id))
  end
  local ring = false
  for _, a in ipairs(fresh) do ring = ring or not a.signal.manual end
  if ring then
    B.sound()
    if FlashClientIcon then FlashClientIcon() end
  end
  local a = B.alert
  if a and not (old and old.id == a.id and old.total == a.total and old.q == a.q) then
    B.alertHold = GetTime() + 0.5 -- contenu nouveau : le bouton attend un instant, pour ne pas cliquer sans l'avoir vu
  end
  B.renderAlert()
end

-- alerte précédente / suivante (en boucle)
function B.navAlert(d)
  local n = #(B.alerts or {})
  if B.buy or n < 2 then return end
  B.alertIdx = ((B.alertIdx or 1) - 1 + d) % n + 1
  B.alert = B.alerts[B.alertIdx]
  B.alertHold = GetTime() + 0.3
  B.renderAlert()
end

function B.mute(a) B.muted[a.id], B.custom[a.id] = { p = a.unit, t = GetTime() }, nil end

-- quantité tapée dans l'alerte ; vide ou 0 = quantité conseillée
function B.setQty(text)
  local a, n = B.alert, tonumber(text)
  if B.buy or not a or not a.commodity then return end
  B.custom[a.id] = n and n >= 1 and floor(n) or nil
  B.checkAlert()
end

function B.ignore()
  if B.buy then
    if B.buy.state == "done" then return end
    if B.buy.commodity then AHC.CancelCommoditiesPurchase() end
    B.buy = nil
  end
  local a = B.alert
  if a and a.signal.manual then B.manual, B.custom[a.id] = nil, nil elseif a then B.mute(a) end
  B.alert = nil
  B.checkAlert()
end

-- clic sur « Acheter » (Blizzard exige un clic pour lancer un achat)
function B.buyClick()
  local a, b = B.alert, B.buy
  if b then
    if b.state == "ask" then B.confirmBuy() end
    return
  end
  if not a or GetTime() < (B.alertHold or 0) or B.age(a.id) > 40 or GetMoney() < a.total then return end
  B.pending = nil
  B.buy = { id = a.id, q = a.q, total = a.total, top = a.top, commodity = a.commodity, auction = a.auction, alert = a,
            t = GetTime(), state = a.commodity and "quote" or "sent", tracked = BZ.track.on }
  if a.commodity then AHC.StartCommoditiesPurchase(a.id, a.q) else AHC.PlaceBid(a.auction, a.total) end
  B.renderAlert()
end

function B.confirmBuy()
  local b = B.buy
  b.state, b.t, b.sent, b.tracked = "sent", GetTime(), true, BZ.track.on
  AHC.ConfirmCommoditiesPurchase(b.id, b.q)
  B.renderAlert()
end

-- fin d'un achat : text = ce qui s'affiche dans la page
function B.endBuy(ok, text)
  local b = B.buy
  if not b then return end
  B.buy, B.manual = nil, nil
  if ok then
    local o = B.fillOrder(b.id, b.q, b.total)
    B.custom[b.id] = nil
    if not (o and o.got < o.qty) then B.mute({ id = b.id, unit = b.total / b.q }) end -- ordre pas fini : on continue
    -- noté dans « Revente » (prix de revente minimum), sauf si le suivi allumé l'a déjà fait
    if not b.tracked then BZ.track.log(b.id, b.q, b.total) end
    text = format("%sAcheté :|r %d x %s pour %s", GREEN, b.q, BZ.coloredName(b.id), money(b.total))
      .. (o and format(" · ordre %s%d/%d|r", o.got >= o.qty and GREEN or "|cffffffff", o.got, o.qty) or "")
    B.buildSignals()
  elseif b.commodity and not b.sent then
    AHC.CancelCommoditiesPurchase()
  end
  B.live[b.id], B.low[b.id], B.tries[b.id], B.alert = nil, nil, nil, nil
  B.say(text)
  B.checkAlert()
  B.refresh()
end

function B.buyEvent(event, a, total)
  local b = B.buy
  if not b then return end
  if event == "COMMODITY_PRICE_UPDATED" then
    if b.state ~= "quote" or not total then return end
    local agreed = b.total
    b.total = total
    if total <= agreed then b.state = "ok"                    -- prix accepté au clic : confirmé dès que l'HV est prêt
    elseif total / b.q <= b.top then b.state = "ask"          -- un peu plus cher, encore sous le max : second clic
    else B.endBuy(false, RED .. "Trop tard : le prix est monté, rien d'acheté.|r") end
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
    B.endBuy(false, RED .. "Trop tard : déjà parti.|r")
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    if b.commodity and b.sent then B.endBuy(true) end
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    if b.commodity then B.endBuy(false, RED .. "Achat refusé : déjà parti ou prix changé.|r") end
  elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
    if a == b.auction then B.endBuy(true) end
  elseif event == "AUCTION_HOUSE_SHOW_ERROR" then
    B.endBuy(false, RED .. "Achat refusé par l'HV.|r")
  end
  if B.buy then B.renderAlert() end
end

-- suite automatique de l'achat (plusieurs fois par seconde)
function B.buyTick()
  local b = B.buy
  if b then
    if b.state == "ok" and ready() then B.confirmBuy()
    elseif b.state == "sent" and b.commodity and GetTime() - b.t > 3 then b.state = "ask"; b.slow = true -- pas de réponse : clic de secours
    elseif b.state == "quote" and GetTime() - b.t > 4 then -- demande de prix perdue (HV occupé) : on rend le bouton
      AHC.CancelCommoditiesPurchase()
      B.buy = nil
      B.say(AMBER .. "L'HV n'a pas répondu, rien d'acheté : reclique.|r")
    elseif GetTime() - b.t > 15 then
      B.endBuy(false, RED .. "Pas de confirmation : regarde ton courrier avant de racheter.|r")
    end
  end
  if B.alert or B.buy then B.renderAlert() end
end

-- icône d'objet : infobulle au survol, Alt+clic = fiche dans le terminal
function B.iconButton(parent, size)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(size, size)
  local edge = b:CreateTexture(nil, "BACKGROUND")
  edge:SetPoint("TOPLEFT", -1, 1)
  edge:SetPoint("BOTTOMRIGHT", 1, -1)
  edge:SetColorTexture(1, 0.63, 0.16, 0.7)
  b.tex = b:CreateTexture(nil, "ARTWORK")
  b.tex:SetAllPoints()
  b.tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  b:SetScript("OnEnter", function(self) if self.id then BZ.showItemTooltip(self, self.id) end end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnClick", function(self) BZ.altOpen(self.id) end)
  function b.set(id) b.id = id; b.tex:SetTexture(BZ.itemIcon(id)) end
  return b
end

function B.panel(parent, r, g, b, a, level)
  local t = parent:CreateTexture(nil, "BACKGROUND", nil, level or 2)
  t:SetColorTexture(r, g, b, a)
  return t
end

function B.createAlert()
  local w = CreateFrame("Frame", "BZTerminalSnipe", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  w:SetSize(370, 200)
  local pos = BZ.saved().bbAlertPos
  if pos then w:SetPoint(pos[1], UIParent, pos[1], pos[2], pos[3]) else w:SetPoint("TOP", 0, -140) end
  w:SetFrameStrata("DIALOG")
  w:SetClampedToScreen(true)
  w:SetMovable(true)
  w:EnableMouse(true)
  w:RegisterForDrag("LeftButton")
  w:SetScript("OnDragStart", function(self) self:StartMoving() end)
  w:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, _, x, y = self:GetPoint()
    BZ.saved().bbAlertPos = { p, x, y }
  end)
  if w.SetBackdrop then
    w:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    w:SetBackdropColor(0.03, 0.03, 0.03, 0.97)
    w:SetBackdropBorderColor(0.24, 0.86, 0.52, 1)
  end
  local head = B.panel(w, 0.24, 0.86, 0.52, 0.16)
  head:SetPoint("TOPLEFT", 4, -4)
  head:SetPoint("TOPRIGHT", -4, -4)
  head:SetHeight(22)
  local function line(font, width, justify, ...)
    local t = w:CreateFontString(nil, "OVERLAY", font)
    t:SetPoint(...)
    t:SetWidth(width)
    t:SetJustifyH(justify)
    t:SetWordWrap(false)
    return t
  end
  w.title = line("GameFontNormal", 190, "LEFT", "TOPLEFT", 12, -9)
  w.nextB = BZ.button(w, ">", 26, 20, function() B.navAlert(1) end)
  w.nextB:SetPoint("TOPRIGHT", -8, -5)
  w.more = line("GameFontHighlightSmall", 50, "CENTER", "TOPRIGHT", -38, -10)
  w.prevB = BZ.button(w, "<", 26, 20, function() B.navAlert(-1) end)
  w.prevB:SetPoint("TOPRIGHT", -92, -5)
  w.icon = B.iconButton(w, 40)
  w.icon:SetPoint("TOPLEFT", 13, -35)
  w.name = line("GameFontNormalLarge", 290, "LEFT", "TOPLEFT", 64, -35)
  w.qty = CreateFrame("EditBox", nil, w, "InputBoxTemplate")
  w.qty:SetSize(48, 20)
  w.qty:SetPoint("TOPLEFT", 70, -54)
  w.qty:SetAutoFocus(false)
  w.qty:SetNumeric(true)
  w.qty:SetMaxLetters(5)
  w.qty:SetScript("OnTextChanged", function(self, user) if user then B.setQty(self:GetText()) end end)
  w.qty:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  w.qty:SetScript("OnEscapePressed", function(self) B.setQty(""); self:ClearFocus() end)
  w.qty:SetScript("OnEditFocusLost", function() B.renderAlert() end)
  w.qty:SetScript("OnEnter", function(self)
    local a = B.alert
    if not a then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Quantité à acheter")
    GameTooltip:AddLine(format("Conseillé : %d. Disponible sous ton prix max : %d.", a.advised, (B.check(a.signal)) or 0), 1, 1, 1, true)
    GameTooltip:AddLine("Échap ou case vide : quantité conseillée.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  w.qty:SetScript("OnLeave", function() GameTooltip:Hide() end)
  w.price = line("GameFontHighlight", 232, "LEFT", "TOPLEFT", 124, -57)
  local sep = B.panel(w, 1, 1, 1, 0.12)
  sep:SetPoint("TOPLEFT", 12, -84)
  sep:SetSize(346, 1)
  w.target = line("GameFontHighlightSmall", 175, "LEFT", "TOPLEFT", 13, -95)
  w.gain = line("GameFontNormalLarge", 170, "RIGHT", "TOPRIGHT", -13, -91)
  w.why = line("GameFontDisableSmall", 344, "LEFT", "TOPLEFT", 13, -115)
  w.level = line("GameFontHighlightSmall", 344, "LEFT", "TOPLEFT", 13, -131)
  w.ok = BZ.button(w, "Acheter", 232, 32, B.buyClick)
  w.ok:SetPoint("BOTTOMLEFT", 12, 12)
  w.no = BZ.button(w, "Ignorer", 108, 32, B.ignore)
  w.no:SetPoint("BOTTOMRIGHT", -12, 12)
  w:Hide()
  B.popup = w
end

function B.renderAlert()
  local a, b = B.buy and B.buy.alert or B.alert, B.buy
  if not a then
    if B.popup then B.popup:Hide() end
    return
  end
  if not B.popup then B.createAlert() end
  local w = B.popup
  local total = b and b.total or a.total
  w.icon.set(a.id)
  w.title:SetText(GREEN .. (a.signal and a.signal.manual and "Bloodberg · achat|r" or a.signal and a.signal.order and "Bloodberg · ton ordre|r" or a.signal and a.signal.week and "Bloodberg · snipe semaine|r" or "Bloodberg · snipe jour|r"))
  w.name:SetText(BZ.coloredName(a.id))
  if w.shown ~= a.id then w.shown = a.id; w.qty:ClearFocus() end -- autre alerte : on ne garde pas la saisie en cours
  if not w.qty:HasFocus() and w.qty:GetText() ~= tostring(a.q) then w.qty:SetText(tostring(a.q)) end
  w.qty:SetEnabled(not b and a.commodity or false)
  w.price:SetText(format("x %s  %s=|r  %s%s|r", money(total / a.q), GREY, AMBER, money(total)))
  local gain = a.target and a.target * BZ.AH_CUT * a.q - total
  w.target:SetText(GREY .. (a.target and "Revente visée :|r " .. money(a.target) or "Revente : prix inconnu|r"))
  w.gain:SetText(gain and BZ.FL.signed(floor(gain)) .. " " .. BZ.FL.pct(gain, total) or "")
  w.why:SetText((a.better and a.better > GetTime() and GREEN .. "Encore moins cher !|r " or "") .. a.why)
  w.level:SetText(B.level(a.id, total / a.q))
  local n = #(B.alerts or {})
  w.more:SetText(n > 1 and format("%d / %d", B.alertIdx or 1, n) or "")
  for _, nb in ipairs({ w.prevB, w.nextB }) do
    nb:SetShown(n > 1)
    nb:SetEnabled(not b)
  end
  local label, on = format(a.short and "Acheter %d (tout le dispo)" or "Acheter %d", a.q), true
  if b then
    on = b.state == "ask"
    label = on and (b.slow and "Confirmer l'achat" or "Prix monté, confirmer ?") or "Achat en cours..."
  elseif GetMoney() < a.total then label, on = "Pas assez d'or", false
  elseif B.age(a.id) > 40 then label, on = "Vérification du prix...", false
  elseif GetTime() < (B.alertHold or 0) then on = false end
  w.no:SetText(a.signal and a.signal.manual and "Annuler" or "Ignorer")
  w.ok:SetText(label)
  w.ok:SetEnabled(on)
  w:Show()
end

-- ===================================================================== listes

local function plain(c) -- prix modifiable au clavier : 3po 50pa 12pc
  c = floor(c + 0.5)
  local g, s, cu = floor(c / 10000), floor(c % 10000 / 100), c % 100
  local t = {}
  if g > 0 then t[#t + 1] = g .. "po" end
  if s > 0 then t[#t + 1] = s .. "pa" end
  if cu > 0 or #t == 0 then t[#t + 1] = cu .. "pc" end
  return table.concat(t, " ")
end

function B.buildList()
  local out, good = {}, { 0, 0, 0 }
  local hour = date("*t").hour
  for _, b in ipairs(B.bags) do
    local l = B.live[b.id]
    b.plan = l and B.plan(b.id, b.count, l.asks, hour) or { kind = "load" }
    b.rank, b.value = KIND[b.plan.kind][1], (b.plan.price or 0) * b.count
  end
  for _, s in ipairs(B.signals) do
    s.n, s.best = B.check(s)
    s.hit = B.snipe(s)
    s.rank = s.hit and 1 or s.best and 2 or s.n == nil and 3 or 4 -- puis les plus proches de leur prix max
    s.value = s.best and s.top / s.best or 0
    if s.hit and (s.week or not s.low) then
      local k = s.order and 3 or s.week and 2 or 1
      good[k] = good[k] + 1
    end
  end
  local week, finding = B.view == "week", B.view == "orders" and #B.find >= 2
  if finding then
    out = B.search(B.find)
  elseif B.view == "sell" then
    for _, it in ipairs(B.bags) do out[#out + 1] = it end
  else
    for _, it in ipairs(B.signals) do if B.viewOf(it) == B.view then out[#out + 1] = it end end
  end
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.value ~= b.value then return a.value > b.value end
    return a.id < b.id
  end)
  if B.view == "orders" and not finding then -- ordres en cours, puis remplis
    local groups, closed = { {}, {} }, BZ.saved().bbClosed or {}
    for _, it in ipairs(out) do table.insert(groups[B.want(it) > 0 and 1 or 2], it) end
    out = {}
    for k, g in ipairs(groups) do
      if #g > 0 then
        out[#out + 1] = { header = k + 4, text = format("%s%s %s|r %s(%d)|r", AMBER, closed[k + 4] and "+" or "-",
                                                        k == 1 and "En cours" or "Remplis", GREY, #g), right = "" }
        if not closed[k + 4] then for _, it in ipairs(g) do out[#out + 1] = it end end
      end
    end
  elseif B.view ~= "sell" and not finding and #out > 0 then -- deux groupes repliables : réguliers puis 4/7, ou consommables puis composants
    local groups, closed = { {}, {} }, BZ.saved().bbClosed or {}
    for _, it in ipairs(out) do table.insert(groups[it.low and 2 or 1], it) end
    out = {}
    for k, g in ipairs(groups) do
      local hits, key = 0, week and k + 2 or k
      for _, it in ipairs(g) do if it.hit then hits = hits + 1 end end
      local quiet = BZ.saved().bbAlerts == false or not week and k == 2 and BZ.saved().bbAlerts ~= "all"
      out[#out + 1] = { header = key, text = format("%s%s %s|r %s(%d)%s|r", AMBER, closed[key] and "+" or "-",
                                                  week and (k == 1 and "Consommables" or "Composants (moins sûrs)")
                                                  or k == 1 and format("Réguliers : %d/7 et plus", MIN_WINS)
                                                  or format("Moins réguliers : %d/7", LOW_WINS),
                                                  GREY, #g, quiet and " · muet" or ""),
                        right = hits > 0 and format("%s%d à sniper|r", GREEN, hits) or "" }
      if not closed[key] then for _, it in ipairs(g) do out[#out + 1] = it end end
    end
  end
  B.list, B.good, B.goodWeek, B.goodOrders = out, good[1], good[2], good[3]
end

-- page où se trouve un objet surveillé
function B.viewOf(s) return s.order and "orders" or s.week and "week" or "signals" end

function B.item(id) for _, it in ipairs(B.list) do if it.id == id then return it end end end

function B.select(id)
  B.current, B.edited, B.confirm, B.bookOff = id, false, nil, 0
  B.refresh()
end

-- objet suivant conseillé à la vente (sans revenir sur ceux passés)
function B.next(skip)
  B.skipped = B.skipped or {}
  if skip and B.current then B.skipped[B.current] = true end
  for _, it in ipairs(B.list) do
    if it.id ~= B.current and it.plan and it.rank <= 2 and not B.skipped[it.id] then return B.select(it.id) end
  end
  B.select(nil)
  B.say("Plus rien de conseillé à vendre pour l'instant.")
end

-- ===================================================================== mise en vente

function B.say(text) if B.frame then B.frame.status:SetText(text or "") end end

function B.values()
  local f = B.frame
  return BZ.FL.parseMoney(f.price:GetText()), tonumber((f.qty:GetText() or ""):match("^%s*(%d+)%s*$"))
end

function B.commodity(b)
  return AHC.GetItemCommodityStatus(b.loc) == ((Enum.ItemCommodityStatus and Enum.ItemCommodityStatus.Commodity) or 2)
end

function B.deposit(b, qty)
  local dur = BZ.saved().bbDuration or 3
  local ok, d = pcall(function()
    if B.commodity(b) then return AHC.CalculateCommodityDeposit(b.id, dur, qty) end
    return AHC.CalculateItemDeposit(b.loc, dur, qty)
  end)
  return ok and d or 0
end

-- pourquoi la vente est impossible, nil si tout est prêt
function B.blocked(b, price, qty)
  if B.posting then return "Mise en vente..." end
  if not b or not C_Item.DoesItemExist(b.loc) then return "Objet introuvable" end
  if B.age(b.id) > FRESH then return "Lecture du prix..." end
  if GetTime() < (B.hold or 0) then return "Prix mis à jour..." end
  if not price or price < 1 then return "Prix illisible" end
  if not qty or qty < 1 then return "Quantité illisible" end
  if qty > min(b.count, AHC.GetAvailablePostCount(b.loc) or 0) then return "Pas assez d'unités" end
  if GetMoney() < B.deposit(b, qty) then return "Pas assez d'or (dépôt)" end
end

-- appelé uniquement par le clic sur le bouton (exigence de Blizzard)
function B.post()
  local b = B.current and B.bagOf(B.current)
  local price, qty = B.values()
  if B.blocked(b, price, qty) then return end
  if not ready() then -- une mise en vente envoyée maintenant serait perdue sans message
    B.say(AMBER .. "L'HV finissait une lecture : reclique.|r")
    return
  end
  local odd = B.suspicious(b.id, price, b.plan)
  local sig = b.id .. ":" .. price .. ":" .. qty
  if odd and B.confirm ~= sig then
    B.confirm = sig
    B.renderDetail()
    return
  end
  B.confirm = nil
  local dur = BZ.saved().bbDuration or 3
  B.posting = { id = b.id, price = price, qty = qty, t = GetTime() }
  local commodity = B.commodity(b)
  local need
  if commodity then need = AHC.PostCommodity(b.loc, dur, qty, price)
  else need = AHC.PostItem(b.loc, dur, qty, nil, price) end
  if need then -- l'HV demande sa propre confirmation : on lui passe la main
    local sf = commodity and AuctionHouseFrame.CommoditiesSellFrame or AuctionHouseFrame.ItemSellFrame
    if sf and sf.CachePendingPost then
      if commodity then sf:CachePendingPost(b.loc, dur, qty, price) else sf:CachePendingPost(b.loc, dur, qty, nil, price) end
    end
  end
  B.renderDetail()
end

function B.posted()
  local p = B.posting
  if not p then return end
  B.posting = nil
  B.live[p.id], B.tries[p.id] = nil, nil
  B.scanBags()
  B.buildList()
  if B.current == p.id then B.next() end
  B.say(format("%sEn vente :|r %d x %s à %s", GREEN, p.qty, BZ.coloredName(p.id), money(p.price)))
end

function B.failed(text)
  if not B.posting then return end
  B.posting = nil
  B.say(RED .. (text or "Mise en vente refusée par l'HV.") .. "|r")
  B.refresh()
end

-- page d'achat du jeu (ou d'Auctionator, qui s'y accroche)

function B.refresh()
  if not (B.frame and B.frame:IsShown()) then return end
  B.buildList()
  B.renderList()
  B.renderDetail()
end

function B.renderList()
  local f = B.frame
  B.offset = max(0, min(B.offset, #B.list - ROWS))
  for i, r in ipairs(f.rows) do
    local it = B.list[B.offset + i]
    r.id, r.header = it and it.id, it and it.header
    r.icon:SetShown(it and not it.header or false)
    if it and it.header then
      r.name:SetText(it.text)
      r.price:SetText("")
      r.right:SetText(it.right)
      r.sel:Hide()
      r:Show()
    elseif it then
      r.icon:SetTexture(BZ.itemIcon(it.id))
      r.name:SetText(BZ.coloredName(it.id) .. (it.count and GREY .. " x" .. it.count .. "|r" or ""))
      if it.plan then
        r.price:SetText(it.plan.price and money(it.plan.price) or "")
        r.right:SetText(KIND[it.plan.kind][2])
      elseif it.pick then
        r.price:SetText(it.best and money(it.best) or "")
        r.right:SetText(B.orders()[it.id] and AMBER .. "déjà un ordre|r" or GREY .. "choisir|r")
      elseif it.order and not it.hit then
        local o = B.orders()[it.id]
        r.price:SetText(it.best and money(it.best) or "")
        r.right:SetText(o.got >= o.qty and GREEN .. "rempli|r" or format("%d/%d %s%s|r", o.got, o.qty, GREY,
                        it.n == nil and "..." or it.best and format("%+d %%", ceil((it.best / it.top - 1) * 100)) or "absent"))
      else
        r.price:SetText(it.best and money(it.best) or "")
        r.right:SetText(it.n == nil and GREY .. "lecture...|r" or it.hit and format("%s%s à sniper|r", GREEN, BZ.HIST.short(it.hit.q))
                        or B.want(it) <= 0 and AMBER .. "lot complet|r"
                        or it.best and it.best <= it.top and not B.isOpen(it) and AMBER .. "attends samedi|r"
                        or it.n > 0 and GREY .. "gain trop petit|r"
                        or GREY .. (it.best and format("%+d %% du max|r", ceil((it.best / it.top - 1) * 100)) or "pas en vente|r"))
      end
      r.sel:SetShown(it.id == B.current)
      r:Show()
    else
      r:Hide()
    end
  end
  f.hPrice:SetText(B.view == "sell" and "Prix conseillé" or "Moins cher")
  f.hRight:SetText(B.view == "sell" and "Conseil" or "État")
  f.empty:SetShown(#B.list == 0)
  f.empty:SetText(B.view == "orders" and (#B.find >= 2 and "Aucun objet trouvé (armes et armures exclues)."
                    or "Aucun ordre.\nTape le nom d'un objet juste au-dessus, choisis ton prix max et ta quantité :\n"
                    .. "l'alerte sonne dès qu'une annonce passe dessous.")
                  or B.view == "sell" and "Aucun objet suivi dans tes sacs.\nIci : seulement tes achats suivis dans « Revente »."
                  or "Aucun objet assez régulier en ce moment.")
  f.bSell:SetEnabled(B.view ~= "sell")
  f.bSignals:SetEnabled(B.view ~= "signals")
  f.bSignals:SetText(B.good > 0 and format("Snipe jour (%d)", B.good) or "Snipe jour")
  f.bWeek:SetEnabled(B.view ~= "week")
  f.bWeek:SetText(B.goodWeek > 0 and format("Snipe semaine (%d)", B.goodWeek) or "Snipe semaine")
  f.bOrders:SetEnabled(B.view ~= "orders")
  f.bOrders:SetText(B.goodOrders > 0 and format("Ordres (%d)", B.goodOrders) or "Ordres")
  f.hItem:SetShown(B.view ~= "orders")
  f.oFind:SetShown(B.view == "orders")
  f.oHint:SetShown(B.view == "orders" and B.find == "" and not f.oFind:HasFocus())
  f.bAlerts:SetText(BZ.saved().bbAlerts == false and "Alertes : OFF" or GREEN .. (BZ.saved().bbAlerts == "all" and "Alertes : 4/7+|r" or "Alertes : 5/7+|r"))
  local h = BZ.getHouse()
  local old, waiting, shown, gold = 0, false, 0, 0
  for _, it in ipairs(B.signals) do
    local lo = B.low[it.id]
    if B.viewOf(it) == B.view then shown = shown + 1 end
    if it.order then gold = gold + max(0, B.want(it)) * it.top end
    if not B.watched(it) then lo = nil
    elseif lo then old = max(old, GetTime() - lo.t) else waiting = true end
  end
  local tour = waiting and "premier tour" or format("tour %d s", ceil(old))
  local seen = h and "relevé " .. BZ.ageText(h.ts) or "pas de relevé"
  f.info:SetText(GREY .. (B.view == "orders" and format("%d ordre%s · max %d po · %s", shown, shown > 1 and "s" or "", ceil(gold / 10000), tour)
                          or B.view == "sell" and "Prix en direct · " .. seen
                          or format("%d objets · %s · %s", shown, tour, seen)) .. "|r")
end

-- annonces de l'objet choisi, de la moins chère à la plus chère ; un clic sur une ligne prépare l'achat
function B.renderBook(l, top, best)
  local f, asks = B.frame, l and l.asks or {}
  B.bookOff = max(0, min(B.bookOff or 0, #asks - BOOK))
  f.book:SetText(#asks > 0 and "" or not l and best and money(best)
                 or GREY .. (l and "Aucune annonce." or "Lecture en cours...") .. "|r")
  for i, r in ipairs(f.bookRows) do
    local a = asks[B.bookOff + i]
    r.ask = a
    r:SetShown(a and true or false)
    if a then
      r.price:SetText(money(a.p))
      r.qty:SetText(format("%sx %s|r%s", top and a.p <= top and GREEN or GREY, BZ.HIST.short(a.q + a.mine),
                           a.mine > 0 and AMBER .. " (à toi)|r" or ""))
    end
  end
  local more = #asks > BOOK
  f.bookBar:SetShown(more)
  if more then
    local h = BOOK * 12
    local size = max(8, h * BOOK / #asks)
    f.bookBar:SetHeight(size)
    f.bookBar:ClearAllPoints()
    f.bookBar:SetPoint("TOPRIGHT", f.bookHost, "TOPRIGHT", 0, -(h - size) * B.bookOff / (#asks - BOOK))
  end
end

-- unités des autres jusqu'à ce prix compris, et leur coût
function B.upTo(asks, price)
  local q, total = 0, 0
  for _, a in ipairs(asks) do
    if a.p > price then break end
    q, total = q + a.q, total + a.q * a.p
  end
  return q, total
end

-- clic sur une annonce : la fenêtre d'achat s'ouvre, la quantité reste modifiable et rien n'est acheté sans « Acheter ».
-- Objets empilables : l'HV sert toujours les moins chers d'abord, donc tout jusqu'à ce prix. Sinon : cette annonce-là.
function B.buyLine(ask)
  local id = B.current
  local l = id and B.live[id]
  if not (l and ask) or B.buy or B.view == "sell" then return end
  if ask.q <= 0 then return B.say(AMBER .. "Cette annonce est à toi.|r") end
  local q = l.commodity and min(99999, (B.upTo(l.asks, ask.p))) or 1
  B.custom[id] = nil
  B.manual = { id = id, manual = true, top = ask.p, target = B.resale(id), qty = q,
               why = l.commodity and format("Tout ce qui est à %s ou moins. Change la quantité si besoin.", money(ask.p))
                     or "Cette annonce seulement." }
  B.focus = id
  B.checkAlert()
end

-- courbe de l'objet choisi ; redessinée seulement si l'objet, la période ou les données changent
function B.renderChart()
  local f, h, id = B.frame, BZ.getHouse(), B.current
  local show = B.view ~= "sell" and id and h and true or false
  f.chart.wrap:SetShown(show)
  local days = BZ.saved().bbDays or 7
  for _, b in ipairs(f.periods) do
    b:SetShown(show)
    b:SetEnabled(b.days ~= days)
  end
  if not show then return end
  local key = id .. ":" .. days .. ":" .. h.ts
  if f.chart.key == key then return end
  f.chart.key = key
  if f.chart.id ~= id then f.chart.id, f.chart.pts = id, BZ.parseHistory(h, id) end
  BZ.renderChart(f.chart, f.chart.pts, days, BZ.bandSigma(BZ.entry(id) or {}))
end

function B.renderDetail()
  local f, id = B.frame, B.current
  local it = id and B.item(id)
  local ordering = B.view == "orders"
  if ordering and id and (not it or it.pick) then it = { id = id, draft = true, n = B.live[id] and 0 } end
  for _, w in ipairs(f.orderOnly) do w:SetShown(it and ordering or false) end
  for _, w in ipairs(f.sellOnly) do w:SetShown(it and B.view == "sell" or false) end
  f.toOrder:SetShown(it and B.view ~= "sell" and not ordering or false)
  f.start:SetShown(not it and B.view == "sell" and #B.list > 0)
  for _, w in ipairs(f.itemOnly) do w:SetShown(it and true or false) end
  B.renderChart()
  if not it then
    f.name:SetText("")
    f.verdict:SetText("")
    f.why:SetText(B.view == "sell" and "Clique un objet à gauche, ou « Commencer » pour enchaîner les ventes conseillées."
                  or ordering and "Un ordre : tu fixes l'objet, le prix max et la quantité, il reste en place jusqu'à être rempli. L'alerte sonne "
                  .. "quand une annonce passe dessous, et tu valides d'un clic. Il faut garder cet onglet ouvert."
                  or B.view == "week" and "En test (2-3 semaines de recul) : creux du samedi, revente lundi à mercredi, jamais jeudi-vendredi. "
                  .. "Vendredi, n'achète pas encore : ça continue en général de baisser. Alertes le samedi seulement."
                  or "Laisse cet onglet ouvert : tout est relu en boucle, et une alerte sonne dès qu'il y a une affaire.")
    f.facts:SetText("")
    B.renderBook({ asks = {} })
    f.book:SetText("")
    return
  end
  f.icon.set(id)
  f.name:SetText(BZ.coloredName(id))
  local l, e = B.live[id], BZ.entry(id) or {}
  B.renderBook(l, it.top, it.best)
  local facts = { "Prix habituel : " .. money(e[6]), "Ventes par jour : " .. (e[8] and BZ.HIST.short(e[8] / 10) or GREY .. "inconnu|r") }
  if ordering then return B.renderOrder(it, facts) end
  if B.view ~= "sell" then
    f.why:SetText(it.why)
    f.verdict:SetText(it.n == nil and GREY .. "lecture...|r" or it.hit and format("%s%d à sniper|r", GREEN, it.hit.q)
                      or B.want(it) <= 0 and AMBER .. "Lot complet : revends d'abord|r"
                      or not B.isOpen(it) and AMBER .. "Attends samedi pour acheter|r"
                      or GREY .. (it.n > 0 and "Gain trop petit pour se déranger" or it.best and "Trop cher pour l'instant" or "Pas en vente") .. "|r")
    facts[#facts + 1] = "Acheter au plus à : " .. GREEN .. money(it.top) .. "|r"
    facts[#facts + 1] = "Revente visée : " .. money(it.target)
    if it.best then facts[#facts + 1] = (B.level(id, it.best):gsub("habituel ", "")) end
    facts[#facts + 1] = format("Lot conseillé : %d  %s(en stock : %d)|r", it.qty, GREY, it.qty - B.want(it))
    f.facts:SetText(table.concat(facts, "\n"))
    return
  end
  local p = it.plan
  if p.breakEven then facts[#facts + 1] = "Sans perte dès : " .. money(p.breakEven) end
  if (p.mine or 0) > 0 then facts[#facts + 1] = "Déjà en vente : " .. p.mine end
  f.facts:SetText(table.concat(facts, "\n"))
  f.verdict:SetText(KIND[p.kind][2])
  f.why:SetText(p.why or "")
  if not B.edited then
    local a, b = p.price and plain(p.price) or "", tostring(p.qty or it.count)
    -- le prix vient de changer tout seul : le bouton se bloque un instant, pour ne pas cliquer sur un prix non vu
    if B.shown == id and f.price:GetText() ~= a then B.hold = GetTime() + 0.7 end
    B.shown = id
    if f.price:GetText() ~= a then f.price:SetText(a) end
    if f.qty:GetText() ~= b then f.qty:SetText(b) end
  end
  B.renderPost(it)
end

-- fiche d'un ordre (existant ou à créer) : chances d'atteindre le prix tapé, gain à la revente
function B.renderOrder(it, facts)
  local f, id = B.frame, it.id
  local o = B.orders()[id]
  local e = BZ.entry(id) or {}
  if not B.edited then
    local top = o and o.top or B.suggest(id)
    local daily = e[8] and e[8] / 10 or 0
    local a = top and plain(top) or ""
    local b = tostring(o and o.qty or max(1, min(MAX_LOT, floor(daily * ORDER_SHARE))))
    if f.oPrice:GetText() ~= a then f.oPrice:SetText(a) end
    if f.oQty:GetText() ~= b then f.oQty:SetText(b) end
  end
  local top, qty = B.orderInput()
  local target, active = B.resale(id), o and o.got < o.qty
  f.verdict:SetText(not o and GREY .. "Pas encore d'ordre : prix proposé ci-dessous|r"
                    or not active and GREEN .. "Rempli|r"
                    or it.hit and format("%s%d à acheter maintenant|r", GREEN, it.hit.q)
                    or format("En cours : %d/%d", o.got, o.qty))
  if top then
    local hit, days, last, low = B.odds(id, top)
    local chance = days == 0 and GREY .. "Pas d'historique pour juger ce prix.|r"
      or hit == 0 and format("%sJamais vu à ce prix en %d jours|r (au plus bas : %s).", RED, days, money(low))
      or format("%sVu à ce prix %d jour%s sur %d|r, dernière fois le %s.", hit * 2 >= days and GREEN or AMBER, hit, hit > 1 and "s" or "",
                days, date("%d/%m à %Hh", last))
    local gain = target and (target * BZ.AH_CUT / top - 1) * 100
    f.why:SetText(chance .. (gain and format("\nRevendu vers %s : %s%+.0f %% net|r.", money(target), gain > 0 and GREEN or RED, gain) or ""))
  else
    f.why:SetText(AMBER .. "Écris un prix, par exemple 1po 30pa.|r")
  end
  if top and qty then facts[#facts + 1] = "Coût au plus : " .. money(top * qty) end
  if o then
    facts[#facts + 1] = format("Acheté : %d/%d%s", o.got, o.qty, o.got > 0 and "  " .. GREY .. "moy.|r " .. money(o.cost / o.got) or "")
  end
  f.facts:SetText(table.concat(facts, "\n"))
  f.oPlace:SetText(not o and "Placer" or active and "Modifier" or "Relancer")
  f.oPlace:SetEnabled(top and qty and not (active and top == o.top and qty == o.qty) or false)
  f.oRemove:SetEnabled(o and true or false)
end

-- total, dépôt et état du bouton (rappelé plusieurs fois par seconde)
function B.renderPost(b)
  local f = B.frame
  local price, qty = B.values()
  f.duration:SetText(format("Durée : %d h", HOURS[BZ.saved().bbDuration or 3]))
  if price and qty and C_Item.DoesItemExist(b.loc) then
    local got, own = price * qty * BZ.AH_CUT, BZ.FL.of(b.id)
    local paid = own and BZ.FL.avg(own) * qty
    f.total:SetText(format("Total : %s%s\n%s5 %% de taxe déduits · dépôt|r %s", money(got),
                           paid and "  ->  " .. BZ.FL.signed(floor(got - paid + 0.5)) .. " " .. BZ.FL.pct(got - paid, paid) .. GREY .. " profit|r" or "",
                           GREY, money(B.deposit(b, qty))))
  else
    f.total:SetText("")
  end
  local no = B.blocked(b, price, qty)
  f.post:SetEnabled(not no)
  local odd = not no and B.suspicious(b.id, price, b.plan)
  f.post:SetText(no or odd and B.confirm == b.id .. ":" .. price .. ":" .. qty and "Prix " .. odd .. ", confirmer ?" or "Mettre en vente")
end

function B.setView(v)
  B.view, B.offset, B.find = v, 0, ""
  B.frame.oFind:SetText("")
  B.frame.oFind:ClearFocus()
  B.scanBags()
  B.say("")
  B.select(nil)
end

-- prix en trois cases (or, argent, cuivre) suivies de l'icône de la pièce. Se lit et s'écrit comme une case normale :
-- GetText rend « 3po 50pa » (vide si rien n'est saisi), SetText accepte la même chose.
function B.coinBox(parent, onEdit)
  local w, x = CreateFrame("Frame", nil, parent), 0
  w:SetSize(152, 22)
  w.boxes = {}
  for i, c in ipairs({ { "Gold", 50, 5, 10000 }, { "Silver", 22, 2, 100 }, { "Copper", 22, 2, 1 } }) do
    local e = CreateFrame("EditBox", nil, w, "InputBoxTemplate")
    e:SetSize(c[2], 22)
    e:SetPoint("LEFT", x, 0)
    e:SetAutoFocus(false)
    e:SetNumeric(true)
    e:SetMaxLetters(c[3])
    e.unit = c[4]
    e:SetScript("OnTextChanged", function(_, user) if user then onEdit() end end)
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    e:SetScript("OnTabPressed", function() w.boxes[i % 3 + 1]:SetFocus() end)
    local icon = w:CreateTexture(nil, "ARTWORK")
    icon:SetSize(13, 13)
    icon:SetPoint("LEFT", x + c[2] + 1, 0)
    icon:SetTexture("Interface\\MoneyFrame\\UI-" .. c[1] .. "Icon")
    w.boxes[i] = e
    x = x + c[2] + 20
  end
  function w:GetText()
    local total = 0
    for _, e in ipairs(w.boxes) do total = total + (tonumber(e:GetText()) or 0) * e.unit end
    return total > 0 and plain(total) or ""
  end
  function w:SetText(str)
    local c = BZ.FL.parseMoney(str)
    for _, e in ipairs(w.boxes) do
      local v = c and floor(c / e.unit)
      if c then c = c % e.unit end
      e:SetText(v and (e.unit < 10000 or v > 0) and tostring(v) or "")
    end
  end
  return w
end

function B.create()
  local f = CreateFrame("Frame", "BZTerminalBloodberg", AuctionHouseFrame)
  f:SetPoint("TOPLEFT", 4, 0)
  f:SetPoint("BOTTOMRIGHT", -4, 27)
  f:Hide()
  f.bloodberg = B
  B.frame = f
  local function text(font, w, h, ...)
    local t = f:CreateFontString(nil, "OVERLAY", font)
    t:SetPoint(...)
    t:SetWidth(w)
    if h then t:SetHeight(h) end
    t:SetJustifyH("LEFT")
    t:SetJustifyV("TOP")
    return t
  end
  local function box(w, ...)
    local e = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    e:SetSize(w, 22)
    e:SetPoint(...)
    e:SetAutoFocus(false)
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    e:SetScript("OnTextChanged", function(_, user) if user then B.edited, B.confirm = true, nil end end)
    return e
  end
  local left = B.panel(f, 0.03, 0.03, 0.03, 0.9)
  left:SetPoint("TOPLEFT", 6, -62)
  left:SetPoint("BOTTOMLEFT", 6, 4)
  left:SetWidth(418)
  local right = B.panel(f, 0.05, 0.05, 0.05, 0.9)
  right:SetPoint("TOPLEFT", 428, -62)
  right:SetPoint("BOTTOMRIGHT", -6, 4)
  local top = B.panel(f, 1, 0.63, 0.16, 0.14, 3)
  top:SetPoint("TOPLEFT", 6, -62)
  top:SetSize(418, 20)

  f.bSell = BZ.button(f, "Vendre", 64, 22, function() B.setView("sell") end)
  f.bSignals = BZ.button(f, "Snipe jour", 108, 22, function() B.setView("signals") end)
  f.bWeek = BZ.button(f, "Snipe semaine", 136, 22, function() B.setView("week") end)
  f.bOrders = BZ.button(f, "Ordres", 84, 22, function() B.setView("orders") end)
  f.bOrders:SetPoint("LEFT", f.bWeek, "RIGHT", 4, 0)
  f.bWeek:SetPoint("LEFT", f.bSignals, "RIGHT", 4, 0)
  f.bSignals:SetPoint("TOPLEFT", 70, -32)
  f.bSell:SetPoint("LEFT", f.bOrders, "RIGHT", 4, 0)
  f.bAlerts = BZ.button(f, "", 108, 22, function()
    local sv = BZ.saved()
    -- allumées par défaut pour les réguliers ; ensuite : OFF, puis les deux listes
    if sv.bbAlerts == false then sv.bbAlerts = "all" elseif sv.bbAlerts == "all" then sv.bbAlerts = true else sv.bbAlerts = false end
    B.muted = {}
    if sv.bbAlerts then B.sound() end
    B.refresh()
    B.checkAlert()
  end)
  f.bAlerts:SetPoint("LEFT", f.bSell, "RIGHT", 4, 0)
  f.bAlerts:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Alertes snipe")
    GameTooltip:AddLine("Tant que l'onglet Bloodberg est ouvert, les objets de la liste sont relus en boucle. Dès que l'un passe "
      .. "sous son prix max : bruit de pêche et fenêtre d'achat.", 1, 1, 1, true)
    GameTooltip:AddLine(format("Objets de l'onglet Trading, %d unités au plus par objet. Clic pour changer : %d/7 et plus, OFF, ou %d/7 et plus.",
                               MAX_LOT, MIN_WINS, LOW_WINS), 1, 1, 1, true)
    GameTooltip:AddLine("Snipe semaine : alertes le samedi seulement. Tes ordres sonnent toujours, sauf sur OFF.", 1, 1, 1, true)
    local get = (C_CVar and C_CVar.GetCVar) or GetCVar
    if get and get("Sound_EnableSoundWhenGameIsInBG") == "0" then
      GameTooltip:AddLine(RED .. "Le son est coupé quand WoW est en arrière-plan : active « Son en arrière-plan » dans Options > Audio.|r", 1, 1, 1, true)
    end
    GameTooltip:Show()
  end)
  f.bAlerts:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.info = text("GameFontHighlightSmall", 200, nil, "LEFT", f.bAlerts, "RIGHT", 8, 0)

  -- liste
  local list = CreateFrame("Frame", nil, f)
  list:SetPoint("TOPLEFT", 10, -85)
  f.hItem = text("GameFontNormalSmall", 120, nil, "TOPLEFT", 38, -67)
  f.hItem:SetText("Objet")
  -- page Ordres : recherche d'un objet, à la place du titre de colonne
  f.oFind = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
  f.oFind:SetSize(170, 18)
  f.oFind:SetPoint("TOPLEFT", 18, -63)
  f.oFind:SetAutoFocus(false)
  f.oFind:SetScript("OnEscapePressed", function(self) self:SetText(""); B.find = ""; self:ClearFocus(); B.refresh() end)
  f.oFind:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  f.oFind:SetScript("OnEditFocusGained", function() f.oHint:Hide() end)
  f.oFind:SetScript("OnEditFocusLost", function() B.renderList() end)
  f.oFind:SetScript("OnTextChanged", function(self, user)
    if not user then return end
    B.find, B.offset = (self:GetText() or ""):match("^%s*(.-)%s*$"), 0
    B.refresh()
  end)
  f.oHint = f.oFind:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall") -- dans la case, sinon elle le cache
  f.oHint:SetPoint("LEFT", 2, 0)
  f.oHint:SetText("Nouvel ordre : nom de l'objet")
  f.hPrice = text("GameFontNormalSmall", 110, nil, "TOPRIGHT", f, "TOPLEFT", 306, -67)
  f.hPrice:SetJustifyH("RIGHT")
  f.hRight = text("GameFontNormalSmall", 108, nil, "TOPRIGHT", f, "TOPLEFT", 418, -67)
  f.hRight:SetJustifyH("RIGHT")
  list:SetSize(410, ROWS * ROW_H)
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, d) B.offset = B.offset - d * 3; B.renderList() end)
  f.rows = {}
  for i = 1, ROWS do
    local r = CreateFrame("Button", nil, list)
    r:SetSize(410, ROW_H)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
    if i % 2 == 0 then B.panel(r, 1, 1, 1, 0.03):SetAllPoints() end
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    r.sel = r:CreateTexture(nil, "BACKGROUND", nil, 3)
    r.sel:SetAllPoints()
    r.sel:SetColorTexture(1, 0.63, 0.16, 0.2)
    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(20, 20)
    r.icon:SetPoint("LEFT", 2, 0)
    r.right = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.right:SetPoint("RIGHT", -4, 0)
    r.right:SetWidth(108)
    r.right:SetJustifyH("RIGHT")
    r.right:SetWordWrap(false)
    r.price = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.price:SetPoint("RIGHT", -116, 0)
    r.price:SetJustifyH("RIGHT")
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    r.name:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
    r.name:SetPoint("RIGHT", r.price, "LEFT", -6, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    r:SetScript("OnClick", function(self)
      if self.header then -- replie / déplie le groupe
        local sv = BZ.saved()
        sv.bbClosed = sv.bbClosed or {}
        sv.bbClosed[self.header] = not sv.bbClosed[self.header] or nil
        B.refresh()
      end
      if not self.id then return end
      if IsAltKeyDown() then BZ.altOpen(self.id) return end
      if B.view == "orders" and B.find ~= "" then -- objet trouvé : retour à la liste des ordres, sa fiche ouverte
        B.find = ""
        f.oFind:SetText("")
        f.oFind:ClearFocus()
      end
      B.select(self.id)
    end)
    r:SetScript("OnEnter", function(self) if self.id then BZ.showItemTooltip(self, self.id) end end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.rows[i] = r
  end
  f.empty = text("GameFontDisable", 380, nil, "TOP", list, "TOP", 0, -40)
  f.empty:SetJustifyH("CENTER")

  -- fiche de l'objet choisi
  local X, W = 440, 334
  f.icon = B.iconButton(f, 38)
  f.icon:SetPoint("TOPLEFT", X + 1, -73)
  f.name = text("GameFontNormalLarge", W - 50, 18, "TOPLEFT", X + 50, -74)
  f.name:SetWordWrap(false)
  f.verdict = text("GameFontHighlight", W - 50, 16, "TOPLEFT", X + 50, -95)
  f.why = text("GameFontHighlightSmall", W, 40, "TOPLEFT", X, -120)
  local function rule(y)
    local t = B.panel(f, 1, 1, 1, 0.12, 4)
    t:SetPoint("TOPLEFT", X, y)
    t:SetSize(W, 1)
    return t
  end
  local r1 = rule(-163)
  local h1 = text("GameFontNormalSmall", 150, nil, "TOPLEFT", X + 152, -169)
  h1:SetText("Repères")
  local h2 = text("GameFontNormalSmall", 150, nil, "TOPLEFT", X, -169)
  h2:SetText("En vente maintenant")
  f.facts = text("GameFontHighlightSmall", 184, 98, "TOPLEFT", X + 152, -184)
  f.book = text("GameFontHighlightSmall", 140, 60, "TOPLEFT", X, -184)
  f.bookHost = CreateFrame("Frame", nil, f)
  f.bookHost:SetSize(144, BOOK * 12)
  f.bookHost:SetPoint("TOPLEFT", X, -183)
  f.bookHost:EnableMouseWheel(true)
  f.bookHost:SetScript("OnMouseWheel", function(_, d)
    B.bookOff = (B.bookOff or 0) - d * 3
    B.renderDetail()
  end)
  f.bookBar = B.panel(f.bookHost, 1, 0.63, 0.16, 0.6, 4)
  f.bookBar:SetSize(3, 10)
  f.bookRows = {}
  for i = 1, BOOK do
    local r = CreateFrame("Button", nil, f.bookHost)
    r:SetSize(138, 12)
    r:SetPoint("TOPLEFT", 0, -(i - 1) * 12)
    local hl = r:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.63, 0.16, 0.25)
    r.price = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.price:SetPoint("LEFT", 0, 0)
    r.qty = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.qty:SetPoint("RIGHT", -2, 0)
    r:SetScript("OnClick", function(self) B.buyLine(self.ask) end)
    r:SetScript("OnEnter", function(self)
      local a, l = self.ask, B.current and B.live[B.current]
      if not (a and l) or B.view == "sell" then return end
      GameTooltip:SetOwner(self, "ANCHOR_LEFT")
      GameTooltip:AddLine(a.q <= 0 and "Ton annonce" or "Cliquer pour acheter")
      if l.commodity and a.q > 0 then
        local q, total = B.upTo(l.asks, a.p)
        GameTooltip:AddDoubleLine(format("%d unités jusqu'à ce prix", q), money(total), 1, 1, 1, 1, 1, 1)
        GameTooltip:AddLine("L'HV sert toujours les moins chers d'abord. Quantité modifiable avant de valider.", 0.6, 0.6, 0.6, true)
      end
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.bookRows[i] = r
  end
  local r2 = rule(-286)
  f.itemOnly = { f.icon, r1, r2, h1, h2 }
  f.start = BZ.button(f, "Commencer", 160, 26, function() B.skipped = nil; B.say(""); B.next() end)
  f.start:SetPoint("TOPLEFT", X, -160)
  f.toOrder = BZ.button(f, "Créer un ordre", 150, 22, function() if B.current then B.openOrder(B.current) end end)
  f.toOrder:SetPoint("TOPLEFT", X, -260) -- au-dessus de la ligne

  -- saisie d'un ordre, à la même place
  local function typed(_, user) if user then B.edited, B.confirm = true, nil; B.renderDetail() end end
  local op = text("GameFontNormalSmall", 26, nil, "TOPLEFT", X, -263)
  op:SetText("Max")
  f.oPrice = box(100, "TOPLEFT", X + 32, -258)
  f.oPrice:SetScript("OnTextChanged", typed)
  local oq = text("GameFontNormalSmall", 24, nil, "TOPLEFT", X + 140, -263)
  oq:SetText("Qté")
  f.oQty = box(44, "TOPLEFT", X + 170, -258)
  f.oQty:SetMaxLetters(5)
  f.oQty:SetScript("OnTextChanged", typed)
  f.oPlace = BZ.button(f, "Placer", 84, 22, B.placeOrder)
  f.oPlace:SetPoint("TOPLEFT", X + 222, -258)
  f.oRemove = BZ.button(f, "X", 24, 22, B.removeOrder)
  f.oRemove:SetPoint("LEFT", f.oPlace, "RIGHT", 4, 0)
  f.oRemove:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Supprimer cet ordre")
    GameTooltip:Show()
  end)
  f.oRemove:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.orderOnly = { op, oq, f.oPrice, f.oQty, f.oPlace, f.oRemove }

  local lp = text("GameFontNormalSmall", 100, nil, "TOPLEFT", X, -294)
  lp:SetText("Prix par unité")
  f.price = B.coinBox(f, function() B.edited, B.confirm = true, nil end)
  f.price:SetPoint("TOPLEFT", X + 6, -308)
  local lq = text("GameFontNormalSmall", 66, nil, "TOPLEFT", X + 164, -294)
  lq:SetText("Quantité")
  f.qty = box(52, "TOPLEFT", X + 170, -308)
  f.duration = BZ.button(f, "", 100, 22, function()
    local s = BZ.saved()
    s.bbDuration = (s.bbDuration or 3) % 3 + 1
    B.renderDetail()
  end)
  f.duration:SetPoint("TOPLEFT", X + 234, -308)
  f.total = text("GameFontHighlightSmall", W, 32, "TOPLEFT", X, -339)
  f.post = BZ.button(f, "Mettre en vente", 226, 30, B.post)
  f.post:SetPoint("TOPLEFT", X, -376)
  f.skip = BZ.button(f, "Passer", 100, 30, function() B.next(true) end)
  f.skip:SetPoint("LEFT", f.post, "RIGHT", 6, 0)
  f.reset = BZ.button(f, "Prix conseillé", 110, 20, function() B.edited, B.confirm = false, nil; B.renderDetail() end)
  f.reset:SetPoint("TOPLEFT", X, -412)
  f.sellOnly = { lp, lq, f.price, f.qty, f.duration, f.total, f.post, f.skip, f.reset }
  f.status = text("GameFontHighlightSmall", 400, 26, "TOPLEFT", 12, -476) -- sous la liste
  -- courbe du prix (la même que dans la fiche du terminal), en bas de la fiche du Snipe
  f.periods = {}
  for i, pd in ipairs(CHART_DAYS) do
    local b = BZ.button(f, pd[2], 50, 20, function() BZ.saved().bbDays = pd[1]; B.renderChart() end)
    b:SetPoint("TOPLEFT", X + (i - 1) * 54, -293)
    b.days = pd[1]
    f.periods[i] = b
  end
  local host = CreateFrame("Frame", nil, f)
  host:SetAllPoints()
  f.chart = BZ.createChart(host, W - 62, 152)
  f.chart.frame:SetPoint("TOPLEFT", X + 60, -334)
  f.chart.legend:SetAlpha(0) -- pas la place : mêmes couleurs que dans le terminal
  f.chart.info:SetWidth(W)

  local acc, tick = 0, 0
  f:SetScript("OnUpdate", function(_, dt)
    acc, tick = acc + dt, tick + dt
    if acc < 0.2 then return end
    acc = 0
    if B.posting and GetTime() - B.posting.t > 15 then B.failed("Pas de réponse de l'HV : vérifie tes enchères avant de recommencer.") end
    B.buyTick()
    B.query()
    if tick > 60 then tick = 0; B.buildSignals(); B.refresh() end
    local b = B.view == "sell" and B.current and B.bagOf(B.current)
    if b then B.renderPost(b) end
  end)
  f:SetScript("OnShow", function()
    B.pending, B.posting, B.current, B.skipped = nil, nil, nil, nil
    B.say("")
    B.scanBags()
    B.buildSignals()
    B.refresh()
  end)
  f:SetScript("OnHide", function() -- plus de relecture : une alerte ne serait plus à jour
    B.pending, B.alert, B.alerts, B.manual = nil, nil, nil, nil
    if B.buy and not B.buy.sent and B.buy.commodity then B.endBuy(false, "") end
    B.alert, B.alerts = nil, nil
    if not B.buy then B.renderAlert() end
  end)
  return f
end

-- Maj+clic sur un objet pendant que la recherche d'un ordre est active : ouvre sa fiche
if ChatEdit_InsertLink then
  hooksecurefunc("ChatEdit_InsertLink", function(link)
    local f = B.frame
    local id = f and f:IsShown() and f.oFind:HasFocus() and type(link) == "string" and tonumber(link:match("item:(%d+)"))
    if id then B.openOrder(id) end
  end)
end

-- onglet en bas de l'HV : même bibliothèque qu'Auctionator si elle est là, sinon un bouton au-dessus de l'HV
function B.attach()
  if B.frame or not AuctionHouseFrame then return end
  local f = B.create()
  local lib = LibStub and LibStub("LibAHTab-1-0", true)
  if lib and pcall(lib.CreateTab, lib, "BZTerminalBloodberg", f, "Bloodberg", "Bloodberg") then return end
  local b = BZ.button(AuctionHouseFrame, "Bloodberg", 110, 22, function()
    AuctionHouseFrame:SetDisplayMode({})
    AuctionHouseFrame.displayMode = nil
    f:Show()
  end)
  b:SetPoint("BOTTOMLEFT", AuctionHouseFrame, "TOPLEFT", 60, 2)
  hooksecurefunc(AuctionHouseFrame, "SetDisplayMode", function(_, mode) if mode and #mode > 0 then f:Hide() end end)
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED",
                     "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_POST_ERROR", "BAG_UPDATE_DELAYED",
                     "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED",
                     "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
                     "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event, a, b)
  if event == "AUCTION_HOUSE_SHOW" then
    C_Timer.After(0, B.attach) -- après Auctionator, pour que notre onglet soit à la suite des siens
    return
  end
  local f = B.frame
  if not f then return end
  B.buyEvent(event, a, b)
  if event == "AUCTION_HOUSE_CLOSED" then
    B.posting, B.pending, B.live, B.low, B.tries, B.alert, B.alerts, B.buy = nil, nil, {}, {}, {}, nil, nil, nil
    B.renderAlert()
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
    B.posted()
  elseif event == "AUCTION_HOUSE_SHOW_ERROR" or event == "AUCTION_HOUSE_POST_ERROR" then
    B.failed()
  elseif not f:IsShown() then
    return
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
    B.onBatch()
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    B.onResults({ itemID = a }, true)
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" and type(a) == "table" then
    B.onResults(a, false)
  elseif event == "BAG_UPDATE_DELAYED" then
    B.scanBags()
    B.refresh()
  end
end)
