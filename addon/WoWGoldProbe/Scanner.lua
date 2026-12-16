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
    G.results,G.emptyReason,G.coverage,G.coverageText={},nil,nil,nil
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
        local record=WoWGoldCharacter.offers[id]
        if type(record)=="string" then
            local p,n,ts,build=record:match("^(%d+)|(%d+)|(%d+)|(%d+)$")
            if p and build==G.build and tonumber(ts)<=GetServerTime() and GetServerTime()-tonumber(ts)<172800 and
                    tonumber(n)>0 and tonumber(p)>0 then
                offers[id]={tonumber(p),tonumber(n),true}
            end
        end
    end
    return offers
end

-- Catalog IDs and client spell IDs differ. Match the output and, when
-- available, the required reagents. Never copy a range to another recipe.
local byOutput={}
for rid,r in pairs(G.recipes) do
    local ids=byOutput[r[1]] or {}
    ids[#ids+1]=rid
    byOutput[r[1]]=ids
end
local function positive(n)
    return type(n)=="number" and n>0 and n<2^31 and n==math.floor(n)
end
local function matches(parts,slots)
    if not slots or #slots==0 then return true end
    local required={}
    for _,slot in ipairs(slots) do
        if slot.required~=false then
            local options=slot.reagents
            if not options or #options~=1 or not positive(options[1].itemID) or
                not positive(slot.quantityRequired) then return false end
            if slot.variableQuantities and #slot.variableQuantities>0 then return false end
            local id=options[1].itemID
            required[id]=(required[id] or 0)+slot.quantityRequired
        end
    end
    for i=1,#parts,2 do
        local id=parts[i]
        if required[id]~=parts[i+1] then return false end
        required[id]=nil
    end
    return not next(required)
end

local function learn(id,low,high,slots)
    if not positive(id) or not byOutput[id] then return end
    local rid
    for _,candidate in ipairs(byOutput[id]) do
        if matches(G.recipes[candidate][4],slots) then
            if rid then return end
            rid=candidate
        end
    end
    if not rid then return end
    local char=WoWGoldCharacter
    char.known[id]=char.known[id] or true
    char.learned[rid]=id
    if positive(low) and high==nil and #byOutput[id]==1 then char.known[id]=low end
    if not positive(low) or not positive(high) or high<low then return end
    char.ranges[rid]={item=id,min=low,max=high}
    -- Numeric only, for the optional desktop scanner.
    WoWGoldProbeDB["Y:"..rid]=string.format("%d|%d|%d|%s",id,low,high,G.build)
end
local function readTradeSkill()
    local api=C_TradeSkillUI
    if not WoWGoldCharacter then return end
    if api and ((api.IsTradeSkillLinked and api.IsTradeSkillLinked()) or
        (api.IsTradeSkillGuild and api.IsTradeSkillGuild()) or
        (api.IsTradeSkillGuildMember and api.IsTradeSkillGuildMember()) or
        (api.IsNPCCrafting and api.IsNPCCrafting())) then return end
    local list=api and (api.GetAllRecipeIDs or api.GetFilteredRecipeIDs)
    if list and api.GetRecipeInfo then
        for _,spell in ipairs(list() or {}) do
            local info=api.GetRecipeInfo(spell)
            if info and info.learned then
                local ok,s=pcall(api.GetRecipeSchematic,spell,false)
                if not ok then s=nil end
                local id=s and s.outputItemID
                if not id and api.GetRecipeItemLink then
                    local link=api.GetRecipeItemLink(spell)
                    id=link and tonumber(link:match("item:(%d+)"))
                end
                learn(id,s and s.quantityMin,s and s.quantityMax,s and s.reagentSlotSchematics)
            end
        end
    elseif GetNumTradeSkills and GetTradeSkillItemLink and GetTradeSkillNumMade and
            not (IsTradeSkillLinked and IsTradeSkillLinked()) then
        for index=1,GetNumTradeSkills() do
            local link=GetTradeSkillItemLink(index)
            if link then
                local low,high=GetTradeSkillNumMade(index)
                learn(tonumber(link:match("item:(%d+)")),low,high)
            end
        end
    end
end
local scheduled=false
local function updateTradeSkill()
    if scheduled then return end
    scheduled=true
    C_Timer.After(0.4,function()
        scheduled=false
        if not pcall(readTradeSkill) then print("WoWGold: profession data unavailable. Reopen the profession to retry.") end
    end)
end

-- No item requests during a restore or ordinary recalculation.
local function payouts(wanted,tick)
    local quotes,sources={},{}
    local c={total=0,client=0,bundled=0,catalog=0,conflicts=0,held=0,missing=0,zero=0}
    for id in pairs(wanted) do
        c.total=c.total+1
        local ref,price,origin=G.vendor[id],G.sell(id)
        if price~=nil then
            c[origin]=c[origin]+1
            if ref~=nil and ref~=price then
                c.conflicts=c.conflicts+1
                sources[id]="conflict"
            else sources[id]=origin end
        elseif G.hold[id] then
            c.held=c.held+1
            sources[id]="held"
        elseif ref~=nil then
            price=ref
            c.catalog=c.catalog+1
            sources[id]="catalog"
        else
            c.missing=c.missing+1
            sources[id]="missing"
        end
        if price==0 then c.zero=c.zero+1
        elseif price then quotes[id]=price end
        tick()
    end
    G.coverageText=string.format("NPC %d/%d   %d local   %d bundled   %d catalog   %d zero   %d conflicts   %d held   %d missing",
        c.client+c.bundled+c.catalog,c.total,c.client,c.bundled,c.catalog,c.zero,c.conflicts,c.held,c.missing)
    G.coverage,G.sources=c,sources
    return quotes,sources
end

-- Resolve profitable estimates first, then held and absent payouts. Bound
-- the outstanding requests and the wait, even if WoW sends no events.
local function verify(ranked,sources,tick)
    local queue,seen={},{}
    local function add(id)
        if not seen[id] then queue[#queue+1]=id seen[id]=true end
    end
    for _,group in ipairs(ranked) do
        if sources[group.item]=="catalog" then add(group.item) end
    end
    for _,kind in ipairs({"held","missing"}) do
        for id,source in pairs(sources) do if source==kind then add(id) end end
    end
    if #queue==0 then return false end
    local pending,cursor,done={},1,0
    for cycle=1,100 do
        local outstanding=0
        for id in pairs(pending) do
            if G.waitingForSell(id) then outstanding=outstanding+1
            else pending[id]=nil done=done+1 end
        end
        for _=1,math.min(16,64-outstanding) do
            local id=queue[cursor]
            if not id then break end
            cursor=cursor+1
            G.requestSell(id)
            if G.waitingForSell(id) then pending[id]=true else done=done+1 end
            tick()
        end
        if done==#queue then break end
        status("Verifying NPC payouts   "..done.." / "..#queue.."   (saved prices reused)")
        coroutine.yield(0.10)
    end
    return true
end

local function explain(opts,stats)
    local lines={"Minimum "..G.coins(opts.minimum).."   Cap "..G.coins(opts.budget)}
    if stats.below>0 then
        lines[#lines+1]="A smaller margin of "..G.coins(stats.below).." was below Min."
    elseif stats.lowCeiling then
        lines[#lines+1]="Available quantities limit some profits to less than Min."
    end
    if stats.overBudget>0 then lines[#lines+1]="Some batches exceed your cap or available money." end
    if opts.learned and (not next(opts.learned) or stats.unlearned>0) then
        lines[#lines+1]="Open your professions to record learned recipes, then recalculate."
    end
    if stats.noStock>0 then lines[#lines+1]="Some recipes lack enough listed ingredients." end
    if stats.uncertain>0 then lines[#lines+1]="Some recipes still need a confirmed yield." end
    if G.coverage.held+G.coverage.missing>0 then
        lines[#lines+1]="Missing or held NPC values excluded. Retry with /wgverify."
    end
    if stats.below==0 and not stats.lowCeiling and stats.overBudget==0 then
        lines[#lines+1]="No positive margin found with the priced supply and current scope."
    end
    return table.concat(lines,"\n")
end

local function priceAndRank(tick,restoreView,checkNew)
    local opts={minimum=config.minimum,goal=math.max(config.minimum,config.goal),limit=config.limit,
                budget=math.min(config.budget or math.huge,GetMoney()),yields={},ranges={}}
    local scope=config.scope
    if scope=="Direct" then opts.directOnly=true
    elseif scope=="Learned" then opts.learned=WoWGoldCharacter.known
    elseif scope~="All" then opts.prof=scope opts.craftsOnly=true end
    local wanted={}
    for id in pairs(G.books) do
        G.discoverVendor(id)
        if not opts.craftsOnly then wanted[id]=true end
    end
    if not opts.directOnly then
        for rid,r in pairs(G.recipes) do
            local id=r[1]
            if (not opts.prof or opts.prof==r[3]) and (not opts.learned or opts.learned[id]) then
                wanted[id]=true
            end
            local range=WoWGoldCharacter.ranges[rid]
            if type(range)=="table" and range.item==id and positive(range.min) and
                    positive(range.max) and range.max>=range.min then
                opts.yields[rid],opts.ranges[rid]=range.min,range
            elseif #byOutput[id]==1 and positive(WoWGoldCharacter.known[id]) then
                -- 0.3 stored only the minimum, so the full range is still unverified.
                opts.yields[rid]=WoWGoldCharacter.known[id]
            end
        end
        if opts.learned then
            opts.learnedRecipes=WoWGoldCharacter.learned
            opts.byOutput=byOutput
        end
    end
    local offers=merchantOffers()
    local function rank()
        local quotes,sources=payouts(wanted,tick)
        opts.sources=sources
        status("Comparing batches   /   "..G.rows.." buyout rows   /   "..G.coverage.total.." NPC candidates")
        return G.solve(G.books,quotes,offers,opts,tick)
    end
    local ranked,stats=rank()
    if checkNew and verify(ranked,opts.sources,tick) then ranked,stats=rank() end
    G.emptyReason=#ranked==0 and explain(opts,stats) or nil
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
    status((G.restored and "Saved scan   /   " or "")..#ranked.." matches   /   "..G.rows.." buyout rows")
    print("WoWGold: "..G.status.."   "..G.coverageText)
    if G.emptyReason then print(G.emptyReason) end
end

local function view()
    local selected=G.results[G.chosen or 1]
    if selected then
        return {item=selected.item,mode=G.lotMode,recipe=selected.best.plan and selected.best.plan[1] or 0}
    end
end

function G.recalculate(checkNew)
    if G.busy or waiting then return end
    if not G.books or not recent(G.scanTime) then
        status("No recent full scan. Open the Alliance AH and scan.") return
    end
    local selection=view()
    session(G.scanTime)
    job(function(tick) priceAndRank(tick,selection,checkNew) end)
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
    priceAndRank(tick,nil,true)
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
        WoWGoldCharacter.scanView=view() or WoWGoldCharacter.scanView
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
