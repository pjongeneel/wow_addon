-- Run in Lua 5.1. Synthetic events cover the database independently of an AH.
local G,handler,timers,clock,build={},nil,{},0,"71427"
local cached,requests={},{}
function GetBuildInfo() return "test",build end
function GetServerTime() return 100000+math.floor(clock) end
function CreateFrame()
    return {RegisterEvent=function() end,SetScript=function(_,_,f) handler=f end}
end
SlashCmdList={}
C_Timer={After=function(delay,f) timers[#timers+1]={clock+delay,f} end}
local function step()
    local i=1
    for j,t in ipairs(timers) do if t[1]<timers[i][1] then i=j end end
    local nextEvent=table.remove(timers,i)
    clock=nextEvent[1]
    nextEvent[2]()
end
local function drain()
    local turns=0
    while #timers>0 do
        step()
        turns=turns+1
        assert(turns<2000,"runaway worker")
    end
end
C_Item={
    GetItemInfo=function(id)
        if cached[id]~=nil then return "Test",nil,nil,nil,nil,nil,nil,nil,nil,nil,cached[id] end
    end,
    RequestLoadItemDataByID=function(id)
        requests[id]=(requests[id] or 0)+1
        if id==6 then return end
        C_Timer.After(0.05,function()
            if id==5 and requests[id]<3 then handler(nil,"ITEM_DATA_LOAD_RESULT",id,false) return end
            cached[id]=id*10
            handler(nil,"ITEM_DATA_LOAD_RESULT",id,true)
        end)
    end
}
Enum={TooltipDataLineType={SellPrice=11}}
C_TooltipInfo={GetItemByID=function(id)
    return {id=id,lines={{type=22},{type=11,price=cached[id] or G.vendor[id] or 0}}}
end}
local function login()
    timers={}
    G={vendor={},verifiedVendor={[1]=11,[2]=0},vendorBuild="71427",hold={},recipes={},items={}}
    for i=1,40 do G.vendor[i]=i*10 end
    assert(loadfile("addon/WoWGoldProbe/Probe.lua"))("WoWGoldProbe",G)
    handler(nil,"PLAYER_LOGIN")
end
WoWGoldProbeDB={build=build,["S:1"]="0|99999|71427",lastScan=90000}
WoWGoldCharacter={build=build,scan={stamp=99900}}
login()
step()
assert(G.sell(1)==0 and G.sell(2)==0 and not requests[1] and not requests[2])
G.vendorControl("pause")
drain()
local previousTimeouts=requests[6] or 0
assert(G.vendorPaused() and G.vendorState.client>1 and G.vendorState.client<40)
login()
drain()
assert(G.vendorPaused() and G.vendorState.client>1 and not requests[40])
G.vendorControl("resume")
drain()
assert(G.vendorState.failed==1 and G.vendorState.client==38 and G.vendorState.bundled==1)
assert(requests[5]==3 and requests[6]==previousTimeouts+3 and requests[3]==1)
assert(WoWGoldProbeDB.lastScan==90000 and WoWGoldCharacter.scan.stamp==99900)
local timedOut=requests[6]
login()
drain()
assert(requests[6]==timedOut and G.vendorState.failed==1 and not G.vendorState.running)
assert(G.savedSell(6)==nil and WoWGoldProbeDB.vendors.deferred[6])
G.vendorControl("retry")
drain()
assert(requests[6]==timedOut+3 and requests[3]==1)
cached[6]=60
handler(nil,"ITEM_DATA_LOAD_RESULT",6,true)
drain()
assert(G.vendorState.failed==0 and G.savedSell(6)==60 and not WoWGoldProbeDB.vendors.deferred[6])
cached={}
login()
drain()
assert(not requests[2] and requests[3]==1 and G.vendorState.client==39)
G.discoverVendor(100)
drain()
assert(G.savedSell(100)==1000 and G.vendorState.total==41)
cached[1]=99
cached[6]=60
SlashCmdList.WOWGOLDVENDORS("1")
drain()
assert(G.savedSell(1)==99 and requests[3]==1)
G.vendorControl("reverify")
step()
G.vendorControl("pause")
drain()
login()
G.vendorControl("resume")
drain()
assert(not next(WoWGoldProbeDB.vendors.recheck) and G.vendorState.client==41)
assert(requests[2]==1 and requests[3]==2)
build="71428"
login()
assert(G.sell(2)==nil and G.sell(1)==nil and G.hold[1] and WoWGoldProbeDB.lastScan==90000)
drain()
assert(G.savedSell(100)==1000 and G.vendorState.total==41)
print("Vendor database smoke checks passed")

-- Exercise the complete distributed catalog, using synthetic payouts only for
-- gaps. A second login must not load a single previously resolved item.
local function fullLogin()
    timers={}
    G={items={}}
    for _,file in ipairs({"Catalog","VendorPrices","Probe"}) do
        assert(loadfile("addon/WoWGoldProbe/"..file..".lua"))("WoWGoldProbe",G)
    end
    handler(nil,"PLAYER_LOGIN")
end
build="71427"
WoWGoldProbeDB=nil
local lookups=0
C_Item.GetItemInfo=function(id)
    lookups=lookups+1
    return "Fixture",nil,nil,nil,nil,nil,nil,nil,nil,nil,G.vendor[id] or 0
end
fullLogin()
G.busy=true
step()
assert(lookups==0)
G.busy=false
function InCombatLockdown() return true end
step()
assert(lookups==0)
function InCombatLockdown() return false end
drain()
local n,saved=0,0
for id in pairs(G.vendor) do
    n=n+1
    if G.vendorBuild==build and G.verifiedVendor[id]~=nil then
        saved=saved+1
        if G.verifiedVendor[id]==0 then
            assert(G.sell(id)==0 and G.savedSell(id)==nil)
        else
            assert(G.savedSell(id)==G.vendor[id],"positive metadata bypassed the screen")
        end
    else
        assert(G.savedSell(id)==G.vendor[id])
    end
end
assert(n>8000 and G.vendorState.total>=n and G.vendorState.failed==0)
assert(lookups==G.vendorState.client and G.vendorState.client+G.vendorState.bundled==G.vendorState.total)
local count=lookups
fullLogin()
drain()
assert(lookups==count and not G.vendorState.running)
assert(G.eligibleSell(5530)==nil and G.eligibleSell(4358)==30)
print("Full catalog replay passed",n,"catalog entries",saved,"with bundle data",count,"simulated calls, zero on reload")
