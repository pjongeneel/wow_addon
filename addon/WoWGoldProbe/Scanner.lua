-- Full scans are user requested. Only the currently opened Alliance capital AH is supported.
local _, G = ...
local AH = C_AuctionHouse
local frame = CreateFrame("Frame")
local opened, waiting, reading, generation = false, false, false, 0
local clock = debugprofilestop or function() return GetTime()*1000 end
local config = {minimum=20000,goal=30000,limit=5000,scope="All"}
G.config, G.results, G.status = config, {}, "Open a US Normal Alliance capital auction house."
local function status(msg)
    G.status=msg
    if G.refresh then G.refresh() end
end

local function supportedCharacter()
    if not UnitFactionGroup or UnitFactionGroup("player")~="Alliance" then
        return false,"Alliance characters only."
    end
    if GetCurrentRegion and GetCurrentRegion()~=1 then return false,"US region only." end
    local rule=Enum and Enum.GameRule
    if rule and C_GameRules and C_GameRules.IsGameRuleActive then
        for _,key in ipairs({"PvPRuleset","RPRuleset","HardcoreRuleset"}) do
            if rule[key] and C_GameRules.IsGameRuleActive(rule[key]) then
                return false,"This scanner is configured for Normal only."
            end
        end
    end
    return true
end

local function allowed()
    if not opened and not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then
        return false,"Open the auction house first."
    end
    local valid,why=supportedCharacter()
    if not valid then return false,why end
    local id=C_Map and C_Map.GetBestMapForUnit("player")
    local city=GetRealZoneText and GetRealZoneText()
    local cities={[1453]=true,[1455]=true,[1457]=true,[84]=true,[87]=true,[89]=true}
    if not cities[id] and city~="Stormwind City" and city~="Ironforge" and city~="Darnassus" then
        return false,"Scan at the AH in Stormwind, Ironforge or Darnassus."
    end
    return true
end
G.allowed = allowed

-- One private snapshot per character. Persist each price level exactly once,
-- without seller names, auction IDs, derived costs or previously ranked plans.
local formatVersion, marketKey = 1, "us-2-111"
local function recent(stamp)
    if type(stamp)~="number" then return false end
    local age=GetServerTime()-stamp
    return age>=0 and age<G.scanLifetime
end
local function packCurve(c)
    local parts={}
    for j,p in ipairs(c.prices) do
        parts[j]=string.format("%.0f:%.0f,",p,c.ends[j]-(c.ends[j-1] or 0))
    end
    return table.concat(parts)
end
local function unpackCurve(text)
    if type(text)~="string" or #text==0 then return end
    local levels,last,offset={},0,1
    for at,p,q,following in text:gmatch("()(%d+):(%d+),()") do
        p,q=tonumber(p),tonumber(q)
        if at~=offset or p<=last or q<=0 or p*q>=2^53 then return end
        levels[p],last,offset=q,p,following
    end
    if offset~=#text+1 then return end
    return G.curve(levels)
end

local function session(stamp)
    G.results={}
    G.publish({},stamp)
    G.chosen,G.page=1,1
end

-- Run small chunks on future frames. No timer ever triggers a game transaction.
local function job(fn)
    generation=generation+1
    local token,deadline=generation,0
    G.busy=true
    local function tick()
        if clock()>=deadline then coroutine.yield() end
    end
    local task=coroutine.create(function() fn(tick) end)
    local function resume()
        if token~=generation then return end
        deadline=clock()+4
        local ok,delay=coroutine.resume(task)
        if not ok then
            G.busy,reading=false,false
            status("Stopped. " .. tostring(delay))
            print("WoWGold: " .. tostring(delay))
        elseif coroutine.status(task)~="dead" then
            C_Timer.After(delay or 0,resume)
        else
            G.busy=false
            if G.refresh then G.refresh() end
        end
    end
    resume()
end

local function merchantOffers()
    local offers={}
    for id,price in pairs(G.shop) do
        offers[id]={price,1,false}
        local record=WoWGoldProbeDB["B:"..id]
        if record then
            local p,n,ts,build=record:match("^(%d+)|(%d+)|(%d+)|(%d+)$")
            if p and build==G.build and GetServerTime()-tonumber(ts)<172800 and
                    tonumber(n)>0 and tonumber(p)>0 then
                offers[id]={tonumber(p),tonumber(n),true}
            end
        end
    end
    return offers
end

-- Learn outputs by opening the character's own trade skill panel.
-- Retail-style recipe spell IDs differ from the web catalog's numeric IDs.
local function readTradeSkill()
    local api=C_TradeSkillUI
    if not WoWGoldCharacter or not api or not api.GetAllRecipeIDs or not api.GetRecipeInfo then return end
    if api.IsTradeSkillLinked and api.IsTradeSkillLinked() then return end
    if api.IsTradeSkillGuild and api.IsTradeSkillGuild() then return end
    local known=WoWGoldCharacter.known
    local ids=api.GetAllRecipeIDs()
    for _,rid in ipairs(ids or {}) do
        local info=api.GetRecipeInfo(rid)
        if info and info.learned then
            local id,qty
            if api.GetRecipeSchematic then
                local ok,s=pcall(api.GetRecipeSchematic,rid,false)
                if ok and s then id,qty=s.outputItemID,s.quantityMin end
            end
            if not id and api.GetRecipeItemLink then
                local link=api.GetRecipeItemLink(rid)
                id=link and tonumber(link:match("item:(%d+)"))
            end
            if id and id>0 then known[id]=qty or true end
        end
    end
end
local scheduled=false
local function updateTradeSkill()
    if scheduled then return end
    scheduled=true
    C_Timer.After(0.4,function()
        scheduled=false
        pcall(readTradeSkill)
    end)
end

local function priceAndRank(tick,restoreView)
    local opts={minimum=config.minimum,goal=math.max(config.minimum,config.goal),limit=config.limit,
                budget=math.min(config.budget or math.huge,GetMoney()),yields={}}
    local scope=config.scope
    if scope=="Direct" then opts.directOnly=true
    elseif scope=="Learned" then opts.learned=WoWGoldCharacter.known
    elseif scope~="All" then opts.prof=scope opts.craftsOnly=true end
    for id,n in pairs(WoWGoldCharacter.known) do
        if type(n)=="number" and n>0 then opts.yields[id]=n end
    end
    local wanted, quotes, missing = {},{},{}
    for k in pairs(G.books) do wanted[k]=true end
    for _,r in pairs(G.recipes) do wanted[r[1]]=true end
    local total, checked, requested = 0,0,0
    for _ in pairs(wanted) do total=total+1 end
    -- Use the game item cache first. Never use old web payouts in the live model.
    local function check(id)
        -- Reloading a panel should not require re-requesting thousands of items.
        -- Explicit Recalculate always asks the client for vendor values again.
        if restoreView then
            local saved=WoWGoldProbeDB["S:"..id]
            if type(saved)=="string" then
                local p,ts,build=saved:match("^(%d+)|(%d+)|(%d+)$")
                if p and build==G.build and tonumber(ts)>=G.scanTime and tonumber(ts)<=GetServerTime() then
                    if tonumber(p)>0 then quotes[id]=tonumber(p) end
                    return true
                end
            end
        end
        if G.record(id) then
            local row=WoWGoldProbeDB["S:"..id]
            local price=tonumber(row:match("^(%d+)|"))
            if price and price>0 then quotes[id]=price end
            return true
        end
    end
    for id in pairs(wanted) do
        if not check(id) then
            missing[#missing+1]=id
            requested=requested+1
            if requested%12==0 then coroutine.yield(0.08) end
        end
        checked=checked+1
        if checked%250==0 then status("Checking NPC values   "..checked.." / "..total) end
        tick()
    end
    local skipped=0
    if #missing>0 then
        status("Waiting for item data   "..#missing.." pending")
        coroutine.yield(1)
        for i,id in ipairs(missing) do
            if not check(id) then skipped=skipped+1 end
            if i%20==0 then coroutine.yield(0.04) end
            tick()
        end
    end
    status("Comparing direct sales and crafting batches...")
    local ranked=G.solve(G.books,quotes,merchantOffers(),opts,tick)
    local plans={}
    for index,g in ipairs(ranked) do plans[index]=g.preferred or g.first end
    G.results=ranked
    G.publish(plans,G.scanTime)
    G.chosen,G.page,G.lotMode=1,1,"preferred"
    if restoreView then
        for index,g in ipairs(ranked) do
            local rid=g.best.plan and g.best.plan[1] or 0
            if g.item==restoreView.item and rid==restoreView.recipe then
                G.chosen,G.page=index,math.ceil(index/5)
                if restoreView.mode=="best" or restoreView.mode=="first" then
                    G.lotMode=restoreView.mode
                end
                break
            end
        end
    end
    local selected=ranked[G.chosen]
    G.select(selected and (selected[G.lotMode] or selected.first))
    local hint=""
    if scope=="Learned" and not next(opts.learned) then hint=" Open your profession, then recalculate." end
    status((G.restored and "Saved scan   /   " or "")..#ranked.." matches   /   "..G.rows.." buyout rows   /   "..skipped.." missing NPC lookups."..hint)
    print("WoWGold: "..G.status)
end

function G.recalculate()
    if G.busy or waiting then return end
    if not G.books or not recent(G.scanTime) then
        status("No recent full scan. Open the Alliance AH and scan.") return
    end
    session(G.scanTime)
    job(priceAndRank)
end

local function restore()
    local s=WoWGoldCharacter.scan
    if not s or not supportedCharacter() or G.busy or G.books then return end
    local function discard()
        WoWGoldCharacter.scan=nil
        status("Saved scan expired or incompatible. Use Scan AH for fresh data.")
    end
    if type(s)~="table" or s.version~=formatVersion or s.market~=marketKey or
       s.build~=G.build or not recent(s.stamp) or type(s.tiers)~="table" or
       type(s.rows)~="number" or s.rows<=0 then discard() return end
    status("Restoring the last completed Alliance scan...")
    job(function(tick)
        local books,count={},0
        for id,text in pairs(s.tiers) do
            if type(id)~="number" or id<=0 or id~=math.floor(id) then discard() return end
            local curve=unpackCurve(text)
            if not curve then discard() return end
            books[id],count=curve,count+1
            tick()
        end
        if count==0 or count~=s.count or count>s.rows or not recent(s.stamp) then discard() return end
        G.books,G.rows,G.scanTime,G.restored=books,s.rows,s.stamp,true
        session(s.stamp)
        priceAndRank(tick,WoWGoldCharacter.scanView or {})
    end)
end

local function collect(tick,stamp)
    local total=AH.GetNumReplicateItems()
    if not total or total<=0 then status("No AH data received. Try again later.") return end
    local depth,rows={},0
    local me,realm=UnitFullName("player")
    local full=me.."-"..(realm or "")
    for n=0,total-1 do
        local _,_,q,_,_,_,_,_,_,buy,_,_,_,owner,who,_,id = AH.GetReplicateItemInfo(n)
        if id and id>0 and buy and buy>0 and q and q>0 and
                owner~=me and who~=full and who~=me then
            -- Replication quotes a stack total. Round up rather than understating cost.
            local p=math.ceil(buy/q)
            local levels=depth[id] or {}
            levels[p]=(levels[p] or 0)+q
            depth[id]=levels
            rows=rows+1
        end
        if n%5000==0 then status("Reading auctions   "..n.." / "..total) end
        if n%48==0 then tick() end
    end
    if rows==0 then status("No buyout rows were returned. No results used.") return end
    if total~=AH.GetNumReplicateItems() then
        status("Scan changed during import. No results used.") return
    end
    local books,tiers,count={},{},0
    for k,levels in pairs(depth) do
        books[k]=G.curve(levels)
        tiers[k]=packCurve(books[k])
        count=count+1
        tick()
    end
    depth=nil
    -- Commit only complete reads. A stopped/failed replacement never erases
    -- the previous successful snapshot. The separate AH cooldown is untouched.
    WoWGoldCharacter.scan={version=formatVersion,market=marketKey,build=G.build,
        stamp=stamp,rows=rows,count=count,tiers=tiers}
    G.rows,G.books,G.scanTime,G.restored=rows,books,stamp,false
    reading=false
    session(stamp)
    priceAndRank(tick)
end

function G.scan()
    if G.busy or waiting then return end
    local ok,why=allowed()
    if not ok then status(why) return end
    if not AH or not AH.ReplicateItems then status("This client has no full scan API.") return end
    local now=GetServerTime()
    local left=(WoWGoldProbeDB.lastScan or 0)+900-now
    if left>0 then
        status("Full scan cooldown: "..math.ceil(left/60).." min. Recalculate uses the last scan.")
        return
    end
    if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
        status("The auction house is busy. Wait briefly and try again.") return
    end
    generation=generation+1
    local token=generation
    G.requestTime=now
    waiting,G.busy=true,true
    status("Waiting for the auction house. Keep it open. Full scans can take minutes.")
    local sent,err=pcall(AH.ReplicateItems)
    if not sent then
        waiting,G.busy=false,false
        status("Scan rejected. "..tostring(err)) return
    end
    WoWGoldProbeDB.lastScan=now
    C_Timer.After(600,function()
        if waiting and generation==token then
            waiting,G.busy=false,false
            status("Auction house timed out. No automatic retry.")
        end
    end)
end

function G.stop()
    generation=generation+1
    G.busy,waiting,reading=false,false,false
    status("Stopped. No trades made.")
end

local function settle(token,previous)
    if not waiting or token~=generation then return end
    local count=AH.GetNumReplicateItems()
    if count>0 and count==previous then
        waiting,reading=false,true
        WoWGoldProbeDB.lastScan=GetServerTime()
        job(function(tick)
            collect(tick,G.requestTime)
            reading=false
        end)
    else
        C_Timer.After(1.5,function() settle(token,count) end)
    end
end

for _,event in ipairs({"AUCTION_HOUSE_SHOW","AUCTION_HOUSE_CLOSED","REPLICATE_ITEM_LIST_UPDATE",
    "TRADE_SKILL_SHOW","TRADE_SKILL_LIST_UPDATE","PLAYER_LOGIN","PLAYER_LOGOUT"}) do frame:RegisterEvent(event) end
frame:SetScript("OnEvent",function(_,event)
    if event=="PLAYER_LOGIN" then
        if WoWGoldCharacter and WoWGoldCharacter.settings then
            for k,v in pairs(WoWGoldCharacter.settings) do config[k]=v end
        end
        C_Timer.After(0,restore)
    elseif event=="PLAYER_LOGOUT" and WoWGoldCharacter then
        local selected=G.results[G.chosen or 1]
        if selected then
            WoWGoldCharacter.scanView={item=selected.item,mode=G.lotMode,
                recipe=selected.best.plan and selected.best.plan[1] or 0}
        end
    elseif event=="AUCTION_HOUSE_SHOW" then
        opened=true
        if G.refresh then G.refresh() end
    elseif event=="AUCTION_HOUSE_CLOSED" then
        opened=false
        if waiting or reading then G.stop() end
    elseif event=="REPLICATE_ITEM_LIST_UPDATE" and waiting then
        local token=generation
        C_Timer.After(1.5,function() settle(token,AH.GetNumReplicateItems()) end)
    elseif event=="TRADE_SKILL_SHOW" or event=="TRADE_SKILL_LIST_UPDATE" then
        updateTradeSkill()
    end
end)
