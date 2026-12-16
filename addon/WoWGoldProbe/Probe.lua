-- Read-only: no trade, sale, craft, input simulation or AH query calls.
local addon, shared = ...
local frame = CreateFrame("Frame")
local pending, requested, count, loaded = {}, {}, 0, false
local _, build = GetBuildInfo()
build = tostring(build)
local function readable(value)
    return not issecretvalue or not issecretvalue(value)
end

shared.readable = readable

-- Same-build checks are reusable across scans and characters, including zero.
function shared.savedSell(id)
    local row = WoWGoldProbeDB["S:"..id]
    if type(row) ~= "string" then return end
    local price, ts, version = row:match("^(%d+)|(%d+)|(%d+)$")
    if version == build and tonumber(ts)>0 and tonumber(ts)<=GetServerTime() and tonumber(price)<2^53 then
        return tonumber(price)
    end
    -- A future or malformed record must not silently become usable later.
    WoWGoldProbeDB["S:"..id]=nil
end

local function record(id)
    local name, _, _, _, _, _, _, _, _, _, payout = C_Item.GetItemInfo(id)
    if not readable(name) or not readable(payout) or not name or type(payout) ~= "number" or payout < 0 or payout >= 2^53 or payout ~= math.floor(payout) then return false end
    WoWGoldProbeDB["S:" .. id] = string.format("%.0f|%d|%s",payout,GetServerTime(),build)
    count = count + 1
    pending[id],requested[id] = nil,nil
    return true
end
shared.record = record

-- Register before requesting. An already cached item can complete synchronously.
-- Share work with desktop watchlists. Only successful, readable responses persist.
function shared.requestSell(id)
    if shared.savedSell(id) ~= nil or pending[id] then return end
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

function shared.waitingForSell(id) return pending[id] ~= nil end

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
    shared.build = build
    -- A prior build can have stale prices even within a few hours.
    if WoWGoldProbeDB.build ~= build then
        WoWGoldProbeDB = {build=build}
    end
    if not shared.snapshot or GetServerTime() - shared.snapshot > (shared.maxAge or 7200) then
        shared.items = {}
    end
    local cursor = 1
    local function tick()
        local id = shared.items[cursor]
        if not id then
            C_Timer.After(2, function()
                print("WoWGold ready. Use /wgscan at the Alliance AH, or /wg for the panel.")
            end)
            return
        end
        cursor = cursor + 1
        shared.requestSell(id)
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
                    if pending[id]==request and shared.savedSell(id)==nil then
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
        local checked,ref=shared.savedSell(id),shared.vendor[id]
        local source=checked~=nil and (ref~=nil and ref~=checked and "conflict, using client" or "checked")
            or shared.hold[id] and "held" or ref~=nil and "estimate" or "missing"
        local function value(p) return p and shared.coins(p) or "unknown" end
        print("WoWGold #"..id.."   "..source.."   Client "..value(checked).."   Catalog "..value(ref))
        return
    end
    print("WoWGold: "..count.." NPC checks this session. "..(shared.status or ""))
    if shared.coverage then print(shared.coverageText) end
    print("Inspect a payout with /wgcheck ITEM_ID. Retry missing and qualifying estimates with /wgverify.")
end
