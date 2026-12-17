-- Full scans are user requested. Only the currently opened Alliance capital AH is supported.
local _, G = ...
local AH = C_AuctionHouse
local frame = CreateFrame("Frame")
local opened, waiting, reading, generation = false, false, false, 0
local clock = debugprofilestop or function() return GetTime()*1000 end
local config = {minimum=G.limits.net,goal=30000,limit=G.limits.volume,scope="All",
    hourly=G.limits.hourly,setup=G.limits.setup,rank="fast"}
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

local function positive(n)
    return type(n)=="number" and n>0 and n<2^31 and n==math.floor(n)
end

-- A provisional run only prioritizes lookups. Neither its prices nor its
-- plans are ever published. The final solver sees eligible outputs only.
local function payouts(wanted,tick,preview)
    local quotes,sources={},{}
    local c={total=0,client=0,bundled=0,conflicts=0,held=0,zero=0,
        usable=0,pending=0,refused=0,noline=0,mismatch=0,sold=0,failed=0}
    for id in pairs(wanted) do
        c.total=c.total+1
        local raw,origin=G.sell(id)
        local price,result=G.eligibleSell(id)
        local ref=G.vendor[id]
        if raw~=nil and ref~=nil and ref~=raw then c.conflicts=c.conflicts+1 end
        if price then
            c.usable=c.usable+1
            c[origin]=c[origin]+1
            if result=="sold" then c.sold=c.sold+1 end
            sources[id]=result
            quotes[id]=price
        else
            if result=="refresh" then result="pending" end
            sources[id]=result
            c[result]=c[result]+1
            if result=="pending" then
                if preview then quotes[id]=raw or ref end
            elseif result~="zero" then
                c.held=c.held+1
            end
        end
        tick()
    end
    if not preview then
        G.coverageText=string.format("NPC %d/%d eligible   %d sale observed   %d zero   %d held   %d pending   %d catalog differences",
            c.usable,c.total,c.sold,c.zero,c.held,c.pending,c.conflicts)
        G.coverage,G.sources=c,sources
    end
    return quotes,sources,c
end

-- Prioritize likely winners rather than loading thousands of losing outputs
-- in the foreground. The normal worker resumes its queue when the scan ends.
local function verify(wanted,books,offers,opts,tick,explicit)
    local quotes,sources,c=payouts(wanted,tick,true)
    if c.pending==0 and not explicit then return end
    local queue,seen={},{}
    local function add(id)
        if not seen[id] then queue[#queue+1]=id seen[id]=true end
    end
    if c.pending>0 then
        local ranked=G.solve(books,quotes,offers,opts,tick)
        for _,group in ipairs(ranked) do
            if sources[group.item]=="pending" then add(group.item) end
        end
    end
    for id,reason in pairs(sources) do
        if (reason=="pending" and (quotes[id]==nil or G.hold[id])) or
           (explicit and (reason=="failed" or reason=="noline" or reason=="mismatch")) then add(id) end
    end
    if #queue==0 then return end
    local pending,cursor,done={},1,0
    for cycle=1,100 do
        if InCombatLockdown and InCombatLockdown() then return end
        local outstanding=0
        for id in pairs(pending) do
            if G.waitingForSell(id) then outstanding=outstanding+1
            else pending[id]=nil done=done+1 end
        end
        for _=1,math.min(8,32-outstanding) do
            local id=queue[cursor]
            if not id then break end
            cursor=cursor+1
            G.requestSell(id,true)
            if G.waitingForSell(id) then pending[id]=true else done=done+1 end
        end
        if done==#queue then break end
        status("Checking NPC tooltips   "..done.." / "..#queue.."   (saved checks reused)")
        coroutine.yield(0.1)
    end
end

local function explain(opts,stats)
    local lines={"Min "..G.coins(opts.minimum).."   "..G.coins(opts.hourly).."/h   Cap "..G.coins(opts.budget)}
    if stats.slow>0 then lines[#lines+1]="Some batches fell below the hourly minimum." end
    if stats.untimed>0 then lines[#lines+1]="Unknown cast times excluded. Open professions or /wgrecipes." end
    if stats.below>0 then
        lines[#lines+1]="A smaller margin of "..G.coins(stats.below).." was below Min."
    elseif stats.lowCeiling then
        lines[#lines+1]="Available stock keeps some batches below Min."
    end
    if stats.overBudget>0 then lines[#lines+1]="Some batches exceed your cap or available money." end
    if opts.requireCrafter and not next(opts.owners) then
        lines[#lines+1]="Log in to each crafter and open their profession if needed."
    elseif opts.requireCrafter and stats.unlearned>0 then
        lines[#lines+1]="No recorded crafter knows every step of some routes."
    elseif opts.learned and not next(opts.learned) then
        lines[#lines+1]="Open your professions to record learned recipes, then recalculate."
    elseif opts.learned and stats.unlearned>0 then
        lines[#lines+1]="Routes needing unlearned recipes were excluded."
    end
    if stats.noStock>0 then lines[#lines+1]="Some recipes lack enough listed ingredients." end
    if stats.uncertain>0 then lines[#lines+1]="Some recipes still need a confirmed yield." end
    if G.coverage.held+G.coverage.pending>0 then
        lines[#lines+1]="Unconfirmed payouts excluded. See /wgvendors for progress."
    end
    if stats.below==0 and not stats.lowCeiling and stats.overBudget==0 and stats.slow==0 and stats.untimed==0 then
        lines[#lines+1]="No positive margin found with the priced supply and current scope."
    end
    return table.concat(lines,"\n")
end

-- Preview never changes the character's balance, saved Cap or scan time.
function G.lotBudget()
    return G.previewBudget or math.min(config.budget or math.huge,GetMoney())
end

local function priceAndRank(tick,restoreView,checkNew)
    local opts={minimum=config.minimum,goal=math.max(config.minimum,config.goal),limit=config.limit,
                budget=G.lotBudget(),yields={},ranges={}}
    opts.hourly,opts.setup,opts.rank=config.hourly,config.setup,config.rank
    opts.times,opts.ownerTimes,opts.stackSize=G.recipeTimes,G.ownerTimes,G.stackSize
    local scope=config.scope
    if scope=="Direct" then opts.directOnly=true
    elseif scope=="Learned" then opts.learned=WoWGoldCharacter.known
    elseif scope=="Account Learned" then opts.requireCrafter=true
    elseif scope~="All" then opts.prof=scope opts.craftsOnly=true end
    opts.owners=G.recipeOwners or {}
    opts.currentCrafter=G.currentCrafter
    opts.confirmedOnly=config.confirmedOnly
    local wanted={}
    for id in pairs(G.books) do
        G.discoverVendor(id)
        if not opts.craftsOnly then wanted[id]=true end
    end
    if not opts.directOnly then
        for rid,r in pairs(G.recipes) do
            local id=r[1]
            if (not opts.prof or opts.prof==r[3]) and (not opts.learned or opts.learned[id]) and
               (not opts.requireCrafter or opts.owners[rid]) then
                wanted[id]=true
            end
            local range=G.recipeRanges and G.recipeRanges[rid]
            if type(range)=="table" and range.item==id and positive(range.min) and
                    positive(range.max) and range.max>=range.min then
                opts.yields[rid],opts.ranges[rid]=range.min,range
            elseif #G.byOutput[id]==1 and positive(WoWGoldCharacter.known[id]) then
                -- 0.3 stored only the minimum, so the full range is still unverified.
                opts.yields[rid]=WoWGoldCharacter.known[id]
            end
        end
        if opts.learned then
            opts.learnedRecipes=WoWGoldCharacter.learned
            opts.byOutput=G.byOutput
        end
    end
    local offers=merchantOffers()
    if checkNew or (not G.vendorPaused() and G.vendorState.running) then
        status("Prioritizing vendor checks for this market...")
        verify(wanted,G.books,offers,opts,tick,checkNew=="retry")
    end
    local quotes,sources=payouts(wanted,tick,false)
    opts.sources=sources
    status("Comparing batches   /   "..G.rows.." buyout rows   /   "..G.coverage.usable.." eligible NPC outputs")
    local ranked,stats=G.solve(G.books,quotes,offers,opts,tick)
    G.emptyReason=#ranked==0 and explain(opts,stats) or nil
    local plans={}
    if not G.previewBudget then
        for index,g in ipairs(ranked) do plans[index]=g.pick end
    end
    G.results=ranked
    G.publish(plans,G.scanTime)
    G.chosen,G.page,G.lotMode=1,1,config.rank=="afk" and "best" or config.rank
    if restoreView then
        for index,g in ipairs(ranked) do
            local rid=g.best.plan and g.best.plan[1] or 0
            if g.item==restoreView.item and rid==restoreView.recipe then
                G.chosen,G.page=index,math.ceil(index/5)
                local mode=restoreView.mode
                if restoreView.rank==config.rank and (mode=="best" or mode=="first" or mode=="fast" or mode=="roi" or mode=="preferred") then
                    G.lotMode=mode
                end
                break
            end
        end
    end
    local selected=ranked[G.chosen]
    G.select(selected and (selected[G.lotMode] or selected.first))
    G.lastRank=config.rank
    local plural=#ranked==1 and " match" or " matches"
    local rows=BreakUpLargeNumbers and BreakUpLargeNumbers(G.rows) or tostring(G.rows)
    status((G.restored and "Saved scan   /   " or "")..#ranked..plural.."   /   "..rows.." buyout rows")
    print((G.previewBudget and "WoWGold PREVIEW ONLY: " or "WoWGold: ")..G.status.."   "..G.coverageText)
    if G.emptyReason then print(G.emptyReason) end
end

local function view()
    local selected=G.results[G.chosen or 1]
    if selected then
        return {item=selected.item,mode=G.lotMode,rank=G.lastRank,recipe=selected.best.plan and selected.best.plan[1] or 0}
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

function G.preview(budget)
    if G.busy or waiting then return end
    if budget and (not G.books or not recent(G.scanTime)) then
        status("Preview requires a recent scan. Open the auctioneer and scan first.")
        return
    end
    G.previewBudget=budget
    if not recent(G.scanTime) then session(G.scanTime) end
    G.recalculate()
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
    if G.previewBudget then status("End preview before requesting a new scan.") return end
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
    "PLAYER_LOGIN","PLAYER_LOGOUT"}) do frame:RegisterEvent(event) end
frame:SetScript("OnEvent",function(_,event)
    if event=="PLAYER_LOGIN" then
        if WoWGoldCharacter and WoWGoldCharacter.settings then
            for k,v in pairs(WoWGoldCharacter.settings) do config[k]=v end
        end
        -- Old settings may include a test minimum or the former 5,000-unit cap.
        config.minimum=math.max(config.minimum,G.limits.net)
        config.goal=math.max(config.minimum,config.goal)
        config.hourly=math.max(config.hourly,G.limits.hourly)
        config.limit=math.max(config.limit,G.limits.volume)
        if not positive(config.setup) or config.setup>86400 then config.setup=G.limits.setup end
        if not ({fast=true,best=true,roi=true,afk=true})[config.rank] then config.rank="fast" end
        WoWGoldCharacter.settings=config
        C_Timer.After(0,restore)
    elseif event=="PLAYER_LOGOUT" and WoWGoldCharacter then
        if not G.previewBudget then WoWGoldCharacter.scanView=view() or WoWGoldCharacter.scanView end
    elseif event=="AUCTION_HOUSE_SHOW" then
        opened=true
        if G.refresh then G.refresh() end
    elseif event=="AUCTION_HOUSE_CLOSED" then
        opened=false
        if waiting or reading then G.stop() end
    elseif event=="REPLICATE_ITEM_LIST_UPDATE" and waiting then
        local token=generation
        C_Timer.After(1.5,function() settle(token,AH.GetNumReplicateItems()) end)
    end
end)
