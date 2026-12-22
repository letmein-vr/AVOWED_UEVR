--[[
Leather straps on the back of the VR shield.

Avowed's shields come in two parts: a static mesh (.../Shield/Shield_Round_02/SM_SHD_RND_02), which is the weapon the
VR hand grips, and a skinned mesh with only the straps (SK_SHD_RND_02 in the same folder), which the game hangs on
pawn.FirstPersonSkelMesh like a glove. The profile hides that arm by hiding its shoulder / upper arm bones, and the
straps go with it, so the VR shield showed bare mounting plates (MCP 2026-12-22).

Here the VR shield gets its own copy of the straps, in the pose the game's arm holds a shield in. In the game the
shield sits on l_Shield_Socket with no offset, so in the copy's space the shield belongs at that socket: attaching the
copy to the shield at the inverse of the socket's transform puts the straps back on their plates. It follows the
shield in Hands and IK mode, and shrinks with it while blocking.

Lives in scripts/avowed/ and is required by main.lua (UEVR runs every .lua in the scripts root by itself).
]]--

local uevrUtils = require('libs/uevr_utils')
local attachments = require('libs/attachments')

local M = {}

local SHIELD_FOLDER_PATTERN = "(/WEAP/Shield/[^/]+/)"
local SHIELD_SOCKET = "l_Shield_Socket"
local COMPONENT_SPACE = 2 -- ERelativeTransformSpace RTS_Component
local PARENT_BONE_SPACE = 3 -- ERelativeTransformSpace RTS_ParentBoneSpace
local CHECK_MS = 250
local SETTLE_SECONDS = 1.0 -- the pose is taken again once the draw animation is over

local straps = { component = nil, shield = nil, shieldAddress = nil, poseAgainAt = nil }

local function meshPath(component, field)
	local mesh = component ~= nil and component[field] or nil
	return mesh ~= nil and mesh:get_full_name() or ""
end

-- the game's strap mesh for this shield: same asset folder (two loadouts can hold two different shields)
local function findGameStraps(shield)
	local folder = string.match(meshPath(shield, "StaticMesh"), SHIELD_FOLDER_PATTERN)
	local arms = uevrUtils.getValid(pawn, {"FirstPersonSkelMesh"})
	if folder == nil or arms == nil or arms.AttachChildren == nil then return nil, nil end
	for _, child in ipairs(arms.AttachChildren) do
		if child ~= nil and child.SkeletalMesh ~= nil and string.find(meshPath(child, "SkeletalMesh"), folder, 1, true) then
			return child, arms
		end
	end
	return nil, nil
end

-- strap copies on this shield, including one left behind by a script reset
local function removeCopies(shield)
	if uevrUtils.getValid(shield) == nil or shield.AttachChildren == nil then return end
	local copies = {}
	for _, child in ipairs(shield.AttachChildren) do
		if child ~= nil and child.SkeletalMesh ~= nil and string.find(meshPath(child, "SkeletalMesh"), "/WEAP/Shield/", 1, true) then
			table.insert(copies, child)
		end
	end
	for _, copy in ipairs(copies) do uevrUtils.destroyComponent(copy, true) end
end

local function remove()
	removeCopies(straps.shield)
	if uevrUtils.getValid(straps.component) ~= nil then uevrUtils.destroyComponent(straps.component, true) end
	straps.component, straps.shield, straps.shieldAddress, straps.poseAgainAt = nil, nil, nil, nil
end

local function pose(component, arms)
	component:CopyPoseFromSkeletalComponent(arms)
	local socketName = uevrUtils.fname_from_string(SHIELD_SOCKET)
	local bone = component:GetBoneTransformByName(arms:GetSocketBoneName(socketName), EBoneSpaces.ComponentSpace)
	local socket = kismet_math_library:ComposeTransforms(arms:GetSocketTransform(socketName, PARENT_BONE_SPACE), bone)
	local rel = kismet_math_library:InvertTransform(socket)
	component:K2_SetRelativeLocationAndRotation(rel.Translation, kismet_math_library:Quat_Rotator(rel.Rotation), false, reusable_hit_result, false)
end

local function build(shield)
	local source, arms = findGameStraps(shield)
	if source == nil then return end -- this shield has none, or the game hasn't made them yet (checked again)
	removeCopies(shield)
	local component = uevrUtils.createPoseableMeshFromSkeletalMesh(source, { useDefaultPose = true })
	if component == nil then return end
	straps.component, straps.shield, straps.shieldAddress = component, shield, shield:get_address()
	straps.poseAgainAt = os.clock() + SETTLE_SECONDS
	component.bUseAttachParentBound = true -- culled with the shield
	component:SetCastShadow(false) -- like the game's own
	component:K2_AttachTo(shield, uevrUtils.fname_from_string(""), 0, false)
	pose(component, arms)
	component:SetVisibility(shield.bVisible == true, false)
	component:SetHiddenInGame(shield.bHiddenInGame == true, false)
end

local function update()
	local shield = attachments.getCurrentGrippedAttachment(Handed.Left)
	if shield ~= nil and not string.find(meshPath(shield, "StaticMesh"), "/WEAP/Shield/", 1, true) then shield = nil end

	if straps.shieldAddress ~= nil and (shield == nil or straps.shieldAddress ~= shield:get_address() or uevrUtils.getValid(straps.component) == nil) then
		remove()
	end
	if shield == nil then return end
	if straps.component == nil then
		build(shield)
	elseif straps.poseAgainAt ~= nil and os.clock() >= straps.poseAgainAt then
		straps.poseAgainAt = nil
		local _, arms = findGameStraps(shield)
		if arms ~= nil then pose(straps.component, arms) end
	end
end

local lastError = nil
local function safeUpdate()
	local ok, err = pcall(update)
	if not ok and err ~= lastError then
		lastError = err
		print("[shield_straps] " .. tostring(err))
	end
end

attachments.registerAttachmentChangeCallback(function(id, hand)
	if hand == Handed.Left then safeUpdate() end
end)
setInterval(CHECK_MS, safeUpdate)

uevrUtils.registerPreLevelChangeCallback(function()
	straps.component, straps.shield, straps.shieldAddress, straps.poseAgainAt = nil, nil, nil, nil -- they belong to the old world
end)

return M
