local M = {}

local data_dir = "data"
local served_count = 0
local check_location_callback = nil
local hooks_registered = false

local SERVED_MILESTONES = {
    {10, "customers_10"},
    {25, "customers_25"},
    {50, "customers_50"},
    {100, "customers_100"},
    {250, "customers_250"},
}

local function write_count()
    local file = io.open(data_dir .. "/served_customers.txt", "w")
    if not file then return false end
    file:write(tostring(served_count) .. "\n")
    file:close()
    return true
end

local function check_milestones()
    if type(check_location_callback) ~= "function" then return end
    for _, milestone in ipairs(SERVED_MILESTONES) do
        if served_count >= milestone[1] then
            pcall(check_location_callback, milestone[2])
        end
    end
end

local function record_served_customer()
    served_count = served_count + 1
    write_count()
    check_milestones()
end

local function unwrap(value)
    for _ = 1, 3 do
        if value == nil then return nil end
        local ok_type, value_type = pcall(function() return value:type() end)
        if not ok_type or (value_type ~= "RemoteUnrealParam" and value_type ~= "LocalUnrealParam") then
            break
        end
        local ok_value, unwrapped = pcall(function() return value:get() end)
        if not ok_value then break end
        value = unwrapped
    end
    return value
end

local function register_customer_hook()
    if hooks_registered then return true end
    if type(RegisterHook) ~= "function" then
        return false, "RegisterHook unavailable"
    end

    local path = "/Game/Blueprints/Characters/Customer/BP_Customer.BP_Customer_C:GiveRewards"
    local ok, pre_id, post_id = pcall(RegisterHook, path, function(_self, ...)
        record_served_customer()
    end)
    if not ok then return false, tostring(pre_id) end
    if pre_id == nil and post_id == nil then
        return false, "RegisterHook returned no hook IDs"
    end

    hooks_registered = true
    return true, "PreId=" .. tostring(pre_id) .. ":PostId=" .. tostring(post_id)
end

function M.init(path, check_location)
    data_dir = path or data_dir
    check_location_callback = check_location
    local file = io.open(data_dir .. "/served_customers.txt", "r")
    if file then
        served_count = math.max(0, tonumber(file:read("*a")) or 0)
        file:close()
    else
        served_count = 0
        write_count()
    end
end

function M.reset()
    served_count = 0
    write_count()
end

function M.check_milestones()
    check_milestones()
end

function M.get_served_count()
    return served_count
end

function M.register_hooks()
    local ok, detail = register_customer_hook()
    local file = io.open(data_dir .. "/customer_checks_status.txt", "w")
    if file then
        file:write("GiveRewards=" .. tostring(ok) .. "\t" .. tostring(detail or "") .. "\n")
        file:close()
    end
    if ok then
        print("[FastFoodAP] Customer-serving checks are active.\n")
    else
        print("[FastFoodAP] Customer-serving hook registration failed: " .. tostring(detail) .. "\n")
    end
    return ok, detail
end

function M.apply_angry_clients()
    if type(FindAllOf) ~= "function" then
        return false, "UE4SS FindAllOf is unavailable"
    end

    local found_ok, queues = pcall(FindAllOf, "BP_CustomerQueue_C")
    if not found_ok then
        return false, "Could not inspect customer queues: " .. tostring(queues)
    end

    local affected = 0
    local seen = {}
    for _, queue in pairs(queues or {}) do
        local head_ok, customer = pcall(function()
            return queue:GetHeadCustomer()
        end)
        if head_ok then customer = unwrap(customer) end

        if head_ok and customer ~= nil then
            local valid_ok, valid = pcall(function() return customer:IsValid() end)
            if not valid_ok or valid then
                local identity = tostring(customer)
                local full_name_ok, full_name = pcall(function() return customer:GetFullName() end)
                if full_name_ok and full_name and full_name ~= "" then
                    identity = tostring(full_name)
                end

                if not seen[identity] then
                    seen[identity] = true
                    local set_ok = pcall(function()
                        customer:SetPatience(0)
                    end)
                    if set_ok then
                        local update_ok = pcall(function()
                            customer:UpdatePatience()
                        end)
                        if update_ok then
                            affected = affected + 1
                        end
                    end
                end
            end
        end
    end

    if affected == 0 then
        return false, "no customer is currently at an order counter; the trap will retry"
    end

    print("[FastFoodAP] Angry Clients affected " .. tostring(affected) .. " customer(s) at the order counter.\n")
    return true
end

return M
