--!strict
--[[
	Relays each player's movement state to everyone else so their clients can
	animate it. The owning client fires ReplicatedStorage.MovementState with
	(state, variant); we validate and put it on the character as
	NetMoveState / NetMoveVariant attributes, which replicate to all clients.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local remote = ReplicatedStorage:WaitForChild("MovementState") :: RemoteEvent

local VALID_STATES = {
	Default = true,
	WallRun = true,
	WallJump = true,
	Slide = true,
	Dive = true,
}

local VALID_VARIANTS = {
	[""] = true,
	Left = true,
	Right = true,
	Cling = true,
	Feet = true,
	Belly = true,
}

remote.OnServerEvent:Connect(function(player: Player, state: unknown, variant: unknown)
	if typeof(state) ~= "string" or not VALID_STATES[state] then
		return
	end
	if typeof(variant) ~= "string" or not VALID_VARIANTS[variant] then
		return
	end
	local character = player.Character
	if not character then
		return
	end
	character:SetAttribute("NetMoveState", state)
	character:SetAttribute("NetMoveVariant", variant)
end)
