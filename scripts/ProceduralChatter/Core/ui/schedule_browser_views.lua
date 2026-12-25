

local Views = {}
local sources = { baked = 'Authored', profile = 'Authored', generated = 'Generated' }

function Views.time(hour)
    local minutes = math.floor((hour or 0) * 60 + 0.00001)
    return string.format('%02d:%02d', math.floor(minutes / 60), minutes % 60)
end

function Views.roster(payload, selected)
    local rows = {}
    for _, row in ipairs(payload.rows) do
        local id = row.recordId
        local nextText = row.nextAt and (row.nextAt.dayName .. ' ' .. Views.time(row.nextAt.hour)
            .. ' - ' .. (row.nextLabel or '')) or 'No change this week'
        rows[#rows + 1] = { id = id, name = row.name, city = row.city,
            now = row.nowLabel, next = nextText,
            isActive = function() return selected() == id end,
            tooltip = { body = row.name .. ' (' .. id .. ')\n' .. (sources[row.source] or row.source)
                .. '\nScheduled: ' .. row.nowLabel .. '\nNext: ' .. nextText, width = 460 } }
    end
    return rows
end

function Views.week(week)
    if not week then return { { id = 'empty', heading = 'Select an NPC to view their weekly schedule.' } } end
    local rows = {}
    local function add(row)
        row.id = tostring(#rows + 1)
        rows[#rows + 1] = row
    end
    add { heading = week.name .. '  -  ' .. (sources[week.source] or week.source) }
    add { left = 'Record / City', right = week.recordId .. ' / ' .. (week.city ~= '' and week.city or 'Unknown') }
    add { left = 'Home', right = week.homeCell or 'Unknown' }
    add { left = 'Base exterior', right = week.baseExterior or 'Unknown' }
    add { left = 'Scheduled now', right = week.now and week.now.label or 'No scheduled destination' }
    add { left = 'Last placement', right = week.lastPlaced and (week.lastPlaced.cell
        .. (week.lastPlaced.ambiguous and ' (multiple references)' or '')) or 'Not recorded' }
    local live = week.live
    add { left = 'Live', right = live and live.loaded and ('Loaded' .. (live.state and ' / ' .. live.state or ''))
        or 'Not loaded - actual location unconfirmed' }
    for _, day in ipairs(week.days) do
        add { heading = day.dayName, current = day.dayIndex == week.dayIndex }
        for _, block in ipairs(day.blocks) do
            local current = day.dayIndex == week.dayIndex and week.hour >= block.startHour and week.hour < block.endHour
            add { left = Views.time(block.startHour) .. ' - ' .. Views.time(block.endHour),
                right = block.label, current = current,
                tooltip = { body = block.label .. (block.routine and ('\nRoutine: ' .. block.routine) or '')
                    .. (block.isFallback and '\nDefault location between scheduled blocks' or '')
                    .. (block.isDefault and '\nDefault schedule' or '')
                    .. (current and '\nCurrent block' or ''), width = 440 } }
        end
    end
    return rows
end


function Views.weekProvider(Toolkit)
    local ui = require('openmw.ui')
    local util = require('openmw.util')
    local Class = require('scripts.UIToolkit.class')
    local Base = require('scripts.UIToolkit.components.list_items.base_item')
    local Component = require('scripts.UIToolkit.components.component')
    local Provider = Class(Base)
    function Provider:getItemHeight()
        return math.ceil(Toolkit.getTheme().Sizes.textNormal * 1.5 + 4)
    end
    function Provider:getTooltip(data)
        return data.tooltip or { body = data.heading or ((data.left or '') .. ': ' .. (data.right or '')), width = 460 }
    end
    function Provider:makeComponent(data)
        local theme, T = Toolkit.getTheme(), Toolkit.Templates
        local height = self:getItemHeight()
        local color = data.current and theme.Colors.ACTIVE or theme.Colors.DEFAULT
        local function text(value, x, width, relative)
            return { template = T.text(), props = { text = value, position = util.vector2(x, 0),
                size = util.vector2(width, height), relativeSize = util.vector2(relative or 0, 0),
                autoSize = false, textAlignV = ui.ALIGNMENT.Center, textColor = color } }
        end
        local content
        if data.heading then
            content = { text(data.heading, 8, -16, 1) }
        else
            content = { text(data.left or '', 8, 168), text(data.right or '', 184, -192, 1) }
        end
        local component = Component:new()

        component:init(ui.create {
            name = "schedule-week-row",
            template = data.heading and T.border { style = 'thin', padding = 0 } or nil,
            props = { size = util.vector2(0, height), relativeSize = util.vector2(1, 0) },
            content = ui.content(content),
        })
        return component
    end
    return Provider:new()
end

return Views
