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

local function keep(group,net,n,plan)
    if not group.best or net>group.best.net then
        group.best={net=net,n=n,plan=plan}
    end
    if not group.first or n<group.first.n or n==group.first.n and net>group.first.net then
        group.first={net=net,n=n,plan=plan}
    end
    if net>=group.goal and (not group.preferred or n<group.preferred.n or
            n==group.preferred.n and net>group.preferred.net) then
        group.preferred={net=net,n=n,plan=plan}
    end
end

-- Return dependency needs for n final crafts. Shared ingredients are summed
-- before the first unit is priced. Surplus from rounding is valued at zero.
local function expand(path,n,relax,yields,details)
    local needs, work = {}, {}
    local out=G.recipes[path[1]][1]
    needs[out]=n*(yields[path[1]] or G.recipes[path[1]][2])
    for i,rid in ipairs(path) do
        local r=G.recipes[rid]
        local times=needs[r[1]]/(yields[rid] or r[2])
        if not relax then times=ceil(times) end
        needs[r[1]]=nil
        for j=1,#r[4],2 do
            local id=r[4][j]
            needs[id]=(needs[id] or 0)+r[4][j+1]*times
        end
        if details then work[#path-i+1]={r[1],times,rid,yields[rid] or r[2]} end
    end
    return needs,work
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

-- Inputs are all supplied explicitly, making the same solver testable outside WoW.
function G.solve(books,sell,offers,opt,tick)
    tick=tick or function() end
    local groups={}
    local stats={overBudget=0,below=0,unlearned=0,noStock=0,uncertain=0,margin=0}
    local yields=opt.yields or {}
    local function consider(id,prof,path,n,spent,units)
        local net=units*sell[id]-spent
        if net<opt.minimum then
            stats.below=max(stats.below,net)
            return
        end
        local key=path and path[1] or -id
        local group=groups[key]
        if not group then
            group={item=id,prof=prof,goal=opt.goal}
            groups[key]=group
        end
        keep(group,net,n,path)
    end
    if not opt.craftsOnly then
        for id,c in pairs(books) do
            local p=sell[id]
            if p and c.prices[1] and p>c.prices[1] then
                -- The marginal gain decreases with each higher price level.
                for n=1,min(c.qty,opt.limit) do
                    local cost=ahCost(c,n)
                    if cost-ahCost(c,n-1)>=p then break end
                    if cost>opt.budget then stats.overBudget=stats.overBudget+1 break end
                    consider(id,"Direct",nil,n,cost,n)
                    if n%80==0 then tick() end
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
            if possible then
                for _,rid in ipairs(path) do
                    local recipe=G.recipes[rid]
                    if opt.learned and (not opt.learned[recipe[1]] or
                            (opt.byOutput and #opt.byOutput[recipe[1]]>1 and opt.learnedRecipes[rid]~=recipe[1])) then
                        stats.unlearned=stats.unlearned+1
                        possible=false
                        break
                    end
                    if (yields[rid] or recipe[2])<=0 then
                        stats.uncertain=stats.uncertain+1
                        possible=false
                        break
                    end
                end
            end
            if possible then
                local lower,limit=0,opt.limit
                local needs=expand(path,1,true,yields)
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
                else
                    for n=1,limit do
                        local basket=expand(path,n,false,yields)
                        local cost=materialCost(basket,books,offers)
                        if not cost then stats.noStock=stats.noStock+1 break end
                        if cost>opt.budget then stats.overBudget=stats.overBudget+1 break end
                        consider(out,prof,path,n,cost,n*qty)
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
        for _,kind in ipairs({"first","preferred","best"}) do
            local lot=group[kind]
            if lot then
                lot.item,lot.sell,lot.prof=id,sell[id],group.prof
                if lot.plan then
                    local needs,work=expand(lot.plan,lot.n,false,yields,true)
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
                lot.verifiedInputs=(lot.payoutSource=="client" or lot.payoutSource=="bundled") and not lot.estimatedYield and not lot.estimatedShop
            end
        end
        result[#result+1]=group
    end
    table.sort(result,function(a,b)
        if a.best.net==b.best.net then return a.item<b.item end
        return a.best.net>b.best.net
    end)
    return result,stats
end
