





local SurfaceFit = require("scripts.ProceduralChatter.Shared.SurfaceFit")

local SleepSeat = {}

function SleepSeat.canSleepIn(seat)
    return seat.seatType == "backed_chair" or seat.seatType == "table_task_chair"
        or SurfaceFit.workTop(seat) ~= nil
end

return SleepSeat
