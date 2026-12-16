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
        local t=table.remove(queue,1)
        if t[1]<600 then t[2]() end
        n=n+1
        assert(n<50000,"runaway timer")
    end
end
local function object()
    local o={visible=true,events={},scripts={},value=""}
    for name in ("SetSize SetPoint SetFrameStrata SetClampedToScreen EnableMouse SetMovable RegisterForDrag SetBackdrop SetBackdropColor SetBackdropBorderColor SetWidth SetHeight SetJustifyH SetJustifyV SetSpacing SetAutoFocus SetNumeric SetMaxLetters SetColorTexture SetAllPoints SetHighlightTexture"):gmatch("%S+") do
        o[name]=function() end
    end
    function o:Show() self.visible=true end
    function o:Hide() self.visible=false end
    function o:IsShown() return self.visible end
    function o:SetText(v) self.value=v end
    function o:GetNumber() return tonumber(self.value) or 0 end
    function o:SetScript(ev,fn) self.scripts[ev]=fn end
    function o:RegisterEvent(ev) self.events[ev]=true end
    function o:CreateFontString() return object() end
    function o:CreateTexture() return object() end
    return o
end
function CreateFrame(_,name)
    local o=object()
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
C_Item={GetItemInfo=function(id)
    return "Item "..id,nil,nil,nil,nil,nil,nil,nil,nil,nil,payouts[id] or 0
end, RequestLoadItemDataByID=function() end}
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
local function login(reload)
    G, frames, queue, UISpecialFrames, SlashCmdList = {}, {}, {}, {}, {}
    for line in io.lines(root.."WoWGoldProbe.toc") do
        local file=line:match("^([%w]+%.lua)")
        if file then assert(loadfile(root..file))("WoWGoldProbe",G) end
    end
    assert(#G.routes>1000)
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
G.recalculate()
drain()
assert(#G.results==0 and G.scanTime==stamp and calls==1,"recalculate ignored changed vendor value")
payouts[8212]=11585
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
G.recalculate()
drain()
assert(G.results[1].best.n==198 and G.results[1].best.net==360)
G.config.scope="Learned"
G.config.minimum=20000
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
print("In-game smoke checks passed")
