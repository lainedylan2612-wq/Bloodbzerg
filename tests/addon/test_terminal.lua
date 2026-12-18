-- fenêtre du terminal : chaque onglet s'affiche (le contenu est écrit pour relecture)
local function strip(s) return (tostring(s):gsub("|c%x%x%x%x%x%x%x%x",""):gsub("|r",""):gsub("|T.-GoldIcon.-|t","po"):gsub("|T.-SilverIcon.-|t","pa"):gsub("|T.-CopperIcon.-|t","pc"):gsub("|T.-|t","*")) end
local function up(fn,name) for i=1,60 do local n,v=debug.getupvalue(fn,i); if n==name then return v end end end
local omain=up(SlashCmdList.BZTERMINAL,"openMain")
for _,hr in ipairs{14,23} do HOUR=hr
  SlashCmdList.BZTERMINAL("trading")
  local m=up(omain,"main"); M=m
  print("=== heure",hr,strip(m.count._t))
  for i,it in ipairs(m.list) do print(it.text and strip(it.text) or "   "..(BZT_DATA.names[it.id] or {it.id})[1].." | "..strip(it.right)) end
end
TT={}; for _,r in ipairs(M.rows) do if r.id and r._s.OnEnter then r._s.OnEnter(r) break end end
print("--- infobulle ligne") for _,l in ipairs(TT) do print(strip(l)) end
TT={}; for _,it in ipairs(M.list) do if it.week then M.rows[1].id=it.id M.rows[1].week=true M.rows[1]._s.OnEnter(M.rows[1]) break end end print("--- infobulle test") for _,l in ipairs(TT) do print(strip(l)) end
TT={}; M.tabs.night._s.OnEnter(M.tabs.night) print("--- infobulle onglet") for _,l in ipairs(TT) do print(strip(l)) end
SlashCmdList.BZTERMINAL("item:7080") print("--- fiche eau :",strip(M.detail.sub._t)) for _,t in ipairs(M.detail.tips) do print(strip(t[1])," : ",strip(t[2])) end
for _,t in ipairs{"affaires","fav","revente","water"} do SlashCmdList.BZTERMINAL(t) print(t,"ok",#M.list,strip(M.count._t)) end
local n=H.night; H.night=nil; SlashCmdList.BZTERMINAL("trading") print("sans données:",strip(M.count._t)) H.night=n
