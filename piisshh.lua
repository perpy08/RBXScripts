--[[
=====================================================================
  ZEN GLITCH · UNIVERSAL MISC
  No Clip + Full Bright build (LuaU · LocalScript)
---------------------------------------------------------------------
  · Single Misc panel - World//Zero and FPS modules removed
  · Multi Jump with optional, nested SAFE LANDING
  · Safe landing: normal fall until ~5 studs above ground,
    then vertical velocity is zeroed for a soft touchdown
  · Event-driven ESP (no per-frame polling)
  · One shared Heartbeat for ghost trail + animation jitter
  · Per-character janitor -> zero connection leaks on respawn
  · Persistence: ZenGlitch_Misc.json (State restored on load)
  · Auto-reload: opt-in via Config.ReloadUrl on teleport
=====================================================================
]]

-- Services ------------------------------------------------------------
local Players                = game:GetService("Players")
local UserInputService       = game:GetService("UserInputService")
local ProximityPromptService = game:GetService("ProximityPromptService")
local TweenService           = game:GetService("TweenService")
local RunService             = game:GetService("RunService")
local Lighting               = game:GetService("Lighting")
local Debris                 = game:GetService("Debris")
local HttpService            = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer

-- Config --------------------------------------------------------------
local Config = {
	BaseWalkSpeed      = 16,
	MinSpeedMultiplier = 0.1,
	MaxSpeedMultiplier = 10, -- walk speed can boost up to x10
	GhostFrameTime     = 0.33,
	GhostLifetime      = 0.35,
	AnimSkipBase       = 0.15,
	ToggleKey          = Enum.KeyCode.RightShift,
	SaveFile           = "ZenGlitch_Misc.json",
	ReloadUrl          = "", -- Set to your hosted, updated script for teleport reload.
}

-- Persistence ---------------------------------------------------------
local function loadSaved()
	local ok, data = pcall(function() return readfile(Config.SaveFile) end)
	if not ok or not data then return nil end
	local ok2, parsed = pcall(function() return HttpService:JSONDecode(data) end)
	return ok2 and parsed or nil
end

local _saved = loadSaved()

-- State ---------------------------------------------------------------
local State = {
	InstantInteractions    = false,
	MultiJumpActive        = false,
	SafeLandActive         = false, -- nested under Multi Jump
	PlayerESPActive        = false,
	KillGlowActive         = false,
	GlitchActive           = false,
	NoClipActive           = false,
	FullBrightActive       = false,
	CurrentSpeedMultiplier = 1.0,
	SlowSpeedMultiplier    = 1.0,
	AttackSpeedMultiplier  = 1.0,
	SpeedMode              = "Fast", -- "Fast" | "Slow"
}
if _saved then
	local src = _saved.State or _saved
	for k, v in pairs(src) do
		if State[k] ~= nil then State[k] = v end
	end
end

local Runtime = { alive = true }

-- Janitor -------------------------------------------------------------
local function newJanitor()
	local items = {}
	local j = {}
	function j.add(item) table.insert(items, item) return item end
	function j.connect(signal, fn)
		local conn = signal:Connect(fn)
		table.insert(items, conn)
		return conn
	end
	function j.clean()
		for _, item in ipairs(items) do
			if typeof(item) == "RBXScriptConnection" then item:Disconnect()
			elseif typeof(item) == "Instance" then item:Destroy()
			elseif type(item) == "table" and item.clean then item.clean() end
		end
		table.clear(items)
	end
	return j
end

local RootJanitor = newJanitor()
if _G.__ZenGlitchJanitor then
	pcall(function() _G.__ZenGlitchJanitor.clean() end)
end
_G.__ZenGlitchJanitor = RootJanitor
RootJanitor.add({ clean = function() Runtime.alive = false end })

-- Save loop -----------------------------------------------------------
local function saveSettings()
	pcall(function()
		writefile(Config.SaveFile, HttpService:JSONEncode({ State = State }))
	end)
end
task.spawn(function()
	while Runtime.alive do
		saveSettings()
		task.wait(5)
	end
end)

local function activeMultiplier()
	if State.SpeedMode == "Fast" then
		return State.CurrentSpeedMultiplier
	end
	return 1 / math.max(State.SlowSpeedMultiplier, 0.01)
end

-- =====================================================================
--  NO CLIP - reversible, respawn-safe character collisions
-- =====================================================================
local NoClip = {}
local noClipConnection = nil
local noClipCharacter = nil
local noClipJanitor = newJanitor()
local originalCollisions = setmetatable({}, { __mode = "k" })

local function restoreCollisions()
	for part, canCollide in pairs(originalCollisions) do
		pcall(function() part.CanCollide = canCollide end)
	end
	table.clear(originalCollisions)
end

local function detachNoClipCharacter()
	noClipJanitor.clean()
	restoreCollisions()
	noClipCharacter = nil
end

local function bindNoClipCharacter(character)
	detachNoClipCharacter()
	if not character then return end
	noClipCharacter = character

	local function trackPart(part)
		if not part:IsA("BasePart") then return end
		if originalCollisions[part] == nil then
			originalCollisions[part] = part.CanCollide
		end
		part.CanCollide = false
	end

	for _, part in ipairs(character:GetDescendants()) do
		trackPart(part)
	end
	noClipJanitor.connect(character.DescendantAdded, trackPart)
	noClipJanitor.connect(character.DescendantRemoving, function(part)
		local original = originalCollisions[part]
		if original ~= nil then
			pcall(function() part.CanCollide = original end)
			originalCollisions[part] = nil
		end
	end)
end

function NoClip.setEnabled(on)
	State.NoClipActive = on == true
	if noClipConnection then
		noClipConnection:Disconnect()
		noClipConnection = nil
	end
	detachNoClipCharacter()

	if State.NoClipActive then
		bindNoClipCharacter(LocalPlayer.Character)
		-- Apply before physics; only cached character parts are visited.
		noClipConnection = RunService.PreSimulation:Connect(function()
			for part in pairs(originalCollisions) do
				if part.Parent and part.CanCollide then
					part.CanCollide = false
				end
			end
		end)
	end
	saveSettings()
end

RootJanitor.connect(LocalPlayer.CharacterAdded, function(character)
	if State.NoClipActive then bindNoClipCharacter(character) end
end)
RootJanitor.connect(LocalPlayer.CharacterRemoving, function(character)
	if character == noClipCharacter then detachNoClipCharacter() end
end)
RootJanitor.add({ clean = function()
	if noClipConnection then
		noClipConnection:Disconnect()
		noClipConnection = nil
	end
	detachNoClipCharacter()
end })

-- =====================================================================
--  FULL BRIGHT - clear lighting, no distance fog or atmospheric haze
-- =====================================================================
local FullBright = {}
local fullBrightEnabled = false
local fullBrightJanitor = newJanitor()
local fullBrightCameraJanitor = newJanitor()
local originalLighting = setmetatable({}, { __mode = "k" })

local FULL_BRIGHT_VALUES = {
	Brightness = 2,
	ClockTime = 14,
	Ambient = Color3.fromRGB(200, 200, 200),
	OutdoorAmbient = Color3.fromRGB(200, 200, 200),
	GlobalShadows = false,
	FogStart = 100000,
	FogEnd = 1000000,
	ExposureCompensation = 0,
}

local function overrideLightingProperties(object, values, janitor)
	local saved = originalLighting[object]
	if not saved then
		saved = {}
		originalLighting[object] = saved
	end
	for property, value in pairs(values) do
		if saved[property] == nil then
			saved[property] = object[property]
		end
		local function enforce()
			if fullBrightEnabled and object.Parent
				and object[property] ~= value then
				object[property] = value
			end
		end
		enforce()
		janitor.connect(object:GetPropertyChangedSignal(property), enforce)
	end
end

local function watchLightingEffect(effect, janitor)
	if effect:IsA("Atmosphere") then
		overrideLightingProperties(effect, {
			Density = 0, Haze = 0, Glare = 0,
		}, janitor)
	elseif effect:IsA("ColorCorrectionEffect") and effect.Name ~= "ZenTint" then
		overrideLightingProperties(effect, { Enabled = false }, janitor)
	end
end

local function bindFullBrightCamera()
	fullBrightCameraJanitor.clean()
	local camera = workspace.CurrentCamera
	if not camera then return end
	for _, effect in ipairs(camera:GetDescendants()) do
		watchLightingEffect(effect, fullBrightCameraJanitor)
	end
	fullBrightCameraJanitor.connect(camera.DescendantAdded, function(effect)
		watchLightingEffect(effect, fullBrightCameraJanitor)
	end)
end

local function restoreLighting()
	fullBrightEnabled = false
	fullBrightJanitor.clean()
	fullBrightCameraJanitor.clean()
	for object, properties in pairs(originalLighting) do
		for property, value in pairs(properties) do
			pcall(function() object[property] = value end)
		end
	end
	table.clear(originalLighting)
end

function FullBright.setEnabled(on)
	State.FullBrightActive = on == true
	if State.FullBrightActive == fullBrightEnabled then return end
	if not State.FullBrightActive then
		restoreLighting()
		saveSettings()
		return
	end

	fullBrightEnabled = true
	overrideLightingProperties(Lighting, FULL_BRIGHT_VALUES, fullBrightJanitor)
	for _, effect in ipairs(Lighting:GetDescendants()) do
		watchLightingEffect(effect, fullBrightJanitor)
	end
	fullBrightJanitor.connect(Lighting.DescendantAdded, function(effect)
		watchLightingEffect(effect, fullBrightJanitor)
	end)
	fullBrightJanitor.connect(workspace:GetPropertyChangedSignal("CurrentCamera"),
		bindFullBrightCamera)
	bindFullBrightCamera()
	saveSettings()
end

RootJanitor.add({ clean = restoreLighting })

-- =====================================================================
--  1 · ESP (event-driven)
-- =====================================================================
local ESP = {}

local function buildESP(character, player)
	local root = character:WaitForChild("HumanoidRootPart", 3)
	if not root then return end

	local highlight = Instance.new("Highlight")
	highlight.Name = "PlayerHighlight"
	highlight.FillColor = Color3.fromRGB(255, 60, 60)
	highlight.OutlineColor = Color3.fromRGB(255, 255, 255)
	highlight.Enabled = State.PlayerESPActive
	highlight.Parent = character

	local billboard = Instance.new("BillboardGui")
	billboard.Name = "PlayerLabel"
	billboard.Size = UDim2.fromOffset(120, 24)
	billboard.StudsOffset = Vector3.new(0, 2.5, 0)
	billboard.AlwaysOnTop = true
	billboard.Enabled = State.PlayerESPActive

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamMedium
	label.TextSize = 13
	label.Text = player.DisplayName
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextStrokeTransparency = 0.4
	label.Parent = billboard

	billboard.Parent = root
end

function ESP.setEnabled(on)
	State.PlayerESPActive = on
	for _, player in ipairs(Players:GetPlayers()) do
		local char = player.Character
		if char then
			local highlight = char:FindFirstChild("PlayerHighlight")
			local root = char:FindFirstChild("HumanoidRootPart")
			local label = root and root:FindFirstChild("PlayerLabel")
			if highlight then highlight.Enabled = on end
			if label then label.Enabled = on end
		end
	end
end

local function watchPlayer(player)
	if player == LocalPlayer then return end
	RootJanitor.connect(player.CharacterAdded, function(character)
		if character:FindFirstChild("PlayerHighlight") then return end
		buildESP(character, player)
	end)
	if player.Character then
		task.spawn(buildESP, player.Character, player)
	end
end

for _, player in ipairs(Players:GetPlayers()) do watchPlayer(player) end
RootJanitor.connect(Players.PlayerAdded, watchPlayer)

-- =====================================================================
--  2 · CHARACTER (speed · attack speed · multi jump)
-- =====================================================================
local currentHumanoid = nil

-- Locomotion animations we must never accelerate
local CORE_ANIMS = {
	"walk", "run", "idle", "jump", "fall", "climb", "swim", "sit",
	"toolnone", "pose", "emote", "dance", "land", "straf",
}

local function isCoreAnim(name)
	name = string.lower(name or "")
	for _, core in ipairs(CORE_ANIMS) do
		if string.find(name, core, 1, true) then return true end
	end
	return false
end

local attackBoostDirty = false

-- Apply the multiplier to a single track (safe against dead tracks)
local function tuneTrack(track)
	if not track then return end
	local ok, playing = pcall(function() return track.IsPlaying end)
	if not ok or not playing then return end
	if isCoreAnim(track.Name) then return end
	local m = State.AttackSpeedMultiplier
	if m == 1.0 then return end
	local applied = pcall(function() track:AdjustSpeed(m) end)
	if applied then attackBoostDirty = true end
end

-- Put anything we boosted back to normal speed
local function restoreAttackSpeed()
	local character = LocalPlayer.Character
	if character then
		for _, node in ipairs(character:GetDescendants()) do
			if node:IsA("Animator") then
				for _, track in ipairs(node:GetPlayingAnimationTracks()) do
					if not isCoreAnim(track.Name) then
						pcall(function() track:AdjustSpeed(1) end)
					end
				end
			end
		end
	end
	attackBoostDirty = false
end

-- Every Animator / character we've already hooked (weak keys => disposed ones drop)
local watchedAnimators = setmetatable({}, { __mode = "k" })
local hookedCharacters = setmetatable({}, { __mode = "k" })

local function tuneAnimator(animator, janitor)
	if not animator or not animator:IsA("Animator") then return end
	if watchedAnimators[animator] then return end
	watchedAnimators[animator] = true

	-- New attacks: tune immediately, again next frame, and shortly after.
	-- Games often call AdjustSpeed themselves right after Play, so we re-assert.
	janitor.connect(animator.AnimationPlayed, function(track)
		tuneTrack(track)
		task.defer(function() tuneTrack(track) end)
		task.delay(0.05, function() tuneTrack(track) end)
	end)

	for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
		tuneTrack(track)
	end
end

local function tuneCharacter(character, janitor)
	if not character then return end
	janitor = janitor or RootJanitor

	-- Always rescan: Animators can appear after the initial setup
	for _, node in ipairs(character:GetDescendants()) do
		if node:IsA("Animator") then tuneAnimator(node, janitor) end
	end

	-- But only wire the discovery listeners once per character
	if hookedCharacters[character] then return end
	hookedCharacters[character] = true

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		janitor.connect(humanoid.ChildAdded, function(child)
			if child:IsA("Animator") then tuneAnimator(child, janitor) end
		end)
	end
	-- Catches Animators created later by tool scripts / custom rigs
	janitor.connect(character.DescendantAdded, function(child)
		if child:IsA("Animator") then tuneAnimator(child, janitor) end
	end)
end

-- Re-assert the multiplier for everything currently playing.
-- Games frequently re-Play or reset speed mid-attack, which is why a
-- one-shot AdjustSpeed on AnimationPlayed often appears to "do nothing".
local function applyAttackSpeedNow()
	if State.AttackSpeedMultiplier == 1.0 then return end
	local character = LocalPlayer.Character
	if not character then return end
	for _, node in ipairs(character:GetDescendants()) do
		if node:IsA("Animator") then
			for _, track in ipairs(node:GetPlayingAnimationTracks()) do
				tuneTrack(track)
			end
		end
	end
end

-- Periodic enforcement (10 Hz, cheap) while a boost is active
task.spawn(function()
	while Runtime.alive do
		if State.AttackSpeedMultiplier ~= 1.0 then
			if not State.GlitchActive then
				applyAttackSpeedNow()
			end
		elseif attackBoostDirty then
			restoreAttackSpeed()
		end
		task.wait(0.1)
	end
end)

local function targetWalkSpeed(humanoid)
	local base = humanoid:GetAttribute("ZenBaseSpeed") or Config.BaseWalkSpeed
	return base * activeMultiplier()
end

local function refreshSpeed(humanoid)
	if not humanoid or humanoid.Parent == nil then return end
	local target = targetWalkSpeed(humanoid)
	if math.abs(humanoid.WalkSpeed - target) > 0.05 then
		humanoid.WalkSpeed = target
	end
end

local function setupCharacter(character)
	local janitor = newJanitor()
	RootJanitor.add(janitor)

	local humanoid = character:WaitForChild("Humanoid", 5)
	if not humanoid then janitor.clean() return end
	currentHumanoid = humanoid

	if not humanoid:GetAttribute("ZenBaseSpeed") then
		humanoid:SetAttribute("ZenBaseSpeed", humanoid.WalkSpeed)
	end
	refreshSpeed(humanoid)

	janitor.connect(humanoid.Died, function() janitor.clean() end)
	janitor.connect(character.Destroying, function() janitor.clean() end)

	-- Attack speed: hook every Animator in the rig (including late ones)
	tuneCharacter(character, janitor)
	task.delay(0.5, function()
		if character.Parent then
			tuneCharacter(character, janitor)
			applyAttackSpeedNow()
		end
	end)

	local applying = false
	janitor.connect(humanoid:GetPropertyChangedSignal("WalkSpeed"), function()
		if applying then return end
		local target = targetWalkSpeed(humanoid)
		if math.abs(humanoid.WalkSpeed - target) > 1 then
			applying = true
			humanoid.WalkSpeed = target
			applying = false
		end
	end)
end

if LocalPlayer.Character then task.spawn(setupCharacter, LocalPlayer.Character) end
RootJanitor.connect(LocalPlayer.CharacterAdded, setupCharacter)

-- Multi Jump · held-Space flight + optional precision safe landing -----
RootJanitor.connect(RunService.Heartbeat, function()
	if not State.MultiJumpActive then return end

	local char = LocalPlayer.Character
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	local rootPart = char and char:FindFirstChild("HumanoidRootPart")
	if not humanoid or not rootPart then return end

	-- Hold Space to fly / stay airborne
	if UserInputService:IsKeyDown(Enum.KeyCode.Space) then
		rootPart.AssemblyLinearVelocity = Vector3.new(
			rootPart.AssemblyLinearVelocity.X,
			humanoid.JumpPower * 0.8,
			rootPart.AssemblyLinearVelocity.Z
		)
		return
	end

	-- Optional safe landing
	-- Normal fall speed until we are ~5 studs above a landable surface,
	-- then the downward velocity is zeroed so the final drop is harmless.
	if State.SafeLandActive then
		local vel = rootPart.AssemblyLinearVelocity
		if vel.Y < -20 then
			local params = RaycastParams.new()
			params.FilterType = Enum.RaycastFilterType.Exclude
			params.FilterDescendantsInstances = { char }

			-- RootPart sits ~3 studs above the feet: 3 + 5 = 8 stud probe
			local hit = workspace:Raycast(rootPart.Position, Vector3.new(0, -8, 0), params)
			if hit then
				rootPart.AssemblyLinearVelocity = Vector3.new(vel.X, 0, vel.Z)
			end
		end
	end
end)

-- =====================================================================
--  3 · GLITCH ENGINE (one shared Heartbeat)
-- =====================================================================
local STRIP_CLASSES = {
	Script = true, LocalScript = true, ModuleScript = true,
	Sound = true, ParticleEmitter = true, Trail = true, Beam = true,
	Fire = true, Smoke = true, Sparkles = true,
	BillboardGui = true, SurfaceGui = true, Decal = true, Texture = true,
}

local lastGhostTick = 0
local jitteredTracks = setmetatable({}, { __mode = "k" })
local restorePending = false

local function createGhostClone(character)
	local prev = character.Archivable
	character.Archivable = true
	local ok, clone = pcall(character.Clone, character)
	character.Archivable = prev
	if not ok or not clone then return end

	local humanoid = clone:FindFirstChildOfClass("Humanoid")
	if humanoid then humanoid:Destroy() end
	local animator = clone:FindFirstChildWhichIsA("Animator", true)
	if animator then animator:Destroy() end

	local fade = TweenInfo.new(Config.GhostLifetime, Enum.EasingStyle.Quad, Enum.EasingDirection.In)

	for _, node in ipairs(clone:GetDescendants()) do
		if node:IsA("BasePart") then
			node.Anchored = true
			node.CanCollide = false
			node.CanTouch = false
			node.CanQuery = false
			node.CastShadow = false
			node.Transparency = math.max(node.Transparency, 0.55)
			local c = node.Color
			node.Color = Color3.new(c.R * 0.6, c.G * 0.85, c.B)
			TweenService:Create(node, fade, {
				Transparency = 1,
				Size = node.Size * 0.82,
			}):Play()
		elseif STRIP_CLASSES[node.ClassName] then
			node:Destroy()
		end
	end

	clone.Parent = workspace
	Debris:AddItem(clone, Config.GhostLifetime)
end

local function watchAnimations(animator, janitor)
	if not animator then return end
	local function attach(track)
		jitteredTracks[track] = { lastSkip = 0 }
	end
	janitor.connect(animator.AnimationPlayed, attach)
	for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
		attach(track)
	end
end

-- Attach animation watching to the current character and every respawn
local function attachAnimationWatch(character)
	local humanoid = character:WaitForChild("Humanoid", 5)
	if not humanoid then return end
	local animator = humanoid:FindFirstChildOfClass("Animator")
	if animator then watchAnimations(animator, RootJanitor) end
end

if LocalPlayer.Character then
	task.spawn(attachAnimationWatch, LocalPlayer.Character)
end
RootJanitor.connect(LocalPlayer.CharacterAdded, attachAnimationWatch)

RootJanitor.connect(RunService.Heartbeat, function()
	if not State.GlitchActive then
		if restorePending then
			restorePending = false
			for track in pairs(jitteredTracks) do
				if track.IsPlaying then track:AdjustSpeed(1) end
			end
		end
		return
	end
	restorePending = true

	local character = LocalPlayer.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local rootPart = character and character:FindFirstChild("HumanoidRootPart")
	local now = os.clock()
	local mult = math.clamp(activeMultiplier(), Config.MinSpeedMultiplier, Config.MaxSpeedMultiplier)

	if humanoid and rootPart then
		local moving = humanoid.MoveDirection.Magnitude > 0
			or rootPart.AssemblyLinearVelocity.Magnitude > 0.1
		if moving and now - lastGhostTick >= Config.GhostFrameTime / mult then
			lastGhostTick = now
			createGhostClone(character)
		end
	end

	local skipEvery = Config.AnimSkipBase / mult
	for track, meta in pairs(jitteredTracks) do
		if track.IsPlaying then
			track:AdjustSpeed(0)
			if now - meta.lastSkip >= skipEvery then
				meta.lastSkip = now
				local skip = 0.1 + math.random() * 0.1
				local length = math.max(track.Length, 0.05)
				track.TimePosition = (track.TimePosition + skip) % length
			end
		end
	end
end)

-- =====================================================================
--  4 · INSTANT INTERACTIONS
-- =====================================================================
local Prompts = {}
local originalHoldTimes = setmetatable({}, { __mode = "k" })

local function neuterPrompt(prompt)
	if prompt:IsA("ProximityPrompt") and prompt.HoldDuration > 0 then
		originalHoldTimes[prompt] = prompt.HoldDuration
		prompt.HoldDuration = 0
	end
end

RootJanitor.connect(ProximityPromptService.PromptShown, function(prompt)
	if State.InstantInteractions then neuterPrompt(prompt) end
end)

function Prompts.setEnabled(on)
	State.InstantInteractions = on
	if on then
		task.spawn(function()
			for _, node in ipairs(workspace:GetDescendants()) do
				if node:IsA("ProximityPrompt") then neuterPrompt(node) end
			end
		end)
	else
		for prompt, hold in pairs(originalHoldTimes) do
			if prompt.Parent then prompt.HoldDuration = hold end
		end
		table.clear(originalHoldTimes)
	end
end

-- =====================================================================
--  5 · ZEN GLOW
-- =====================================================================
local Glow = {}

local bloom = Instance.new("BloomEffect")
bloom.Name = "ZenBloom"
bloom.Intensity = 0.6
bloom.Size = 32
bloom.Threshold = 0.95
bloom.Enabled = State.KillGlowActive
bloom.Parent = Lighting

local tint = Instance.new("ColorCorrectionEffect")
tint.Name = "ZenTint"
tint.Saturation = 0.2
tint.Contrast = 0.05
tint.TintColor = Color3.fromRGB(214, 255, 232)
tint.Enabled = State.KillGlowActive
tint.Parent = Lighting

RootJanitor.add(bloom)
RootJanitor.add(tint)

function Glow.setEnabled(on)
	State.KillGlowActive = on
	bloom.Enabled = on
	tint.Enabled = on
end

-- =====================================================================
--  6 · CONTROL PANEL (single Misc column)
-- =====================================================================
local THEME = {
	bg     = Color3.fromRGB(13, 15, 14),
	panel  = Color3.fromRGB(20, 23, 22),
	stroke = Color3.fromRGB(38, 46, 42),
	accent = Color3.fromRGB(124, 255, 171),
	text   = Color3.fromRGB(232, 242, 236),
	dim    = Color3.fromRGB(143, 163, 154),
	off    = Color3.fromRGB(45, 55, 50),
}

local function new(className, props, parent)
	local inst = Instance.new(className)
	for key, value in pairs(props) do
		if key ~= "Parent" then inst[key] = value end
	end
	inst.Parent = parent
	return inst
end

local PanelGui = Instance.new("ScreenGui")
PanelGui.Name = "ZenGlitchPanel"
PanelGui.ResetOnSpawn = false
PanelGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
PanelGui.DisplayOrder = 999

local panel = new("Frame", {
	Name = "Panel",
	Size = UDim2.fromOffset(276, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	Position = UDim2.new(0, 24, 0.5, 0),
	AnchorPoint = Vector2.new(0, 0.5),
	BackgroundColor3 = THEME.bg,
	BorderSizePixel = 0,
	Active = true,
}, PanelGui)
new("UICorner", { CornerRadius = UDim.new(0, 10) }, panel)
new("UIStroke", { Color = THEME.stroke, Thickness = 1 }, panel)

local header = new("Frame", {
	Name = "Header",
	Size = UDim2.new(1, 0, 0, 40),
	BackgroundColor3 = THEME.panel,
	BorderSizePixel = 0,
}, panel)
new("UICorner", { CornerRadius = UDim.new(0, 10) }, header)

new("TextLabel", {
	Size = UDim2.new(1, -72, 1, 0),
	Position = UDim2.fromOffset(12, 0),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	TextSize = 12,
	TextXAlignment = Enum.TextXAlignment.Left,
	TextColor3 = THEME.accent,
	Text = "ZEN GLITCH  ·  MISC",
}, header)

local minBtn = new("TextButton", {
	Size = UDim2.fromOffset(22, 22),
	Position = UDim2.new(1, -50, 0.5, 0),
	AnchorPoint = Vector2.new(0, 0.5),
	BackgroundColor3 = THEME.off,
	TextColor3 = THEME.text,
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	Text = "–",
	AutoButtonColor = false,
}, header)
new("UICorner", { CornerRadius = UDim.new(0, 6) }, minBtn)

local closeBtn = new("TextButton", {
	Size = UDim2.fromOffset(22, 22),
	Position = UDim2.new(1, -24, 0.5, 0),
	AnchorPoint = Vector2.new(0, 0.5),
	BackgroundColor3 = THEME.off,
	TextColor3 = Color3.fromRGB(255, 100, 100),
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	Text = "×",
	AutoButtonColor = false,
}, header)
new("UICorner", { CornerRadius = UDim.new(0, 6) }, closeBtn)

local content = new("Frame", {
	Name = "Content",
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	Position = UDim2.fromOffset(0, 40),
	BackgroundTransparency = 1,
}, panel)
new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, content)
new("UIPadding", {
	PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 12),
	PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10),
}, content)

local function addSectionLabel(text)
	new("TextLabel", {
		Size = UDim2.new(1, 0, 0, 16),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 10,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = THEME.dim,
		Text = string.upper(text),
	}, content)
end

-- Toggle factory (parent defaults to content; optional indent + visibility)
local function addToggle(label, get, set, opts)
	opts = opts or {}
	local row = new("Frame", {
		Size = UDim2.new(1, 0, 0, 34),
		BackgroundColor3 = THEME.panel,
		BorderSizePixel = 0,
		Visible = (opts.visible ~= false),
	}, content)
	new("UICorner", { CornerRadius = UDim.new(0, 8) }, row)

	new("TextLabel", {
		Size = UDim2.new(1, -58, 1, 0),
		Position = UDim2.fromOffset(11, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = (opts.muted and THEME.dim or THEME.text),
		Text = label,
	}, row)

	local switch = new("TextButton", {
		Size = UDim2.fromOffset(38, 20),
		Position = UDim2.new(1, -48, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5),
		BackgroundColor3 = THEME.off,
		Text = "",
		AutoButtonColor = false,
	}, row)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, switch)

	local knob = new("Frame", {
		Size = UDim2.fromOffset(14, 14),
		Position = UDim2.new(0, 3, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
	}, switch)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, knob)

	local function paint()
		local on = get()
		switch.BackgroundColor3 = on and THEME.accent or THEME.off
		TweenService:Create(knob, TweenInfo.new(0.15, Enum.EasingStyle.Quad), {
			Position = on and UDim2.new(1, -17, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
		}):Play()
	end

	switch.MouseButton1Click:Connect(function()
		set(not get())
		paint()
	end)
	paint()
	return row
end

-- Stepper factory
local stepperRegistry = {}

local function addStepper(label, id, get, set, minV, maxV, step)
	local row = new("Frame", {
		Size = UDim2.new(1, 0, 0, 34),
		BackgroundColor3 = THEME.panel,
		BorderSizePixel = 0,
	}, content)
	new("UICorner", { CornerRadius = UDim.new(0, 8) }, row)

	local title = new("TextLabel", {
		Size = UDim2.new(1, -118, 1, 0),
		Position = UDim2.fromOffset(11, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = THEME.text,
		Text = label,
	}, row)

	local group = new("Frame", {
		Size = UDim2.new(0, 100, 1, 0),
		Position = UDim2.new(1, -10, 0, 0),
		AnchorPoint = Vector2.new(1, 0),
		BackgroundTransparency = 1,
	}, row)

	local value = new("TextLabel", {
		Size = UDim2.new(0, 42, 1, 0),
		Position = UDim2.new(0, 30, 0, 0),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextColor3 = THEME.accent,
		Text = string.format("%.2fx", get()),
	}, group)

	local function bump(dir)
		if id == "fast" and State.SpeedMode ~= "Fast" then return end
		if id == "slow" and State.SpeedMode ~= "Slow" then return end
		local v = math.clamp(math.floor((get() + dir * step) * 100 + 0.5) / 100, minV, maxV)
		set(v)
		value.Text = string.format("%.2fx", v)
		if id == "fast" or id == "slow" then
			if currentHumanoid then refreshSpeed(currentHumanoid) end
		elseif id == "atk" then
			applyAttackSpeedNow()
		end
	end

	local minus = new("TextButton", {
		Size = UDim2.fromOffset(24, 22), Position = UDim2.new(0, 0, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5), BackgroundColor3 = THEME.off,
		TextColor3 = THEME.text, Font = Enum.Font.GothamBold,
		TextSize = 12, Text = "-", AutoButtonColor = false,
	}, group)
	new("UICorner", { CornerRadius = UDim.new(0, 6) }, minus)

	local plus = new("TextButton", {
		Size = UDim2.fromOffset(24, 22), Position = UDim2.new(1, 0, 0.5, 0),
		AnchorPoint = Vector2.new(1, 0.5), BackgroundColor3 = THEME.off,
		TextColor3 = THEME.text, Font = Enum.Font.GothamBold,
		TextSize = 12, Text = "+", AutoButtonColor = false,
	}, group)
	new("UICorner", { CornerRadius = UDim.new(0, 6) }, plus)

	minus.MouseButton1Click:Connect(function() bump(-1) end)
	plus.MouseButton1Click:Connect(function() bump(1) end)

	stepperRegistry[id] = { title = title, val = value, minus = minus, plus = plus }
end

local function updateStepperVisuals()
	for id, ui in pairs(stepperRegistry) do
		local isActive = (id == "atk") or (State.SpeedMode:lower() == id)
		local trans = isActive and 0 or 0.6
		ui.title.TextTransparency = trans
		ui.val.TextTransparency = trans
		ui.minus.BackgroundTransparency = math.min(1, 0.45 + trans)
		ui.minus.TextTransparency = trans
		ui.plus.BackgroundTransparency = math.min(1, 0.45 + trans)
		ui.plus.TextTransparency = trans
		ui.minus.Active = isActive
		ui.plus.Active = isActive
	end
end

-- Wiring --------------------------------------------------------------
addSectionLabel("automation")
addToggle("instant interact",
	function() return State.InstantInteractions end,
	Prompts.setEnabled
)

addSectionLabel("movement")
addToggle("no clip",
	function() return State.NoClipActive end,
	NoClip.setEnabled
)

-- Multi Jump + nested Safe Landing
local safeLandRow
addToggle("multi jump",
	function() return State.MultiJumpActive end,
	function(v)
		State.MultiJumpActive = v
		-- Safe Landing is nested: it only appears while Multi Jump is on.
		-- Its value is preserved (and ignored while Multi Jump is off).
		if safeLandRow then safeLandRow.Visible = v end
	end
)

safeLandRow = addToggle("↳ safe landing",
	function() return State.SafeLandActive end,
	function(v) State.SafeLandActive = v end,
	{ muted = true, visible = State.MultiJumpActive }
)

addStepper("fast speed", "fast",
	function() return State.CurrentSpeedMultiplier end,
	function(v) State.CurrentSpeedMultiplier = v end,
	1.0, 10, 0.25)
addStepper("slow speed", "slow",
	function() return State.SlowSpeedMultiplier end,
	function(v) State.SlowSpeedMultiplier = v end,
	1.0, 10, 0.25)

local modeBtn = new("TextButton", {
	Size = UDim2.new(1, 0, 0, 30),
	BackgroundColor3 = THEME.off,
	TextColor3 = THEME.accent,
	Font = Enum.Font.GothamBold,
	TextSize = 12,
	Text = "MODE: " .. string.upper(State.SpeedMode),
	AutoButtonColor = false,
}, content)
new("UICorner", { CornerRadius = UDim.new(0, 8) }, modeBtn)
modeBtn.MouseButton1Click:Connect(function()
	State.SpeedMode = (State.SpeedMode == "Fast") and "Slow" or "Fast"
	modeBtn.Text = "MODE: " .. string.upper(State.SpeedMode)
	updateStepperVisuals()
	if currentHumanoid then refreshSpeed(currentHumanoid) end
end)
updateStepperVisuals()

addSectionLabel("combat")
addStepper("attack speed", "atk",
	function() return State.AttackSpeedMultiplier end,
	function(v) State.AttackSpeedMultiplier = v end,
	0.25, 10, 0.25)

addSectionLabel("visuals")
addToggle("full bright",
	function() return State.FullBrightActive end,
	FullBright.setEnabled
)
addToggle("player esp",
	function() return State.PlayerESPActive end,
	ESP.setEnabled)
addToggle("zen glow",
	function() return State.KillGlowActive end,
	Glow.setEnabled)
addToggle("glitch trail",
	function() return State.GlitchActive end,
	function(v) State.GlitchActive = v end)

new("TextLabel", {
	Size = UDim2.new(1, 0, 0, 14),
	BackgroundTransparency = 1,
	Font = Enum.Font.Gotham,
	TextSize = 10,
	TextColor3 = THEME.dim,
	Text = "ALT / RightShift toggle · × unload",
}, content)

-- Dragging ------------------------------------------------------------
local dragging, dragStart, startPos = false, nil, nil

header.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch then
		dragging = true
		dragStart = input.Position
		startPos = panel.Position
		input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				dragging = false
			end
		end)
	end
end)

RootJanitor.connect(UserInputService.InputChanged, function(input)
	if not dragging then return end
	if input.UserInputType ~= Enum.UserInputType.MouseMovement
		and input.UserInputType ~= Enum.UserInputType.Touch then
		return
	end
	local delta = input.Position - dragStart
	panel.Position = UDim2.new(
		startPos.X.Scale, startPos.X.Offset + delta.X,
		startPos.Y.Scale, startPos.Y.Offset + delta.Y
	)
end)

-- Minimize / unload / keybind -----------------------------------------
minBtn.MouseButton1Click:Connect(function()
	content.Visible = not content.Visible
	minBtn.Text = content.Visible and "–" or "+"
end)

closeBtn.MouseButton1Click:Connect(function()
	saveSettings()
	RootJanitor.clean()
	_G.__ZenGlitchJanitor = nil
	print("[ZenGlitch] Misc unloaded — every connection and instance cleaned")
end)

RootJanitor.connect(UserInputService.InputBegan, function(input, gameProcessed)
	if gameProcessed then return end
	if input.KeyCode == Config.ToggleKey
		or input.KeyCode == Enum.KeyCode.LeftAlt
		or input.KeyCode == Enum.KeyCode.RightAlt then
		panel.Visible = not panel.Visible
	end
end)

-- Boot ----------------------------------------------------------------
RootJanitor.add(PanelGui)
PanelGui.Parent = LocalPlayer:WaitForChild("PlayerGui")

-- Restore saved feature preferences after the panel is ready.
NoClip.setEnabled(State.NoClipActive)
FullBright.setEnabled(State.FullBrightActive)

-- Persist immediately so a fresh reload keeps the panel's setup
saveSettings()

-- Only reload a hosted copy of THIS updated script, never the old source.
if queue_on_teleport and Config.ReloadUrl ~= "" then
	queue_on_teleport(string.format([[
		repeat task.wait() until game:IsLoaded()
		task.wait(2)
		if _G.__ZenGlitchJanitor then
			pcall(function() _G.__ZenGlitchJanitor.clean() end)
			_G.__ZenGlitchJanitor = nil
		end
		local ok, res = pcall(game.HttpGet, game,
			"https://raw.githubusercontent.com/perpy08/RBXScripts/refs/heads/main/piisshh.lua
		if ok and result then
			local fn = loadstring(result)
			if fn then fn() end
		end
	]], Config.ReloadUrl))
end

print("[ZenGlitch] Universal Misc loaded — Alt / RightShift toggles the panel")
