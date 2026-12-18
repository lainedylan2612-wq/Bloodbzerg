-- faux client WoW : juste ce que l'addon appelle (les objets d'interface acceptent toutes les méthodes)
floor,format,tinsert,unpack=math.floor,string.format,table.insert,unpack
time=os.time; HOUR=nil
local od=os.date; date=function(f,t) local r=od(f,t); if HOUR and type(r)=="table" and not t then r.hour=HOUR end if WDAY and type(r)=='table' and not t then r.wday=WDAY end return r end
local mt={}; mt.__index=function(t,k)
  if type(k)~="string" or not k:match("^%u") then return nil end
  return function(self,...) 
    if k:match("^Create") then return newF() end
    if k=="SetText" then self._t=... return end
    if k=="GetText" then return self._t or "" end
    if k=="SetScript" or k=="HookScript" then local a,b=...; self._s=self._s or {}; self._s[a]=b return end
    if k=="AddLine" then TT[#TT+1]=(...) return end
    if k=="AddDoubleLine" then local a,b=...; TT[#TT+1]=a.." | "..b return end
    if k=="IsShown" or k=="IsVisible" then return self._v~=false end
    if k=="Hide" then self._v=false return end
    if k=="Show" then self._v=true return end
    if k=="SetShown" then self._v=... return end
    if k=="GetItem" then return nil end
    if k=="GetName" then return "X" end
    if k=="GetFontString" or k=="GetNormalTexture" or k=="GetThumbTexture" then return newF() end
    if k:match("^Get") or k=="NumLines" then return 1 end
    if k:match("^Is") or k=="HasFocus" then return false end
  end end
TT={}
function newF() return setmetatable({},mt) end
CreateFrame=function() return newF() end
UIParent,GameTooltip,ItemRefTooltip,Minimap=newF(),newF(),newF(),newF()
UISpecialFrames,SlashCmdList={}, {}
UnitFactionGroup=function() return "Horde" end
GetItemInfo=function() end GetItemInfoInstant=function(id) return id,nil,nil,nil,nil,CLS[id] or 15 end
GetCursorPosition=function() return 0,0 end
hooksecurefunc=function() end IsShiftKeyDown=function() end IsControlKeyDown=IsShiftKeyDown IsAltKeyDown=IsShiftKeyDown
C_Timer={After=function() end,NewTicker=function() end}
GetMoney=function() return 0 end GetTime=function() return 0 end InCombatLockdown=function() end ReloadUI=function() end
