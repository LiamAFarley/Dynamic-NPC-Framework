

local mc = require("scripts.sb_htn.Utils.middleclass")
local BaseDomainBuilder = require("scripts.sb_htn.BaseDomainBuilder")
local IPrimitiveTask = require("scripts.sb_htn.Tasks.PrimitiveTasks.IPrimitiveTask")

local PCDomainBuilder = mc.class("PCDomainBuilder", BaseDomainBuilder)

function PCDomainBuilder:initialize(T, domainName, factory)
    BaseDomainBuilder.initialize(self, T, domainName, factory, PCDomainBuilder)
end

function PCDomainBuilder:Operator(operatorInstance)
    assert(self:Pointer():isInstanceOf(IPrimitiveTask), "Tried to add an Operator, but the Pointer is not a Primitive Task!")
    self:Pointer():SetOperator(operatorInstance)
    return self
end

return PCDomainBuilder
