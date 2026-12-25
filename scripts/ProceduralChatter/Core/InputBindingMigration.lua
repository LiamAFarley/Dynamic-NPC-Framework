

local storage = require("openmw.storage")

local InputBindingMigration = {}





function InputBindingMigration.ensureBindingId(groupKey, settingKey, bindingId, triggerKey)
    local settings = storage.playerSection(groupKey)
    local previousId = settings:get(settingKey)

    if previousId ~= bindingId and type(previousId) == "string" then
        local bindings = storage.playerSection("OMWInputBindings")
        local previousBinding = bindings:getCopy(previousId)
        if type(previousBinding) == "table"
            and previousBinding.type == "trigger"
            and previousBinding.key == triggerKey
            and bindings:getCopy(bindingId) == nil then
            bindings:set(bindingId, previousBinding)
            bindings:set(previousId, nil)
        end
    end

    settings:set(settingKey, bindingId)
end

return InputBindingMigration
