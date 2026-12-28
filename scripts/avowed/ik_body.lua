--[[
Body and legs in IK Arms mode for Avowed (2026-12-28), port of the Outer Worlds 2 ik_full_body.lua.

The third-person character (pawn.Mesh, animated, itself without geometry) exists in first person too. Every outfit piece
is an own child component that follows its pose; all of them share one 486-bone skeleton. In first person the game hides
all pieces but the trousers and boots, and its first-person stance holds the pelvis ~50 cm behind the capsule. For VR:
  * one invisible PoseableMeshComponent on the pawn's root ("leader") copies the game's pose every tick, then the upper
    body is put upright: pelvis over one spot (only its height + rotation come from the animation), the spine straight
    from there up to the IK rig's shoulders, clavicles aimed at the rig's arm joints, upper arms = the rig's.
  * copies of the outfit pieces (everything under CHAR/BODY but the gloves, which are the rig's) follow the leader.
  * neck and forearms are scaled away: the head is the camera, the forearms are the rig's.
  * the game's own trousers and boots are hidden meanwhile; they keep casting their shadow (bCastHiddenShadow).
Unlike in Outer Worlds 2 no helper bone hangs across the elbow or knee; only *_upperArm_half_JNT (half of the upper arm's
turn, a child of the clavicle) has to be set along with the arm.
]]--

local uevrUtils = require('libs/uevr_utils')
local configui = require('libs/configui')
local ik = require('libs/ik')
local ikArms = require('avowed/ik_arms')

local M = {}

local PELVIS, CHEST = "pelvis_JNT", "spine3_JNT"
local SPINE = { "spine1_JNT", "spine2_JNT", "spine3_JNT" } -- parents before children
local CLAVICLES = { "l_shoulder_JNT", "r_shoulder_JNT" }
local ARMS = { -- the upper arm first
	{ "l_upperArm_JNT", "l_ArmUpper_TwistTop_JNT", "l_ArmUpper_TwistMid_JNT", "l_ArmUpper_TwistLow_JNT" },
	{ "r_upperArm_JNT", "r_ArmUpper_TwistTop_JNT", "r_ArmUpper_TwistMid_JNT", "r_ArmUpper_TwistLow_JNT" },
}
local HALF_ARMS = { "l_upperArm_half_JNT", "r_upperArm_half_JNT" }
local HIDDEN_BONES = { "neck1_JNT", "l_lowerArm_JNT", "r_lowerArm_JNT" }
local TICK_PRIORITY = -600 -- after the IK solve (0) and the throw module's hand pose (-500)
local ALWAYS_TICK_POSE_AND_REFRESH_BONES = 0
local RTS_COMPONENT = 2
local SETTLE_S = 0.3       -- a new PoseableMesh re-initialises its bones on its first ticks
local CHECK_S = 0.5        -- outfit change check
local BOUNDS_SCALE = 4.0

local configWidgets = {
	{ widgetType = "checkbox", id = "ikb_enabled", label = "Show My Body And Legs (IK Arms only)", initialValue = false },
	{ widgetType = "slider_float", id = "ikb_body_forward", label = "Body Forward / Back (cm)", speed = 0.1, range = {-30, 30}, initialValue = -10 },
	{ widgetType = "slider_float", id = "ikb_body_up", label = "Chest Height (cm)", speed = 0.1, range = {-20, 20}, initialValue = 0 },
	{ widgetType = "text", id = "ikb_status", label = "Body: -" },
}
function M.getConfigurationWidgets() return configWidgets end

local settings = { enabled = false, forward = -10, up = 0 }
configui.onCreateOrUpdate("ikb_enabled", function(value) if value ~= nil then settings.enabled = value == true end end)
configui.onCreateOrUpdate("ikb_body_forward", function(value) if type(value) == "number" then settings.forward = value end end)
configui.onCreateOrUpdate("ikb_body_up", function(value) if type(value) == "number" then settings.up = value end end)

local fnames = {}
local function fname(s)
	if fnames[s] == nil then fnames[s] = uevrUtils.fname_from_string(s) end
	return fnames[s]
end

local function addressOf(object)
	local ok, address = pcall(function() return object:get_address() end)
	return ok and address or nil
end

local lastStatus = nil
local function setStatus(text)
	if lastStatus == text then return end
	lastStatus = text
	configui.setLabel("ikb_status", "Body: " .. text)
	uevr.params.functions.log_info("[ik_body] " .. text)
end

local leader = nil           -- the posed, invisible PoseableMeshComponent
local parts = {}             -- { comp, key = asset name, name, materials = { address, ... } }
local ref = nil              -- [bone] = { t = component space reference transform, x, y, z }
local halfOffset = {}        -- [side] = the half bone relative to the upper arm, reference pose
local upperLocal = {}        -- [side] = the upper arm relative to the clavicle, reference pose
local sourceAddress = nil
local builtAt, nextCheck = 0, 0
local visible = false
local hiddenOriginals = {}   -- [address] = the game's own piece, hidden by us
local originals = {}         -- the game's pieces the copies were made from
local rigShoulders = nil

-- ---------------------------------------------------------------------------------------------
-- When
-- ---------------------------------------------------------------------------------------------
local function getSource()
	local pawn = uevr.api:get_local_pawn(0)
	if pawn == nil or pawn.FirstPersonSkelMesh == nil or pawn.BP_GetIsFirstPerson == nil then return nil, nil end
	return pawn, uevrUtils.getValid(pawn.Mesh)
end

local function isWanted(pawn)
	return settings.enabled and ikArms.isIKMode() and pawn:BP_GetIsFirstPerson() == true
end

-- a montage rule, swimming or a ladder shows the game's own arms or hides the IK rig; a cutscene has its own body
local function rigIsAway()
	local call = uevrUtils.executeUEVRCallbacksWithPriorityBooleanResult
	return uevrUtils.isInCutscene() == true or call("is_hands_hidden") == true
		or call("is_pawn_arms_hidden") == false or call("is_pawn_body_hidden") == false
end

-- ---------------------------------------------------------------------------------------------
-- Building the copies
-- ---------------------------------------------------------------------------------------------
-- the outfit pieces on the body: { comp, asset, key, name }
local function readPieces(source)
	local list = {}
	for _, child in ipairs(source.AttachChildren or {}) do
		local asset = child ~= nil and child.SkeletalMesh or nil
		if asset ~= nil then
			local name = asset:get_full_name()
			if name:find("/CHAR/BODY/", 1, true) and not name:find("/GLOVES/", 1, true) then
				list[#list + 1] = { comp = child, asset = asset, key = name, name = name:match("([^%.]+)$") or name }
			end
		end
	end
	return list
end

local function showOriginals()
	for _, comp in pairs(hiddenOriginals) do
		if uevrUtils.getValid(comp) ~= nil then comp:SetHiddenInGame(false, false) end
	end
	hiddenOriginals = {}
end

-- the game can show them again at any time (outfit change, camera change)
local function hideOriginals()
	for _, comp in ipairs(originals) do
		if uevrUtils.getValid(comp) ~= nil and comp.bHiddenInGame ~= true then
			comp:SetHiddenInGame(true, false)
			hiddenOriginals[addressOf(comp)] = comp
		end
	end
end

local function setVisible(value)
	if value then hideOriginals() end
	if visible == value then return end
	visible = value
	for _, part in ipairs(parts) do
		if uevrUtils.getValid(part.comp) ~= nil then part.comp:SetVisibility(value, false) end
	end
	if not value then showOriginals() end
end

local function destroyCopies()
	for _, part in ipairs(parts) do
		if uevrUtils.getValid(part.comp) ~= nil then uevrUtils.destroyComponent(part.comp, true, false) end
	end
	if uevrUtils.getValid(leader) ~= nil then uevrUtils.destroyComponent(leader, true, false) end
	leader, parts, visible = nil, {}, false
end

local function release()
	if sourceAddress == nil then return end
	setVisible(false)
	destroyCopies()
	sourceAddress, originals, rigShoulders = nil, {}, nil
end

local function newCopy(pawn, asset)
	local comp = uevrUtils.create_component_of_class("Class /Script/Engine.PoseableMeshComponent")
	if comp == nil then return nil end
	comp:SetVisibility(false, false)
	comp:SetSkinnedAssetAndUpdate(asset, true)
	comp:K2_AttachTo(pawn.RootComponent, fname(""), 0, false)
	comp.RelativeRotation = uevrUtils.rotator(0, 0, 0)
	comp.VisibilityBasedAnimTickOption = ALWAYS_TICK_POSE_AND_REFRESH_BONES
	comp.BoundsScale = BOUNDS_SCALE
	comp:SetCastShadow(false) -- it would be a shadow without head and arms
	return comp
end

-- reference pose in component space, composed from the skeleton's local one
local function readReference(source)
	local result = {}
	local function get(bone)
		if result[bone] ~= nil then return result[bone].t end
		local index = source:GetBoneIndex(fname(bone))
		if index < 0 then error("no bone " .. bone) end
		local t = source:GetRefPoseTransform(index)
		if index > 0 then
			t = kismet_math_library:ComposeTransforms(t, get(source:GetParentBone(fname(bone)):to_string()))
		end
		result[bone] = { t = t, x = t.Translation.X, y = t.Translation.Y, z = t.Translation.Z }
		return t
	end
	get(PELVIS)
	for _, bone in ipairs(SPINE) do get(bone) end
	for side, bone in ipairs(CLAVICLES) do
		local clavicle, upper, half = get(bone), get(ARMS[side][1]), get(HALF_ARMS[side])
		upperLocal[side] = kismet_math_library:ComposeTransforms(upper, kismet_math_library:InvertTransform(clavicle))
		halfOffset[side] = kismet_math_library:ComposeTransforms(half, kismet_math_library:InvertTransform(upper))
	end
	return result
end

local function build(pawn, source)
	setVisible(false)
	destroyCopies()
	sourceAddress = addressOf(source)
	ref = readReference(source)
	leader = newCopy(pawn, source.SkeletalMesh)
	builtAt = os.clock()
end

-- a weapon swap gives the bare skin a new dynamic material: only the changed ones are set, the copy stays
local function updateMaterials(part, comp)
	local materials = comp:GetMaterials() or {}
	for i = 1, #materials do
		local address = addressOf(materials[i])
		if part.materials[i] ~= address then
			part.materials[i] = address
			part.comp:SetMaterial(i - 1, materials[i])
		end
	end
end

-- brings the copies in line with the outfit; pieces that are still worn keep theirs
local function updateOutfit(pawn, source)
	local pieces = readPieces(source)
	local old, new, changed = parts, {}, false
	originals = {}
	for _, piece in ipairs(pieces) do
		originals[#originals + 1] = piece.comp
		local part = nil
		for i, candidate in ipairs(old) do
			if candidate.key == piece.key and uevrUtils.getValid(candidate.comp) ~= nil then part = table.remove(old, i) break end
		end
		if part == nil then
			local comp = newCopy(pawn, piece.asset)
			if comp ~= nil then
				comp:SetLeaderPoseComponent(leader, true, false)
				part = { comp = comp, key = piece.key, name = piece.name, materials = {} }
				changed = true
			end
		end
		if part ~= nil then
			updateMaterials(part, piece.comp)
			new[#new + 1] = part
		end
	end
	parts = new
	if #old > 0 then changed = true end
	if not changed then return end
	if visible then
		for _, part in ipairs(parts) do part.comp:SetVisibility(true, false) end
	end
	for _, part in ipairs(old) do
		if uevrUtils.getValid(part.comp) ~= nil then uevrUtils.destroyComponent(part.comp, true, false) end
	end
	local names = {}
	for _, part in ipairs(parts) do names[#names + 1] = part.name end
	uevr.params.functions.log_info("[ik_body] outfit: " .. table.concat(names, ", "))
end

-- ---------------------------------------------------------------------------------------------
-- Posing
-- ---------------------------------------------------------------------------------------------
local one, tiny = nil, nil

local function setBone(bone, transform, space)
	leader:SetBoneTransformByName(fname(bone), transform, space or EBoneSpaces.ComponentSpace)
end

local function place(bone, x, y, z)
	local t = ref[bone].t
	t.Translation = uevrUtils.vector(x, y, z)
	setBone(bone, t)
end

-- clavicle at x, y, z, turned so that it points at the upper arm joint (a shoulder pushed forward / raised)
local function placeClavicle(side, x, y, z, tx, ty, tz)
	local bone = CLAVICLES[side]
	local c, a = ref[bone], ref[ARMS[side][1]]
	local ux, uy, uz = a.x - c.x, a.y - c.y, a.z - c.z
	local vx, vy, vz = tx - x, ty - y, tz - z
	local lengths = math.sqrt(ux * ux + uy * uy + uz * uz) * math.sqrt(vx * vx + vy * vy + vz * vz)
	local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
	local sine = math.sqrt(nx * nx + ny * ny + nz * nz)
	if lengths < 1 or sine < 0.0001 * lengths then place(bone, x, y, z) return end
	local angle = math.deg(math.atan(sine, ux * vx + uy * vy + uz * vz))
	local turn = kismet_math_library:RotatorFromAxisAndAngle(uevrUtils.vector(nx / sine, ny / sine, nz / sine), angle)
	c.t.Translation = uevrUtils.vector(0, 0, 0)
	setBone(bone, kismet_math_library:ComposeTransforms(c.t, kismet_math_library:MakeTransform(uevrUtils.vector(x, y, z), turn, one)))
end

local function pose(pawn, source, rig)
	if one == nil then one, tiny = uevrUtils.vector(1, 1, 1), uevrUtils.vector(0.001, 0.001, 0.001) end
	local root = pawn.RootComponent
	local loc, yaw = root:K2_GetComponentLocation(), math.rad(root:K2_GetComponentRotation().Yaw)
	local c, s = math.cos(yaw), math.sin(yaw)
	local function toRoot(p)
		local dx, dy = p.X - loc.X, p.Y - loc.Y
		return dx * c + dy * s, -dx * s + dy * c, p.Z - loc.Z
	end

	-- the rig: clavicles (kept while implausible, e.g. a rig that is just being built) and upper arms
	local shoulders = {}
	for side, bone in ipairs(CLAVICLES) do
		local x, y, z = toRoot(rig:GetSocketLocation(fname(bone)))
		shoulders[side] = { x = x, y = y, z = z }
	end
	if math.abs(shoulders[1].x) < 100 and math.abs(shoulders[1].z) < 200 then rigShoulders = shoulders end
	if rigShoulders == nil then return false end
	local arms = {}
	for side, bones in ipairs(ARMS) do
		arms[side] = {}
		for i, bone in ipairs(bones) do arms[side][i] = rig:GetBoneTransformByName(fname(bone), EBoneSpaces.WorldSpace) end
	end

	-- component origin: on the floor, with the reference shoulders under the rig's
	local l, r, refL, refR = rigShoulders[1], rigShoulders[2], ref[CLAVICLES[1]], ref[CLAVICLES[2]]
	local floorZ = source:K2_GetComponentLocation().Z - loc.Z
	local ox = (l.x + r.x) / 2 - (refL.x + refR.x) / 2 + settings.forward
	local oy = (l.y + r.y) / 2 - (refL.y + refR.y) / 2
	leader:K2_SetRelativeLocation(uevrUtils.vector(ox, oy, floorZ), false, reusable_hit_result, false)
	for _, part in ipairs(parts) do
		if part.x == nil or math.abs(part.x - ox) + math.abs(part.y - oy) + math.abs(part.z - floorZ) > 0.02 then
			part.comp:K2_SetRelativeLocation(uevrUtils.vector(ox, oy, floorZ), false, reusable_hit_result, false)
			part.x, part.y, part.z = ox, oy, floorZ
		end
	end

	leader:CopyPoseFromSkeletalComponent(source)

	-- pelvis: height + rotation of the animation (crouch, steps), but always over the same spot
	local pelvis = source:GetSocketTransform(fname(PELVIS), RTS_COMPONENT)
	local pelvisZ = pelvis.Translation.Z
	pelvis.Translation = uevrUtils.vector(ref[PELVIS].x, ref[PELVIS].y, pelvisZ)
	setBone(PELVIS, pelvis)

	-- spine: upright, spread between the pelvis and the rig's shoulder height
	local chestZ = (l.z + r.z) / 2 - floorZ - ((refL.z + refR.z) / 2 - ref[CHEST].z) + settings.up
	local stretch = (chestZ - pelvisZ) / (ref[CHEST].z - ref[PELVIS].z)
	for _, bone in ipairs(SPINE) do
		local b = ref[bone]
		place(bone, b.x, b.y, pelvisZ + (b.z - ref[PELVIS].z) * stretch)
	end

	for side, bone in ipairs(CLAVICLES) do
		local x, y, z = toRoot(arms[side][1].Translation)
		placeClavicle(side, ref[bone].x, rigShoulders[side].y - oy, rigShoulders[side].z - floorZ + settings.up, x - ox, y - oy, z - floorZ)
		for i, armBone in ipairs(ARMS[side]) do setBone(armBone, arms[side][i], EBoneSpaces.WorldSpace) end
		-- half way between the arm at rest on this clavicle and the arm
		local clavicle = leader:GetBoneTransformByName(fname(bone), EBoneSpaces.WorldSpace)
		local rest = kismet_math_library:ComposeTransforms(upperLocal[side], clavicle)
		local turn = kismet_math_library:RLerp(kismet_math_library:Quat_Rotator(rest.Rotation), kismet_math_library:Quat_Rotator(arms[side][1].Rotation), 0.5, true)
		setBone(HALF_ARMS[side], kismet_math_library:ComposeTransforms(halfOffset[side],
			kismet_math_library:MakeTransform(arms[side][1].Translation, turn, one)), EBoneSpaces.WorldSpace)
	end
	for _, bone in ipairs(HIDDEN_BONES) do leader:SetBoneScaleByName(fname(bone), tiny, EBoneSpaces.ComponentSpace) end
	return true
end

-- ---------------------------------------------------------------------------------------------
-- Tick
-- ---------------------------------------------------------------------------------------------
local function update()
	local pawn, source = getSource()
	if source == nil or not isWanted(pawn) then
		release()
		setStatus("off")
		return
	end
	if sourceAddress ~= nil and sourceAddress ~= addressOf(source) then release() end -- new pawn

	local now = os.clock()
	if uevrUtils.getValid(leader) == nil then build(pawn, source) nextCheck = 0 end
	if leader == nil then return end
	if now >= nextCheck then
		nextCheck = now + CHECK_S
		updateOutfit(pawn, source)
	end
	if #parts == 0 then setStatus("no outfit found") return end
	if now < builtAt + SETTLE_S then return end

	if rigIsAway() then
		setVisible(false)
		setStatus("hidden (interaction / cutscene)")
		return
	end
	local rig = uevrUtils.getValid(ik.getCurrentMesh(1))
	if rig == nil then return end -- being rebuilt
	if pose(pawn, source, rig) then
		setVisible(true)
		setStatus("shown, " .. #parts .. " pieces")
	end
end

local lastError = nil
local function tick(phase)
	if ikArms.getTickPhase() ~= phase then return end
	local ok, err = pcall(update)
	if not ok and lastError ~= tostring(err) then
		lastError = tostring(err)
		uevr.params.functions.log_error("[ik_body] " .. lastError)
		configui.setLabel("ikb_status", "Body: ERROR " .. lastError)
	end
end
uevrUtils.registerPreEngineTickCallback(function() tick("pre") end, TICK_PRIORITY)
uevrUtils.registerPostEngineTickCallback(function() tick("post") end, TICK_PRIORITY)

uevrUtils.registerPreLevelChangeCallback(function()
	-- the level takes the pawn, its outfit and the copies' owner actors with it
	leader, parts, visible, originals, hiddenOriginals = nil, {}, false, {}, {}
	sourceAddress, rigShoulders = nil, nil
end)

uevr.params.sdk.callbacks.on_script_reset(function() pcall(release) end)

return M
