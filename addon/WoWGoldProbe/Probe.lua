-- Read-only: no trade, sale, craft, input simulation or AH query calls.
local _, G = ...
local frame = CreateFrame("Frame")
local pending, requested, count, loaded = {}, {}, 0, false
local _, build = GetBuildInfo()
build = tostring(build)
local function readable(value)
    return not issecretvalue or not issecretvalue(value)
end

G.readable = readable

-- Same-build checks are reusable across scans and characters, including zero.
function G.savedSell(id)
    local row = WoWGoldProbeDB["S:"..id]
    if type(row) ~= "string" then return end
    local price, ts, version = row:match("^(%d+)|(%d+)|(%d+)$")
    if version == build and tonumber(ts)>0 and tonumber(ts)<=GetServerTime() and tonumber(price)<2^53 then
        return tonumber(price)
    end
    -- A future or malformed record must not silently become usable later.
    WoWGoldProbeDB["S:"..id]=nil
end

-- Raw item metadata, never sufficient on its own to approve a vendor route.
function G.sell(id)
    local price=G.savedSell(id)
    if price~=nil then return price,"client" end
    if G.vendorBuild==build and G.verifiedVendor[id]~=nil then
        return G.verifiedVendor[id],"bundled"
    end
end

-- S records are raw prices. V records are separate, build-scoped tooltip
-- observations. A sale match (M) records stronger, independent evidence.
local db, state, scheduled
local refused = {[5530]=true} -- Blinding Powder: 125c in item data, refused by merchants.
local reasons = {
    match="tooltip agrees", sold="sale observed", zero="zero price",
    refused="merchant refused", noline="no Sell Price line", mismatch="price mismatch",
    pending="tooltip pending", failed="lookup unavailable", refresh="refresh pending",
}
local function loadCheck(id,price)
    local row=WoWGoldProbeDB["V:"..id]
    if type(row)~="string" then return end
    local kind,raw,tip,stamp,version=row:match("^(%a+)|(%d+)|(%d+)|(%d+)|(%d+)$")
    if version~=build or tonumber(raw)~=price or tonumber(stamp)<=0 or tonumber(stamp)>GetServerTime() then return end
    tip=tonumber(tip)
    if tip>=2^53 then return end
    if (kind=="match" and tip>0 and tip==price) or (kind=="zero" and price==0 and tip==0) or
       (kind=="noline" and tip==0) or (kind=="mismatch" and tip~=price) then
        return kind,tip
    end
end
local function saleMatched(id,price)
    local row=WoWGoldProbeDB["M:"..id]
    if type(row)~="string" then return false end
    local p,t,v=row:match("^(%d+)|(%d+)|(%d+)$")
    return v==build and tonumber(p)==price and tonumber(t)>0 and tonumber(t)<=GetServerTime()
end

-- The only gate for publishing a positive NPC price. A check is specific
-- to the raw price as well as the build. Never fall back to the catalog here.
function G.eligibleSell(id)
    if refused[id] or WoWGoldProbeDB["X:"..id]==build then return nil,"refused" end
    if db and db.recheck[id] then return nil,"refresh" end
    local price=G.sell(id)
    if price==0 then return nil,"zero" end
    local kind=loadCheck(id,price)
    if kind=="match" then return price,saleMatched(id,price) and "sold" or "match" end
    return nil,kind or (db and db.deferred[id] and "failed" or "pending")
end

-- Query the structured, unowned item tooltip, without showing a frame.
-- Missing data and restricted values must never turn into an approval.
local function inspect(id,price)
    if price==0 then return "zero",0 end
    local lineType=Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.SellPrice
    if not lineType or not C_TooltipInfo or not C_TooltipInfo.GetItemByID then return end
    local data=C_TooltipInfo.GetItemByID(id)
    if not readable(data) or type(data)~="table" or not readable(data.lines) or
       type(data.lines)~="table" or not data.lines[1] then return end
    if not readable(data.id) or (data.id and data.id~=id) then return end
    local amount
    for _,line in ipairs(data.lines) do
        if not readable(line.type) then return end
        if line.type==lineType then
            local value=line.price
            if not readable(value) or type(value)~="number" or value<0 or value>=2^53 or
               value~=math.floor(value) or (amount and amount~=value) then return end
            if not readable(line.maxPrice) or (line.maxPrice and line.maxPrice>0 and line.maxPrice~=value) then return end
            amount=value
        end
    end
    if not amount then return "noline",0 end
    return amount==price and "match" or "mismatch",amount
end

-- Account data is reset on build changes. On older caches, resolve the
-- stack size lazily only for outputs that could clear the profit minimum.
local function rememberStack(id,size)
    if readable(size) and type(size)=="number" and size>=1 and size<2^31 and size==math.floor(size) then
        WoWGoldProbeDB["K:"..id]=string.format("%d|%s",size,build)
        return size
    end
end
function G.stackSize(id)
    local row=WoWGoldProbeDB["K:"..id]
    if type(row)=="string" then
        local n,v=row:match("^(%d+)|(%d+)$")
        if v==build and tonumber(n)>0 and tonumber(n)<2^31 then return tonumber(n) end
    end
    local ok,_,_,_,_,_,_,_,size=pcall(C_Item.GetItemInfo,id)
    if ok then return rememberStack(id,size) end
end
local function record(id)
    local ok, name, _, _, _, _, _, _, size, _, _, payout = pcall(C_Item.GetItemInfo,id)
    if not ok or not readable(name) or not readable(payout) or not name or type(payout) ~= "number" or payout < 0 or payout >= 2^53 or payout ~= math.floor(payout) then return false end
    rememberStack(id,size)
    local stamp=GetServerTime()
    WoWGoldProbeDB["S:" .. id] = string.format("%.0f|%d|%s",payout,stamp,build)
    local success,kind,tip=pcall(inspect,id,payout)
    if not success or not kind then
        WoWGoldProbeDB["V:"..id]=nil
        return false
    end
    WoWGoldProbeDB["V:"..id]=string.format("%s|%.0f|%.0f|%d|%s",kind,payout,tip,stamp,build)
    count = count + 1
    G.vendorRecorded(id,payout)
    pending[id],requested[id] = nil,nil
    return true
end
G.record = record

-- Register before requesting. An already cached item can complete synchronously.
-- Share work with desktop watchlists. Only successful, readable responses persist.
function G.requestSell(id,force)
    if pending[id] then return end
    if not force then
        local price=G.sell(id)
        if price==0 or loadCheck(id,price) or db and db.deferred[id] then return end
    end
    if record(id) or not C_Item.RequestLoadItemDataByID then return end
    local request = {}
    pending[id],requested[id] = request,true
    if not pcall(C_Item.RequestLoadItemDataByID,id) then
        pending[id],requested[id] = nil,nil
        return
    end
    C_Timer.After(5,function()
        if pending[id] == request then pending[id] = nil end
    end)
end

function G.waitingForSell(id) return pending[id] ~= nil end

-- Account-wide, build-specific NPC payouts. This worker never queries the AH.
G.verifiedVendor=G.verifiedVendor or {}
local function valid(id)
    return type(id)=="number" and id>0 and id<2147483648 and id==math.floor(id)
end

local function schedule(delay)
    if scheduled or db.paused then return end
    scheduled=true
    C_Timer.After(delay,function()
        scheduled=false
        if not db.paused then G.vendorTick() end
    end)
end

local function add(id)
    if not valid(id) or state.ids[id] then return end
    state.ids[id]=true
    state.total=state.total+1
    state.queue[#state.queue+1]=id
end

-- Keep new IDs from any scope, including listings absent from the release.
function G.discoverVendor(id)
    if not db or not valid(id) or state.ids[id] then return end
    db.extra[id]=true
    add(id)
    state.running=true
    schedule(0.1)
end

local function classify(id,price,source)
    local previous=state.classes[id]
    if previous then state[previous]=state[previous]-1 end
    if state.conflict[id] then state.conflicts=state.conflicts-1 end
    local ref=G.vendor[id]
    state.conflict[id]=price~=nil and ref~=nil and price~=ref
    if state.conflict[id] then state.conflicts=state.conflicts+1 end
    local previousResult=state.result[id]
    if previousResult then state.totals[previousResult]=state.totals[previousResult]-1 end
    local _,result=G.eligibleSell(id)
    state.result[id]=result
    state.totals[result]=(state.totals[result] or 0)+1
    state.classes[id]=source
    state[source]=state[source]+1
end

function G.vendorRecorded(id,price)
    if not db then return end
    G.discoverVendor(id)
    db.recheck[id],db.deferred[id]=nil,nil
    classify(id,price,"client")
    state.changed=true
    state.active[id]=nil
    if not state.running and not db.paused then schedule(0.2) end
end

local function start(force)
    state={ids={},queue={},cursor=1,active={},attempts={},classes={},conflict={},result={},totals={},
        total=0,client=0,bundled=0,conflicts=0,failed=0,running=true}
    G.vendorState=state
    -- Calibration examples and explicit refreshes go first.
    for id in pairs(db.recheck) do add(id) end
    for _,id in ipairs({5530,2589,4358}) do if G.vendor[id]~=nil then add(id) end end
    for id in pairs(G.vendor) do add(id) end
    for id,price in pairs(G.verifiedVendor) do
        add(id)
        -- A known conflict should stay on hold after a patch until checked again.
        if G.vendor[id]~=nil and price~=G.vendor[id] then G.hold[id]=true end
    end
    for id in pairs(G.hold) do add(id) end
    for _,r in pairs(G.recipes) do
        add(r[1])
        for i=1,#r[4],2 do add(r[4][i]) end
    end
    for key in pairs(WoWGoldProbeDB) do
        if type(key)=="string" then
            local id=tonumber(key:match("^S:(%d+)$"))
            if valid(id) then
                if not state.ids[id] then db.extra[id]=true end
                add(id)
            end
        end
    end
    for id in pairs(db.extra) do add(id) end
    -- Count cached IDs before issuing requests, so progress survives a
    -- pause or reload even when checked IDs are scattered through the list.
    local work={}
    for _,id in ipairs(state.queue) do
        if force then db.recheck[id]=true end
        if db.recheck[id] then WoWGoldProbeDB["V:"..id]=nil end
        local price,source=G.sell(id)
        if (price==0 or loadCheck(id,price)) and not db.recheck[id] then
            classify(id,price,source)
        elseif db.deferred[id] then
            classify(id,nil,"failed")
        else
            work[#work+1]=id
        end
    end
    state.queue=work
    state.running=#work>0
    if state.running then schedule(0.25) end
end

function G.startVendors()
    local account=WoWGoldProbeDB
    db=account.vendors or {}
    account.vendors=db
    db.extra=db.extra or {}
    db.recheck=db.recheck or {}
    db.deferred=db.deferred or {}
    account.screenVersion=1
    start(false)
end

local function retry(id)
    if state.attempts[id]<3 then
        state.queue[#state.queue+1]=id
    else
        -- This is not a zero payout. A late response, manual retry or new
        -- game build can still resolve it. Avoid retry storms on login.
        db.deferred[id],db.recheck[id]=true,nil
        classify(id,nil,"failed")
        state.changed=true
    end
end

-- Work in small batches, giving foreground scan and pricing jobs priority.
-- Request completion can happen synchronously, through an event or after timeout.
function G.vendorTick()
    if db.paused then return end
    if G.busy or (InCombatLockdown and InCombatLockdown()) then schedule(1) return end
    state.running=true
    local outstanding=0
    for id in pairs(state.active) do
        if G.waitingForSell(id) then outstanding=outstanding+1
        else state.active[id]=nil retry(id) end
    end
    local sent,visited=0,0
    local deadline=debugprofilestop and debugprofilestop()+3
    while state.cursor<=#state.queue and visited<200 and sent<8 and outstanding<32 do
        if visited>0 and deadline and debugprofilestop()>=deadline then break end
        local id=state.queue[state.cursor]
        state.cursor=state.cursor+1
        visited=visited+1
        local price,source=G.sell(id)
        if (price==0 or loadCheck(id,price)) and not db.recheck[id] then
            if not state.classes[id] then classify(id,price,source) end
        else
            state.attempts[id]=(state.attempts[id] or 0)+1
            state.active[id]=true
            G.requestSell(id,db.recheck[id])
            sent=sent+1
            if state.active[id] then outstanding=outstanding+1 end
        end
    end
    if state.cursor<=#state.queue or next(state.active) then
        schedule(sent==0 and outstanding==0 and 0 or 0.10)
    else
        state.running=false
        if state.changed and G.books and GetServerTime()-G.scanTime<G.scanLifetime then
            state.changed=false
            G.recalculate()
        end
        if G.refresh then G.refresh() end
    end
end

function G.vendorStatus()
    if not state then return "NPC database loading" end
    local done=state.client+state.bundled
    local mode=db.paused and "Paused" or state.running and "Checking" or "Done"
    local t=state.totals
    local eligible=(t.match or 0)+(t.sold or 0)
    return string.format("%s  %d/%d   %d usable   %d excluded   %d unresolved",mode,done+state.failed,state.total,
        eligible,done-eligible,state.failed)
end
function G.vendorControl(command)
    if not db then return end
    if command=="pause" then db.paused=true
    elseif command=="resume" then
        db.paused=false
        if state.running or state.changed then schedule(0) end
    elseif command=="reverify" or command=="retry" then
        db.paused=false
        db.deferred={}
        if command=="retry" then
            for id,reason in pairs(state.result) do
                if reason=="noline" or reason=="mismatch" then db.recheck[id]=true end
            end
        end
        start(command=="reverify")
    elseif command~="" then
        print("WoWGold: /wgvendors [pause, resume, retry, reverify] or /wgvendors [block, unblock] ITEM_ID")
        return
    end
    if G.refresh then G.refresh() end
    print("WoWGold NPC database: "..G.vendorStatus())
    local t=state.totals
    print("Build "..G.build.."   "..(t.match or 0).." tooltip   "..(t.sold or 0).." sale observed   "..(t.zero or 0).." zero")
    print((t.refused or 0).." refused   "..(t.noline or 0).." no price line   "..(t.mismatch or 0).." mismatches   "..state.failed.." unresolved")
    if state.failed>0 then print("Unresolved IDs are saved. Use /wgvendors retry to check them again.") end
end
function G.vendorPaused() return db and db.paused end
SLASH_WOWGOLDVENDORS1="/wgvendors"
SlashCmdList.WOWGOLDVENDORS=function(message)
    local cmd=(message or ""):lower():match("^%s*(.-)%s*$")
    local action,key=cmd:match("^(%a+)%s+(%d+)$")
    local id=tonumber(key or cmd)
    if valid(id) and (action=="block" or action=="unblock") then
        if refused[id] and action=="unblock" then print("WoWGold: known merchant refusal. Still blocked.") return end
        WoWGoldProbeDB["X:"..id]=action=="block" and build or nil
        local p=G.sell(id)
        if state.classes[id] then classify(id,p,state.classes[id]) end
        print("WoWGold: #"..id.." "..(action=="block" and "blocked" or "manual block removed"))
        if G.books and not G.busy then G.recalculate() end
        return
    end
    if not action and valid(id) then
        G.discoverVendor(id)
        db.recheck[id],db.deferred[id]=true,nil
        start(false)
        print("WoWGold: queued NPC recheck for #"..id..". Inspect with /wgcheck "..id)
    else G.vendorControl(cmd) end
end

local function begin()
    if loaded then return end
    loaded = true
    WoWGoldProbeDB = WoWGoldProbeDB or {}
    WoWGoldCharacter = WoWGoldCharacter or {}
    if WoWGoldCharacter.build ~= build then
        WoWGoldCharacter.known, WoWGoldCharacter.ranges, WoWGoldCharacter.offers = {}, {}, {}
        WoWGoldCharacter.learned = {}
        WoWGoldCharacter.build = build
    end
    WoWGoldCharacter.known = WoWGoldCharacter.known or {}
    WoWGoldCharacter.ranges = WoWGoldCharacter.ranges or {}
    WoWGoldCharacter.offers = WoWGoldCharacter.offers or {}
    WoWGoldCharacter.learned = WoWGoldCharacter.learned or {}
    G.build = build
    -- A prior build can have stale prices even within a few hours.
    if WoWGoldProbeDB.build ~= build then
        local old=WoWGoldProbeDB.vendors or {}
        local prior=WoWGoldProbeDB
        WoWGoldProbeDB = {build=build,vendors={extra=old.extra,paused=old.paused},
            lastScan=prior.lastScan,serial=prior.serial}
        for key,row in pairs(prior) do
            if type(key)=="string" and key:match("^L:%d+$") then WoWGoldProbeDB[key]=row end
        end
    end
    G.startVendors()
    if not G.snapshot or GetServerTime() - G.snapshot > (G.maxAge or 7200) then
        G.items = {}
    end
    local cursor = 1
    local function tick()
        local id = G.items[cursor]
        if not id then
            C_Timer.After(2, function()
                print("WoWGold 0.5.4 ready. Use /wgscan at the Alliance AH, or /wg for the panel.")
            end)
            return
        end
        cursor = cursor + 1
        G.requestSell(id)
        C_Timer.After(0.12,tick)
    end
    tick()
end

local function merchant()
    if not loaded or not C_MerchantFrame or not GetMerchantNumItems or not GetMerchantItemLink then return end
    for index=1,GetMerchantNumItems() do
        local info = C_MerchantFrame.GetItemInfo(index)
        if info and readable(info.price) and info.isPurchasable and info.numAvailable == -1
            and not info.hasExtendedCost and (not info.currencyID or info.currencyID == 0)
            and (not info.spellID or info.spellID == 0)
            and info.price > 0 and info.stackCount > 0 then
            local link = GetMerchantItemLink(index)
            local id = readable(link) and link and tonumber(link:match("item:(%d+)"))
            if id then
                -- Merchant discounts belong to the visiting character.
                local row = string.format("%.0f|%d|%d|%s",
                    info.price,info.stackCount,GetServerTime(),build)
                WoWGoldCharacter.offers[id] = row
                WoWGoldProbeDB["B:" .. id] = row
            end
        end
    end
end

-- Keep observations separate. Session cash changes are never apportioned
-- across purchases or treated as realized profit.
local function log(kind, id, qty, cash)
    if not loaded or not readable(id) or not readable(qty) or not readable(cash) then return end
    local seq = (WoWGoldProbeDB.serial or 0) + 1
    WoWGoldProbeDB.serial = seq
    WoWGoldProbeDB["L:" .. (seq % 1000)] = string.format("%s|%d|%d|%d|%d|%d",
        kind,id,qty,cash,GetServerTime(),seq)
end

local function bags()
    local counts, prices = {}, {}
    for b=0,(NUM_TOTAL_EQUIPPED_BAG_SLOTS or 5) do
        for slot=1,C_Container.GetContainerNumSlots(b) do
            local info = C_Container.GetContainerItemInfo(b,slot)
            if info then
                local id, qty = info.itemID, info.stackCount
                if not readable(id) or not readable(qty) or not id or not qty then return nil end
                counts[id] = (counts[id] or 0) + qty
                local price = select(11,C_Item.GetItemInfo(id))
                if readable(price) then prices[id] = price end
            end
        end
    end
    return counts,prices
end

local auctionCash, merchantCash, startItems, startPrices
local function finishMerchant()
    local old = merchantCash
    merchantCash = nil
    local money = GetMoney()
    if not old or not readable(money) then return end
    local delta = money - old
    if delta == 0 then return end
    log("merchant_cash",0,0,delta)
    if delta < 0 or not startItems then return end
    local after = bags()
    if not after then return end
    for id, qty in pairs(after) do
        if qty > (startItems[id] or 0) then return end
    end
    local sum = 0
    for id, qty in pairs(startItems) do
        local lost = qty - (after[id] or 0)
        if lost > 0 then
            if not startPrices[id] or startPrices[id] <= 0 then return end
            sum = sum + lost*startPrices[id]
        end
    end
    if delta ~= sum then return end
    for id, qty in pairs(startItems) do
        local lost = qty - (after[id] or 0)
        if lost > 0 then
            -- Only a single distinct output can earn a persistent sale label.
            if lost*startPrices[id]==delta then
                WoWGoldProbeDB["M:"..id]=string.format("%.0f|%d|%s",startPrices[id],GetServerTime(),build)
            end
            log("sale_match",id,lost,lost*startPrices[id])
            record(id)
        end
    end
end

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("ITEM_DATA_LOAD_RESULT")
frame:RegisterEvent("MERCHANT_SHOW")
frame:RegisterEvent("MERCHANT_UPDATE")
frame:RegisterEvent("MERCHANT_CLOSED")
frame:RegisterEvent("AUCTION_HOUSE_SHOW")
frame:RegisterEvent("AUCTION_HOUSE_CLOSED")
frame:RegisterEvent("COMMODITY_PURCHASED")
frame:RegisterEvent("ITEM_PURCHASED")
frame:RegisterEvent("TRADE_SKILL_ITEM_CRAFTED_RESULT")
frame:SetScript("OnEvent",function(_,event,id,success)
    if event == "PLAYER_LOGIN" then
        begin()
    elseif not loaded then
        return
    elseif event == "ITEM_DATA_LOAD_RESULT" then
        -- An event after the wait deadline is still useful on Recalculate.
        if readable(id) and requested[id] then
            requested[id]=nil
            if not success then
                pending[id]=nil
            elseif not record(id) then
                local request=pending[id]
                C_Timer.After(0.1,function()
                    if pending[id]==request then
                        pending[id]=nil
                        record(id)
                    end
                end)
            end
        end
    elseif event == "MERCHANT_SHOW" then
        local funds = GetMoney()
        merchantCash = readable(funds) and funds or nil
        startItems,startPrices = bags()
        merchant()
    elseif event == "MERCHANT_UPDATE" then
        merchant()
    elseif event == "MERCHANT_CLOSED" then
        finishMerchant()
        startItems,startPrices = nil,nil
    elseif event == "AUCTION_HOUSE_SHOW" then
        local funds = GetMoney()
        auctionCash = readable(funds) and funds or nil
    elseif event == "AUCTION_HOUSE_CLOSED" then
        local funds = GetMoney()
        if auctionCash and readable(funds) and funds ~= auctionCash then
            log("auction_cash",0,0,funds-auctionCash)
        end
        auctionCash = nil
    elseif event == "COMMODITY_PURCHASED" then
        log("commodity",id,success,0)
    elseif event == "ITEM_PURCHASED" then
        log("item",id,1,0)
    elseif event == "TRADE_SKILL_ITEM_CRAFTED_RESULT" then
        local data = id
        if data and readable(data.itemID) and readable(data.quantity) and data.itemID and data.quantity then
            log("crafted",data.itemID,data.quantity,0)
        end
    end
end)

SLASH_WOWGOLDPROBE1 = "/wgcheck"
SlashCmdList.WOWGOLDPROBE = function(message)
    local id=tonumber(message)
    if id and id>0 and id==math.floor(id) then
        local checked,origin=G.sell(id)
        local ref=G.vendor[id]
        local source=origin or G.hold[id] and "held" or ref~=nil and "estimate" or "missing"
        if checked~=nil and ref~=nil and ref~=checked then source=source.." / conflict" end
        local function value(p) return p and G.coins(p) or "unknown" end
        local eligible,result=G.eligibleSell(id)
        local kind,tip=loadCheck(id,checked)
        local tooltip=kind=="noline" and "no sell line" or checked==0 and "not required" or value(tip)
        print("WoWGold #"..id.."   "..(eligible and "Eligible" or "HELD").." / "..reasons[result])
        print("Item data "..value(checked).." ("..source..")   Tooltip "..tooltip.."   Catalog "..value(ref))
        return
    end
    print("WoWGold: "..count.." NPC checks this session. "..(G.status or ""))
    if G.coverage then print(G.coverageText) end
    print("NPC database: "..G.vendorStatus())
    print("Inspect prices with /wgcheck ITEM_ID. Retry held tooltips with /wgverify.")
end
