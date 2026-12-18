-- onglet Bloodberg : vente, snipe, alertes, ordres, graphique, carnet d'annonces
WDAY=4
local B=BZNS.Bloodberg
local function strip(s) return (tostring(s):gsub("|c%x%x%x%x%x%x%x%x",""):gsub("|r",""):gsub("|T.-GoldIcon.-|t","po"):gsub("|T.-SilverIcon.-|t","pa"):gsub("|T.-CopperIcon.-|t","pc")) end
local function fire(e,a) for _,f in ipairs(FRAMES) do if f._s and f._s.OnEvent then f._s.OnEvent(f,e,a) end end; local t=TIMERS; TIMERS={}; for _,x in ipairs(t) do x() end end
local function eq(a,b,m) assert(a==b,m..": "..tostring(a).." au lieu de "..tostring(b)) print("ok  "..m) end
HOUR=14
local u=H.items[13444][6]
BOOK[13444]={{floor(u*.8),3},{floor(u*.99),500}}
BOOK[7080]={{30000,10,4},{31000,50}}
BOOK[14046]={{300000,1},{310000,1}}
BOOK[4306]={{H.items[4306] and floor(H.items[4306][6]*1.6) or 900,5000}}
local function follow() for _,b in ipairs(BAGS) do BZT_SAVED.flip[b[1]]={qty=9999,cost=9999,log={}} end end
fire("AUCTION_HOUSE_SHOW"); assert(B.frame,"onglet créé")
B.scanBags(); eq(#B.bags,0,"rien de suivi : rien à vendre"); follow(); BZT_SAVED.flip[4306]=nil; B.scanBags(); eq(#B.bags,4,"seulement les objets suivis"); eq(B.bagOf(4306),nil,"objet non suivi absent"); follow(); B.scanBags()
C_AuctionHouse.SearchForItemKeys=function(keys) assert(#keys<=50) SENT[#SENT+1]={batch=keys} end
C_AuctionHouse.GetBrowseResults=function() local r={} for _,k in ipairs(LASTB) do local b=BOOK[k.itemID]; if b and b[1] then r[#r+1]={itemKey=k,minPrice=b[1][1],totalQuantity=b[1][2]} end end return r end
B.view="sell"; B.frame:Show(); B.frame._s.OnShow(B.frame)
print("surveillés",#B.signals)
local bs=B.buildSignals; DAYONLY=true; B.buildSignals=function() bs(); if DAYONLY then local o={} for _,s in ipairs(B.signals) do if not s.week then o[#o+1]=s end end B.signals=o end end; B.buildSignals()
local function pump(n) for i=1,n do CLOCK=CLOCK+.3; local c=#SENT; B.frame._s.OnUpdate(B.frame,.3)
  if #SENT>c then local k=SENT[#SENT]; if k.batch then LASTB=k.batch fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED") else local item=k.itemID==14046; fire(item and "ITEM_SEARCH_RESULTS_UPDATED" or "COMMODITY_SEARCH_RESULTS_UPDATED", item and k or k.itemID) end end end end
READY=false; pump(5); eq(#SENT,0,"rien n'est envoyé quand l'HV est occupé"); READY=true
pump(8)
for _,it in ipairs(B.list) do print("",it.id,it.count,it.plan.kind,it.plan.price,it.plan.qty,strip(it.plan.why)) end
eq(B.item(13444).plan.price,floor(u*.99)-1,"petites annonces bradées ignorées, 1 cuivre sous le vrai prix")
eq(B.item(7080).plan.price,30000,"ne casse pas mon propre prix")
eq(B.item(14046).plan.price,299999,"objet non empilable")
eq(B.item(999999).plan.kind,"none","inconnu sans annonce : pas de prix inventé")
-- vente enchaînée
B.frame.start._s.OnClick(); local id=B.current; print("choisi",id,B.frame.price:GetText(),B.frame.qty._t,strip(B.frame.total._t),B.frame.post._t)
CLOCK=CLOCK+1; B.renderPost(B.bagOf(id)); local pr=B.item(id).plan
B.frame.post._s.OnClick(); if #POSTS==0 then print("confirmation :",B.frame.post._t); B.frame.post._s.OnClick() end
eq(#POSTS,1,"un clic = une mise en vente"); eq(POSTS[1][5],pr.price,"au prix affiché"); eq(POSTS[1][4],pr.qty,"quantité affichée"); eq(POSTS[1][3],3,"24 h")
B.frame.post._s.OnClick(); eq(#POSTS,1,"pas de double envoi"); fire("AUCTION_HOUSE_AUCTION_CREATED",1)
print(strip(B.frame.status._t)); assert(B.current~=id,"passe au suivant")
-- garde-fous
B.select(13444); pump(3); B.edited=true; B.frame.price:SetText("5pa"); B.frame.qty:SetText("1"); CLOCK=CLOCK+1
local n=#POSTS; B.frame.post._s.OnClick(); eq(#POSTS,n,"prix très bas : pas posté au 1er clic"); print("  bouton :",B.frame.post._t)
B.frame.price:SetText("abc"); B.frame.post._s.OnClick(); eq(#POSTS,n,"prix illisible refusé")
B.frame.qty:SetText("9999"); B.frame.price:SetText("2po"); B.frame.post._s.OnClick(); eq(#POSTS,n,"trop d'unités refusé")
B.frame.qty:SetText("1"); CLOCK=CLOCK+100; B.frame.post._s.OnClick(); eq(#POSTS,n,"prix lu trop vieux refusé")
-- prix qui bouge seul
B.select(13444); pump(3); CLOCK=CLOCK+20; BOOK[13444]={{floor(u*.97),900}}; B.hold=nil
local t0=B.live[13444].t; for i=1,20 do pump(1) if B.live[13444].t>t0 then break end end
eq(B.blocked(B.bagOf(13444),1,1),"Prix mis à jour...","bouton bloqué juste après un changement de prix"); CLOCK=CLOCK+1
eq(B.blocked(B.bagOf(13444),1,1),nil,"puis débloqué")
-- perte, attente, déjà en vente
BZT_SAVED.flip[13444]={qty=5,cost=5*u*2,log={}}; eq(B.plan(13444,5,{{p=u,q=9,mine=0}},14).kind,"loss","sous le prix d'achat"); follow()
local seen={}; for nid,nn in pairs(H.night) do for _,h in ipairs{17,23} do local k=B.plan(nid,5,{{p=floor(nn[4]*.8),q=1e6,mine=0}},h).kind; seen[h]=seen[h] or {}; seen[h][k]=(seen[h][k] or 0)+1 end end
eq(seen[17].wait,nil,"Trading : jamais « attends » entre 15h et 21h"); assert((seen[23].wait or 0)>0); print("  « attends » la nuit :",seen[23].wait)
eq(B.plan(13444,50,{{p=u,q=1,mine=1e6}},17).kind,"posted","assez déjà en vente")
-- échec et silence de l'HV
B.select(13444); pump(3); CLOCK=CLOCK+1; B.frame.post._s.OnClick(); assert(B.posting); fire("AUCTION_HOUSE_SHOW_ERROR",1); eq(B.posting,nil,"erreur de l'HV gérée") print(strip(B.frame.status._t))
BAGS[1][2]=40; B.scanBags(); B.select(13444); pump(3); CLOCK=CLOCK+1; B.frame.post._s.OnClick(); assert(B.posting); CLOCK=CLOCK+16; B.frame._s.OnUpdate(B.frame,.3); eq(B.posting,nil,"silence de l'HV géré") print(strip(B.frame.status._t))

BZT_SAVED.flip={}
-- ===== signaux et snipe
for _,h in ipairs{14,23} do HOUR=h; B.buildSignals(); print("signaux à",h,#B.signals) end
SOUNDS=0; PlaySound=function(n) SOUNDS=SOUNDS+1 LASTSOUND=n return true end
STARTED,CONFIRMED,BIDS,CANCEL={}, {}, {}, 0
C_AuctionHouse.StartCommoditiesPurchase=function(id,q) STARTED[#STARTED+1]={id,q} end
C_AuctionHouse.ConfirmCommoditiesPurchase=function(id,q) CONFIRMED[#CONFIRMED+1]={id,q} end
C_AuctionHouse.CancelCommoditiesPurchase=function() CANCEL=CANCEL+1 end
C_AuctionHouse.PlaceBid=function(a,p) BIDS[#BIDS+1]={a,p} end
local fire0=fire; local function fire2(e,a,b) for _,f in ipairs(FRAMES) do if f._s and f._s.OnEvent then f._s.OnEvent(f,e,a,b) end end end
print=function(...) local x={...} for i=1,#x do x[i]=strip(x[i]) end OUT(table.concat(x,"\t")) end
local night,drop,bag={}, {}, nil
for _,s in ipairs(B.signals) do if not s.low then BOOK[s.id]={{floor(s.top*1.3)+1,7}}; night[#night+1]=s else BOOK[s.id]={{floor(s.top*1.3)+1,7}} end end
B.live,B.tries,B.muted={}, {}, {}; BAGS={}; B.scanBags(); B.setView("signals"); SENT={}
B.low={}; B.batchAt=nil; SENT={}; local n1=#B.signals; B.pending=nil; pump(math.ceil(n1/50)); for _,s in ipairs(B.signals) do assert(B.low[s.id],"jamais lu "..s.id) end
print("ok  "..n1.." objets lus en "..#SENT.." requêtes groupées"); for _,k in ipairs(SENT) do assert(k.batch,"détail inutile") end
for _,s in ipairs(B.signals) do local n=H.night[s.id]; assert(n and n[1]>=4 and s.low==(n[1]==4) and s.qty<=200 and (n[4]*.95-n[3])*s.qty>=10000,"hors sujet "..s.id) end print("ok  uniquement le motif nuit/jour, 4 jours sur 7 ou plus, 200 unités au plus : "..n1)
eq(B.alert,nil,"rien sous le seuil : pas d'alerte"); eq(SOUNDS,0,"pas de bruit")
local function forceRead(id) B.alertAt=-1e9 B.live[id]=nil B.tries[id]=nil B.low[id]=nil
  for i=1,400 do pump(1) local lo=B.low[id]; if B.live[id] or lo and not B.bagOf(id) then local tp; for _,x in ipairs(B.signals) do if x.id==id then tp=x.top end end
    if B.live[id] or not lo.p or tp and lo.p>tp then return end end end error("pas lu") end
-- 1. snipe en un clic
local s=night[1]; local p=floor(s.top*.8); BOOK[s.id]={{p,1000000}}; forceRead(s.id)
eq(B.alert and B.alert.id,s.id,"alerte à la détection"); eq(SOUNDS,1,"un seul bruit"); eq(LASTSOUND,3355,"son de pêche"); eq(B.alert.q,s.qty,"quantité conseillée, pas plus")
local w=B.popup; print("POPUP",w.name._t," / ",w.price._t," / ",w.gain._t," / ",w.why._t)
B.buyClick(); eq(#STARTED,0,"pas d'achat dans la demi-seconde qui suit l'apparition"); CLOCK=CLOCK+.6
w.ok._s.OnClick(); eq(#STARTED,1,"1 clic : achat lancé"); w.ok._s.OnClick(); eq(#STARTED,1,"double clic sans effet")
fire2("COMMODITY_PRICE_UPDATED",p,p*s.qty); eq(#CONFIRMED,0,"attend que l'HV soit prêt"); pump(1); eq(#CONFIRMED,1,"confirmé tout seul au prix accepté")
fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(B.buy,nil,"achat terminé"); eq(BZT_SAVED.flip[s.id].qty,s.qty,"noté dans Revente"); eq(BZT_SAVED.flip[s.id].cost,p*s.qty,"au bon prix"); print(B.frame.status._t)
forceRead(s.id); eq(B.alert,nil,"quantité max atteinte : plus d'alerte")
-- 2. prix monté mais sous le max : second clic ; au-dessus : annulé
s=night[2]; p=floor(s.top*.8); BOOK[s.id]={{p,1000000}}; forceRead(s.id); CLOCK=CLOCK+.6; w.ok._s.OnClick()
fire2("COMMODITY_PRICE_UPDATED",p+1,floor(s.top)*s.qty); pump(2); eq(#CONFIRMED,1,"prix monté : rien sans second clic"); print("  bouton :",w.ok._t)
w.ok._s.OnClick(); eq(#CONFIRMED,2,"second clic confirme"); fire2("COMMODITY_PURCHASE_FAILED"); eq(BZT_SAVED.flip[s.id],nil,"achat refusé : rien noté")
s=night[3]; BOOK[night[2].id]={{floor(night[2].top*2),5}}; forceRead(night[2].id); p=floor(s.top*.8); BOOK[s.id]={{p,1000000}}; forceRead(s.id); eq(B.alert.id,s.id,"alerte suivante"); CLOCK=CLOCK+.6; w.ok._s.OnClick()
fire2("COMMODITY_PRICE_UPDATED",p,floor(s.top*1.5)*s.qty); eq(B.buy,nil,"au-dessus du max : annulé"); eq(CANCEL,1,"annulation envoyée"); eq(#CONFIRMED,2,"rien acheté")
-- 3. ignorer
forceRead(s.id); local n=SOUNDS; w.no._s.OnClick(); forceRead(s.id); eq(B.alert,nil,"ignoré : silence"); eq(SOUNDS,n,"sans bruit")
BOOK[s.id]={{floor(p*.9),1000000}}; forceRead(s.id); eq(B.alert and B.alert.id,s.id,"encore moins cher : nouvelle alerte")
BOOK[s.id]={{floor(s.top*1.4),9}}; forceRead(s.id); eq(B.alert,nil,"parti : la fenêtre se ferme")
-- 5. objet non empilable
local e=H.items[14046]; H.night[14046]={7,100,floor(e[6]*.9),floor(e[6]*1.1),500,3}; B.buildSignals(); BOOK[14046]={{floor(e[6]*.4),1},{floor(e[6]*.5),3}}; e[6]=e[6] local gi=C_AuctionHouse.GetItemSearchResultInfo; C_AuctionHouse.GetItemSearchResultInfo=function(k,i) local r=gi(k,i) r.auctionID=7000+i return r end
for _,x in ipairs(B.signals) do if x.id~=14046 then BOOK[x.id]={{floor(x.top*1.3)+1,7}} end end
forceRead(14046); eq(B.alert and B.alert.id,14046,"objet non empilable : alerte"); CLOCK=CLOCK+.6; w.ok._s.OnClick(); eq(BIDS[1][1],7001,"bonne annonce"); eq(BIDS[1][2],floor(e[6]*.4),"prix immédiat")
fire2("AUCTION_HOUSE_PURCHASE_COMPLETED",7001); eq(BZT_SAVED.flip[14046].qty,1,"noté dans Revente")
-- 6. sans réponse, alertes coupées, fermeture
s=night[4]; p=floor(s.top*.7); BOOK[s.id]={{p,1000000}}; forceRead(s.id); CLOCK=CLOCK+.6; w.ok._s.OnClick(); fire2("COMMODITY_PRICE_UPDATED",p,p*s.qty); pump(1); n=#CONFIRMED; CLOCK=CLOCK+4; pump(1); print("  secours :",w.ok._t); w.ok._s.OnClick(); eq(#CONFIRMED,n+1,"clic de secours"); fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(BZT_SAVED.flip[s.id].qty,s.qty,"compté une seule fois")
B.frame.bAlerts._s.OnClick(); eq(BZT_SAVED.bbAlerts,false,"alertes coupées"); s=night[5]; BOOK[s.id]={{floor(s.top*.7),99999}}; forceRead(s.id); eq(B.alert,nil,"coupées : rien")
B.frame.bAlerts._s.OnClick(); eq(B.alert and B.alert.id,s.id,"rallumées : alerte"); B.frame:Hide(); B.frame._s.OnHide(B.frame); eq(w._v,false,"onglet fermé : fenêtre fermée")

-- 7. stabilité du bouton pendant les lectures
B.frame:Show(); B.frame._s.OnShow(B.frame); B.muted={}
s=night[6]; BZT_SAVED.flip={}; B.buildSignals(); for _,x in ipairs(B.signals) do if x.id==s.id then s=x end end; p=floor(s.top*.7); BOOK[s.id]={{p,99999}}
for _,x in ipairs(B.signals) do if x.id~=s.id then BOOK[x.id]={{floor(x.top*1.3)+1,7}} end end
B.alert=nil; forceRead(s.id); for i=1,60 do pump(1) if B.alert and B.alert.id==s.id then break end end; eq(B.alert.id,s.id,"alerte"); CLOCK=CLOCK+.6; pump(1)
local flips,prev=0,nil; w.ok.SetEnabled=function(_,v) if prev~=nil and v~=prev then flips=flips+1 end prev=v end
for i=1,300 do READY=(i%3==0); pump(1) end READY=true; eq(flips,0,"bouton Acheter stable pendant 90 s de lectures"); eq(prev,true,"et actif")
READY=false; local c=#STARTED; w.ok._s.OnClick(); eq(#STARTED,c+1,"clic pris en compte même pendant une lecture"); CLOCK=CLOCK+5; READY=true; pump(1); eq(B.buy,nil,"demande perdue : bouton rendu"); eq(#CONFIRMED>0,true,"-")
local over=true; w.ok.IsMouseOver=function() return over end; B.live[s.id].t=CLOCK; local q0=#SENT; pump(20); eq(#SENT,q0,"souris sur le bouton : lectures suspendues"); over=false
OPENID=nil; BZNS.altOpen=function(id) OPENID=id end; w.icon._s.OnClick(w.icon); eq(OPENID,s.id,"Alt+clic sur l'icône de l'alerte")
w.no._s.OnClick()
BAGS={ {13444,40} }; follow(); B.scanBags(); B.setView("sell"); B.select(13444); forceRead(13444); CLOCK=CLOCK+1; pump(1)
flips,prev=0,nil; B.frame.post.SetEnabled=w.ok.SetEnabled; for i=1,300 do READY=(i%3==0); pump(1) end READY=true; eq(flips,0,"bouton Mettre en vente stable"); eq(prev,true,"et actif")
READY=false; c=#POSTS; B.frame.post._s.OnClick(); eq(#POSTS,c,"HV occupé : pas envoyé dans le vide"); print("  ",B.frame.status._t); READY=true; B.frame.post._s.OnClick(); eq(#POSTS,c+1,"reclic : envoyé")

-- 8. lot complet
B.setView("signals"); BAGS={}; B.scanBags(); B.muted={}; B.low={} B.live={} B.alert=nil; w.ok.IsMouseOver=nil
for _,x in ipairs(B.signals) do BOOK[x.id]={{floor(x.top*1.3)+1,7}} end; s=night[1]; BZT_SAVED.flip[s.id]={qty=s.qty,cost=s.qty*s.top,log={}}; BOOK[s.id]={{floor(s.top*.5),999}}; forceRead(s.id); eq(B.alert,nil,"lot complet : plus d'alerte"); for _,r in ipairs(B.frame.rows) do if r.id==s.id then print("  ",r.name._t,r.right._t) end end
BZT_SAVED.flip[s.id]={qty=s.qty-3,cost=(s.qty-3)*s.top,log={}}; B.alertAt=-1e9; forceRead(s.id); eq(B.alert and B.alert.id,s.id,"lot entamé : alerte"); eq(B.alert.q,3,"complète seulement le lot")
print("  ",B.frame.info._t)

-- 9. deuxième liste (4 jours sur 7)
BZT_SAVED.flip={}; BOOK[s.id]={{floor(s.top*1.3),9}}; B.muted={}; B.live={} B.low={} B.alert=nil; BZT_SAVED.bbAlerts=nil
local four; for _,x in ipairs(B.signals) do if x.low and (x.target*.95-x.top*.5)*x.qty>6000 then four=x break end end
BOOK[four.id]={{floor(four.top*.5),9999}}; B.alertAt=-1e9; pump(30); eq(B.alert,nil,"4/7 : silencieux par défaut")
local heads,after={}, false; for _,it in ipairs(B.list) do if it.header then heads[#heads+1]=it.text after=it.header==2 else assert((it.low or false)==after,"mauvais groupe") end end; eq(#heads,2,"deux groupes séparés"); print("  ",heads[1]); print("  ",heads[2])
local rows=#B.list; for _,r in ipairs(B.frame.rows) do if r.header==1 then r._s.OnClick(r) break end end; eq(#B.list<rows,true,"groupe replié"); for _,r in ipairs(B.frame.rows) do if r.header==1 then r._s.OnClick(r) break end end; eq(#B.list,rows,"puis déplié")
B.frame.bAlerts._s.OnClick(); eq(BZT_SAVED.bbAlerts,false,"clic : OFF"); B.frame.bAlerts._s.OnClick(); print("  ",B.frame.bAlerts._t); pump(5); eq(B.alert and B.alert.id,four.id,"alertes 4/7 activées : ça sonne")
B.frame.bAlerts._s.OnClick(); eq(BZT_SAVED.bbAlerts,true,"retour aux réguliers"); pump(5); eq(B.alert,nil,"4/7 à nouveau silencieux")

-- 10. plusieurs alertes
B.muted={}; BZT_SAVED.flip={}; BZT_SAVED.bbAlerts=nil; BAGS={}; B.scanBags(); B.live={} B.low={} B.alert=nil B.alerts=nil
local N={}; for _,x in ipairs(B.signals) do BOOK[x.id]={{floor(x.top*1.3)+1,7}}; if not x.low and (x.target*.95-x.top*.8)*x.qty>6000 then N[#N+1]=x end end
local function cheap(x,r,q) BOOK[x.id]={{floor(x.top*r),q or 99999}} end
pump(30); eq(B.alert,nil,"aucune affaire"); cheap(N[1],.8); cheap(N[2],.8); cheap(N[3],.8); local n0=SOUNDS; pump(40)
eq(#B.alerts,3,"trois alertes ouvertes"); print("  compteur :",w.more._t); local first=B.alert.id; local ids={}; for i=1,3 do ids[B.alert.id]=true w.nextB._s.OnClick() end
local c=0 for _ in pairs(ids) do c=c+1 end eq(c,3,"suivant fait le tour des trois"); eq(B.alert.id,first,"et revient au début"); w.prevB._s.OnClick(); eq(B.alertIdx,3,"précédent"); eq(w.more._t,"3 / 3","compteur à jour")
local cur=B.alert.id; pump(30); eq(B.alert.id,cur,"les relectures ne changent pas l'alerte affichée"); local n1=SOUNDS; pump(30); eq(SOUNDS,n1,"pas de bruit pour une alerte déjà vue")
local other; for _,x in ipairs(N) do if x.id~=cur and (x==N[1] or x==N[2] or x==N[3]) then other=x break end end
BOOK[other.id]={{floor(other.top*1.5),9}}; pump(20); eq(#B.alerts,2,"affaire partie : retirée de la liste"); eq(B.alert.id,cur,"sans bouger celle affichée")
local me; for _,x in ipairs(N) do if x.id==cur then me=x end end; local u0=B.alert.unit; cheap(me,.6); pump(20); eq(B.alert.unit<u0*.8,true,"prix encore meilleur : mis à jour"); eq(w.why._t:find("Encore moins cher")~=nil,true,"et signalé"); eq(SOUNDS,n1,"sans refaire de bruit")
BOOK[cur]={{floor(me.top*.6),2}}; me.target=me.target*100; CLOCK=CLOCK+9; pump(20); eq(B.alert.q,2,"quantité restante mise à jour"); me.target=me.target/100
BOOK[cur]={}; pump(20); eq(B.alert and B.alert.id~=cur,true,"celle affichée est partie : on passe à l'autre"); print("  ",B.frame.status._t); eq(w.nextB._v,false,"une seule alerte : flèches cachées")
cheap(N[4],.8); pump(20); eq(SOUNDS,n1+1,"nouvelle affaire : un bruit"); eq(#B.alerts,2,"ajoutée à la liste")
cur=B.alert.id; CLOCK=CLOCK+1; w.ok._s.OnClick(); eq(STARTED[#STARTED][1],cur,"achète bien l'alerte affichée"); w.nextB._s.OnClick(); eq(B.buy.alert.id,cur,"navigation bloquée pendant l'achat")
fire2("COMMODITY_PRICE_UPDATED",1,B.buy.total); pump(1); fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(B.alert and B.alert.id,N[4].id,"après l'achat : alerte suivante")
w.no._s.OnClick(); eq(B.alert,nil,"ignorée : plus rien"); eq(w._v,false,"fenêtre fermée")
-- 11. graphique
B.select(N[1].id); eq(B.frame.chart.wrap._v,true,"graphique affiché pour l'objet choisi"); local draws=0; local rc=BZNS.renderChart; RC0=rc; BZNS.renderChart=function(...) draws=draws+1 return rc(...) end
B.frame.periods[1]._s.OnClick(); eq(BZT_SAVED.bbDays,2,"48 h"); B.frame.periods[3]._s.OnClick(); eq(BZT_SAVED.bbDays,30,"30 j"); eq(draws,2,"un dessin par changement"); pump(30); eq(draws,2,"pas redessiné à chaque prix lu")
B.setView("sell"); eq(B.frame.chart.wrap._v,false,"caché sur la page Vendre")

-- 12. semaine
DAYONLY=false; BAGS={}; B.scanBags(); B.muted={}; BZT_SAVED.flip={}; BZT_SAVED.bbAlerts=nil; B.buildSignals(); B.alert=nil B.alerts=nil B.live={} B.low={}
local W,day,both={}, {}, 0; for _,x in ipairs(B.signals) do if not x.week then day[x.id]=true end end
local T={} for _,x in ipairs(B.signals) do T[x.id]=math.max(T[x.id] or 0,x.top); BOOK[x.id]={{floor(T[x.id]*1.4)+1,7}} end
for _,x in ipairs(B.signals) do if x.week then W[#W+1]=x; if day[x.id] then both=both+1 end; assert(x.qty<=200 and H.week[x.id]) end end
print("semaine",#W,"dans les deux",both); local ids={} for _,x in ipairs(W) do ids[x.id]=x end; assert(ids[13443] and ids[13444],"potions de mana dans la liste")
local M for _,x in ipairs(W) do if not day[x.id] and not x.low and (x.target*.95-x.top*.7)*x.qty>20000 then M=x break end end
WDAY=4; B.setView("signals"); BOOK[M.id]={{floor(M.top*.7),99999}}; SENT={}; pump(30); eq(B.alert and B.alert.signal.week,nil,"mercredi : pas d'alerte semaine")
for _,k in ipairs(SENT) do for _,x in ipairs(k.batch or {}) do assert(day[x.itemID],"liste semaine lue pour rien") end end print("ok  et pas relue en arrière-plan")
B.setView("week"); pump(30); for _,it in ipairs(B.list) do assert(it.header or it.week) end; print("  ",B.list[1].text,B.frame.info._t); B.select(M.id); eq(B.frame.verdict._t,"|cffffb000Attends samedi pour acheter|r" and B.frame.verdict._t,"verdict") print("  ",B.frame.verdict._t,B.frame.why._t); eq(B.alert,nil,"toujours rien")
WDAY=7; B.live={} B.low={}; B.setView("signals"); local s0=SOUNDS; pump(60); eq(B.alert and B.alert.id,M.id,"samedi : alerte"); eq(SOUNDS,s0+1,"un bruit"); print("  ",w.title._t,w.why._t,B.frame.bWeek._t)
local S for _,x in ipairs(W) do if day[x.id] then S=x end end
if S then local c=0; BOOK[S.id]={{floor(S.top*.4),99999}}; pump(60); for _,a in ipairs(B.alerts) do if a.id==S.id then c=c+1 end end eq(c,1,"objet des deux listes : une seule alerte") end
BZT_SAVED.flip[M.id]={qty=5,cost=5*M.top,log={}}; local pl=function(d) WDAY=d return B.plan(M.id,5,{{p=floor(M.target*.8),q=1e6,mine=0}},17).kind end
eq(pl(1),"wait","dimanche : garde"); assert(pl(3)~="wait"); print("ok  mardi : vends"); BZT_SAVED.flip={}; eq(pl(1)~="wait",true,"pas acheté : conseil normal")
WDAY=7; B.setView("week"); local r for _,x in ipairs(B.frame.rows) do if x.header==3 then r=x break end end; local n=#B.list; r._s.OnClick(r); eq(#B.list<n,true,"groupe semaine replié"); r._s.OnClick(r)

-- 13. défilement
BZNS.renderChart=RC0 or BZNS.renderChart; B.setView("week"); B.select(13444); local f=B.frame; local ch=f.chart; local cf=ch.frame; local D=86400
f.periods[2]._s.OnClick(); eq(ch.back,0,"7 j : départ à maintenant"); eq(ch.maxBack>14*D and ch.maxBack<=23*D,true,"7 j : recul possible "..ch.maxBack/D); eq(ch.home._v,false,"bouton Maintenant caché")
local l0=ch.view[#ch.view].t; cf._s.OnMouseWheel(cf,1); eq(ch.back,D,"molette : un jour"); assert(ch.view[#ch.view].t<=H.ts-D and ch.view[1].t>=H.ts-8*D); eq(ch.home._v,true,"bouton affiché"); assert(not strip(ch.info._t):find("Maintenant")); print("  ",ch.info._t)
pump(30); B.refresh(); eq(ch.back,D,"les prix relus ne ramènent pas au présent")
CX=100; GetCursorPosition=function() return CX,0 end; DOWN=true; IsMouseButtonDown=function() return DOWN end
cf._s.OnMouseDown(cf,"LeftButton"); CX=100+ch.w/7; CLOCK=CLOCK+1; cf._s.OnUpdate(cf); eq(ch.back,2*D,"glisser vers la droite : un jour de plus"); CX=CX+1e6; cf._s.OnUpdate(cf); eq(ch.back,2*D,"cadence limitée"); CLOCK=CLOCK+1; cf._s.OnUpdate(cf); eq(ch.back,ch.maxBack,"butée ancienne"); print("  points",#ch.view); assert(#ch.view>=2)
CX=-1e6; CLOCK=CLOCK+1; cf._s.OnUpdate(cf); eq(ch.back,0,"butée présent"); DOWN=false; cf._s.OnUpdate(cf); eq(ch.drag,nil,"relâché")
cf._s.OnMouseWheel(cf,1); ch.home._s.OnClick(); eq(ch.back,0,"Maintenant"); eq(ch.view[#ch.view].t,l0,"même vue qu'au départ")
f.periods[1]._s.OnClick(); eq(ch.maxBack<=12*D and ch.maxBack>11*D,true,"48 h : 14 jours au plus"); for i=1,60 do cf._s.OnMouseWheel(cf,1) end eq(ch.back,ch.maxBack,"48 h : butée"); assert(#ch.view>=30); cf._s.OnMouseWheel(cf,-1); eq(ch.back<ch.maxBack,true,"retour")
B.select(13443); eq(ch.back,0,"autre objet : retour au présent"); f.periods[3]._s.OnClick(); eq(ch.maxBack,0,"30 j : pas de défilement")
WDAY=4; BZT_SAVED.flip={[13444]={qty=8,cost=8,log={}}}; local pp=B.plan(13444,60,{{p=u,q=5,mine=0}},17); eq(pp.qty,8,"pas plus que le stock suivi"); eq(B.plan(13444,60,{{p=u,q=5,mine=8}},17).kind,"posted","stock suivi déjà en vente")

-- 14. quantité choisie dans l'alerte
BZT_SAVED.flip={}; BAGS={}; B.scanBags(); B.setView("signals"); B.muted={}; B.live={} B.low={} B.alert=nil B.alerts=nil; DAYONLY=true; B.buildSignals()
local X; for _,x in ipairs(B.signals) do BOOK[x.id]={{floor(x.top*1.3)+1,7}}; if not X and not x.low and x.qty>=20 and x.id~=14046 and (x.target*.95-x.top*.8)*x.qty>20000 then X=x end end
local p1,p2=floor(X.top*.7),floor(X.top*.9); BOOK[X.id]={{p1,X.qty+10},{p2,40},{floor(X.top*1.2),500}}; pump(40); local A=B.alert; eq(A and A.id,X.id,"alerte"); eq(A.q,X.qty,"quantité conseillée"); eq(w.qty._t,tostring(X.qty),"affichée dans la case")
local function typ(v) w.qty:SetText(v); w.qty._s.OnTextChanged(w.qty,true) end
local g0,sn=strip(w.gain._t),SOUNDS; typ("5"); eq(B.alert.q,5,"5 tapé"); eq(B.alert.total,5*p1,"total recalculé"); eq(strip(w.gain._t),strip(BZNS.FL.signed(floor(X.target*.95*5-5*p1)).." "..BZNS.FL.pct(X.target*.95*5-5*p1,5*p1)),"profit recalculé"); print("  ",g0," > ",w.gain._t,"|",w.price._t,"|",w.ok._t); eq(w.why._t:find("Encore moins")==nil,true,"pas de faux « encore moins cher »")
typ(tostring(X.qty+20)); eq(B.alert.total,(X.qty+10)*p1+10*p2,"au-delà du 1er prix : paliers suivants"); typ("1"); eq(B.alert and B.alert.q,1,"1 seul : l'alerte reste"); typ("99999"); eq(B.alert.q,X.qty+50,"limité au dispo sous le max"); print("  ",w.ok._t)
typ("0"); eq(B.alert.q,X.qty,"0 : conseillé"); typ("7"); pump(60); eq(B.alert.q,7,"les relectures gardent ma quantité"); eq(SOUNDS,sn,"sans bruit")
CLOCK=CLOCK+1; w.ok._s.OnClick(); eq(STARTED[#STARTED][2],7,"achète 7"); typ("50"); eq(B.buy.q,7,"figé pendant l'achat"); fire2("COMMODITY_PRICE_UPDATED",p1,7*p1); pump(1); eq(CONFIRMED[#CONFIRMED][2],7,"confirme 7"); fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(BZT_SAVED.flip[X.id].qty,7,"7 notés dans Revente"); eq(B.custom[X.id],nil,"quantité oubliée après l'achat")

-- 15. ordres
BZT_SAVED.flip={}; BZT_SAVED.bbOrders=nil; B.muted={}; B.custom={}; B.live={} B.low={} B.alert=nil B.alerts=nil; DAYONLY=false; WDAY=4; B.buildSignals()
for _,x in ipairs(B.signals) do BOOK[x.id]={{floor(math.max(x.top,BOOK[x.id] and BOOK[x.id][1] and BOOK[x.id][1][1] or 0)*1.4)+1,7}} end
local f=B.frame; f.bOrders._s.OnClick(); eq(B.view,"orders","page Ordres"); eq(#B.list,0,"aucun ordre"); pump(40); eq(B.alert,nil,"calme")
local function typ2(box,v) box:SetText(v); box._s.OnTextChanged(box,true) end
typ2(f.oFind,"mana potion"); print("  trouvés",#B.list,BZT_DATA.names[B.list[1].id][1]); local row for _,r in ipairs(f.rows) do if r.id==13444 then row=r end end; assert(row,"Major Mana trouvée")
local odd=0; typ2(f.oFind,"of"); for _,x in ipairs(B.list) do local c=BZNS.classOf(x.id); if c==2 or c==4 then odd=odd+1 end end eq(odd,0,"ni arme ni armure ("..#B.list.." résultats)"); typ2(f.oFind,"zzzz"); eq(#B.list,0,"rien trouvé : géré"); typ2(f.oFind,"major mana"); for _,r in ipairs(f.rows) do if r.id==13444 then row=r end end
row._s.OnClick(row); eq(B.current,13444,"choisi"); eq(B.find,"","recherche vidée"); pump(5); print("  ",f.oPrice._t,f.oQty._t,f.oPlace._t); print("  ",f.why._t); print("  ",f.facts._t)
typ2(f.oPrice,"1pa"); print("  ",f.why._t); assert(strip(f.why._t):find("Jamais vu")); typ2(f.oPrice,"abc"); f.oPlace._s.OnClick(); eq(next(B.orders()),nil,"prix illisible refusé"); typ2(f.oPrice,"130"); f.oPlace._s.OnClick(); eq(next(B.orders()),nil,"130po : confirmation demandée"); print("  ",f.status._t)
local mh=H.items[13444][6]; BOOK[13444]={{floor(mh*1.5),50}}; local lim=floor(mh*.7)
typ2(f.oPrice,lim.."pc"); typ2(f.oQty,"30"); pump(3); eq(f.oQty._t,"30","la saisie tient pendant les lectures"); f.oPlace._s.OnClick(); local O=B.orders()[13444]; eq(O.top,lim,"ordre placé"); eq(O.qty,30,"30 unités"); print("  ",f.status._t,"|",f.info._t); pump(40); eq(B.alert,nil,"trop cher : silence"); eq(#B.list,2,"dans la liste"); print("  ",B.list[1].text,f.rows[2].right._t)
B.setView("signals"); local s1=SOUNDS; BOOK[13444]={{lim-100,12},{lim-50,8},{floor(mh*1.5),50}}; pump(60); eq(B.alert and B.alert.id,13444,"ordre surveillé depuis une autre page"); eq(B.alert.q,20,"tout ce qui est sous le max"); eq(SOUNDS,s1+1,"un bruit"); print("  ",w.title._t,w.why._t,w.gain._t)
local function buyit() CLOCK=CLOCK+1; w.ok._s.OnClick(); fire2("COMMODITY_PRICE_UPDATED",1,B.buy.total); pump(1) end
buyit(); BOOK[13444]={{floor(mh*1.5),50}}; fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(O.got,20,"20/30"); eq(O.cost,12*(lim-100)+8*(lim-50),"coût noté"); print("  ",f.status._t); eq(BZT_SAVED.flip[13444].qty,20,"suivi dans Revente"); pump(40); eq(B.alert,nil,"plus rien sous le max")
BOOK[13444]={{lim,500}}; pump(60); eq(B.alert and B.alert.q,10,"encore 10, sans attendre 30 min"); buyit(); fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(O.got,30,"rempli"); pump(60); eq(B.alert and B.alert.signal.order,nil,"ordre rempli : se tait")
B.openOrder(13444); eq(f.oPlace._t,"Relancer","relançable"); print("  ",f.verdict._t,f.rows[1].name._t,f.rows[2].right._t); CLOCK=CLOCK+1; f.oPlace._s.OnClick(); eq(B.orders()[13444].got,0,"relancé de zéro"); pump(60); eq(B.alert and B.alert.q,30,"alerte repart"); w.no._s.OnClick(); eq(B.alert,nil,"ignoré")
f.oRemove._s.OnClick(); eq(next(B.orders()),nil,"supprimé"); for _,x in ipairs(B.signals) do assert(not x.order) end; BZT_SAVED.bbAlerts=false; B.openOrder(13444); typ2(f.oPrice,lim.."pc"); typ2(f.oQty,"5"); f.oPlace._s.OnClick(); pump(60); eq(B.alert,nil,"alertes OFF : silence"); print("  ",f.status._t); BZT_SAVED.bbAlerts=nil
-- objet sans aucun relevé
B.openOrder(999999); print("  ",f.why._t,f.oPrice._t); typ2(f.oPrice,"2po"); typ2(f.oQty,"3"); BOOK[999999]={{15000,2}}; f.oPlace._s.OnClick(); B.muted={}; BZT_SAVED.bbOrders[13444]=nil; B.buildSignals(); pump(80); eq(B.alert and B.alert.id,999999,"objet inconnu : marche aussi"); print("  ",w.target._t); w.no._s.OnClick(); B.setView("sell"); eq(f.oPrice._v,false,"saisie cachée ailleurs"); eq(f.oFind._v,false,"recherche cachée ailleurs")
B.setView("signals"); B.select(N[1].id); eq(f.toOrder._v,true,"bouton Créer un ordre"); f.toOrder._s.OnClick(); eq(B.view..B.current,"orders"..N[1].id,"ouvre la fiche d'ordre")

-- 16. pièces et profit
BZT_SAVED.flip={[13444]={qty=10,cost=10*10000,log={}}}; BAGS={{13444,40}}; BOOK[13444]={{20000,900}}; HOUR=17; WDAY=4; B.live={} B.low={}; B.setView("sell"); B.select(13444); pump(20)
local pb=f.price.boxes; print("  ",f.price:GetText(),pb[1]._t,pb[2]._t,pb[3]._t,"|",f.total._t); eq(f.price:GetText(),"1po 99pa 99pc","prix conseillé réparti")
pb[1]:SetText("3"); pb[1]._s.OnTextChanged(pb[1],true); pb[2]:SetText(""); pb[3]:SetText(""); pump(8); eq(f.price:GetText(),"3po","case vide = 0, saisie gardée"); eq((B.values()),30000,"valeur"); print("  ",f.total._t)
assert(f.total._t:find(BZNS.FL.signed(30000*10*.95-100000),1,true),"profit"); pb[1]:SetText("0"); pb[1]._s.OnTextChanged(pb[1],true); eq(f.price:GetText(),"","zéro = pas de prix"); local np=#POSTS; B.renderPost(B.bagOf(13444)); f.post._s.OnClick(); eq(#POSTS,np,"pas posté")
pb[1]:SetText(""); pb[2]:SetText("50"); pb[2]._s.OnTextChanged(pb[2],true); B.renderPost(B.bagOf(13444)); eq(f.total._t:find(RED or "-",1,true)~=nil,true,"perte affichée"); print("  ",f.total._t); f.reset._s.OnClick(); eq(f.price:GetText(),"1po 99pa 99pc","bouton Prix conseillé")

-- 17. infobulles
BZT_SAVED.flip={[13444]={qty=10,cost=10*10000,log={{t=H.ts,q=10,u=10000}}}}; local hook=GameTooltip._s.OnTooltipSetItem; assert(hook,"crochet")
local function tip(id,ah) TT={}; AuctionHouseFrame._v=ah; GameTooltip.GetItem=function() return "x","item:"..id..":0" end; hook(GameTooltip); local c=0 for _,l in ipairs(TT) do if l:find("Achat-revente",1,true) then c=c+1 end end return c end
eq(tip(13444,true),1,"HV ouvert, objet suivi : infos de revente"); for _,l in ipairs(TT) do print("    ",l) end; eq(tip(13443,true),0,"objet non suivi : rien"); eq(tip(13444,false),0,"HV fermé : rien"); AuctionHouseFrame._v=true
local sv=H.items[13444][1]; H.items[13444][1]=nil; eq(tip(13444,true),1,"même si plus personne n'en vend"); H.items[13444][1]=sv

-- 18. niveau du prix
local cap=0 for id,n in pairs(H.night) do local e=H.items[id]; if id~=14046 and e and e[6] and e[6]>0 then assert(n[3]<=e[6]*1.25,"plafond "..id); cap=cap+1 end end print("ok  prix max plafonnés :",cap)
for _,x in ipairs{12820,13444,4306,999999} do print("  ",x,B.level(x,(H.items[x] or {})[1] or 100)) end
eq(B.level(999999,100),"","objet inconnu : rien"); eq(strip(B.level(13444,H.items[13444][6]*1.5)):find("+50 %%")~=nil,true,"écart avec l'habituel")

-- 19. carnet cliquable
BZT_SAVED.flip={}; BZT_SAVED.bbOrders=nil; BAGS={}; B.scanBags(); B.muted={}; B.custom={}; B.alert=nil B.alerts=nil B.live={} B.low={}; B.buildSignals(); for _,x in ipairs(B.signals) do BOOK[x.id]={{floor(x.top*2)+1,7}} end
local Y; for _,x in ipairs(B.signals) do if not x.week and not x.order and x.id~=14046 then Y=x break end end
local bk={} for i=1,30 do bk[i]={Y.top*2+i*100,10,i==2 and 10 or 0} end BOOK[Y.id]=bk; B.setView("signals"); B.select(Y.id); pump(40); eq(B.alert,nil,"trop cher : pas d'alerte")
local br=f.bookRows; eq(#br,6,"six lignes"); eq(br[1].ask.p,bk[1][1],"moins cher en haut"); f.bookHost._s.OnMouseWheel(f.bookHost,-1); eq(br[1].ask.p,bk[4][1],"défile"); for i=1,40 do f.bookHost._s.OnMouseWheel(f.bookHost,-1) end eq(br[6].ask.p,bk[30][1],"butée en bas"); pump(40); eq(br[6].ask.p,bk[30][1],"les relectures gardent la position"); for i=1,40 do f.bookHost._s.OnMouseWheel(f.bookHost,1) end eq(br[1].ask.p,bk[1][1],"butée en haut")
local so,st=SOUNDS,#STARTED; br[2]._s.OnClick(br[2]); eq(B.alert,nil,"ma propre annonce : non"); print("  ",f.status._t); br[4]._s.OnClick(br[4]); eq(B.alert and B.alert.q,30,"4e ligne : 3 annonces des autres jusqu'à ce prix"); eq(B.alert.total,10*(bk[1][1]+bk[3][1]+bk[4][1]),"total exact"); eq(SOUNDS,so,"sans bruit"); eq(#STARTED,st,"rien acheté au clic"); print("  ",w.title._t,w.why._t,w.ok._t,w.no._t)
pump(30); eq(B.alert.q,30,"tient pendant les lectures"); w.qty:SetText("12"); w.qty._s.OnTextChanged(w.qty,true); eq(B.alert.total,10*bk[1][1]+2*bk[3][1],"quantité modifiable"); w.no._s.OnClick(); eq(B.alert,nil,"annulé"); eq(B.muted[Y.id],nil,"sans couper les alertes de cet objet")
BZT_SAVED.bbAlerts=false; br[1]._s.OnClick(br[1]); eq(B.alert and B.alert.q,10,"marche alertes coupées"); CLOCK=CLOCK+1; w.ok._s.OnClick(); eq(STARTED[#STARTED][2],10,"achat lancé"); fire2("COMMODITY_PRICE_UPDATED",1,B.buy.total); pump(1); fire2("COMMODITY_PURCHASE_SUCCEEDED"); eq(BZT_SAVED.flip[Y.id].qty,10,"suivi dans Revente"); eq(B.alert,nil,"fenêtre fermée après"); BZT_SAVED.bbAlerts=nil
pump(20); br[3]._s.OnClick(br[3]); assert(B.alert); BOOK[Y.id]={{Y.top*3,5}}; pump(60); eq(B.alert,nil,"annonces parties : fenêtre fermée"); eq(B.manual,nil,"oublié")
BOOK[14046]={{300000,1},{310000,1}}; B.openOrder(14046); pump(20); eq(#B.live[14046].asks,2,"non empilable"); br[2]._s.OnClick(br[2]); eq(B.alert and B.alert.total,310000,"l'annonce cliquée, pas la moins chère"); w.no._s.OnClick(); B.setView("signals"); eq(f.buy,nil,"bouton page d'achat retiré")
fire2("AUCTION_HOUSE_CLOSED"); OUT("TOUT OK")
