local UEHelpers = require("UEHelpers.UEHelpers")

local M = {}
local root_widget = nil
local connect_button = nil
local close_button = nil
local server_edit = nil
local slot_edit = nil
local password_edit = nil
local status_text = nil
local poll_fn = nil
local poll_handle = nil
local visible = false
local was_connect_pressed = false
local was_close_pressed = false
local saved_input = nil
local callbacks = {}
local status_value = "Not connected"
local instance_id = tostring(math.floor(os.clock() * 1000))
local build_attempts = 0
local show_requested = false

local function valid(obj)
    if obj == nil then return false end
    local ok, result = pcall(function() return obj:IsValid() end)
    return ok and result == true
end

local function construct(class_path, outer, name)
    local cls = StaticFindObject(class_path)
    if not valid(cls) then error("UMG class not found: " .. class_path) end
    local obj = StaticConstructObject(cls, outer, FName(name))
    if not valid(obj) then error("Could not construct UMG object: " .. class_path) end
    return obj
end

local function set_text(widget, value)
    if not valid(widget) then return end
    pcall(function() widget:SetText(FText(tostring(value or ""))) end)
end

local function style_text(widget, size, color)
    if not valid(widget) then return end
    pcall(function()
        local font = widget.Font
        font.Size = size
        widget.Font = font
        widget:SetColorAndOpacity({ SpecifiedColor = color, ColorUseRule = 0 })
    end)
end

local function style_edit(widget, size)
    if not valid(widget) then return end
    local black = { R = 0.0, G = 0.0, B = 0.0, A = 1.0 }
    local black_slate = { SpecifiedColor = black, ColorUseRule = 0 }
    pcall(function() widget:SetForegroundColor(black) end)
    pcall(function()
        local style = widget.WidgetStyle
        if style == nil then return end
        pcall(function() style.ForegroundColor = black_slate end)
        pcall(function() style.FocusedForegroundColor = black_slate end)
        if style.TextStyle ~= nil then
            local text_style = style.TextStyle
            text_style.ColorAndOpacity = black_slate
            if text_style.Font ~= nil then
                local font = text_style.Font
                font.Size = size
                text_style.Font = font
            end
            style.TextStyle = text_style
        end
        if style.HintTextStyle ~= nil then
            local hint_style = style.HintTextStyle
            hint_style.ColorAndOpacity = black_slate
            if hint_style.Font ~= nil then
                local font = hint_style.Font
                font.Size = math.max(8, size - 1)
                hint_style.Font = font
            end
            style.HintTextStyle = hint_style
        end
        widget.WidgetStyle = style
    end)
end

local function add_vertical(parent, child, pad_top, pad_bottom)
    local slot = parent:AddChildToVerticalBox(child)
    pcall(function()
        slot:SetPadding({ Left = 0, Top = pad_top or 0, Right = 0, Bottom = pad_bottom or 0 })
        slot:SetHorizontalAlignment(0)
    end)
    return slot
end

local function add_field(parent, label_text, initial, name, password)
    local label = construct("/Script/UMG.TextBlock", parent, name .. "_Label")
    set_text(label, label_text)
    style_text(label, 9, { R = 0.88, G = 0.91, B = 0.96, A = 1.0 })
    add_vertical(parent, label, 8, 3)

    local size = construct("/Script/UMG.SizeBox", parent, name .. "_Size")
    pcall(function()
        size:SetWidthOverride(660)
        size:SetHeightOverride(34)
    end)
    local border = construct("/Script/UMG.Border", size, name .. "_Border")
    pcall(function()
        border:SetBrushColor({ R = 0.09, G = 0.11, B = 0.15, A = 1.0 })
        border:SetPadding({ Left = 8, Top = 3, Right = 8, Bottom = 3 })
    end)
    local edit = construct("/Script/UMG.EditableTextBox", border, name .. "_Edit")
    pcall(function()
        edit:SetText(FText(tostring(initial or "")))
        if password and edit.SetIsPassword then edit:SetIsPassword(true) end
    end)
    style_edit(edit, 10)
    pcall(function() border:SetContent(edit) end)
    pcall(function() size:SetContent(border) end)
    add_vertical(parent, size, 0, 0)
    return edit
end

local function add_button(parent, caption, name, color)
    local button = construct("/Script/UMG.Button", parent, name .. "_Button")
    local label = construct("/Script/UMG.TextBlock", button, name .. "_Text")
    set_text(label, caption)
    style_text(label, 10, { R = 1.0, G = 1.0, B = 1.0, A = 1.0 })
    pcall(function()
        button:SetContent(label)
        button:SetBackgroundColor(color)
        if button.SetClickMethod then button:SetClickMethod(1) end
        if button.SetTouchMethod then button:SetTouchMethod(1) end
    end)
    local slot = parent:AddChildToHorizontalBox(button)
    pcall(function()
        slot:SetSize({ SizeRule = 0, Value = 0.0 })
        slot:SetPadding({ Left = 0, Top = 8, Right = 8, Bottom = 0 })
        slot:SetVerticalAlignment(2)
    end)
    return button
end

local function plain_text(text)
    if text == nil then return "" end
    local ok, value = pcall(function() return text:ToString() end)
    if ok and value ~= nil then return tostring(value) end
    return tostring(text)
end

local function read_edit(edit)
    local ok, value = pcall(function() return edit:GetText() end)
    if not ok then return "" end
    return plain_text(value)
end

local function apply_input_mode()
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then return end
    saved_input = {
        cursor = pc.bShowMouseCursor == true,
        click = pc.bEnableClickEvents == true,
        hover = pc.bEnableMouseOverEvents == true,
    }
    pcall(function()
        pc.bShowMouseCursor = true
        pc.bEnableClickEvents = true
        pc.bEnableMouseOverEvents = true
    end)
    local lib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    if valid(lib) then
        pcall(function() lib:SetInputMode_GameAndUIEx(pc, root_widget, 0, false, false) end)
    end
end

local function restore_input_mode()
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) or not saved_input then return end
    local previous = saved_input
    saved_input = nil

    local lib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    if valid(lib) then
        local restored = pcall(function()
            lib:SetInputMode_GameAndUIEx(pc, nil, 0, false, false)
        end)
        if not restored then
            pcall(function() lib:SetInputMode_GameAndUIEx(pc, nil, 0, false) end)
        end
    end

    pcall(function()
        pc.bShowMouseCursor = previous.cursor
        pc.bEnableClickEvents = previous.click
        pc.bEnableMouseOverEvents = previous.hover
    end)
end

function M.show()
    if not valid(root_widget) then
        show_requested = true
        return false
    end
    show_requested = false
    visible = true
    pcall(function() root_widget:SetVisibility(0) end)
    apply_input_mode()
    return true
end

function M.hide()
    show_requested = false
    if not valid(root_widget) then return end
    visible = false
    pcall(function() root_widget:SetVisibility(1) end)
    restore_input_mode()
end

function M.toggle()
    if visible then M.hide() else M.show() end
end

function M.set_status(value)
    status_value = tostring(value or "")
    set_text(status_text, status_value)
end

local function build(opts)
    instance_id = tostring(math.floor(os.clock() * 1000)) .. "_" .. tostring(build_attempts)
    local outer = UEHelpers.GetGameInstance()
    if not valid(outer) then outer = UEHelpers.GetPlayerController() end
    if not valid(outer) then error("No GameInstance or PlayerController for Archipelago window") end

    local hud = construct("/Script/UMG.UserWidget", outer, "FastFoodAP_ConnectionWindow_" .. instance_id)
    local tree = construct("/Script/UMG.WidgetTree", hud, "FastFoodAP_ConnectionTree_" .. instance_id)
    hud.WidgetTree = tree
    local canvas = construct("/Script/UMG.CanvasPanel", tree, "FastFoodAP_ConnectionCanvas_" .. instance_id)
    tree.RootWidget = canvas

    local dim = construct("/Script/UMG.Border", canvas, "FastFoodAP_ConnectionDim_" .. instance_id)
    pcall(function()
        dim:SetBrushColor({ R = 0.015, G = 0.02, B = 0.035, A = 0.72 })
        dim:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
    end)
    local dim_slot = canvas:AddChildToCanvas(dim)
    pcall(function()
        dim_slot:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
        dim_slot:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        dim_slot:SetAlignment({ X = 0, Y = 0 })
    end)

    local card = construct("/Script/UMG.Border", canvas, "FastFoodAP_ConnectionCard_" .. instance_id)
    pcall(function()
        card:SetBrushColor({ R = 0.055, G = 0.075, B = 0.11, A = 1.0 })
        card:SetPadding({ Left = 22, Top = 18, Right = 22, Bottom = 18 })
    end)
    local slot = canvas:AddChildToCanvas(card)
    pcall(function()
        slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
        slot:SetOffsets({ Left = -380, Top = -300, Right = 380, Bottom = 300 })
        slot:SetAlignment({ X = 0.5, Y = 0.5 })
    end)

    local vbox = construct("/Script/UMG.VerticalBox", card, "FastFoodAP_ConnectionVBox_" .. instance_id)
    pcall(function() card:SetContent(vbox) end)

    local title = construct("/Script/UMG.TextBlock", vbox, "FastFoodAP_ConnectionTitle_" .. instance_id)
    set_text(title, "ARCHIPELAGO CONNECTION")
    style_text(title, 15, { R = 0.93, G = 0.96, B = 1.0, A = 1.0 })
    add_vertical(vbox, title, 0, 5)

    local subtitle = construct("/Script/UMG.TextBlock", vbox, "FastFoodAP_ConnectionSubtitle_" .. instance_id)
    set_text(subtitle, "Connect Fast Food Simulator to your Archipelago room.")
    style_text(subtitle, 9, { R = 0.62, G = 0.70, B = 0.82, A = 1.0 })
    add_vertical(vbox, subtitle, 0, 8)

    server_edit = add_field(vbox, "Server address", opts.server or "localhost:38281", "FastFoodAP_Server_" .. instance_id, false)
    slot_edit = add_field(vbox, "Slot name", opts.slot or "Player1", "FastFoodAP_Slot_" .. instance_id, false)
    password_edit = add_field(vbox, "Password (leave blank if none)", opts.password or "", "FastFoodAP_Password_" .. instance_id, true)

    status_text = construct("/Script/UMG.TextBlock", vbox, "FastFoodAP_ConnectionStatus_" .. instance_id)
    set_text(status_text, status_value)
    style_text(status_text, 9, { R = 0.55, G = 0.82, B = 0.98, A = 1.0 })
    add_vertical(vbox, status_text, 10, 0)

    local buttons = construct("/Script/UMG.HorizontalBox", vbox, "FastFoodAP_ConnectionButtons_" .. instance_id)
    add_vertical(vbox, buttons, 4, 0)
    connect_button = add_button(buttons, "Connect", "FastFoodAP_Connect_" .. instance_id, { R = 0.08, G = 0.36, B = 0.66, A = 1.0 })
    close_button = add_button(buttons, "Close", "FastFoodAP_Close_" .. instance_id, { R = 0.20, G = 0.24, B = 0.31, A = 1.0 })

    local hint = construct("/Script/UMG.TextBlock", vbox, "FastFoodAP_ConnectionHint_" .. instance_id)
    set_text(hint, "Press F5 to open this window again.")
    style_text(hint, 8, { R = 0.48, G = 0.56, B = 0.68, A = 1.0 })
    add_vertical(vbox, hint, 8, 0)

    hud:AddToViewport(10000)
    hud:SetVisibility(1)
    root_widget = hud
end

local function poll()
    if visible then
        local connect_down = false
        local close_down = false
        pcall(function() connect_down = connect_button:IsPressed() == true end)
        pcall(function() close_down = close_button:IsPressed() == true end)
        if connect_down and not was_connect_pressed then
            local server = read_edit(server_edit)
            local slot = read_edit(slot_edit)
            local password = read_edit(password_edit)
            if server == "" or slot == "" then
                M.set_status("Server address and slot name are required.")
            elseif type(callbacks.on_connect) == "function" then
                M.set_status("Connecting to " .. server .. "...")
                local ok, result, message = pcall(callbacks.on_connect, server, slot, password)
                if not ok then
                    M.set_status("Connection error: " .. tostring(result))
                elseif result ~= true then
                    M.set_status(tostring(message or "Could not start the connection."))
                else
                    M.set_status("Connection started. Waiting for Archipelago...")
                end
            end
        end
        if close_down and not was_close_pressed then M.hide() end
        was_connect_pressed = connect_down
        was_close_pressed = close_down
    else
        was_connect_pressed = false
        was_close_pressed = false
    end
    if type(callbacks.get_status) == "function" then
        local ok, value = pcall(callbacks.get_status)
        if ok and value and value ~= "" then
            if value ~= "Not connected" or status_value == "Not connected" then
                M.set_status(value)
            end
        end
    end
    poll_handle = ExecuteWithDelay(30, poll)
end

local function attempt_build()
    if valid(root_widget) then
        if show_requested then M.show() end
        return
    end
    build_attempts = build_attempts + 1
    local ok, err = pcall(build, callbacks)
    if ok then
        if show_requested then M.show() end
        return
    end
    if build_attempts == 1 then
        print("[FastFoodAP] Connection window waiting for game UI: " .. tostring(err) .. "\n")
    end
    if build_attempts < 30 then
        ExecuteWithDelay(500, attempt_build)
    else
        print("[FastFoodAP] Connection window could not be created: " .. tostring(err) .. "\n")
    end
end

function M.init(opts)
    callbacks = opts or {}
    local toggle = function() M.toggle() end
    local key_ok, key_error = pcall(RegisterKeyBind, Key.F5, function() ExecuteInGameThread(toggle) end)
    if not key_ok then
        print("[FastFoodAP] Could not register F5 for the connection window: " .. tostring(key_error) .. "\n")
    end
    if poll_fn == nil then poll_fn = poll end
    poll_handle = ExecuteWithDelay(30, poll_fn)
    attempt_build()
    return true
end

return M
