-- Per-build recipe evidence and per-character ownership. Read-only game APIs.
local _,G=...
local frame=CreateFrame("Frame")
local byOutput,ids={},{}
for rid,r in pairs(G.recipes) do
    ids[#ids+1]=rid
    local list=byOutput[r[1]] or {}
    list[#list+1]=rid
    byOutput[r[1]]=list
end
table.sort(ids)
G.byOutput=byOutput
local function positive(n)
    return G.readable(n) and type(n)=="number" and n>0 and n<2^31 and n==math.floor(n)
end
local function goodRange(id,low,high)
    return positive(id) and positive(low) and positive(high) and high>=low
end

-- Exact required inputs disambiguate recipes which share an output. Never
-- equate a vendor feed's recipe key with a crafting spell ID.
local function matches(parts,slots)
    if not slots or #slots==0 then return false end
    local required={}
    for _,slot in ipairs(slots) do
        if slot.required~=false then
            local options=slot.reagents
            if not options or #options~=1 or not positive(options[1].itemID) or
               not positive(slot.quantityRequired) or (slot.variableQuantities and #slot.variableQuantities>0) then
                return false
            end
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
local function identify(item,slots,hint)
    if not positive(item) or not byOutput[item] then return end
    local candidates=byOutput[item]
    if not slots or #slots==0 then
        -- Legacy profession lists can supply only an output link.
        if not hint and #candidates==1 then return candidates[1] end
        return
    end
    local found
    for _,rid in ipairs(candidates) do
        if (not hint or hint==rid) and matches(G.recipes[rid][4],slots) then
            if found then return end
            found=rid
        end
    end
    return found
end

local account,char,who,realm,market
local ranges,owners,counts={},{},{}
local running,dirty,requestRefresh=false,false,false
local function personal()
    local api=C_TradeSkillUI
    return not api or not ((api.IsTradeSkillLinked and api.IsTradeSkillLinked()) or
        (api.IsTradeSkillGuild and api.IsTradeSkillGuild()) or
        (api.IsTradeSkillGuildMember and api.IsTradeSkillGuildMember()) or
        (api.IsNPCCrafting and api.IsNPCCrafting()))
end
local function signature(rid)
    local r=G.recipes[rid]
    return r[1].."|"..table.concat(r[4],",")
end
-- Spell data and measured cadence are independent of the catalog yield.
-- Use only validated spell mappings. Never count an unknown duration as zero.
local baseTimes,bySpell={},{}
G.recipeTimes=baseTimes
local function readTime(rid,spell,force)
    if not positive(spell) then return end
    bySpell[spell]=rid
    local key="T:"..rid
    local old=account[key]
    if not force and type(old)=="string" then
        local id,s,ms,build=old:match("^(%d+)|(%d+)|(%d+)|(%d+)$")
        ms=tonumber(ms)
        if build==G.build and tonumber(id)==G.recipes[rid][1] and tonumber(s)==spell and positive(ms) and ms<=3600000 then
            baseTimes[rid]=ms
            return
        end
    end
    local value
    if C_Spell and C_Spell.GetSpellInfo then
        local ok,info=pcall(C_Spell.GetSpellInfo,spell)
        if ok and G.readable(info) and type(info)=="table" and G.readable(info.spellID) and
           (not info.spellID or info.spellID==spell) then value=info.castTime end
    end
    if positive(value) and value<=3600000 then
        account[key]=string.format("%d|%d|%d|%s",G.recipes[rid][1],spell,value,G.build)
    else
        value=nil
        account[key]=nil
    end
    if value~=baseTimes[rid] then dirty=true end
    baseTimes[rid]=value
end

-- Player-only successes. An interruption, other cast or long gap starts a
-- fresh sequence. Save up to seven cadence samples per recipe and crafter.
local lastSpell,lastAt
local finish
local sampleRefresh=false
local function refreshAfterCrafting()
    if lastAt and GetTime()-lastAt<3 then C_Timer.After(3,refreshAfterCrafting) return end
    sampleRefresh=false
    finish()
end
local function sample(unit,spell)
    if not account or not G.readable(unit) or unit~="player" or not positive(spell) then return end
    if not bySpell[spell] then lastSpell,lastAt=nil,nil return end
    local rid=bySpell[spell]
    local at=GetTime()
    local delta=lastSpell==spell and math.floor((at-lastAt)*1000+0.5)
    lastSpell,lastAt=spell,at
    local base=baseTimes[rid]
    if not base or not delta or delta<base*0.7 or delta>base*1.5+500 then return end
    local samples=account.crafters[who].samples
    local list=samples[rid]
    if not list or list.spell~=spell or list.base~=base then
        list={spell=spell,base=base,values={}}
        samples[rid]=list
    end
    local values=list.values
    values[#values+1]=delta
    if #values>7 then table.remove(values,1) end
    if #values>=3 then
        local sorted={}
        for i,v in ipairs(values) do sorted[i]=v end
        table.sort(sorted)
        -- Avoid overstating hourly income from a lucky short interval.
        list.ms=math.max(base,sorted[math.floor(#sorted/2)+1])
        if G.ownerTimes[who] and G.ownerTimes[who][rid]~=list.ms then
            G.ownerTimes[who][rid]=list.ms
            dirty=true
            if G.books and not sampleRefresh then
                sampleRefresh=true
                C_Timer.After(3,refreshAfterCrafting)
            end
        end
    end
end
local function saveRange(rid,low,high,spell,slots,force)
    local item=G.recipes[rid][1]
    if positive(spell) and slots and #slots>0 then
        account.recipeSpells[rid]={spell=spell,signature=signature(rid)}
        readTime(rid,spell,force)
    end
    if not goodRange(item,low,high) then return end
    local row=ranges[rid]
    if not row or row.min~=low or row.max~=high then
        row={item=item,min=low,max=high}
        ranges[rid]=row
        account["Y:"..rid]=string.format("%d|%d|%d|%s",item,low,high,G.build)
        dirty=true
    end
    return row
end
local function learn(rid,low,high)
    local id=G.recipes[rid][1]
    if char.learned[rid]~=id then dirty=true end
    char.known[id]=char.known[id] or true
    char.learned[rid]=id
    if positive(low) and high==nil and #byOutput[id]==1 then char.known[id]=low end
    local range=ranges[rid]
    if range then char.ranges[rid]={item=id,min=range.min,max=range.max} end
end
local function forget(rid)
    if not char.learned[rid] then return end
    char.learned[rid]=nil
    local item=G.recipes[rid][1]
    dirty=true
    for _,other in ipairs(byOutput[item]) do
        if char.learned[other]==item then return end
    end
    char.known[item]=nil
end

-- Include only compatible faction/region/ruleset records. Names stay in
-- SavedVariables, never in a packaged catalog or a generated watchlist.
local function rebuild()
    owners={}
    G.ownerTimes={}
    local total,here,across,timed=0,0,0,0
    local roster={}
    for key,entry in pairs(account.crafters) do
        if type(entry)=="table" and entry.market==market and type(entry.learned)=="table" and
           type(entry.name)=="string" and key~=who then roster[#roster+1]=key end
    end
    table.sort(roster)
    table.insert(roster,1,who)
    for _,key in ipairs(roster) do
        local entry=account.crafters[key]
        local known=key==who and char.learned or entry.learned
        local label=entry.name
        if entry.realm~=realm then label=label.."-"..entry.realm end
        local times=setmetatable({},{__index=baseTimes})
        G.ownerTimes[label]=times
        if key==who then G.ownerTimes[who]=times end
        for rid,list in pairs(entry.samples or {}) do
            if type(list)=="table" and list.base==baseTimes[rid] and list.base and positive(list.ms)
               and bySpell[list.spell]==rid and list.ms>=list.base and list.ms<=list.base*1.5+500 then
                times[rid]=list.ms
            end
        end
        for rid,item in pairs(known) do
            local r=G.recipes[rid]
            if r and r[1]==item then
                if not owners[rid] then owners[rid]={} across=across+1 end
                owners[rid][#owners[rid]+1]=label
                if key==who then here=here+1 end
            end
        end
    end
    for _ in pairs(ranges) do total=total+1 end
    for _ in pairs(baseTimes) do timed=timed+1 end
    counts.total,counts.here,counts.across,counts.timed=total,here,across,timed
    G.recipeOwners,G.recipeRanges=owners,ranges
end
finish=function()
    local entry=account.crafters[who]
    entry.learned={}
    for rid,item in pairs(char.learned) do
        if G.recipes[rid] and G.recipes[rid][1]==item then entry.learned[rid]=item end
    end
    rebuild()
    if G.refresh then G.refresh() end
    if dirty and not running and G.books and G.scanTime and GetServerTime()-G.scanTime<G.scanLifetime then
        if G.busy then
            if not requestRefresh then
                requestRefresh=true
                C_Timer.After(0.5,function() requestRefresh=false finish() end)
            end
        else
            dirty=false
            G.recalculate()
        end
    end
end
-- Forever returns learned=false for generic skill-line metadata before
-- the profession is open, even for the character's own learned spells.
-- Accept positive spellbook evidence. Only a personal list may revoke.
local function ownership(rid,spell,info,background,low,high)
    if not background then
        if info.learned and not info.disabled then learn(rid,low,high)
        elseif info.learned==false or info.disabled then forget(rid) end
        return
    end
    local lookup=C_SpellBook and C_SpellBook.IsSpellKnown
    if lookup then
        local ok,known=pcall(lookup,spell)
        if ok and G.readable(known) and known==true then
            counts.fromBook=counts.fromBook+1
            learn(rid,low,high)
            return
        end
    end
    if info.learned and not info.disabled then learn(rid,low,high) end
end
local function readRecipe(spell,info,hint,force,background)
    local api=C_TradeSkillUI
    if not info or not positive(spell) then return end
    local s=api.GetRecipeSchematic and api.GetRecipeSchematic(spell,false)
    if s and s.recipeID and s.recipeID~=spell then return end
    local item=s and s.outputItemID
    if not item and not hint and api.GetRecipeItemLink then
        local link=api.GetRecipeItemLink(spell)
        item=link and tonumber(link:match("item:(%d+)"))
    end
    local slots=s and s.reagentSlotSchematics
    local rid=identify(item,slots,hint)
    if not rid then return end
    local low,high=s and s.quantityMin,s and s.quantityMax
    saveRange(rid,low,high,spell,slots,force)
    ownership(rid,spell,info,background,low,high)
    return rid
end

-- Never replace a whole profession from a filtered/partial list. Only a
-- positive match or explicit known/unknown flag can change ownership.
local function readWindow()
    if not account or not personal() then return end
    local api=C_TradeSkillUI
    local list=api and (api.GetAllRecipeIDs or api.GetFilteredRecipeIDs)
    if list and api.GetRecipeInfo then
        for _,spell in ipairs(list() or {}) do
            local ok,info=pcall(api.GetRecipeInfo,spell)
            if ok and info then
                local hint=info.skillLineAbilityID
                if not positive(hint) or not G.recipes[hint] then hint=nil end
                pcall(readRecipe,spell,info,hint)
            end
        end
    elseif GetNumTradeSkills and GetTradeSkillItemLink and GetTradeSkillNumMade and
            not (IsTradeSkillLinked and IsTradeSkillLinked()) then
        for index=1,GetNumTradeSkills() do
            local link=GetTradeSkillItemLink(index)
            local rid=identify(link and tonumber(link:match("item:(%d+)")))
            if rid then
                local low,high=GetTradeSkillNumMade(index)
                saveRange(rid,low,high)
                learn(rid,low,high)
            end
        end
    end
    finish()
end
local scheduled=false
local function queueWindow()
    if scheduled or not account then return end
    scheduled=true
    C_Timer.After(0.4,function()
        scheduled=false
        if not pcall(readWindow) then print("WoWGold: profession data unavailable. Reopen the profession to retry.") end
    end)
end

-- Scan the compact list of known ability IDs only. On subsequent logins the
-- character's ownership is refreshed using inexpensive recipe info. Matching
-- schematics are reused unless explicitly refreshed or the game build changes.
local function probe(rid,force)
    local api=C_TradeSkillUI
    local cached=account.recipeSpells[rid]
    local info=api.GetRecipeInfoForSkillLineAbility and api.GetRecipeInfoForSkillLineAbility(rid)
    if not info and cached and api.GetRecipeInfo then info=api.GetRecipeInfo(cached.spell) end
    if not info or not positive(info.recipeID) then return end
    if info.skillLineAbilityID and info.skillLineAbilityID~=rid then return end
    counts.mapped=counts.mapped+1
    local spell=info.recipeID
    if not force and ranges[rid] and cached and cached.spell==spell and cached.signature==signature(rid) then
        if not baseTimes[rid] then readTime(rid,spell) end
        counts.reused=counts.reused+1
        ownership(rid,spell,info,true)
    else
        counts.queries=counts.queries+1
        if readRecipe(spell,info,rid,force,true) then counts.matched=counts.matched+1 end
    end
end
local function scan(force)
    if running or not account then return end
    local api=C_TradeSkillUI
    if not api or not api.GetRecipeSchematic or
       not (api.GetRecipeInfoForSkillLineAbility or (next(account.recipeSpells) and api.GetRecipeInfo)) then
        counts.unavailable=true
        return
    end
    counts.unavailable=false
    counts.fromBook=0
    counts.processed,counts.mapped,counts.matched,counts.queries,counts.reused,counts.errors=0,0,0,0,0,0
    running=true
    local function batch()
        if G.busy or (InCombatLockdown and InCombatLockdown()) or not personal() then
            C_Timer.After(1,batch)
            return
        end
        local deadline=debugprofilestop and debugprofilestop()+2
        for n=1,20 do
            local rid=ids[counts.processed+1]
            if not rid then break end
            if not pcall(probe,rid,force) then counts.errors=counts.errors+1 end
            counts.processed=counts.processed+1
            if deadline and debugprofilestop()>=deadline then break end
        end
        if counts.processed<#ids then C_Timer.After(0.05,batch) return end
        running=false
        finish()
    end
    batch()
end
function G.recipeStatus()
    if not account then return "Recipes loading" end
    local progress=running and ("Checking "..counts.processed.."/"..#ids) or ("Yields "..counts.total.."/"..#ids)
    return progress.."   Timed "..counts.timed.."   Here "..counts.here.."   Account "..counts.across
end
local function start()
    account,char=WoWGoldProbeDB,WoWGoldCharacter
    account.recipeSpells=account.recipeSpells or {}
    account.crafters=account.crafters or {}
    local name,server=UnitFullName("player")
    realm=server and server~="" and server or (GetRealmName and GetRealmName()) or ""
    name=name or (UnitName and UnitName("player")) or "Player"
    market=tostring(GetCurrentRegion and GetCurrentRegion() or 1).."/"..tostring(UnitFactionGroup("player"))
    who=market.."/"..realm.."/"..name
    G.currentCrafter=name
    local previous=account.crafters[who]
    account.crafters[who]={name=name,realm=realm,market=market,learned={},
        samples=type(previous)=="table" and previous.samples or {}}
    for _,rid in ipairs(ids) do
        local row=account["Y:"..rid]
        local mapping=account.recipeSpells[rid]
        if mapping and (type(mapping)~="table" or not positive(mapping.spell) or mapping.signature~=signature(rid)) then
            account.recipeSpells[rid],account["Y:"..rid]=nil,nil
            char.ranges[rid],char.learned[rid]=nil,nil
            account["T:"..rid]=nil
            row=nil
        elseif mapping then
            readTime(rid,mapping.spell)
        end
        if type(row)=="string" then
            local item,low,high,version=row:match("^(%d+)|(%d+)|(%d+)|(%d+)$")
            item,low,high=tonumber(item),tonumber(low),tonumber(high)
            if version==G.build and item==G.recipes[rid][1] and goodRange(item,low,high) then
                ranges[rid]={item=item,min=low,max=high}
            else account["Y:"..rid]=nil end
        end
        -- Migrate 0.5.2's per-character ranges without assuming ownership
        -- merely because another character supplied a yield.
        local prior=char.ranges[rid]
        if not ranges[rid] and type(prior)=="table" and prior.item==G.recipes[rid][1] then
            saveRange(rid,prior.min,prior.max)
        end
    end
    finish()
    C_Timer.After(1.5,function() scan(false) end)
end
local function describe(rid)
    local recipe=G.recipes[rid]
    local row=ranges[rid]
    local y=row and (row.min==row.max and tostring(row.min) or row.min.."-"..row.max).." client" or
        (recipe[2]>0 and recipe[2].." estimated" or "unknown")
    print(G.name(recipe[1]).."   #"..rid.."   "..y.." per craft")
    local time=baseTimes[rid]
    local observed=G.ownerTimes and G.ownerTimes[who] and rawget(G.ownerTimes[who],rid)
    print("Cast "..(time and string.format("%.3fs",time/1000) or "unknown")..
        (observed and string.format(" / measured %.3fs",observed/1000) or ""))
    print("Crafter: "..(owners[rid] and table.concat(owners[rid],", ") or "none recorded"))
    local parts={}
    for j=1,#recipe[4],2 do parts[#parts+1]=G.name(recipe[4][j]).." x"..recipe[4][j+1] end
    print("Requires: "..table.concat(parts,", "))
end
SLASH_WOWGOLDRECIPES1="/wgrecipes"
SlashCmdList.WOWGOLDRECIPES=function(message)
    if not account then return end
    local cmd=(message or ""):lower():match("^%s*(.-)%s*$")
    local item=tonumber(cmd)
    if item and byOutput[item] then
        for _,rid in ipairs(byOutput[item]) do describe(rid) end
        return
    elseif cmd=="refresh" then
        scan(true)
    elseif cmd=="account" or cmd=="learned" or cmd=="all" or cmd=="strict" or cmd=="estimates" then
        if G.busy then print("WoWGold: wait for the current calculation.") return end
        if cmd=="strict" or cmd=="estimates" then G.config.confirmedOnly=cmd=="strict"
        else G.config.scope=({account="Account Learned",learned="Learned",all="All"})[cmd] end
        char.settings=G.config
        if G.books then G.recalculate() end
        G.refresh()
        print("WoWGold: "..G.config.scope.." / "..(G.config.confirmedOnly and "confirmed yields only" or "estimates allowed"))
        return
    elseif cmd~="" then
        print("WoWGold: /wgrecipes [output ID, account, learned, all, strict, estimates, refresh]")
        return
    end
    print("WoWGold: "..G.recipeStatus())
    if counts.unavailable then print("Open your own profession windows to import recipes.")
    elseif counts.processed then
        print("IDs "..counts.processed.."   read "..counts.queries.."   reused "..counts.reused.."   spellbook "..counts.fromBook.."   errors "..counts.errors)
    end
    for key,entry in pairs(account.crafters) do
        if type(entry)=="table" and entry.market==market and type(entry.learned)=="table" then
            local profs,parts={},{}
            for rid,itemID in pairs(entry.learned) do
                local r=G.recipes[rid]
                if r and r[1]==itemID then profs[r[3]]=(profs[r[3]] or 0)+1 end
            end
            for prof,n in pairs(profs) do parts[#parts+1]=prof.." "..n end
            table.sort(parts)
            print(entry.name.."   "..(#parts>0 and table.concat(parts,", ") or "No recipes recorded"))
        end
    end
end
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:RegisterEvent("TRADE_SKILL_SHOW")
frame:RegisterEvent("TRADE_SKILL_LIST_UPDATE")
frame:RegisterEvent("TRADE_SKILL_DATA_SOURCE_CHANGED")
frame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
frame:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
frame:RegisterEvent("UNIT_SPELLCAST_FAILED")
frame:SetScript("OnEvent",function(_,event,unit,_,spell)
    if event=="UNIT_SPELLCAST_SUCCEEDED" then sample(unit,spell)
    elseif event=="UNIT_SPELLCAST_INTERRUPTED" or event=="UNIT_SPELLCAST_FAILED" then
        if G.readable(unit) and unit=="player" then lastSpell,lastAt=nil,nil end
    elseif event=="PLAYER_LOGIN" then start()
    elseif event=="PLAYER_LOGOUT" then
        if account then
            local entry=account.crafters[who]
            entry.learned={}
            for rid,item in pairs(char.learned) do entry.learned[rid]=item end
        end
    else queueWindow() end
end)
