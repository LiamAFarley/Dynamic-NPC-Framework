
local Block = require("scripts.ProceduralChatter.State.BehaviorBlock")

local core = require("openmw.core")
local types = require("openmw.types")
local Library = require("scripts.ProceduralChatter.Data.Libraries.ConversationLibrary")
local Blacklist = require("scripts.ProceduralChatter.Managers.Blacklist")
local NPCState = require("scripts.ProceduralChatter.State.NPCState")
local Free = require("scripts.ProceduralChatter.Chooser.Free")
local SequenceRunQuery = require("scripts.ProceduralChatter.Sequences.SequenceRunQuery")
local PCIntentStore = require("scripts.ProceduralChatter.State.HTN.PCIntentStore")
local Utils = require("scripts.ProceduralChatter.Shared.Utils")

local HTNBridge = require("scripts.ProceduralChatter.Conversation.HTNBridge")
local LineResolver = require("scripts.ProceduralChatter.Conversation.LineResolver")
local SeatingRules = require("scripts.ProceduralChatter.Conversation.SeatingRules")
local ActorClassifier = require("scripts.ProceduralChatter.Conversation.ActorClassifier")
local MovementRules = require("scripts.ProceduralChatter.Conversation.MovementRules")
local Requirements = require("scripts.ProceduralChatter.Conversation.Requirements")
local LibraryQuery = require("scripts.ProceduralChatter.Conversation.LibraryQuery")
local PCLog = require("scripts.ProceduralChatter.Shared.PCLog")
local TimeService = require("scripts.ProceduralChatter.Shared.TimeService")
local ProfileResolver = require("scripts.ProceduralChatter.Profiles.ProfileResolver")
local ConversationDistance = require("scripts.ProceduralChatter.Conversation.Distance")

local ScheduleConfig = require("scripts.ProceduralChatter.Data.Config.ScheduleConfig")


local S = {
    activeConversations = {}, activeSessions = {}, sessionCounter = 0,
    conversationsEnabled = true, dialogueMenuActive = false,
}
local C = {
    Block = Block,
    core = core,
    types = types,
    Library = Library,
    Blacklist = Blacklist,
    NPCState = NPCState,
    Free = Free,
    SequenceRunQuery = SequenceRunQuery,
    PCIntentStore = PCIntentStore,
    Utils = Utils,
    HTNBridge = HTNBridge,
    LineResolver = LineResolver,
    SeatingRules = SeatingRules,
    ActorClassifier = ActorClassifier,
    MovementRules = MovementRules,
    Requirements = Requirements,
    LibraryQuery = LibraryQuery,
    PCLog = PCLog,
    TimeService = TimeService,
    ProfileResolver = ProfileResolver,
    ConversationDistance = ConversationDistance,
    ScheduleConfig = ScheduleConfig,
}
local ConversationManager = { ServiceNPCsStatic = true }

require('scripts.ProceduralChatter.Conversation.SessionStore')(ConversationManager, C, S)
require('scripts.ProceduralChatter.Conversation.SessionEligibility')(ConversationManager, C, S)
require('scripts.ProceduralChatter.Conversation.SessionPlayback')(ConversationManager, C, S)
require('scripts.ProceduralChatter.Conversation.SessionStart')(ConversationManager, C, S)
require('scripts.ProceduralChatter.Conversation.SessionLifecycle')(ConversationManager, C, S)
require('scripts.ProceduralChatter.Conversation.SessionRuntime')(ConversationManager, C, S)






return ConversationManager
