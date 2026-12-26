-- Long imports are pure CPU work. Without regular yields Studio freezes and can
-- abort the plugin for exhausting its allowed execution time.
local Yield = {}

local SLICE_SECONDS = 0.05
local lastYield = os.clock()

function Yield.check()
	if os.clock() - lastYield > SLICE_SECONDS then
		task.wait()
		lastYield = os.clock()
	end
end

return Yield
