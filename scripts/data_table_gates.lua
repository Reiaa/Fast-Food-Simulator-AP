local M = {}

local data_dir = "data"
local unlocked_items = {}
local randomized_unlocks = {}
local configured = false
local baselines = {}
local last_status = "Not configured"

local PRODUCT_LEVEL_FIELD = "LevelLimit_20_94E5199B40561F6704352984D9A9DD8D"
local ORDER_LEVEL_FIELD = "LevelLimit_7_7492AA9140B6FA90D5A112AB9A6E8A5D"
local ORDER_ENABLED_FIELD = "bOrderable_13_81DBBB50417783C7A749699E3F121073"
local BURGER_CHANCE_FIELD = "OrderChance_9_40F37873439C1A8CB9EEDEB6E3FD2462"

local PRODUCT_UNLOCKS = {
    ["Restaurant.Product.Ingredient.Lettuce"] = "ingredient.produce",
    ["Restaurant.Product.Ingredient.Tomato"] = "ingredient.produce",
    ["Restaurant.Product.Ingredient.Onion"] = "ingredient.produce",
    ["Restaurant.Product.Ingredient.Pickle"] = "ingredient.produce",
    ["Restaurant.Product.Ingredient.Sauce.Ketchup"] = "ingredient.sauces",
    ["Restaurant.Product.Ingredient.Sauce.Mayonnaise"] = "ingredient.sauces",
    ["Restaurant.Product.Ingredient.Sauce.Mustard"] = "ingredient.sauces",
    ["Restaurant.Product.Milk"] = "ingredient.dairy_coffee",
    ["Restaurant.Product.Ingredient.Cheese"] = "ingredient.dairy_coffee",
    ["Restaurant.Product.CoffeeBean"] = "ingredient.dairy_coffee",
    ["Restaurant.Product.Ingredient.Patty.Chicken"] = "recipe.chicken_burger",
    ["Restaurant.Product.Fry"] = "recipe.french_fries",
    ["Restaurant.Product.FryingOil"] = "recipe.french_fries",
    ["Restaurant.Product.FryCupSmall"] = "recipe.french_fries",
    ["Restaurant.Product.FryCupMedium"] = "recipe.french_fries",
    ["Restaurant.Product.FryCupLarge"] = "recipe.french_fries",
    ["Restaurant.Product.Nugget"] = "recipe.nuggets",
    ["Restaurant.Product.NuggetBox"] = "recipe.nuggets",
    ["Restaurant.Product.CoffeeCup"] = "recipe.coffee",
    ["Restaurant.Product.IcecreamCup"] = "recipe.ice_cream",
    ["Restaurant.Product.Ice"] = "recipe.ice_cream",
    ["Restaurant.Product.SodaCup"] = "recipe.soft_drinks",
    ["Restaurant.Product.Soda.SplashCola"] = "recipe.soft_drinks",
    ["Restaurant.Product.Soda.LightSplashCola"] = "recipe.soft_drinks",
    ["Restaurant.Product.Soda.Youma"] = "recipe.soft_drinks",
    ["Restaurant.Product.Soda.YoumaBerry"] = "recipe.soft_drinks",
    ["Restaurant.Product.Soda.MrHoop"] = "recipe.soft_drinks",
}

local ORDER_CATEGORY_UNLOCKS = {
    ["Restaurant.Order.Potatoes"] = "recipe.french_fries",
    ["Restaurant.Order.Nugget"] = "recipe.nuggets",
    ["Restaurant.Order.Coffee"] = "recipe.coffee",
    ["Restaurant.Order.IceCream"] = "recipe.ice_cream",
    ["Restaurant.Order.Soda"] = "recipe.soft_drinks",
}

local BURGER_VARIANT_UNLOCKS = {
    ["Restaurant.Order.Burger.CheeseBurger"] = "recipe.cheeseburger",
    ["Restaurant.Order.Burger.ChickenBurger"] = "recipe.chicken_burger",
}

local SERVICE_UNLOCKS = {
    ["service.drive_thru"] = { property = "bDriveThruActive" },
    ["service.online_orders"] = {
        property = "bOnlineCustomerActive",
        setter = "SetOnlineCustomerActive",
    },
}

local EQUIPMENT_COMPONENT_UNLOCKS = {
    ["equipment.fryer_station"] = {
        class_name = "BP_GasFryer_C",
        component_property = "BP_InteractableObjectComponent",
        input_property = "bEnableInput",
    },
    ["equipment.coffee_machine"] = {
        class_name = "BP_CoffeeMachine_C",
        component_property = "BP_InteractableObjectComponent",
        input_property = "bEnableInput",
    },
    ["equipment.ice_cream_machine"] = {
        class_name = "BP_IcecreamMachine_C",
        component_property = "BP_InteractableObjectComponent",
        input_property = "bEnableInput",
    },
}

local TABLE_MATCHES = {
    DT_Product = "/DT_Product.DT_Product",
    DT_Order = "/DT_Order.DT_Order",
    DT_OrderBurger = "/DT_OrderBurger.DT_OrderBurger",
}

local function write_file(name, content)
    local file = io.open(data_dir .. "/" .. name, "w")
    if not file then return false end
    file:write(content)
    file:close()
    return true
end

local function load_unlocks()
    unlocked_items = {}
    local file = io.open(data_dir .. "/unlocked_items.tsv", "r")
    if not file then return end

    local retained = {}
    local changed = false
    for line in file:lines() do
        local key = line:match("^([^\t]+)")
        if key and key ~= "" then
            if M.is_unlock_mapped and M.is_unlock_mapped(key) then
                if not unlocked_items[key] then
                    unlocked_items[key] = true
                    retained[#retained + 1] = key
                end
            else
                changed = true
            end
        end
    end
    file:close()

    if changed then
        write_file("unlocked_items.tsv", #retained > 0 and (table.concat(retained, "\n") .. "\n") or "")
    end
end

local function safe_full_name(object)
    local ok, value = pcall(function() return object:GetFullName() end)
    if ok then return tostring(value) end
    return ""
end

local function row_name_text(value)
    if type(value) == "string" then return value end
    local ok, text = pcall(function() return value:ToString() end)
    if ok and text ~= nil then return tostring(text) end
    return tostring(value)
end

local function baseline_key(table_name, row_name, field_name)
    return table_name .. "\t" .. row_name .. "\t" .. field_name
end

local function read_field(row, field_name)
    local ok, value = pcall(function() return row[field_name] end)
    if ok then return value end
    return nil
end

local function write_field(row, field_name, value)
    local ok, err = pcall(function() row[field_name] = value end)
    if not ok then return false, tostring(err) end
    local check = read_field(row, field_name)
    if check == nil then return false, "field unreadable after write" end
    if type(value) == "number" and tonumber(check) ~= value then
        return false, "read-back mismatch: " .. tostring(check)
    end
    if type(value) == "boolean" and check ~= value then
        return false, "read-back mismatch: " .. tostring(check)
    end
    return true
end

local function get_baseline(table_name, row_name, row, field_name)
    local key = baseline_key(table_name, row_name, field_name)
    if baselines[key] ~= nil then return baselines[key] end
    local value = read_field(row, field_name)
    if value ~= nil then baselines[key] = value end
    return value
end

local function key_is_randomized(item_key)
    return randomized_unlocks[item_key] == true
end

local function item_is_unlocked(item_key)
    return not key_is_randomized(item_key) or unlocked_items[item_key] == true
end

local function apply_product_row(row_name, row)
    local item_key = PRODUCT_UNLOCKS[row_name]
    if not item_key then return nil end
    local original = get_baseline("DT_Product", row_name, row, PRODUCT_LEVEL_FIELD)
    if original == nil then return "DT_Product\t" .. row_name .. "\tmissing LevelLimit field" end

    local target = original
    if key_is_randomized(item_key) then
        target = item_is_unlocked(item_key) and 1 or 9999
    end

    local ok, err = write_field(row, PRODUCT_LEVEL_FIELD, target)
    if not ok then return "DT_Product\t" .. row_name .. "\twrite failed: " .. err end
    return "DT_Product\t" .. row_name .. "\t" .. item_key .. "\tLevelLimit=" .. tostring(target)
end

local function apply_order_row(row_name, row)
    local item_key = ORDER_CATEGORY_UNLOCKS[row_name]
    if not item_key then return nil end
    local original_level = get_baseline("DT_Order", row_name, row, ORDER_LEVEL_FIELD)
    local original_enabled = get_baseline("DT_Order", row_name, row, ORDER_ENABLED_FIELD)
    if original_level == nil or original_enabled == nil then
        return "DT_Order\t" .. row_name .. "\tmissing LevelLimit/bOrderable field"
    end

    local target_level = original_level
    local target_enabled = original_enabled
    if key_is_randomized(item_key) then
        if item_is_unlocked(item_key) then
            target_level = 1
            target_enabled = true
        else
            target_level = 9999
            target_enabled = false
        end
    end

    local ok_level, err_level = write_field(row, ORDER_LEVEL_FIELD, target_level)
    local ok_enabled, err_enabled = write_field(row, ORDER_ENABLED_FIELD, target_enabled)
    if not ok_level or not ok_enabled then
        return "DT_Order\t" .. row_name .. "\twrite failed: " .. tostring(err_level or err_enabled)
    end
    return "DT_Order\t" .. row_name .. "\t" .. item_key .. "\tLevelLimit=" .. tostring(target_level) .. "\tbOrderable=" .. tostring(target_enabled)
end

local function apply_burger_row(row_name, row)
    local item_key = BURGER_VARIANT_UNLOCKS[row_name]
    if not item_key then return nil end
    local original_chance = get_baseline("DT_OrderBurger", row_name, row, BURGER_CHANCE_FIELD)
    if original_chance == nil then
        return "DT_OrderBurger\t" .. row_name .. "\tmissing OrderChance field"
    end

    local target_chance = original_chance
    if key_is_randomized(item_key) and not item_is_unlocked(item_key) then
        target_chance = 0
    end

    local ok, err = write_field(row, BURGER_CHANCE_FIELD, target_chance)
    if not ok then return "DT_OrderBurger\t" .. row_name .. "\twrite failed: " .. err end
    return "DT_OrderBurger\t" .. row_name .. "\t" .. item_key .. "\tOrderChance=" .. tostring(target_chance)
end

local function get_game_state()
    if type(FindFirstOf) ~= "function" then return nil end
    local ok, state = pcall(FindFirstOf, "BP_BakeryGameState_Ingame_C")
    if ok and state then return state end
    return nil
end

local function apply_service_flags()
    local needs_state = false
    for item_key in pairs(SERVICE_UNLOCKS) do
        if key_is_randomized(item_key) then
            needs_state = true
            break
        end
    end
    if not needs_state then return true end

    local state = get_game_state()
    if not state then return false, "restaurant GameState is not loaded" end

    for item_key, mapping in pairs(SERVICE_UNLOCKS) do
        if key_is_randomized(item_key) then
            local desired = item_is_unlocked(item_key)
            local ok_read, current = pcall(function() return state[mapping.property] end)
            if not ok_read or type(current) ~= "boolean" then
                return false, item_key .. " could not read " .. mapping.property
            end

            if current ~= desired then
                local wrote = false
                local write_error
                if mapping.setter then
                    local ok_set, set_error = pcall(function()
                        state[mapping.setter](state, desired)
                    end)
                    wrote = ok_set
                    if not ok_set then write_error = set_error end
                end

                if not wrote then
                    local ok_write, direct_error = pcall(function()
                        state[mapping.property] = desired
                    end)
                    if not ok_write then
                        return false, item_key .. " could not set " .. mapping.property .. ": " .. tostring(direct_error or write_error)
                    end
                end
            end

            local ok_check, check = pcall(function() return state[mapping.property] end)
            if not ok_check or check ~= desired then
                return false, item_key .. " read-back failed for " .. mapping.property
            end
        end
    end
    return true
end

local function apply_equipment_component_unlocks()
    for item_key, mapping in pairs(EQUIPMENT_COMPONENT_UNLOCKS) do
        if key_is_randomized(item_key) then
            if type(FindAllOf) ~= "function" then
                return false, item_key .. " requires FindAllOf"
            end

            local ok_actors, actors = pcall(FindAllOf, mapping.class_name)
            if not ok_actors or not actors then
                return false, item_key .. " actor scan failed: " .. tostring(actors)
            end

            local actor_count = 0
            local applied_count = 0
            local errors = {}
            local desired = item_is_unlocked(item_key)

            for _, actor in pairs(actors) do
                actor_count = actor_count + 1
                local ok_component, component = pcall(function() return actor[mapping.component_property] end)
                if ok_component and component ~= nil then
                    local ok_write, write_error = pcall(function()
                        component[mapping.input_property] = desired
                    end)
                    local ok_read, current = pcall(function()
                        return component[mapping.input_property]
                    end)
                    if ok_write and ok_read and type(current) == "boolean" and current == desired then
                        applied_count = applied_count + 1
                    else
                        errors[#errors + 1] = "component update failed: " .. tostring(write_error or current)
                    end
                else
                    errors[#errors + 1] = "interaction component unavailable: " .. tostring(component)
                end
            end

            if actor_count == 0 then
                return false, item_key .. " found no " .. mapping.class_name .. " actors"
            end
            if applied_count ~= actor_count then
                return false, item_key .. " updated " .. tostring(applied_count) .. "/" .. tostring(actor_count) .. " machine components: " .. table.concat(errors, "; ")
            end
            last_status = item_key .. " " .. mapping.input_property .. "=" .. tostring(desired) .. " on " .. tostring(applied_count) .. " machine(s)"
        end
    end
    return true
end

local function scan_tables()
    if type(FindAllOf) ~= "function" then return nil, "FindAllOf unavailable" end
    local ok, tables = pcall(FindAllOf, "DataTable")
    if not ok then return nil, tostring(tables) end
    return tables or {}
end

function M.init(path)
    data_dir = path or data_dir
    load_unlocks()
end

function M.reset_session_unlocks()
    unlocked_items = {}
    local file = io.open(data_dir .. "/unlocked_items.tsv", "w")
    if file then file:close() end
end

function M.configure_randomized_unlocks(keys)
    randomized_unlocks = {}
    for _, key in ipairs(keys or {}) do
        randomized_unlocks[tostring(key)] = true
    end
    configured = true
    M.sync_unlock_gates()
end

function M.is_unlock_mapped(key)
    if SERVICE_UNLOCKS[key] or EQUIPMENT_COMPONENT_UNLOCKS[key] then return true end
    for _, mapped_key in pairs(PRODUCT_UNLOCKS) do
        if mapped_key == key then return true end
    end
    for _, mapped_key in pairs(ORDER_CATEGORY_UNLOCKS) do
        if mapped_key == key then return true end
    end
    for _, mapped_key in pairs(BURGER_VARIANT_UNLOCKS) do
        if mapped_key == key then return true end
    end
    return false
end

function M.apply_unlock(key)
    key = tostring(key or "")
    if key == "" then return false, "empty unlock key" end
    if not M.is_unlock_mapped(key) then
        return false, "received unlock has no implemented game mapping yet"
    end

    local was_unlocked = unlocked_items[key] == true
    unlocked_items[key] = true
    local synced, sync_reason = M.sync_unlock_gates()
    if not synced then
        if not was_unlocked then unlocked_items[key] = nil end
        return false, sync_reason
    end

    if not was_unlocked then
        local file = io.open(data_dir .. "/unlocked_items.tsv", "a")
        if not file then
            unlocked_items[key] = nil
            M.sync_unlock_gates()
            return false, "could not persist unlock state"
        end
        file:write(key .. "\n")
        file:close()
    end
    return true
end

function M.sync_unlock_gates()
    if not configured then
        last_status = "Waiting for Archipelago slot data"
        write_file("runtime_gate_status.txt", last_status .. "\n")
        return false, last_status
    end

    local tables, reason = scan_tables()
    if not tables then
        last_status = "DataTable scan failed: " .. tostring(reason)
        write_file("runtime_gate_status.txt", last_status .. "\n")
        return false, last_status
    end

    local randomized_count = 0
    for _ in pairs(randomized_unlocks) do randomized_count = randomized_count + 1 end

    local output = {
        "Fast Food Simulator Archipelago DataTable gates",
        "Configured randomized unlocks: " .. tostring(randomized_count),
        "Locked randomized rows use an unreachable LevelLimit/order gate; received items restore the native row values.",
    }
    local found = {DT_Product = false, DT_Order = false, DT_OrderBurger = false}
    local rows_seen = 0
    local writes_ok = 0
    local writes_failed = 0

    for _, table_object in pairs(tables) do
        local full_name = safe_full_name(table_object)
        for table_name, suffix in pairs(TABLE_MATCHES) do
            if full_name:find(suffix, 1, true) then
                found[table_name] = true
                local ok_rows, row_error = pcall(function()
                    table_object:ForEachRow(function(row_name_value, row_data)
                        local row_name = row_name_text(row_name_value)
                        local line
                        if table_name == "DT_Product" then
                            line = apply_product_row(row_name, row_data)
                        elseif table_name == "DT_Order" then
                            line = apply_order_row(row_name, row_data)
                        elseif table_name == "DT_OrderBurger" then
                            line = apply_burger_row(row_name, row_data)
                        end
                        if line then
                            rows_seen = rows_seen + 1
                            output[#output + 1] = line
                            if line:find("write failed", 1, true) or line:find("missing ", 1, true) then
                                writes_failed = writes_failed + 1
                            else
                                writes_ok = writes_ok + 1
                            end
                        end
                    end)
                end)
                if not ok_rows then
                    writes_failed = writes_failed + 1
                    output[#output + 1] = table_name .. "\tERROR\t" .. tostring(row_error)
                end
            end
        end
    end

    local missing_tables = 0
    for table_name, was_found in pairs(found) do
        output[#output + 1] = table_name .. "\t" .. (was_found and "FOUND" or "NOT_LOADED")
        if not was_found then missing_tables = missing_tables + 1 end
    end

    local services_ok, services_reason = apply_service_flags()
    if not services_ok then
        writes_failed = writes_failed + 1
        output[#output + 1] = "SERVICE\tERROR\t" .. tostring(services_reason)
    else
        for item_key, mapping in pairs(SERVICE_UNLOCKS) do
            if key_is_randomized(item_key) then
                output[#output + 1] = "SERVICE\t" .. item_key .. "\t" .. mapping.property .. "=" .. tostring(item_is_unlocked(item_key))
            end
        end
    end

    local equipment_ok, equipment_reason = apply_equipment_component_unlocks()
    if not equipment_ok then
        writes_failed = writes_failed + 1
        output[#output + 1] = "EQUIPMENT	ERROR	" .. tostring(equipment_reason)
    else
        for item_key, mapping in pairs(EQUIPMENT_COMPONENT_UNLOCKS) do
            if key_is_randomized(item_key) then
                output[#output + 1] = "EQUIPMENT	" .. item_key .. "	" .. mapping.input_property .. "=" .. tostring(item_is_unlocked(item_key))
            end
        end
    end
    output[#output + 1] = "Mapped rows checked: " .. tostring(rows_seen)
    output[#output + 1] = "Field writes/readbacks passed: " .. tostring(writes_ok)
    output[#output + 1] = "Field writes/readbacks failed: " .. tostring(writes_failed)
    last_status = "DataTable gate sync complete; checked=" .. tostring(rows_seen) .. ", passed=" .. tostring(writes_ok) .. ", failed=" .. tostring(writes_failed) .. ", missing_tables=" .. tostring(missing_tables)
    output[#output + 1] = last_status
    write_file("runtime_gate_status.txt", table.concat(output, "\n") .. "\n")
    return writes_failed == 0 and missing_tables == 0, last_status
end

function M.is_unlocked(key)
    return unlocked_items[tostring(key or "")] == true
end

function M.get_status()
    return last_status
end

return M
