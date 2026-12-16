local _,G=...
local win=CreateFrame("Frame","WoWGoldWindow",UIParent,"BackdropTemplate")
win:SetSize(792,548)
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
    edit:SetNumeric(true)
    edit:SetMaxLetters(7)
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
label(win,20,17,625,26,"GameFontNormalLarge"):SetText("WoWGold    /    Alliance to vendor")
button(735,12,40,"X",function() win:Hide() end)
local message=label(win,20,49,753,34)
local scopes={"All","Direct","Learned"}
for _,p in ipairs(G.professions) do scopes[#scopes+1]=p end
local function rotate(list,value)
    for i,x in ipairs(list) do if x==value then return list[i%#list+1] end end
    return list[1]
end

local scope
local minBox=input(417,93,50)
local goalBox=input(492,93,50)
local budgetBox=input(568,93,85)
label(win,412,78,70,16,"GameFontNormalSmall"):SetText("Min (g)")
label(win,486,78,70,16,"GameFontNormalSmall"):SetText("Goal (g)")
label(win,561,78,98,16,"GameFontNormalSmall"):SetText("Cap (g)")
local function apply()
    local cfg=G.config
    cfg.minimum=math.max(1,minBox:GetNumber())*10000
    cfg.goal=math.max(cfg.minimum,goalBox:GetNumber()*10000)
    cfg.budget=budgetBox:GetNumber()>0 and budgetBox:GetNumber()*10000 or nil
    minBox:SetText(tostring(cfg.minimum/10000))
    goalBox:SetText(tostring(cfg.goal/10000))
    WoWGoldCharacter.settings=cfg
end
local function show()
    minBox:SetText(tostring(G.config.minimum/10000))
    goalBox:SetText(tostring(G.config.goal/10000))
    budgetBox:SetText(G.config.budget and tostring(G.config.budget/10000) or "")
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
button(18,92,100,"Scan AH",function() apply() G.scan() end)
button(125,92,115,"Recalculate",function() apply() G.recalculate() end)
scope=button(246,92,150,"All",function()
    if G.busy then return end
    G.config.scope=rotate(scopes,G.config.scope)
    apply()
    if G.books then G.recalculate() else G.refresh() end
end)
button(665,92,110,"Stop",function() if G.busy then G.stop() end end)
bar(20,131,752,1)
bar(342,145,1,340)
label(win,20,144,310,18,"GameFontNormalSmall"):SetText("RANKED BY BEST BATCH PROFIT")
local page=label(win,110,463,155,20)
page:SetJustifyH("CENTER")
local title=label(win,358,146,410,38,"GameFontNormalLarge")
local desc=label(win,358,187,410,58)
local shopping=label(win,358,250,412,190)
shopping:SetSpacing(3)
local footer=label(win,20,507,752,36,"GameFontHighlightSmall")
bar(20,496,752,1)
local buttons={}
local modes={"preferred","first","best"}
local modeNames={preferred="Goal lot",first="Min lot",best="Best lot"}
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
button(488,456,128,"Next material",function() SlashCmdList.WOWGOLDNEXT() end)
button(625,456,149,"Print full plan",function()
    local lot=selected(G.results[G.chosen or 1])
    if lot then
        print("WoWGold | "..G.name(lot.item).." x"..lot.units.." | net "..G.coins(lot.net))
        for _,x in ipairs(lot.inputs) do
            print(G.name(x[1]).."   AH x"..x[2].." at "..G.coins(x[4]).." total   NPC x"..x[3])
        end
        for _,x in ipairs(lot.steps) do print("Craft "..x[2].." times: "..G.name(x[1])) end
    end
end)
local function clipped(x,n) return x:len()>n and x:sub(1,n-2)..".." or x end
function G.refresh()
    if not win:IsShown() then return end
    message:SetText(G.status)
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
            b.note:SetText(group.prof.."   |cff7be3b9+"..G.coins(group.best.net).."|r   max")
        else b:Hide() end
    end
    local group=G.results[G.chosen or 1]
    local lot=selected(group)
    local mode=G.lotMode or "preferred"
    modeButton:SetText(modeNames[mode].."  >")
    if not lot then
        title:SetText(G.busy and "Analyzing the market" or "No batch selected")
        desc:SetText("Open the Alliance AH in Stormwind, Ironforge or Darnassus and click Scan AH. Use Recalculate to change thresholds.")
        shopping:SetText("Leave Cap blank to use your current gold. Cycle All through Direct, Learned and individual professions. Open your profession panels first for Learned mode.")
    else
        local actual=group[mode] and mode or "first"
        title:SetText(G.name(lot.item).." x"..lot.units)
        desc:SetText(modeNames[actual].."   |cff7be3b9+"..G.coins(lot.net).."|r\nSpend "..G.coins(lot.spent).."     NPC "..G.coins(lot.units*lot.sell).."\n"..lot.prof.."    "..lot.n.." final runs")
        local lines={}
        for _,x in ipairs(lot.inputs) do
            local text=clipped(G.name(x[1]),23)
            if x[2]>0 then text=text.."  AH x"..x[2].."  "..G.coins(x[4]) end
            if x[3]>0 then text=text.."  NPC x"..x[3]..(x[6] and "*" or "") end
            lines[#lines+1]=text
        end
        for _,s in ipairs(lot.steps) do lines[#lines+1]="|cffffd395Craft "..s[2].."x "..G.name(s[1]).."|r" end
        if #lines>9 then lines[9]="More lines in Print full plan." end
        shopping:SetText(table.concat(lines,"\n",1,math.min(9,#lines)))
    end
    local age=G.scanTime and math.floor((GetServerTime()-G.scanTime)/60)
    local stamp=age and ((G.restored and "Saved scan " or "Scan age ")..age.." min. ") or ""
    if age and (age<0 or age*60>=G.scanLifetime) then stamp="|cffff7755EXPIRED. Scan again.|r " end
    footer:SetText(stamp.."Cap is limited to current gold. * Catalog shop price. Check yields and live quotes.\nAll shows hypothetical recipes. Learned uses observed outputs. Gold totals exclude time and one-time training costs.")
end
local elapsedSinceRefresh=0
win:SetScript("OnUpdate",function(_,elapsed)
    elapsedSinceRefresh=elapsedSinceRefresh+elapsed
    if elapsedSinceRefresh>=15 then
        elapsedSinceRefresh=0
        if G.scanTime and not G.busy then G.refresh() end
    end
end)
SLASH_WOWGOLD1="/wg"
SlashCmdList.WOWGOLD=function() if win:IsShown() then win:Hide() else show() end end
SLASH_WOWGOLDSCAN1="/wgscan"
SlashCmdList.WOWGOLDSCAN=function() show() G.scan() end
SLASH_WOWGOLDRECALC1="/wgrecalc"
SlashCmdList.WOWGOLDRECALC=function() show() G.recalculate() end
