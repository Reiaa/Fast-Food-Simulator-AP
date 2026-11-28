local M = {}
local data_dir = "data"
local GateController = require("data_table_gates")
local CustomerEvents = require("customer_events")

local function get_game_state()
    if type(FindFirstOf) ~= "function" then
        return nil, "UE4SS FindFirstOf is unavailable"
    end
    local ok, state = pcall(FindFirstOf, "BP_BakeryGameState_Ingame_C")
    if not ok then return nil, tostring(state) end
    if not state then return nil, "BP_BakeryGameState_Ingame_C is not loaded" end
    local valid_ok, valid = pcall(function() return state:IsValid() end)
    if valid_ok and not valid then return nil, "Restaurant GameState is invalid" end
    return state
end

local function call_game_state(function_name, value)
    local state, reason = get_game_state()
    if not state then return false, reason end
    local ok, err = pcall(function()
        state[function_name](state, value)
    end)
    if not ok then return false, tostring(err) end
    return true
end

function M.init(path)
    data_dir = path or data_dir
    GateController.init(data_dir)
end

function M.configure_randomized_unlocks(keys)
    GateController.configure_randomized_unlocks(keys)
end

function M.sync_unlock_gates()
    return GateController.sync_unlock_gates()
end

function M.grant_cash(amount)
    amount = tonumber(amount)
    if not amount or amount <= 0 then return false, "invalid cash reward" end
    return call_game_state("AddRestaurantMoney", amount)
end

function M.grant_supplies(_amount)
    return false, "supply inventory grant is not mapped to the live purchased-product save structure yet"
end

function M.grant_xp(amount)
    amount = tonumber(amount)
    if not amount or amount <= 0 then return false, "invalid XP reward" end
    return call_game_state("AddRestaurantExp", math.floor(amount))
end

function M.apply_unlock(item_key)
    return GateController.apply_unlock(item_key)
end

function M.is_unlocked(item_key)
    return GateController.is_unlocked and GateController.is_unlocked(item_key) or false
end

function M.apply_angry_clients()
    return CustomerEvents.apply_angry_clients()
end

return M
