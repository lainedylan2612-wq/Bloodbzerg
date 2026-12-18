-- faux hôtel des ventes : BOOK[id] = { {prix, quantité, dont à moi}, ... }, BAGS = sacs, CLOCK = horloge
CLOCK=100; GetTime=function() return CLOCK end; GetMoney=function() return 1e8 end
SENT,POSTS={}, {}; READY=true; TIMERS={}
C_Timer.After=function(_,f) TIMERS[#TIMERS+1]=f end
BAGS={ {13444,40}, {7080,12}, {14046,5}, {999999,3}, {4306,200} }
CLS[14046]=1
BOOK={}
C_Container={GetContainerNumSlots=function(b) return b==0 and #BAGS or 0 end,
 GetContainerItemInfo=function(b,s) local x=BAGS[s] return x and x[2]>0 and {itemID=x[1],stackCount=x[2],isBound=false} end}
ItemLocation={CreateFromBagAndSlot=function(_,b,s) return {s=s} end}
C_Item={DoesItemExist=function(l) return BAGS[l.s] and BAGS[l.s][2]>0 end}
Enum={ItemCommodityStatus={Commodity=2}}
local function book(id) return BOOK[id] or {} end
C_AuctionHouse={IsThrottledMessageSystemReady=function() return READY end, MakeItemKey=function(id) return {itemID=id} end,
 GetItemKeyInfo=function(k) return {isCommodity=k.itemID~=14046} end, SendSearchQuery=function(k) SENT[#SENT+1]=k end,
 GetNumCommoditySearchResults=function(id) return #book(id) end, GetCommoditySearchResultInfo=function(id,i) local r=book(id)[i] return {unitPrice=r[1],quantity=r[2],containsOwnerItem=(r[3] or 0)>0,numOwnerItems=r[3]} end,
 GetNumItemSearchResults=function(k) return #book(k.itemID) end, GetItemSearchResultInfo=function(k,i) local r=book(k.itemID)[i] return {buyoutAmount=r[1],quantity=r[2],containsOwnerItem=false} end,
 HasFullCommoditySearchResults=function() return true end, HasFullItemSearchResults=function() return true end,
 IsSellItemValid=function() return true end, GetAvailablePostCount=function(l) return BAGS[l.s][2] end,
 GetItemCommodityStatus=function(l) return BAGS[l.s][1]==14046 and 1 or 2 end,
 CalculateCommodityDeposit=function() return 1234 end, CalculateItemDeposit=function() return 55 end,
 PostCommodity=function(l,d,q,p) POSTS[#POSTS+1]={"C",BAGS[l.s][1],d,q,p}; BAGS[l.s][2]=BAGS[l.s][2]-q end,
 PostItem=function(l,d,q,bid,p) POSTS[#POSTS+1]={"I",BAGS[l.s][1],d,q,p}; BAGS[l.s][2]=BAGS[l.s][2]-q end}
AuctionHouseFrame=newF(); AuctionHouseFrame.SetDisplayMode=function() end
AuctionHouseFrame.SelectBrowseResult=function(_,r) OPENED=r.itemKey.itemID end
FRAMES={}; CreateFrame=function(t) local f=newF(); FRAMES[#FRAMES+1]=f; return f end
