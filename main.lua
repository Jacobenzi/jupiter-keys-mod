local mod = RegisterMod("Jupiter Keys", 1)
local sfx = SFXManager()

---------------- settings ----------------
local VOLUME       = 1.0
local PITCH_MIN    = 0.95
local PITCH_MAX    = 1.05
local HELP_VOLUME  = 1.0    -- 'HELP THE KEYS ARE CHASING ME' line when a room with a live Globin is entered
local ROOM_CHECK_FRAMES = 5 -- frames after entering a room during which we look for living Globins
local VOICE_COUNT  = 8      -- JupiterKeyVoice1..8 = 8 separate files in resources/sfx/
local MIN_INTERVAL = 180    -- frames between voice lines of ONE key (30 = 1 s)
local MAX_INTERVAL = 300
local SPAWN_VOICE  = true   -- play one key voice line immediately when any Globin spawns
local SPAWN_VOICE_COOLDOWN = 18        -- frames: Globins spawning together share one line
local SPAWN_VOICE_ON_ROOM_LOAD = true  -- also when entering a room (false = leave that to the HELP line)
local MUTE_VANILLA = true
local HOVER_HEIGHT = 10
local HOVER_BOB    = 2.5
local VANILLA_MUTE_NAMES = { "SOUND_ZOMBIE_WALKER_KID" }

-- Blood / sparks
local RECOLOR_BLOOD    = true   -- tint blood particles / splats (sprite colour only)
local SPAWN_SPARKS     = true  -- extra sparkles on hit / death (spawns effect entities: keep OFF for online play)
local REPLACE_GORE_SOUND = true -- mute SOUND_SPLATTER briefly when a Globin collapses/dies + metallic clink
local BLOOD_RADIUS     = 35     -- a living Globin this close to a new blood effect counts as its source
local DEATH_RADIUS     = 80     -- blood this close to where a Globin collapsed/died is tinted...
local DEATH_WINDOW     = 5      -- ...for this many frames afterwards, even though the Globin entity is gone
local SET_SPLAT_COLOR  = true   -- set npc.SplatColor so the Globin's own blood/decals use the style colour
local HIT_SPARKS       = 2
local DEATH_SPARKS     = 10
local CLINK_VOLUME     = 0.5

-- Per-variant looks. The vanilla blood sheet is dark red, so splats use a LOW multiplier + HIGH colour
-- offset to get a bright colour; "tint" is for particles/explosions, "spark" colours the optional sparks.
local SHEETS = "gfx/monsters/jupiter_keys/"
local STYLES = {
	gold   = { tint  = Color(1.0, 0.85, 0.15, 1.0, 0.35, 0.25, 0.0),
	           splat = Color(0.15, 0.15, 0.0, 1.0, 0.95, 0.78, 0.08),
	           spark = Color(1, 1, 1, 1, 0, 0, 0) },
	dank   = { tint  = Color(0.25, 0.25, 0.3, 1.0, 0.03, 0.03, 0.05),
	           splat = Color(0.1, 0.1, 0.12, 1.0, 0.04, 0.04, 0.06),
	           spark = Color(0.5, 0.55, 0.7, 1.0, 0.2, 0.22, 0.3),
	           body = SHEETS .. "globin_dank_body.png",   head = SHEETS .. "globin_dank.png",
	           bodyChampion = SHEETS .. "globin_dank_body_champion.png", headChampion = SHEETS .. "globin_dank_champion.png" },
	cursed = { tint  = Color(0.4, 0.15, 0.6, 1.0, 0.25, 0.05, 0.4),
	           splat = Color(0.2, 0.05, 0.3, 1.0, 0.5, 0.12, 0.7),
	           spark = Color(1.0, 0.3, 1.0, 1.0, 0.4, 0.0, 0.5),
	           body = SHEETS .. "globin_cursed_body.png", head = SHEETS .. "globin_cursed.png",
	           bodyChampion = SHEETS .. "globin_cursed_body_champion.png", headChampion = SHEETS .. "globin_cursed_champion.png" },
	black  = { tint  = Color(0.15, 0.15, 0.15, 1.0, 0.02, 0.02, 0.02),
	           splat = Color(0.08, 0.08, 0.08, 1.0, 0.02, 0.02, 0.02),
	           spark = Color(1.0, 0.2, 0.1, 1.0, 0.5, 0.0, 0.0),
	           body = SHEETS .. "globin_black_body.png",  head = SHEETS .. "globin_black.png",
	           bodyChampion = SHEETS .. "globin_black_body_champion.png", headChampion = SHEETS .. "globin_black_champion.png" },
}
-------------------------------------------

--[[
Rollback / multiplayer notes
* No math.random, no GetDropRNG, no GetData. Timing and "random" values are pure functions of
  npc.InitSeed / npc.FrameCount (hash below), identical on every client.
* Never touches npc.Position, Velocity, GridCollisionClass, hitboxes, damage or AI state.
* Recolouring, sprite swaps, levitation (sprite frame + offset) and sounds are purely visual/audio.
* SPAWN_SPARKS creates short-lived effect entities (explicit seed, no RNG draw) but they exist in the
  entity list, so it is OFF by default.
* The "played" table and the help-sound lock are audio-only; they never feed back into gameplay.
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

---------------------------------------------------------------- which entities are "keys"
local BLACK_GLOBIN = 278     -- Black Globin is its own entity type, not a Globin variant

-- Every Globin: all ENTITY_GLOBIN variants (Globin 0, Gazing 1, Dank 2, Cursed 3, ...) and the Black Globin.
local function keyType(t) return t == EntityType.ENTITY_GLOBIN or t == BLACK_GLOBIN end
local function isKey(e) return keyType(e.Type) end

local function styleName(t, v)
	if t == BLACK_GLOBIN then return "black" end
	if t == EntityType.ENTITY_GLOBIN then
		if v == 2 then return "dank" elseif v == 3 then return "cursed" end
	end
	return "gold"
end
local function styleOf(e) return STYLES[styleName(e.Type, e.Variant)] end

-- Dank / Cursed / Black Globins share body sheets with other monsters, so instead of overriding vanilla
-- files they get the matching key sheets per entity. All variants share the same layout
-- (layer 0 = body, layer 1 = head), so no .anm2 edits are needed. Globin / Gazing keep the shipped sheets.
local function applySkin(npc)
	local st = styleOf(npc)
	if not st.head then return end
	pcall(function()
		local spr = npc:GetSprite()
		local champ = npc:IsChampion()
		spr:ReplaceSpritesheet(0, champ and st.bodyChampion or st.body)
		spr:ReplaceSpritesheet(1, champ and st.headChampion or st.head)
		spr:LoadGraphics()
	end)
end

-- "active" = alive and in its chasing form, not the goo pile / appear / regen
local function isActive(npc)
	if npc:IsDead() then return false end
	local a = npc:GetSprite():GetAnimation()
	return a == "WalkHori" or a == "WalkVert"
end

-- Blood colour straight on the NPC (guarded: the field might be read-only/missing in some builds).
local function setSplat(npc)
	if not SET_SPLAT_COLOR then return end
	pcall(function() npc.SplatColor = styleOf(npc).splat end)
end

local function livingKeys()
	local list = {}
	for _, t in ipairs({ EntityType.ENTITY_GLOBIN, BLACK_GLOBIN }) do
		for _, e in ipairs(Isaac.FindByType(t)) do
			if not e:IsDead() then list[#list + 1] = e end
		end
	end
	return list
end

---------------------------------------------------------------- "help the keys are chasing me" (audio only)
-- Plays once per room visit when an uncleared room contains a living Globin of ANY kind: checked for
-- ROOM_CHECK_FRAMES frames after entering, plus whenever one spawns later during combat.
local helpId
local helpPlayedInRoom = false
local roomCheckUntil = -1

local function playHelp()
	if helpPlayedInRoom then return end
	if type(helpId) ~= "number" or helpId < 0 then
		helpId = Isaac.GetSoundIdByName("JupiterKeys_HelpChasing")
	end
	if type(helpId) == "number" and helpId >= 0 then
		helpPlayedInRoom = true
		sfx:Play(helpId, HELP_VOLUME, 0, false, 1.0)
	end
end

local function roomFrame(room)
	local ok, f = pcall(function() return room:GetFrameCount() end)
	return ok and f or 0
end

mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, function()
	helpPlayedInRoom = false                       -- per-visit lock
	roomCheckUntil = Game():GetFrameCount() + ROOM_CHECK_FRAMES
end)
mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, function()
	helpPlayedInRoom, roomCheckUntil = false, -1
end)

---------------------------------------------------------------- spawn voice (audio only, deterministic)
-- Channel and pitch come from npc.InitSeed and the game frame, so they are identical on every client.
local lastSpawnVoiceFrame = -1000
mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, function() lastSpawnVoiceFrame = -1000 end)

local function playSpawnVoice(npc)
	if not SPAWN_VOICE then return end
	local now = Game():GetFrameCount()
	if now < lastSpawnVoiceFrame then lastSpawnVoiceFrame = -1000 end   -- frame counter went back (new run / rollback)
	if now - lastSpawnVoiceFrame < SPAWN_VOICE_COOLDOWN then return end  -- a batch plays once
	if not SPAWN_VOICE_ON_ROOM_LOAD and roomFrame(Game():GetRoom()) == 0 then return end
	local key = "spawn:" .. npc.InitSeed                               -- de-dupe for re-simulated frames
	if played[key] then return end
	if #POOL == 0 then loadPool() end
	if #POOL == 0 then return end
	played[key] = true
	lastSpawnVoiceFrame = now
	nextChannel = hash(npc.InitSeed, now) % #POOL + 1
	local pitch = PITCH_MIN + (hash(npc.InitSeed, 4242) % 1001) / 1000 * (PITCH_MAX - PITCH_MIN)
	sfx:Play(POOL[nextChannel], VOLUME, 0, false, pitch)
end

---------------------------------------------------------------- init (per entity)
mod:AddCallback(ModCallbacks.MC_POST_NPC_INIT, function(_, npc)
	if not isKey(npc) then return end
	setSplat(npc)
	applySkin(npc)
	playSpawnVoice(npc)

	-- Spawned later during combat (entities created while the room loads have room frame 0)
	if not helpPlayedInRoom then
		local room = Game():GetRoom()
		if not room:IsClear() and roomFrame(room) > ROOM_CHECK_FRAMES then playHelp() end
	end
end)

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
end)

---------------------------------------------------------------- blood colour (visual only)
local SPARK_VARIANT = EffectVariant.GOLD_PARTICLE or EffectVariant.COIN_PARTICLE

local BLOOD = {}
for _, name in ipairs({ "BLOOD_PARTICLE", "BLOOD_EXPLOSION", "BLOOD_SPLAT", "BLOOD_DROP", "CREEP_RED" }) do
	local v = EffectVariant[name]
	if type(v) == "number" then BLOOD[v] = true end
end

-- Where / when a Globin last collapsed or died, and which look it had (visual bookkeeping only).
local lastDeathPos, lastDeathFrame, lastDeathStyle = Vector(0, 0), -1000, STYLES.gold

local function resetDeath() lastDeathFrame = -1000 end
mod:AddCallback(ModCallbacks.MC_POST_NEW_ROOM, resetDeath)
mod:AddCallback(ModCallbacks.MC_POST_GAME_STARTED, resetDeath)

-- Floor decals (splats / drops / creep) use the offset-heavy colour; particles and explosions the plain tint.
local DECAL = {}
for _, name in ipairs({ "BLOOD_SPLAT", "BLOOD_DROP", "CREEP_RED" }) do
	local v = EffectVariant[name]
	if type(v) == "number" then DECAL[v] = true end
end

local function tint(effect, style)
	local c = DECAL[effect.Variant] and style.splat or style.tint
	effect:GetSprite().Color = c
	effect:SetColor(c, 300, 99, false, false)   -- tint layer too, in case the sprite colour is reset
end

local function nearDeath(pos)
	return Game():GetFrameCount() - lastDeathFrame <= DEATH_WINDOW
		and (pos - lastDeathPos):Length() <= DEATH_RADIUS
end

-- Returns the style of the Globin this blood effect belongs to, or nil.
local function sourceStyle(effect)
	if keyType(effect.SpawnerType) then return STYLES[styleName(effect.SpawnerType, effect.SpawnerVariant)] end
	local sp = effect.SpawnerEntity
	if sp and isKey(sp) then return styleOf(sp) end
	if nearDeath(effect.Position) then return lastDeathStyle end     -- Globin already dead/removed
	for _, e in ipairs(Isaac.FindInRadius(effect.Position, BLOOD_RADIUS, EntityPartition.ENEMY)) do
		if isKey(e) then return styleOf(e) end
	end
	return nil
end

-- Frame 0: tint before the engine can bake anything into the room backdrop.
mod:AddCallback(ModCallbacks.MC_POST_EFFECT_INIT, function(_, effect)
	if not RECOLOR_BLOOD or not BLOOD[effect.Variant] then return end
	local st = sourceStyle(effect)
	if st then tint(effect, st) end
end)

-- Frames 0-2: re-apply, in case the effect's own update resets its colour.
mod:AddCallback(ModCallbacks.MC_POST_EFFECT_UPDATE, function(_, effect)
	if not RECOLOR_BLOOD or effect.FrameCount > 2 or not BLOOD[effect.Variant] then return end
	local st = sourceStyle(effect)
	if st then tint(effect, st) end
end)

-- Blood that spawned before the death was recorded (same frame) or shortly after.
local function sweepDeathBlood()
	for _, e in ipairs(Isaac.FindByType(EntityType.ENTITY_EFFECT)) do
		if BLOOD[e.Variant] and e.FrameCount <= DEATH_WINDOW + 1 and nearDeath(e.Position) then
			tint(e:ToEffect(), lastDeathStyle)
		end
	end
end

local function recordDeath(npc)
	lastDeathPos = Vector(npc.Position.X, npc.Position.Y)
	lastDeathFrame = Game():GetFrameCount()
	lastDeathStyle = styleOf(npc)
	if RECOLOR_BLOOD then sweepDeathBlood() end
end

---------------------------------------------------------------- sparks + metallic sound
local function spawnSparks(npc, count, speedBase)
	if not SPAWN_SPARKS or type(SPARK_VARIANT) ~= "number" then return end
	local style = styleOf(npc)
	for i = 1, count do
		local k = npc.FrameCount * 16 + i
		local h  = hash(npc.InitSeed, k)
		local h2 = hash(npc.InitSeed + 7, k)
		local vel = Vector.FromAngle((h % 3600) / 10) * (speedBase + (h2 % 30) / 10)
		-- Explicit seed: avoids drawing from the game's RNG (Isaac.Spawn would).
		local fx = Game():Spawn(EntityType.ENTITY_EFFECT, SPARK_VARIANT, npc.Position, vel, npc, 0, h + 1)
		if fx then
			fx.PositionOffset = Vector(0, -12)
			pcall(function() fx:GetSprite().Color = style.spark end)
		end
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
end)

-- Death
mod:AddCallback(ModCallbacks.MC_POST_ENTITY_KILL, function(_, entity)
	local npc = entity:ToNPC()
	if not npc or not isKey(npc) then return end
	recordDeath(npc)
	spawnSparks(npc, DEATH_SPARKS, 3)
	goreSoundSwap()
end)

-- Some versions only fire this one on the final death; harmless duplicate otherwise.
mod:AddCallback(ModCallbacks.MC_POST_NPC_DEATH, function(_, npc)
	if isKey(npc) then recordDeath(npc) end
end)

---------------------------------------------------------------- levitation (visual only), help window, vanilla mute
mod:AddCallback(ModCallbacks.MC_POST_UPDATE, function()
	local now = Game():GetFrameCount()

	if RECOLOR_BLOOD and now - lastDeathFrame <= DEATH_WINDOW then sweepDeathBlood() end

	local keys = {}
	for _, t in ipairs({ EntityType.ENTITY_GLOBIN, BLACK_GLOBIN }) do
		for _, e in ipairs(Isaac.FindByType(t)) do keys[#keys + 1] = e end
	end

	local anyKey = false
	for _, e in ipairs(keys) do
		local npc = e:ToNPC()
		if npc then
			anyKey = true
			local spr = npc:GetSprite()
			if isActive(npc) then
				spr:SetFrame(spr:GetAnimation(), 0)       -- no walk cycle, just levitate
				spr.Offset = Vector(0, -HOVER_HEIGHT + math.sin((now + npc.InitSeed % 40) / 6) * HOVER_BOB)
			else
				spr.Offset = Vector(0, 0)                 -- goo pile / regen lies on the ground
			end
		end
	end

	-- Entering a room: look for living Globins for a few frames (they may not exist on the very first frame).
	if not helpPlayedInRoom and now <= roomCheckUntil and anyKey then
		local room = Game():GetRoom()
		if not room:IsClear() and #livingKeys() > 0 then playHelp() end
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
