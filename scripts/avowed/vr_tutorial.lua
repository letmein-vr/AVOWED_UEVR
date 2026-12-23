--[[
VR tutorial for Avowed: picture pages that explain the VR controls. Port of the Outer Worlds 2 / Cronos vr_tutorial.lua on
libs/tutorial.lua (jbusfield's Atomic Heart lib plus the additions made for those profiles). Lives in scripts/avowed/ (see
physical_melee.lua for why) and is required by main.lua.

Pages: data/tutorial/intro.png + 1.png .. N.png (counted at runtime), icons in data/tutorial/buttons/. They are rendered by
D:\UEVR Dev\Tutorials\Avowed\make_pages.ps1.

  * Startup: shown once real gameplay is reached (see inGameplay) at every start until the player closes it once. After that
    only the gesture opens it. data/tutorial_state.json remembers that and the last page; it is never shipped.
  * Any time: left controller up to the eyes + left TRIGGER opens it, and closes it again on any page. The trigger has to be
    pulled there: one that is already held when the hand passes the eyes does nothing. The detector is libs/gestures
    EYESCRATCH: within 15 cm in front of the headset.
  * Shield: raising the left hand to the face is the shield block (main.lua, 15-80 cm), and pulling the left trigger is the
    game's own block. So with a shield in the left hand one pull at the eyes stays a block, and two quick pulls open the
    tutorial. Closing needs only one.
  * Never while a menu, conversation or cutscene is up, while paused, with the wheel open, the bowstring or a throwable in
    the hand. A refused pull reaches the game as usual.
  * While open every button is kept from the game, and the game is paused (option). Pausing already makes libs/ui.lua lock
    the UI in the world, centred and larger (ui_parameters.json "paused"), so the page gets the pause menu's place; the lib's
    lockView asks for the same, for when the pause option is off.
]]--

local uevrUtils = require('libs/uevr_utils')
local configui = require('libs/configui')
local controllers = require('libs/controllers')
local attachments = require('libs/attachments')
local ui = require('libs/ui')
local tutorial = require('libs/tutorial')
local physicalThrow = require('avowed/physical_throw')
local physicalBow = require('avowed/physical_bow')
local radialWheel = require('avowed/radial_wheel')

local M = {}

local EDGE_PRIORITY = 100002     -- before the tutorial's gesture check (100001) and every other handler
local TRIGGER_THRESHOLD = 128    -- the same as libs/gestures' face detector
local DOUBLE_PULL_S = 0.6
local STARTUP_POLL_S, STARTUP_HOLD_S = 0.5, 3.0
local PLAYER_PAWN = "BPC_AlabamaPlayer_C"
local DEFAULT_PAGE_SIZE = 1200   -- longest side of a page, slate units; the UI is 1080 high

local configWidgets = {
	{ widgetType = "button", id = "tut_show", label = "Show The VR Tutorial", size = {220, 24} },
	{ widgetType = "checkbox", id = "tut_startup", label = "Show It When Gameplay Starts (until closed once)", initialValue = true },
	{ widgetType = "checkbox", id = "tut_gesture", label = "Open It With The Left Trigger At Your Eyes", initialValue = true },
	{ widgetType = "checkbox", id = "tut_pause", label = "Pause The Game While It Is Open", initialValue = true },
	{ widgetType = "slider_int", id = "tut_size", label = "Page Size", speed = 1, range = {800, 1500}, initialValue = DEFAULT_PAGE_SIZE },
	{ widgetType = "button", id = "tut_reset", label = "Show It Again At The Next Start", size = {260, 24} },
	{ widgetType = "text", id = "tut_status", label = "" },
}
function M.getConfigurationWidgets() return configWidgets end

local function enabled(id)
	return configui.getValue(id) ~= false -- nil until the panel exists: the initial value (true)
end

local function logError(text)
	uevr.params.functions.log_error("[vr_tutorial] " .. text)
end

-- ---------------------------------------------------------------------------------------------
-- When the gesture may open it
-- ---------------------------------------------------------------------------------------------
local triggerWasDown, triggerPulled = false, false
uevrUtils.registerOnPreInputGetStateCallback(function(retval, user_index, state)
	if user_index ~= nil and user_index ~= 0 then return end
	local down = state.Gamepad.bLeftTrigger > TRIGGER_THRESHOLD
	triggerPulled = down and not triggerWasDown
	triggerWasDown = down
end, EDGE_PRIORITY)

local shieldInHand = false
attachments.registerAttachmentChangeCallback(function(id, hand, attachment)
	if hand == Handed.Left then
		shieldInHand = attachment ~= nil and string.find(id, "Shield") ~= nil
	end
end)

local lastBlockedReason = nil
local function isBlocked()
	local ok, result = pcall(function()
		if uevrUtils.isInCutscene() then return "cutscene" end
		local world = uevrUtils.get_world()
		if world == nil or Statics:IsGamePaused(world) == true then return "paused" end
		if ui.isViewLocked() then return "menu or conversation" end
		if uevrUtils.executeUEVRCallbacksWithPriorityBooleanResult("is_input_disabled") == true then return "input disabled" end
		if radialWheel.isOpen() then return "wheel" end
		if physicalBow.isDrawing() then return "bowstring" end
		if physicalThrow.isBusy() then return "throwable" end
		if radialWheel.isScreenOpen() then return "screen" end
		return nil
	end)
	if not ok then
		if lastBlockedReason ~= result then logError("isBlocked: " .. tostring(result)) end
		lastBlockedReason = result
		return true
	end
	return result ~= nil
end

local shieldPullAt = nil
-- asked only once the gesture is detected, on every input poll while the trigger is down
local function gestureAllowed()
	if not triggerPulled or not enabled("tut_gesture") or isBlocked() then return false end
	if shieldInHand then
		local now = os.clock()
		local second = shieldPullAt ~= nil and now - shieldPullAt <= DOUBLE_PULL_S
		shieldPullAt = not second and now or nil
		return second
	end
	return true
end

-- ---------------------------------------------------------------------------------------------
-- The tutorial
-- ---------------------------------------------------------------------------------------------
local startupShow = false    -- the one on screen is the automatic one: closing it stops the startup show
local startupPending = false -- not shown in gameplay yet this session
local hostLogged = false

local function pulse(duration, amplitude)
	pcall(uevrUtils.triggerHapticVibration, Handed.Left, 0, duration, 1.0, amplitude)
end

local t = tutorial.new({
	imageSize = DEFAULT_PAGE_SIZE,
	backgroundColor = "#0B0A08D8",
	textColor = "#EFE4C8FF",
	pauseGame = enabled("tut_pause"),
	lockView = true,
	disableControllerMouse = false,
	buttons = { start = "A", next = "A", done = "A", back = "X", close = "B", skip = "B", hideAtStartup = "Y" },
	labels = { close = "Close (or gesture)" },
	openGestureCondition = gestureAllowed,
	gestureCloses = true,
	onOpen = function(self)
		pulse(0.08, 0.6)
		if hostLogged then return end
		hostLogged = true
		pcall(function() uevr.params.functions.log_info("[vr_tutorial] host widget class: " .. self.host:get_class():get_full_name()) end)
	end,
	onClose = function(self, reason)
		if reason == "level_change" then
			-- closed without the player choosing to: the startup tutorial comes back in the next gameplay
			if startupShow then startupPending = true end
			startupShow = false
			return
		end
		pulse(0.04, 0.4)
		if startupShow and (reason == "closed" or reason == "skipped") then self:setCompleted(true) end
		startupShow = false
	end,
})

local function show(page, what)
	local shown = page ~= nil and t:show(page) or page == nil and t:showOnce()
	if not shown then
		logError(string.format("%s failed: %d pages, intro %s, host %s", what, t:getCount(), tostring(t.hasIntro), tostring(t.host ~= nil)))
	end
	return shown
end

-- ---------------------------------------------------------------------------------------------
-- Startup show
-- ---------------------------------------------------------------------------------------------
local function isPlayerPawn(object)
	if uevrUtils.getValid(object) == nil then return false end
	local class = object:get_class()
	while class ~= nil do
		if class:get_fname():to_string() == PLAYER_PAWN then return true end
		class = class:get_super_struct()
	end
	return false
end

local function inGameplay()
	local ok, result = pcall(function()
		return isPlayerPawn(uevr.api:get_local_pawn(0)) and uevrUtils.getMatchState() == "InProgress"
			and controllers.controllerExists(Handed.Left) and controllers.hmdControllerExists() and not isBlocked()
	end)
	return ok and result == true
end

startupPending = not t:isCompleted()
local pollTimer, gameplayFor = 0, 0
local pendingAction = nil -- panel buttons run while UEVR draws its overlay: widgets are made on the next engine tick

local function updateStatus()
	configui.setLabel("tut_status", t:isCompleted() and "Shown at start: no (closed, finished or hidden)" or "Shown at start: yes")
end

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	if pendingAction ~= nil then
		local action = pendingAction
		pendingAction = nil
		startupShow = false
		if action == "show" then
			show(t:getSavedPage() or 1, "panel show")
		else
			t:resetCompleted()
			t:resetSavedPage()
		end
		updateStatus()
	end

	if not startupPending or t:isOpen() then return end
	pollTimer = pollTimer + (tonumber(delta) or 0)
	if pollTimer < STARTUP_POLL_S then return end
	local elapsed = pollTimer
	pollTimer = 0
	if t:isCompleted() then startupPending = false return end
	if not enabled("tut_startup") or not inGameplay() then gameplayFor = 0 return end
	gameplayFor = gameplayFor + elapsed
	if gameplayFor < STARTUP_HOLD_S then return end
	gameplayFor = 0
	startupPending = false
	startupShow = show(nil, "startup show")
end)

uevrUtils.registerPreLevelChangeCallback(function()
	gameplayFor = 0
	shieldInHand, shieldPullAt = false, nil
end)

configui.onUpdate("tut_show", function() pendingAction = "show" end)
configui.onUpdate("tut_reset", function() pendingAction = "reset" end)
configui.onCreateOrUpdate("tut_pause", function(value) t.options.pauseGame = value ~= false end)
configui.onCreateOrUpdate("tut_size", function(value)
	if type(value) == "number" then t.image.maxDim = value end -- used from the next page on
end)

uevrUtils.setTimeout(1000, updateStatus)

return M
