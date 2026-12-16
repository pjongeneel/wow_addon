-- Chat-only plan viewer. Observe results of searches the player performs.
local _, data = ...
data.scanLifetime = 2*60*60
local plans = data.plans or {}
local current, cursor, prices = nil, 0, {}
function data.publish(nextPlans,stamp)
    plans, data.snapshot, data.maxAge = nextPlans, stamp, data.scanLifetime
    current, cursor, prices = nil, 0, {}
end
function data.select(lot)
    current,cursor,prices = lot,0,{}
end

local function coins(c)
    return string.format("%dg %02ds %02dc",math.floor(c/10000),math.floor(c/100)%100,c%100)
end
local function item(id)
    local name = C_Item.GetItemInfo(id)
    return name or ("#" .. id)
end
data.coins, data.name = coins, item
local function stale()
    local age = GetServerTime() - (data.snapshot or 0)
    return age < 0 or age >= (data.maxAge or data.scanLifetime)
end
local function check(plan)
    if stale() then
        print("WoWGold: expired plan. Use /wgscan at the Alliance AH.")
        return false
    end
    local name, _, _, _, _, _, _, _, _, _, sell = C_Item.GetItemInfo(plan.item)
    if not name or not sell or sell ~= plan.sell then
        print("WoWGold: missing or changed NPC value. Skip this lot and refresh.")
        return false
    end
    return true
end
local function part(x)
    local line = item(x[1])
    if x[2]>0 then line = line .. "   AH x" .. x[2] .. "   planned total " .. coins(x[4]) end
    if x[3]>0 then line = line .. "   NPC x" .. x[3] end
    print(line)
end

SLASH_WOWGOLDPLAN1 = "/wgplan"
SlashCmdList.WOWGOLDPLAN = function(message)
    local index = tonumber(message)
    current, cursor, prices = nil, 0, {}
    if #plans == 0 then print("WoWGold: no matching lots. Open /wg to check the scan.") return end
    if stale() then print("WoWGold: plans expired. Use /wgscan at the Alliance AH.") return end
    if not index or not plans[index] then
        print("WoWGold | US Normal Alliance only. Select with /wgplan 1")
        for i,p in ipairs(plans) do
            print(i .. ". " .. item(p.item) .. " x" .. p.units .. "   projected " .. coins(p.units*p.sell-p.spent))
        end
        return
    end
    local plan = plans[index]
    if not check(plan) then return end
    current = plan
    print("WoWGold | " .. item(plan.item) .. " x" .. plan.units .. "   planned cost " .. coins(plan.spent))
    for _,x in ipairs(plan.inputs) do part(x) end
    for _,x in ipairs(plan.steps) do print("Craft " .. x[2] .. " times: " .. item(x[1])) end
    print("Check each total on the Alliance AH. /wgnext repeats one line at a time.")
end
SLASH_WOWGOLDNEXT1 = "/wgnext"
SlashCmdList.WOWGOLDNEXT = function()
    if not current then print("Select a lot with /wgplan 1 first.") return end
    if not check(current) then return end
    if cursor >= #current.inputs then print("End of shopping list. Use /wgplan to reset.") return end
    cursor = cursor+1
    part(current.inputs[cursor])
end

local function compare(x)
    local id, need = x[1], x[2]
    if need == 0 or not C_AuctionHouse.HasFullCommoditySearchResults(id) then return end
    local levels = {}
    for i=1,C_AuctionHouse.GetNumCommoditySearchResults(id) do
        local row = C_AuctionHouse.GetCommoditySearchResultInfo(id,i)
        if not row or row.itemID ~= id or not row.unitPrice or row.unitPrice <= 0 then return end
        if not row.containsOwnerItem and not row.containsAccountItem then
            levels[#levels+1] = {row.unitPrice,row.quantity}
        end
    end
    table.sort(levels,function(a,b) return a[1] < b[1] end)
    local amount = 0
    for _,tier in ipairs(levels) do
        local q = math.min(need,tier[2])
        amount, need = amount + q*tier[1], need-q
        if need == 0 then break end
    end
    local msg
    if need > 0 then
        msg = "Insufficient visible stock for " .. x[2]
    elseif amount > x[4] then
        msg = "Over plan by " .. coins(amount-x[4]) .. ". Recalculate before buying."
    else
        msg = "Visible cost for " .. x[2] .. " is " .. coins(amount) .. ". Confirm the actual quote."
    end
    if prices[id] ~= msg then print("WoWGold | " .. item(id) .. "   " .. msg) end
    prices[id] = msg
end
local f = CreateFrame("Frame")
f:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
f:RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:SetScript("OnEvent",function(_,event,id)
    if event == "AUCTION_HOUSE_CLOSED" then
        current, cursor, prices = nil, 0, {}
        return
    end
    if current and not stale() then
        for _,x in ipairs(current.inputs) do
            if x[1] == id then compare(x) end
        end
    end
end)
