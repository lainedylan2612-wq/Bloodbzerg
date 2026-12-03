-- BZ Terminal : prix de l'HV dans les infobulles.
-- Données : BZT_DATA (Data.lua), régénéré toutes les heures par GitHub Actions et
-- téléchargé par le lanceur. Un /reload charge la dernière version.
--
-- BZT_DATA.houses[key] = { name, faction, ts, items = { [itemID] = {min, med, med7, sold24, minPrev} } }
-- (prix en pièces de cuivre, par unité)

local TITLE = "|cffffa028BZ Terminal|r"
local GREY, GREEN, RED = "|cff808080", "|cff3ddc84", "|cffff4d4d"
local DEAL_RATIO = 0.7 -- prix min <= 70 % de la médiane 7j => affaire

local house

-- Icônes de pièces du jeu (or, argent, cuivre)
local GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
local SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
local COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"

local function money(c)
  if not c then return GREY .. "—|r" end
  c = floor(c + 0.5)
  local g, s, cu = floor(c / 10000), floor(c % 10000 / 100), c % 100
  if g >= 100 then return g .. GOLD end
  if g > 0 then return format("%d%s %02d%s", g, GOLD, s, SILVER) end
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

local function addPrices(tooltip, itemID)
  if not itemID then return end
  house = house or pickHouse()
  if not house then return end
  local e = house.items[itemID]
  if not e then
    tooltip:AddDoubleLine(TITLE, GREY .. "pas en vente à l'HV|r")
    tooltip:Show()
    return
  end
  local mn, med7, sold, prev = e[1], e[3], e[4], e[5]

  local chg = ""
  if mn and prev and prev > 0 and mn ~= prev then
    local p = (mn / prev - 1) * 100
    chg = format("  %s%+.1f%%|r", p >= 0 and GREEN or RED, p)
  end
  tooltip:AddDoubleLine(TITLE, GREY .. "il y a " .. ageText(house.ts) .. "|r")
  tooltip:AddDoubleLine("Prix min", money(mn) .. chg, 1, 1, 1, 1, 1, 1)
  if med7 then
    tooltip:AddDoubleLine("Médiane 7j", money(med7), 1, 1, 1, 1, 1, 1)
  end
  if sold and sold > 0 then
    tooltip:AddDoubleLine("Ventes 24h (est.)", sold, 1, 1, 1, 1, 1, 1)
  end
  if mn and med7 and med7 > 0 and mn <= med7 * DEAL_RATIO then
    tooltip:AddLine(format("%sAffaire : %d%% sous la médiane 7j|r", GREEN, floor((1 - mn / med7) * 100 + 0.5)))
  end
  if house.hist and house.hist[itemID] then
    tooltip:AddLine(GREY .. "Alt+clic : courbe des prix|r")
  end
  tooltip:Show()
end

local function itemIDFromTooltip(tooltip, data)
  if data and data.id then return data.id end
  local _, link = tooltip:GetItem()
  return link and tonumber(link:match("item:(%d+)"))
end

-- objet affiché dans l'infobulle survolée (pour Alt+clic n'importe où, y compris dans l'HV)
local hoverID

local function onItemTooltip(tooltip, id)
  if tooltip == GameTooltip then hoverID = id end
  addPrices(tooltip, id)
end

-- Accroche des infobulles : API moderne si disponible, sinon méthode classique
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

-- Commandes : /bz  et  /bz affaires
local function itemLabel(id)
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local _, link = getInfo(id)
  return link or ("Objet #" .. id)
end

local function status()
  house = house or pickHouse()
  if not house then
    print(TITLE .. " : aucune donnée. Ouvre le lanceur BZ Terminal, puis fais /reload.")
    return
  end
  local n = 0
  for _ in pairs(house.items) do n = n + 1 end
  print(format("%s : %s, %d objets, données d'il y a %s.", TITLE, house.name or "?", n, ageText(house.ts)))
  if time() - house.ts > 2 * 3600 then
    print(TITLE .. " : données de plus de 2 h. Fais /reload ; si ça persiste, ouvre le lanceur BZ Terminal.")
  end
end

local function deals()
  house = house or pickHouse()
  if not house then return status() end
  local list = {}
  for id, e in pairs(house.items) do
    local mn, med7, sold = e[1], e[3], e[4]
    if mn and med7 and med7 > 0 and sold and sold > 0 and mn <= med7 * DEAL_RATIO then
      list[#list + 1] = { id = id, mn = mn, med7 = med7, r = mn / med7 }
    end
  end
  table.sort(list, function(a, b) return a.r < b.r end)
  if #list == 0 then
    print(TITLE .. " : pas d'affaire repérée pour l'instant (il faut quelques jours d'historique).")
    return
  end
  print(TITLE .. " : meilleures affaires (prix min vs médiane 7j)")
  for i = 1, math.min(10, #list) do
    local d = list[i]
    print(format("  %s  %s  %s-%d%%|r", itemLabel(d.id), money(d.mn), GREEN, floor((1 - d.r) * 100 + 0.5)))
  end
end

-- ===== Fenêtre « courbe des prix » (Alt+clic sur un objet, ou /bz h [objet]) =====
local HW, HH = 470, 300                      -- taille de la fenêtre
local PL, PR, PT, PB = 78, 16, 64, 30         -- marges du graphique dans la fenêtre
local CW, CH = HW - PL - PR, HH - PT - PB     -- taille du graphique
local C_MIN, C_MED = { 1, 0.63, 0.16, 1 }, { 0.45, 0.65, 1, 0.9 }
local hist

-- BZT_DATA.houses[k].hist[id] = "age:min:med;..." (base 36, age en heures, du plus ancien au plus récent)
local function parseHistory(h, id)
  local s = h.hist and h.hist[id]
  if not s then return nil end
  local pts = {}
  for age, mn, med in s:gmatch("(%w+):(%w+):?(%w*)") do
    local m = tonumber(mn, 36)
    pts[#pts + 1] = { t = h.ts - tonumber(age, 36) * 3600, min = m, med = med ~= "" and tonumber(med, 36) or m }
  end
  return pts
end

local function chartLine(f, n)
  local l = f.lines[n]
  if not l then
    if f.chart.CreateLine then
      l = f.chart:CreateLine(nil, "ARTWORK")
      l:SetThickness(2)
    else -- client sans lignes : on dessine des points
      l = f.chart:CreateTexture(nil, "ARTWORK")
      l:SetSize(3, 3)
    end
    f.lines[n] = l
  end
  l:Show()
  return l
end

local function drawSeries(f, pts, key, color, n)
  for i = 1, #pts do
    local x, y = f.sx(pts[i].t), f.sy(pts[i][key])
    if f.chart.CreateLine then
      if i > 1 then
        n = n + 1
        local l = chartLine(f, n)
        l:SetColorTexture(unpack(color))
        l:SetStartPoint("BOTTOMLEFT", f.chart, f.sx(pts[i - 1].t), f.sy(pts[i - 1][key]))
        l:SetEndPoint("BOTTOMLEFT", f.chart, x, y)
      end
    else
      n = n + 1
      local l = chartLine(f, n)
      l:SetColorTexture(unpack(color))
      l:ClearAllPoints()
      l:SetPoint("CENTER", f.chart, "BOTTOMLEFT", x, y)
    end
  end
  return n
end

local function pointText(p)
  return format("%s   |cffffa028min|r %s   |cff73a6ffméd.|r %s", date("%d/%m %Hh", p.t), money(p.min), money(p.med))
end

local function renderHistory(f, days)
  f.days = days
  f.b7:SetEnabled(days ~= 7)
  f.b30:SetEnabled(days ~= 30)
  for _, l in ipairs(f.lines) do l:Hide() end
  f.cursor:Hide()

  local shown, tmin = {}, house.ts - days * 86400
  for _, p in ipairs(f.pts) do
    if p.t >= tmin then shown[#shown + 1] = p end
  end
  f.view = shown
  local ok = #shown >= 2
  for _, w in ipairs(f.axis) do w:SetShown(ok) end
  if not ok then
    f.info:SetText(GREY .. "Pas assez de points sur " .. days .. " jours.|r")
    f.change:SetText("")
    return
  end

  local lo, hi = math.huge, 0
  for _, p in ipairs(shown) do
    lo, hi = math.min(lo, p.min, p.med), math.max(hi, p.min, p.med)
  end
  local pad = (hi - lo) * 0.08
  if pad == 0 then pad = math.max(1, hi * 0.1) end
  lo, hi = math.max(0, lo - pad), hi + pad
  local t0, t1 = shown[1].t, shown[#shown].t
  f.sx = function(t) return (t - t0) / (t1 - t0) * CW end
  f.sy = function(v) return (v - lo) / (hi - lo) * CH end

  for i, label in ipairs(f.ylabels) do -- 4 graduations de prix
    label:SetText(money(floor(lo + (hi - lo) * (i - 1) / 3 + 0.5)))
  end
  for i, label in ipairs(f.xlabels) do -- 3 dates
    label:SetText(date(days <= 7 and "%d/%m %Hh" or "%d/%m", t0 + (t1 - t0) * (i - 1) / 2))
  end

  local n = drawSeries(f, shown, "med", C_MED, 0)
  drawSeries(f, shown, "min", C_MIN, n)

  local first, last = shown[1].min, shown[#shown].min
  local p = (last / first - 1) * 100
  f.change:SetText(format("Prix min sur %d j : %s%+.1f%%|r", days, p >= 0 and GREEN or RED, p))
  f.info:SetText(pointText(shown[#shown]))
end

local function createHistory()
  local f = CreateFrame("Frame", "BZTerminalHistory", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  f:SetSize(HW, HH)
  f:SetPoint("CENTER")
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
    f:SetBackdropColor(0.03, 0.03, 0.03, 0.95)
    f:SetBackdropBorderColor(1, 0.63, 0.16, 0.9)
  end
  tinsert(UISpecialFrames, "BZTerminalHistory") -- Échap ferme la fenêtre

  CreateFrame("Button", nil, f, "UIPanelCloseButton"):SetPoint("TOPRIGHT", 2, 2)

  f.icon = f:CreateTexture(nil, "ARTWORK")
  f.icon:SetSize(30, 30)
  f.icon:SetPoint("TOPLEFT", 12, -12)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  f.title:SetPoint("TOPLEFT", f.icon, "TOPRIGHT", 8, 0)
  f.title:SetPoint("RIGHT", f, "RIGHT", -130, 0)
  f.title:SetJustifyH("LEFT")
  f.change = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.change:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -3)

  f.b30 = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.b30:SetSize(46, 20)
  f.b30:SetPoint("TOPRIGHT", -32, -12)
  f.b30:SetText("30 j")
  f.b30:SetScript("OnClick", function() renderHistory(f, 30) end)
  f.b7 = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.b7:SetSize(46, 20)
  f.b7:SetPoint("RIGHT", f.b30, "LEFT", -4, 0)
  f.b7:SetText("7 j")
  f.b7:SetScript("OnClick", function() renderHistory(f, 7) end)

  local c = CreateFrame("Frame", nil, f)
  c:SetPoint("TOPLEFT", PL, -PT)
  c:SetSize(CW, CH)
  local bg = c:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(1, 1, 1, 0.03)
  f.chart, f.lines, f.axis, f.ylabels, f.xlabels = c, {}, {}, {}, {}

  for i = 1, 4 do -- lignes de repère horizontales + prix
    local y = CH * (i - 1) / 3
    local g = c:CreateTexture(nil, "BORDER")
    g:SetColorTexture(1, 1, 1, 0.08)
    g:SetSize(CW, 1)
    g:SetPoint("BOTTOMLEFT", 0, y)
    local label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("RIGHT", c, "BOTTOMLEFT", -6, y)
    label:SetJustifyH("RIGHT")
    f.ylabels[i] = label
    f.axis[#f.axis + 1], f.axis[#f.axis + 2] = g, label
  end
  for i = 1, 3 do -- dates
    local label = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    label:SetPoint(i == 1 and "TOPLEFT" or i == 2 and "TOP" or "TOPRIGHT", c,
                   i == 1 and "BOTTOMLEFT" or i == 2 and "BOTTOM" or "BOTTOMRIGHT", 0, -5)
    f.xlabels[i] = label
    f.axis[#f.axis + 1] = label
  end

  f.legend = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.legend:SetPoint("BOTTOMLEFT", c, "TOPLEFT", 0, 5)
  f.legend:SetText("|cffffa028—|r Prix min   |cff73a6ff—|r Médiane")
  f.info = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.info:SetPoint("BOTTOMRIGHT", c, "TOPRIGHT", 0, 5)

  f.cursor = c:CreateTexture(nil, "OVERLAY") -- repère vertical au survol
  f.cursor:SetColorTexture(1, 1, 1, 0.35)
  f.cursor:SetSize(1, CH)
  c:SetScript("OnUpdate", function(self)
    local shown = f.view
    if not shown or #shown < 2 or not self:GetLeft() then return end
    if not self:IsMouseOver() then
      if f.cursor:IsShown() then
        f.cursor:Hide()
        f.info:SetText(pointText(shown[#shown]))
      end
      return
    end
    local x = GetCursorPosition() / self:GetEffectiveScale() - self:GetLeft()
    local best, bd = shown[1], math.huge
    for _, p in ipairs(shown) do
      local d = math.abs(f.sx(p.t) - x)
      if d < bd then best, bd = p, d end
    end
    f.cursor:ClearAllPoints()
    f.cursor:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", f.sx(best.t), 0)
    f.cursor:Show()
    f.info:SetText(pointText(best))
  end)
  f:Hide()
  return f
end

local function showHistory(id, link)
  house = house or pickHouse()
  if not house then return status() end
  local pts = parseHistory(house, id)
  if not pts or #pts < 2 then
    print(TITLE .. " : pas encore d'historique pour " .. (link or itemLabel(id)) .. ".")
    return
  end
  hist = hist or createHistory()
  hist.pts = pts
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local _, ilink, _, _, _, _, _, _, _, tex = getInfo(id)
  hist.title:SetText(ilink or link or ("Objet #" .. id))
  hist.icon:SetTexture(tex or (GetItemIcon and GetItemIcon(id)) or "Interface\\Icons\\INV_Misc_QuestionMark")
  local recent = 0
  for _, p in ipairs(pts) do
    if p.t >= house.ts - 7 * 86400 then recent = recent + 1 end
  end
  renderHistory(hist, recent >= 2 and 7 or 30)
  hist:Show()
end

-- Alt+clic sur un objet. Deux déclencheurs (le premier arrivé gagne, l'autre est ignoré) :
--  1. clic Alt n'importe où pendant qu'une infobulle d'objet est affichée (sacs, HV, métiers…)
--  2. clic Alt « classique » du jeu (liens dans le chat, etc.)
local lastID, lastAt = nil, 0

local function altOpen(id, link)
  if not id or not IsAltKeyDown() or IsShiftKeyDown() or IsControlKeyDown() then return end
  local now = GetTime()
  if id == lastID and now - lastAt < 0.5 then return end
  lastID, lastAt = id, now
  showHistory(id, link)
end

local mouse = CreateFrame("Frame")
if pcall(mouse.RegisterEvent, mouse, "GLOBAL_MOUSE_DOWN") then
  mouse:SetScript("OnEvent", function(_, _, button)
    if button == "LeftButton" and hoverID and GameTooltip:IsShown() then altOpen(hoverID) end
  end)
end

if HandleModifiedItemClick then
  hooksecurefunc("HandleModifiedItemClick", function(link)
    if type(link) == "string" then altOpen(tonumber(link:match("item:(%d+)")), link) end
  end)
end

SLASH_BZTERMINAL1 = "/bz"
SlashCmdList.BZTERMINAL = function(msg)
  msg = msg or ""
  local cmd = msg:lower()
  if cmd:find("^aff") or cmd == "deals" then
    deals()
  elseif cmd:find("^h") then -- /bz h [lien d'objet ou numéro]
    local id = tonumber(msg:match("item:(%d+)") or msg:match("(%d+)"))
    if id then showHistory(id) else print(TITLE .. " : /bz h suivi d'un objet (Maj+clic pour insérer le lien).") end
  else
    status()
  end
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function()
  house = pickHouse()
  status()
end)
