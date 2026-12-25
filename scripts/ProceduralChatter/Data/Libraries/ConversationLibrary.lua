

local ConversationLibrary = {}


ConversationLibrary.Generics = require("scripts.ProceduralChatter.Data.Libraries.generic_library")


local DialogueLibraryLoader = require("scripts.ProceduralChatter.Data.Loaders.DialogueLibraryLoader")
local JSONLib = DialogueLibraryLoader.getLibrary()

ConversationLibrary.Greetings = JSONLib.Greetings
ConversationLibrary.SmallTalk = JSONLib.SmallTalk
ConversationLibrary.GenericRumors = JSONLib.GenericRumors
ConversationLibrary.Goodbyes = JSONLib.Goodbyes
ConversationLibrary.GenericBlacklist = JSONLib.GenericBlacklist
ConversationLibrary.UniqueSnippets = JSONLib.UniqueSnippets
ConversationLibrary.UniqueConversations = JSONLib.UniqueConversations
ConversationLibrary.Flows = JSONLib.Flows
ConversationLibrary.AnimationTemplates = JSONLib.AnimationTemplates


ConversationLibrary.Cheers = JSONLib.Cheers


for pool, lines in pairs(JSONLib.Generics) do
    if type(lines) == "table" then
        if not ConversationLibrary.Generics[pool] then
            ConversationLibrary.Generics[pool] = {}
        end
        for _, line in ipairs(lines) do
            table.insert(ConversationLibrary.Generics[pool], line)
        end
    end
end



for _, lines in pairs(ConversationLibrary.Generics) do
    if type(lines) == "table" then
        for _, line in ipairs(lines) do
            if type(line) == "table" then
                line.type = line.type or "Generic"
            end
        end
    end
end

return ConversationLibrary
