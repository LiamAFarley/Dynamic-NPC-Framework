require("scripts.sb_htn.Utils.TableExt")
require("scripts.sb_htn.Utils.PrintExt")

return {
    interfaceName = "OdaiHTN",
    interface = {
        Conditions = {
            ICondition = require("scripts.sb_htn.Conditions.ICondition"),
            FuncCondition = require("scripts.sb_htn.Conditions.FuncCondition")
        },

        Contexts = {
            IContext = require("scripts.sb_htn.Contexts.IContext"),
            BaseContext = require("scripts.sb_htn.Contexts.BaseContext")
        },

        Effects = {
            IEffect = require("scripts.sb_htn.Effects.IEffect"),
            EEffectType = require("scripts.sb_htn.Effects.EEffectType"),
            ActionEffect = require("scripts.sb_htn.Effects.ActionEffect")
        },

        Factory = {
            IFactory = require("scripts.sb_htn.Factory.IFactory"),
            DefaultFactory = require("scripts.sb_htn.Factory.DefaultFactory")
        },

        Operators = {
            IOperator = require("scripts.sb_htn.Operators.IOperator"),
            FuncOperator = require("scripts.sb_htn.Operators.FuncOperator")
        },

        Planners = {
            IPlannerState = require("scripts.sb_htn.Planners.IPlannerState"),
            DefaultPlannerState = require("scripts.sb_htn.Planners.DefaultPlannerState"),
            Planner = require("scripts.sb_htn.Planners.Planner")
        },

        Tasks = {
            ITask = require("scripts.sb_htn.Tasks.ITask"),
            ETaskStatus = require("scripts.sb_htn.Tasks.ETaskStatus"),

            CompoundTasks = {
                ICompoundTask = require("scripts.sb_htn.Tasks.CompoundTasks.ICompoundTask"),
                IDecomposeAll = require("scripts.sb_htn.Tasks.CompoundTasks.IDecomposeAll"),
                EDecompositionStatus = require("scripts.sb_htn.Tasks.CompoundTasks.EDecompositionStatus"),
                CompoundTask = require("scripts.sb_htn.Tasks.CompoundTasks.CompoundTask"),
                PausePlanTask = require("scripts.sb_htn.Tasks.CompoundTasks.PausePlanTask"),
                Selector = require("scripts.sb_htn.Tasks.CompoundTasks.Selector"),
                Sequence = require("scripts.sb_htn.Tasks.CompoundTasks.Sequence"),
                TaskRoot = require("scripts.sb_htn.Tasks.CompoundTasks.TaskRoot")
            },

            OtherTasks = {
                Slot = require("scripts.sb_htn.Tasks.OtherTasks.Slot")
            },

            PrimitiveTasks = {
                IPrimitiveTask = require("scripts.sb_htn.Tasks.PrimitiveTasks.IPrimitiveTask"),
                PrimitiveTask = require("scripts.sb_htn.Tasks.PrimitiveTasks.PrimitiveTask")
            }
        },

        IDomain = require("scripts.sb_htn.IDomain"),
        BaseDomainBuilder = require("scripts.sb_htn.BaseDomainBuilder"),
        Domain = require("scripts.sb_htn.Domain"),
        DomainBuilder = require("scripts.sb_htn.DomainBuilder")
    }
}
