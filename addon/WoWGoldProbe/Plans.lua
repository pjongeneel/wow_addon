-- Read-only shopping list. Observe searches and quotes initiated by the player.
local _, data = ...
local AH = C_AuctionHouse
data.scanLifetime = 2*60*60
local plans = data.plans or {}
local current, cursor, prices = nil, 0, {}
function data.select(lot)
    current,cursor,prices = lot,0,{}
end
function data.publish(nextPlans,stamp)
    plans, data.snapshot, data.maxAge = nextPlans, stamp, data.scanLifetime
    data.select(nil)
end

local function coins(c)
    local n=math.abs(c)
    return (c<0 and "-" or "")..string.format("%dg %02ds %02dc",math.floor(n/10000),math.floor(n/100)%100,n%100)
end
local names={}
local function item(id)
    if not names[id] then
        local name=(C_Item.GetItemNameByID or C_Item.GetItemInfo)(id)
        if data.readable(name) and name then names[id]=name end
    end
    return names[id] or ("#"..id)
end
data.coins, data.name = coins, item
function data.rateText(rate)
    if not rate then return "rate unknown" end
    return string.format("%.2fg/h",math.floor(rate/100)/100)
end
function data.duration(ms)
    if not ms then return "unknown" end
    local sec=math.ceil(ms/1000)
    if sec>=3600 then return string.format("%dh %02dm %02ds",math.floor(sec/3600),math.floor(sec/60)%60,sec%60) end
    return string.format("%dm %02ds",math.floor(sec/60),sec%60)
end
local function stale()
    local age = GetServerTime() - (data.snapshot or 0)
    return age < 0 or age >= (data.maxAge or data.scanLifetime)
end
-- Older optional desktop watchlists carry no duration and cannot qualify.
function data.meetsFloors(plan)
    return plan and plan.ms and plan.ms>0 and plan.spent<=data.lotBudget()
       and plan.units*plan.sell-plan.spent>=data.config.minimum
       and (plan.units*plan.sell-plan.spent)*3600000>=data.config.hourly*plan.ms
end
local function previewOnly()
    if not data.previewBudget then return false end
    print("WoWGold: preview only. Use /wgpreview off to return to your balance.")
    return true
end
local function check(plan)
    if previewOnly() then return false end
    if stale() then
        print("WoWGold: expired plan. Use /wgscan at the Alliance AH.")
        return false
    end
    if not data.meetsFloors(plan) then
        print("WoWGold: missing time, insufficient funds or below thresholds. Recalculate.")
        return false
    end
    local sell=data.eligibleSell(plan.item)
    if sell==nil or sell~=plan.sell then
        print("WoWGold: NPC payout missing or changed. Use /wgverify before shopping.")
        return false
    end
    local bill=data.comparison(plan)
    if bill and (bill.overCap or bill.below or bill.slow or bill.blocked>0) then
        print("WoWGold: live bill no longer qualifies. Check the updated costs.")
        return false
    end
    return true
end
function data.yieldText(step)
    local lo,hi=step[4],step[5]
    if not lo then return "check yield" end
    if not hi then return lo..(step[3]==2442 and " disputed" or " estimated") end
    return (lo==hi and tostring(lo) or lo.."-"..hi).." per craft"
end
function data.grade(lot)
    if lot.disputed then return "Disputed yield" end
    if lot.payoutSource~="match" and lot.payoutSource~="sold" then return "On hold" end
    if lot.estimatedYield then return "Est. yield" end
    if lot.estimatedShop then return "Est. shop" end
    return lot.payoutSource=="sold" and "Sale observed" or "Tooltip only"
end

-- A server quote is meaningful only for the item and quantity in the open
-- confirmation dialog. A full search is a price observation, never a receipt.
local function observation(lot,x)
    if lot~=current or stale() then return end
    local row=prices[x[1]]
    if not row or row.qty~=x[2] then return end
    local age=GetServerTime()-row.stamp
    if age>=0 and age<60 then return row end
end
data.observation=observation
function data.comparison(lot)
    if not lot or lot~=current or stale() then return end
    local bill,total,matched,blocked=lot.spent,0,0,0
    for _,x in ipairs(lot.inputs) do
        if x[2]>0 then
            total=total+1
            local row=observation(lot,x)
            if row and row.amount then
                bill=bill+row.amount-x[4]
                matched=matched+1
            elseif row then blocked=blocked+1 end
        end
    end
    if total==0 then return end
    local result={total=total,matched=matched,blocked=blocked}
    local payout,evidence=data.eligibleSell(lot.item)
    if payout~=lot.sell then
        result.changed=true
        return result
    end
    if matched==total then
        result.spent=bill
        result.net=lot.units*lot.sell-bill
        result.overCap=bill>data.lotBudget()
        result.below=result.net<data.config.minimum
        result.rate=data.rate(result.net,lot.ms)
        result.slow=not result.rate or result.rate<data.config.hourly
        result.verified=lot.verifiedInputs and evidence=="sold"
    end
    return result
end
function data.compareText(lot)
    local c=data.comparison(lot)
    if not c then return "" end
    if c.changed then return "NPC payout changed. Recalculate before shopping." end
    if c.blocked>0 then return "AH total unavailable. Check stock and quantity." end
    if not c.spent then return "Live AH totals "..c.matched.."/"..c.total..". Search each material." end
    local alert=(c.overCap and " OVER CAP" or "")..(c.below and " BELOW MIN" or "")..(c.slow and " LOW RATE" or "")
    local label=alert~="" and ("|cffff8066HOLD"..alert.."|r") or (c.verified and "Sale observed" or "Estimate")
    return "Live bill "..coins(c.spent).."  net "..coins(c.net).."\n"..data.rateText(c.rate).."   "..label
end
local function part(x,lot)
    local line=item(x[1])
    if x[2]>0 then
        line=line.."   AH x"..x[2].."   planned "..coins(x[4])
        local row=observation(lot,x)
        if row then line=line.."   "..row.kind.." "..(row.amount and coins(row.amount) or "unavailable") end
    end
    if x[3]>0 then
        line=line.."   NPC x"..x[3]
        if x[5] then line=line.." "..coins(x[5]-x[4])..(x[6] and " estimated" or " observed") end
    end
    print(line)
end
function data.printPlan(plan)
    if stale() then print("WoWGold: expired plan. Use /wgscan.") return end
    if not check(plan) then return end
    print("WoWGold | "..item(plan.item).." x"..plan.units.."   planned cost "..coins(plan.spent)..
          "   projected net "..coins(plan.units*plan.sell-plan.spent).."   "..data.grade(plan))
    print("Estimated "..data.duration(plan.ms).." / "..data.rateText(plan.rate).." / crafting "..data.duration(plan.craftMs))
    if plan.plan then print("Crafter: "..(plan.crafter or "none recorded for this complete route")) end
    local _,evidence=data.eligibleSell(plan.item)
    local basis=evidence=="sold" and "sale observed" or "tooltip price / sale untested"
    if data.vendor[plan.item] and data.vendor[plan.item]~=plan.sell then basis=basis.." / catalog differs" end
    print("NPC per unit "..coins(plan.sell).."   "..basis)
    for _,x in ipairs(plan.inputs) do part(x,plan) end
    for _,x in ipairs(plan.steps) do
        print("Craft "..x[2].." x "..item(x[1]).."   "..data.yieldText(x)..
              (x[6] and string.format("   %.3fs each",x[6]/1000) or ""))
    end
    local summary=data.compareText(plan)
    if summary~="" then print(summary) end
    print("Confirm the exact item, payout and final bill before buying.")
end

SLASH_WOWGOLDPLAN1 = "/wgplan"
SlashCmdList.WOWGOLDPLAN = function(message)
    if previewOnly() then return end
    local index=tonumber(message)
    if #plans==0 then print("WoWGold: "..(data.emptyReason or "Open /wg to check the scan.")) return end
    if stale() then print("WoWGold: plans expired. Use /wgscan at the Alliance AH.") return end
    if not index or not plans[index] then
        cursor=0
        print("WoWGold | US Normal Alliance only. Select with /wgplan 1")
        for i,p in ipairs(plans) do
            if data.meetsFloors(p) and data.eligibleSell(p.item)==p.sell then
                print(i..". "..item(p.item).." x"..p.units.."   projected "..coins(p.units*p.sell-p.spent).."   "..data.grade(p).."   "..data.rateText(p.rate)..
                    (p.plan and ("   "..(p.crafter or "no crafter recorded")) or ""))
            end
        end
        return
    end
    local plan=plans[index]
    if not check(plan) then return end
    if current~=plan then data.select(plan) else cursor=0 end
    if data.results[index] then
        data.chosen,data.page,data.lotMode=index,math.ceil(index/5),data.config.rank=="afk" and "best" or data.config.rank
        data.refresh()
    end
    data.printPlan(plan)
end
SLASH_WOWGOLDNEXT1 = "/wgnext"
SlashCmdList.WOWGOLDNEXT = function()
    if previewOnly() then return end
    if not current then print("Select a lot with /wgplan 1 first.") return end
    if not check(current) then return end
    if cursor>=#current.inputs then print("End of shopping list. Use /wgplan to reset.") return end
    cursor=cursor+1
    part(current.inputs[cursor],current)
end

local function update(x,amount,kind)
    local previous=observation(current,x)
    prices[x[1]]={qty=x[2],amount=amount,kind=kind,stamp=GetServerTime()}
    if previous and previous.amount==amount and previous.kind==kind then return end
    local msg=kind
    if amount then
        local diff=amount-x[4]
        msg=kind.." "..coins(amount)..(diff>0 and "   Over plan by "..coins(diff) or
            diff<0 and "   Under plan by "..coins(-diff) or "   Matches plan")
    end
    print("WoWGold | "..item(x[1]).." x"..x[2].."   "..msg)
    local c=data.comparison(current)
    if c and (c.spent or c.changed) then print("WoWGold | "..data.compareText(current)) end
    data.refresh()
end

local function valid(n)
    return data.readable(n) and type(n)=="number" and n>0 and n==math.floor(n)
end
local function compare(x,key)
    local levels={}
    local id=x[1]
    local complete=key and AH.HasFullItemSearchResults(key) or
        (not key and AH.HasFullCommoditySearchResults(id))
    if not complete then update(x,nil,"Incomplete search") return end
    local count=key and AH.GetNumItemSearchResults(key) or AH.GetNumCommoditySearchResults(id)
    for i=1,count do
        local row
        if key then row=AH.GetItemSearchResultInfo(key,i)
        else row=AH.GetCommoditySearchResultInfo(id,i) end
        if not row or not valid(row.quantity) then update(x,nil,"Incomplete row") return end
        if key then
            if not row.itemKey or row.itemKey.itemID~=id or row.quantity~=1 then
                update(x,nil,"Check individual stacks") return
            end
            if not row.containsOwnerItem and not row.containsAccountItem and valid(row.buyoutAmount) then
                levels[row.buyoutAmount]=(levels[row.buyoutAmount] or 0)+1
            end
        else
            if row.itemID~=id or not valid(row.unitPrice) then update(x,nil,"Incomplete row") return end
            local own=row.numOwnerItems or 0
            if own<0 or own>row.quantity or (row.containsOwnerItem and own==0) or
                    (row.containsAccountItem and not row.containsOwnerItem) then
                update(x,nil,"Check account stock") return
            end
            levels[row.unitPrice]=(levels[row.unitPrice] or 0)+row.quantity-own
        end
    end
    local amount=data.quote(data.curve(levels),nil,x[2])
    update(x,amount,amount and "Live" or "Insufficient stock")
end
local f=CreateFrame("Frame")
for _,event in ipairs({"COMMODITY_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_ADDED",
    "ITEM_SEARCH_RESULTS_UPDATED","ITEM_SEARCH_RESULTS_ADDED","COMMODITY_PRICE_UPDATED",
    "COMMODITY_PRICE_UNAVAILABLE","AUCTION_HOUSE_CLOSED","COMMODITY_PURCHASED","ITEM_PURCHASED"}) do
    f:RegisterEvent(event)
end
f:SetScript("OnEvent",function(_,event,id,total)
    if event=="AUCTION_HOUSE_CLOSED" or event=="COMMODITY_PURCHASED" or event=="ITEM_PURCHASED" then
        prices={}
        if data.refresh then data.refresh() end
        return
    end
    if not current or stale() then return end
    local dialog,key
    if event=="COMMODITY_PRICE_UPDATED" or event=="COMMODITY_PRICE_UNAVAILABLE" then
        dialog=AuctionHouseFrame and AuctionHouseFrame.BuyDialog
        if not dialog or not dialog:IsShown() then return end
        id=dialog.itemID
    elseif type(id)=="table" then
        key,id=id,id.itemID
    end
    if not valid(id) then return end
    for _,x in ipairs(current.inputs) do
        if x[1]==id and x[2]>0 then
            if dialog then
                if dialog.quantity~=x[2] then return end
                if event=="COMMODITY_PRICE_UPDATED" and valid(total) then update(x,total,"Server quote")
                else update(x,nil,"Quote unavailable") end
            elseif key and ((key.itemSuffix or 0)~=0 or (key.battlePetSpeciesID or 0)~=0) then
                update(x,nil,"Check exact variant")
            else compare(x,key) end
        end
    end
end)
