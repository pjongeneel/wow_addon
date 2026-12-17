local _,G=...
local win=CreateFrame("Frame","WoWGoldWindow",UIParent,"BackdropTemplate")
win:SetSize(792,660)
win:SetPoint("CENTER")
win:SetFrameStrata("DIALOG")
win:SetClampedToScreen(true)
win:EnableMouse(true)
win:SetMovable(true)
win:RegisterForDrag("LeftButton")
win:SetScript("OnDragStart",function(self) self:StartMoving() end)
win:SetScript("OnDragStop",function(self) self:StopMovingOrSizing() end)
win:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Buttons\\WHITE8X8",edgeSize=1})
win:SetBackdropColor(0.045,0.085,0.13,0.98)
win:SetBackdropBorderColor(0.38,0.5,0.59,1)
win:Hide()
table.insert(UISpecialFrames,"WoWGoldWindow")
local function label(parent,x,y,w,h,font)
    local f=parent:CreateFontString(nil,"OVERLAY",font or "GameFontHighlight")
    f:SetPoint("TOPLEFT",x,-y)
    f:SetWidth(w)
    f:SetHeight(h)
    f:SetJustifyH("LEFT")
    f:SetJustifyV("TOP")
    return f
end
local function button(x,y,w,caption,fn)
    local b=CreateFrame("Button",nil,win,"UIPanelButtonTemplate")
    b:SetSize(w,26)
    b:SetPoint("TOPLEFT",x,-y)
    b:SetText(caption)
    b:SetScript("OnClick",fn)
    return b
end
local function input(x,y,w)
    local edit=CreateFrame("EditBox",nil,win,"InputBoxTemplate")
    edit:SetPoint("TOPLEFT",x,-y)
    edit:SetSize(w,25)
    edit:SetAutoFocus(false)
    edit:SetMaxLetters(18)
    edit:SetScript("OnEscapePressed",function(self) self:ClearFocus() end)
    edit:SetScript("OnEnterPressed",function(self) self:ClearFocus() end)
    return edit
end
local function bar(x,y,w,h)
    local t=win:CreateTexture(nil,"BACKGROUND")
    t:SetColorTexture(0.29,0.4,0.48,0.6)
    t:SetPoint("TOPLEFT",x,-y)
    t:SetSize(w,h)
end
label(win,20,17,300,26,"GameFontNormalLarge"):SetText("WoWGold    /    Alliance")
button(735,12,40,"X",function() win:Hide() end)
local message=label(win,20,52,753,26)
local scopes={"All","Direct","Learned","Account Learned"}
for _,p in ipairs(G.professions) do scopes[#scopes+1]=p end
local function rotate(list,value)
    for i,x in ipairs(list) do if x==value then return list[i%#list+1] end end
    return list[1]
end

-- Bare numbers preserve the original whole-gold fields. Parse in copper
-- without floating-point rounding or silently accepting malformed input.
local function amount(text)
    text=text:lower():gsub("%s+","")
    if text:match("^%d+$") then text=text.."g" end
    local value,previous,offset=0,10001,1
    local units={g=10000,s=100,c=1}
    for at,n,u,following in text:gmatch("()(%d+)([gsc])()") do
        if at~=offset or units[u]>=previous then return end
        value=value+tonumber(n)*units[u]
        previous,offset=units[u],following
    end
    if offset==#text+1 and offset>1 and value<=99999999999 then return value end
end
G.parseAmount=amount
local function compact(n)
    if not n then return "" end
    local g,s,c=math.floor(n/10000),math.floor(n/100)%100,n%100
    return (g>0 and g.."g" or "")..(s>0 and s.."s" or "")..(c>0 and c.."c" or "")
end
local scope
local minBox=input(387,93,83)
local goalBox=input(482,93,83)
local budgetBox=input(577,93,87)
label(win,382,78,90,16,"GameFontNormalSmall"):SetText("Min (g/s/c)")
label(win,477,78,90,16,"GameFontNormalSmall"):SetText("Goal (g/s/c)")
label(win,572,78,96,16,"GameFontNormalSmall"):SetText("Cap (g/s/c)")
local rateBox=input(360,23,80)
local setupBox=input(455,23,80)
label(win,355,8,91,16,"GameFontNormalSmall"):SetText("Min gold/hr")
label(win,450,8,95,16,"GameFontNormalSmall"):SetText("Setup (sec)")
local ranks={"fast","best","roi","afk"}
local rankNames={fast="Gold/hour",best="Total profit",roi="ROI",afk="AFK crafts"}
local function fields()
    minBox:SetText(compact(G.config.minimum))
    goalBox:SetText(compact(G.config.goal))
    budgetBox:SetText(compact(G.config.budget))
    rateBox:SetText(G.config.hourly==0 and "0" or compact(G.config.hourly))
    setupBox:SetText(tostring(G.config.setup))
end
local function apply()
    if G.busy then return false end
    local cfg=G.config
    local minimum,goal=amount(minBox:GetText()),amount(goalBox:GetText())
    local text=budgetBox:GetText()
    local cap=text:match("^%s*$") and 0 or amount(text)
    local hourly=amount(rateBox:GetText())
    local setup=tonumber(setupBox:GetText():match("^%s*(%d+)%s*$") or "")
    if not minimum or minimum<G.limits.net or not goal or not cap or not hourly or hourly<G.limits.hourly
       or not setup or setup<1 or setup>86400 then
        G.status="Enter amounts like 2g50s. Min 2g, rate 5g/h or more. Setup must be 1-86400 seconds."
        G.refresh()
        return false
    end
    cfg.hourly,cfg.setup=hourly,setup
    cfg.minimum,cfg.goal,cfg.budget=minimum,math.max(minimum,goal),cap>0 and cap or nil
    WoWGoldCharacter.settings=cfg
    fields()
    return true
end
local function show()
    fields()
    win:Show()
    G.refresh()
end
win:RegisterEvent("PLAYER_LOGOUT")
win:RegisterEvent("PLAYER_ENTERING_WORLD")
win:SetScript("OnEvent",function(_,event,_,isReload)
    if not WoWGoldCharacter then return end
    if event=="PLAYER_LOGOUT" then
        WoWGoldCharacter.panelOpen=win:IsShown()
    elseif isReload and WoWGoldCharacter.panelOpen then
        show()
    end
end)
local rankButton=button(548,21,178,"Rank: Gold/hour",function()
    if not apply() then return end
    G.config.rank=rotate(ranks,G.config.rank)
    if G.config.rank=="afk" and G.config.scope=="Direct" then G.config.scope="All" end
    if G.books then G.recalculate() else G.refresh() end
end)
local scanButton=button(18,92,93,"Scan AH",function() if apply() then G.scan() end end)
button(115,92,111,"Recalculate",function() if apply() then G.recalculate() end end)
scope=button(230,92,141,"All",function()
    if not apply() then return end
    G.config.scope=rotate(scopes,G.config.scope)
    if G.config.rank=="afk" and G.config.scope=="Direct" then G.config.rank="fast" end
    if G.books then G.recalculate() else G.refresh() end
end)
local stop=button(671,92,103,"Stop",function()
    if G.busy then G.stop()
    elseif G.previewBudget then G.preview(nil) end
end)
bar(20,131,752,1)
bar(342,145,1,340)
local ranking=label(win,20,144,310,18,"GameFontNormalSmall")
local page=label(win,110,463,155,20)
page:SetJustifyH("CENTER")
local title=label(win,358,145,410,23,"GameFontNormalLarge")
local crafter=label(win,358,168,410,18,"GameFontNormalSmall")
local desc=label(win,358,187,410,58)
local timing=label(win,358,243,412,19,"GameFontNormalSmall")
local live=label(win,358,263,412,34,"GameFontHighlightSmall")
local shopping=label(win,358,298,412,153,"GameFontHighlightSmall")
shopping:SetSpacing(3)
local coverage=label(win,20,506,752,20,"GameFontHighlightSmall")
local footer=label(win,20,532,752,40,"GameFontHighlightSmall")
bar(20,496,752,1)
bar(20,573,752,1)
local dbText=label(win,20,588,535,22,"GameFontHighlightSmall")
local pause=button(559,582,92,"Pause",function()
    G.vendorControl(G.vendorPaused() and "resume" or "pause")
end)
local verify=button(655,582,120,"Reverify",function() G.vendorControl("reverify") end)
bar(20,614,752,1)
local recipeText=label(win,20,629,525,21,"GameFontHighlightSmall")
local yieldFilter=button(552,623,222,"Yields: Allow estimates",function()
    if not apply() then return end
    G.config.confirmedOnly=not G.config.confirmedOnly
    if G.books then G.recalculate() else G.refresh() end
end)
local buttons={}
local modes={"fast","best","roi","first","preferred"}
local modeNames={fast="Top rate",roi="Top ROI",preferred="Goal lot",first="Min lot",best="Max net"}
local function selected(group)
    return group and (group[G.lotMode or "preferred"] or group.first)
end
local function choose(index)
    G.chosen=index
    G.select(selected(G.results[index]))
    G.refresh()
end
for i=1,5 do
    local line=i
    local b=CreateFrame("Button",nil,win)
    b:SetSize(312,54)
    b:SetPoint("TOPLEFT",18,-(166+(i-1)*56))
    b.bg=b:CreateTexture(nil,"BACKGROUND")
    b.bg:SetAllPoints()
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    b.title=label(b,7,6,298,20)
    b.note=label(b,7,28,298,20,"GameFontHighlightSmall")
    b:SetScript("OnClick",function() choose((G.page-1)*5+line) end)
    buttons[i]=b
end
button(20,456,75,"Prev",function()
    if (G.page or 1)>1 then G.page=G.page-1 choose((G.page-1)*5+1) end
end)
button(256,456,75,"Next",function()
    if (G.page or 1)*5<#G.results then G.page=G.page+1 choose((G.page-1)*5+1) end
end)
local modeButton=button(359,456,120,"Goal lot",function()
    G.lotMode=rotate(modes,G.lotMode or "preferred")
    choose(G.chosen or 1)
end)
local nextMaterial=button(488,456,128,"Next material",function() SlashCmdList.WOWGOLDNEXT() end)
local printButton=button(625,456,149,"Print full plan",function()
    local lot=selected(G.results[G.chosen or 1])
    if lot then G.printPlan(lot) end
end)
local function clipped(x,n) return x:len()>n and x:sub(1,n-2)..".." or x end
function G.refresh()
    if not win:IsShown() then return end
    local preview=G.previewBudget and ("|cffffcd66PREVIEW ONLY / "..compact(G.previewBudget).." / |r") or ""
    message:SetText(preview..G.status)
    stop:SetText(G.previewBudget and not G.busy and "End preview" or "Stop")
    scanButton:SetEnabled(not G.previewBudget and not G.busy)
    stop:SetEnabled(G.busy or G.previewBudget~=nil)
    local canShop=not G.previewBudget and not G.busy and #G.results>0
    nextMaterial:SetEnabled(canShop)
    printButton:SetEnabled(canShop)
    dbText:SetText("Vendor DB   "..G.vendorStatus())
    recipeText:SetText("Recipes   "..G.recipeStatus())
    yieldFilter:SetText(G.config.confirmedOnly and "Yields: Confirmed only" or "Yields: Allow estimates")
    rankButton:SetText("Rank: "..rankNames[G.config.rank])
    ranking:SetText("RANKED BY "..rankNames[G.config.rank]:upper())
    timing:SetText("")
    crafter:SetText("")
    pause:SetText(G.vendorPaused() and "Resume" or "Pause")
    coverage:SetText(G.coverage and G.coverageText or "")
    scope:SetText(G.config.scope)
    G.page=G.page or 1
    local count=#G.results
    page:SetText(G.page.." / "..math.max(1,math.ceil(count/5)))
    for i,b in ipairs(buttons) do
        local index=(G.page-1)*5+i
        local group=G.results[index]
        if group then
            b:Show()
            if index==G.chosen then b.bg:SetColorTexture(0.1,0.32,0.34,1)
            else b.bg:SetColorTexture(0.09,0.16,0.22,0.94) end
            b.title:SetText(index..". "..clipped(G.name(group.item),34))
            local pick=group.pick
            local comparison=G.comparison(pick)
            if comparison and (comparison.slow or comparison.below or comparison.overCap or comparison.blocked>0) then
                b.note:SetText("|cffff8066Live bill on hold|r")
            elseif G.eligibleSell(group.item)==group.best.sell and G.meetsFloors(pick) then
                b.note:SetText(group.prof.."  |cff7be3b9+"..G.coins(pick.net).."|r   "..G.rateText(pick.rate))
            else
                b.note:SetText("Batch on hold / recalculate")
            end
        else b:Hide() end
    end
    local group=G.results[G.chosen or 1]
    local lot=selected(group)
    local mode=G.lotMode or "preferred"
    modeButton:SetEnabled(lot~=nil)
    modeButton:SetText(modeNames[group and not group[mode] and "first" or mode].."  >")
    live:SetText("")
    if lot and (G.eligibleSell(lot.item)~=lot.sell or not G.meetsFloors(lot)) then
        title:SetText("Batch on hold")
        desc:SetText("Check funds, thresholds and the vendor price. Recalculate to update the list.")
        shopping:SetText("")
    elseif not lot then
        if G.emptyReason and not G.busy then
            title:SetText("No qualifying batches")
            desc:SetText("Each batch must meet both the net and hourly minimums with available stock. Try a broader scope or a newer scan.")
            shopping:SetText(G.emptyReason)
        else
            title:SetText(G.busy and "Analyzing the market" or "No batch selected")
            desc:SetText("Open the Alliance AH in Stormwind, Ironforge or Darnassus and click Scan AH. Use Recalculate to change thresholds.")
            shopping:SetText("Leave Cap blank to use your balance. Setup covers shopping, mail and travel. Use Account Learned for your crafters. Check /wgrecipes for yield and timing coverage.")
        end
    else
        local actual=group[mode] and mode or "first"
        local units=lot.units
        if lot.maxUnits and lot.maxUnits>units then units=units.."-"..lot.maxUnits end
        title:SetText(G.name(lot.item).." x"..units)
        if lot.plan then
            crafter:SetText(lot.crafter and ("Crafter: "..lot.crafter) or "No recorded crafter for this route")
        end
        local flags={lot.payoutSource=="sold" and "Sale observed" or "Tooltip price / sale untested"}
        if G.vendor[lot.item] and G.vendor[lot.item]~=lot.sell then flags[#flags+1]="catalog differs" end
        if lot.disputed then flags[#flags+1]="yield disputed"
        elseif lot.estimatedYield then flags[#flags+1]="yield estimate" end
        if lot.variable then flags[#flags+1]="min yield" end
        if lot.estimatedShop then flags[#flags+1]="shop estimate" end
        local comparison=G.comparison(lot)
        local hold=comparison and (comparison.slow or comparison.below or comparison.overCap or comparison.blocked>0)
        local prefix=hold and "   snapshot |cffaaaaaa+" or "   projected |cff7be3b9+"
        desc:SetText(modeNames[actual]..prefix..G.coins(lot.net).."|r\nSpend "..G.coins(lot.spent)..
            "   NPC "..G.coins(lot.units*lot.sell).."\n"..table.concat(flags," / "))
        local roi=lot.spent>0 and string.format("%.1f%% ROI",100*lot.net/lot.spent) or ""
        timing:SetText(G.rateText(lot.rate).."   /   "..G.duration(lot.ms).." est.   /   "..roi)
        live:SetText(G.compareText(lot))
        local lines={}
        for _,x in ipairs(lot.inputs) do
            local text=clipped(G.name(x[1]),22)
            if x[2]>0 then
                local quote=G.observation(lot,x)
                text=text.."  AH x"..x[2].." "..G.coins(x[4])
                if quote then text=text..(quote.amount and " > "..G.coins(quote.amount) or "  unavailable") end
            end
            if x[3]>0 then text=text.."  NPC x"..x[3].." "..G.coins(x[5]-x[4])..(x[6] and "*" or "") end
            lines[#lines+1]=text
        end
        for _,step in ipairs(lot.steps) do
            lines[#lines+1]="|cffffd395Craft "..step[2].."x "..clipped(G.name(step[1]),23).."   "..G.yieldText(step).."|r"
        end
        if #lines>7 then lines[7]="More lines in Print full plan." end
        shopping:SetText(table.concat(lines,"\n",1,math.min(7,#lines)))
    end
    local age=G.scanTime and math.floor((GetServerTime()-G.scanTime)/60)
    local stamp=age and ((G.restored and "Saved scan " or "Scan age ")..age.." min. ") or ""
    if age and (age<0 or age*60>=G.scanLifetime) then stamp="|cffff7755EXPIRED. Scan again.|r " end
    local basis=G.previewBudget and ("|cffffcd66Preview only. You have "..G.coins(GetMoney())..". Shopping disabled.|r")
        or "* Catalog shop price. Time includes setup, all crafts and estimated stack handling."
    footer:SetText(stamp..basis.."\n"..
        "Live totals last 60s. A tooltip price cannot guarantee merchant acceptance. Check the actual sale before scaling.")
end
local elapsedSinceRefresh=0
win:SetScript("OnUpdate",function(_,elapsed)
    elapsedSinceRefresh=elapsedSinceRefresh+elapsed
    if elapsedSinceRefresh>=1 then
        elapsedSinceRefresh=0
        if not G.busy then G.refresh() end
    end
end)
SLASH_WOWGOLDPREVIEW1="/wgpreview"
SlashCmdList.WOWGOLDPREVIEW=function(message)
    local text=(message or ""):lower():match("^%s*(.-)%s*$")
    local budget=amount(text)
    if text~="off" and (not budget or budget<1) then
        print("WoWGold: /wgpreview 60g or /wgpreview off")
        return
    end
    show()
    G.preview(budget)
end
SLASH_WOWGOLD1="/wg"
SlashCmdList.WOWGOLD=function() if win:IsShown() then win:Hide() else show() end end
SLASH_WOWGOLDSCAN1="/wgscan"
SlashCmdList.WOWGOLDSCAN=function() show() G.scan() end
SLASH_WOWGOLDRECALC1="/wgrecalc"
SlashCmdList.WOWGOLDRECALC=function() show() G.recalculate() end
SLASH_WOWGOLDVERIFY1="/wgverify"
SlashCmdList.WOWGOLDVERIFY=function() show() G.recalculate("retry") end
