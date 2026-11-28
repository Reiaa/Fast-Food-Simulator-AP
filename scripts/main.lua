local GAME_NAME = "Fast Food Simulator"
local MOD_VERSION = "0.11.0-dev"

local source = debug.getinfo(1, "S").source:gsub("^@", "")
local script_dir = source:match("^(.*)[/\\]") or "."
local mod_dir = script_dir:match("^(.*)[/\\][^/\\]+$") or script_dir
local data_dir = mod_dir .. "/data"

local function join(base, name)
    return base .. "/" .. name
end

local function read_all(base, name)
    local file = io.open(join(base, name), "r")
    if not file then return nil end
    local content = file:read("*a")
    file:close()
    return content
end

local function write_all(base, name, content)
    local file = io.open(join(base, name), "w")
    if not file then return false end
    file:write(content)
    file:close()
    return true
end

local function append_line(base, name, line)
    local file = io.open(join(base, name), "a")
    if not file then
        print("[FastFoodAP] Could not write " .. name .. "\n")
        return false
    end
    file:write(line .. "\n")
    file:close()
    return true
end


local settings_ok, SETTINGS = pcall(dofile, join(script_dir, "config.lua"))
if not settings_ok or type(SETTINGS) ~= "table" then
    SETTINGS = { server = "localhost:38281", slot = "Player1", password = "", uuid = "", items_handling = 7, poll_interval_ms = 50 }
    print("[FastFoodAP] Could not load config.lua; using defaults.\n")
end

local saved_connection = read_all(data_dir, "connection_settings.txt")
if saved_connection then
    for key, value in saved_connection:gmatch("([%w_]+)=([^\r\n]*)") do
        if key == "server" or key == "slot" or key == "password" then
            SETTINGS[key] = value
        end
    end
end

local hooks_ok, Hooks_or_error = pcall(require, "game_hooks")
local Hooks = hooks_ok and Hooks_or_error or nil
local inspector_ok, Inspector_or_error = pcall(require, "runtime_inspector")
local Inspector = inspector_ok and Inspector_or_error or nil
if Hooks and type(Hooks.init) == "function" then Hooks.init(data_dir) end
if Inspector and type(Inspector.init) == "function" then Inspector.init(data_dir, mod_dir) end

local items_ok, Items_or_error = pcall(require, "items")
local Items = items_ok and Items_or_error or nil
local customer_events_ok, CustomerEvents_or_error = pcall(require, "customer_events")
local CustomerEvents = customer_events_ok and CustomerEvents_or_error or nil
local connected = false
local native_connect_started = false
local connect_requested = false
local native_missing_reported = false
local slot_data_initialized = false
local last_connect_attempt = 0
local last_reported_native_error = ""
local base_session_key = tostring(SETTINGS.server) .. "|" .. tostring(SETTINGS.slot)
local saved_session_key = (read_all(data_dir, "session.txt") or ""):gsub("[%c]", "")
local session_key = base_session_key
if saved_session_key == base_session_key or saved_session_key:sub(1, #base_session_key + 1) == base_session_key .. "|" then
    session_key = saved_session_key
end

local function load_last_received_index()
    local stored_session = (read_all(data_dir, "session.txt") or ""):gsub("[%c]", "")
    local stored_index = tonumber(read_all(data_dir, "last_received_index.txt") or "") or -1
    if stored_session ~= session_key then
        stored_index = -1
        write_all(data_dir, "session.txt", session_key .. "\n")
        write_all(data_dir, "last_received_index.txt", "-1\n")
    elseif stored_index >= 0 then
        local received_log = read_all(data_dir, "received_items.tsv")
        if not received_log or received_log == "" then
            stored_index = -1
            write_all(data_dir, "last_received_index.txt", "-1\n")
            print("[FastFoodAP] Resetting the saved item cursor because the previous version recorded no received-item rows; requesting a replay.\n")
        end
    end
    return stored_index
end

local last_processed_index = load_last_received_index()
local sent_location_checks = {}

local function load_sent_location_checks()
    sent_location_checks = {}
    local file = io.open(join(data_dir, "sent_location_checks.tsv"), "r")
    if not file then return end
    for line in file:lines() do
        local key = line:match("^([^\t]+)")
        if key and key ~= "" then sent_location_checks[key] = true end
    end
    file:close()
end

load_sent_location_checks()

local function save_last_received_index()
    write_all(data_dir, "last_received_index.txt", tostring(last_processed_index) .. "\n")
end

local function activate_seed(seed_id)
    local next_session_key = base_session_key .. "|" .. tostring(seed_id or "unknown")
    if next_session_key == session_key then return end

    session_key = next_session_key
    last_processed_index = -1
    write_all(data_dir, "session.txt", session_key .. "\n")
    write_all(data_dir, "last_received_index.txt", "-1\n")
    for _, name in ipairs({"received_items.tsv", "applied_items.tsv", "pending_items.tsv", "item_index_gaps.tsv", "unknown_items.tsv", "sent_location_checks.tsv"}) do
        write_all(data_dir, name, "")
    end
    sent_location_checks = {}
    if CustomerEvents and type(CustomerEvents.reset) == "function" then
        CustomerEvents.reset()
    end
    if Hooks and type(Hooks.reset_session_unlocks) == "function" then
        Hooks.reset_session_unlocks()
    end
    print("[FastFoodAP] Activated Archipelago seed " .. tostring(seed_id or "unknown") .. "; cleared unlocks from the previous seed.\n")
end

local function persist_item(index, item_id, key, source_player, sender_game)
    append_line(
        data_dir,
        "received_items.tsv",
        table.concat({
            tostring(index),
            tostring(item_id),
            tostring(key or ""),
            tostring(source_player or 0),
            tostring(sender_game or ""),
        }, "\t")
    )
end

local function process_received_item(item_id, source_player, network_index)
    local item_index = tonumber(network_index)
    if not item_index or item_index < 0 then
        item_index = last_processed_index + 1
    end
    if item_index <= last_processed_index then
        return
    end
    if item_index > last_processed_index + 1 then
        append_line(data_dir, "item_index_gaps.tsv", "expected=" .. tostring(last_processed_index + 1) .. "\tgot=" .. tostring(item_index))
    end

    local numeric_item_id = tonumber(item_id) or 0
    local item_key = ""
    local sender_game = ""
    if type(FastFoodAPNativeGetItemKey) == "function" then
        local ok, result = pcall(FastFoodAPNativeGetItemKey, numeric_item_id)
        if ok then item_key = tostring(result or "") end
    end
    if type(FastFoodAPNativeGetPlayerGame) == "function" then
        local ok, result = pcall(FastFoodAPNativeGetPlayerGame, tonumber(source_player) or 0)
        if ok then sender_game = tostring(result or "") end
    end

    persist_item(item_index, numeric_item_id, item_key, source_player, sender_game)

    if item_key == "" then
        append_line(data_dir, "unknown_items.tsv", table.concat({
            tostring(item_index), tostring(numeric_item_id), tostring(source_player or 0), tostring(sender_game)
        }, "\t"))
        print("[FastFoodAP] Received item index " .. tostring(item_index) .. " with unmapped item ID " .. tostring(numeric_item_id) .. " from " .. tostring(sender_game) .. ". It was recorded but not applied.\n")
    elseif not Items then
        append_line(data_dir, "pending_items.tsv", tostring(item_index) .. "\t" .. item_key)
        print("[FastFoodAP] Item queued because items.lua failed to load: " .. tostring(Items_or_error) .. "\n")
    else
        local amount = 0
        if type(FastFoodAPNativeGetFillerAmount) == "function" then
            local ok, result = pcall(FastFoodAPNativeGetFillerAmount, item_key)
            if ok then amount = tonumber(result) or 0 end
        end
        local applied, reason = Items.apply(item_key, {amount = amount, source_game = sender_game})
        if not applied then
            append_line(data_dir, "pending_items.tsv", tostring(item_index) .. "\t" .. item_key)
            print("[FastFoodAP] Item queued pending a supported/available game mapping: " .. item_key .. " (" .. tostring(reason) .. ")\n")
        else
            append_line(data_dir, "applied_items.tsv", tostring(item_index) .. "\t" .. item_key)
            print("[FastFoodAP] Applied Archipelago item " .. item_key .. " (index " .. tostring(item_index) .. ").\n")
        end
    end

    last_processed_index = item_index
    save_last_received_index()
end

local function retry_pending_items()
    if not connected or not Items then return end
    local contents = read_all(data_dir, "pending_items.tsv")
    if not contents or contents == "" then return end

    local remaining = {}
    local retried = 0
    for line in contents:gmatch("[^\r\n]+") do
        local item_index, item_key = line:match("^([^\t]+)\t([^\t]+)")
        if item_index and item_key then
            local amount = 0
            if type(FastFoodAPNativeGetFillerAmount) == "function" then
                local ok, value = pcall(FastFoodAPNativeGetFillerAmount, item_key)
                if ok then amount = tonumber(value) or 0 end
            end
            local applied = Items.apply(item_key, {amount = amount})
            if applied then
                append_line(data_dir, "applied_items.tsv", tostring(item_index) .. "\t" .. item_key .. "\t(retried)")
                retried = retried + 1
            else
                remaining[#remaining + 1] = line
            end
        else
            remaining[#remaining + 1] = line
        end
    end

    write_all(data_dir, "pending_items.tsv", #remaining > 0 and (table.concat(remaining, "\n") .. "\n") or "")
    if retried > 0 then
        print("[FastFoodAP] Successfully retried " .. tostring(retried) .. " pending item(s).\n")
    end
end

local function map_native_slot_data()
    if type(FastFoodAPNativeGetSlotDataReady) ~= "function" or not FastFoodAPNativeGetSlotDataReady() then
        return false
    end

    local seed_id = "unknown"
    if type(FastFoodAPNativeGetSeedId) == "function" then
        seed_id = FastFoodAPNativeGetSeedId() or "unknown"
    end
    activate_seed(seed_id)

    local randomized_unlocks = {}
    local count = 0
    if type(FastFoodAPNativeGetRandomizedUnlockCount) == "function" then
        count = tonumber(FastFoodAPNativeGetRandomizedUnlockCount()) or 0
    end
    for index = 1, count do
        local key = FastFoodAPNativeGetRandomizedUnlockKey(index)
        if key and key ~= "" then
            randomized_unlocks[#randomized_unlocks + 1] = tostring(key)
        end
    end

    if Hooks and type(Hooks.configure_randomized_unlocks) == "function" then
        Hooks.configure_randomized_unlocks(randomized_unlocks)
    end

    slot_data_initialized = true
    connected = true
    write_all(data_dir, "status.txt", "CONNECTED\n")
    if type(FastFoodAPNativeSetReady) == "function" then
        pcall(FastFoodAPNativeSetReady)
    end
    if type(FastFoodAPNativeSync) == "function" then
        local sync_ok, sync_result = pcall(FastFoodAPNativeSync)
        print("[FastFoodAP] Requested Archipelago item sync: " .. tostring(sync_ok and sync_result == true) .. ".\n")
    end
    print("[FastFoodAP] Connected to Archipelago as " .. tostring(SETTINGS.slot) .. ". Seed: " .. tostring(seed_id) .. ".\n")
    print("[FastFoodAP] Randomized unlocks received: " .. tostring(#randomized_unlocks) .. "\n")
    return true
end

local function check_location(location_key)
    location_key = tostring(location_key or "")
    if location_key == "" then return false end
    if sent_location_checks[location_key] then return true end
    if not connected or type(FastFoodAPNativeLocationCheck) ~= "function" then
        print("[FastFoodAP] Not connected; location check not sent: " .. location_key .. "\n")
        return false
    end

    local location_id = 0
    if type(FastFoodAPNativeGetLocationId) == "function" then
        local id_ok, id_value = pcall(FastFoodAPNativeGetLocationId, location_key)
        if id_ok then location_id = tonumber(id_value) or 0 end
    end
    if location_id <= 0 then
        print("[FastFoodAP] Unknown location key: " .. location_key .. "\n")
        return false
    end

    local send_ok, result = pcall(FastFoodAPNativeLocationCheck, location_id)
    if send_ok and result == true then
        sent_location_checks[location_key] = true
        append_line(data_dir, "sent_location_checks.tsv", location_key .. "\t" .. tostring(location_id))
        print("[FastFoodAP] Sent location check: " .. location_key .. "\n")
        return true
    end
    if not send_ok then
        print("[FastFoodAP] Location check failed for " .. location_key .. ": " .. tostring(result) .. "\n")
    end
    return false
end

if CustomerEvents and type(CustomerEvents.init) == "function" then
    CustomerEvents.init(data_dir, function(location_key)
        if connected then return check_location(location_key) end
        return false
    end)
end

local LEVEL_MILESTONES = {
    {3, "level_03"}, {7, "level_07"}, {8, "level_08"}, {9, "level_09"},
    {10, "level_10"}, {12, "level_12"}, {14, "level_14"}, {15, "level_15"},
    {17, "level_17"}, {18, "level_18"}, {20, "level_20"}, {23, "level_23"},
    {25, "level_25"}, {30, "level_30"},
}

local function check_level_milestones()
    if not connected or type(FindFirstOf) ~= "function" then return end
    local ok_state, state = pcall(FindFirstOf, "BP_BakeryGameState_Ingame_C")
    if not ok_state or not state then return end
    local ok_level, current_level = pcall(function()
        return state:GetRestaurantLevel()
    end)
    if not ok_level then return end
    current_level = tonumber(current_level)
    if not current_level then return end

    for _, milestone in ipairs(LEVEL_MILESTONES) do
        if current_level >= milestone[1] then
            check_location(milestone[2])
        end
    end
end

_G.FastFoodSimulatorAP = {
    CheckLocation = check_location,
    GetStatus = function()
        if connected then return "CONNECTED" end
        if type(FastFoodAPNativeGetState) == "function" then
            return "NATIVE_STATE_" .. tostring(FastFoodAPNativeGetState())
        end
        return "NATIVE_BRIDGE_MISSING"
    end,
    SyncUnlocks = function() return Hooks and Hooks.sync_unlock_gates and Hooks.sync_unlock_gates() end,
    CompleteGoal = function() return type(FastFoodAPNativeSetGoal) == "function" and FastFoodAPNativeSetGoal() end,
}

local function dump_relevant_objects()
    if type(ForEachUObject) ~= "function" then
        local message = "ForEachUObject is not available in this UE4SS runtime."
        write_all(data_dir, "diagnostic_error.txt", message .. "\n")
        write_all(mod_dir, "diagnostic_error.txt", message .. "\n")
        print("[FastFoodAP] " .. message .. "\n")
        return
    end

    local output = {}
    local terms = {
        "restaurant", "market", "order", "recipe", "level", "upgrade", "delivery",
        "customer", "inventory", "save", "fryer", "coffee", "shift", "equipment",
        "equip", "renovation", "machine", "appliance", "purchase", "icecream",
        "ice_cream", "freezer", "kitchen", "station", "product", "shop",
    }
    local scan_ok, scan_error = pcall(function()
        ForEachUObject(function(object)
            local ok, full_name = pcall(function() return object:GetFullName() end)
            if ok and type(full_name) == "string" then
                local lower_name = string.lower(full_name)
                local include = lower_name:find("datatable", 1, true) ~= nil
                if not include then
                    for _, term in ipairs(terms) do
                        if lower_name:find(term, 1, true) then
                            include = true
                            break
                        end
                    end
                end
                if include then output[#output + 1] = full_name end
            end
        end)
    end)

    if not scan_ok then
        local message = "UObject scan failed: " .. tostring(scan_error)
        write_all(data_dir, "diagnostic_error.txt", message .. "\n")
        write_all(mod_dir, "diagnostic_error.txt", message .. "\n")
        print("[FastFoodAP] " .. message .. "\n")
        return
    end

    table.sort(output)
    local contents = table.concat(output, "\n") .. "\n"
    local data_written = write_all(data_dir, "ue4ss_object_dump.txt", contents)
    local root_written = write_all(mod_dir, "ue4ss_object_dump.txt", contents)
    local message = "UObject scan finished: " .. tostring(#output) .. " matches. data write=" .. tostring(data_written) .. ", root write=" .. tostring(root_written)
    write_all(data_dir, "diagnostic_status.txt", message .. "\n")
    write_all(mod_dir, "diagnostic_status.txt", message .. "\n")
    print("[FastFoodAP] " .. message .. "\n")
end

local function run_object_dump()
    local started = "Object dump requested; scan queued\n"
    write_all(data_dir, "diagnostic_status.txt", started)
    write_all(mod_dir, "diagnostic_status.txt", started)
    print("[FastFoodAP] F7/F8 pressed; UObject scan queued. The scan may take a little while.\n")
    local scheduled, schedule_error = pcall(ExecuteInGameThread, function()
        local ok, err = pcall(dump_relevant_objects)
        if not ok then
            local message = "Diagnostic callback failed: " .. tostring(err)
            write_all(data_dir, "diagnostic_error.txt", message .. "\n")
            write_all(mod_dir, "diagnostic_error.txt", message .. "\n")
            print("[FastFoodAP] " .. message .. "\n")
        end
    end)
    if not scheduled then
        local message = "Could not schedule UObject scan: " .. tostring(schedule_error)
        write_all(data_dir, "diagnostic_error.txt", message .. "\n")
        write_all(mod_dir, "diagnostic_error.txt", message .. "\n")
        print("[FastFoodAP] " .. message .. "\n")
    end
end

local function run_inspector_action(action_name, label)
    if not Inspector or type(Inspector[action_name]) ~= "function" then
        print("[FastFoodAP] Runtime inspector unavailable: " .. tostring(Inspector_or_error) .. "\n")
        return
    end
    local callback = function()
        local ok, err = pcall(Inspector[action_name])
        if not ok then
            write_all(data_dir, "runtime_inspector_error.txt", tostring(err) .. "\n")
            print("[FastFoodAP] " .. label .. " failed: " .. tostring(err) .. "\n")
        end
    end
    if type(ExecuteInGameThread) == "function" then
        local ok, err = pcall(ExecuteInGameThread, callback)
        if not ok then
            write_all(data_dir, "runtime_inspector_error.txt", tostring(err) .. "\n")
            print("[FastFoodAP] Could not schedule " .. label .. ": " .. tostring(err) .. "\n")
        end
    else
        callback()
    end
end

local function register_key(key, callback, label, modifiers)
    local ok, err
    if modifiers then
        ok, err = pcall(RegisterKeyBind, key, modifiers, callback)
    else
        ok, err = pcall(RegisterKeyBind, key, callback)
    end
    if ok then
        print("[FastFoodAP] Registered " .. label .. " diagnostic key.\n")
    else
        print("[FastFoodAP] Failed to register " .. label .. " key: " .. tostring(err) .. "\n")
    end
end

local function connect_archipelago()
    if native_connect_started then return true end
    if not SETTINGS.server or SETTINGS.server == "" then
        print("[FastFoodAP] Set server in scripts/config.lua before connecting.\n")
        return false
    end
    if type(FastFoodAPNativeConnect) ~= "function" then
        if not native_missing_reported then
            native_missing_reported = true
            write_all(data_dir, "status.txt", "WAITING_FOR_NATIVE_BRIDGE\n")
            print("[FastFoodAP] Waiting for FastFoodSimulatorAPNative C++ mod.\n")
        end
        return false
    end

    local now = os.clock()
    if last_connect_attempt > 0 and now - last_connect_attempt < 5 then return false end
    last_connect_attempt = now

    local ok, result = pcall(FastFoodAPNativeConnect,
        SETTINGS.server,
        SETTINGS.slot or "Player1",
        SETTINGS.password or "",
        SETTINGS.uuid or "",
        SETTINGS.items_handling or 7
    )
    if not ok or result ~= true then
        local message = "Could not start the native Archipelago client."
        if type(FastFoodAPNativeGetLastError) == "function" then
            local err_ok, err = pcall(FastFoodAPNativeGetLastError)
            if err_ok and err and err ~= "" then message = tostring(err) end
        end
        write_all(data_dir, "status.txt", "NATIVE_CONNECT_ERROR\n")
        print("[FastFoodAP] " .. message .. "\n")
        return false
    end

    native_connect_started = true
    native_missing_reported = false
    write_all(data_dir, "status.txt", "CONNECTING\n")
    print("[FastFoodAP] Native Archipelago client started for " .. tostring(SETTINGS.server) .. ".\n")
    return true
end

local function begin_connection(server, slot, password)
    server = tostring(server or ""):gsub("^%s+", ""):gsub("%s+$", "")
    slot = tostring(slot or ""):gsub("^%s+", ""):gsub("%s+$", "")
    password = tostring(password or "")
    if server == "" or slot == "" then
        return false, "Server address and slot name are required."
    end
    if native_connect_started then
        return false, "A connection attempt is already active. Restart the game to change rooms."
    end

    SETTINGS.server = server
    SETTINGS.slot = slot
    SETTINGS.password = password
    local saved = "server=" .. server:gsub("[\r\n]", "")
        .. "\nslot=" .. slot:gsub("[\r\n]", "")
        .. "\npassword=" .. password:gsub("[\r\n]", "") .. "\n"
    write_all(data_dir, "connection_settings.txt", saved)

    base_session_key = server .. "|" .. slot
    connect_requested = true
    last_connect_attempt = 0
    local ok = connect_archipelago()
    if not ok then
        return false, "Could not start the connection. Check the native bridge and try again."
    end
    return true, "Connection started. Waiting for Archipelago..."
end

local function connection_status()
    if connected then
        return "Connected to " .. tostring(SETTINGS.server) .. " as " .. tostring(SETTINGS.slot)
    end
    if not native_connect_started then
        if connect_requested then return "Waiting for the native Archipelago bridge..." end
        return "Not connected"
    end
    if type(FastFoodAPNativeGetLastError) == "function" then
        local ok, message = pcall(FastFoodAPNativeGetLastError)
        if ok and message and message ~= "" then
            return "Connection error: " .. tostring(message)
        end
    end
    if type(FastFoodAPNativeGetState) == "function" then
        local ok, state = pcall(FastFoodAPNativeGetState)
        if ok then
            state = tonumber(state) or 0
            if state == 1 then return "Connecting to Archipelago..." end
            if state == 2 then return "Connected to server; receiving room information..." end
            if state == 3 then return "Room found; connecting your slot..." end
            if state == 4 then return "Connected. Loading slot data..." end
        end
    end
    return "Waiting for the Archipelago connection..."
end

_G.FastFoodSimulatorAP.Connect = begin_connection
_G.FastFoodSimulatorAP.GetConnectionStatus = connection_status
_G.FastFoodSimulatorAP.GetStatus = connection_status

register_key(Key.F7, run_object_dump, "F7")
register_key(Key.F8, run_object_dump, "F8")
register_key(Key.F9, function() run_inspector_action("dump_tables", "DataTable dump") end, "F9 DataTable dump")
register_key(Key.F10, function() run_inspector_action("dump_game_state", "GameState snapshot") end, "Ctrl+Shift+F10 GameState snapshot", { ModifierKey.CONTROL, ModifierKey.SHIFT })
register_key(Key.F11, function() run_inspector_action("register_hooks", "Runtime hook registration") end, "Ctrl+Shift+F11 runtime hook registration", { ModifierKey.CONTROL, ModifierKey.SHIFT })

local tick_count = 0
local function tick()
    if connect_requested and not native_connect_started then
        connect_archipelago()
    end

    if type(FastFoodAPNativeGetState) == "function" then
        local state = tonumber(FastFoodAPNativeGetState()) or 0
        if state == 4 then
            if not slot_data_initialized then
                map_native_slot_data()
            else
                connected = true
            end
        elseif connected then
            connected = false
            write_all(data_dir, "status.txt", "RECONNECTING\n")
            print("[FastFoodAP] Archipelago connection is reconnecting.\n")
        end

        if type(FastFoodAPNativeGetLastError) == "function" then
            local ok, message = pcall(FastFoodAPNativeGetLastError)
            if ok and message and message ~= "" and message ~= last_reported_native_error then
                last_reported_native_error = tostring(message)
                print("[FastFoodAP] Native client: " .. last_reported_native_error .. "\n")
            end
        end

        if type(FastFoodAPNativePopReceivedItem) == "function" then
            while true do
                local has_item, item_id, location_id, source_player, flags, item_index = FastFoodAPNativePopReceivedItem()
                if not has_item then break end
                process_received_item(item_id, source_player, item_index)
            end
        end
    end

    tick_count = tick_count + 1
    if tick_count % 100 == 0 then
        if Hooks and type(Hooks.sync_unlock_gates) == "function" then
            pcall(Hooks.sync_unlock_gates)
        end
        retry_pending_items()
        check_level_milestones()
        if CustomerEvents and type(CustomerEvents.check_milestones) == "function" then
            CustomerEvents.check_milestones()
        end
    end
    ExecuteWithDelay(SETTINGS.poll_interval_ms or 50, tick)
end

if Inspector or CustomerEvents then
    ExecuteWithDelay(10000, function()
        if Inspector and type(Inspector.register_hooks) == "function" then
            run_inspector_action("register_hooks", "Runtime hook registration")
        end
        if CustomerEvents and type(CustomerEvents.register_hooks) == "function" then
            CustomerEvents.register_hooks()
        end
    end)
end

local startup_message = "Fast Food Simulator Archipelago UE4SS mod " .. MOD_VERSION .. " loaded\n"
local startup_data_ok = write_all(data_dir, "loaded.txt", startup_message)
local startup_root_ok = write_all(mod_dir, "loaded.txt", startup_message)
print("[FastFoodAP] " .. startup_message)
print("[FastFoodAP] Startup marker writes: data=" .. tostring(startup_data_ok) .. ", root=" .. tostring(startup_root_ok) .. "\n")
if not hooks_ok then
    print("[FastFoodAP] Failed to load game_hooks.lua: " .. tostring(Hooks_or_error) .. "\n")
end
if not inspector_ok then
    print("[FastFoodAP] Failed to load runtime_inspector.lua: " .. tostring(Inspector_or_error) .. "\n")
end
if not items_ok then
    print("[FastFoodAP] Failed to load items.lua: " .. tostring(Items_or_error) .. "\n")
end
if not customer_events_ok then
    print("[FastFoodAP] Failed to load customer_events.lua: " .. tostring(CustomerEvents_or_error) .. "\n")
end
local connection_ui_ok, ConnectionUI_or_error = pcall(require, "connection_ui")
if connection_ui_ok and ConnectionUI_or_error and type(ConnectionUI_or_error.init) == "function" then
    local ui_ok = ConnectionUI_or_error.init({
        server = SETTINGS.server,
        slot = SETTINGS.slot,
        password = SETTINGS.password,
        on_connect = begin_connection,
        get_status = connection_status,
    })
    if ui_ok then
        ExecuteWithDelay(3000, function() ConnectionUI_or_error.show() end)
    end
else
    print("[FastFoodAP] Connection window unavailable: " .. tostring(ConnectionUI_or_error) .. "\n")
end

ExecuteWithDelay(SETTINGS.poll_interval_ms or 50, tick)
