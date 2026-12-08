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
local VANILLA_MUTE_NAMES = { "SOUND_ZOMBIE_WALKER_KID" }

-- Gold effects
local RECOLOR_BLOOD    = true   -- tint Globin blood particles / splats gold (sprite colour only)
local SPAWN_SPARKS     = true   -- extra gold sparkles on hit / death (spawns effect entities, see notes)
local REPLACE_GORE_SOUND = true -- mute SOUND_SPLATTER briefly when a Globin collapses/dies + metallic clink
local BLOOD_RADIUS     = 35     -- a living Globin this close to a new blood effect counts as its source
local DEATH_RADIUS     = 80     -- blood this close to where a Globin collapsed/died is tinted...
local DEATH_WINDOW     = 5      -- ...for this many frames afterwards, even though the Globin entity is gone
local GOLD_TINT        = Color(1.0, 0.85, 0.15, 1.0, 0.35, 0.25, 0.0)
-- The vanilla blood sheet is dark red, so a multiplicative tint keeps red dominant. Floor splats/drops and
-- SplatColor therefore use a LOW multiplier + HIGH colour offset to render bright gold.
local GOLD_SPLAT       = Color(0.15, 0.15, 0.0, 1.0, 0.95, 0.78, 0.08)
local SET_SPLAT_COLOR  = true   -- set npc.SplatColor so the Globin's own blood/decals are gold
local HIT_SPARKS       = 2
local DEATH_SPARKS     = 10
local CLINK_VOLUME     = 0.5
-------------------------------------------

--[[
Rollback / multiplayer notes
* No math.random, no GetDropRNG, no GetData. Timing and "random" values are pure functions of
  npc.InitSeed / npc.FrameCount (hash below), identical on every client.
* Never touches npc.Position, Velocity, GridCollisionClass, hitboxes, damage or AI state.
* Recolouring and sounds are purely visual/audio.
* SPAWN_SPARKS creates short-lived effect entities. They are deterministic (explicit seed, no RNG draw)
  but they do exist in the entity list, so that single feature is not "purely" cosmetic.
  If you ever get desyncs online, set SPAWN_SPARKS = false.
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

-- Strict round-robin (IsPlaying() is unreliable for custom sounds). Audio-only counter.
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

local SPLATTER_ID = SoundEffect.SOUND_SPLATTER
local CLINK_ID = SoundEffect.SOUND_KEYPICKUP_GAUNTLET or SoundEffect.SOUND_PENNYPICKUP   -- metallic-ish vanilla sound
local muteSplatterUntil, lastClinkFrame = -1, -1   -- audio-only

-- Audio-only de-dupe so a re-simulated frame doesn't replay the same line.
local played = {}
local function resetAudioState() played = {} muteSplatterUntil, lastClinkFrame = -1, -1 end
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

-- Gold blood colour straight on the NPC (guarded: the field might be read-only/missing in some builds).
local function setSplat(npc)
	if not SET_SPLAT_COLOR then return end
	pcall(function() npc.SplatColor = GOLD_SPLAT end)
end

mod:AddCallback(ModCallbacks.MC_POST_NPC_INIT, function(_, npc)
	if isKey(npc) then setSplat(npc) end
end, EntityType.ENTITY_GLOBIN)

---------------------------------------------------------------- voice schedule (stateless)
local SLOT   = MAX_INTERVAL
local SPREAD = MAX_INTERVAL - MIN_INTERVAL

mod:AddCallback(ModCallbacks.MC_NPC_UPDATE, function(_, npc)
	if not isKey(npc) then return end
	setSplat(npc)
	if not isActive(npc) then return end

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

---------------------------------------------------------------- gold blood (visual only)
local SPARK_VARIANT = EffectVariant.GOLD_PARTICLE or EffectVariant.COIN_PARTICLE

local BLOOD = {}
for _, name in ipairs({ "BLOOD_PARTICLE", "BLOOD_EXPLOSION", "BLOOD_SPLAT", "BLOOD_DROP", "CREEP_RED" }) do
	local v = EffectVariant[name]
	if type(v) == "number" then BLOOD[v] = true end
end

-- Where / when a Globin last collapsed or died (visual bookkeeping only, never affects gameplay).
local lastDeathPos, lastDeathFrame = Vector(0, 0), -1000

local function resetDeath() lastDeathFrame = -1000 end
mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, resetDeath)
mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, resetDeath)

-- Floor decals (splats / drops / creep) need the offset-heavy gold; particles and explosions keep the plain tint.
local DECAL = {}
for _, name in ipairs({ "BLOOD_SPLAT", "BLOOD_DROP", "CREEP_RED" }) do
	local v = EffectVariant[name]
	if type(v) == "number" then DECAL[v] = true end
end

local function tint(effect)
	local c = DECAL[effect.Variant] and GOLD_SPLAT or GOLD_TINT
	effect:GetSprite().Color = c
	effect:SetColor(c, 300, 99, false, false)   -- tint layer too, in case the sprite colour is reset
end

local function nearDeath(pos)
	return Game():GetFrameCount() - lastDeathFrame <= DEATH_WINDOW
		and (pos - lastDeathPos):Length() <= DEATH_RADIUS
end

local function fromGlobin(effect)
	if effect.SpawnerType == EntityType.ENTITY_GLOBIN and effect.SpawnerVariant <= 1 then return true end
	local sp = effect.SpawnerEntity
	if sp and sp.Type == EntityType.ENTITY_GLOBIN and sp.Variant <= 1 then return true end
	if nearDeath(effect.Position) then return true end          -- Globin already dead/removed
	for _, e in ipairs(Isaac.FindInRadius(effect.Position, BLOOD_RADIUS, EntityPartition.ENEMY)) do
		if e.Type == EntityType.ENTITY_GLOBIN and e.Variant <= 1 then return true end
	end
	return false
end

-- Frame 0: tint before the engine can bake anything into the room backdrop.
mod:AddCallback(ModCallbacks.MC_POST_EFFECT_INIT, function(_, effect)
	if RECOLOR_BLOOD and BLOOD[effect.Variant] and fromGlobin(effect) then tint(effect) end
end)

-- Frames 0-2: re-apply, in case the effect's own update resets its colour.
mod:AddCallback(ModCallbacks.MC_POST_EFFECT_UPDATE, function(_, effect)
	if RECOLOR_BLOOD and effect.FrameCount <= 2 and BLOOD[effect.Variant] and fromGlobin(effect) then
		tint(effect)
	end
end)

-- Blood that spawned before the death was recorded (same frame) or shortly after.
local function sweepDeathBlood()
	for _, e in ipairs(Isaac.FindByType(EntityType.ENTITY_EFFECT)) do
		if BLOOD[e.Variant] and e.FrameCount <= DEATH_WINDOW + 1 and nearDeath(e.Position) then
			tint(e:ToEffect())
		end
	end
end

local function recordDeath(npc)
	lastDeathPos = Vector(npc.Position.X, npc.Position.Y)
	lastDeathFrame = Game():GetFrameCount()
	if RECOLOR_BLOOD then sweepDeathBlood() end
end

---------------------------------------------------------------- gold sparks + metallic sound
local function spawnSparks(npc, count, speedBase)
	if not SPAWN_SPARKS or type(SPARK_VARIANT) ~= "number" then return end
	for i = 1, count do
		local k = npc.FrameCount * 16 + i
		local h  = hash(npc.InitSeed, k)
		local h2 = hash(npc.InitSeed + 7, k)
		local vel = Vector.FromAngle((h % 3600) / 10) * (speedBase + (h2 % 30) / 10)
		-- Explicit seed: avoids drawing from the game's RNG (Isaac.Spawn would).
		local fx = Game():Spawn(EntityType.ENTITY_EFFECT, SPARK_VARIANT, npc.Position, vel, npc, 0, h + 1)
		if fx then fx.PositionOffset = Vector(0, -12) end
	end
end

local function goreSoundSwap()
	if not REPLACE_GORE_SOUND then return end
	local now = Game():GetFrameCount()
	muteSplatterUntil = now + 3
	if CLINK_ID and lastClinkFrame ~= now then
		lastClinkFrame = now
		sfx:Play(CLINK_ID, CLINK_VOLUME, 0, false, 1.3)
	end
end

-- Hit: damage is never modified (callback returns nil).
mod:AddCallback(ModCallbacks.MC_ENTITY_TAKE_DMG, function(_, entity, amount)
	local npc = entity:ToNPC()
	if not npc or not isKey(npc) then return nil end
	spawnSparks(npc, HIT_SPARKS, 2)
	if npc.HitPoints - amount <= 0 then              -- collapse / death hit
		recordDeath(npc)
		goreSoundSwap()
	end
	return nil
end, EntityType.ENTITY_GLOBIN)

-- Death
mod:AddCallback(ModCallbacks.MC_POST_ENTITY_KILL, function(_, entity)
	local npc = entity:ToNPC()
	if not npc or not isKey(npc) then return end
	recordDeath(npc)
	spawnSparks(npc, DEATH_SPARKS, 3)
	goreSoundSwap()
end, EntityType.ENTITY_GLOBIN)

-- Some versions only fire this one on the final death; harmless duplicate otherwise.
mod:AddCallback(ModCallbacks.MC_POST_NPC_DEATH, function(_, npc)
	if isKey(npc) then recordDeath(npc) end
end, EntityType.ENTITY_GLOBIN)

---------------------------------------------------------------- levitation (visual only) + vanilla mute
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
	local now = Game():GetFrameCount()
	local anyKey = false

	if RECOLOR_BLOOD and now - lastDeathFrame <= DEATH_WINDOW then sweepDeathBlood() end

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

	-- Brief gore-sound swap window (set when a Globin collapses/dies), so other enemies' splatters
	-- are only affected for those few frames.
	if REPLACE_GORE_SOUND and SPLATTER_ID and now <= muteSplatterUntil and sfx:IsPlaying(SPLATTER_ID) then
		sfx:Stop(SPLATTER_ID)
	end

	if not anyKey then return end

	if MUTE_VANILLA then
		for _, id in ipairs(MUTE_IDS) do
			if sfx:IsPlaying(id) then sfx:Stop(id) end
		end
	end
end)
