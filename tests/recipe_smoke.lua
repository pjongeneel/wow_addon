-- Offline integration test of recipe/ownership migration and timing collection.
local now,player,build=1000,"Engineer","71427"
local callbacks,timers,reads,spellCalls={}, {},0,0
local function drain()
    local total=0
    while #timers>0 do
        table.remove(timers,1)()
        total=total+1
        assert(total<1000)
    end
end
C_Timer={After=function(_,fn) timers[#timers+1]=fn end}
SlashCmdList={}
function GetTime() return now end
function UnitFullName() return player,"Realm" end
function GetCurrentRegion() return 1 end
function UnitFactionGroup() return "Alliance" end
function CreateFrame()
    return {RegisterEvent=function() end,SetScript=function(_,_,fn) callbacks[#callbacks+1]=fn end}
end
local function event(name,...)
    for _,handler in ipairs(callbacks) do handler(nil,name,...) end
end
local function slot(id,count) return {required=true,reagents={{itemID=id}},quantityRequired=count} end
local schematics={
    [3918]={recipeID=3918,quantityMin=1,quantityMax=1,outputItemID=4357,reagentSlotSchematics={slot(2835,1)}},
    [3919]={recipeID=3919,quantityMin=2,quantityMax=2,outputItemID=4358,reagentSlotSchematics={slot(2589,1),slot(4357,1)}},
    [9001]={recipeID=9001,quantityMin=1,quantityMax=2,outputItemID=7282,reagentSlotSchematics={slot(99999,1)}}}
local known={[3918]=true,[3919]=true}
local mapping={[2413]=3918,[2414]=3919,[4993]=9001}
local function info(spell)
    return {recipeID=spell,learned=known[spell]==true}
end
C_TradeSkillUI={
    GetRecipeInfoForSkillLineAbility=function(id)
        if mapping[id] then local v=info(mapping[id]) v.skillLineAbilityID=id return v end
    end,
    GetRecipeInfo=info,
    GetFilteredRecipeIDs=function() return {3919} end,
    GetRecipeSchematic=function(spell) reads=reads+1 return schematics[spell] end,
}
C_Spell={GetSpellInfo=function(spell)
    spellCalls=spellCalls+1
    return {spellID=spell,castTime=5125}
end}
local G
WoWGoldProbeDB={}
local chars={}
local function login()
    callbacks,timers={},{}
    chars[player]=chars[player] or {ranges={},learned={},known={}}
    WoWGoldCharacter=chars[player]
    G={build=build,readable=function()return true end,refresh=function()end,name=tostring,config={}}
    assert(loadfile("addon/WoWGoldProbe/Catalog.lua"))("test",G)
    assert(loadfile("addon/WoWGoldProbe/Recipes.lua"))("test",G)
    event("PLAYER_LOGIN")
    drain()
end
login()
assert(G.recipeRanges[2414].min==2 and G.recipeRanges[2414].max==2 and G.recipeTimes[2414]==5125)
assert(G.recipeOwners[2414][1]=="Engineer" and not G.recipeRanges[4993])
assert(WoWGoldProbeDB["T:2413"]=="4357|3918|5125|71427")
assert(not WoWGoldProbeDB["T:4993"],"wrong ingredient list accepted")
assert(spellCalls==2)
local function success(spell,sec)
    now=now+sec
    event("UNIT_SPELLCAST_SUCCEEDED","player","cast",spell)
end
success(3919,1)
success(3919,5.5)
success(3919,5.6)
success(3919,45)
assert(not rawget(G.ownerTimes.Engineer,2414))
success(3919,5.7)
assert(G.ownerTimes.Engineer[2414]==5600,"cadence median or idle gap rejection failed")
event("UNIT_SPELLCAST_INTERRUPTED","player")
success(3919,8)
assert(G.ownerTimes.Engineer[2414]==5600)
event("PLAYER_LOGOUT")
-- A generic negative isn't evidence of losing a trained recipe.
known={}
C_SpellBook={IsSpellKnown=function(spell) return false end}
login()
assert(WoWGoldCharacter.learned[2414]==4358 and WoWGoldCharacter.learned[2413]==4357)
-- Pure spellbook evidence also discovers newly learned recipes on login.
WoWGoldCharacter.learned[2413]=nil
C_SpellBook.IsSpellKnown=function(spell) return spell==3918 end
login()
assert(WoWGoldCharacter.learned[2413]==4357)
C_SpellBook=nil
player="Leatherworker"
login()
assert(G.recipeRanges[2414].min==2 and not WoWGoldCharacter.learned[2414])
assert(G.recipeOwners[2414][1]=="Engineer" and #G.recipeOwners[2414]==1)
assert(G.ownerTimes.Engineer[2414]==5600 and G.ownerTimes.Leatherworker[2414]==5125)
assert(spellCalls==2,"warm login repeated the spell lookups")
known[3919]=true
C_TradeSkillUI.IsTradeSkillLinked=function() return true end
event("TRADE_SKILL_SHOW")
drain()
assert(not WoWGoldCharacter.learned[2414])
C_TradeSkillUI.IsTradeSkillLinked=nil
event("TRADE_SKILL_LIST_UPDATE")
drain()
assert(WoWGoldCharacter.learned[2414]==4358 and #G.recipeOwners[2414]==2)
assert(G.recipeOwners[2414][1]=="Leatherworker","current crafter should be preferred")
known[3919]=false
event("TRADE_SKILL_LIST_UPDATE")
drain()
assert(not WoWGoldCharacter.learned[2414] and #G.recipeOwners[2414]==1)
C_Spell.GetSpellInfo=function() return {castTime=0} end
SlashCmdList.WOWGOLDRECIPES("refresh")
drain()
assert(not G.recipeTimes[2414] and not WoWGoldProbeDB["T:2414"])
print("Recipe matching, cache, ownership, event and spell timing checks passed")
