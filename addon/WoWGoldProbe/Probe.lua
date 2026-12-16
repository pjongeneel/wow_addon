-- Read-only: no trade, sale, craft, input simulation or AH query calls.
local addon, shared = ...
local frame = CreateFrame("Frame")
local pending, count, loaded = {}, 0, false
local _, build = GetBuildInfo()
build = tostring(build)
local function readable(value)
    return not issecretvalue or not issecretvalue(value)
end

local function record(id)
    local name, _, _, _, _, _, _, _, _, _, payout = C_Item.GetItemInfo(id)
    if not readable(name) or not readable(payout) or not name or type(payout) ~= "number" or payout < 0 then return false end
    WoWGoldProbeDB["S:" .. id] = string.format("%d|%d|%s",payout,GetServerTime(),build)
    count = count + 1
    pending[id] = nil
    return true
end
shared.record = record

local function begin()
    if loaded then return end
    loaded = true
    WoWGoldProbeDB = WoWGoldProbeDB or {}
    WoWGoldCharacter = WoWGoldCharacter or {}
    if WoWGoldCharacter.build ~= build then
        WoWGoldCharacter.known = {}
        WoWGoldCharacter.build = build
    end
    WoWGoldCharacter.known = WoWGoldCharacter.known or {}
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
        local saved = WoWGoldProbeDB["S:" .. id]
        local ts = saved and tonumber(saved:match("^%d+|(%d+)|"))
        if ts and GetServerTime()-ts < 3600 then
            count = count + 1
        elseif not record(id) then
            pending[id] = true
            C_Item.RequestLoadItemDataByID(id)
        end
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
                WoWGoldProbeDB["B:" .. id] = string.format("%d|%d|%d|%s",
                    info.price,info.stackCount,GetServerTime(),build)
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
        if pending[id] and success then record(id) end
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
SlashCmdList.WOWGOLDPROBE = function()
    print("WoWGold: " .. count .. " NPC price checks this session. " .. (shared.status or ""))
end
