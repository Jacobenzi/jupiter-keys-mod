local mod = RegisterMod("Jupiter Keys", 1)
local sfx = SFXManager()

---------------- settings ----------------
local VOLUME       = 1.0
local PITCH_MIN    = 0.95
local PITCH_MAX    = 1.05
local VOICE_COUNT  = 8      -- JupiterKeyVoice1..8 = 8 separate files in resources/sfx/
local MIN_INTERVAL = 180    -- frames between voice lines of ONE key (30 = 1 s)
local MAX_INTERVAL = 300
local MUTE_VANILLA = true
local HOVER_HEIGHT = 10
local HOVER_BOB    = 2.5
-- Vanilla sounds silenced while any Globin / Gazing Globin exists in the room (any state).
local VANILLA_MUTE_NAMES = { "SOUND_ZOMBIE_WALKER_KID" }
-------------------------------------------

--[[
Purely cosmetic / audio mod. This script never touches npc.Position, Velocity, GridCollisionClass
or AI state. Timing is a pure function of npc.FrameCount and npc.InitSeed (no math.random,
no GetData), so it is rollback-safe. Levitation is sprite frame + sprite offset only.
]]

---------------------------------------------------------------- deterministic hash
local function hash(seed, k)
	local m = 2147483647
	local h = ((seed % m) + k * 40503 + 12345) % m
	h = (h * 48271) % m
	h = (h * 48271 + k) % m
	return h
end

---------------------------------------------------------------- sound pool (audio only)
local POOL = {}
local function loadPool()
	POOL = {}
	for i = 1, VOICE_COUNT do
		local id = Isaac.GetSoundIdByName("JupiterKeyVoice" .. i)
		if type(id) == "number" and id >= 0 then POOL[#POOL + 1] = id end
	end
end
loadPool()

-- Strict round-robin over the channels (IsPlaying() is not reliable for custom sounds).
-- Audio-only counter: it never influences gameplay, so it is safe for rollback / multiplayer.
local nextChannel = 0
local function playVoice(pitch)
	if #POOL == 0 then loadPool() end
	if #POOL == 0 then return end
	nextChannel = nextChannel % #POOL + 1
	sfx:Play(POOL[nextChannel], VOLUME, 0, false, pitch)
end

local MUTE_IDS = {}
for _, name in ipairs(VANILLA_MUTE_NAMES) do
	local id = SoundEffect[name]
	if type(id) == "number" and id >= 0 then MUTE_IDS[#MUTE_IDS + 1] = id end
end

-- Audio-only de-dupe so a re-simulated frame doesn't replay the same line.
local played = {}
local function resetAudioState() played = {} end
mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, resetAudioState)
mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, resetAudioState)

---------------------------------------------------------------- helpers
local function isKey(npc)                    -- Globin (0) and Gazing Globin (1)
	return npc.Type == EntityType.ENTITY_GLOBIN and npc.Variant <= 1
end

-- "active" = alive and in its chasing form, not the goo pile / appear / regen
local function isActive(npc)
	if npc:IsDead() then return false end
	local a = npc:GetSprite():GetAnimation()
	return a == "WalkHori" or a == "WalkVert"
end

---------------------------------------------------------------- voice schedule (stateless)
local SLOT   = MAX_INTERVAL
local SPREAD = MAX_INTERVAL - MIN_INTERVAL

mod:AddCallback(ModCallbacks.MC_NPC_UPDATE, function(_, npc)
	if not isKey(npc) or not isActive(npc) then return end

	local t = npc.FrameCount
	local slot = math.floor(t / SLOT)
	local h = hash(npc.InitSeed, slot)
	local at = (slot == 0) and (30 + h % 121) or (h % (SPREAD + 1))
	if t - slot * SLOT ~= at then return end

	local key = npc.InitSeed .. ":" .. slot
	if played[key] then return end
	played[key] = true

	local pitch = PITCH_MIN + (hash(npc.InitSeed, slot + 1000) % 1001) / 1000 * (PITCH_MAX - PITCH_MIN)
	playVoice(pitch)
end, EntityType.ENTITY_GLOBIN)

---------------------------------------------------------------- levitation (visual only) + vanilla mute
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
	local now = Game():GetFrameCount()
	local anyKey = false

	for _, e in ipairs(Isaac.FindByType(EntityType.ENTITY_GLOBIN)) do
		local npc = e:ToNPC()
		if npc and isKey(npc) then
			anyKey = true
			local spr = npc:GetSprite()
			if isActive(npc) then
				spr:SetFrame(spr:GetAnimation(), 0)
				spr.Offset = Vector(0, -HOVER_HEIGHT + math.sin((now + npc.InitSeed % 40) / 6) * HOVER_BOB)
			else
				spr.Offset = Vector(0, 0)
			end
		end
	end

	if not anyKey then return end

	-- Mute: runs for every Globin in the room regardless of its state.
	if MUTE_VANILLA then
		for _, id in ipairs(MUTE_IDS) do
			if sfx:IsPlaying(id) then sfx:Stop(id) end
		end
	end

end)
