

local types = require("openmw.types")
local WorkCounters = require("scripts.ProceduralChatter.Shared.WorkCounters")
local FrameTiming = require("scripts.ProceduralChatter.Shared.FrameTiming")
local util  = require("openmw.util")
local Context = require("scripts.ProceduralChatter.Shared.Context")
local JsonMergeLoader = require("scripts.ProceduralChatter.Data.Loaders.JsonMergeLoader")

local RegionResolver = {}




local PROVINCE_BOXES = {
    cyrodiil = {
        xmin = -1138688.0, xmax = -876544.0,
        ymin = -483328.0,  ymax = -303104.0,
    },
    skyrim = {
        xmin = -983040.0,  xmax = -794624.0,
        ymin = 0.0,        ymax = 180224.0,
    },

}






local PROVINCE_FOLDER = "scripts/ProceduralChatter/Data/Provinces/"
local provinceOf

local function declared(kind, name)
    if not provinceOf then
        provinceOf = { regions = {}, places = {} }
        JsonMergeLoader.scan(PROVINCE_FOLDER, function(data)
            for province, lists in pairs(data) do
                for key, names in pairs(provinceOf) do
                    for _, entry in ipairs(lists[key] or {}) do names[entry:lower()] = province:lower() end
                end
            end
        end)
    end
    return name and provinceOf[kind][name:lower()]
end




local REGION_ALIASES = {

    ["morrowind"] = "Morrowind",
    ["cyrodiil"]  = "Cyrodiil",
    ["skyrim"]    = "Skyrim",


    ["vvardenfell"]      = "Vvardenfell",
    ["ascadian isles"]   = "Ascadian Isles Region",
    ["bitter coast"]     = "Bitter Coast Region",
    ["west gash"]        = "West Gash Region",
    ["grazelands"]       = "Grazelands Region",
    ["azura's coast"]    = "Azura's Coast Region",
    ["azuras coast"]     = "Azura's Coast Region",
    ["sheogorad"]        = "Sheogorad",
    ["mournhold"]        = "Mournhold Region",
    ["ashlands"]         = "Ashlands Region",
    ["molag amur"]       = "Molag Amur Region",
    ["red mountain"]     = "Red Mountain Region",
    ["ghostfence"]       = "Ghostfence Region",


    ["solstheim"]                    = "Solstheim, Isinfier Plains Region",
    ["isinfier plains"]              = "Solstheim, Isinfier Plains Region",
    ["moesring mountains"]           = "Solstheim, Moesring Mountains Region",
    ["brodir grove"]                 = "Solstheim, Brodir Grove Region",
    ["felsaad coast"]                = "Solstheim, Felsaad Coast Region",
    ["hirstaang forest"]             = "Solstheim, Hirstaang Forest Region",


    ["aanthirin"]        = "Aanthirin Region",
    ["alt orethan"]      = "Alt Orethan Region",
    ["armun ashlands"]   = "Armun Ashlands Region",
    ["boethiah's spine"] = "Boethiah's Spine Region",
    ["clambering moor"]  = "Clambering Moor Region",
    ["coronati basin"]   = "Coronati Basin Region",
    ["dagon urul"]       = "Dagon Urul Region",
    ["deshaan plains"]   = "Deshaan Plains Region",
    ["dejasyte"]         = "Dejasyte Region",
    ["grey meadows"]     = "Grey Meadows Region",
    ["julan-shar"]       = "Julan-Shar Region",
    ["kartur dale"]      = "Kartur Dale Region",
    ["lan orethan"]      = "Lan Orethan Region",
    ["lorchwuir heath"]  = "Lorchwuir Heath Region",
    ["mephalan vales"]   = "Mephalan Vales Region",
    ["molag ruhn"]       = "Molag Ruhn Region",
    ["mudflats"]         = "Mudflats Region",
    ["nedothril"]        = "Nedothril Region",
}












local CITY_TO_REGION = {

    ["seyda neen"]      = { region = "Bitter Coast Region",     province = "morrowind" },
    ["balmora"]         = { region = "Bitter Coast Region",     province = "morrowind" },
    ["hla oad"]         = { region = "Bitter Coast Region",     province = "morrowind" },
    ["gnaar mok"]       = { region = "Bitter Coast Region",     province = "morrowind" },


    ["pelagiad"]        = { region = "Ascadian Isles Region",   province = "morrowind" },
    ["suran"]           = { region = "Ascadian Isles Region",   province = "morrowind" },
    ["ebonheart"]       = { region = "Ascadian Isles Region",   province = "morrowind" },
    ["vivec"]           = { region = "Ascadian Isles Region",   province = "morrowind" },


    ["gnisis"]          = { region = "West Gash Region",        province = "morrowind" },
    ["khuul"]           = { region = "West Gash Region",        province = "morrowind" },
    ["caldera"]         = { region = "West Gash Region",        province = "morrowind" },
    ["ald velothi"]     = { region = "West Gash Region",        province = "morrowind" },


    ["ald-ruhn"]        = { region = "Ashlands Region",          province = "morrowind" },
    ["maar gan"]        = { region = "Ashlands Region",          province = "morrowind" },
    ["urshilaku camp"]  = { region = "Ashlands Region",          province = "morrowind" },


    ["tel mora"]        = { region = "Azura's Coast Region",     province = "morrowind" },
    ["tel aruhn"]       = { region = "Azura's Coast Region",     province = "morrowind" },
    ["tel branora"]     = { region = "Azura's Coast Region",     province = "morrowind" },
    ["sadrith mora"]    = { region = "Azura's Coast Region",     province = "morrowind" },
    ["ahemmusa camp"]   = { region = "Azura's Coast Region",     province = "morrowind" },
    ["wolverine hall"]  = { region = "Azura's Coast Region",     province = "morrowind" },


    ["vos"]             = { region = "Grazelands Region",        province = "morrowind" },
    ["tel vos"]         = { region = "Grazelands Region",        province = "morrowind" },
    ["zainab camp"]     = { region = "Grazelands Region",        province = "morrowind" },


    ["molag mar"]       = { region = "Molag Amur Region",        province = "morrowind" },
    ["erabenimsun camp"]= { region = "Molag Amur Region",        province = "morrowind" },


    ["dagon fel"]       = { region = "Sheogorad",                province = "morrowind" },


    ["ghostgate"]       = { region = "Ghostfence Region",        province = "morrowind" },


    ["mournhold"]       = { region = "Mournhold Region",          province = "morrowind" },


    ["skaal village"]   = { region = "Solstheim, Felsaad Coast Region", province = "morrowind" },
    ["raven rock"]      = { region = "Solstheim, Hirstaang Forest Region", province = "morrowind" },
    ["fort frostmoth"]  = { region = "Solstheim, Isinfier Plains Region", province = "morrowind" },


    ["anvil"]           = { province = "cyrodiil" },
    ["brina cross"]     = { province = "cyrodiil" },


    ["dragonstar east"] = { province = "skyrim" },
    ["dragonstar west"] = { province = "skyrim" },
    ["karthwasten"]     = { province = "skyrim" },
    ["karthgad"]        = { province = "skyrim" },
}







local function getCityPrefix(cellName)
    if not cellName or cellName == "" then return nil end
    local prefix = cellName:lower():match("^(.-),%s")
    return prefix or cellName:lower()
end

local function getProvinceFromPosition(pos)
    if not pos then return "morrowind" end
    local x, y = pos.x, pos.y
    if x >= PROVINCE_BOXES.cyrodiil.xmin and x <= PROVINCE_BOXES.cyrodiil.xmax
       and y >= PROVINCE_BOXES.cyrodiil.ymin and y <= PROVINCE_BOXES.cyrodiil.ymax then
        return "cyrodiil"
    end
    if x >= PROVINCE_BOXES.skyrim.xmin and x <= PROVINCE_BOXES.skyrim.xmax
       and y >= PROVINCE_BOXES.skyrim.ymin and y <= PROVINCE_BOXES.skyrim.ymax then
        return "skyrim"
    end
    return "morrowind"
end



local function findExteriorCell(cell)
    if not cell then return nil end



    if not Context.isGlobal then return nil end


    local tWalk = FrameTiming.mark()
    local doors = cell:getAll(types.Door)
    FrameTiming.part("walk.RegionResolver.findExteriorCell.Door", tWalk)
    if WorkCounters.on then WorkCounters.walk("RegionResolver.findExteriorCell", cell, "Door", #doors) end
    if #doors == 0 then

        local tWalkAll = FrameTiming.mark()
        local all = cell:getAll()
        FrameTiming.part("walk.RegionResolver.findExteriorCell.all", tWalkAll)
        if WorkCounters.on then WorkCounters.walk("RegionResolver.findExteriorCell", cell, nil, #all) end
        doors = {}
        for _, obj in ipairs(all) do
            if types.Door.objectIsInstance(obj) then
                table.insert(doors, obj)
            end
        end
    end
    if #doors == 0 then return nil end

    for _, door in ipairs(doors) do
        local destCell = types.Door.destCell(door)
        if destCell then
            local isExt = destCell.isExterior
            if isExt then
                return destCell
            end
            if destCell:hasTag("QuasiExterior") then
                return destCell
            end
        end
    end
    return nil
end


local function getPositionFromGrid(cell)
    local gx = cell.gridX
    local gy = cell.gridY
    if gx ~= nil and gy ~= nil then
        return util.vector3(gx * 8192 + 4096, gy * 8192 + 4096, 0)
    end
    return nil
end













function RegionResolver.getActorRegionInfo(actor)
    if not actor then return nil, "morrowind" end

    local cell = actor.cell
    if not cell then return nil, "morrowind" end

    local isExterior = cell.isExterior

    local specificRegion = nil
    local province = "morrowind"

    if isExterior then

        local regionName = cell.region
        if regionName and regionName ~= "" then
            specificRegion = regionName
        end

        province = declared("regions", regionName) or getProvinceFromPosition(actor.position)
    else

        local cellName = cell.name or ""
        local cityPrefix = getCityPrefix(cellName)
        local ofPlace = declared("places", cityPrefix)
        if ofPlace then return nil, ofPlace end
        local known
        if cityPrefix then
            local cityInfo = CITY_TO_REGION[cityPrefix]
            if cityInfo then
                specificRegion = cityInfo.region
                if cityInfo.province then
                    province = cityInfo.province
                else



                    local pos = actor.position
                    province = getProvinceFromPosition(pos)
                end





                if specificRegion then
                    return specificRegion, province
                end
                known = cityInfo.province
            end
        end


        local extCell = findExteriorCell(cell)
        if extCell then
            local regionName = extCell.region
            if regionName and regionName ~= "" then
                specificRegion = regionName
            end


            local gridPos = getPositionFromGrid(extCell)
            province = known or declared("regions", regionName) or getProvinceFromPosition(gridPos or actor.position)
        else


            province = known or getProvinceFromPosition(actor.position)
            specificRegion = nil
        end
    end

    return specificRegion, province
end



function RegionResolver.normalizeRegionName(name)
    if not name then return nil end
    local lower = name:lower()
    if REGION_ALIASES[lower] then
        return REGION_ALIASES[lower]
    end
    return name
end








function RegionResolver.matches(actor, requiredRegion)
    if not requiredRegion or requiredRegion == "" then return true end

    local normReq = RegionResolver.normalizeRegionName(requiredRegion)
    if not normReq then return true end

    local specificRegion, province = RegionResolver.getActorRegionInfo(actor)
    local reqLower = normReq:lower()


    if reqLower == "morrowind" or reqLower == "cyrodiil" or reqLower == "skyrim" then
        return province and (province:lower() == reqLower)
    end


    if specificRegion then
        local specLower = specificRegion:lower()
        if specLower == reqLower then return true end
        if specLower:find(reqLower, 1, true) then return true end
        if reqLower:find(specLower, 1, true) then return true end
    end




    if not specificRegion and reqLower == "morrowind" then
        return province and province:lower() == "morrowind"
    end

    return false
end

return RegionResolver
