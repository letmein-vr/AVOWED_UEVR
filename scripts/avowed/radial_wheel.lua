--[[
Radial wheel at the left hand for Avowed (the game's own ability / item wheel, method of the Outer Worlds 2 vr_wheel.lua).

Hold the left grip (LB): the wheel opens at the left hand and stays where the hand was. Move the hand (or push the left
stick) to highlight, A selects or opens the next page, letting go of the grip closes the wheel.

Game facts (live, 2026-12-22):
  * The wheel is SBP_AbilityRadial_C : Alabama.AbilityRadial, a new widget for every opening. It lingers for ~10 s after it
    is closed (IsClosed() true, Visibility 1 once the ~0.3 s closing animation is over).
  * While it is open the game hides the player and every equipped weapon (bHidden; controller RadialUIState). Only the
    game's own closing shows them again: an item picked, or a tap of LB (Action_UI_CompanionAbilityRadial_Close). The
    widget's Close() does not, the weapons stayed gone. So letting go of the grip sends that tap.
  * LB = Action_PlayerAbilityRadial with a HoldOrTap trigger: it opens as soon as a tap ends, but only after 0.25 s of a
    hold. So the game gets a short tap at the press and nothing more while the grip is held.
  * The wheel's list takes the left stick itself (highlight, sounds, pages stay the game's own).
  * Layout, slate units (1080 high): wheel 900 x 0.9, its glow (FuzzyBg) 900, companions up to 520 left / right and
    440 up. HorizontalBox_1 = the two dark see-through images behind it all, Overlay_Inputs = the button prompts.
The picture goes to the hand through the UEVR backend's UI_Panels: the rectangle is cut out of the flat UI and drawn as a
quad layer. Anything that crosses the rectangle's edge would keep it on the flat UI, and it must fit an atlas 1024 px high.
]]--

local uevrUtils = require('libs/uevr_utils')
local configui = require('libs/configui')

local vr = uevr.params.vr
local M = {}

local INPUT_PRIORITY = 8         -- after the inventory gesture (10), which may take the grip press; ahead of main.lua (5)
local WHEEL_CLASS = "Class /Script/Alabama.AbilityRadial"
local HUD_CLASS = "WidgetBlueprintGeneratedClass /Game/UI/Screens/PlayerHUD/WBP_InGameHUDWindow.WBP_InGameHUDWindow_C"
local OVERLAY_CLASS = "WidgetBlueprintGeneratedClass /Game/UI/Screens/Overlay/BPW_Window_Overlay.BPW_Window_Overlay_C"
local BACKGROUND, PROMPTS = "HorizontalBox_1", "Overlay_Inputs"
local PANEL_W, PANEL_H = 1090, 930 -- slate units around the screen's centre
local ATLAS_MAX_PX = 1000
local TAP_S = 0.06
local CLOSE_RETRY_S, CLOSE_TRIES = 0.35, 3
local OPEN_WAIT_S = 0.45         -- no wheel this long after the tap: the grip is for something else, the game gets it
local STICK_OVER = 0.35
local COLLAPSED, HIDDEN = 1, 2

local settings = {
	enabled = true, handPick = true, size = 34, move = 2.0,
	forward = 4, right = 0, up = 6, haptics = true, debug = false,
}

local configWidgets = {
	{ widgetType = "checkbox", id = "rw_enabled", label = "Wheel At The Left Hand (hold left grip)", initialValue = settings.enabled },
	{ widgetType = "checkbox", id = "rw_hand_pick", label = "Highlight By Moving The Left Hand", initialValue = settings.handPick },
	{ widgetType = "slider_float", id = "rw_move", label = "Hand Movement To Highlight (cm)", speed = 0.05, range = {0.5, 10}, initialValue = settings.move },
	{ widgetType = "slider_float", id = "rw_size", label = "Wheel Size (cm)", speed = 0.5, range = {10, 80}, initialValue = settings.size },
	{ widgetType = "slider_float", id = "rw_forward", label = "Wheel Forward Of The Hand (cm)", speed = 0.5, range = {-30, 40}, initialValue = settings.forward },
	{ widgetType = "slider_float", id = "rw_right", label = "Wheel Right Of The Hand (cm)", speed = 0.5, range = {-30, 30}, initialValue = settings.right },
	{ widgetType = "slider_float", id = "rw_up", label = "Wheel Above The Hand (cm)", speed = 0.5, range = {-30, 40}, initialValue = settings.up },
	{ widgetType = "checkbox", id = "rw_haptics", label = "Wheel Haptics", initialValue = settings.haptics },
	{ widgetType = "checkbox", id = "rw_debug", label = "Wheel Debug Log", initialValue = settings.debug },
}
function M.getConfigurationWidgets() return configWidgets end

for id, key in pairs({ rw_enabled = "enabled", rw_hand_pick = "handPick", rw_haptics = "haptics", rw_debug = "debug" }) do
	configui.onCreateOrUpdate(id, function(value) if value ~= nil then settings[key] = value == true end end)
end
for id, key in pairs({ rw_move = "move", rw_size = "size", rw_forward = "forward", rw_right = "right", rw_up = "up" }) do
	configui.onCreateOrUpdate(id, function(value) if type(value) == "number" then settings[key] = value end end)
end

local function log(text)
	if settings.debug then uevr.params.functions.log_info("[radial_wheel] " .. text) end
end
local lastError = nil
local function guard(name, func, ...)
	local ok, result = pcall(func, ...)
	if ok then return result, true end
	local text = name .. ": " .. tostring(result)
	if text ~= lastError then
		lastError = text
		uevr.params.functions.log_error("[radial_wheel] " .. text)
	end
	return nil, false
end

local function pulse(duration, amplitude)
	if settings.haptics then pcall(function() vr.trigger_haptic_vibration(0, duration, 1.0, amplitude, vr.get_left_joystick_source()) end) end
end

-- ---------------------------------------------------------------------------------------------
-- The left hand since the opening, stage space (metres; x right, y up, -z forward)
-- ---------------------------------------------------------------------------------------------
local vec3, quat = nil, nil
local anchor = nil

local function pose(index)
	vec3 = vec3 or Vector3f.new(0, 0, 0)
	quat = quat or Quaternionf.new(0, 0, 0, 0)
	vr.get_pose(index, vec3, quat)
	return vec3.X, vec3.Y, vec3.Z, quat
end

local function takeAnchor()
	anchor = nil
	local x, y, z = pose(vr.get_left_controller_index())
	local _, _, _, q = pose(vr.get_hmd_index())
	-- the headset's forward, flattened; right = forward x up
	local fx, fz = -2 * (q.X * q.Z + q.W * q.Y), -(1 - 2 * (q.X * q.X + q.Y * q.Y))
	local len = math.sqrt(fx * fx + fz * fz)
	if len < 1e-4 then fx, fz, len = 0, -1, 1 end
	anchor = { x = x, y = y, z = z, rx = -fz / len, rz = fx / len }
end

-- cm to the right, cm up
local function handOffset()
	if anchor == nil then return nil end
	local x, y, z = pose(vr.get_left_controller_index())
	return ((x - anchor.x) * anchor.rx + (z - anchor.z) * anchor.rz) * 100, (y - anchor.y) * 100
end

-- ---------------------------------------------------------------------------------------------
-- The game's wheel
-- ---------------------------------------------------------------------------------------------
local wheel = nil           -- the open widget
local wheelAddress = nil
local parts = nil           -- its background and prompts

-- every tick: UObjectHook's list per class. slow = a walk over all objects, for a widget the hook has missed
local wheelClass = nil
local function findOpenWheel(slow)
	wheelClass = wheelClass or uevrUtils.get_class(WHEEL_CLASS)
	if wheelClass == nil then return nil end
	local list = slow and uevrUtils.find_all_instances(WHEEL_CLASS, false) or UEVR_UObjectHook.get_objects_by_class(wheelClass, false)
	for _, w in ipairs(list or {}) do
		if uevrUtils.getValid(w) ~= nil and w:IsClosed() ~= true and w:GetVisibility() ~= COLLAPSED and w.WidgetTree ~= nil then return w end
	end
	return nil
end

-- a menu, dialog or conversation is up: there the grip is a menu button (previous tab)
local screenClass = nil
local ALWAYS_THERE = { SBP_SystemOverlay_C = true, WBP_InGameHUDWindow_C = true, BPW_Window_Overlay_C = true, WBP_InteractPrompt_Generic_C = true,
	SBP_HUDElements_C = true, WBP_HUDItemTracker_C = true }
local function isScreenOpen()
	if uevrUtils.isGamePaused() == true then return true end
	screenClass = screenClass or uevrUtils.get_class("Class /Script/UiSystem.ScreenWidget")
	if screenClass == nil then return false end
	for _, w in ipairs(UEVR_UObjectHook.get_objects_by_class(screenClass, false) or {}) do
		if uevrUtils.getValid(w) ~= nil and w:IsClosed() ~= true and w:GetVisibility() ~= COLLAPSED and w:GetVisibility() ~= HIDDEN then
			local name = w:get_class():get_fname():to_string()
			if not ALWAYS_THERE[name] then
				log("a screen is open: " .. name)
				return true
			end
		end
	end
	return false
end

M.isScreenOpen = isScreenOpen

local function findParts(root)
	local found, wanted = {}, { [BACKGROUND] = true, [PROMPTS] = true }
	local function walk(widget, depth)
		if widget == nil then return end
		local name = widget:get_fname():to_string()
		if wanted[name] then found[name] = widget return end
		if depth >= 6 or widget.Slots == nil then return end
		for _, slot in ipairs(widget.Slots) do
			if slot ~= nil then walk(slot.Content, depth + 1) end
		end
	end
	walk(root.WidgetTree.RootWidget, 0)
	log(string.format("wheel parts: background %s, prompts %s", tostring(found[BACKGROUND] ~= nil), tostring(found[PROMPTS] ~= nil)))
	return found
end

local function hideParts()
	for _, widget in pairs(parts or {}) do
		if widget:GetVisibility() ~= HIDDEN then widget:SetVisibility(HIDDEN) end
	end
end

-- What would cross the panel's edge while the wheel is open: the HUD, and the quest tracker, which is not part of it but of
-- the overlay window (several objectives kept the wheel on the flat UI, found live 2026-12-29 by hiding one after the other)
local roots = {}                -- class name -> the window on screen
local hiddenWidgets = {}        -- { widget, visibility }
local function findRoot(className, search)
	if uevrUtils.getValid(roots[className]) ~= nil then return roots[className] end
	roots[className] = nil
	if not search then return nil end
	-- true = not from the library's cache: every level / save load frees these classes and loads them at a new address
	local class = uevrUtils.get_class(className, true)
	local list = class ~= nil and UEVR_UObjectHook.get_objects_by_class(class, false) or {}
	local root = list[1] or (uevrUtils.find_all_instances(className, false) or {})[1]
	if uevrUtils.getValid(root) == nil then log("not found: " .. className) return nil end
	roots[className] = root
	return root
end
local function hideWidget(widget)
	if uevrUtils.getValid(widget) == nil then return end
	local visibility = widget:GetVisibility()
	if visibility == HIDDEN or visibility == COLLAPSED then return end
	local address, entry = widget:get_address(), nil
	for _, h in ipairs(hiddenWidgets) do if h.address == address then entry = h end end
	if entry == nil then
		entry = { widget = widget, address = address }
		table.insert(hiddenWidgets, entry)
	end
	entry.visibility = visibility
	widget:SetVisibility(HIDDEN)
end
-- at the grip press (search) and every tick of the open wheel: the game may show them again meanwhile
local function hideHud(search)
	hideWidget(findRoot(HUD_CLASS, search))
	local overlay = findRoot(OVERLAY_CLASS, search)
	if overlay ~= nil then hideWidget(overlay.WBP_QuestTracker) end
end
local function showHud()
	local list = hiddenWidgets
	hiddenWidgets = {}
	for _, h in ipairs(list) do
		-- only when it is still our HIDDEN: the game may have collapsed it itself
		if uevrUtils.getValid(h.widget) ~= nil and h.widget:GetVisibility() == HIDDEN then h.widget:SetVisibility(h.visibility) end
	end
end

-- ---------------------------------------------------------------------------------------------
-- The panel at the hand
-- ---------------------------------------------------------------------------------------------
local rect, renderScale = nil, 1
local latch = 0

local function computeLayout()
	rect, renderScale = nil, 1
	local world = uevrUtils.get_world()
	local viewport, scale = WidgetLayoutLibrary:GetViewportSize(world), WidgetLayoutLibrary:GetViewportScale(world)
	if viewport == nil or scale == nil or scale <= 0 or viewport.X <= 0 or viewport.Y <= 0 then return end
	local w, h = viewport.X, viewport.Y
	pcall(function()
		local uw, uh = vr.get_ui_width(), vr.get_ui_height()
		if uw ~= nil and uh ~= nil and uw > 0 and uh > 0 then w, h = uw, uh end
	end)
	local px = scale * h / viewport.Y
	renderScale = math.min(1, ATLAS_MAX_PX / (PANEL_H * px))
	local pw, ph = PANEL_W * px * renderScale, PANEL_H * px * renderScale
	rect = { x = 0.5 - pw / w / 2, y = 0.5 - ph / h / 2, w = pw / w, h = ph / h }
end

local function placePanel()
	if rect == nil then return end
	vr.set_mod_value("UI_Panels", string.format("1;%.5f,%.5f,%.5f,%.5f,3,0,%.1f,%.1f,%.1f,0,0,0,%.1f,1,%d",
		rect.x, rect.y, rect.w, rect.h, settings.forward, settings.right, settings.up, settings.size * PANEL_W / PANEL_H, latch))
end

-- ---------------------------------------------------------------------------------------------
-- Opening and closing
-- ---------------------------------------------------------------------------------------------
local gripHeld, tapUntil, passGrip = false, 0, false
local wantPrepare, prepared, preparedAt = false, false, 0
local searched = false           -- the slow search was made for this grip press
local closeOnRelease = false     -- this opening came from the held grip
local reopen = false             -- pressed while the last wheel was still fading out
local lastDir, lastIndex = nil, nil
local selecting = false          -- the wheel is open and takes the stick
function M.isOpen() return prepared or wheel ~= nil end
local closeTapUntil, closeAskedAt, closeTries = 0, nil, 0

-- at the grip press, before the game draws the wheel: hand position, panel and HUD
local function prepare()
	prepared, preparedAt, searched = true, os.clock(), false
	latch = latch % 1000000 + 1
	lastDir = nil
	guard("takeAnchor", takeAnchor)
	guard("computeLayout", computeLayout)
	guard("hideHud", hideHud, true)
	guard("placePanel", placePanel)
end

local function finish(why)
	if not prepared and wheel == nil then return end
	log("done: " .. why)
	closeTapUntil, closeAskedAt, closeTries = 0, nil, 0
	prepared, wheel, wheelAddress, parts, anchor, lastDir, lastIndex, selecting, closeOnRelease = false, nil, nil, nil, nil, nil, nil, false, false
	pcall(function() vr.set_mod_value("UI_Panels", "0") end)
	guard("showHud", showHud)
	if reopen and gripHeld then
		tapUntil, wantPrepare = os.clock() + TAP_S, true
	end
	reopen = false
end

local function takeWheel(w)
	closeOnRelease = prepared -- opened with the grip, not some other way
	if not prepared then prepare() end
	wheel, wheelAddress = w, w:get_address()
	parts = guard("findParts", findParts, w)
	guard("hideParts", hideParts)
	w:SetRenderScale(uevrUtils.vector2D(renderScale, renderScale))
	lastIndex = w.CurrentHighlightedListEntry
	pulse(0.03, 0.4)
	log(string.format("wheel open %.0f ms after the grip, scale %.3f, panel %s", (os.clock() - preparedAt) * 1000, renderScale,
		rect ~= nil and string.format("%.3f %.3f %.3f %.3f", rect.x, rect.y, rect.w, rect.h) or "none"))
end

uevrUtils.registerPreEngineTickCallback(function()
	if not settings.enabled then
		if prepared or wheel ~= nil then finish("switched off") end
		return
	end
	if wantPrepare then
		wantPrepare = false
		if wheel == nil then
			if uevrUtils.getValid(pawn) ~= nil and guard("isScreenOpen", isScreenOpen) ~= true then prepare() else passGrip = gripHeld end
		end
	end
	if wheel == nil then
		local w = guard("findOpenWheel", findOpenWheel)
		if w == nil and prepared and not searched and os.clock() - preparedAt > 0.25 then
			searched = true
			w = guard("findOpenWheel", findOpenWheel, true)
			if w ~= nil then log("the wheel was only found by the slow search") end
		end
		if w ~= nil then
			guard("takeWheel", takeWheel, w)
		elseif prepared then
			if os.clock() - preparedAt > OPEN_WAIT_S then
				passGrip = gripHeld
				finish("no wheel came")
			else
				guard("placePanel", placePanel)
			end
		end
		return
	end

	local _, ok = guard("wheel", function()
		if uevrUtils.getValid(wheel) == nil or wheel:GetVisibility() == COLLAPSED then finish("closed") return end
		local closed = wheel:IsClosed() == true
		selecting = not closed and closeAskedAt == nil
		local now = os.clock()
		if closed then
			closeTapUntil = 0
		elseif closeAskedAt == nil and closeOnRelease and not gripHeld or closeAskedAt ~= nil and now - closeAskedAt > CLOSE_RETRY_S then
			selecting = false
			if closeTries < CLOSE_TRIES then
				closeTries = closeTries + 1
				closeAskedAt, closeTapUntil = now, now + TAP_S
				log("grip let go: closing, try " .. closeTries)
			elseif closeTries == CLOSE_TRIES then
				closeTries = closeTries + 1
				uevr.params.functions.log_error("[radial_wheel] the game did not close the wheel")
			end
		end
		hideParts()
		hideHud(false)
		placePanel()
		local index = wheel.CurrentHighlightedListEntry
		if index ~= lastIndex then
			if index ~= nil and index >= 0 then pulse(0.02, 0.35) end
			lastIndex = index
		end
	end)
	if not ok then finish("error") end
end)

uevrUtils.registerOnPreInputGetStateCallback(function(retval, user_index, state)
	if not settings.enabled then return end
	local down = uevrUtils.isButtonPressed(state, XINPUT_GAMEPAD_LEFT_SHOULDER)
	local now = os.clock()
	if down and not gripHeld then
		passGrip = false
		tapUntil = now + TAP_S
		if wheel == nil then wantPrepare = true else reopen = not selecting end
	end
	gripHeld = down
	-- the game sees a tap; a wheel that is already open sees nothing, it is closed by its own function
	if down and not passGrip and (now >= tapUntil or wheel ~= nil) then uevrUtils.unpressButton(state, XINPUT_GAMEPAD_LEFT_SHOULDER) end

	if now < closeTapUntil then uevrUtils.pressButton(state, XINPUT_GAMEPAD_LEFT_SHOULDER) end

	if selecting and settings.handPick then
		local sx, sy = state.Gamepad.sThumbLX / 32767, state.Gamepad.sThumbLY / 32767
		if sx * sx + sy * sy >= STICK_OVER * STICK_OVER then
			lastDir = nil
		else
			local ok, right, up = pcall(handOffset)
			if ok and right ~= nil then
				local distance = math.sqrt(right * right + up * up)
				if distance >= settings.move then lastDir = { right / distance, up / distance } end
			end
			if lastDir ~= nil then
				state.Gamepad.sThumbLX = math.floor(lastDir[1] * 32767 + 0.5)
				state.Gamepad.sThumbLY = math.floor(lastDir[2] * 32767 + 0.5)
			end
		end
	end
end, INPUT_PRIORITY)

uevrUtils.registerPreLevelChangeCallback(function()
	finish("level change")
	roots, hiddenWidgets = {}, {} -- they belong to the old world
end)

uevr.params.sdk.callbacks.on_script_reset(function()
	pcall(finish, "script reset")
end)

return M
