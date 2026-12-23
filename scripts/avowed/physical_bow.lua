--[[
Physical bow for Avowed: the bow is in the left hand; reach the string with the right hand, hold the right trigger to
take it, pull back, let go to shoot. The arrow flies from the right hand through the bow. Works in Hands and IK Arms
mode. Lives in scripts/avowed/ (see physical_melee.lua for why) and is required by main.lua.

Game facts (recorded live 2026-12-22, PWA_Melee_Primary_2HBow_Combo_01):
  * Trigger down plays <..>_Press on the arms and the bow: fully drawn in 0.2 s whatever the hand does. After ~0.45 s
    its Hold section starts (WeaponHoldTotalDuration > 0): letting go from then on shoots the Power arrow (~90 m/s),
    earlier the Basic one (~50 m/s). The projectile is there, already flying, in the frame the trigger is let go.
  * Then HoldRelease / QuickRelease (~1 s), then Reload (~0.5 s); the arrow on the bow is hidden from the shot until the
    reload. The next draw only starts after both, see updateReload.
  * Bow space (the bow mesh): the arrow flies along +X, the string rests 23 cm behind the grip, limbs along Z.

The game's draw animation cannot follow a hand (its length differs between shots, and it starts partly drawn), so while
the string is held the bow is drawn by a poseable copy: string on the fingers, limbs bent by the pull. The limb bend is
learned from the game's own full draw. The game's bow is hidden meanwhile, the arrow moves onto the copy.

The game's trigger is only pressed once the string is pulled far enough, so touching the string shoots nothing, and
letting the string back down cancels the attack.

The game keeps drawing its own bow with its hidden arms. The right hand's finger pose and the place of the string in
that hand are learned from it once (data/physical_bow_hand.json) and used from the moment the string is taken.

While the bow is out the reticule marks where an arrow would land: along the bow, with the drop at the current pull.
]]--

local uevrUtils = require('libs/uevr_utils')
local configui = require('libs/configui')
local controllers = require('libs/controllers')
local attachments = require('libs/attachments')
local reticule = require('libs/reticule')
local physicalThrow = require('avowed/physical_throw')

local M = {}

local BOW_NAME = "2H_Bow"
local ARROW_SOCKET = "WeaponPart.2H.Bow.Arrow"
local STRING_BONE = "Bow_String01"
local ARROW_BONE = "Arrow_Base"
local LIMB_BONES = { "Bow_Up01", "Bow_Up02", "Bow_Low01", "Bow_Low02" } -- parents first
local HAND_BONE = "r_hand_JNT"
local HAND_FILE = "physical_bow_hand.json"
local FINGER_BONES = { "RightHandIndex2_JNT", "RightHandMiddle2_JNT" }   -- the string runs over these, until its place is learned
local ABILITY_CLASS = "Class /Script/Alabama.GameplayAbility_PlayerWeaponAction"
local PROJECTILE_CLASS = "Class /Script/Alabama.AlabamaProjectileBase"
local WORLD_SPACE, COMPONENT_SPACE = 0, 2 -- ERelativeTransformSpace
local POWER_SPEED, BASIC_SPEED, GRAVITY, GRAVITY_DELAY_S = 9000, 5000, 980, 0.07 -- recorded; no drop in the first frames
local PATH_TIMES = { 0.07, 0.2, 0.4, 0.7, 1.1, 1.6, 2.2 } -- the arrow's path is traced in these steps
local RETICULE_ASSERT_S = 0.5

local INPUT_PRIORITY = 10        -- ahead of main.lua's input callback (5)
local TICK_PRIORITY = -1100      -- after the hand pose (-500) and the IK weapon proxies (-1000)
local restPoint = { X = 0, Y = -2.3, Z = 4.5 } -- where the arrow lies on the bow, bow space; read from each bow at rest
local STRING_REST = { X = -23, Y = 0.3, Z = 2.8 }
local STRING_REACH_Z = 20        -- the string can be taken this far above / below its middle
local ARROW_AHEAD = 3.1          -- the arrow's origin is this far ahead of the string
local ALIGN_OVER = 8             -- the bow has fully turned to the string hand after this much pull
local MAX_ALIGN_DEG = 60
local MAX_STRING_PULL = 50       -- the string stays here when the hand goes on
local LET_DOWN_PULL = 6
local TRIGGER_DOWN, TRIGGER_UP = 100, 60
local LAUNCH_WAIT_S = 0.6
local REAPPLY_S = 0.2
local MIN_STRENGTH = 0.35
local REPRESS_AFTER_S, REPRESS_FOR_S = 0.2, 0.08

local settings = {
	enabled = true, away = true, reach = 14, startPull = 12, fullPull = 35, strength = true, align = true,
	reloadSpeed = 2.0, pitchTrim = 0, stringTrim = { 0, 0, 0 }, reticule = true, haptics = true, debug = false,
}

local configWidgets = {
	{ widgetType = "checkbox", id = "pb_enabled", label = "Pull The Bowstring By Hand (right trigger on the string)", initialValue = settings.enabled },
	{ widgetType = "checkbox", id = "pb_away", label = "Trigger Away From The String Still Shoots", initialValue = settings.away },
	{ widgetType = "slider_float", id = "pb_reach", label = "String Reach (cm)", speed = 0.5, range = {5, 40}, initialValue = settings.reach },
	{ widgetType = "slider_float", id = "pb_start_pull", label = "Pull Before A Shot Is Possible (cm)", speed = 0.5, range = {7, 30}, initialValue = settings.startPull },
	{ widgetType = "slider_float", id = "pb_full_pull", label = "Pull For A Full Strength Shot (cm)", speed = 0.5, range = {15, 50}, initialValue = settings.fullPull },
	{ widgetType = "checkbox", id = "pb_strength", label = "Longer Pull Shoots Faster Arrows", initialValue = settings.strength },
	{ widgetType = "slider_float", id = "pb_reload_speed", label = "Arrow Reload Speed (1 = game speed)", speed = 0.05, range = {1, 2}, initialValue = settings.reloadSpeed },
	{ widgetType = "checkbox", id = "pb_align", label = "Bow Turns Toward The String Hand", initialValue = settings.align },
	{ widgetType = "slider_float", id = "pb_pitch_trim", label = "Arrow Aim Down / Up (deg)", speed = 0.1, range = {-15, 15}, initialValue = settings.pitchTrim },
	{ widgetType = "drag_float3", id = "pb_string_trim", label = "String Position In The Fingers (cm)", speed = 0.1, range = {-10, 10}, initialValue = {0, 0, 0} },
	{ widgetType = "checkbox", id = "pb_reticule", label = "Reticule Shows Where The Arrow Lands", initialValue = settings.reticule },
	{ widgetType = "checkbox", id = "pb_haptics", label = "Bow Vibration", initialValue = settings.haptics },
	{ widgetType = "text", id = "pb_last", label = "Last arrow: -" },
	{ widgetType = "checkbox", id = "pb_debug", label = "Bow Debug Log", initialValue = settings.debug },
}
function M.getConfigurationWidgets() return configWidgets end

local function bindCheck(id, key) configui.onCreateOrUpdate(id, function(value) if value ~= nil then settings[key] = value == true end end) end
local function bindNumber(id, key) configui.onCreateOrUpdate(id, function(value) if type(value) == "number" then settings[key] = value end end) end
bindCheck("pb_enabled", "enabled")
bindCheck("pb_away", "away")
bindNumber("pb_reach", "reach")
bindNumber("pb_start_pull", "startPull")
bindNumber("pb_full_pull", "fullPull")
bindCheck("pb_strength", "strength")
bindNumber("pb_reload_speed", "reloadSpeed")
bindCheck("pb_align", "align")
bindNumber("pb_pitch_trim", "pitchTrim")
bindCheck("pb_reticule", "reticule")
bindCheck("pb_haptics", "haptics")
configui.onCreateOrUpdate("pb_string_trim", function(value)
	if value == nil then return end
	local x, y, z = value.x or value.X or value[1], value.y or value.Y or value[2], value.z or value.Z or value[3]
	if x ~= nil and y ~= nil and z ~= nil then settings.stringTrim = { x, y, z } end
end)
bindCheck("pb_debug", "debug")

local function log(text)
	if settings.debug then uevr.params.functions.log_info("[physical_bow] " .. text) end
end
local lastErrors = {}
local function guard(name, func, ...)
	local ok, result = pcall(func, ...)
	if ok then return result, true end
	if lastErrors[name] ~= tostring(result) then
		lastErrors[name] = tostring(result)
		uevr.params.functions.log_error("[physical_bow] " .. name .. ": " .. tostring(result))
	end
	return nil, false
end

local function vec(v) return uevrUtils.vector(v.X, v.Y, v.Z) end
local function copyVec(v) return { X = v.X, Y = v.Y, Z = v.Z } end
local function sub(a, b) return { X = a.X - b.X, Y = a.Y - b.Y, Z = a.Z - b.Z } end
local function along(a, d, s) return { X = a.X + d.X * s, Y = a.Y + d.Y * s, Z = a.Z + d.Z * s } end
local function vlen(v) return math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z) end
local function unit(v) local l = vlen(v) return l > 0.001 and { X = v.X / l, Y = v.Y / l, Z = v.Z / l } or { X = 1, Y = 0, Z = 0 } end
local function clamp(v, low, high) return math.max(low, math.min(high, v)) end
local ONE = { X = 1, Y = 1, Z = 1 }

-- pitch, yaw (degrees) that turn +X to this direction
local function anglesTo(d)
	return math.deg(math.atan(d.Z, math.sqrt(d.X * d.X + d.Y * d.Y))), math.deg(math.atan(d.Y, d.X))
end

local fnames = {}
local function fname(name)
	if fnames[name] == nil then fnames[name] = uevrUtils.fname_from_string(name) end
	return fnames[name]
end

local function pulse(hand, duration, amplitude)
	if settings.haptics then uevrUtils.triggerHapticVibration(hand, 0, duration, 1.0, amplitude) end
end

-- ---------------------------------------------------------------------------------------------
-- The bow in the left hand
-- ---------------------------------------------------------------------------------------------
local shapes = {} -- mesh asset name -> { rest = {bone -> transform}, drawn = {..}, drawnPull }: learned from the game's animation

local function getBow()
	local mesh = attachments.getCurrentGrippedAttachment(Handed.Left)
	if mesh == nil or mesh.SkeletalMesh == nil or not string.find(mesh:get_full_name(), BOW_NAME, 1, true) then return nil end
	return mesh
end

local function findArrow(bow)
	for _, child in ipairs(bow.AttachChildren or {}) do
		if child ~= nil and child.AttachSocketName:to_string() == ARROW_SOCKET then return child end
	end
	return nil
end

local function bowMontage(bow)
	local anim = bow.AnimScriptInstance
	local montage = anim ~= nil and anim:GetCurrentActiveMontage() or nil
	return montage ~= nil and montage:get_fname():to_string() or nil
end

-- The reload after a shot. The game starts it by itself once the follow-through (~1 s) is over; asked for earlier, it cuts the
-- follow-through short. It is the game's own reload, only at a higher ReloadPlayrate (the stat its perks raise).
-- Speeding up the montages instead (RateScale) made the game miss its automatic reload: no arrow until a trigger press.
local FOLLOW_THROUGH_S, RELOAD_RETRY_S, RELOAD_OVERDUE_S = 1.0, 0.6, 2.5
local shotAt = nil
local reloadAskedAt, reloadTries = 0, 0
local gameReloadRate = nil -- while ours is set

local function setReloadRate(speed)
	local ammo = uevrUtils.getValid(pawn, { "AmmunitionAttributeSet" })
	local rate = ammo ~= nil and ammo.ReloadPlayrate or nil
	if rate == nil or rate.CurrentValue == nil then return end
	if speed ~= nil then
		if gameReloadRate == nil then gameReloadRate = rate.CurrentValue end
		rate.CurrentValue = gameReloadRate * speed
	elseif gameReloadRate ~= nil then
		rate.CurrentValue = gameReloadRate
		gameReloadRate = nil
	end
end

local function isLoaded(arrow, montage)
	return (arrow == nil or (arrow.bVisible == true and arrow.bHiddenInGame ~= true)) and (montage == nil or string.find(montage, "_Press", 1, true) ~= nil)
end

-- every tick while the bow is out
local function updateReload(owner, arrow, montage)
	if arrow == nil or owner.bHidden == true then return end -- hidden by the game: wheel, throw, potion
	local now = os.clock()
	if isLoaded(arrow, montage) then
		if shotAt ~= nil then log(string.format("ready for the next arrow %.2f s after the shot, reload asked for %d times", now - shotAt, reloadTries)) end
		shotAt, reloadTries = nil, 0
		if gameReloadRate ~= nil then setReloadRate(nil) end
		return
	end
	if montage ~= nil and string.find(montage, "_Press", 1, true) ~= nil then return end
	shotAt = shotAt or now -- empty for another reason, e.g. an interrupted reload
	local since, fast = now - shotAt, settings.reloadSpeed > 1.01
	if fast then setReloadRate(settings.reloadSpeed) end
	local reloading = montage ~= nil and string.find(montage, "_Reload", 1, true) ~= nil
	if since < (fast and FOLLOW_THROUGH_S / settings.reloadSpeed or RELOAD_OVERDUE_S) or now - reloadAskedAt < RELOAD_RETRY_S then return end
	if reloading and since < RELOAD_OVERDUE_S then return end
	reloadAskedAt, reloadTries = now, reloadTries + 1
	local started = pawn:Reload(owner.EquipSlot, owner.Loadout)
	if reloadTries <= 5 then log(string.format("reload asked for %.2f s after the shot (%s): %s", since, tostring(montage), tostring(started))) end
end

local function boneTransforms(mesh)
	local result = {}
	for _, name in ipairs(LIMB_BONES) do result[name] = mesh:GetSocketTransform(fname(name), COMPONENT_SPACE) end
	return result
end

local function shapeOf(bow)
	local key = bow.SkeletalMesh:get_full_name()
	if shapes[key] == nil then shapes[key] = {} end
	return shapes[key]
end

local function learnShape(bow, owner, montage)
	local shape = shapeOf(bow)
	if montage == nil and shape.rest == nil then
		shape.rest = boneTransforms(bow)
		-- the arrow lies beside the grip, not in the bow's middle: follow it from its origin to where it passes the bow
		local arrow = bow:GetSocketTransform(fname(ARROW_BONE), COMPONENT_SPACE)
		local from, dir = arrow.Translation, kismet_math_library:TransformDirection(arrow, uevrUtils.vector(1, 0, 0))
		if dir.X > 0.8 then
			local s = -from.X / dir.X
			local y, z = from.Y + dir.Y * s, from.Z + dir.Z * s
			if math.abs(y) < 8 and math.abs(z) < 12 then shape.restPoint = { X = 0, Y = y, Z = z } end
			log(string.format("the arrow lies on the bow at (0.0 %.1f %.1f)", y, z))
		end
	elseif shape.drawn == nil and montage ~= nil and string.find(montage, "_Press", 1, true) and owner.WeaponHoldCurrentTime > 0.1 then
		shape.drawn = boneTransforms(bow)
		shape.drawnPull = -23 - bow:GetSocketTransform(fname(STRING_BONE), COMPONENT_SPACE).Translation.X
		log(string.format("learned the drawn bow at %.1f cm of pull", shape.drawnPull))
		if shape.drawnPull < 10 then shape.drawn = nil end
	end
	restPoint = shape.restPoint or restPoint
	return shape
end

-- ---------------------------------------------------------------------------------------------
-- The game's string hand: finger pose and the string's place in the hand (hand bone space)
-- ---------------------------------------------------------------------------------------------
local hand = { nock = nil, locals = nil }

local function loadHand()
	local saved = json.load_file(HAND_FILE)
	if type(saved) ~= "table" or type(saved.nock) ~= "table" or type(saved.bones) ~= "table" then return end
	hand.locals = {}
	for name, b in pairs(saved.bones) do
		hand.locals[name] = kismet_math_library:MakeTransform(uevrUtils.vector(b[1], b[2], b[3]), uevrUtils.rotator(b[4], b[5], b[6]), vec(ONE))
	end
	hand.nock = saved.nock
end
guard("loadHand", loadHand)

-- at the game's full draw. The game's bow still hangs in the hidden arms' hand, only its mesh was moved to the VR hand
local function learnHand(bow, owner, montage)
	if hand.nock ~= nil or hand.failed or montage == nil or not string.find(montage, "_Press", 1, true) or owner.WeaponHoldCurrentTime < 0.1 then return end
	local arms, root = uevrUtils.getValid(pawn, { "FirstPersonSkelMesh" }), uevrUtils.getValid(owner.RootComponent)
	if arms == nil or root == nil then return end
	local gameBow, gameHand = root:K2_GetComponentToWorld(), arms:GetSocketTransform(fname(HAND_BONE), WORLD_SPACE)
	local function inHand(world) return copyVec(kismet_math_library:InverseTransformLocation(gameHand, world)) end
	local a, b = inHand(arms:GetSocketLocation(fname(FINGER_BONES[1]))), inHand(arms:GetSocketLocation(fname(FINGER_BONES[2])))
	local fingers = { X = (a.X + b.X) / 2, Y = (a.Y + b.Y) / 2, Z = (a.Z + b.Z) / 2 }
	local arrow = bow:GetSocketTransform(fname(ARROW_BONE), COMPONENT_SPACE)
	-- in some shots the string bone runs ahead of the arrow: the end that is in the fingers counts
	local nock, distance = nil, 8
	for label, p in pairs({ string = bow:GetSocketTransform(fname(STRING_BONE), COMPONENT_SPACE).Translation,
		arrow = kismet_math_library:TransformLocation(arrow, uevrUtils.vector(-ARROW_AHEAD, 0, 0)) }) do
		local h = inHand(kismet_math_library:TransformLocation(gameBow, p))
		local off = vlen(sub(h, fingers))
		log(string.format("game hand: %s at (%.1f %.1f %.1f), %.1f cm from the fingers (%.1f %.1f %.1f)", label, h.X, h.Y, h.Z, off, fingers.X, fingers.Y, fingers.Z))
		if off < distance then nock, distance = h, off end
	end
	local locals = physicalThrow.readGameHandPose()
	if locals == nil or nock == nil then hand.failed = true log("the string's place in the hand was not learned") return end
	local bones = {}
	for name, t in pairs(locals) do
		local r = kismet_math_library:Quat_Rotator(t.Rotation)
		bones[name] = { t.Translation.X, t.Translation.Y, t.Translation.Z, r.Pitch, r.Yaw, r.Roll }
	end
	hand.locals, hand.nock = locals, { nock.X, nock.Y, nock.Z }
	json.dump_file(HAND_FILE, { nock = hand.nock, bones = bones }, 4)
	log("learned the game's string hand")
end

-- where the right hand holds the string, world space
local function fingersLocation()
	local mesh = physicalThrow.getRightHandMesh()
	if mesh == nil then return nil end
	if hand.nock ~= nil then
		local n, t = hand.nock, settings.stringTrim
		return copyVec(kismet_math_library:TransformLocation(mesh:GetSocketTransform(fname(HAND_BONE), WORLD_SPACE), uevrUtils.vector(n[1] + t[1], n[2] + t[2], n[3] + t[3])))
	end
	local a, b = mesh:GetSocketLocation(fname(FINGER_BONES[1])), mesh:GetSocketLocation(fname(FINGER_BONES[2]))
	return { X = (a.X + b.X) / 2, Y = (a.Y + b.Y) / 2, Z = (a.Z + b.Z) / 2 }
end

-- ---------------------------------------------------------------------------------------------
-- The posed copy
-- ---------------------------------------------------------------------------------------------
local copy = nil -- { component, bowAddress }

local function removeCopy()
	if copy ~= nil and uevrUtils.getValid(copy.component) ~= nil then uevrUtils.destroyComponent(copy.component, true) end
	copy = nil
end

local function getCopy(bow)
	if copy ~= nil and (copy.bowAddress ~= bow:get_address() or uevrUtils.getValid(copy.component) == nil) then removeCopy() end
	if copy == nil then
		local component = uevrUtils.createPoseableMeshFromSkeletalMesh(bow, {})
		if component == nil then return nil end
		component.bUseAttachParentBound = true
		component:SetCastShadow(false)
		component:K2_AttachTo(bow, fname(""), 0, false)
		component:SetHiddenInGame(true, false)
		copy = { component = component, bowAddress = bow:get_address() }
	end
	return copy.component
end

local function setBone(component, name, transform)
	component:SetBoneTransformByName(fname(name), transform, EBoneSpaces.ComponentSpace)
end

local function poseCopy(d, nock, pull)
	local component, shape = d.copy, d.shape
	if shape.rest ~= nil then
		if shape.drawn ~= nil then
			local alpha = clamp(pull / shape.drawnPull, 0, 1)
			for _, name in ipairs(LIMB_BONES) do setBone(component, name, kismet_math_library:TLerp(shape.rest[name], shape.drawn[name], alpha, 0)) end
		else -- the first draw of a bow, until the game's own full draw has been seen
			for _, name in ipairs({ "Bow_Up02", "Bow_Low02" }) do
				local rest = shape.rest[name]
				local p, bend = rest.Translation, math.min(pull, 31)
				setBone(component, name, kismet_math_library:MakeTransform(uevrUtils.vector(p.X - 0.09 * bend, p.Y, p.Z * (1 - 0.0005 * bend)),
					kismet_math_library:Quat_Rotator(rest.Rotation), vec(ONE)))
			end
		end
	end
	local forward = unit(sub(restPoint, nock))
	local pitch, yaw = anglesTo(forward)
	setBone(component, STRING_BONE, kismet_math_library:MakeTransform(vec(nock), kismet_math_library:Quat_Rotator(d.stringRotation), vec(ONE)))
	setBone(component, ARROW_BONE, kismet_math_library:MakeTransform(vec(along(nock, forward, ARROW_AHEAD)), uevrUtils.rotator(pitch, yaw, 0), vec(ONE)))
end

-- ---------------------------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------------------------
local draw = nil        -- the string is in the right hand
function M.isDrawing() return draw ~= nil end
local nearString = false
local bowHeld = false
local wantDraw = false  -- trigger pressed on the string: the next tick starts the draw
local triggerDown, sendTrigger = false, false
local triggerSpent = false
local pending = nil     -- let go: { at, dir, start, strength, known }, waiting for the arrow
local flying = nil      -- { actor, movement, velocity, gameDir, at }

local aim = nil         -- while the bow is out: { start, dir, landing }
local reticuleOurs, reticuleAt = false, 0

local function shotSpeed(owner, pull)
	if pull == nil then return POWER_SPEED end
	local speed = owner.WeaponHoldTotalDuration > 0 and POWER_SPEED or BASIC_SPEED
	return speed * (settings.strength and clamp(pull / settings.fullPull, MIN_STRENGTH, 1) or 1)
end

local traceHit = nil
-- follows the arrow's path to the first thing it hits
local function landingPoint(start, dir, speed, ignore)
	local world = uevrUtils.get_world()
	if world == nil then return nil end
	if traceHit == nil then traceHit = uevrUtils.get_struct_object("ScriptStruct /Script/Engine.HitResult") end
	local from = start
	for _, t in ipairs(PATH_TIMES) do
		local fall = math.max(0, t - GRAVITY_DELAY_S)
		local to = along(start, dir, speed * t)
		to.Z = to.Z - 0.5 * GRAVITY * fall * fall
		if kismet_system_library:LineTraceSingle(world, vec(from), vec(to), 0, false, ignore, 0, traceHit, true, zero_color, zero_color, 1.0) then
			return copyVec(traceHit.Location)
		end
		from = to
	end
	return from
end

local function setAim(owner, start, dir, pull)
	aim = { start = start, dir = dir, landing = settings.reticule and landingPoint(start, dir, shotSpeed(owner, pull), { pawn, owner }) or nil }
end

-- the reticule lib traces from here: from just ahead of the bow to the landing point
local function reticuleOrigin()
	if aim == nil or aim.landing == nil then return nil, nil end
	local way = sub(aim.landing, aim.start)
	local dir = unit(way)
	local pitch, yaw = anglesTo(dir)
	local from = along(aim.start, dir, math.min(60, vlen(way) * 0.5))
	return kismet_math_library:MakeVector(from.X, from.Y, from.Z), uevrUtils.rotator(pitch, yaw, 0) -- the lib calculates with it, a struct from vec() cannot
end

-- the lib goes back to its saved target method whenever it makes the reticule anew, hence the repeat
local function updateReticule(wanted)
	local now = os.clock()
	if wanted then
		if reticuleOurs and now - reticuleAt < RETICULE_ASSERT_S then return end
		if not reticuleOurs then reticule.registerCustomTargetCallback(reticuleOrigin) end
		reticuleOurs, reticuleAt = true, now
		reticule.setTargetMethod(reticule.ReticuleTargetMethod.CUSTOM)
	elseif reticuleOurs then
		reticuleOurs = false
		reticule.setTargetMethod(reticule.ReticuleTargetMethod.CAMERA)
	end
end

local function logReticule()
	local component, eye = uevrUtils.getValid(reticule.getComponent()), controllers.getControllerLocation(2)
	if component == nil or eye == nil or aim == nil or aim.landing == nil then log("reticule: none") return end
	local a, b = unit(sub(component:K2_GetComponentLocation(), eye)), unit(sub(aim.landing, eye))
	log(string.format("reticule %.1f deg from the landing point, %.1f m away", math.deg(math.acos(clamp(a.X * b.X + a.Y * b.Y + a.Z * b.Z, -1, 1))), vlen(sub(aim.landing, aim.start)) / 100))
end

local function beginDraw(bow)
	local component = getCopy(bow)
	if component == nil then return end
	local rotation = bow.RelativeRotation
	draw = {
		bow = bow, owner = bow:GetOwner(), copy = component, arrow = findArrow(bow), shape = shapeOf(bow),
		loc = copyVec(bow.RelativeLocation), rot = { rotation.Pitch, rotation.Yaw, rotation.Roll }, scale = copyVec(bow.RelativeScale3D),
		stringRotation = bow:GetSocketTransform(fname(STRING_BONE), COMPONENT_SPACE).Rotation,
		pull = 0, dirs = {}, at = os.clock(), lastTick = 0, idleSince = nil, repressUntil = 0,
	}
	component:CopyPoseFromSkeletalComponent(bow)
	bow:SetHiddenInGame(true, false)
	component:SetHiddenInGame(false, false)
	if draw.arrow ~= nil then draw.arrow:K2_AttachToComponent(component, fname(ARROW_SOCKET), 2, 2, 1, false) end
	if hand.locals ~= nil then
		draw.posed = true
		physicalThrow.startHandPose(hand.locals)
	end
	pulse(Handed.Right, 0.05, 0.5)
	log("string taken")
end

local function endDraw()
	local d = draw
	draw, sendTrigger = nil, false
	if d == nil then return end
	if uevrUtils.getValid(d.bow) ~= nil then
		d.bow:SetHiddenInGame(false, false)
		d.bow:K2_SetRelativeLocationAndRotation(vec(d.loc), uevrUtils.rotator(d.rot[1], d.rot[2], d.rot[3]), false, reusable_hit_result, false)
		if d.arrow ~= nil and uevrUtils.getValid(d.arrow) ~= nil then d.arrow:K2_AttachToComponent(d.bow, fname(ARROW_SOCKET), 2, 2, 1, false) end
	end
	if uevrUtils.getValid(d.copy) ~= nil then d.copy:SetHiddenInGame(true, false) end
	physicalThrow.stopHandPose()
end

local function cancelAttack()
	for _, ability in ipairs(uevrUtils.find_all_instances(ABILITY_CLASS, false) or {}) do
		if ability.bIsActive == true and string.find(ability:get_full_name(), "2HBow", 1, true) then
			ability:SetCanBeCanceled(true)
			ability:K2_CancelAbility()
			log("string let down, attack cancelled: active now " .. tostring(ability.bIsActive))
		end
	end
end

local function updateTrigger(d, montage, now)
	local pressing = montage ~= nil and string.find(montage, "_Press", 1, true) ~= nil
	d.pressing = pressing
	if sendTrigger and d.pull < LET_DOWN_PULL then
		sendTrigger = false
		log(string.format("string eased back to %.1f cm, game drawing %s", d.pull, tostring(pressing)))
		if pressing then guard("cancelAttack", cancelAttack) end
	elseif not sendTrigger and d.pull >= settings.startPull then
		-- not while the game is still reloading: it would remember the press and shoot by itself later
		if isLoaded(d.arrow, montage) then
			sendTrigger = true
			d.idleSince = nil
		end
	end
	-- held, but the game has not started to draw: let go for a moment and press again
	if sendTrigger and montage == nil then
		d.idleSince = d.idleSince or now
		if now - d.idleSince > REPRESS_AFTER_S then
			d.repressUntil, d.idleSince = now + REPRESS_FOR_S, now + REPRESS_FOR_S
			log("the game has not started to draw, pressing again")
		end
	else
		d.idleSince = nil
	end
	if pressing and not d.posed then
		d.posed = true
		physicalThrow.startHandPose()
	end
end

-- out of stamina the game looses the arrow by itself: it flies along the bow like any other, and the string is out of the hand
local function gameLetGo(d)
	log(string.format("the game let go (out of stamina): pull %.1f cm, hand on the string %.2f s", d.pull, os.clock() - d.at))
	if d.dir ~= nil then
		local strength = settings.strength and clamp(d.pull / settings.fullPull, MIN_STRENGTH, 1) or 1
		-- seen a frame late, the arrow may be out already: told from older ones by its age
		pending = { at = os.clock(), dir = d.dir, start = d.start, strength = strength, pull = d.pull, known = {}, maxAge = 0.2 }
	end
	triggerSpent = true
	endDraw()
end

local function updateDraw()
	local d, now = draw, os.clock()
	local bow = uevrUtils.getValid(d.bow)
	local parent = bow ~= nil and bow.AttachParent or nil
	local fingers = fingersLocation()
	if parent == nil or fingers == nil or getBow() == nil then endDraw() return end
	local montage = bowMontage(bow)
	guard("updateReload", updateReload, d.owner, d.arrow, montage)
	if d.pressing and sendTrigger and montage ~= nil and string.find(montage, "Release", 1, true) ~= nil then gameLetGo(d) return end
	learnShape(bow, d.owner, montage)
	guard("learnHand", learnHand, bow, d.owner, montage)

	-- the bow as the left hand holds it, and the string hand in its space
	local held = kismet_math_library:MakeTransform(vec(d.loc), uevrUtils.rotator(d.rot[1], d.rot[2], d.rot[3]), vec(d.scale))
	local parentWorld = parent:K2_GetComponentToWorld()
	local heldWorld = kismet_math_library:ComposeTransforms(held, parentWorld)
	local stringHand = copyVec(kismet_math_library:InverseTransformLocation(heldWorld, vec(fingers)))
	local brace = vlen(sub(restPoint, STRING_REST))
	local pull = vlen(sub(restPoint, stringHand)) - brace
	if stringHand.X > restPoint.X then pull = 0 end -- in front of the bow

	-- turned about the left hand (the parent's origin) so that the arrow points from the string hand through the bow
	local world = heldWorld
	if settings.align and pull > 0 then
		local pivot = kismet_math_library:InverseTransformLocation(held, uevrUtils.vector(0, 0, 0))
		local weight = clamp(pull / ALIGN_OVER, 0, 1)
		local rest, turned = restPoint, nil
		for _ = 1, 2 do
			local pitch, yaw = anglesTo(unit(sub(rest, stringHand)))
			if math.abs(pitch) > MAX_ALIGN_DEG or math.abs(yaw) > MAX_ALIGN_DEG then turned = nil break end
			local turn = uevrUtils.rotator(pitch * weight, yaw * weight, 0)
			local p = kismet_math_library:GreaterGreater_VectorRotator(pivot, turn)
			turned = kismet_math_library:MakeTransform(uevrUtils.vector(pivot.X - p.X, pivot.Y - p.Y, pivot.Z - p.Z), turn, vec(ONE))
			rest = copyVec(kismet_math_library:TransformLocation(turned, vec(restPoint)))
		end
		if turned ~= nil then
			local rel = kismet_math_library:ComposeTransforms(turned, held)
			bow:K2_SetRelativeLocationAndRotation(rel.Translation, kismet_math_library:Quat_Rotator(rel.Rotation), false, reusable_hit_result, false)
			world = kismet_math_library:ComposeTransforms(rel, parentWorld)
			stringHand = copyVec(kismet_math_library:InverseTransformLocation(world, vec(fingers)))
		end
	end

	local back = unit(sub(stringHand, restPoint))
	local nock = pull > 0 and along(restPoint, back, brace + math.min(pull, MAX_STRING_PULL)) or STRING_REST
	poseCopy(d, nock, math.max(pull, 0))

	-- the aim: averaged over the last few ticks, letting go of the trigger twitches the hand
	d.start = copyVec(kismet_math_library:TransformLocation(world, vec(restPoint)))
	local nockWorld = kismet_math_library:TransformLocation(world, vec(nock))
	table.insert(d.dirs, unit(sub(d.start, nockWorld)))
	if #d.dirs > 4 then table.remove(d.dirs, 1) end
	local sum = { X = 0, Y = 0, Z = 0 }
	for _, dir in ipairs(d.dirs) do sum = along(sum, dir, 1) end
	d.dir = unit(sum)
	if settings.pitchTrim ~= 0 then
		local horizontal = math.sqrt(d.dir.X * d.dir.X + d.dir.Y * d.dir.Y)
		if horizontal > 0.001 then
			local pitch = clamp(math.atan(d.dir.Z, horizontal) + math.rad(settings.pitchTrim), -1.5, 1.5)
			local scale = math.cos(pitch) / horizontal
			d.dir = { X = d.dir.X * scale, Y = d.dir.Y * scale, Z = math.sin(pitch) }
		end
	end
	d.pull = pull
	guard("setAim", setAim, d.owner, d.start, d.dir, math.max(pull, 0)) -- a failing reticule must not drop the string
	updateTrigger(d, montage, now)

	-- the string's tension
	local step = math.floor(clamp(pull, 0, settings.fullPull) / 4)
	if step ~= d.step then
		if d.step ~= nil and step > d.step then pulse(Handed.Right, 0.02, 0.15 + 0.35 * pull / settings.fullPull) end
		d.step = step
	end
	local full = pull >= settings.fullPull and d.owner.WeaponHoldTotalDuration > 0
	if full and not d.full then pulse(Handed.Right, 0.08, 0.9) pulse(Handed.Left, 0.08, 0.6) end
	d.full = full
end

-- on the trigger's release, in the input callback: the arrow appears within the same frame
local function letGo()
	local d = draw
	if d == nil then return end
	if sendTrigger and d.pressing and d.dir ~= nil then
		local strength = settings.strength and clamp(d.pull / settings.fullPull, MIN_STRENGTH, 1) or 1
		pending = { at = os.clock(), dir = d.dir, start = d.start, strength = strength, pull = d.pull, known = {} }
		for _, actor in ipairs(uevrUtils.find_all_instances(PROJECTILE_CLASS, false) or {}) do pending.known[actor:get_address()] = true end
		pulse(Handed.Left, 0.06, 0.8)
	end
	guard("logReticule", logReticule)
	log(string.format("let go: pull %.1f cm, game drawing %s, power %s, hand on the string %.2f s", d.pull, tostring(d.pressing),
		tostring(d.owner.WeaponHoldTotalDuration > 0), os.clock() - d.at))
	endDraw()
end

-- the game's own trigger shot, away from the string: along the bow too, where the reticule shows it
local function letGoAway()
	local bow = getBow()
	local montage = bow ~= nil and bowMontage(bow) or nil
	if aim == nil or montage == nil or string.find(montage, "_Press", 1, true) == nil then return end
	pending = { at = os.clock(), dir = aim.dir, start = aim.start, strength = 1, pull = 0, known = {} }
	for _, actor in ipairs(uevrUtils.find_all_instances(PROJECTILE_CLASS, false) or {}) do pending.known[actor:get_address()] = true end
end

local function steer(actor, p)
	local movement = uevrUtils.getValid(actor.ALProjectileMovementComponent)
	if movement == nil then log("arrow without a movement component, game shot") return end
	local gameVelocity = copyVec(movement.Velocity)
	local gameSpeed = vlen(gameVelocity)
	if gameSpeed < 1 then gameSpeed = movement.InitialSpeed end
	local speed = gameSpeed * p.strength
	local velocity = vec({ X = p.dir.X * speed, Y = p.dir.Y * speed, Z = p.dir.Z * speed })
	movement.bIsHomingProjectile = false
	actor:K2_SetActorLocationAndRotation(vec(p.start), kismet_math_library:Conv_VectorToRotator(velocity), false, reusable_hit_result, true)
	movement.Velocity = velocity
	shotAt, reloadTries = p.at, 0
	flying = { actor = actor, movement = movement, velocity = copyVec(velocity), gameDir = unit(gameVelocity), at = os.clock() }
	configui.setLabel("pb_last", string.format("Last arrow: %.0f cm pull -> %.0f m/s", p.pull, speed / 100))
	log(string.format("arrow %s after %.0f ms: game %.0f cm/s (%.2f %.2f %.2f) -> %.0f cm/s (%.2f %.2f %.2f)", actor:get_fname():to_string(), (os.clock() - p.at) * 1000,
		gameSpeed, flying.gameDir.X, flying.gameDir.Y, flying.gameDir.Z, speed, p.dir.X, p.dir.Y, p.dir.Z))
end

local function findArrowInFlight()
	local p = pending
	if p == nil then return end
	if os.clock() - p.at > LAUNCH_WAIT_S then
		pending = nil
		log("no arrow came")
		return
	end
	for _, actor in ipairs(uevrUtils.find_all_instances(PROJECTILE_CLASS, false) or {}) do
		if not p.known[actor:get_address()] and (p.maxAge == nil or actor:GetGameTimeSinceCreation() < p.maxAge) then
			local owner = actor:GetOwner()
			if owner ~= nil and owner:get_address() == pawn:get_address() and string.find(actor:get_full_name(), "Arrow", 1, true) and actor:HasBeenLaunched() then
				pending = nil
				steer(actor, p)
				return
			end
		end
	end
end

-- the game writing its own velocity again right after the launch: ours goes back; any other change is a hit
local function holdVelocity()
	local f = flying
	if f == nil then return end
	if os.clock() - f.at > REAPPLY_S or uevrUtils.getValid(f.actor) == nil or f.actor.bActorIsBeingDestroyed == true or uevrUtils.getValid(f.movement) == nil then
		flying = nil
		return
	end
	local v = f.movement.Velocity
	if vlen(v) < 1 then flying = nil return end
	local dir, ours = unit(v), unit(f.velocity)
	local gameDot = dir.X * f.gameDir.X + dir.Y * f.gameDir.Y + dir.Z * f.gameDir.Z
	local ourDot = dir.X * ours.X + dir.Y * ours.Y + dir.Z * ours.Z
	if gameDot > 0.9998 and ourDot < 0.9995 then
		f.movement.Velocity = vec(f.velocity)
		log("the game wrote its own velocity again, ours put back")
	end
end

local function updateRestAim(bow)
	local world = bow:K2_GetComponentToWorld()
	setAim(bow:GetOwner(), copyVec(kismet_math_library:TransformLocation(world, vec(restPoint))),
		copyVec(kismet_math_library:TransformDirection(world, uevrUtils.vector(1, 0, 0))), nil)
end

local function updateNear(bow)
	local fingers = fingersLocation()
	local near = false
	if fingers ~= nil then
		local p = kismet_math_library:InverseTransformLocation(bow:K2_GetComponentToWorld(), vec(fingers))
		local z = math.max(0, math.abs(p.Z - STRING_REST.Z) - STRING_REACH_Z)
		near = vlen({ X = p.X - STRING_REST.X, Y = p.Y - STRING_REST.Y, Z = z }) <= settings.reach
	end
	if near and not nearString then pulse(Handed.Right, 0.03, 0.25) end
	nearString = near
end

local function abort()
	guard("endDraw", endDraw)
	nearString, wantDraw, pending, flying = false, false, nil, nil
end

uevrUtils.registerPreEngineTickCallback(function()
	if uevrUtils.getValid(pawn) == nil then return end
	guard("findArrowInFlight", findArrowInFlight)
	guard("holdVelocity", holdVelocity)
	guard("updateReticule", updateReticule, settings.reticule and settings.enabled and bowHeld)
	if draw ~= nil then
		local _, ok = guard("updateDraw", updateDraw)
		if not ok then abort() end
		return
	end
	local bow = settings.enabled and guard("getBow", getBow) or nil
	bowHeld = bow ~= nil
	if bow == nil then
		nearString, wantDraw, aim = false, false, nil
		shotAt = nil
		if gameReloadRate ~= nil then guard("setReloadRate", setReloadRate, nil) end -- other weapons reload at their own speed
		if copy ~= nil then guard("removeCopy", removeCopy) copy = nil end
		return
	end
	guard("updateRestAim", updateRestAim, bow)
	guard("learn", function()
		local owner, montage = bow:GetOwner(), bowMontage(bow)
		guard("updateReload", updateReload, owner, findArrow(bow), montage)
		learnShape(bow, owner, montage)
		learnHand(bow, owner, montage)
	end)
	if wantDraw then
		wantDraw = false
		local _, ok = guard("beginDraw", beginDraw, bow)
		if not ok then abort() end
	else
		guard("updateNear", updateNear, bow)
	end
end, TICK_PRIORITY)

-- the arrow is caught in the frame it appears, before it is drawn at the game's position
uevrUtils.registerPostCalculateStereoViewCallback(function()
	if pending ~= nil then guard("findArrowInFlight", findArrowInFlight) end
end)

uevrUtils.registerOnPreInputGetStateCallback(function(retval, user_index, state)
	local value = state.Gamepad.bRightTrigger
	local was = triggerDown
	if triggerDown then triggerDown = value > TRIGGER_UP else triggerDown = value > TRIGGER_DOWN end
	if triggerSpent then -- still held after the game let go: not a new draw until it is pressed again
		if triggerDown then state.Gamepad.bRightTrigger = 0 return end
		triggerSpent = false
	end
	if triggerDown and not was and nearString and draw == nil then wantDraw = true end
	if was and not triggerDown then
		wantDraw = false
		if draw ~= nil then
			local _, ok = guard("letGo", letGo)
			if not ok then abort() end
			state.Gamepad.bRightTrigger = 0
			return
		elseif bowHeld and settings.away then
			guard("letGoAway", letGoAway)
		end
	end
	if draw ~= nil or wantDraw then
		state.Gamepad.bRightTrigger = (sendTrigger and draw ~= nil and os.clock() >= draw.repressUntil) and 255 or 0
	elseif nearString and value > 0 and not triggerDown then
		state.Gamepad.bRightTrigger = 0 -- half pressed on the string: not a shot yet
	elseif bowHeld and not settings.away then
		state.Gamepad.bRightTrigger = 0
	end
end, INPUT_PRIORITY)

uevrUtils.registerPreLevelChangeCallback(function()
	shotAt, gameReloadRate = nil, nil
	draw, copy, pending, flying, aim = nil, nil, nil, nil, nil -- they belong to the old world
	nearString, wantDraw, sendTrigger, bowHeld = false, false, false, false
end)

uevr.params.sdk.callbacks.on_script_reset(function()
	pcall(endDraw)
	pcall(removeCopy)
	pcall(setReloadRate, nil)
end)

return M
