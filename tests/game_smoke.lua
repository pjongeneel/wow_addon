-- Run with Lua 5.1 from the project directory. No connection to a client.
local G,frames,queue={}, {}, {}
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
function CreateFrame()
    local o=object()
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
for line in io.lines(root.."WoWGoldProbe.toc") do
    local file=line:match("^([%w]+%.lua)")
    if file then assert(loadfile(root..file))("WoWGoldProbe",G) end
end
assert(#G.routes>1000)
event("PLAYER_LOGIN")
drain()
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
assert(not G.busy)
event("AUCTION_HOUSE_SHOW")
now=now+901
G.scan()
for _,p in ipairs(queue) do if p[1]==600 then p[2]() end end
assert(not G.busy and G.status:find("timed out"))
drain()
local x,ah,npc=G.quote(G.curve({[45]=3,[200]=8}),{100,2},6)
assert(x==290 and ah==2 and npc==4)
print("In-game smoke checks passed")
