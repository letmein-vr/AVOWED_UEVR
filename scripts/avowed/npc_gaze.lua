--[[
NPCs look at the headset in conversations, and the player's own character is never filmed.

A conversation is filmed by fixed stage cameras (AlabamaStageCameraActor) that stand somewhere in front of the player's
character, and the NPC looks at the character's head. On a flat screen that is an ordinary film shot; in VR the NPC
looks past the player's shoulder (measured: 87 cm, 14 degrees).

The conversation characters (CharacterVisualProxy) have a second, scripted look target that wins over the game's own:
SetScriptedHeadTrackingTarget(actor), nil to clear. The game keeps its own target up to date underneath it. So an
invisible actor is kept at the headset, and an NPC gets it as scripted target exactly while the game has that NPC
looking at the player. One looking at a companion keeps doing so, one with a scripted target of the game's is left
alone, and head and eyes keep the game's own smoothing and limits.

Full characters (AlabamaBaseCharacter: companions, some quest givers) have the same scripted target, but no function to
set it. There it is written the way the function does it, for the head and for the eyes.

Shots with the player's character in front of the camera are left alone: there the NPC should face the character.

(Moving a socket on the player's mesh does not work: the game keeps a copy of all socket positions per mesh.)

Mostly while the answers are on the screen the game cuts to a camera that films the player's character. Marking those
cameras as not usable then (UseDuringPlayerResponses) does not stop it, so for the length of the conversation they
stand where the last camera on the others stands: the game may cut to them, and nothing changes in view.

Lives in scripts/avowed/ and is required by main.lua (UEVR runs every .lua in the scripts root by itself).
]]--

local uevrUtils = require('libs/uevr_utils')
local configui = require('libs/configui')

local M = {}

local STAGE_CAMERA = "AlabamaStageCameraActor"
local HEAD_SOCKET = "head_TargetSocket"
local IN_SHOT = 0.3 -- cosine: the character's head within ~72 degrees of the camera's direction counts as filmed
local AT_CHARACTER = 40 -- cm: a camera this close to the character's head stands in for their eyes and films others
local EYE_AGE = 3 -- ticks an eye position stays good; the eyes are not rendered in the same tick in AFW

-- Offsets in the TrackingRegionController struct. The look targets are weak pointers (object index, serial number)
-- without a name in the reflection data. Clearing the scripted one only switches off its flag; the old pointer stays.
local HEAD_TRACKING, EYE_TRACKING = 1128, 1648
local GAME_TARGET, SCRIPTED_TARGET, SCRIPTED_ACTIVE = 0x78, 0xF8, 0x110 -- in both of them
local OBJECT_INDEX = 0xC -- in every object

local DEBUG = false -- true: log every shot, moved camera and NPC that is turned (errors are always logged)

local enabled = true
local stayOnNpc = true

local configWidgets = {
	{ widgetType = "checkbox", id = "ng_enabled", label = "NPCs Look At You In Conversations", initialValue = true },
	{ widgetType = "checkbox", id = "ng_stay_on_npc", label = "Never Show Your Own Character In Conversations", initialValue = true },
}

function M.getConfigurationWidgets()
	return configWidgets
end

configui.onCreateOrUpdate("ng_enabled", function(value) enabled = value ~= false end)

configui.onCreateOrUpdate("ng_stay_on_npc", function(value) stayOnNpc = value ~= false end)

local tick = 0
local eyes = {} -- view index -> { x, y, z, tick }: last rendered eye position
local inConversation = false
local target = nil -- the invisible actor at the headset
local targetSerial = nil -- of its weak pointers
local looking = {} -- NPCs that have it as scripted target
local shots = nil -- { stage, own = { { camera, location, rotation, name }, ... }, others = { camera, ... }, spot = camera }
local controllerOffsets = {} -- class name -> offset of TrackingRegionController, false without one
local lastError, lastShot, reportAt = nil, nil, nil
local missing = false -- logged that there is no conversation

local function logAlways(text) uevr.params.functions.log_info("[npc_gaze] " .. text) end

local function log(text)
	if DEBUG then logAlways(text) end
end

local function name(object) return object:get_fname():to_string() end

local function controllerOffset(npc)
	local class = npc:get_class()
	local key = name(class)
	if controllerOffsets[key] == nil then
		local property = class:find_property("TrackingRegionController")
		controllerOffsets[key] = property ~= nil and property:get_offset() or false
	end
	return controllerOffsets[key]
end

local function gameTarget(npc, region)
	return npc:read_dword(controllerOffset(npc) + region + GAME_TARGET)
end

local function scriptedTarget(npc)
	local head = controllerOffset(npc) + HEAD_TRACKING
	if npc:read_byte(head + SCRIPTED_ACTIVE) == 0 then return nil end
	return npc:read_dword(head + SCRIPTED_TARGET)
end

-- a hit result holds a weak pointer to the actor that was hit, and the engine makes one for any actor
local function findSerial(actor)
	local zero = uevrUtils.vector(0, 0, 0)
	local hit = Statics:MakeHitResult(false, false, 0, 0, zero, zero, zero, zero, nil, actor, nil, "None", "None", 0, 0, 0, zero, zero)
	local handle = hit:get_struct():find_property("HitObjectHandle"):get_offset()
	local index, serial = hit:read_dword(handle), hit:read_dword(handle + 4)
	if index ~= actor:read_dword(OBJECT_INDEX) or serial == 0 then error("no weak pointer to the target actor") end
	return serial
end

local function lookAtTarget(npc)
	if npc.SetScriptedHeadTrackingTarget ~= nil then
		npc:SetScriptedHeadTrackingTarget(target)
		return
	end
	if targetSerial == nil then targetSerial = findSerial(target) end
	for _, region in ipairs({ HEAD_TRACKING, EYE_TRACKING }) do
		local at = controllerOffset(npc) + region
		npc:write_dword(at + SCRIPTED_TARGET, target:read_dword(OBJECT_INDEX))
		npc:write_dword(at + SCRIPTED_TARGET + 4, targetSerial)
		npc:write_byte(at + SCRIPTED_ACTIVE, 1)
	end
end

local function clearTarget(npc)
	if npc.SetScriptedHeadTrackingTarget ~= nil then
		npc:SetScriptedHeadTrackingTarget(nil)
		return
	end
	for _, region in ipairs({ HEAD_TRACKING, EYE_TRACKING }) do
		npc:write_byte(controllerOffset(npc) + region + SCRIPTED_ACTIVE, 0)
	end
end

local function letGo()
	local index = uevrUtils.getValid(target) ~= nil and target:read_dword(OBJECT_INDEX) or nil
	for _, npc in ipairs(looking) do
		if uevrUtils.getValid(npc) ~= nil and index ~= nil and scriptedTarget(npc) == index then
			clearTarget(npc)
			log(name(npc) .. " let go")
		end
	end
	looking = {}
end

local function restoreCameras()
	if shots == nil then return end
	for _, own in ipairs(shots.own) do
		if uevrUtils.getValid(own[1]) ~= nil then own[1]:K2_SetActorLocationAndRotation(own[2], own[3], false, reusable_hit_result, true) end
	end
	shots = nil
end

local function stop()
	if not inConversation then return end
	inConversation, lastShot, reportAt = false, nil, nil
	restoreCameras()
	letGo()
	if uevrUtils.getValid(target) ~= nil then uevrUtils.destroy_actor(target) end
	target = nil
end

local function stageCameraManager(pawn)
	local controller = pawn.Controller
	local manager = controller ~= nil and controller.PlayerCameraManager or nil
	local viewTarget = manager ~= nil and manager.ViewTarget.Target or nil
	if viewTarget == nil or viewTarget:get_class():get_fname():to_string() ~= STAGE_CAMERA then return nil end
	return manager, viewTarget
end

-- true with the character's head in front of the camera: a shot of the player, not of who is talking to them
local function isCharacterFilmed(mesh, camera, rotation)
	local head = mesh:GetSocketLocation(uevrUtils.fname_from_string(HEAD_SOCKET))
	local forward = kismet_math_library:GetForwardVector(rotation)
	local x, y, z = head.X - camera.X, head.Y - camera.Y, head.Z - camera.Z
	local length = math.sqrt(x * x + y * y + z * z)
	if length < AT_CHARACTER then return false end
	return (x * forward.X + y * forward.Y + z * forward.Z) / length > IN_SHOT
end

-- middle of the eyes rendered last; the camera itself until there is one
local function headset(camera)
	local x, y, z, count = 0, 0, 0, 0
	for _, eye in pairs(eyes) do
		if tick - eye[4] <= EYE_AGE then x, y, z, count = x + eye[1], y + eye[2], z + eye[3], count + 1 end
	end
	if count == 0 then return camera.X, camera.Y, camera.Z, 0 end
	return x / count, y / count, z / count, count
end

local function updateNpc(npc, playerIndex, targetIndex)
	local scripted = scriptedTarget(npc)
	local atPlayer = gameTarget(npc, HEAD_TRACKING) == playerIndex and gameTarget(npc, EYE_TRACKING) == playerIndex
	if atPlayer and scripted == nil then
		lookAtTarget(npc)
		table.insert(looking, npc)
		log(name(npc) .. " looks at the headset")
	elseif not atPlayer and scripted == targetIndex then
		clearTarget(npc)
		log(name(npc) .. " looks at someone else")
	end
end

-- which cameras of the stage film the player's character, and where those stand
local function findShots(stage, mesh)
	local found = { stage = name(stage), own = {}, others = {}, spot = nil }
	for _, camera in pairs(stage.CameraHandlers or {}) do
		local location, rotation = camera:K2_GetActorLocation(), camera:K2_GetActorRotation()
		if isCharacterFilmed(mesh, location, rotation) then
			table.insert(found.own, { camera, location, rotation, name(camera) })
		else
			table.insert(found.others, camera)
		end
	end
	log(string.format("%s: %d cameras on the player's character, %d on others", found.stage, #found.own, #found.others))
	return found
end

-- the camera that looks most directly at the first other speaker, for a conversation that starts on the player
local function bestOther(conversation, pawn)
	local best, bestDot = nil, 0
	for _, speaker in pairs(conversation.LifetimeSpeakerActors or {}) do
		if speaker:read_dword(OBJECT_INDEX) ~= pawn:read_dword(OBJECT_INDEX) then
			local at = speaker:K2_GetActorLocation()
			for _, camera in ipairs(shots.others) do
				local from, forward = camera:K2_GetActorLocation(), kismet_math_library:GetForwardVector(camera:K2_GetActorRotation())
				local x, y = at.X - from.X, at.Y - from.Y
				local dot = (x * forward.X + y * forward.Y) / math.max(1, math.sqrt(x * x + y * y))
				if dot > bestDot then best, bestDot = camera, dot end
			end
			if best ~= nil then return best end
		end
	end
	return nil
end

local function hideOwnCharacter(conversation, stageCamera, pawn, mesh)
	local stage = conversation.Stage
	if stage == nil then return end
	if shots ~= nil and shots.stage ~= name(stage) then restoreCameras() end
	if shots == nil then shots = findShots(stage, mesh) end

	local current, own = name(stageCamera), nil
	for _, camera in ipairs(shots.own) do
		if camera[4] == current then own = camera end
	end
	local spot = shots.spot
	if own == nil then spot = stageCamera elseif spot == nil then spot = bestOther(conversation, pawn) end
	if uevrUtils.getValid(spot) == nil then return end

	local location, rotation = spot:K2_GetActorLocation(), spot:K2_GetActorRotation()
	if shots.spot == nil or name(shots.spot) ~= name(spot) then
		shots.spot = spot
		for _, camera in ipairs(shots.own) do camera[1]:K2_SetActorLocationAndRotation(location, rotation, false, reusable_hit_result, true) end
		log(#shots.own .. " cameras moved to " .. name(spot))
	elseif own ~= nil then
		local at = own[1]:K2_GetActorLocation()
		if math.abs(at.X - location.X) + math.abs(at.Y - location.Y) + math.abs(at.Z - location.Z) > 1 then
			own[1]:K2_SetActorLocationAndRotation(location, rotation, false, reusable_hit_result, true)
			if not shots.fought then log("the game put " .. current .. " back; moved again") end
			shots.fought = true
		end
	end
end

local function update()
	local pawn = uevr.api:get_local_pawn(0)
	if not (enabled or stayOnNpc) or uevrUtils.getValid(pawn) == nil then stop() return end
	local manager, stageCamera = stageCameraManager(pawn)
	local mesh = manager ~= nil and uevrUtils.getValid(pawn.Mesh) or nil
	if mesh == nil then stop() return end
	inConversation = true

	local conversation = pawn.ReservingConversationInstance
	if conversation == nil then
		if not missing then log("the player's character is in no conversation") end
		missing = true
		return
	end
	missing = false
	if stayOnNpc then
		hideOwnCharacter(conversation, stageCamera, pawn, mesh)
	else
		restoreCameras()
	end

	local camera = manager:GetCameraLocation()
	local filmed = isCharacterFilmed(mesh, camera, manager:GetCameraRotation())
	local shot = name(stageCamera) .. (filmed and " films the player's character" or " films someone else")
	if shot ~= lastShot then
		lastShot, reportAt = shot, os.clock() + 1
		log(shot)
	end
	if filmed or not enabled then letGo() return end

	if uevrUtils.getValid(target) == nil then
		target = uevrUtils.spawn_actor_of_class("Class /Script/Engine.CameraActor", nil, 1, nil) -- a movable root, nothing to see
		if target == nil then error("no target actor") end
		targetSerial = nil
	end
	local x, y, z, count = headset(camera)
	target:K2_SetActorLocation(uevrUtils.vector(x, y, z), false, reusable_hit_result, true)

	local playerIndex, targetIndex = pawn:read_dword(OBJECT_INDEX), target:read_dword(OBJECT_INDEX)
	for _, speaker in pairs(conversation.LifetimeSpeakerActors or {}) do
		if speaker:read_dword(OBJECT_INDEX) ~= playerIndex and controllerOffset(speaker) then
			updateNpc(speaker, playerIndex, targetIndex)
		end
	end

	if reportAt ~= nil and os.clock() > reportAt then
		reportAt = nil
		local at = target:K2_GetActorLocation()
		log(string.format("%d eye positions, headset (%.0f, %.0f, %.0f), camera (%.0f, %.0f, %.0f), target actor (%.0f, %.0f, %.0f)",
			count, x, y, z, camera.X, camera.Y, camera.Z, at.X, at.Y, at.Z))
	end
end

uevr.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
	tick = tick + 1
	local ok, err = pcall(update)
	if not ok and err ~= lastError then
		lastError = err
		logAlways("ERROR " .. tostring(err))
	end
end)

uevr.sdk.callbacks.on_post_calculate_stereo_view_offset(function(device, view_index, world_to_meters, position, rotation, is_double)
	if inConversation then eyes[view_index] = { position.x, position.y, position.z, tick } end
end)

uevrUtils.registerPreLevelChangeCallback(function()
	pcall(stop)
	inConversation, target, looking, eyes, shots = false, nil, {}, {}, nil
end)

uevr.params.sdk.callbacks.on_script_reset(function()
	pcall(stop)
end)

return M
