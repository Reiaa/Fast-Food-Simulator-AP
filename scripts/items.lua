local Hooks = require("game_hooks")
local M = {}

local progression_prefixes = {
    "recipe.", "equipment.", "service.", "upgrade.", "ingredient.",
}

local function is_progression_item(key)
    for _, prefix in ipairs(progression_prefixes) do
        if key:sub(1, #prefix) == prefix then
            return true
        end
    end
    return false
end

function M.apply(key, reward_data)
    if key == "filler.cash" then
        return Hooks.grant_cash((reward_data and reward_data.amount) or 250)
    elseif key == "filler.supplies" then
        return Hooks.grant_supplies((reward_data and reward_data.amount) or 1)
    elseif key == "filler.xp" then
        return Hooks.grant_xp((reward_data and reward_data.amount) or 250)
    elseif key == "trap.angry_clients" then
        return Hooks.apply_angry_clients()
    elseif is_progression_item(key) then
        return Hooks.apply_unlock(key)
    end
    return false, "unknown Fast Food Simulator item: " .. tostring(key)
end

return M
