
require("scripts.ProceduralChatter.Shared.FastIteration").install()



local I = require('openmw.interfaces')
local input = require('openmw.input')
local ui = require('openmw.ui')
local util = require('openmw.util')
local async = require('openmw.async')
local core = require('openmw.core')
local Client = require('scripts.ProceduralChatter.Managers.ScheduleQueryClient')
local Views = require('scripts.ProceduralChatter.Core.ui.schedule_browser_views')
local PlayerUIModeManager = require('scripts.ProceduralChatter.Managers.PlayerUIModeManager')
local ScreenFade = require('scripts.ProceduralChatter.Core.ui.screen_fade')
local TimeService = require('scripts.ProceduralChatter.Shared.TimeService')
local v2 = util.vector2

local WAIT_CONTROLS_WIDTH = 384
local WINDOW = 'pc-schedule-browser'
local function getToolkit()

    return I.UIToolkit
end
local Toolkit, wnd, widgets, Handler
local state = { search = '', city = '', source = '' }
local queryRoster, queryWeek, refresh, close
local layout, attachContent, makeRoster


local function setDropdownItems(dropdown, items, maxRows)
    dropdown:setItems(items)
    local oldSize = dropdown.list.state.currentSize
    local height = math.min(maxRows, #items) * dropdown.provider:getItemHeight()
    dropdown.list:setSize(v2(oldSize.x, height))
    local popupSize = dropdown.popup.layout.props.size
    dropdown.popup.layout.props.size = v2(popupSize.x, popupSize.y + height - oldSize.y)
    Toolkit.queueUpdate(dropdown.popup)
end

local function setText(element, text)
    element.layout.props.text = text
    Toolkit.queueUpdate(element)
end

local function status(text)
    if widgets then setText(widgets.status, text) end
end

local function handleError(err)
    if type(err) == 'table' and err.superseded then return true end
    if err then status(tostring(err)); return true end
    return false
end

local function updateWeek()
    if not widgets then return end
    local old = widgets.week
    local position = old and old:getPosition() or 0
    widgets.week = Toolkit.Components.itemList { size = v2(900, 270), provider = Views.weekProvider(Toolkit) }
    widgets.week:setItems(Views.week(state.week))
    if old then
        attachContent()
        widgets.week:setPosition(position)
        Toolkit.queueDestroy(old.element, true)
    end
end

queryWeek = function()
    if not wnd or not state.selectedRecordId then return end
    local args = { recordId = state.selectedRecordId, includeLive = true }
    Client.request('npcWeek', args, function(payload, err)
        if handleError(err) or not wnd then return end
        state.week = payload
        updateWeek()
    end)
end

queryRoster = function()
    if not wnd then return end
    Client.cancelDebounce()
    Client.cancel("npcWeek")
    local args = { search = state.search, city = state.city, source = state.source }
    status('Looking up schedules...')
    Client.request('roster', args, function(payload, err)
        if handleError(err) or not wnd then return end
        Client.cancel('npcWeek')
        state.roster = payload
        local selectedFound = false
        for _, row in ipairs(payload.rows) do
            if row.recordId == state.selectedRecordId then selectedFound = true end
        end
        if not selectedFound then
            state.selectedRecordId = payload.rows[1] and payload.rows[1].recordId or nil
            state.week = nil
        end
        local old = widgets.roster
        local column, ascending = old.header:getActiveColumn()
        local position = old.list:getPosition()
        widgets.roster = makeRoster()
        if column and column ~= 'name' then widgets.roster.header:toggleColumn(column) end
        if column and not ascending then widgets.roster.header:toggleColumn(column) end
        widgets.roster:setItems(Views.roster(payload, function() return state.selectedRecordId end))
        attachContent()
        widgets.roster.list:setPosition(position)
        Toolkit.queueDestroy(old.element, true)
        local count = #payload.rows
        status(count == 0 and 'No NPC schedules match these filters.'
            or string.format('%d %s%s', count, count == 1 and 'NPC' or 'NPCs',
                payload.truncated and ' - narrow the search for the rest.' or ''))
        if state.selectedRecordId then queryWeek() else updateWeek() end
    end)
end

local function changedFilters()
    queryRoster()
end

local function updateClock()
    if widgets and state.meta then
        setText(widgets.clock, 'Now: ' .. state.meta.dayName .. ' ' .. Views.time(state.meta.hour))
    end
end

refresh = function()
    if not wnd then return end
    status('Reading schedule index...')
    Client.request('meta', {}, function(payload, err)
        if handleError(err) or not wnd then return end
        state.meta = payload
        local cities = { { id = '', text = 'All cities' } }
        for _, city in ipairs(payload.cities) do cities[#cities + 1] = { id = city, text = city } end
        setDropdownItems(widgets.city, cities, 9)
        widgets.city:selectById(state.city)
        updateClock()
        queryRoster()
    end)
end


local function defaultWaitTarget()
    local quarter = (math.floor((core.getGameTime() % 86400) / 900) + 1) % 96
    return { hour = math.floor(quarter / 4), minute = (quarter % 4) * 15, dayOffset = 0 }
end

local function numberItems(first, last, step)
    local items = {}
    for n = first, last, step do
        local text = string.format('%02d', n)
        items[#items + 1] = { id = text, text = text }
    end
    return items
end

local function waitDayItems()
    local today = TimeService.getDayIndex()
    local items = {}
    for offset = 0, 6 do
        local name = TimeService.dayNameOf(today + offset)
        items[#items + 1] = { id = tostring(offset), text = offset == 0 and ('Today (' .. name .. ')') or name }
    end
    return items
end




local function startStepWait()
    local target = state.wait
    local delta = target.dayOffset * 86400 + target.hour * 3600 + target.minute * 60 - core.getGameTime() % 86400
    if delta <= 0 then delta = delta + 86400 end
    if not PlayerUIModeManager.beginVirtualWait() then
        status('A wait is already running.')
        return
    end
    close()
    ScreenFade.fadeOut(0.2)
    core.sendGlobalEvent('PC_TimeStepperRequest', { minutes = delta / 60 })
end

local function makeWidgets()
    local C, T = Toolkit.Components, Toolkit.Templates
    local function label(text)

        return ui.create { template = T.text(), props = { text = text } }
    end
    widgets = {}
    widgets.clock = label('Reading game time...')
    widgets.status = label('Reading schedules...')
    widgets.search = C.textEdit { width = 300, placeholder = 'Search name, record ID or city',
        showClearButton = true, onValueChanged = function(value)
            state.search = value
            Client.debounce(queryRoster)
        end }
    widgets.search:setValue(state.search)
    widgets.city = C.dropbox { width = 210, items = { { id = '', text = 'All cities' } },
        maxVisibleItems = 9, onItemSelected = function(item) state.city = item.id; changedFilters() end }
    widgets.source = C.dropbox { width = 145, items = {
        { id = '', text = 'All sources' }, { id = 'authored', text = 'Authored' }, { id = 'generated', text = 'Generated' },
    }, onItemSelected = function(item) state.source = item.id; changedFilters() end }
    widgets.source:selectById(state.source)
    widgets.refresh = C.textButton { text = 'Refresh', onClick = refresh }
    state.wait = state.wait or defaultWaitTarget()
    widgets.waitHour = C.dropbox { width = 64, items = numberItems(0, 23, 1), maxVisibleItems = 9,
        onItemSelected = function(item) state.wait.hour = tonumber(item.id) end }
    widgets.waitMinute = C.dropbox { width = 64, items = numberItems(0, 45, 15),
        onItemSelected = function(item) state.wait.minute = tonumber(item.id) end }
    widgets.waitDay = C.dropbox { width = 150, items = waitDayItems(), maxVisibleItems = 7,
        onItemSelected = function(item) state.wait.dayOffset = tonumber(item.id) end }
    widgets.waitHour:selectById(string.format('%02d', state.wait.hour))
    widgets.waitMinute:selectById(string.format('%02d', state.wait.minute))
    widgets.waitDay:selectById(tostring(state.wait.dayOffset))
    widgets.waitButton = C.textButton { text = 'Wait to', onClick = startStepWait }
    widgets.roster = makeRoster()
    updateWeek()
end

makeRoster = function()
    local ColumnItem = require('scripts.UIToolkit.components.list_items.column_item')
    local columns = {}
    for _, col in ipairs({ { 'name', 'Name', 1.2 }, { 'city', 'City', 0.8 },
        { 'now', 'Scheduled', 1.6 }, { 'next', 'Next', 1.8 } }) do
        columns[#columns + 1] = { id = col[1], name = col[2], auto = col[3],
            sort = function(a, b, key)
                local av, bv = tostring(a[key]):lower(), tostring(b[key]):lower()
                if av == bv then return 0 end
                return av < bv and -1 or 1
            end, render = ColumnItem.renderText }
    end
    local roster = Toolkit.Components.sortedList { size = v2(900, 170), columns = columns,
        onItemClicked = function(row)
            local old = state.selectedRecordId
            state.selectedRecordId = row.id
            widgets.week:setPosition(0)
            local previous = old and widgets.roster.provider:getCachedComponent(old)
            if previous then previous:setActive(false, true) end
            local current = widgets.roster.provider:getCachedComponent(row.id)
            if current then current:setActive(true, true) end
            queryWeek()
        end }
    roster.header:toggleColumn('name')
    return roster
end

layout = function(inner)
    if not widgets then return end
    local w = inner.x - 16
    local rosterHeight = math.max(120, math.floor((inner.y - 106) * 0.34))
    local function place(component, x, y)
        component:updateProps { position = v2(x, y) }
        Toolkit.queueUpdate(component.element)
    end
    place(widgets.search, 8, 8)
    place(widgets.city, 320, 8)
    place(widgets.source, 542, 8)
    place(widgets.refresh, 699, 8)


    widgets.clock.layout.props.position = v2(8, 40)
    Toolkit.queueUpdate(widgets.clock)


    local waitX = w - WAIT_CONTROLS_WIDTH
    place(widgets.waitHour, waitX, 36)
    place(widgets.waitMinute, waitX + 70, 36)
    place(widgets.waitDay, waitX + 140, 36)
    place(widgets.waitButton, waitX + 296, 36)
    widgets.status.layout.props.position = v2(170, 40)
    widgets.status.layout.props.size = v2(math.max(120, waitX - 178), 20)
    widgets.status.layout.props.autoSize = false
    Toolkit.queueUpdate(widgets.status)
    place(widgets.roster, 8, 64)
    widgets.roster:setSize(v2(w, rosterHeight))
    place(widgets.week, 8, 72 + rosterHeight)
    widgets.week:setSize(v2(w, math.max(100, inner.y - rosterHeight - 82)))
end

attachContent = function()
    local content = ui.content { widgets.clock, widgets.status }
    for _, key in ipairs({ 'search', 'city', 'source', 'refresh', 'waitHour', 'waitMinute', 'waitDay',
        'waitButton', 'roster', 'week' }) do
        content:add(widgets[key].element)
    end
    wnd:setContent(content)
    layout(wnd:getInnerSize())
end

local function registerWindow()
    local Class = require('scripts.UIToolkit.class')
    Handler = Class(require('scripts.UIToolkit.window_handler'))
    function Handler:onOpened(window)
        wnd = window
        I.UI.setMode('Interface', { windows = {} })
        makeWidgets()
        attachContent()
        refresh()
    end
    function Handler:onClosed()
        wnd, widgets = nil, nil
        state.meta, state.roster, state.week = nil, nil, nil
        Client.reset()
        local mode = I.UI.getMode()

        if mode == 'Interface' or mode == nil then I.UI.setMode() end
    end
    function Handler:onResized(inner) layout(inner) end


    function Handler:onKeyboardButtonPress(key)
        if key == input.KEY.Escape then close() end
    end
    function Handler:getFocusedScrollable()
        return widgets and widgets.roster.list or nil
    end
    local screen = ui.layers[ui.layers.indexOf('Windows')].size
    local size = v2(math.min(1040, screen.x - 40), math.min(760, screen.y - 40))
    Toolkit.WindowManager.register(WINDOW, { title = 'Schedule Browser', handler = Handler,
        draggable = true, resizing = true, size = size, minSize = v2(850, 520),
        position = (screen - size) / 2 })
end

close = function()
    if Toolkit and wnd then Toolkit.WindowManager.close(WINDOW) end
end

local function toggle()
    if wnd then close(); return end
    if PlayerUIModeManager.isWaitActive() then
        ui.showMessage('Finish the current wait first.')
        return
    end
    if I.UI.getMode() ~= nil then return end
    local available = getToolkit()
    if not available then
        ui.showMessage('Schedule Browser requires the UIToolkit mod. Enable it before Dynamic NPC Framework.')
        return
    end
    if Toolkit ~= available then
        Toolkit = available
        registerWindow()
    end
    Toolkit.WindowManager.open(WINDOW)
end

local function reset()



    close()
    Client.reset()
    state = { search = '', city = '', source = '' }





end

input.registerTrigger { key = 'PC_ScheduleBrowser', l10n = 'ProceduralChatter',
    name = 'schedule_browser_trigger_name', description = 'schedule_browser_trigger_description' }
input.registerTriggerHandler('PC_ScheduleBrowser', async:callback(toggle))

return {




    engineHandlers = {
        onFrame = Client.onFrame,
        onLoad = reset,
    },
    eventHandlers = {
        UiModeChanged = function(event)


            if wnd and event.oldMode == 'Interface' and event.newMode ~= 'Interface' then
                close()
            end
        end,
        PC_UIScheduleQueryResult = Client.onResult,
        PC_SaveStateLoaded = reset,
        PC_SaveStateNewGame = reset,
    },
}
