-- Run with Lua 5.1 from the project directory. No connection to a client.
local G,frames,queue={}, {}, {}
local panel
local now,cash,zone=1797438742,1000000,1453
function GetServerTime() return now end
function GetBuildInfo() return "1.60.1","71000" end
function GetTime() return now end
function debugprofilestop() return os.clock()*1000 end
function GetMoney() return cash end
function GetCurrentRegion() return 1 end
function UnitFactionGroup() return "Alliance" end
function UnitFullName() return "Example","Test" end
C_Map={GetBestMapForUnit=function() return zone end}
C_Container={GetContainerNumSlots=function() return 0 end}
UISpecialFrames,SlashCmdList={},{}
C_Timer={After=function(delay,fn) queue[#queue+1]={delay,fn} end}
local function drain()
    local n=0
    while #queue>0 do
        local first=1
        for i,t in ipairs(queue) do if t[1]<queue[first][1] then first=i end end
        local t=table.remove(queue,first)
        for _,other in ipairs(queue) do other[1]=other[1]-t[1] end
        t[2]()
        n=n+1
        assert(n<50000,"runaway timer")
    end
end
local function object()
    local o={visible=true,events={},scripts={},value=""}
    for name in ("SetSize SetPoint SetFrameStrata SetClampedToScreen EnableMouse SetMovable RegisterForDrag SetBackdrop SetBackdropColor SetBackdropBorderColor SetWidth SetHeight SetJustifyH SetJustifyV SetSpacing SetAutoFocus SetNumeric SetMaxLetters SetColorTexture SetAllPoints SetHighlightTexture"):gmatch("%S+") do
        o[name]=function() end
    end
    function o:SetEnabled(value) self.enabled=value end
    function o:Show() self.visible=true end
    function o:Hide() self.visible=false end
    function o:IsShown() return self.visible end
    function o:SetText(v) self.value=v end
    function o:GetText() return self.value end
    function o:GetNumber() return tonumber(self.value) or 0 end
    function o:SetScript(ev,fn) self.scripts[ev]=fn end
    function o:RegisterEvent(ev) self.events[ev]=true end
    function o:CreateFontString() return object() end
    function o:CreateTexture() return object() end
    return o
end
function CreateFrame(kind,name)
    local o=object()
    o.kind=kind
    if name=="WoWGoldWindow" then panel=o end
    frames[#frames+1]=o
    return o
end
local function event(name,...)
    for _,f in ipairs(frames) do
        if f.events[name] and f.scripts.OnEvent then f.scripts.OnEvent(f,name,...) end
    end
end
local payouts={[8212]=11585,[6450]=200}
C_Item={GetItemNameByID=function(id) return "Item "..id end, GetItemInfo=function(id)
    return "Item "..id,nil,nil,nil,nil,nil,nil,nil,nil,nil,payouts[id] or 0
end, RequestLoadItemDataByID=function() end}
Enum={TooltipDataLineType={SellPrice=11}}
local fakeTips={}
C_TooltipInfo={GetItemByID=function(id)
    if fakeTips[id] then return fakeTips[id] end
    local value=select(11,C_Item.GetItemInfo(id))
    return {id=id,lines={{type=22},{type=11,price=value}}}
end}
local rows={{6450,162,198},{6450,36,199},{6450,3594,200},
    {4304,800,450},{8150,100,680},{8153,100,525},{8169,100,504},
    {6450,4000,5,"Example"},{6450,100,0},{1879,1,99999}}
local calls=0
C_AuctionHouse={
    ReplicateItems=function() calls=calls+1 end,
    GetNumReplicateItems=function() return #rows end,
    GetReplicateItemInfo=function(idx)
        local row=rows[idx+1]
        return nil,nil,row[2],nil,nil,nil,nil,nil,nil,row[2]*row[3],nil,nil,nil,row[4],nil,nil,row[1],true
    end,
    HasFullCommoditySearchResults=function() return true end,
    GetNumCommoditySearchResults=function() return 1 end,
    GetCommoditySearchResultInfo=function(id) return {itemID=id,quantity=1000,unitPrice=500} end
}
local root="addon/WoWGoldProbe/"
local tinyFixtures=false
local function login(reload)
    G, frames, queue, UISpecialFrames, SlashCmdList = {}, {}, {}, {}, {}
    for line in io.lines(root.."WoWGoldProbe.toc") do
        local file=line:match("^([%w]+%.lua)")
        if file then assert(loadfile(root..file))("WoWGoldProbe",G) end
    end
    assert(#G.routes>1000)
    -- Preserve penny-sized distributions for historical regression cases.
    -- Production floors are tested separately, without any fixture overrides.
    if tinyFixtures then G.limits.net,G.limits.hourly=1,0 G.config.hourly=0 end
    G.recipeTimes[5666],G.recipeTimes[5698]=3000,4000
    -- Isolate foreground scan checks from automatic catalog initialization.
    WoWGoldProbeDB=WoWGoldProbeDB or {}
    WoWGoldProbeDB.vendors={paused=true}
    event("PLAYER_LOGIN")
    event("PLAYER_ENTERING_WORLD",not reload,reload)
    drain()
end
local function copySaved(value)
    if type(value)~="table" then
        assert(type(value)=="number" or type(value)=="string" or type(value)=="boolean")
        return value
    end
    local out={}
    for k,v in pairs(value) do out[k]=copySaved(v) end
    return out
end
local function reload()
    event("PLAYER_LOGOUT")
    WoWGoldCharacter=copySaved(WoWGoldCharacter)
    WoWGoldProbeDB=copySaved(WoWGoldProbeDB)
    login(true)
end
login(false)
assert(G.config.hourly==50000 and G.config.minimum==20000 and G.config.limit==50000)
SlashCmdList.WOWGOLDSCAN()
assert(calls==0)
event("AUCTION_HOUSE_SHOW")
zone=1446
SlashCmdList.WOWGOLDSCAN()
assert(calls==0)
zone=1453
SlashCmdList.WOWGOLDSCAN()
assert(calls==1)
event("REPLICATE_ITEM_LIST_UPDATE")
drain()
assert(not G.busy and G.rows==8,G.status)
assert(#G.results==1 and G.results[1].item==8212,G.status)
local plan=G.results[1]
assert(plan.best.n==50)
assert(plan.best.net==50*(11585-16*450-2*680-2*525-2*504))
assert(plan.first.n==21 and plan.preferred.n==32)
assert(plan.best.steps[1][2]==100 and plan.best.steps[2][2]==50)
-- Clear every runtime table and load the real TOC again. Only SavedVariables survive.
local stamp=G.scanTime
local oldBooks=G.books
local before=WoWGoldProbeDB.lastScan
G.lotMode="best"
now=now+30
zone=1446
reload()
assert(G.restored and G.scanTime==stamp and G.rows==8 and panel:IsShown(),G.status)
assert(G.books~=oldBooks and calls==1 and WoWGoldProbeDB.lastScan==before)
assert(G.lotMode=="best" and G.results[1].best.net==plan.best.net)
assert(WoWGoldProbeDB["S:8212"]=="11585|"..stamp.."|71000","restore refreshed an old payout's timestamp")
for id,old in pairs(oldBooks) do
    for _,field in ipairs({"prices","ends","costs"}) do
        assert(table.concat(old[field],",")==table.concat(G.books[id][field],","))
    end
end
-- Re-running with a different available balance must reprice, not replay old recommendations.
cash=200000
reload()
assert(#G.results==0 and calls==1 and G.books[6450].qty==3792)
cash=1000000
payouts[8212]=5000
local savedInfo=C_Item.GetItemInfo
C_Item.GetItemInfo=function() error("unexpected lookup during recalc") end
G.recalculate()
drain()
assert(G.results[1].best.net==plan.best.net and calls==1,"lost cached payout")
C_Item.GetItemInfo=savedInfo
assert(G.record(8212)) -- a new client observation supersedes cached data
G.recalculate()
drain()
assert(#G.results==0 and G.scanTime==stamp and calls==1,"recalculate ignored changed vendor value")
assert(G.coverage.conflicts>0 and G.sources[8212]=="match")
payouts[8212]=11585
assert(G.record(8212))
G.recalculate()
drain()
assert(G.results[1].best.net==plan.best.net and calls==1)
zone=1453
event("AUCTION_HOUSE_SHOW")
SlashCmdList.WOWGOLDPLAN("1")
SlashCmdList.WOWGOLDNEXT()
event("COMMODITY_SEARCH_RESULTS_UPDATED",4304)
event("COMMODITY_PURCHASED",4304,50)
event("TRADE_SKILL_ITEM_CRAFTED_RESULT",{itemID=8212,quantity=1})
assert(WoWGoldProbeDB.serial==2)
G.config.scope="Direct"
G.config.minimum=1
G.config.hourly=0
-- With the automatic worker paused, explicitly screen newly profitable outputs.
G.recalculate("retry")
drain()
assert(G.results[1].best.n==198 and G.results[1].best.net==360)
G.config.scope="Learned"
G.config.minimum=20000
G.config.hourly=50000
WoWGoldCharacter.known={[8212]=1}
G.recalculate()
drain()
assert(#G.results==0)
WoWGoldCharacter.known[8172]=1
G.recalculate()
drain()
assert(#G.results==1)
cash=200000
G.recalculate()
drain()
assert(#G.results==0)
G.scan()
assert(calls==1,"ignored cooldown")
now=now+901
G.scan()
assert(calls==2)
event("AUCTION_HOUSE_CLOSED")
assert(not G.busy and G.scanTime==stamp and G.books[6450].qty==3792)
event("AUCTION_HOUSE_SHOW")
now=now+901
G.scan()
for _,p in ipairs(queue) do if p[1]==600 then p[2]() end end
assert(not G.busy and G.status:find("timed out"))
drain()
cash=1000000
reload()
assert(G.restored and G.scanTime==stamp and calls==3,"lost good data on timeout")
event("AUCTION_HOUSE_SHOW")
now=now+901
rows={{6450,500,100}}
G.scan()
event("REPLICATE_ITEM_LIST_UPDATE")
drain()
assert(calls==4 and not G.restored and not G.books[8212] and G.rows==1)
local latest=copySaved(WoWGoldCharacter)
login(false)
assert(not panel:IsShown() and G.restored and G.rows==1 and G.books[6450].qty==500)
assert(G.scanTime==now and calls==4 and G.results[1].best.net==50000)
for _,damage in ipairs({
    function(s) s.version=999 end,
    function(s) s.build="old" end,
    function(s) s.market="us-2-117" end,
    function(s) s.stamp=now-7200 end,
    function(s) s.stamp=now+1 end,
    function(s) s.tiers[6450]="100:500,garbage" end,
    function(s) s.tiers[6450]="109:3,100:2," end,
    function(s) s.tiers[6450]=nil end,
}) do
    WoWGoldCharacter=copySaved(latest)
    damage(WoWGoldCharacter.scan)
    login(false)
    assert(not G.books and not WoWGoldCharacter.scan and calls==4,G.status)
end
WoWGoldCharacter={}
login(false)
assert(not G.books and calls==4,"cross-character data leak")
local x,ah,npc=G.quote(G.curve({[45]=3,[200]=8}),{100,2},6)
assert(x==290 and ah==2 and npc==4)

tinyFixtures=true
-- 0.3 snapshot with no new metadata, confirmed zero, held and stale prices.
local function fixture(tiers)
    local count=0
    for _ in pairs(tiers) do count=count+1 end
    WoWGoldCharacter={build="71000",settings={scope="Direct",minimum=1,goal=10},
        scan={version=1,market="us-2-111",stamp=now-40,build="71000",rows=count,count=count,tiers=tiers}}
end
fixture({[6450]="1:12,",[2589]="1:25,",[273125]="1000:1,",[991001]="2:3,",[991002]="1:1,",[991003]="1:1,"})
WoWGoldProbeDB={build="71000",["S:6450"]="0|"..(now-3600).."|71000",
    ["S:991001"]="700|"..now.."|70999",["S:991002"]="10|"..(now+1).."|71000"}
local requests,ready={},{}
C_Item.GetItemInfo=function(id)
    if ready[id] then return "Item "..id,nil,nil,nil,nil,nil,nil,nil,nil,nil,ready[id] end
end
C_Item.RequestLoadItemDataByID=function(id)
    requests[id]=(requests[id] or 0)+1
    if id==991003 then return end -- no event
    C_Timer.After(0.2,function()
        if id==991001 then ready[id]=7 end
        if id==2589 then ready[id]=13 end
        event("ITEM_DATA_LOAD_RESULT",id,ready[id]~=nil)
    end)
end
login(false)
assert(G.restored and calls==4 and not next(requests))
assert(G.coverage.total==6 and G.coverage.zero==1 and G.coverage.pending==5)
assert(G.coverage.usable==0 and G.coverage.conflicts==1 and G.sources[273125]=="pending")
assert(#G.results==0,"catalog-only results must not be published")
SlashCmdList.WOWGOLDVERIFY()
drain()
assert(not G.busy and calls==4 and #G.results==2,G.status)
assert(requests[2589]==1 and not requests[6450] and requests[273125]==1)
assert(G.savedSell(991001)==7 and G.savedSell(6450)==0 and G.savedSell(2589)==13)
assert(G.coverage.pending==3 and G.coverage.client==2 and not G.waitingForSell(991003))
assert(not G.results[1].best.verifiedInputs and G.results[2].best.net==15)
now=now+30
reload()
G.recalculate()
drain()
assert(G.restored and G.scanTime==now-70 and calls==4 and #G.results==2)
for _,n in pairs(requests) do assert(n==1,"reload or recalc repeated an item request") end

-- Exercise actual edit boxes and button callbacks, including invalid edits.
local edits,recalc={},nil
for _,f in ipairs(frames) do
    if f.kind=="EditBox" then edits[#edits+1]=f end
    if f.value=="Recalculate" then recalc=f.scripts.OnClick end
end
assert(G.parseAmount("1g25s6c")==12506 and G.parseAmount("5S")==500 and G.parseAmount("2")==20000)
for _,bad in ipairs({"","-1g","2g3g","1.25g","2c3s","s","x","5s5","1g-1s"}) do assert(not G.parseAmount(bad)) end
edits[1]:SetText("15c")
edits[2]:SetText("2s5c")
edits[3]:SetText("40s53c")
recalc()
drain()
assert(G.config.minimum==15 and G.config.goal==205 and G.config.budget==4053)
edits[1]:SetText("1.5g")
recalc()
assert(G.status:find("Enter amounts") and G.config.minimum==15)
edits[1]:SetText("5s")
edits[3]:SetText("")
recalc()
drain()
assert(not G.config.budget and G.emptyReason:find("below Min") and #G.results==0)
reload()
assert(G.config.minimum==500 and G.config.goal==500 and not G.config.budget)

-- Exact 118-run shopping bill from the first session, including price
-- changes, partial results, owner quantities, mismatched quotes and expiry.
local basket={item=4378,units=354,sell=350,spent=103893,ms=1600000,verifiedInputs=true,
    inputs={{2592,118,0,13400},{2838,236,0,90493}},steps={}}
WoWGoldProbeDB["S:4378"]="350|"..now.."|71000"
WoWGoldProbeDB["V:4378"]="match|350|350|"..now.."|71000"
WoWGoldProbeDB["M:4378"]="350|"..now.."|71000"
G.config.minimum=20000
G.config.hourly=50000
G.select(basket)
local levels={[2592]={{115,93},{114,30,5}},[2838]={{346,8},{388,228}}}
local full=true
C_AuctionHouse.HasFullCommoditySearchResults=function() return full end
C_AuctionHouse.GetNumCommoditySearchResults=function(id) return #levels[id] end
C_AuctionHouse.GetCommoditySearchResultInfo=function(id,i)
    local row=levels[id][i]
    return {itemID=id,quantity=row[2],unitPrice=row[1],numOwnerItems=row[3],containsOwnerItem=row[3]~=nil}
end
event("COMMODITY_SEARCH_RESULTS_UPDATED",2592)
assert(G.comparison(basket).matched==1 and not G.comparison(basket).net)
event("COMMODITY_SEARCH_RESULTS_ADDED",2838)
local bill=G.comparison(basket)
assert(bill.spent==104777 and bill.net==19123 and bill.below and bill.verified and bill.slow)
assert(G.compareText(basket):find("LOW RATE"))
AuctionHouseFrame={BuyDialog={IsShown=function() return true end,itemID=2838,quantity=235}}
event("COMMODITY_PRICE_UPDATED",388,102000)
assert(G.comparison(basket).spent==104777)
AuctionHouseFrame.BuyDialog.quantity=236
event("COMMODITY_PRICE_UPDATED",500,118000)
assert(G.comparison(basket).net==-7645 and G.coins(-7645)=="-0g 76s 45c")
event("COMMODITY_PRICE_UNAVAILABLE")
assert(not G.comparison(basket).spent)
event("COMMODITY_SEARCH_RESULTS_UPDATED",2838)
full=false
event("COMMODITY_SEARCH_RESULTS_UPDATED",2592)
assert(G.comparison(basket).blocked==1 and not G.comparison(basket).net)
full=true
levels[2592][1][2]=92
event("COMMODITY_SEARCH_RESULTS_UPDATED",2592)
assert(G.comparison(basket).blocked==1)
now=now+60
assert(G.comparison(basket).matched==0)
event("AUCTION_HOUSE_CLOSED")
AuctionHouseFrame=nil

-- Learned ranges override estimates for final AND intermediate crafts.
fixture({[4304]="450:800,",[8150]="680:100,",[8153]="525:100,",[8169]="504:100,"})
WoWGoldCharacter.settings={minimum=10,goal=20,scope="Learned"}
WoWGoldProbeDB["S:8212"]="11585|"..now.."|71000"
WoWGoldProbeDB["V:8212"]="match|11585|11585|"..now.."|71000"
login(false)
assert(#G.results==0 and G.emptyReason:find("profession"))
local schematics={
    [77]={outputItemID=8212,quantityMin=2,quantityMax=4},
    [78]={outputItemID=8172,quantityMin=3,quantityMax=5},
    [79]={outputItemID=4378,quantityMin=0,quantityMax=4},
    [80]={outputItemID=4365,quantityMin=4,quantityMax=2},
    [81]={outputItemID=10577,quantityMin=1,quantityMax=2}, -- ambiguous product
    [82]={outputItemID=4374,quantityMin=1,quantityMax=3,
          reagentSlotSchematics={{required=true,reagents={{itemID=123}},quantityRequired=9}}}
}
C_TradeSkillUI={GetAllRecipeIDs=function() return {77,78,79,80,81,82} end,
    GetRecipeInfo=function() return {learned=true} end,
    GetRecipeSchematic=function(id) return schematics[id] end}
event("TRADE_SKILL_SHOW")
drain()
G.recalculate()
drain()
local lot=G.results[1].first
assert(lot.units==2 and lot.maxUnits==4 and lot.variable and not lot.verifiedInputs and lot.payoutSource=="match")
assert(lot.steps[1][2]==1 and lot.steps[1][4]==3 and lot.steps[1][5]==5)
assert(lot.net==2*11585-16*450-2*525-680-504)
assert(WoWGoldProbeDB["Y:5698"]=="8212|2|4|71000")
for _,id in ipairs({2442,2427,6939,7296,2438}) do assert(not WoWGoldCharacter.ranges[id]) end
reload()
assert(G.results[1].first.net==lot.net and G.results[1].first.maxUnits==4 and calls==4)
assert(G.recipes[2442][2]==4 and G.recipes[2427][2]==0)
-- Confirmed zero beats a positive catalog value, even after a reload.
WoWGoldProbeDB["S:8212"]="0|"..now.."|71000"
reload()
assert(G.sources[8212]=="zero")
for _,group in ipairs(G.results) do assert(group.item~=8212) end
-- A timed-out price can arrive later, without an automatic AH rescan.
G.requestSell(991003)
drain()
assert(not G.waitingForSell(991003))
ready[991003]=27
event("ITEM_DATA_LOAD_RESULT",991003,true)
assert(G.savedSell(991003)==27 and calls==4)

-- Compare only eligible single-item buyouts. Ignore bids and account auctions.
WoWGoldProbeDB["S:6450"]="200|"..now.."|71000"
WoWGoldProbeDB["V:6450"]="match|200|200|"..now.."|71000"
local individual={item=6450,units=2,sell=200,spent=10,inputs={{6450,2,0,10}}}
local key={itemID=6450,itemSuffix=0}
C_AuctionHouse.HasFullItemSearchResults=function() return true end
C_AuctionHouse.GetNumItemSearchResults=function() return 4 end
C_AuctionHouse.GetItemSearchResultInfo=function(k,i)
    return {itemKey=k,quantity=1,buyoutAmount=({5,7,1})[i],containsAccountItem=i==3}
end
G.select(individual)
event("ITEM_SEARCH_RESULTS_UPDATED",key)
assert(G.comparison(individual).spent==12)
WoWGoldProbeDB["S:6450"]="0|"..now.."|71000"
assert(G.comparison(individual).changed and not G.comparison(individual).net)
WoWGoldProbeDB["S:6450"]="200|"..now.."|71000"
key.itemSuffix=1
event("ITEM_SEARCH_RESULTS_UPDATED",key)
assert(G.comparison(individual).blocked==1)
G.select(basket)
assert(G.comparison(basket).matched==0)
-- Discounts are character-specific, even though desktop exports are account-wide.
function GetMerchantNumItems() return 2 end
function GetMerchantItemLink(i) return "item:"..(i==1 and 2321 or 2320) end
C_MerchantFrame={GetItemInfo=function(i)
    return {price=99,stackCount=5,numAvailable=i==1 and -1 or 1,isPurchasable=true}
end}
event("MERCHANT_SHOW")
event("MERCHANT_CLOSED")
assert(WoWGoldCharacter.offers[2321]=="99|5|"..now.."|71000" and not WoWGoldCharacter.offers[2320])
reload()
assert(WoWGoldCharacter.offers[2321])
WoWGoldCharacter={}
login(false)
assert(not WoWGoldCharacter.offers[2321] and WoWGoldProbeDB["B:2321"])
-- Reproduce a profitable false positive from a matching old bundle and raw API.
-- Only an independent positive sell line may enter the published list.
fixture({[5530]="118:1360,",[2589]="1:25,",[991010]="1:100,",[991011]="1:50,",[991012]="1:20,"})
WoWGoldProbeDB={build="71000",["S:5530"]="125|"..now.."|71000",["S:2589"]="13|"..now.."|71000"}
login(false)
assert(#G.results==0 and G.sources[5530]=="refused")
ready[5530],ready[2589],ready[991010],ready[991011],ready[991012]=125,13,50,90,80
fakeTips[5530]={lines={{type=22}}}
fakeTips[991010]={lines={{type=22}}}
fakeTips[991011]={lines={{type=22},{type=11,price=89}}}
fakeTips[991012]={lines={{type=22},{type=11,price=80}}}
function issecretvalue(n) return n==80 end
assert(G.record(5530) and not G.eligibleSell(5530))
assert(G.record(991010) and G.record(991011) and not G.record(991012))
assert(G.record(2589))
G.recalculate()
drain()
assert(#G.results==1 and G.results[1].item==2589 and not G.results[1].first.verifiedInputs)
assert(G.sources[991010]=="noline" and G.sources[991011]=="mismatch" and G.sources[991012]=="pending")
assert(G.coverage.refused==1 and G.coverage.held==3 and G.coverage.usable==1)
local tip=C_TooltipInfo.GetItemByID
C_TooltipInfo.GetItemByID=function() error("no tooltip lookups on warm login") end
reload()
assert(#G.results==1 and G.eligibleSell(2589)==13 and not G.eligibleSell(991010))
C_TooltipInfo.GetItemByID=tip
issecretvalue=nil
-- A manual rejection immediately suppresses the live bill as well as future rankings.
local oldLot=G.results[1].best
SlashCmdList.WOWGOLDVENDORS("block 2589")
drain()
assert(#G.results==0 and G.comparison(oldLot)==nil)
G.select(oldLot)
assert(G.comparison(oldLot).changed)
reload()
assert(#G.results==0)
SlashCmdList.WOWGOLDVENDORS("unblock 2589")
drain()
assert(#G.results==1)
-- A matching tooltip cannot override an actual known rejection.
fakeTips[5530]=nil
assert(G.record(5530) and not G.eligibleSell(5530))
SlashCmdList.WOWGOLDVENDORS("unblock 5530")
assert(not G.eligibleSell(5530))
-- A single exact cash/inventory delta records stronger evidence than a tooltip.
local inBag=2
C_Container.GetContainerNumSlots=function(bag) return bag==0 and 1 or 0 end
C_Container.GetContainerItemInfo=function() if inBag>0 then return {itemID=2589,stackCount=inBag} end end
event("MERCHANT_SHOW")
event("MERCHANT_CLOSED")
assert(not WoWGoldProbeDB["M:2589"])
event("MERCHANT_SHOW")
inBag,cash=1,cash+13
event("MERCHANT_CLOSED")
assert(select(2,G.eligibleSell(2589))=="sold")
reload()
assert(G.results[1].best.verifiedInputs)
WoWGoldProbeDB["V:2589"]="match|13|13|"..now.."|70999"
assert(not G.eligibleSell(2589))
WoWGoldProbeDB["V:2589"]="match|13|13|"..(now+1).."|71000"
assert(not G.eligibleSell(2589))
WoWGoldProbeDB["V:2589"]="match|13|13|"..now.."|71000"
WoWGoldProbeDB["S:2589"]="14|"..now.."|71000"
assert(not G.eligibleSell(2589))
-- Block a profitable crafted output even if all of its inputs are usable.
fixture({[4304]="450:800,",[8150]="680:100,",[8153]="525:100,",[8169]="504:100,"})
WoWGoldCharacter.settings={minimum=10,goal=20,scope="Leatherworking"}
WoWGoldProbeDB["S:8212"]="11585|"..now.."|71000"
WoWGoldProbeDB["V:8212"]="noline|11585|0|"..now.."|71000"
login(false)
assert(#G.results==0 and G.sources[8212]=="noline")
WoWGoldProbeDB["V:8212"]="match|11585|11585|"..now.."|71000"
G.recalculate()
drain()
assert(#G.results==1 and G.results[1].item==8212)
assert(calls==4,"vendor checks must not initiate an auction request")
-- Exercise the normal UI defaults after an upgrade from old low thresholds.
tinyFixtures=false
fixture({[2589]="10:12000,"})
WoWGoldCharacter.settings={minimum=5,goal=100,limit=5000,hourly=1,scope="Direct"}
WoWGoldProbeDB["S:2589"]="13|"..now.."|71000"
WoWGoldProbeDB["V:2589"]="match|13|13|"..now.."|71000"
WoWGoldProbeDB["K:2589"]="20|71000"
cash=600000
login(false)
assert(G.config.minimum==20000 and G.config.hourly==50000 and G.config.limit==50000)
assert(G.results[1].pick.n==12000 and G.results[1].pick.net==36000)
SlashCmdList.WOWGOLD()
local boxes,buttons={},{}
for _,f in ipairs(frames) do
    if f.kind=="EditBox" then boxes[#boxes+1]=f end
    if f.kind=="Button" and f.value~="" then buttons[f.value]=f.scripts.OnClick end
end
assert(boxes[4]:GetText()=="5g" and boxes[5]:GetText()=="120")
boxes[4]:SetText("4g99s99c")
buttons.Recalculate()
assert(G.config.hourly==50000 and G.status:find("Enter amounts"))
boxes[4]:SetText("5g")
boxes[1]:SetText("1g99s99c")
buttons.Recalculate()
assert(G.config.minimum==20000 and G.status:find("Enter amounts"))
boxes[1]:SetText("2g")
boxes[5]:SetText("600")
buttons.Recalculate()
drain()
local ranked=G.results[1].pick
assert(ranked.ms==1800000 and ranked.rate==72000 and G.meetsFloors(ranked))
levels[2589]={{11,12000}}
event("COMMODITY_SEARCH_RESULTS_UPDATED",2589)
local updated=G.comparison(ranked)
assert(updated.net==24000 and updated.rate==48000 and updated.slow and not updated.below)
assert(G.compareText(ranked):find("LOW RATE"))
local captured
local output=print
print=function(s) captured=s end
SlashCmdList.WOWGOLDNEXT()
print=output
assert(captured:find("no longer qualifies"))
buttons["Rank: Gold/hour"]()
drain()
assert(G.config.rank=="best" and G.lotMode=="best")
boxes[5]:SetText("3600")
buttons.Recalculate()
drain()
assert(#G.results==0 and G.emptyReason:find("hourly"))
assert(calls==4,"rate or handling changes requested a fresh scan")
-- A labeled what-if run cannot leak into the character's shopping list.
cash=1200
G.config.setup=120
G.config.budget=900
G.recalculate()
drain()
assert(#G.results==0)
SlashCmdList.WOWGOLDPREVIEW("60g")
drain()
assert(G.previewBudget==600000 and #G.results==1 and G.meetsFloors(G.results[1].pick))
assert(G.status:find("1 match ") and not G.status:find("1 matches"))
for _,f in ipairs(frames) do
    if f.value=="Next material" or f.value=="Print full plan" or f.value=="Scan AH" then
        assert(f.enabled==false,"preview did not disable shopping/scan control")
    end
end
assert(cash==1200 and G.config.budget==900 and calls==4)
local lines={}
print=function(s) lines[#lines+1]=s end
SlashCmdList.WOWGOLDPLAN("1")
SlashCmdList.WOWGOLDNEXT()
G.printPlan(G.results[1].pick)
print=output
assert(#lines==3 and lines[1]:find("preview only") and lines[2]:find("preview only") and lines[3]:find("preview only"))
SlashCmdList.WOWGOLDPREVIEW("off")
drain()
assert(not G.previewBudget and #G.results==0 and G.config.budget==900)
SlashCmdList.WOWGOLDPREVIEW("60g")
drain()
reload()
assert(not G.previewBudget and #G.results==0 and G.config.budget==900 and calls==4)
print("In-game smoke checks passed")
