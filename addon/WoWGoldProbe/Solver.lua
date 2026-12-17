-- Pure Lua economic model. No game calls or I/O.
local _, G = ...
local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max

function G.curve(levels)
    local prices = {}
    for p,count in pairs(levels) do
        if p>0 and count>0 then prices[#prices+1]=p end
    end
    table.sort(prices)
    local totals, costs, qty, bill = {}, {}, 0, 0
    for i,p in ipairs(prices) do
        qty = qty + levels[p]
        bill = bill + levels[p]*p
        totals[i],costs[i] = qty,bill
    end
    return {prices=prices, ends=totals, costs=costs, qty=qty}
end

local function ahCost(c,n)
    if n==0 then return 0 end
    if not c or n>c.qty then return nil end
    local lo,hi = 1,#c.ends
    while lo<hi do
        local mid=floor((lo+hi)/2)
        if c.ends[mid]<n then lo=mid+1 else hi=mid end
    end
    return c.costs[lo]-(c.ends[lo]-n)*c.prices[lo]
end

-- Offer = {pack price, units in pack, observed at merchant}.
local function quote(c,offer,n)
    if not offer then return ahCost(c,n),n,0 end
    local price,pack = offer[1],offer[2]
    local cheaper = 0
    if c then
        for j,p in ipairs(c.prices) do
            if p*pack>=price then break end
            cheaper = c.ends[j]
            if cheaper>=n then break end
        end
    end
    local ideal = max(0,n-cheaper)/pack
    local best,ah,npc
    for packs=floor(ideal),ceil(ideal) do
        local q=max(0,n-packs*pack)
        local bill=ahCost(c,q)
        if bill and (not best or bill+packs*price<best) then
            best,ah,npc=bill+packs*price,q,packs*pack
        end
    end
    return best,ah,npc
end
G.quote = quote

-- Integer copper and milliseconds. Screens compare exact products, never
-- rounded display rates. The per-lot allowance covers AH, mail and travel.
G.limits={net=20000,hourly=50000,setup=120,volume=50000}
function G.rate(net,ms)
    if ms and ms>0 then return floor(net*3600000/ms) end
end
function G.handling(units,stack,direct,setup)
    stack=stack or 1
    return (setup or G.limits.setup)*1000+ceil(units/stack)*2000+
        (direct and stack==1 and units*3000 or 0)
end
local function keep(group,net,n,plan,cost,ms,craftMs)
    local best,first,goal,fast,roi=group.best,group.first,group.preferred,group.fast,group.roi
    local function lot() return {net=net,n=n,plan=plan,spent=cost,ms=ms,craftMs=craftMs} end
    if not best or net>best.net or net==best.net and ms<best.ms then group.best=lot() end
    if not first or n<first.n or n==first.n and net>first.net then group.first=lot() end
    if net>=group.goal and (not goal or n<goal.n or n==goal.n and net>goal.net) then group.preferred=lot() end
    if not fast or net*fast.ms>fast.net*ms or net*fast.ms==fast.net*ms and net>fast.net then group.fast=lot() end
    if not roi or net*roi.spent>roi.net*cost or net*roi.spent==roi.net*cost and net>roi.net then group.roi=lot() end
end

-- Return dependency needs for n final crafts. Shared ingredients are summed
-- before the first unit is priced. Surplus from rounding is valued at zero.
local function expand(path,n,relax,yields,details,timesMs)
    local needs, work, elapsed = {}, details and {}, 0
    local out=G.recipes[path[1]][1]
    needs[out]=n*(yields[path[1]] or G.recipes[path[1]][2])
    for i,rid in ipairs(path) do
        local r=G.recipes[rid]
        local times=needs[r[1]]/(yields[rid] or r[2])
        if not relax then times=ceil(times) end
        if timesMs then elapsed=elapsed+times*(timesMs[rid] or 0) end
        needs[r[1]]=nil
        for j=1,#r[4],2 do
            local id=r[4][j]
            needs[id]=(needs[id] or 0)+r[4][j+1]*times
        end
        if details then work[#path-i+1]={r[1],times,rid,yields[rid] or r[2],nil,timesMs and timesMs[rid]} end
    end
    return needs,work,elapsed
end

local function materialCost(needs,books,offers,details)
    local spend,lines=0,{}
    for id,want in pairs(needs) do
        local offer=offers[id]
        local cost,ah,npc=quote(books[id],offer,want)
        if not cost then return nil end
        spend=spend+cost
        if details then
            lines[#lines+1]={id,ah,npc,ahCost(books[id],ah),cost,npc>0 and not offer[3]}
        end
    end
    if details then table.sort(lines,function(a,b) return a[1]<b[1] end) end
    return spend,lines
end

-- Prefer the active character, then the same stable name across reranks.
-- Never assemble a path from unrelated partial recipe lists.
local function crafter(path,owners)
    if not owners or not owners[path[1]] then return end
    for _,candidate in ipairs(owners[path[1]]) do
        local knowsAll=true
        for j=2,#path do
            local found=false
            for _,name in ipairs(owners[path[j]] or {}) do
                if name==candidate then found=true break end
            end
            if not found then knowsAll=false break end
        end
        if knowsAll then return candidate end
    end
end

-- Inputs are all supplied explicitly, making the same solver testable outside WoW.
function G.solve(books,sell,offers,opt,tick)
    tick=tick or function() end
    local groups={}
    local stats={overBudget=0,below=0,unlearned=0,noStock=0,uncertain=0,margin=0}
    local yields=opt.yields or {}
    local hourly=opt.hourly or G.limits.hourly
    local setup=opt.setup or G.limits.setup
    local stacks={}
    local function stack(id)
        if not stacks[id] then
            local size=opt.stacks and opt.stacks[id] or opt.stackSize and opt.stackSize(id)
            stacks[id]=type(size)=="number" and size>=1 and size or 1
        end
        return stacks[id]
    end
    stats.slow,stats.untimed=0,0
    local function consider(id,prof,path,n,spent,units,craftMs)
        local net=units*sell[id]-spent
        if net<opt.minimum then
            stats.below=max(stats.below,net)
            return
        end
        local ms=(craftMs or 0)+G.handling(units,stack(id),not path,setup)
        if net*3600000<hourly*ms then stats.slow=stats.slow+1 return end
        local key=path and path[1] or -id
        local group=groups[key]
        if not group then
            group={item=id,prof=prof,goal=opt.goal}
            groups[key]=group
        end
        keep(group,net,n,path,spent,ms,craftMs or 0)
    end
    if not opt.craftsOnly and opt.rank~="afk" then
        for id,c in pairs(books) do
            local p=sell[id]
            if p and c.prices[1] and p>c.prices[1] then
                -- The marginal gain decreases with each higher price level.
                local bound=min(c.qty,opt.limit,floor(opt.budget/c.prices[1]))
                if (p-c.prices[1])*bound<opt.minimum then
                    if bound<min(c.qty,opt.limit) then stats.overBudget=stats.overBudget+1 else stats.lowCeiling=true end
                else
                    local previous=0
                    for n=1,bound do
                        local cost=ahCost(c,n)
                        if cost-previous>=p then break end
                        previous=cost
                        if cost>opt.budget then stats.overBudget=stats.overBudget+1 break end
                        consider(id,"Direct",nil,n,cost,n)
                        if n%80==0 then tick() end
                    end
                end
            end
            tick()
        end
    end
    if not opt.directOnly then
        for _,path in ipairs(G.routes) do
            local root=G.recipes[path[1]]
            local out,prof=root[1],root[3]
            local qty=yields[path[1]] or root[2]
            local possible=sell[out] and sell[out]>0 and (not opt.prof or opt.prof==prof)
            local owner=opt.learned and opt.currentCrafter or crafter(path,opt.owners)
            local timesMs=owner and opt.ownerTimes and opt.ownerTimes[owner] or opt.times
            if possible and opt.requireCrafter and not owner then
                stats.unlearned=stats.unlearned+1
                possible=false
            end
            if possible then
                for _,rid in ipairs(path) do
                    local recipe=G.recipes[rid]
                    if opt.learned and (not opt.learned[recipe[1]] or
                            (opt.byOutput and #opt.byOutput[recipe[1]]>1 and opt.learnedRecipes[rid]~=recipe[1])) then
                        stats.unlearned=stats.unlearned+1
                        possible=false
                        break
                    end
                    if (opt.confirmedOnly and not (opt.ranges and opt.ranges[rid])) or
                       (yields[rid] or recipe[2])<=0 then
                        stats.uncertain=stats.uncertain+1
                        possible=false
                        break
                    end
                end
            end
            if possible then
                local lower,limit=0,opt.limit
                local needs,_,minTime=expand(path,1,true,yields,false,timesMs)
                local timed=true
                for _,rid in ipairs(path) do
                    if not timesMs or not timesMs[rid] or timesMs[rid]<=0 then timed=false break end
                end
                for id,n in pairs(needs) do
                    local book,offer=books[id],offers[id]
                    local price=book and book.prices[1] or math.huge
                    if offer then
                        price=min(price,offer[1]/offer[2])
                    else
                        limit=min(limit,book and floor(book.qty/n+0.000001) or 0)
                    end
                    lower=lower+n*price
                end
                local ceiling=qty*sell[out]-lower
                if limit==0 then
                    stats.noStock=stats.noStock+1
                elseif ceiling<=0 then
                    stats.margin=stats.margin+1
                elseif ceiling*limit+0.00001<opt.minimum then
                    stats.lowCeiling=true
                elseif hourly>0 and not timed then
                    stats.untimed=stats.untimed+1
                elseif ceiling*3600000+0.01<hourly*minTime then
                    -- Even infinite cheap supply cannot clear the time floor.
                    stats.slow=stats.slow+1
                else
                    if lower>0 then
                        local affordable=floor(opt.budget/lower+0.000001)
                        if affordable<limit then stats.overBudget=stats.overBudget+1 end
                        limit=min(limit,affordable)
                    end
                    -- Even at the best unit price a smaller lot cannot clear Min.
                    local start=max(1,ceil(opt.minimum/ceiling-0.000001))
                    for n=start,limit do
                        local basket,_,craftMs=expand(path,n,false,yields,false,timesMs)
                        local cost=materialCost(basket,books,offers)
                        if not cost then stats.noStock=stats.noStock+1 break end
                        if cost>opt.budget then stats.overBudget=stats.overBudget+1 break end
                        consider(out,prof,path,n,cost,n*qty,craftMs)
                        if n%40==0 then tick() end
                    end
                end
            end
            tick()
        end
    end
    local result={}
    for _,group in pairs(groups) do
        local id=group.item
        for _,kind in ipairs({"first","preferred","best","fast","roi"}) do
            local lot=group[kind]
            if lot then
                lot.item,lot.sell,lot.prof=id,sell[id],group.prof
                lot.rate=G.rate(lot.net,lot.ms)
                lot.stack=stack(id)
                if lot.plan then
                    lot.crafter=opt.learned and opt.currentCrafter or crafter(lot.plan,opt.owners)
                    local timesMs=lot.crafter and opt.ownerTimes and opt.ownerTimes[lot.crafter] or opt.times
                    local needs,work=expand(lot.plan,lot.n,false,yields,true,timesMs)
                    lot.spent,lot.inputs=materialCost(needs,books,offers,true)
                    lot.steps,lot.units=work,lot.n*work[#work][4]
                    for _,step in ipairs(work) do
                        local rid=step[3]
                        local range=opt.ranges and opt.ranges[rid]
                        if range then
                            step[5]=range.max
                            if range.max>step[4] then lot.variable=true end
                        else
                            lot.estimatedYield=true
                            if rid==2442 then lot.disputed=true end
                        end
                    end
                    lot.maxUnits=lot.n*(work[#work][5] or work[#work][4])
                else
                    lot.spent=ahCost(books[id],lot.n)
                    lot.steps,lot.units={},lot.n
                    lot.inputs={{id,lot.n,0,lot.spent,lot.spent,false}}
                end
                for _,x in ipairs(lot.inputs) do
                    if x[6] then lot.estimatedShop=true end
                end
                lot.payoutSource=opt.sources and opt.sources[id] or "catalog"
                lot.verifiedInputs=lot.payoutSource=="sold" and not lot.estimatedYield and not lot.estimatedShop
            end
        end
        group.pick=group[opt.rank or "fast"] or group.best
        result[#result+1]=group
    end
    table.sort(result,function(a,b)
        local x,y=a.pick,b.pick
        if opt.rank=="roi" and x.net*y.spent~=y.net*x.spent then return x.net*y.spent>y.net*x.spent end
        if (not opt.rank or opt.rank=="fast") and x.net*y.ms~=y.net*x.ms then return x.net*y.ms>y.net*x.ms end
        if x.net~=y.net then return x.net>y.net end
        if x.ms~=y.ms then return x.ms<y.ms end
        return a.item<b.item
    end)
    return result,stats
end
