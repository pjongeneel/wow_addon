-- Lua 5.1. Real solver, no UI, transactions or game file access.
local G={}
assert(loadfile("addon/WoWGoldProbe/Solver.lua"))("test",G)
G.recipes,G.routes={},{}
local function solve(books,sell,params)
    local opt={budget=600000,limit=50000,minimum=20000,goal=30000,hourly=50000,setup=120,rank="fast"}
    for k,v in pairs(params or {}) do opt[k]=v end
    local rows,stats=G.solve(books,sell,{},opt)
    for _,g in ipairs(rows) do
        for _,key in ipairs({"first","preferred","best","fast","roi","pick"}) do
            local x=g[key]
            if x then
                assert(x.spent<=opt.budget and x.net>=opt.minimum)
                assert(x.ms>0 and x.rate>=opt.hourly and x.net*3600000>=opt.hourly*x.ms)
            end
        end
    end
    return rows,stats
end
local function book(p,n) return G.curve({[p]=n}) end

-- Ten cheap listings never turn a per-unit margin into a large batch.
assert(#solve({[1]=book(40,10)},{[1]=80})==0)
assert(#solve({[1]=book(40,10)},{[1]=2039})==0)
local volume={[1]=book(50,20000)}
local high=solve(volume,{[1]=52},{stacks={[1]=200}})
assert(high[1].best.n==12000 and high[1].best.net==24000 and high[1].best.spent==600000)
assert(high[1].first.n==10000 and not high[1].preferred and high[1].best.ms==240000)
assert(#solve(volume,{[1]=52},{stacks={[1]=200},budget=499999})==0)
assert(#solve(volume,{[1]=52},{stacks={[1]=200},limit=5000})==0)
assert(#solve(volume,{[1]=52})==0,"unknown stacks must use conservative individual handling")
assert(#solve(volume,{[1]=52},{stacks={[1]=200},rank="afk"})==0)

-- A lower-margin tail can make the otherwise most profitable size too slow.
local tiered={[1]=G.curve({[300]=100,[499]=500})}
local rows=solve(tiered,{[1]=500})
assert(rows[1].pick.n==100 and rows[1].first.n==100 and rows[1].best.n==266)
assert(rows[1].best.net==20166 and not rows[1].preferred)
assert(solve(tiered,{[1]=500},{rank="best"})[1].pick.n==266)
assert(solve(tiered,{[1]=500},{rank="roi"})[1].pick.n==100)
assert(#solve(tiered,{[1]=500},{hourly=120000})==0)

-- Exact 2g and 5g/hour both pass. One extra millisecond fails.
G.recipes={[1]={2,1,"Test",{1,1}}}
G.routes={{1}}
local exact=solve({[1]=book(100,1)},{[2]=20100},{times={[1]=1318000}})
assert(exact[1].pick.rate==50000 and exact[1].pick.ms==1440000 and exact[1].pick.net==20000)
assert(#solve({[1]=book(100,1)},{[2]=20100},{times={[1]=1318001}})==0)
local missing,stats=solve({[1]=book(100,1)},{[2]=20100})
assert(#missing==0 and stats.untimed==1)

-- Realistic Rough Dynamite example. Both steps, 1,000 runs, 2,000 outputs.
G.recipes={[2413]={4357,1,"Engineering",{2835,1}},[2414]={4358,2,"Engineering",{4357,1,2589,1}}}
G.routes={{2414,2413}}
local materials={[2835]=book(6,1000),[2589]=book(24,1000)}
local opts={times={[2413]=5125,[2414]=5125},stacks={[4358]=20}}
local rejected,slow=solve(materials,{[4358]=30},opts)
assert(#rejected==0 and slow.slow>0)
opts.hourly=1 -- Diagnostic test only. The normal minimum cannot be lowered in the panel.
local slowLot=solve(materials,{[4358]=30},opts)[1].best
assert(slowLot.net==30000 and slowLot.craftMs==10250000 and slowLot.ms==10570000 and slowLot.rate==10217)
opts.hourly=50000
opts.times[2413]=nil
assert(#solve(materials,{[4358]=30},opts)==0)

-- Buying a component can be faster than making it. A missing intermediate
-- time blocks only the route that actually crafts that component.
G.recipes={[1]={2,2,"Test",{1,1}},[2]={3,1,"Test",{2,3}}}
G.routes={{2,1},{2}}
local books={[1]=book(1,120),[2]=book(100,90)}
local opt={times={[1]=120000,[2]=1000},requireCrafter=true,owners={[1]={"A"},[2]={"B"}}}
local bought=solve(books,{[3]=1000},opt)
assert(bought[1].pick.crafter=="B" and #bought[1].pick.steps==1 and bought[1].pick.craftMs==30000)
books[2]=nil
assert(#solve(books,{[3]=1000},opt)==0,"split ownership admitted an infeasible route")
opt.owners[1]={"A","B"}
assert(#solve(books,{[3]=1000},opt)==0,"intermediate cast time ignored")
opt.times[1]=2000
opt.confirmedOnly=true
opt.ranges={[2]={min=1,max=1}}
assert(#solve(books,{[3]=1000},opt)==0)
opt.ranges[1]={min=2,max=2}
local qualified=solve(books,{[3]=1000},opt)[1]
assert(qualified.first.n==21 and qualified.first.craftMs==21*1000+32*2000)
assert(qualified.first.crafter=="B" and not qualified.first.estimatedYield)
opt.ownerTimes={B={[1]=120000,[2]=1000}}
assert(#solve(books,{[3]=1000},opt)==0,"slower crafter timing ignored")
print("Hourly return, volume, stock, ownership and intermediate-time checks passed")
