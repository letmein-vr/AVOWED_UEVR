--[[
Physical throwables for Avowed (grenades etc.): hold right grip = the throwable is in the VR right hand, in the game's
own hand pose; swing and release = it flies from the hand. A release without a swing keeps the game's aimed throw, and
B still cancels. Works in Hands and IK Arms mode. The swing half follows the Borderlands 4 profile (bl4_vr_throw.lua).
Lives in scripts/avowed/ (see physical_melee.lua for why) and is required by main.lua.

Game facts (recorded live 2026-12-22, GA_Throwable):
  * While the button is held, the real projectile (BPA_Projectile_*_C < AlabamaProjectileBase) already exists. Its root
    (ProjectileCollision) stays where it was spawned; only its ProjectileVisualRoot is attached, with a zero relative
    transform, to the first person mesh at r_weapon_NSKSocket, whose bone is a direct child of r_hand_JNT.
  * The release plays AM_Uni_Consumable_Throw_Release (RateScale 1.3); its BP_AN_LaunchProjectile notify launches
    0.15-0.3 s after the button. The root starts at the camera at 4500 cm/s along the aim, and the visual goes back on
    the root, where its offset from the hand is interpolated away (ShiftedVisualsInterpSpeed).
  * B: the visual is detached and the projectile actor destroyed, never launched.

Hand pose: the game keeps animating its hidden first person arms while the throwable is held, so the parent-space
transforms of every bone below r_hand_JNT are copied onto the VR hand. r_weapon_NSK is one of them, so the throwable
gets the game's offset and rotation in the hand too, for any throwable. The bones get their previous local transforms
back afterwards.
]]--

local uevrUtils = require('libs/uevr_utils')
local controllers = require('libs/controllers')
local configui = require('libs/configui')
local hands = require('libs/hands')
local attachments = require('libs/attachments')
local ikArms = require('avowed/ik_arms')

local M = {}

local HAND_BONE = "r_hand_JNT"
local GRIP_SOCKET = "r_weapon_NSKSocket"
local VISUAL_ROOT_NAME = "ProjectileVisualRoot"
local RELEASE_MONTAGE = "AnimMontage /Game/Art/ANIM/Character/Player/Uni/AM_Uni_Consumable_Throw_Release.AM_Uni_Consumable_Throw_Release"
local ARC_PATH = "/Game/GameplayAbilitySystem/Abilities/Consumables/Throwables/RTCL_ProjectileArc.RTCL_ProjectileArc_C"
local ARC_PARTS = { -- the templates of everything the aiming arc draws
	"SplineMeshComponent " .. ARC_PATH .. ".NODE_AddSplineMeshComponent-0",
	"StaticMeshComponent " .. ARC_PATH .. ".Cylinder_GEN_VARIABLE",
	"StaticMeshComponent " .. ARC_PATH .. ".Impact_Sphere_GEN_VARIABLE",
	"StaticMeshComponent " .. ARC_PATH .. ".Ring_GEN_VARIABLE",
	"DecalComponent " .. ARC_PATH .. ".Decal_GEN_VARIABLE",
	"DecalComponent " .. ARC_PATH .. ".DecalTrim_GEN_VARIABLE",
}
local ARC_CHECK_S = 0.4          -- this long into a hold, look once for arc parts that still draw
local PARENT_BONE_SPACE = 3      -- ERelativeTransformSpace RTS_ParentBoneSpace

local INPUT_PRIORITY = 10        -- ahead of main.lua's input callback (5)
local POSE_TICK_PRIORITY = -500  -- after ik.lua's solve (0), before the weapon proxies (-1000)
local SAMPLE_WINDOW_S = 0.06     -- hand velocity = motion over this window
local PEAK_WINDOW_S = 0.12       -- the fastest windowed velocity this long before the release counts
local LAUNCH_WAIT_S = 1.5        -- a swing waits this long for its projectile to launch
local FIND_AFTER_RELEASE_S = 1.0 -- a quick tap: the projectile can appear after the button is already up
local REAPPLY_S = 0.2            -- put our velocity back this long if the game writes its own again
local POSE_AFTER_LAUNCH_S = 0.35 -- the hand keeps the game's follow-through, then takes the weapon pose again
local FAST_RELEASE_RATE = 10.0   -- release montage rate for a swing: the throwable leaves the hand at once
local MIN_STRENGTH = 0.3         -- slowest swing-scaled throw, as a fraction of the game's speed

-- Not where the controller points, as in Borderlands 4: at the fastest moment of a throw it points 55-63 deg up and well
-- off to the side here, while the hand moves 8-19 deg up (log 2026-12-22, 5 throws that all vanished into the sky)
local Direction = { SWING = 1, HMD = 2 }

local settings = {
	hold = true,
	swing = true,
	direction = Direction.SWING,
	hideArc = true,
	pitchTrim = 0,
	minSwing = 200,
	useStrength = true,
	fullSwing = 850,
	speed = 1.0,
	startDistance = 10,
	gripLoc = { 0, 0, 0 },
	gripRot = { 0, 0, 0 },
	debug = false,
}

local configWidgets = {
	{ widgetType = "checkbox", id = "pt_hold", label = "Hold Throwables In The Right Hand", initialValue = settings.hold },
	{ widgetType = "checkbox", id = "pt_swing", label = "Throw With A Hand Swing (slow release = game aim)", initialValue = settings.swing },
	{ widgetType = "combo", id = "pt_direction", label = "Throw Direction", selections = {"Along the swing", "Where you look"}, initialValue = settings.direction },
	{ widgetType = "slider_float", id = "pt_pitch_trim", label = "Throw Aim Down / Up (deg)", speed = 0.5, range = {-45, 45}, initialValue = settings.pitchTrim },
	{ widgetType = "slider_float", id = "pt_min_swing", label = "Slowest Swing That Throws (cm/s)", speed = 5, range = {50, 600}, initialValue = settings.minSwing },
	{ widgetType = "checkbox", id = "pt_use_strength", label = "Harder Swing Throws Further", initialValue = settings.useStrength },
	{ widgetType = "slider_float", id = "pt_full_swing", label = "Swing For A Full Strength Throw (cm/s)", speed = 5, range = {200, 1200}, initialValue = settings.fullSwing },
	{ widgetType = "slider_float", id = "pt_speed", label = "Throw Speed (x game speed)", speed = 0.01, range = {0.3, 2.0}, initialValue = settings.speed },
	{ widgetType = "slider_float", id = "pt_start_distance", label = "Start Ahead Of The Hand (cm)", speed = 0.5, range = {0, 80}, initialValue = settings.startDistance },
	{ widgetType = "drag_float3", id = "pt_grip_loc", label = "Throwable Position Trim (cm)", speed = 0.1, range = {-30, 30}, initialValue = {0, 0, 0} },
	{ widgetType = "drag_float3", id = "pt_grip_rot", label = "Throwable Rotation Trim (deg)", speed = 0.5, range = {-180, 180}, initialValue = {0, 0, 0} },
	{ widgetType = "checkbox", id = "pt_hide_arc", label = "Hide The Game's Throw Arc", initialValue = settings.hideArc },
	{ widgetType = "text", id = "pt_last", label = "Last throw: -" },
	{ widgetType = "checkbox", id = "pt_debug", label = "Throwables Debug Log", initialValue = settings.debug },
}

function M.getConfigurationWidgets()
	return configWidgets
end

local function log(text)
	if settings.debug then uevr.params.functions.log_info("[physical_throw] " .. text) end
end

local function bindNumber(id, key)
	configui.onCreateOrUpdate(id, function(value) if type(value) == "number" then settings[key] = value end end)
end
local function bindVector(id, key)
	configui.onCreateOrUpdate(id, function(value)
		-- a Vector3f from the widget, or a table / array from the saved file
		if value == nil then return end
		local x = value.x or value.X or value[1]
		local y = value.y or value.Y or value[2]
		local z = value.z or value.Z or value[3]
		if x ~= nil and y ~= nil and z ~= nil then settings[key] = { x, y, z } end
	end)
end
configui.onCreateOrUpdate("pt_hold", function(value) settings.hold = value ~= false end)
configui.onCreateOrUpdate("pt_swing", function(value) settings.swing = value ~= false end)
configui.onCreateOrUpdate("pt_use_strength", function(value) settings.useStrength = value ~= false end)
configui.onCreateOrUpdate("pt_debug", function(value) settings.debug = value == true end)
bindNumber("pt_direction", "direction")
bindNumber("pt_pitch_trim", "pitchTrim")
bindNumber("pt_min_swing", "minSwing")
bindNumber("pt_full_swing", "fullSwing")
bindNumber("pt_speed", "speed")
bindNumber("pt_start_distance", "startDistance")
bindVector("pt_grip_loc", "gripLoc")
bindVector("pt_grip_rot", "gripRot")

local function guard(name, func, ...)
	local ok, result = pcall(func, ...)
	if not ok then
		uevr.params.functions.log_error("[physical_throw] " .. name .. ": " .. tostring(result))
		return nil, false
	end
	return result, true
end

local function vlen(v) return math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z) end
local function copyVec(v) return { X = v.X, Y = v.Y, Z = v.Z } end
local function sameObject(a, b) return a ~= nil and b ~= nil and a:get_address() == b:get_address() end

local fnames = {}
local function fname(name)
	if fnames[name] == nil then fnames[name] = uevrUtils.fname_from_string(name) end
	return fnames[name]
end

-- ---------------------------------------------------------------------------------------------
-- The VR right hand: every mesh that draws it; the first one carries the throwable
-- ---------------------------------------------------------------------------------------------
local function rightHandMeshes()
	local result = {}
	if ikArms.isIKMode() then
		for _, mesh in ipairs(ikArms.getRigMeshes()) do
			if uevrUtils.getValid(mesh) ~= nil then table.insert(result, mesh) end
		end
	else
		local arms = uevrUtils.getValid(hands.getHandComponent(Handed.Right, "Arms"))
		if arms == nil then return result end
		table.insert(result, arms)
		for _, mesh in ipairs(hands.getHandComponentsForHand(Handed.Right)) do
			if not sameObject(mesh, arms) then table.insert(result, mesh) end
		end
	end
	return result
end

-- ---------------------------------------------------------------------------------------------
-- Hand pose: parent-space bone transforms below the hand bone, read from one mesh and written to another
-- ---------------------------------------------------------------------------------------------
local boneLists = {} -- source mesh address -> { { name, parent, fname }, ... } in skeleton order (parents first)

local function handBones(source)
	local key = source:get_address()
	if boneLists[key] == nil then
		local list = {}
		local root = fname(HAND_BONE)
		for index = 0, source:GetNumBones() - 1 do
			local bone = source:GetBoneName(index)
			if source:BoneIsChildOf(bone, root) then
				local name = bone:to_string()
				table.insert(list, { name = name, parent = source:GetParentBone(bone):to_string(), fname = fname(name) })
			end
		end
		boneLists[key] = list
		log("bones below " .. HAND_BONE .. ": " .. #list)
	end
	return boneLists[key]
end

local function readLocals(mesh, bones)
	local locals = {}
	for _, bone in ipairs(bones) do
		if mesh:GetBoneIndex(bone.fname) ~= -1 then
			locals[bone.name] = mesh:GetSocketTransform(bone.fname, PARENT_BONE_SPACE)
		end
	end
	return locals
end

local function writeLocals(mesh, bones, locals, present)
	local component = { [HAND_BONE] = mesh:GetBoneTransformByName(fname(HAND_BONE), EBoneSpaces.ComponentSpace) }
	for _, bone in ipairs(bones) do
		local parent, localTransform = component[bone.parent], locals[bone.name]
		if parent ~= nil and localTransform ~= nil then
			local transform = kismet_math_library:ComposeTransforms(localTransform, parent)
			component[bone.name] = transform
			if present == nil or present[bone.name] ~= nil then
				mesh:SetBoneTransformByName(bone.fname, transform, EBoneSpaces.ComponentSpace)
			end
		end
	end
end

local pose = nil -- { source, bones, targets = { { mesh, saved } }, untilTime, ticks, cost }

-- locals: a fixed pose instead of the source mesh's current one
local function startPose(source, meshes, locals)
	local bones = handBones(source)
	pose = { source = source, bones = bones, locals = locals, targets = {}, untilTime = nil, ticks = 0, cost = 0 }
	for _, mesh in ipairs(meshes) do
		if mesh:GetBoneIndex(fname(HAND_BONE)) ~= -1 then
			table.insert(pose.targets, { mesh = mesh, saved = readLocals(mesh, bones) })
		end
	end
end

local function stopPose()
	local p = pose
	if p == nil then return end
	pose = nil
	for _, target in ipairs(p.targets) do
		if uevrUtils.getValid(target.mesh) ~= nil then writeLocals(target.mesh, p.bones, target.saved, target.saved) end
	end
	hands.updateAnimationState(Handed.Right) -- the grip / trigger state may have changed since the snapshot
	log(string.format("hand pose restored (%d meshes, %d ticks, %.2f ms per tick)", #p.targets, p.ticks, p.ticks > 0 and p.cost / p.ticks * 1000 or 0))
end

local function updatePose()
	local p = pose
	if p == nil then return end
	if p.untilTime ~= nil and os.clock() >= p.untilTime or uevrUtils.getValid(p.source) == nil then
		stopPose()
		return
	end
	local started = os.clock()
	local locals = p.locals or readLocals(p.source, p.bones)
	for _, target in ipairs(p.targets) do
		if uevrUtils.getValid(target.mesh) ~= nil then writeLocals(target.mesh, p.bones, locals, target.saved) end
	end
	p.ticks = p.ticks + 1
	p.cost = p.cost + (os.clock() - started)
end

-- ---------------------------------------------------------------------------------------------
-- The right-hand weapon is out of the way while the throwable is in that hand. SetHiddenInGame per component, each
-- with its own previous state (see main.lua's attachmentHiding for why not SetVisibility)
-- ---------------------------------------------------------------------------------------------
local hiddenWeapon = nil -- list of components this module hid

local function hideWeapon()
	if hiddenWeapon ~= nil then return end
	local weapon = attachments.getCurrentGrippedAttachment(Handed.Right)
	if weapon == nil then return end
	hiddenWeapon = {}
	local function hide(component)
		if uevrUtils.getValid(component) == nil then return end
		if component.bHiddenInGame ~= true then
			component:SetHiddenInGame(true, false)
			table.insert(hiddenWeapon, component)
		end
		for _, child in ipairs(component.AttachChildren or {}) do hide(child) end
	end
	hide(weapon)
end

local function showWeapon()
	for _, component in ipairs(hiddenWeapon or {}) do
		if uevrUtils.getValid(component) ~= nil then component:SetHiddenInGame(false, false) end
	end
	hiddenWeapon = nil
end

-- ---------------------------------------------------------------------------------------------
-- Right hand velocity relative to the head (walking and turning do not count), once per tick
-- ---------------------------------------------------------------------------------------------
local samples = {}  -- { t, X, Y, Z } of hand - head, newest last
local best = nil    -- { t, X, Y, Z }: fastest windowed velocity within PEAK_WINDOW_S

local function clearSamples()
	samples, best = {}, nil
end

local function sampleHand()
	local hand = controllers.getControllerLocation(Handed.Right)
	local head = controllers.getControllerLocation(2)
	if hand == nil or head == nil then clearSamples() return end
	local now = os.clock()
	if #samples > 0 and now - samples[#samples].t > 0.1 then clearSamples() end
	table.insert(samples, { t = now, X = hand.X - head.X, Y = hand.Y - head.Y, Z = hand.Z - head.Z })
	while #samples > 1 and now - samples[1].t > 0.3 do table.remove(samples, 1) end

	local current, old = samples[#samples], nil
	for i = #samples - 1, 1, -1 do
		old = samples[i]
		if now - old.t >= SAMPLE_WINDOW_S then break end
	end
	if old == nil or now - old.t < 0.005 then return end
	local dt = now - old.t
	local v = { t = now, X = (current.X - old.X) / dt, Y = (current.Y - old.Y) / dt, Z = (current.Z - old.Z) / dt }
	if best == nil or now - best.t > PEAK_WINDOW_S or vlen(v) >= vlen(best) then best = v end
end

-- ---------------------------------------------------------------------------------------------
-- Held projectile and throw
-- ---------------------------------------------------------------------------------------------
local held = nil      -- { actor, visual, target, at, arcChecked }: spawned by the game, not launched yet
local pending = nil   -- swing waiting for the launch: { at, dir, handSpeed }
local launched = nil  -- { movement, velocity, gameDir, at }
local buttonDown = false
local releasedAt = 0
local busyUntil = 0
local fastRelease = nil -- { montage, rate }: the release montage while it is sped up

-- a throwable is in the right hand or just left it: right-hand melee must not fire from the throw's swing
function M.isBusy()
	return held ~= nil or os.clock() < busyUntil
end

-- for physical_bow.lua: the right hand's first mesh, and the game's own right hand pose on the VR hand
function M.getRightHandMesh()
	return rightHandMeshes()[1]
end
function M.readGameHandPose()
	local source = uevrUtils.getValid(pawn, { "FirstPersonSkelMesh" })
	return source ~= nil and readLocals(source, handBones(source)) or nil
end
function M.startHandPose(locals)
	local source = uevrUtils.getValid(pawn, { "FirstPersonSkelMesh" })
	if held == nil and pose == nil and source ~= nil then guard("startPose", startPose, source, rightHandMeshes(), locals) end
end
function M.stopHandPose()
	if held == nil and pose ~= nil then guard("stopPose", stopPose) end
end

local releaseMontage = nil
local function speedUpRelease()
	if fastRelease ~= nil then return end
	if uevrUtils.getValid(releaseMontage) == nil then releaseMontage = uevr.api:find_uobject(RELEASE_MONTAGE) end
	local montage = uevrUtils.getValid(releaseMontage)
	if montage == nil then log("release montage not found") return end
	fastRelease = { montage = montage, rate = montage.RateScale }
	montage.RateScale = FAST_RELEASE_RATE
end
local function restoreRelease()
	if fastRelease == nil then return end
	if uevrUtils.getValid(fastRelease.montage) ~= nil then fastRelease.montage.RateScale = fastRelease.rate end
	fastRelease = nil
end

-- Destroyed by the game (B, or the throw is over). Read from the property: a destroyed actor has no world any more, so
-- the engine skips function calls on it and IsActorBeingDestroyed() answers false until the garbage collector runs,
-- seconds later (log 2026-12-22: cancels were noticed 0.2-6 s late)
local function isDestroyed(actor)
	return uevrUtils.getValid(actor) == nil or actor.bActorIsBeingDestroyed == true
end

local function findHeld()
	for _, key in ipairs({ "FirstPersonSkelMesh", "Mesh" }) do
		local mesh = uevrUtils.getValid(pawn, { key })
		for _, child in ipairs(mesh ~= nil and mesh.AttachChildren or {}) do
			if child ~= nil and string.find(child:get_fname():to_string(), VISUAL_ROOT_NAME, 1, true) then
				local actor = child:GetOwner()
				if actor ~= nil and not isDestroyed(actor) and actor.HasBeenLaunched ~= nil and actor:HasBeenLaunched() == false then
					return actor, child, mesh
				end
			end
		end
	end
	return nil
end

-- The game's aiming arc is an actor of its own, spawned for every hold. Its targeting shows that actor again on every
-- frame (log 2026-12-22: SetActorHiddenInGame, and bHidden on the class default, were undone each tick), so its parts
-- are hidden instead, in their templates: every new arc, and each curve piece it adds while aiming, starts hidden.
local arcTemplates = {} -- name -> { component }
local function applyArcHidden()
	if not settings.hideArc and next(arcTemplates) == nil then return end
	-- one miss would scan every object, so without the class (no throwable used yet) nothing is looked up
	if uevrUtils.get_class("BlueprintGeneratedClass " .. ARC_PATH) == nil then return end
	local changed = 0
	for _, name in ipairs(ARC_PARTS) do
		local entry = arcTemplates[name]
		if entry == nil or uevrUtils.getValid(entry.component) == nil then
			local component = uevrUtils.getValid(uevr.api:find_uobject(name))
			entry = component ~= nil and { component = component } or nil
			arcTemplates[name] = entry
			if entry == nil then log("arc part not found: " .. name) end
		end
		local hidden = settings.hideArc or string.find(name, ".Cylinder_", 1, true) ~= nil -- the game's own default
		if entry ~= nil and entry.component.bHiddenInGame ~= hidden then
			entry.component.bHiddenInGame = hidden
			changed = changed + 1
		end
	end
	if changed > 0 then log(string.format("arc parts %s: %d of %d", settings.hideArc and "hidden" or "shown", changed, #ARC_PARTS)) end
end

local function checkArc(h)
	if not settings.hideArc or h.arcChecked or os.clock() - h.at < ARC_CHECK_S then return end
	h.arcChecked = true
	local sceneComponent = uevrUtils.get_class("Class /Script/Engine.SceneComponent")
	for _, actor in ipairs(uevrUtils.getAllActorsOfClass("BlueprintGeneratedClass " .. ARC_PATH) or {}) do
		if not isDestroyed(actor) then
			local total, visible = 0, {}
			for _, component in ipairs(actor:K2_GetComponentsByClass(sceneComponent) or {}) do
				total = total + 1
				if component.bHiddenInGame ~= true then
					table.insert(visible, component:get_fname():to_string())
					component:SetHiddenInGame(true, false)
				end
			end
			log(string.format("arc: %d parts, still shown: %s", total, #visible > 0 and table.concat(visible, ", ") or "none"))
		end
	end
end

local function attachToHand(h)
	if h.target == nil then return end
	h.visual:K2_AttachToComponent(h.target, fname(GRIP_SOCKET), 2, 2, 1, false) -- snap location + rotation, keep world scale
end
local function applyTrim(h)
	local l, r = settings.gripLoc, settings.gripRot
	h.visual:K2_SetRelativeLocationAndRotation(uevrUtils.vector(l[1], l[2], l[3]), uevrUtils.rotator(r[1], r[2], r[3]), false, reusable_hit_result, false)
end

local function beginHold(actor, visual, source)
	held = { actor = actor, visual = visual, at = os.clock() }
	guard("applyArcHidden", applyArcHidden)
	if settings.hold then
		if pose ~= nil then stopPose() end -- a second throw during the last one's follow-through
		local meshes = rightHandMeshes()
		held.target = meshes[1]
		if held.target ~= nil then
			startPose(source, meshes)
			hideWeapon()
			attachToHand(held)
		end
	end
	log(string.format("%s in hand (%s mode, %d hand meshes)", actor:get_fname():to_string(), ikArms.isIKMode() and "IK" or "Hands", pose ~= nil and #pose.targets or 0))
end

local function endHold(wasLaunched)
	held = nil
	if wasLaunched then
		busyUntil = os.clock() + POSE_AFTER_LAUNCH_S
		if pose ~= nil then pose.untilTime = busyUntil end
	else
		log("throw cancelled")
		pending = nil
		guard("restoreRelease", restoreRelease)
		guard("stopPose", stopPose)
		guard("showWeapon", showWeapon)
	end
end

-- on the button's release edge: the launch comes later, when the swing is already over
local function captureSwing()
	local v = best
	if not settings.swing then return end
	local handSpeed = v ~= nil and vlen(v) or 0
	if handSpeed < settings.minSwing then
		if held ~= nil then
			configui.setLabel("pt_last", string.format("Last throw: game aim (swing %.0f cm/s)", handSpeed))
			log(string.format("release: swing %.0f cm/s is below the minimum, game throw", handSpeed))
		end
		return
	end
	local dir = { X = v.X / handSpeed, Y = v.Y / handSpeed, Z = v.Z / handSpeed }
	local look = controllers.getControllerDirection(2)
	if settings.direction == Direction.HMD and look ~= nil then dir = copyVec(look) end
	local horizontal = math.sqrt(dir.X * dir.X + dir.Y * dir.Y)
	if settings.pitchTrim ~= 0 and horizontal > 0.001 then
		local pitch = math.max(-1.5, math.min(1.5, math.atan(dir.Z, horizontal) + math.rad(settings.pitchTrim)))
		local scale = math.cos(pitch) / horizontal
		dir = { X = dir.X * scale, Y = dir.Y * scale, Z = math.sin(pitch) }
	end
	pending = { at = os.clock(), dir = dir, handSpeed = handSpeed }
	if held ~= nil then guard("speedUpRelease", speedUpRelease) end
	log(string.format("release: swing %.0f cm/s, dir (%.2f %.2f %.2f), looking (%.2f %.2f %.2f)", handSpeed, dir.X, dir.Y, dir.Z,
		look ~= nil and look.X or 0, look ~= nil and look.Y or 0, look ~= nil and look.Z or 0))
end

local function steer(h, p)
	local movement = uevrUtils.getValid(h.actor.ALProjectileMovementComponent)
	local hand = controllers.getControllerLocation(Handed.Right)
	if movement == nil or hand == nil then log("launch: no movement component or hand, game throw") return end
	local gameVelocity = copyVec(movement.Velocity)
	local gameSpeed = vlen(gameVelocity)
	if gameSpeed < 1 then gameSpeed = movement.InitialSpeed end
	local strength = settings.useStrength and math.max(MIN_STRENGTH, math.min(1.0, p.handSpeed / settings.fullSwing)) or 1.0
	local speed = gameSpeed * strength * settings.speed
	local d = p.dir
	-- from the throwable's place in the hand when it is held there, else from the controller
	local from = h.target ~= nil and uevrUtils.getValid(h.target) ~= nil and h.target:GetSocketLocation(fname(GRIP_SOCKET)) or hand
	local start = uevrUtils.vector(from.X + d.X * settings.startDistance, from.Y + d.Y * settings.startDistance, from.Z + d.Z * settings.startDistance)
	local velocity = uevrUtils.vector(d.X * speed, d.Y * speed, d.Z * speed)
	local rotation = kismet_math_library:Conv_VectorToRotator(velocity)

	movement.bIsHomingProjectile = false
	if movement.MaxSpeed > 0 and movement.MaxSpeed < speed then movement.MaxSpeed = speed end
	h.actor:K2_SetActorLocationAndRotation(start, rotation, false, reusable_hit_result, true)
	movement.Velocity = velocity
	-- the visual is on the root again, offset by where the hand was from the game's own launch point
	h.actor.ShiftedVisualsInterpSpeed = 1000.0
	h.visual:K2_SetRelativeLocation(uevrUtils.vector(0, 0, 0), false, reusable_hit_result, false)

	launched = { movement = movement, actor = h.actor, visual = h.visual, start = copyVec(start), velocity = { X = velocity.X, Y = velocity.Y, Z = velocity.Z }, at = os.clock(),
		gameDir = { X = gameVelocity.X / gameSpeed, Y = gameVelocity.Y / gameSpeed, Z = gameVelocity.Z / gameSpeed } }
	configui.setLabel("pt_last", string.format("Last throw: swing %.0f cm/s -> %.0f cm/s", p.handSpeed, speed))
	log(string.format("launched %.0f ms after the release: game %.0f cm/s (%.2f %.2f %.2f) -> %.0f cm/s (%.2f %.2f %.2f), velocity now %.0f",
		(os.clock() - p.at) * 1000, gameSpeed, launched.gameDir.X, launched.gameDir.Y, launched.gameDir.Z, speed, d.X, d.Y, d.Z, vlen(movement.Velocity)))
end

-- true once the held projectile is launched or gone
local function checkHeld()
	local h = held
	if h == nil then return end
	local actor = h.actor
	-- the game also takes the visual off its parent when it destroys the projectile
	if isDestroyed(actor) or uevrUtils.getValid(h.visual) == nil
		or (h.visual.AttachParent == nil and uevrUtils.getValid(h.target) ~= nil) then
		endHold(false)
		return
	end
	if actor:HasBeenLaunched() then
		local p = pending
		pending = nil
		endHold(true)
		guard("restoreRelease", restoreRelease)
		if p ~= nil then guard("steer", steer, h, p) else log("launched by the game's aim") end
		return
	end
	guard("checkArc", checkArc, h)
	if h.target ~= nil then
		if uevrUtils.getValid(h.target) == nil then
			h.target = nil -- the hands were rebuilt mid-hold: the game's throw goes on without them
		else
			if not sameObject(h.visual.AttachParent, h.target) then attachToHand(h) end
			applyTrim(h)
		end
	end
end

-- the game writing its own velocity again right after the launch: ours goes back; any other change is a hit
local function holdVelocity()
	local l = launched
	if l == nil then return end
	if uevrUtils.getValid(l.movement) == nil or isDestroyed(l.actor) then
		log(string.format("projectile gone %.0f ms after the launch", (os.clock() - l.at) * 1000))
		launched = nil
		return
	end
	if os.clock() - l.at > REAPPLY_S then
		local at, offset = l.actor:K2_GetActorLocation(), l.visual.RelativeLocation
		log(string.format("after %.0f ms: %.0f cm from the hand, speed %.0f, visual offset %.1f, hidden %s", (os.clock() - l.at) * 1000,
			vlen({ X = at.X - l.start.X, Y = at.Y - l.start.Y, Z = at.Z - l.start.Z }), vlen(l.movement.Velocity), vlen(offset), tostring(l.actor.bHidden)))
		launched = nil
		return
	end
	local v = l.movement.Velocity
	local speed = vlen(v)
	if speed < 1 then launched = nil return end
	local gameDot = (v.X * l.gameDir.X + v.Y * l.gameDir.Y + v.Z * l.gameDir.Z) / speed
	local ourDot = (v.X * l.velocity.X + v.Y * l.velocity.Y + v.Z * l.velocity.Z) / (speed * vlen(l.velocity))
	if gameDot > 0.9986 and ourDot < 0.99 then
		l.movement.Velocity = uevrUtils.vector(l.velocity.X, l.velocity.Y, l.velocity.Z)
		log("the game wrote its own velocity again, ours put back")
	end
end

local function reset()
	held, pending, launched, pose, hiddenWeapon = nil, nil, nil, nil, nil
	boneLists = {} -- old-world meshes; addresses get reused
	busyUntil, releasedAt, buttonDown = 0, 0, false
	guard("restoreRelease", restoreRelease)
	clearSamples()
end

local steeredThisTick = false
local lastFindError = nil
uevrUtils.registerPreEngineTickCallback(function()
	steeredThisTick = false
	if uevrUtils.getValid(pawn) == nil then return end
	local now = os.clock()
	if held == nil and (settings.hold or settings.swing) and (buttonDown or now - releasedAt < FIND_AFTER_RELEASE_S) then
		local ok, actor, visual, source = pcall(findHeld)
		if not ok then
			if actor ~= lastFindError then uevr.params.functions.log_error("[physical_throw] findHeld: " .. tostring(actor)) end
			lastFindError = actor
		elseif actor ~= nil then
			local _, started = guard("beginHold", beginHold, actor, visual, source)
			if not started then guard("stopPose", stopPose) guard("showWeapon", showWeapon) end
		end
	end
	local _, checked = guard("checkHeld", checkHeld)
	if not checked then endHold(false) end
	if pending ~= nil and now - pending.at > LAUNCH_WAIT_S then
		pending = nil
		guard("restoreRelease", restoreRelease)
	end
	guard("holdVelocity", holdVelocity)
	local _, posed = guard("updatePose", updatePose)
	if not posed then pose = nil end
	if held == nil and pose == nil and hiddenWeapon ~= nil then guard("showWeapon", showWeapon) end
end, POSE_TICK_PRIORITY)

-- valid controller poses, and the launch is caught in the frame it happens, before it is drawn at the game's position
uevrUtils.registerPostCalculateStereoViewCallback(function()
	if steeredThisTick then return end
	steeredThisTick = true
	if buttonDown or held ~= nil then guard("sampleHand", sampleHand) elseif #samples > 0 then clearSamples() end
	if held ~= nil and pending ~= nil then guard("checkHeld", checkHeld) end
end)

uevrUtils.registerOnPreInputGetStateCallback(function(retval, user_index, state)
	local down = uevrUtils.isButtonPressed(state, XINPUT_GAMEPAD_RIGHT_SHOULDER)
	if buttonDown and not down then
		releasedAt = os.clock()
		guard("captureSwing", captureSwing)
	end
	buttonDown = down
end, INPUT_PRIORITY)

uevrUtils.registerPreLevelChangeCallback(reset)

-- once per load, after the player's abilities (which reference the arc class) are in; beginHold checks it again
local function applyArcHiddenSoon()
	delay(3000, function() guard("applyArcHidden", applyArcHidden) end)
end
uevrUtils.registerLevelChangeCallback(applyArcHiddenSoon)
configui.onCreateOrUpdate("pt_hide_arc", function(value)
	settings.hideArc = value ~= false
	applyArcHiddenSoon()
end)

return M
