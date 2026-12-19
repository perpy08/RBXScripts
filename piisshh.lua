--[[
=====================================================================
  PISH by perpy · MISC + FISCH
  MISC tab (universal misc)  +  PISH tab (Fisch autofish module v21)
---------------------------------------------------------------------
  · Horizontal topbar: MISC | PISH — the window resizes for the Pish tab
  · Pish tab hosts Fisch behind a Fluent-compatible UI shim, so its five
    sub-tabs render as vertical buttons on the left (Main, Red Settings,
    Teleport, Shop, Settings) with the page content on the right
  · Fluent, SaveManager and InterfaceManager are inlined as shims —
    no runtime HttpGet, no external UI dependency
  · Single Misc panel - World//Zero and FPS modules removed
  · Multi Jump with optional, nested SAFE LANDING
  · Safe landing: normal fall until ~5 studs above ground,
    then vertical velocity is zeroed for a soft touchdown
  · Event-driven ESP (no per-frame polling)
  · One shared Heartbeat for ghost trail + animation jitter
  · Per-character janitor -> zero connection leaks on respawn
  · Persistence: Pish_Misc.json (State restored on load)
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
	SaveFile           = "Pish_Misc.json",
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
if _G.__PishJanitor then
	pcall(function() _G.__PishJanitor.clean() end)
end
_G.__PishJanitor = RootJanitor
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

-- =====================================================================
--  PISH · window chrome, horizontal top-level tabs, and a
--  Fluent-compatible UI shim that hosts the Fisch module inside this
--  same window (vertical sub-tab rail on the left, page on the right).
-- =====================================================================

local PISH_W, PISH_H = 780, 580
local MISC_W          = 276
local HEADER_H        = 40
local TOPBAR_H        = 36
local CHROME_H        = HEADER_H + TOPBAR_H

local PanelGui = Instance.new("ScreenGui")
PanelGui.Name = "PishPanel"
PanelGui.ResetOnSpawn = false
PanelGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
PanelGui.DisplayOrder = 999

local toastsHost = new("Frame", {
	Name = "Toasts",
	Size = UDim2.fromOffset(262, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	Position = UDim2.new(1, -16, 0, 16),
	AnchorPoint = Vector2.new(1, 0),
	BackgroundTransparency = 1,
}, PanelGui)
new("UIListLayout", {
	Padding = UDim.new(0, 6),
	SortOrder = Enum.SortOrder.LayoutOrder,
	HorizontalAlignment = Enum.HorizontalAlignment.Right,
}, toastsHost)

local panel = new("Frame", {
	Name = "Panel",
	Size = UDim2.fromOffset(MISC_W, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	Position = UDim2.new(0, 24, 0.5, 0),
	AnchorPoint = Vector2.new(0, 0.5),
	BackgroundColor3 = THEME.bg,
	BorderSizePixel = 0,
	Active = true,
}, PanelGui)
new("UICorner", { CornerRadius = UDim.new(0, 10) }, panel)
new("UIStroke", { Color = THEME.stroke, Thickness = 1 }, panel)

-- Header -------------------------------------------------------------
local header = new("Frame", {
	Name = "Header",
	Size = UDim2.new(1, 0, 0, HEADER_H),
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
	Text = "PISH  ·  BY PERPY",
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

-- Top bar (horizontal, two top-level tabs) ---------------------------
local topbar = new("Frame", {
	Name = "Topbar",
	Size = UDim2.new(1, 0, 0, TOPBAR_H),
	Position = UDim2.fromOffset(0, HEADER_H),
	BackgroundColor3 = THEME.panel,
	BorderSizePixel = 0,
	ClipsDescendants = true,
}, panel)

local topbarTag = new("TextLabel", {
	Size = UDim2.new(1, -252, 1, 0),
	Position = UDim2.fromOffset(244, 0),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	TextSize = 9,
	TextXAlignment = Enum.TextXAlignment.Right,
	TextColor3 = THEME.dim,
	Text = "FISCH MODULE  ·  V21",
	Visible = false,
}, topbar)

local tabButtons = {}
local currentTab = "Misc"
local minimized = false
local PishReady = false

-- Body / panes -------------------------------------------------------
local body = new("Frame", {
	Name = "Body",
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	Position = UDim2.fromOffset(0, CHROME_H),
	BackgroundTransparency = 1,
	ClipsDescendants = true,
}, panel)

local content = new("Frame", {
	Name = "MiscPane",
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
}, body)

local pishPane = new("Frame", {
	Name = "PishPane",
	Size = UDim2.new(1, 0, 0, 0),
	BackgroundTransparency = 1,
	Visible = false,
	ClipsDescendants = true,
}, body)

local pishPlaceholder = new("TextLabel", {
	Size = UDim2.new(1, 0, 1, 0),
	BackgroundTransparency = 1,
	Font = Enum.Font.GothamBold,
	TextSize = 12,
	TextColor3 = THEME.dim,
	Text = "LOADING FISCH MODULE…",
}, pishPane)

-- Top-level tab switching --------------------------------------------
local function paintTopbar()
	for name, btn in pairs(tabButtons) do
		local on = (name == currentTab)
		btn.BackgroundColor3 = THEME.accent
		btn.BackgroundTransparency = on and 0 or 1
		btn.TextColor3 = on and THEME.bg or THEME.dim
	end
	topbarTag.Visible = (currentTab == "Pish")
end

local function setTab(name)
	if name == currentTab then return end
	currentTab = name
	local isPish = (name == "Pish")

	pishPane.Visible = isPish
	content.Visible = not isPish

	if isPish then
		panel.AutomaticSize = Enum.AutomaticSize.None
		panel.AnchorPoint = Vector2.new(0.5, 0.5)
		panel.Position = UDim2.new(0.5, 0, 0.5, 0)
		panel.Size = UDim2.fromOffset(PISH_W, minimized and CHROME_H or PISH_H)

		body.AutomaticSize = Enum.AutomaticSize.None
		body.Size = UDim2.new(1, 0, 1, -CHROME_H)

		content.AutomaticSize = Enum.AutomaticSize.None
		content.Size = UDim2.new(1, 0, 0, 0)

		pishPane.Size = UDim2.new(1, 0, 1, 0)
		pishPlaceholder.Visible = not PishReady
	else
		pishPane.Size = UDim2.new(1, 0, 0, 0)
		pishPlaceholder.Visible = false

		body.AutomaticSize = Enum.AutomaticSize.Y
		body.Size = UDim2.new(1, 0, 0, 0)

		content.AutomaticSize = Enum.AutomaticSize.Y
		content.Size = UDim2.new(1, 0, 0, 0)

		panel.AnchorPoint = Vector2.new(0, 0.5)
		panel.Position = UDim2.new(0, 24, 0.5, 0)
		if minimized then
			panel.AutomaticSize = Enum.AutomaticSize.None
			panel.Size = UDim2.fromOffset(MISC_W, CHROME_H)
		else
			panel.AutomaticSize = Enum.AutomaticSize.Y
			panel.Size = UDim2.fromOffset(MISC_W, 0)
		end
	end

	paintTopbar()
end

local function applyMinimized()
	body.Visible = not minimized
	minBtn.Text = minimized and "+" or "–"
	if currentTab == "Pish" then
		panel.Size = UDim2.fromOffset(PISH_W, minimized and CHROME_H or PISH_H)
	elseif minimized then
		panel.AutomaticSize = Enum.AutomaticSize.None
		panel.Size = UDim2.fromOffset(MISC_W, CHROME_H)
	else
		panel.AutomaticSize = Enum.AutomaticSize.Y
		panel.Size = UDim2.fromOffset(MISC_W, 0)
	end
end

-- the minimize button lives in the shared chrome and flips body.Visible
body:GetPropertyChangedSignal("Visible"):Connect(function()
	minimized = not body.Visible
	applyMinimized()
end)

local function makeTopTab(label, x)
	local btn = new("TextButton", {
		Size = UDim2.fromOffset(110, 24),
		Position = UDim2.fromOffset(x, 6),
		BackgroundColor3 = THEME.accent,
		BackgroundTransparency = 1,
		TextColor3 = THEME.dim,
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		Text = string.upper(label),
		AutoButtonColor = false,
	}, topbar)
	new("UICorner", { CornerRadius = UDim.new(0, 7) }, btn)

	btn.MouseEnter:Connect(function()
		if currentTab ~= label then btn.BackgroundTransparency = 0.75 end
	end)
	btn.MouseLeave:Connect(function()
		if currentTab ~= label then btn.BackgroundTransparency = 1 end
	end)
	btn.MouseButton1Click:Connect(function() setTab(label) end)

	tabButtons[label] = btn
	return btn
end

makeTopTab("Misc", 8)
makeTopTab("Pish", 124)
new("Frame", {
	Size = UDim2.new(1, 0, 0, 1),
	Position = UDim2.new(0, 0, 1, -1),
	BackgroundColor3 = THEME.stroke,
	BorderSizePixel = 0,
}, topbar)
paintTopbar()

-- =====================================================================
--  Fluent-compatible shim — exactly the surface the Fisch module calls:
--  CreateWindow / AddTab / SelectTab / Dialog / Notify, and per-tab
--  AddSection / AddToggle / AddDropdown / AddInput / AddButton /
--  AddParagraph, plus Options.<id>:SetValue / UpdateOptions.
-- =====================================================================

local ShimOptions = {}
Options = ShimOptions -- global: the Fisch module reads Options.<id>

local function round(inst, r)
	new("UICorner", { CornerRadius = UDim.new(0, r or 8) }, inst)
	return inst
end

local function hairline(parent, y)
	new("Frame", {
		Size = UDim2.new(1, 0, 0, 1),
		Position = UDim2.new(0, 0, 0, y or 0),
		BackgroundColor3 = THEME.stroke,
		BackgroundTransparency = 0.4,
		BorderSizePixel = 0,
	}, parent)
end

local function fire(list, value)
	for _, fn in ipairs(list) do
		task.spawn(fn, value)
	end
end

local PishFluent = {}

function PishFluent:CreateWindow(opts)
	opts = opts or {}
	pishPlaceholder.Visible = false
	PishReady = true

	local Window = {}
	local railW = (tonumber(opts.TabWidth) or 120) + 24
	local tabs = {}

	local rail = new("Frame", {
		Name = "Rail",
		Size = UDim2.new(0, railW, 1, 0),
		BackgroundColor3 = THEME.panel,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, pishPane)
	new("UIListLayout", {
		Padding = UDim.new(0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, rail)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 10),
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
	}, rail)

	local host = new("Frame", {
		Name = "Pages",
		Size = UDim2.new(1, -railW, 1, 0),
		Position = UDim2.fromOffset(railW, 0),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
	}, pishPane)

	-- free-floating chrome over the rail (pishPane has no list layout)
	new("Frame", {
		Size = UDim2.new(1, 0, 0, 1),
		BackgroundColor3 = THEME.stroke,
		BorderSizePixel = 0,
	}, pishPane)
	new("Frame", {
		Size = UDim2.new(0, 1, 1, 0),
		Position = UDim2.fromOffset(railW - 1, 0),
		BackgroundColor3 = THEME.stroke,
		BorderSizePixel = 0,
	}, pishPane)

	local function repaint()
		for _, t in ipairs(tabs) do
			local btn = t.btn
			if t.active then
				btn.BackgroundTransparency = 0
				btn.TextColor3 = THEME.bg
			elseif t.hover then
				btn.BackgroundTransparency = 0.75
				btn.TextColor3 = THEME.text
			else
				btn.BackgroundTransparency = 1
				btn.TextColor3 = THEME.dim
			end
		end
	end

	function Window:SelectTab(n)
		for i, t in ipairs(tabs) do
			t.active = (i == n)
			t.page.Visible = (i == n)
		end
		repaint()
	end

	function Window:AddTab(tabOpts)
		tabOpts = tabOpts or {}
		local idx = #tabs + 1

		local btn = new("TextButton", {
			Name = "TabBtn" .. idx,
			Size = UDim2.new(1, -4, 0, 32),
			BackgroundColor3 = THEME.accent,
			BackgroundTransparency = 1,
			TextColor3 = THEME.dim,
			Font = Enum.Font.GothamBold,
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = string.upper(tabOpts.Title or ("Tab " .. idx)),
			AutoButtonColor = false,
			LayoutOrder = idx,
		}, rail)
		round(btn, 8)
		new("UIPadding", { PaddingLeft = UDim.new(0, 10) }, btn)

		local page = new("ScrollingFrame", {
			Name = "Page_" .. tostring(tabOpts.Title or idx),
			Size = UDim2.new(1, 0, 1, 0),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Visible = false,
			ClipsDescendants = true,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			ScrollBarThickness = 4,
			ScrollBarImageColor3 = THEME.off,
		}, host)
		new("UIListLayout", {
			Padding = UDim.new(0, 6),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, page)
		new("UIPadding", {
			PaddingTop = UDim.new(0, 12),
			PaddingBottom = UDim.new(0, 18),
			PaddingLeft = UDim.new(0, 12),
			PaddingRight = UDim.new(0, 14),
		}, page)

		local tab = { page = page, btn = btn, order = 0, active = false, hover = false }
		local function ord()
			tab.order = tab.order + 1
			return tab.order
		end

		btn.MouseEnter:Connect(function() tab.hover = true repaint() end)
		btn.MouseLeave:Connect(function() tab.hover = false repaint() end)
		btn.MouseButton1Click:Connect(function() Window:SelectTab(idx) end)

		tabs[idx] = tab

		-- Section ------------------------------------------------------
		function tab:AddSection(t)
			local text = (type(t) == "table") and (t.Title or "") or tostring(t or "")
			local row = new("TextLabel", {
				Size = UDim2.new(1, 0, 0, 24),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 10,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = THEME.accent,
				Text = string.upper(text),
				LayoutOrder = ord(),
			}, page)
			hairline(row, 22)
			return row
		end

		-- Paragraph ----------------------------------------------------
		function tab:AddParagraph(p)
			p = p or {}
			local box = new("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundColor3 = THEME.panel,
				BorderSizePixel = 0,
				LayoutOrder = ord(),
			}, page)
			round(box, 8)
			new("UIPadding", {
				PaddingTop = UDim.new(0, 8),
				PaddingBottom = UDim.new(0, 8),
				PaddingLeft = UDim.new(0, 11),
				PaddingRight = UDim.new(0, 11),
			}, box)
			new("UIListLayout", { Padding = UDim.new(0, 2) }, box)

			local title = new("TextLabel", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextWrapped = true,
				TextColor3 = THEME.text,
				Text = tostring(p.Title or ""),
			}, box)

			local sub = new("TextLabel", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextWrapped = true,
				TextColor3 = THEME.dim,
				Text = tostring(p.Content or ""),
				Visible = (p.Content ~= nil and p.Content ~= ""),
			}, box)

			local api = {}
			function api:SetTitle(v) title.Text = tostring(v or "") end
			function api:SetContent(v)
				sub.Text = tostring(v or "")
				sub.Visible = (sub.Text ~= "")
			end
			return api
		end

		-- Toggle -------------------------------------------------------
		function tab:AddToggle(id, o)
			o = o or {}
			local value = (o.Default == true)
			local callbacks = {}

			local row = new("Frame", {
				Size = UDim2.new(1, 0, 0, 34),
				BackgroundColor3 = THEME.panel,
				BorderSizePixel = 0,
				LayoutOrder = ord(),
			}, page)
			round(row, 8)

			new("TextLabel", {
				Size = UDim2.new(1, -58, 1, 0),
				Position = UDim2.fromOffset(11, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamMedium,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = THEME.text,
				Text = tostring(o.Title or id),
			}, row)

			local sw = new("TextButton", {
				Size = UDim2.fromOffset(38, 20),
				Position = UDim2.new(1, -48, 0.5, 0),
				AnchorPoint = Vector2.new(0, 0.5),
				BackgroundColor3 = THEME.off,
				Text = "",
				AutoButtonColor = false,
			}, row)
			round(sw, 10)

			local knob = new("Frame", {
				Size = UDim2.fromOffset(14, 14),
				Position = UDim2.new(0, 3, 0.5, 0),
				AnchorPoint = Vector2.new(0, 0.5),
				BackgroundColor3 = Color3.new(1, 1, 1),
				BorderSizePixel = 0,
			}, sw)
			round(knob, 7)

			local function paint()
				sw.BackgroundColor3 = value and THEME.accent or THEME.off
				TweenService:Create(knob, TweenInfo.new(0.15, Enum.EasingStyle.Quad), {
					Position = value and UDim2.new(1, -17, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
				}):Play()
			end

			local api = {}
			function api:OnChanged(fn) table.insert(callbacks, fn) return api end
			function api:SetValue(v, fireCb)
				value = (v == true)
				paint()
				if fireCb ~= false then fire(callbacks, value) end
			end
			function api:GetValue() return value end

			sw.MouseButton1Click:Connect(function()
				value = not value
				paint()
				fire(callbacks, value)
			end)

			paint()
			ShimOptions[id] = api
			return api
		end

		-- Dropdown -----------------------------------------------------
		function tab:AddDropdown(id, o)
			o = o or {}
			local multi = (o.Multi == true)
			local value = nil
			local values = {}
			for _, v in ipairs(o.Values or {}) do values[#values + 1] = v end

			local selected = {}
			if multi then
				local d = o.Default
				if type(d) == "table" then
					for k, v in pairs(d) do
						if type(k) == "string" and v then
							selected[k] = true
						elseif type(k) == "number" and v ~= nil then
							selected[tostring(v)] = true
						end
					end
				end
			else
				value = o.Default
				if value == nil and values[1] ~= nil then value = values[1] end
			end

			local callbacks = {}
			local optionList = {}

			local holder = new("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				LayoutOrder = ord(),
			}, page)

			local head = new("TextButton", {
				Size = UDim2.new(1, 0, 0, 34),
				BackgroundColor3 = THEME.panel,
				BorderSizePixel = 0,
				AutoButtonColor = false,
			}, holder)
			round(head, 8)

			new("TextLabel", {
				Size = UDim2.new(1, -282, 1, 0),
				Position = UDim2.fromOffset(11, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamMedium,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = THEME.text,
				Text = tostring(o.Title or id),
			}, head)

			local val = new("TextLabel", {
				Size = UDim2.new(0, 128, 1, 0),
				Position = UDim2.new(1, -139, 0, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 11,
				TextXAlignment = Enum.TextXAlignment.Right,
				TextColor3 = THEME.accent,
				TextTruncate = Enum.TextTruncate.AtEnd,
				Text = "",
			}, head)

			local chevron = new("TextLabel", {
				Size = UDim2.fromOffset(16, 20),
				Position = UDim2.new(1, -10, 0.5, 0),
				AnchorPoint = Vector2.new(1, 0.5),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 11,
				TextColor3 = THEME.dim,
				Text = "▼",
			}, head)

			local list = new("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundColor3 = THEME.bg,
				BorderSizePixel = 0,
				Visible = false,
			}, holder)
			round(list, 8)
			new("UIPadding", {
				PaddingTop = UDim.new(0, 5),
				PaddingBottom = UDim.new(0, 5),
				PaddingLeft = UDim.new(0, 5),
				PaddingRight = UDim.new(0, 5),
			}, list)
			new("UIListLayout", { Padding = UDim.new(0, 3) }, list)

			local function summary()
				if multi then
					local picked = {}
					for k in pairs(selected) do picked[#picked + 1] = tostring(k) end
					table.sort(picked)
					if #picked == 0 then return "–" end
					local s = table.concat(picked, ", ")
					if #s > 26 then s = string.sub(s, 1, 25) .. "…" end
					return s
				end
				if value == nil then return "–" end
				return tostring(value)
			end

			local function paintOptions()
				for _, entry in ipairs(optionList) do
					local on
					if multi then on = selected[tostring(entry.value)] == true
					else on = (entry.value == value) end
					entry.btn.BackgroundColor3 = THEME.off
					entry.btn.BackgroundTransparency = on and 0 or 1
					entry.btn.TextColor3 = on and THEME.accent or THEME.dim
				end
			end

			local function emit()
				val.Text = summary()
				if multi then
					local out = {}
					for k in pairs(selected) do out[k] = true end
					fire(callbacks, out)
				else
					fire(callbacks, value)
				end
			end

			local function buildList()
				for _, entry in ipairs(optionList) do entry.btn:Destroy() end
				table.clear(optionList)
				for i, v in ipairs(values) do
					local opt = new("TextButton", {
						Size = UDim2.new(1, 0, 0, 26),
						BackgroundColor3 = THEME.off,
						BackgroundTransparency = 1,
						Font = Enum.Font.GothamMedium,
						TextSize = 11,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextColor3 = THEME.dim,
						Text = "   " .. tostring(v),
						AutoButtonColor = false,
						LayoutOrder = i,
					}, list)
					round(opt, 6)
					local entry = { btn = opt, value = v }
					opt.MouseButton1Click:Connect(function()
						if multi then
							local key = tostring(v)
							if selected[key] then selected[key] = nil
							else selected[key] = true end
							paintOptions()
						else
							value = v
							list.Visible = false
							chevron.Text = "▼"
							paintOptions()
						end
						emit()
					end)
					optionList[#optionList + 1] = entry
				end
				paintOptions()
			end

			head.MouseButton1Click:Connect(function()
				list.Visible = not list.Visible
				chevron.Text = list.Visible and "▲" or "▼"
			end)

			local api = {}
			function api:OnChanged(fn) table.insert(callbacks, fn) return api end
			function api:GetValue() return multi and selected or value end
			function api:SetValue(v, fireCb)
				if multi then
					selected = {}
					if type(v) == "table" then
						for k, v2 in pairs(v) do
							if type(k) == "string" and v2 then
								selected[k] = true
							elseif type(k) == "number" and v2 ~= nil then
								selected[tostring(v2)] = true
							end
						end
					end
				else
					value = v
				end
				paintOptions()
				if fireCb ~= false then emit() else val.Text = summary() end
			end
			function api:UpdateOptions(newValues)
				values = {}
				for _, v in ipairs(newValues or {}) do values[#values + 1] = v end
				if not multi then
					local found = false
					for _, v in ipairs(values) do if v == value then found = true break end end
					if not found then value = values[1] end
				else
					local keep = {}
					for k in pairs(selected) do
						for _, v in ipairs(values) do
							if tostring(v) == k then keep[k] = true break end
						end
					end
					selected = keep
				end
				buildList()
				val.Text = summary()
			end

			buildList()
			val.Text = summary()
			ShimOptions[id] = api
			return api
		end

		-- Input --------------------------------------------------------
		function tab:AddInput(id, o)
			o = o or {}
			local numeric = (o.Numeric == true)
			local finished = (o.Finished == true)
			local callbacks = {}
			local value = o.Default

			local row = new("Frame", {
				Size = UDim2.new(1, 0, 0, 38),
				BackgroundColor3 = THEME.panel,
				BorderSizePixel = 0,
				LayoutOrder = ord(),
			}, page)
			round(row, 8)

			new("TextLabel", {
				Size = UDim2.new(1, -120, 1, 0),
				Position = UDim2.fromOffset(11, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamMedium,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = THEME.text,
				Text = tostring(o.Title or id),
			}, row)

			local box = new("TextBox", {
				Size = UDim2.new(0, 100, 0, 26),
				Position = UDim2.new(1, -11, 0.5, 0),
				AnchorPoint = Vector2.new(1, 0.5),
				BackgroundColor3 = THEME.bg,
				BorderSizePixel = 0,
				Font = Enum.Font.GothamBold,
				TextSize = 11,
				TextColor3 = THEME.accent,
				ClearTextOnFocus = false,
				Text = (value ~= nil and tostring(value) or ""),
				PlaceholderText = tostring(o.Placeholder or ""),
				PlaceholderTextTransparency = 0.5,
			}, row)
			round(box, 6)
			new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, box)

			local function commit()
				local raw = box.Text
				local v = raw
				if numeric then
					v = tonumber(raw)
					if v == nil then
						if box.Text ~= (value ~= nil and tostring(value) or "") then
							box.Text = (value ~= nil and tostring(value) or "")
						end
						return
					end
				end
				value = v
				fire(callbacks, v)
				if o.Callback then task.spawn(o.Callback, v) end
			end

			if finished then
				box.FocusLost:Connect(function(enter)
					if enter then commit() end
				end)
			else
				box:GetPropertyChangedSignal("Text"):Connect(commit)
			end

			local api = {}
			function api:OnChanged(fn) table.insert(callbacks, fn) return api end
			function api:SetValue(v)
				value = v
				box.Text = (v ~= nil and tostring(v) or "")
			end
			function api:GetValue() return value end

			ShimOptions[id] = api
			return api
		end

		-- Button -------------------------------------------------------
		function tab:AddButton(b)
			b = b or {}
			local h = (b.Description and b.Description ~= "") and 46 or 34
			local row = new("TextButton", {
				Size = UDim2.new(1, 0, 0, h),
				BackgroundColor3 = THEME.off,
				BorderSizePixel = 0,
				AutoButtonColor = false,
				LayoutOrder = ord(),
			}, page)
			round(row, 8)

			new("TextLabel", {
				Size = UDim2.new(1, -22, 0, 16),
				Position = UDim2.fromOffset(11, h == 46 and 7 or 9),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = THEME.accent,
				Text = tostring(b.Title or "Button"),
			}, row)

			if h == 46 then
				new("TextLabel", {
					Size = UDim2.new(1, -22, 0, 13),
					Position = UDim2.fromOffset(11, 25),
					BackgroundTransparency = 1,
					Font = Enum.Font.Gotham,
					TextSize = 10,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextColor3 = THEME.dim,
					Text = tostring(b.Description),
				}, row)
			end

			row.MouseEnter:Connect(function() row.BackgroundColor3 = THEME.stroke end)
			row.MouseLeave:Connect(function() row.BackgroundColor3 = THEME.off end)
			row.MouseButton1Click:Connect(function()
				if b.Callback then task.spawn(b.Callback) end
			end)
			return row
		end

		if idx == 1 then Window:SelectTab(1) end
		return tab
	end

	function Window:Dialog(d)
		d = d or {}
		local dim = new("Frame", {
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = 0.55,
			ZIndex = 60,
		}, PanelGui)

		local box = new("Frame", {
			Size = UDim2.fromOffset(340, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = THEME.panel,
			BorderSizePixel = 0,
			ZIndex = 61,
		}, dim)
		round(box, 10)
		new("UIStroke", { Color = THEME.stroke, Thickness = 1, ZIndex = 61 }, box)
		new("UIPadding", {
			PaddingTop = UDim.new(0, 14),
			PaddingBottom = UDim.new(0, 14),
			PaddingLeft = UDim.new(0, 14),
			PaddingRight = UDim.new(0, 14),
		}, box)
		new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, box)

		new("TextLabel", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = THEME.accent,
			Text = tostring(d.Title or ""),
			ZIndex = 61,
		}, box)

		new("TextLabel", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = THEME.text,
			Text = tostring(d.Content or ""),
			ZIndex = 61,
		}, box)

		local row = new("Frame", {
			Size = UDim2.new(1, 0, 0, 32),
			BackgroundTransparency = 1,
			LayoutOrder = 99,
			ZIndex = 61,
		}, box)

		local buttons = d.Buttons or {}
		if #buttons == 0 then
			buttons = { { Title = "OK" } }
		end
		for i, spec in ipairs(buttons) do
			local b = new("TextButton", {
				Size = UDim2.new(1 / #buttons, -5, 1, 0),
				Position = UDim2.fromScale((i - 1) / #buttons, 0),
				BackgroundColor3 = (i == 1) and THEME.accent or THEME.off,
				TextColor3 = (i == 1) and THEME.bg or THEME.text,
				Font = Enum.Font.GothamBold,
				TextSize = 11,
				Text = tostring(spec.Title or "OK"),
				AutoButtonColor = false,
				ZIndex = 62,
			}, row)
			round(b, 7)
			b.MouseButton1Click:Connect(function()
				dim:Destroy()
				if spec.Callback then task.spawn(spec.Callback) end
			end)
		end
	end

	return Window
end

function PishFluent:Notify(n)
	n = n or {}
	local toast = new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = THEME.panel,
		BorderSizePixel = 0,
	}, toastsHost)
	round(toast, 8)
	new("UIStroke", { Color = THEME.accent, Thickness = 1, Transparency = 0.5 }, toast)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8),
		PaddingLeft = UDim.new(0, 10),
		PaddingRight = UDim.new(0, 10),
	}, toast)
	new("UIListLayout", { Padding = UDim.new(0, 2) }, toast)

	new("TextLabel", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = THEME.accent,
		TextWrapped = true,
		Text = tostring(n.Title or "Pish"),
	}, toast)

	if n.Content and n.Content ~= "" then
		new("TextLabel", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = THEME.text,
			TextWrapped = true,
			Text = tostring(n.Content),
		}, toast)
	end

	task.delay(tonumber(n.Duration) or 4, function()
		if toast.Parent then toast:Destroy() end
	end)
end

local function PishStub()
	return setmetatable({}, {
		__index = function() return function() end end,
	})
end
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
	body.Visible = not body.Visible
	minBtn.Text = body.Visible and "–" or "+"
end)

closeBtn.MouseButton1Click:Connect(function()
	saveSettings()
	RootJanitor.clean()
	_G.__PishJanitor = nil
	print("[Pish] Misc unloaded — every connection and instance cleaned")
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
		if _G.__PishJanitor then
			pcall(function() _G.__PishJanitor.clean() end)
			_G.__PishJanitor = nil
		end
		local ok, res = pcall(game.HttpGet, game,
			"https://raw.githubusercontent.com/perpy08/RBXScripts/refs/heads/main/piisshh.lua
		if ok and result then
			local fn = loadstring(result)
			if fn then fn() end
		end
	]], Config.ReloadUrl))
end

print("[Pish] loaded — Alt / RightShift toggles the panel · MISC / PISH topbar switches modules")

-- =====================================================================
--  PISH TAB · Fisch module (tgfgrrf/Fisch v21) hosted inside this GUI
-- =====================================================================
task.spawn(function()

if getgenv().LoadedFisch then
    return
end

-- loadstring(game:HttpGet("https://raw.githubusercontent.com/tgfgrrf/Fisch/refs/heads/main/Fisch.lua"))()

getgenv().LoadedFisch = true

print("[Pish] Fisch module v21 attached to the Pish tab")
local AutoAurora = false
local AutoKickSer = false
_G.Settings = {
    Farm = {
        Position = {},
        Mode = "Save Position",--"Trash","Level","Enchant Relic","Save Position","Freez"
        SelectBoat = "",
        EnableBoat = false,
        Enable = false,

        Cast = {
            Mode = "Perfect", -- Perfect,Random
            Enable = true
        },

        Shake = {
            Delay = 0.1,
            Enable = true
        },

        Reel = {
            Bar = "Center", -- Center , Large
            Mode = "Fast[Risk]",-- Center, Large ,Safe 80,Fast[Risk]
            ReelBarprogress = 0.67,
            Enable = true
        },

        Rod = {
            Admin_Event = "Flimsy Rod",
            FarmRod = "Flimsy Rod",
            ScyllaRod = "Flimsy Rod",
            MossjawRod = "Flimsy Rod"
        },
    },

    Boss = {
        SelectBoss = {},
        Mode = "With Farm",--with Farm ,Re Day
        Enable = false
    },

    Fish = {
        SellAll = true
    },

    Daily_Shop = {
        SelectItem = {},
        Enable = true
    },
}

function ClickMiddle()
    game:GetService("VirtualInputManager"):SendMouseButtonEvent(workspace.CurrentCamera.ViewportSize.X/2,workspace.CurrentCamera.ViewportSize.Y/2,0,true,a,1)
    game:GetService("VirtualInputManager"):SendMouseButtonEvent(workspace.CurrentCamera.ViewportSize.X/2,workspace.CurrentCamera.ViewportSize.Y/2,0,false,a,1)    
end 

function ClickCamera()
	game:GetService("VirtualUser"):CaptureController()
	game:GetService("VirtualUser"):ClickButton1(Vector2.new(851, 158), game:GetService("Workspace").Camera.CFrame)
end
function Click()
	game:GetService("VirtualUser"):CaptureController()
	game:GetService("VirtualUser"):Button1Down(Vector2.new(1280, 672))
end





repeat wait() until game:IsLoaded()
repeat wait() until game.Players.LocalPlayer
local plr = game.Players.LocalPlayer
repeat wait() until plr.Character
repeat wait() until plr.Character:FindFirstChild("HumanoidRootPart")
repeat wait() until plr.Character:FindFirstChild("Humanoid")
repeat wait() ClickMiddle() until (function() local ok, v = pcall(function() return game:GetService("Players").LocalPlayer.PlayerGui.loading.Enabled end) return (not ok) or (v == false) end)()


task.wait(3)

getgenv().Load = function()
    print("Loaded!")
	if readfile and writefile and isfile and isfolder then
		if not isfolder("Hypexz V2") then
			makefolder("Hypexz V2")
		end
		if not isfolder("Hypexz V2/Fisch/") then
			makefolder("Hypexz V2/Fisch/")
		end
		if not isfile("Hypexz V2/Fisch/US_" .. game.Players.LocalPlayer.Name .. ".json") then
			writefile("Hypexz V2/Fisch/US_" .. game.Players.LocalPlayer.Name .. ".json", game:GetService("HttpService"):JSONEncode(_G.Settings))
		else
			local Decode = game:GetService("HttpService"):JSONDecode(readfile("Hypexz V2/Fisch/US_" .. game.Players.LocalPlayer.Name .. ".json"))
			for i,v in pairs(Decode) do
				_G.Settings[i] = v
			end
		end
	else
		return warn("Status : Undetected Executor")
	end
end

getgenv().SaveSetting = function()
    -- print("Save!")
	if readfile and writefile and isfile and isfolder then
		if not isfile("Hypexz V2/Fisch/US_" .. game.Players.LocalPlayer.Name .. ".json") then
			getgenv().Load()
		else
			local Decode = game:GetService("HttpService"):JSONDecode(readfile("Hypexz V2/Fisch/US_" .. game.Players.LocalPlayer.Name .. ".json"))
			local Array = {}
			for i,v in pairs(_G.Settings) do
				Array[i] = v
			end
			writefile("Hypexz V2/Fisch/US_" .. game.Players.LocalPlayer.Name .. ".json", game:GetService("HttpService"):JSONEncode(Array))
		end
	else
		return warn("Status : Undetected Executor")
	end
end

getgenv().Load()


local DeviceType = game:GetService("UserInputService").TouchEnabled and "Mobile" or "PC"
if DeviceType == "Mobile" then
    local ClickButton = Instance.new("ScreenGui")
    local MainFrame = Instance.new("Frame")
    local ImageLabel = Instance.new("ImageLabel")
    local TextButton = Instance.new("TextButton")
    local UICorner = Instance.new("UICorner")
    local UICorner_2 = Instance.new("UICorner")

    ClickButton.Name = "ClickButton"
    ClickButton.Parent = game.CoreGui
    ClickButton.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

    MainFrame.Name = "MainFrame"
    MainFrame.Parent = ClickButton
    MainFrame.AnchorPoint = Vector2.new(1, 0)
    MainFrame.BackgroundTransparency = 0.8
    MainFrame.BackgroundColor3 = Color3.fromRGB(38, 38, 38) 
    MainFrame.BorderSizePixel = 0
    MainFrame.Position = UDim2.new(1, -60, 0, 10)
    MainFrame.Size = UDim2.new(0, 45, 0, 45)

    UICorner.CornerRadius = UDim.new(1, 0)
    UICorner.Parent = MainFrame

    UICorner_2.CornerRadius = UDim.new(0, 10)
    UICorner_2.Parent = ImageLabel

    ImageLabel.Parent = MainFrame
    ImageLabel.AnchorPoint = Vector2.new(0.5, 0.5)
    ImageLabel.BackgroundColor3 = Color3.new(0, 0, 0)
    ImageLabel.BorderSizePixel = 0
    ImageLabel.Position = UDim2.new(0.5, 0, 0.5, 0)
    ImageLabel.Size = UDim2.new(0, 45, 0, 45)
    ImageLabel.Image = "rbxassetid://"

    TextButton.Parent = MainFrame
    TextButton.BackgroundColor3 = Color3.new(1, 1, 1)
    TextButton.BackgroundTransparency = 1
    TextButton.BorderSizePixel = 0
    TextButton.Position = UDim2.new(0, 0, 0, 0)
    TextButton.Size = UDim2.new(0, 45, 0, 45)
    TextButton.AutoButtonColor = false
    TextButton.Font = Enum.Font.SourceSans
    TextButton.Text = "Open"
    TextButton.TextColor3 = Color3.new(220, 125, 255)
    TextButton.TextSize = 20

    TextButton.MouseButton1Click:Connect(function()
        game:GetService("VirtualInputManager"):SendKeyEvent(true, "LeftControl", false, game)
        game:GetService("VirtualInputManager"):SendKeyEvent(false, "LeftControl", false, game)
    end)
end


local Fluent = PishFluent
local SaveManager = PishStub()
local InterfaceManager = PishStub()

local Offset 
if DeviceType == "Mobile" then
    Offset = UDim2.fromOffset(464, 368) -- 580 * 0.8 = 464, 460 * 0.8 = 368
elseif DeviceType == "PC" then
    Offset = UDim2.fromOffset(580, 460)
end

local Window = Fluent:CreateWindow({
    Title = "Hypexz V2 ",
    SubTitle = "by dawid",
    TabWidth = 120,
    Size = Offset,--UDim2.fromOffset(580, 460),
    Acrylic = false, -- The blur may be detectable, setting this to false disables blur entirely
    Theme = "Dark",
    MinimizeKey = Enum.KeyCode.LeftControl -- Used when theres no MinimizeKeybind
})

-- local savedPosition = nil
-- if _G.Settings.Farm.Position then
-- 	local sp = _G.Settings.Farm.Position
-- 	if sp.X and sp.Y and sp.Z and sp.Yaw then
-- 		local pos = Vector3.new(sp.X, sp.Y, sp.Z)
-- 		local yawRad = math.rad(sp.Yaw)
-- 		savedPosition = CFrame.new(pos) * CFrame.Angles(0, yawRad, 0)
-- 	end
-- end

local savedPosition = nil
if _G.Settings.Farm.Position then
    local sp = _G.Settings.Farm.Position
    if sp.X and sp.Y and sp.Z and sp.Yaw then
        local pos = Vector3.new(sp.X, sp.Y, sp.Z)
        local yawRad = sp.Yaw
        savedPosition = CFrame.new(pos) * CFrame.Angles(0, yawRad, 0)
        print("Loaded saved position:", savedPosition)
    end
end


game:GetService("Players").LocalPlayer.Idled:connect(function()
	game:GetService("VirtualUser"):Button2Down(Vector2.new(0,0),workspace.CurrentCamera.CFrame)
	wait(1)
	game:GetService("VirtualUser"):Button2Up(Vector2.new(0,0),workspace.CurrentCamera.CFrame)
end)


spawn(function()
    while wait(1) do
        local args = {
            [1] = false
        }

        game:GetService("ReplicatedStorage"):WaitForChild("events"):WaitForChild("afk"):FireServer(unpack(args))
    end
end)


local PlaceID = game.PlaceId
local AllIDs = {}
local foundAnything = ""
local actualHour = os.date("!*t").hour
local Deleted = false
local File = pcall(function()
    AllIDs = game:GetService('HttpService'):JSONDecode(readfile("NotSameServers.json"))
end)
if not File then
    table.insert(AllIDs, actualHour)
    writefile("NotSameServers.json", game:GetService('HttpService'):JSONEncode(AllIDs))
end
function TPReturner()
    local Site;
    if foundAnything == "" then
        Site = game.HttpService:JSONDecode(game:HttpGet('https://games.roblox.com/v1/games/' .. PlaceID .. '/servers/Public?sortOrder=Asc&limit=100'))
    else
        Site = game.HttpService:JSONDecode(game:HttpGet('https://games.roblox.com/v1/games/' .. PlaceID .. '/servers/Public?sortOrder=Asc&limit=100&cursor=' .. foundAnything))
    end
    local ID = ""
    if Site.nextPageCursor and Site.nextPageCursor ~= "null" and Site.nextPageCursor ~= nil then
        foundAnything = Site.nextPageCursor
    end
    local num = 0;
    for i,v in pairs(Site.data) do
        local Possible = true
        ID = tostring(v.id)
        if tonumber(v.maxPlayers) > tonumber(v.playing) then
            for _,Existing in pairs(AllIDs) do
                if num ~= 0 then
                    if ID == tostring(Existing) then
                        Possible = false
                    end
                else
                    if tonumber(actualHour) ~= tonumber(Existing) then
                        local delFile = pcall(function()
                            delfile("NotSameServers.json")
                            AllIDs = {}
                            table.insert(AllIDs, actualHour)
                        end)
                    end
                end
                num = num + 1
            end
            if Possible == true then
                table.insert(AllIDs, ID)
                wait()
                pcall(function()
                    writefile("NotSameServers.json", game:GetService('HttpService'):JSONEncode(AllIDs))
                    wait()
                    game:GetService("TeleportService"):TeleportToPlaceInstance(PlaceID, ID, game.Players.LocalPlayer)
                end)
                wait(4)
            end
        end
    end
end

function Teleport()
    -- paced: the original looped on wait() and re-fetched the servers API every
    -- pass, which rate-limits long before a free server is actually found.
    for _ = 1, 15 do
        pcall(function()
            TPReturner()
            if foundAnything ~= "" then
                TPReturner()
            end
        end)
        task.wait(1)
    end
end

task.spawn(function()
    while wait() do
        game:GetService("CoreGui").RobloxPromptGui.promptOverlay.ChildAdded:Connect(function(child)
            if child.Name == 'ErrorPrompt' and child:FindFirstChild('MessageArea') and child.MessageArea:FindFirstChild("ErrorFrame") then
                Teleport()
            end
        end)
    end
end)



local Autokick = tick()
local TS = game:GetService("TeleportService")
local PL = game:GetService("Players")
spawn(function()
    while task.wait(1) do
        if AutoKickSer and (tick() - Autokick > 1800) then
            local ok, err = pcall(function()
               Teleport()
            end)
            if not ok then
                warn("TPReturner error:", err)
            else
                Autokick = tick() -- reset timestamp after a successful attempt to avoid spamming
            end
        end
    end
end)


local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local Character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
local HumanoidRootPart = Character:FindFirstChild("HumanoidRootPart")

local VirtualInputManager = game:GetService("VirtualInputManager")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualUser = game:GetService("VirtualUser")
local HttpService = game:GetService("HttpService")
local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")

getgenv().Ready = false

local PlayerName = LocalPlayer.Name

local Signals = {
    "Activated",
    "MouseButton1Down",
    "MouseButton2Down",
    "MouseButton1Click",
    "MouseButton2Click"
}
getgenv().rememberPosition = nil
print(getgenv().rememberPosition)


local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")

local function TPB(...)
    local args = {...}
    local target = args[1]
    local RealTarget

    -- === INPUT PARSING ===
    if typeof(target) == "Vector3" then
        RealTarget = CFrame.new(target)
    elseif typeof(target) == "CFrame" then
        RealTarget = target
    elseif typeof(target) == "Instance" and target:IsA("BasePart") then
        RealTarget = target.CFrame
    elseif typeof(target) == "number" and #args >= 3 then
        RealTarget = CFrame.new(args[1], args[2], args[3])
    end

    if not RealTarget then
        warn("TPB: no valid target — nothing to move to")
        return
    end

    local player = game.Players.LocalPlayer
    local character = player.Character
    if not character then return end
    local root = character:FindFirstChild("HumanoidRootPart")
    if not root then return end

    root.CFrame = RealTarget
end
local function TP(...)
    local args = {...}
    local targetPos = args[1]
    local RealTarget

    -- Handle different input types
    if typeof(targetPos) == "Vector3" then
        RealTarget = CFrame.new(targetPos)
    elseif typeof(targetPos) == "CFrame" then
        RealTarget = targetPos
    elseif typeof(targetPos) == "Instance" and targetPos:IsA("BasePart") then
        RealTarget = targetPos.CFrame
    elseif typeof(targetPos) == "number" then
        RealTarget = CFrame.new(unpack(args))  -- {x, y, z}
    else
        warn("TP: Invalid target type")
        return
    end

    local player = game.Players.LocalPlayer
    local character = player.Character or player.CharacterAdded:Wait()
    local humanoid = character:WaitForChild("Humanoid")
    local root = character:WaitForChild("HumanoidRootPart")

    -- Death/respawn handler (no tween cancel needed)
    if humanoid.Health <= 0 then
        -- bounded: the old humanoid never changes Health after a respawn, so the
        -- original "until humanoid.Health > 0" could hang TP (and the farm) forever
        local deadline = os.clock() + 15
        repeat
            task.wait(0.1)
            character = player.Character
            humanoid = character and character:FindFirstChild("Humanoid")
            root = character and character:FindFirstChild("HumanoidRootPart")
        until (humanoid and humanoid.Health > 0 and root) or os.clock() > deadline
        if not (humanoid and root) then
            warn("TP: respawn wait timed out")
            return
        end
        task.wait(0.2)
    end

    -- Instant player teleport
    root.CFrame = RealTarget
end

local autocast_running = false
local originalCastAsync = {}
local autoreel_running = false


local function GetProgressBarScale()
    local ok, result = pcall(function()
        local gui = PlayerGui
        if not gui then return nil end
        local reel = gui:FindFirstChild("reel")
        if not reel then return nil end
        local bar = reel:FindFirstChild("bar")
        if not bar then return nil end
        local progress = bar:FindFirstChild("progress")
        if not progress then return nil end
        local inner = progress:FindFirstChild("bar")
        if not inner then return nil end
        if inner.Size and inner.Size.X and type(inner.Size.X.Scale) == "number" then
            return inner.Size.X.Scale
        end
        return nil
    end)
    if ok then
        return result
    else
        return nil
    end
end


local Rellconnect

local function Reel()
    local RodState = workspace:WaitForChild("PlayerStats")[PlayerName].T[PlayerName].Stats.rod.Value
    local Mode = _G.Settings.Farm.Reel.Mode
    local Bar = _G.Settings.Farm.Reel.Bar
    local BareelProgress = _G.Settings.Farm.Reel.ReelBarprogress
    local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
    
    if playerGui then
        local reel = playerGui:FindFirstChild("reel")
        if reel then
            local bar = reel:FindFirstChild("bar")
            if bar then
                local fish = bar:FindFirstChild("fish")
                local playerbar = bar:FindFirstChild("playerbar")
                
                if fish and playerbar and fish:IsA("GuiObject") and playerbar:IsA("GuiObject") then
                    if _G.Settings.Farm.Reel.Enable then
                        if Bar == "Center" then
                            spawn(function()
                                Rellconnect = game:GetService("RunService").Heartbeat:Connect(function()
                                    pcall(function()
                                        playerbar.Position = UDim2.new(fish.Position.X.Scale, 0, playerbar.Position.Y.Scale, 0)
                                    end)
                                end)
                                if Mode == "Safe 80" then
                                    local prog = GetProgressBarScale()
                                    if prog and prog >= 0.80 then
                                        pcall(function()
                                            ReplicatedStorage.events.reelfinished:FireServer(100, true)
                                            task.wait(0.5)
                                            game:GetService("Players").LocalPlayer.Character:FindFirstChild(RodState).events.reset:FireServer()
                                        end)
                                    end
                                elseif Mode == "Fast[Risk]" then
                                    local prog = GetProgressBarScale()
                                    if prog and prog >= tonumber(BareelProgress) then
                                        pcall(function()
                                            ReplicatedStorage.events.reelfinished:FireServer(100, true)
                                            task.wait(0.5)
                                            game:GetService("Players").LocalPlayer.Character:FindFirstChild(RodState).events.reset:FireServer()
                                        end)
                                    end
                                end
                            end)
                        elseif Bar == "Large" then
                            spawn(function()
                                pcall(function()
                                    playerbar.Size = UDim2.fromScale(1,1)
                                end)
                            end)

                            if Mode == "Safe 80" then
                                local prog = GetProgressBarScale()
                                if prog and prog >= 0.80 then
                                    pcall(function()
                                        ReplicatedStorage.events.reelfinished:FireServer(100, true)
                                        task.wait(0.5)
                                        game:GetService("Players").LocalPlayer.Character:FindFirstChild(RodState).events.reset:FireServer()
                                    end)
                                end
                            elseif Mode == "Fast[Risk]" then
                                local prog = GetProgressBarScale()
                                if prog and prog > tonumber(BareelProgress) then
                                    pcall(function()
                                        ReplicatedStorage.events.reelfinished:FireServer(100, true)
                                        task.wait(0.5)
                                        game:GetService("Players").LocalPlayer.Character:FindFirstChild(RodState).events.reset:FireServer()
                                    end)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end





task.spawn(function()
    game:GetService("RunService").Stepped:Connect(function()
        pcall(function()
            --[World 1]
            if _G.Settings.Farm.Enable
            then
                if game.Players.LocalPlayer.Character:FindFirstChild("HumanoidRootPart") then
                    if not game:GetService("Players").LocalPlayer.Character.HumanoidRootPart:FindFirstChild("BodyVelocity1") then
                        local BodyVelocity = Instance.new("BodyVelocity")
                        BodyVelocity.Name = "BodyVelocity1"
                        BodyVelocity.Parent =  game:GetService("Players").LocalPlayer.Character.HumanoidRootPart
                        BodyVelocity.MaxForce = Vector3.new(10000, 10000, 10000)
                        BodyVelocity.Velocity = Vector3.new(0, 0, 0)
                    end
                    for _, v in pairs(game.Players.LocalPlayer.Character:GetDescendants()) do
                        if v:IsA("BasePart") and v.Name ~= "bobber" and v.Name ~= "handle" then
                            v.CanCollide = false    
                        end
                    end
                    for _,v in pairs(workspace.active.boats[PlayerName][_G.Settings.Farm.SelectBoat]:GetDescendants()) do
                        if v:IsA("BasePart") then
                            v.CanCollide = false    
                            v.Anchored = false
                        end
                    end
                end
            else
                if game.Players.LocalPlayer.Character.HumanoidRootPart:FindFirstChild("BodyVelocity1") then
                    game.Players.LocalPlayer.Character.HumanoidRootPart:FindFirstChild("BodyVelocity1"):Destroy();
                end
            end
        end)
    end)
end)


local function CheckBoatSpawn()
    for i,v in pairs(workspace.active.boats:GetChildren()) do
        if v.Name == (game.Players.LocalPlayer.Name) then
            return true
        end
    end
    return false
end


if not workspace:FindFirstChild("Platform") then
    local part = Instance.new("MeshPart")
    part.Name = "Platform" -- Changed to a more appropriate name
    part.Parent = game.Workspace
    part.Anchored = true
    part.Transparency = 0
    part.Size = Vector3.new(10, 0.5, 10)
end


-- spawn(function()
--     while task.wait() do 
--         pcall(function()
--             workspace:FindFirstChild("Platform").CFrame = CFrame.new(game.Players.LocalPlayer.Character.HumanoidRootPart.CFrame.X,game.Players.LocalPlayer.Character.HumanoidRootPart.CFrame.Y -3.15,game.Players.LocalPlayer.Character.HumanoidRootPart.CFrame.Z)
--         end)
--     end
-- end)



local function rememberPosition()
    spawn(function()
        local initialCFrame = HumanoidRootPart.CFrame
 
        local bodyVelocity = Instance.new("BodyVelocity")
        bodyVelocity.Velocity = Vector3.new(0, 0, 0)
        bodyVelocity.MaxForce = Vector3.new(math.huge, math.huge, math.huge)
        bodyVelocity.Parent = HumanoidRootPart
 
        local bodyGyro = Instance.new("BodyGyro")
        bodyGyro.MaxTorque = Vector3.new(math.huge, math.huge, math.huge)
        bodyGyro.D = 100
        bodyGyro.P = 10000
        bodyGyro.CFrame = initialCFrame
        bodyGyro.Parent = HumanoidRootPart
 
        while AutoFreeze do
            HumanoidRootPart.CFrame = initialCFrame
            task.wait(0.01)
        end
        if bodyVelocity then
            bodyVelocity:Destroy()
        end
        if bodyGyro then
            bodyGyro:Destroy()
        end
    end)
end


--Hypexz provides Lucide Icons https://lucide.dev/icons/ for the tabs, icons are optional
local Tabs = {
    Main = Window:AddTab({ Title = "Main", Icon = "home" }),
    Rod = Window:AddTab({ Title = "Red Settings",Icon = "glass-water"}),
    Teleport = Window:AddTab{Title = "Teleport",Icon = "map"},
    Shop = Window:AddTab({Title = "Shop",Icon = "shopping-cart"}),
    Settings = Window:AddTab({ Title = "Settings", Icon = "settings" })
}



local FarmSection = Tabs.Main:AddSection("Status")


local tmme = Tabs.Main:AddParagraph({
    Title = ""
})


spawn(function()
    while wait() do
        pcall(function()
            local scripttime = game.Workspace.DistributedGameTime
            local seconds = scripttime%60
            local minutes = math.floor(scripttime/60%60)
            local hours = math.floor(scripttime/3600)
            local tempo = string.format("%.0f Hour , %.0f Minute , %.0f Second", hours ,minutes, seconds)
            tmme:SetTitle(tempo)
        end)
    end
end)

local Status = Tabs.Main:AddParagraph({
    Title = "Status : N/A"
})

local tmsme = Tabs.Main:AddParagraph({
    Title = "Status Ready : N/A"
})

spawn(function()
    while wait(1) do
        pcall(function()
            if getgenv().Ready then
                tmsme:SetTitle("Status Ready : True")
            else
                tmsme:SetTitle("Status Ready : False")
            end
        end)
    end
end)

local tmssme = Tabs.Main:AddParagraph({
    Title = "Status Farm : N/A"
})






local FarmSection = Tabs.Main:AddSection("Main")



Tabs.Main:AddButton({
    Title = "Set Position Farm",
    Callback = function()
        Window:Dialog({
            Title = "Save Notify",
            Content = "Confirm For Save Position",
            Buttons = {
                {
                    Title = "Confirm",
                    Callback = function()
                        if HumanoidRootPart then
                            -- ToEulerAnglesYXZ returns (x, y, z); the old code stored x (pitch)
                            local _, savedYaw = HumanoidRootPart.CFrame:ToEulerAnglesYXZ()
                            _G.Settings.Farm.Position = {
                                X = HumanoidRootPart.CFrame.X,
                                Y = HumanoidRootPart.CFrame.Y,
                                Z = HumanoidRootPart.CFrame.Z,
                                Yaw = savedYaw
                            }
                            getgenv().SaveSetting()
                            savedPosition = HumanoidRootPart.CFrame
                            print("Position Saved!")
                        else
                            print("HumanoidRootPart not found!")
                        end
                    end
                },
                {
                    Title = "Cancel",
                    Callback = function()
                        print("Cancle Succ")
                    end
                }
            }
        })
    end
})

local StartFarmTogle = Tabs.Main:AddToggle("StartFarmTogle", {Title = "Enable Farm", Default = _G.Settings.Farm.Enable })
StartFarmTogle:OnChanged(function(value)
    _G.Settings.Farm.Enable = value
    getgenv().SaveSetting()
end)

local BossFarmTogle = Tabs.Main:AddToggle("BossFarmTogle", {Title = "Enable Boss Farm", Default = _G.Settings.Boss.Enable })
BossFarmTogle:OnChanged(function(value)
   _G.Settings.Boss.Enable = value
    getgenv().SaveSetting()
end)


local SellallTogle = Tabs.Main:AddToggle("SellallTogle", {Title = "Auto Sell [All]", Default = _G.Settings.Fish.SellAll })
SellallTogle:OnChanged(function(value)
    _G.Settings.Fish.SellAll = value
    getgenv().SaveSetting()
end)


local SellAllEvent = ReplicatedStorage:WaitForChild("events"):WaitForChild("SellAll")

-- Initialize sell timer
local Selltime = tick()

-- Start the auto-sell loop
spawn(function()
    while task.wait() do
        if not _G.Settings.Fish.SellAll then return end
        if tick() - Selltime >= 600 then
            local success, err = pcall(function()
                SellAllEvent:InvokeServer()
            end)
            if success then
                Selltime = tick() -- Reset timer only on success
                print("Sold all fish!",tick())
            else
                warn("Failed to sell: " .. tostring(err))
            end
        end
    end
end)


local function ChangRod(rodName)
    local attempts = 0
    repeat task.wait() 
        game:GetService("ReplicatedStorage").packages.Net["RF/Rod/Equip"]:InvokeServer(rodName)
    attempts = attempts + 1
    until LocalPlayer.Backpack:FindFirstChild(rodName) or Character:FindFirstChild(rodName) or attempts >= 30
    if not (LocalPlayer.Backpack:FindFirstChild(rodName) or Character:FindFirstChild(rodName)) then
        warn("[Pish] Rod equip timed out — check FarmRod/ScyllaRod/MossjawRod names")
    end
    print("Changed Rod : ",rodName)
end



local function ensureRod(rodName)
    local Backpack = LocalPlayer:WaitForChild("Backpack")
    if not Backpack:FindFirstChild(rodName) and not Character:FindFirstChild(rodName) then
        print("Ensure : ",rodName)
        local attempts = 0
        repeat task.wait() 
            game:GetService("ReplicatedStorage").packages.Net["RF/Rod/Equip"]:InvokeServer(rodName)
        attempts = attempts + 1
        until LocalPlayer.Backpack:FindFirstChild(rodName) or Character:FindFirstChild(rodName) or attempts >= 30
        if not (LocalPlayer.Backpack:FindFirstChild(rodName) or Character:FindFirstChild(rodName)) then
            warn("[Pish] Rod equip timed out — check the rod name in Red Settings")
        end
        print("Change Rod Success",rodName)
        return
    end
end

local function ActivateTotem()
    local Equiped = Character:FindFirstChild("Sundial Totem")
    if Equiped then
        Equiped:Activate()
        return true
    end
    return false
end


local function TeleportMode()
    local Mode = _G.Settings.Farm.Mode
    if Mode == "Trash" then
        Status:SetTitle("Status : Farm Trash")
        return CFrame.new(-1143.84082, 134.632812, -1080.47131, 0.986154318, 7.84733611e-09, -0.165830299, -1.20236212e-08, 1, -2.4180201e-08, 0.165830299, 2.58392898e-08, 0.986154318)
    elseif Mode == "Money" then
        Status:SetTitle("Status : Farm Money")
        return CFrame.new(-715.607483, -864.453674, -121.647392, -0.722895741, 7.16114954e-08, 0.690957129, 3.09414503e-08, 1, -7.12693264e-08, -0.690957129, -3.01410772e-08, -0.722895741)
    elseif Mode == "Level" then
        Status:SetTitle("Status : Farm Level")
        return CFrame.new(1376.12842, -603.603577, 2337.55347, 0.945005476, -3.90646875e-08, -0.32705453, 4.45639081e-08, 1, 9.32092448e-09, 0.32705453, -2.33831532e-08, 0.945005476)
    elseif Mode == "Enchant Relic" then
        Status:SetTitle("Status : Farm Enchant Relic")
        return CFrame.new(990.893005, -737.973633, 1465.72644, -0.978376806, -8.6212566e-09, 0.206830382, -8.02586353e-09, 1, 3.71772391e-09, -0.206830382, 1.97734251e-09, -0.978376806)
    elseif Mode == "Save Position" then
        Status:SetTitle("Status : Farm Save Position")
        return savedPosition
    end
end

local function ResetrodWhennotFound(name)
    local playerStats = workspace.PlayerStats[PlayerName]
    local rodValue = playerStats.T[PlayerName].Stats.rod.Value
    local RodChar = Character:FindFirstChild(rodValue)
    local bober = RodChar and RodChar:FindFirstChild("bobber")
    local value = RodChar and RodChar:FindFirstChild("values")
    local bite = value and value:FindFirstChild("bite")
    if bober and bite.Value == true then
        for i,v in pairs(bober:GetDescendants()) do
            if v.Name == name and v:IsA("Model") then
                return true
            end
        end
    end
    return false
end



local function GetSelfDistance(Position)
    local RootPart = HumanoidRootPart
    return (RootPart.Position - Position).Magnitude
end
local function handleBossTarget(name, targetCFrame, distanceThreshold, platformStand)
    local distance = GetSelfDistance(targetCFrame.Position)
    if distance > distanceThreshold then
        game.Players.LocalPlayer.Character.Humanoid:UnequipTools()
    end

    TP(targetCFrame)

    if platformStand then
        -- game.Players.LocalPlayer.Character.Humanoid.PlatformStand = true
    end

    if distance < distanceThreshold then
        getgenv().Ready = true
    end
end

local function handleBossTargetB(name, targetCFrame, distanceThreshold, platformStand)
    local distance = GetSelfDistance(targetCFrame.Position)
    if distance > distanceThreshold then
        game.Players.LocalPlayer.Character.Humanoid:UnequipTools()
    end

    TPB(targetCFrame)

    -- if name == "Forsaken Veil - Scylla" then
    --     if ResetrodWhennotFound("Scylla") == false then
    --         game.Players.LocalPlayer.Character.Humanoid:UnequipTools()
    --     end
    -- end

    if platformStand then
        -- game.Players.LocalPlayer.Character.Humanoid.PlatformStand = true
    end

    if distance < distanceThreshold then
        getgenv().Ready = true
    end
end

local function CheckBoss()
    local Zone = workspace.zones
    local fish = Zone:FindFirstChild("Fishing")
    local SelectedTable = _G.Settings.Boss.SelectBoss
    if type(SelectedTable) ~= "table" then return nil end

    local bossEventNames = {}
    for name in pairs(SelectedTable) do
        bossEventNames[name] = true
    end

    for _, obj in ipairs(workspace.zones.fishing:GetChildren()) do
        if obj:IsA("Part") then
            if bossEventNames[obj.Name] then
                return obj.Name --, "zone"
            end
        end
    end

    return nil 
end


local function CheckBoss2()
    local bossList = _G.Settings.Boss.SelectBoss
    local players = game:GetService("Players")

    if type(bossList) ~= "table" then return nil end

    -- Convert bossList keys to a lookup set for faster access
    local bossNames = {}
    for name in pairs(bossList) do
        bossNames[name] = true
    end

    for _, obj in ipairs(workspace:GetChildren()) do
        if obj:IsA("Model") and not players:GetPlayerFromCharacter(obj) then
            if bossNames[obj.Name] then
                return obj.Name
            end
        end
    end

    return nil
    
end


local function CheckAuroraTotem()
    AuroraTotem = LocalPlayer.Backpack:FindFirstChild("Aurora Totem") or Character:FindFirstChild("Aurora Totem")
    if AuroraTotem then
        return true
    else
        return false
    end
end

local function Checkweather()
    local WorldFolder = ReplicatedStorage:WaitForChild("world")
    local WeatherValue = WorldFolder:WaitForChild("weather").Value
    if WeatherValue:match("Aurora") then
        return true
    else
        return false
    end
end

local function CheckDayNight()
    local WorldFolder = ReplicatedStorage:WaitForChild("world")
    local CycleValue = WorldFolder:WaitForChild("cycle").Value
    if CycleValue == "Day" then
        return "Day"
    elseif CycleValue == "Night" then
        return "Night"
    else
        return "Dusk"
    end
end



spawn(function()

    local Players = game:GetService("Players")
    local ReplicatedStorage = game:GetService("ReplicatedStorage")
    local RunService = game:GetService("RunService")
    local Workspace = game:GetService("Workspace")

    local LocalPlayer = Players.LocalPlayer
    local Character = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
    local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
    local Backpack = LocalPlayer:WaitForChild("Backpack")
    local Humanoid = Character:WaitForChild("Humanoid")


    local BOSS_TARGETS = {
        ["Elder Mossjaw"] = {
            cframe = CFrame.new(-4861.78271, -1793.96008, -10126.1406, 0.999018729, 9.09287579e-08, -0.0442892015, -9.21281185e-08, 1, -2.50390126e-08, 0.0442892015, 2.90947231e-08, 0.999018729),
            threshold = 10
        },
        ["MossjawHunt"] = {
            cframe = CFrame.new(-4861.78271, -1793.96008, -10126.1406, 0.999018729, 9.09287579e-08, -0.0442892015, -9.21281185e-08, 1, -2.50390126e-08, 0.0442892015, 2.90947231e-08, 0.999018729),
            threshold = 10
        },
        ["Forsaken Veil - Scylla"] = {
            cframe = CFrame.new(-2508.34229, -11224.4805, 6893.28467, -0.0316809788, -3.53211824e-08, -0.99949801, 2.09912301e-08, 1, -3.60042769e-08, 0.99949801, -2.21213448e-08, -0.0316809788),
            threshold = 10
        },
        ["Megalodon Default"] = {
            offset = Vector3.new(0, 20, 0),
            zone = "Megalodon Default",
            threshold = 10,
            platformStand = true
        },
        ["Megalodon Ancient"] = {
            offset = Vector3.new(0, 20, 0),
            zone = "Megalodon Ancient",
            threshold = 10,
            platformStand = true
        },
        ["The Kraken Pool"] = {
            offset = Vector3.new(0, 70, 0),
            zone = "The Kraken Pool",
            threshold = 10,
            platformStand = true
        },
        ["Ancient Kraken Pool"] = {
            offset = Vector3.new(0, 70, 0),
            zone = "Ancient Kraken Pool",
            threshold = 10,
            platformStand = true
        },
        ["Orcas Pool"] = {
            offset = Vector3.new(0, 90, 0),
            zone = "Orcas Pool",
            threshold = 10,
            platformStand = true
        },
        ["Ancient Orcas Pool"] = {
            offset = Vector3.new(0, 90, 0),
            zone = "Ancient Orcas Pool",
            threshold = 10,
            platformStand = true
        },
        ["FischFright25"] = {
            offset = Vector3.new(0, 80, 0),
            zone = "FischFright25",
            threshold = 10,
            platformStand = true
        },
        ["Whales Pool"] = {
            offset = Vector3.new(0, 80, 0),
            zone = "Whales Pool",
            threshold = 10,
            platformStand = true
        },
        ["Colossal Blue Dragon"] = {
            offset = Vector3.new(0, -10, 0),
            zone = "Colossal Blue Dragon",
            threshold = 10,
            platformStand = true
        },
        ["Colossal Ethereal Dragon"] = {
            offset = Vector3.new(0, -10, 0),
            zone = "Colossal Ethereal Dragon",
            threshold = 10,
            platformStand = true
        },
        ["Colossal Ancient Dragon"] = {
            offset = Vector3.new(0, -10, 0),
            zone = "Colossal Ancient Dragon",
            threshold = 10,
            platformStand = true
        },
    }

    local ZonesFolder = Workspace:WaitForChild("zones"):WaitForChild("fishing")
    local function getBossTargetCFrame(info)
        if info.cframe then
            return info.cframe
        elseif info.zone then
            local zone = ZonesFolder:FindFirstChild(info.zone)
            if zone then
                return zone.CFrame * CFrame.new(info.offset or Vector3.zero)
            end
        end
        return nil
    end


    RunService.Heartbeat:Connect(function()
        if not _G.Settings.Farm.Enable then
            getgenv().Ready = false
            return
        end

        xpcall(function()

            local WorldFolder = ReplicatedStorage:WaitForChild("world")
            local WeatherValue = WorldFolder:WaitForChild("weather").Value
            local CycleValue = WorldFolder:WaitForChild("cycle").Value
            local ZonesFolder = Workspace:WaitForChild("zones"):WaitForChild("fishing")

            local ROD_SCYLLA = _G.Settings.Farm.Rod.ScyllaRod or "Rod Of The Zenith"
            local ROD_MOSSJAW = _G.Settings.Farm.Rod.MossjawRod or "Elder Mossripper"
            local ROD_MAIN = _G.Settings.Farm.Rod.FarmRod or "Tryhard Rod"

            local Settings = _G.Settings
            local Farm = Settings.Farm
            local Boss = Settings.Boss
            local ModeFarm = Farm.Mode

            local Totem = Backpack:FindFirstChild("Sundial Totem")
            local EquippedTotem = Character:FindFirstChild("Sundial Totem")
            local BossSpawn = CheckBoss() or CheckBoss2()
            local BossInfo = BossSpawn and BOSS_TARGETS[BossSpawn]

           
    
            if Farm.EnableBoat then
                if CheckBoatSpawn() == false then
                    print("Buy Boat ",_G.Settings.Farm.SelectBoat)
                    TP(CFrame.new(357.625305, 133.644257, 257.625977, 0.0732683763, -5.62927838e-09, 0.997312248, 1.60819891e-09, 1, 5.52630119e-09, -0.997312248, 1.19897337e-09, 0.0732683763))
                    local args = {
                        [1] = {
                            ["voice"] = 8,
                            ["idle"] = workspace:WaitForChild("world"):WaitForChild("npcs"):WaitForChild("Moosewood Shipwright"):WaitForChild("description"):WaitForChild("idle"),
                            ["npc"] = workspace:WaitForChild("world"):WaitForChild("npcs"):WaitForChild("Moosewood Shipwright")
                        }
                    }

                    workspace:WaitForChild("world"):WaitForChild("npcs"):WaitForChild("Moosewood Shipwright"):WaitForChild("shipwright"):WaitForChild("giveUI"):InvokeServer(unpack(args))
                    local args = {
                            [1] = _G.Settings.Farm.SelectBoat
                        }
                        game:GetService("ReplicatedStorage"):WaitForChild("packages"):WaitForChild("Net"):WaitForChild("RF/Boats/Spawn"):InvokeServer(unpack(args))
                    repeat task.wait()
                    until CheckBoatSpawn() == true
                    if game:GetService("Players").LocalPlayer.PlayerGui.hud.safezone.shipwright.Visible == true then
                        game:GetService("Players").LocalPlayer.PlayerGui.hud.safezone.shipwright.Visible = false
                    end
                elseif CheckBoatSpawn() then
                    if Character.Humanoid.Sit == false then
                        for _,x in pairs(workspace.active.boats:GetChildren()) do
                            if x.Name == game.Players.LocalPlayer.Name then
                                local CBoat = x:FindFirstChild(_G.Settings.Farm.SelectBoat)
                                if CBoat then
                                    for i,v in pairs(CBoat:GetDescendants()) do
                                        if v:IsA("ProximityPrompt") and v.Name == "sitprompt" then
                                            fireproximityprompt(v)
                                        end
                                    end
                                end
                            end
                        end
                    else
                        if Boss.Enable then
                            if BossSpawn and BossInfo then
                                AutoFreeze = false
                                if BossSpawn == "Forsaken Veil - Scylla" then
                                    ensureRod(ROD_SCYLLA)
                                elseif BossSpawn == "Elder Mossjaw" or BossSpawn == "MossjawHunt" then
                                    ensureRod(ROD_MOSSJAW)
                                else 
                                    ensureRod(ROD_MAIN)
                                end

                                local targetCFrame = getBossTargetCFrame(BossInfo)
                                if targetCFrame then
                                    Status:SetTitle("Status : Farm "..BossSpawn)
                                    handleBossTargetB(BossSpawn, targetCFrame, BossInfo.threshold, BossInfo.platformStand)
                                    return
                                end
                            end


                            if Boss.Mode == "Re Day" then
                                Status:SetTitle("Status : Re Day Find Boss")
                                if not WeatherValue:match("Aurora") then
                                    if EquippedTotem then
                                        local currentCycle = CycleValue
                                        if currentCycle == "Day" or currentCycle == "Night" then
                                            task.wait(1)
                                            ClickCamera()
                                            repeat task.wait() until not Settings.Farm.Enable or Boss.Mode ~= "Re Day" or WorldFolder:WaitForChild("cycle").Value ~= currentCycle
                                        end
                                    else
                                        Humanoid:EquipTool(Totem)
                                    end
                                else
                                    ensureRod(ROD_MAIN)
                                    if ModeFarm == "Save Position" then
                                        AutoFreeze = false
                                        Status:SetTitle("Status : Position")
                                        TPB(savedPosition)
                                    else
                                        Status:SetTitle("Status : Non Position")
                                        rememberPosition()
                                        AutoFreeze = true
                                    end
                                    getgenv().Ready = true
                                end
                            else
                                ensureRod(ROD_MAIN)
                                if ModeFarm == "Save Position" then
                                    AutoFreeze = false
                                    Status:SetTitle("Status : Position")
                                    TPB(savedPosition)
                                else
                                    Status:SetTitle("Status : Non Position")
                                    rememberPosition()
                                    AutoFreeze = true
                                end
                                getgenv().Ready = true
                            end
                        else
                            ensureRod(ROD_MAIN)
                            if ModeFarm == "Save Position" then
                                AutoFreeze = false
                                Status:SetTitle("Status : Position")
                                TPB(savedPosition)
                            else
                                Status:SetTitle("Status : Non Position")
                                rememberPosition()
                                AutoFreeze = true
                            end
                            getgenv().Ready = true
                        end
                    end
                end
            else
                if Boss.Enable then
                    if BossSpawn and BossInfo then
                        AutoFreeze = false
                        -- if BossSpawn == "Forsaken Veil - Scylla" then
                        --     ensureRod(ROD_SCYLLA)
                        -- elseif BossSpawn == "Elder Mossjaw" or BossSpawn == "MossjawHunt" then
                        --     ensureRod(ROD_MOSSJAW)
                        -- else 
                        --     ensureRod(ROD_MAIN)
                        -- end

                        

                        local targetCFrame = getBossTargetCFrame(BossInfo)
                        if targetCFrame then
                            Status:SetTitle("Status : Farm "..tostring(BossSpawn))
                            handleBossTarget(BossSpawn, targetCFrame, BossInfo.threshold, BossInfo.platformStand)
                            return
                        end
                    end


                    if Boss.Mode == "Re Day" then
                        Status:SetTitle("Status : Re Day Find Boss")
                        if not WeatherValue:match("Aurora") then
                            if EquippedTotem then
                                local currentCycle = CycleValue
                                EquippedTotem:Activate()
                                repeat task.wait(1)
                                    CycleValue = WorldFolder:WaitForChild("cycle").Value
                                until CycleValue ~= currentCycle or not Settings.Farm.Enable or Boss.Mode ~= "Re Day"
                            else
                                Humanoid:EquipTool(Totem)
                            end
                        else
                            -- ensureRod(ROD_MAIN)
                            TP(TeleportMode())
                            getgenv().Ready = true
                        end
                    else
                        -- ensureRod(ROD_MAIN)
                        TP(TeleportMode())
                        getgenv().Ready = true
                    end
                else
                    -- ensureRod(ROD_MAIN)
                    TP(TeleportMode())
                    getgenv().Ready = true
                end
            end
        end, warn)
    end)
end)

local function CheckSundialTotem()
    SundialTotem = LocalPlayer.Backpack:FindFirstChild("Sundial Totem") or Character:FindFirstChild("Sundial Totem")
    if SundialTotem then
        return true
    else
        return false
    end
end

local function CheckRainBow()
    local WorldFolder = ReplicatedStorage:WaitForChild("world")
    local WeatherValue = WorldFolder:WaitForChild("weather").Value
    if WeatherValue:match("Rainbow") then
        return true
    else
        return false
    end
end

local function equipTool(toolName)
	local backpack = LocalPlayer:WaitForChild("Backpack")
	for _, item in pairs(backpack:GetChildren()) do
		if item:IsA("Tool") and item.Name == toolName then
			item.Parent = LocalPlayer.Character
			print(toolName .. " equipped.")
			return item
		end
	end
	print(toolName .. " not found in backpack!")
	return nil
end

local function unequipTool(toolName)
	local char = LocalPlayer.Character
	if char then
		for _, item in pairs(char:GetChildren()) do
			if item:IsA("Tool") and item.Name == toolName then
				item.Parent = LocalPlayer.Backpack
				print(toolName .. " unequipped.")
			end
		end
	end
end

local function useTool(tool)
	if tool and tool:IsA("Tool") then
		task.wait(0.3)
		tool:Activate()
		print(tool.Name .. " used.")
	end
end

local world = ReplicatedStorage:WaitForChild("world")
local cycle = world:WaitForChild("cycle")
local weather = world:WaitForChild("weather")


local function CheckInventory(itemName)
    local character = LocalPlayer.Character
    local backpack = game:GetService("Players").LocalPlayer:FindFirstChild("Backpack") -- LocalPlayer:FindFirstChild("Backpack")
    if not character:FindFirstChild(itemName) and not backpack:FindFirstChild(itemName) then 
        return false 
    end
    return true
end


-- local lastCheck = 0
-- local RESET_TIME = 10
-- local LastReel = tick()
-- spawn(function()
--     while RunService.Heartbeat:Wait() do
--         if getgenv().Ready then 

--             local BOSS_TARGETS = {
--                 ["Elder Mossjaw"] = {
--                     cframe = CFrame.new(-4861.78271, -1793.96008, -10126.1406, 0.999018729, 9.09287579e-08, -0.0442892015, -9.21281185e-08, 1, -2.50390126e-08, 0.0442892015, 2.90947231e-08, 0.999018729),
--                     threshold = 10
--                 },
--                 ["MossjawHunt"] = {
--                     cframe = CFrame.new(-4861.78271, -1793.96008, -10126.1406, 0.999018729, 9.09287579e-08, -0.0442892015, -9.21281185e-08, 1, -2.50390126e-08, 0.0442892015, 2.90947231e-08, 0.999018729),
--                     threshold = 10
--                 },
--                 ["Forsaken Veil - Scylla"] = {
--                     cframe = CFrame.new(-2508.34229, -11224.4805, 6893.28467, -0.0316809788, -3.53211824e-08, -0.99949801, 2.09912301e-08, 1, -3.60042769e-08, 0.99949801, -2.21213448e-08, -0.0316809788),
--                     threshold = 10
--                 },
--                 ["Megalodon Default"] = {
--                     offset = Vector3.new(0, 20, 0),
--                     zone = "Megalodon Default",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Megalodon Ancient"] = {
--                     offset = Vector3.new(0, 20, 0),
--                     zone = "Megalodon Ancient",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["The Kraken Pool"] = {
--                     offset = Vector3.new(0, 70, 0),
--                     zone = "The Kraken Pool",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Ancient Kraken Pool"] = {
--                     offset = Vector3.new(0, 70, 0),
--                     zone = "Ancient Kraken Pool",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Orcas Pool"] = {
--                     offset = Vector3.new(0, 90, 0),
--                     zone = "Orcas Pool",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Ancient Orcas Pool"] = {
--                     offset = Vector3.new(0, 90, 0),
--                     zone = "Ancient Orcas Pool",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["FischFright25"] = {
--                     offset = Vector3.new(0, 80, 0),
--                     zone = "FischFright25",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Whales Pool"] = {
--                     offset = Vector3.new(0, 80, 0),
--                     zone = "Whales Pool",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Colossal Blue Dragon"] = {
--                     offset = Vector3.new(0, -10, 0),
--                     zone = "Colossal Blue Dragon",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Colossal Ethereal Dragon"] = {
--                     offset = Vector3.new(0, -10, 0),
--                     zone = "Colossal Ethereal Dragon",
--                     threshold = 10,
--                     platformStand = true
--                 },
--                 ["Colossal Ancient Dragon"] = {
--                     offset = Vector3.new(0, -10, 0),
--                     zone = "Colossal Ancient Dragon",
--                     threshold = 10,
--                     platformStand = true
--                 },
--             }
            
--             local function equipAndUseSundial()
--                 unequipTool("Aurora Totem")
--                 local sundial = equipTool("Sundial Totem")
--                 if sundial then
--                     useTool(sundial)
--                 end
--             end

--             local function equipAndUseAurora()
--                 unequipTool("Sundial Totem")
--                 local aurora = equipTool("Aurora Totem")
--                 if aurora then
--                     useTool(aurora)
--                 end
--             end

--             local success, result = pcall(function()
--                 local playerStats = workspace.PlayerStats[PlayerName]
--                 local rodValue = playerStats.T[PlayerName].Stats.rod.Value
--                 local rodCharacter = Character:FindFirstChild(rodValue)
--                 local rodTool = LocalPlayer.Backpack:FindFirstChild(rodValue)
--                 local ShakeDelay = _G.Settings.Farm.Shake.Delay
--                 local CastMode = _G.Settings.Farm.Cast.Mode
--                 local AuroraTotem, SundialTotem = Character:FindFirstChild("Aurora Totem"), Character:FindFirstChild("Sundial Totem")

--                 tmssme:SetTitle("Status Farm : True")


--                 if AutoAurora and CheckAuroraTotem() and CheckSundialTotem() and not Checkweather() and not CheckRainBow() then
--                     if cycle.Value == "Day" then
--                         equipAndUseSundial()
--                         local connection
--                         connection = cycle:GetPropertyChangedSignal("Value"):Connect(function()
--                             if cycle.Value == "Night" then
--                                 connection:Disconnect()
--                                 equipAndUseAurora()
--                                 if weather.Value ~= "Aurora_Borealis" then
--                                     weather:GetPropertyChangedSignal("Value"):Wait()
--                                 end
--                             end
--                         end)
--                     elseif cycle.Value == "Night" then
--                         equipAndUseAurora()
--                         local connection1
--                         connection1 = cycle:GetPropertyChangedSignal("Value"):Connect(function()
--                             if cycle.Value == "Day" then
--                                 connection1:Disconnect()
--                                 equipAndUseSundial()
--                                 local connection2
--                                 connection2 = cycle:GetPropertyChangedSignal("Value"):Connect(function()
--                                     if cycle.Value == "Night" then
--                                         connection2:Disconnect()
--                                         equipAndUseAurora()
--                                         if weather.Value ~= "Aurora_Borealis" then
--                                             weather:GetPropertyChangedSignal("Value"):Wait()
--                                         end
--                                     end
--                                 end)
--                             end
--                         end)
--                     end
--                 end


--                 local ROD_SCYLLA = _G.Settings.Farm.Rod.ScyllaRod or "Rod Of The Zenith"
--                 local ROD_MOSSJAW = _G.Settings.Farm.Rod.MossjawRod or "Elder Mossripper"
--                 local ROD_MAIN = _G.Settings.Farm.Rod.FarmRod or "Tryhard Rod"
--                 local Rod_Event = _G.Settings.Farm.Rod.Admin_Event or "Cerulean Fang Rod"


--                 local Settings = _G.Settings
--                 local Farm = Settings.Farm
--                 local Boss = Settings.Boss
--                 local ModeFarm = Farm.Mode
--                 local BossSpawn = CheckBoss() or CheckBoss2()
--                 local EventState = game:GetService("ReplicatedStorage").world.admin_event.Value


--                 local RodSelect
--                 if EventState ~= "None" then
--                     if not CheckInventory(Rod_Event) then
--                         print(Rod_Event.." not found in inventory")
--                         ChangRod(Rod_Event)
--                         RodSelect = Rod_Event
--                     else
--                         RodSelect = Rod_Event
--                     end
--                 elseif Boss.Enable then
--                     if BossSpawn then
--                         if BossSpawn == "Forsaken Veil - Scylla" then
--                             if not CheckInventory(ROD_SCYLLA) then
--                                 print(ROD_SCYLLA.." not found in inventory")
--                                 ChangRod(ROD_SCYLLA)
--                                 RodSelect = ROD_SCYLLA
--                             else
--                                 RodSelect = ROD_SCYLLA
--                             end
--                         elseif BossSpawn == "Elder Mossjaw" or BossSpawn == "MossjawHunt" then
--                             if not CheckInventory(ROD_MOSSJAW) then
--                                 print(ROD_MOSSJAW.." not found in inventory")
--                                 ChangRod(ROD_MOSSJAW)
--                                 RodSelect = ROD_MOSSJAW
--                             else
--                                 RodSelect = ROD_MOSSJAW
--                             end
--                         else 
--                             if not CheckInventory(ROD_MAIN) then
--                                 print(ROD_MAIN.." not found in inventory")
--                                 ChangRod(ROD_MAIN)
--                                 RodSelect = ROD_MAIN
--                             else
--                                 RodSelect = ROD_MAIN
--                             end
--                         end
--                     else
--                         if not CheckInventory(ROD_MAIN) then
--                             print(ROD_MAIN.." not found in inventory")
--                             ChangRod(ROD_MAIN)
--                             RodSelect = ROD_MAIN
--                         else
--                             RodSelect = ROD_MAIN
--                         end
--                     end
--                 else
--                     if not CheckInventory(ROD_MAIN) then
--                         print(ROD_MAIN.." not found in inventory")
--                         ChangRod(ROD_MAIN)
--                         RodSelect = ROD_MAIN
--                     else
--                         RodSelect = ROD_MAIN
--                     end
--                 end


                
--                 if not Character:FindFirstChild(RodSelect) then
--                     print("wait for equip tool ",RodSelect)
--                     repeat RunService.Heartbeat:Wait() until LocalPlayer.Backpack:FindFirstChild(RodSelect) or not getgenv().Ready
--                     if LocalPlayer.Backpack:FindFirstChild(RodSelect) then
--                         print("Equip Tool ",RodSelect)
--                         LocalPlayer.Character.Humanoid:EquipTool(LocalPlayer.Backpack:FindFirstChild(RodSelect))
--                     end
--                     rodCharacter = Character:FindFirstChild(RodSelect)
--                     print("wait for rod ",RodSelect)
--                     repeat RunService.Heartbeat:Wait() 
--                         rodCharacter = Character:FindFirstChild(RodSelect)
--                     until rodCharacter or not getgenv().Ready
--                     print("Found rod ",RodSelect)
--                 else
--                     repeat RunService.Heartbeat:Wait()
--                         -- print("fishing...")
--                         local rodCharacter = Character:FindFirstChild(RodSelect)
--                         local bobber = rodCharacter:FindFirstChild("bobber")
--                         local shakeUi = PlayerGui:FindFirstChild("shakeui")
--                         local reelUi = PlayerGui:FindFirstChild("reel")
--                         if not bobber and _G.Settings.Farm.Cast.Enable then
--                             print("cast")
--                             local castPower = (_G.Settings.Farm.Cast.Mode == "Perfect" and 100) or (_G.Settings.Farm.Cast.Mode == "Random" and math.random(75,100)) or 100
--                             rodCharacter.events.castAsync:InvokeServer(castPower, 1)
--                             repeat wait() until rodCharacter:FindFirstChild("bobber") or not getgenv().Ready or not Character:FindFirstChild(RodSelect)
--                         elseif shakeUi and _G.Settings.Farm.Shake.Enable then
--                             print("shake")
--                             repeat RunService.Heartbeat:Wait(ShakeDelay)
--                                 local safezone = shakeUi:FindFirstChild("safezone")
--                                 local button = safezone and safezone:FindFirstChild("button")
--                                 if button then
--                                     GuiService.SelectedObject = button
--                                     if GuiService.SelectedObject == button then
--                                         VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.Return, false, game)
--                                         VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.Return, false, game)
--                                     end
--                                 end
--                                 shakeUi = PlayerGui:FindFirstChild("shakeui")
--                             until not shakeUi or not getgenv().Ready or not Character:FindFirstChild(RodSelect)
--                         elseif reelUi and _G.Settings.Farm.Reel.Enable then
--                             print("reel")
--                             local RodState = workspace:WaitForChild("PlayerStats")[PlayerName].T[PlayerName].Stats.rod.Value
--                             local Mode = _G.Settings.Farm.Reel.Mode
--                             local Bar = _G.Settings.Farm.Reel.Bar
--                             local BareelProgress = _G.Settings.Farm.Reel.ReelBarprogress
--                             local playerGui = LocalPlayer:FindFirstChild("PlayerGui")

--                             -- repeat RunService.Heartbeat:Wait()
--                                 local reel = PlayerGui:FindFirstChild("reel")
--                                 local bar = reel and reel:FindFirstChild("bar")
--                                 local playerbar = bar and bar:FindFirstChild("playerbar")
--                                 playerbar:GetPropertyChangedSignal('Position'):Wait()
--                                 task.wait(1)
--                                 pcall(function()
--                                     game.ReplicatedStorage:WaitForChild("events"):WaitForChild("reelfinished"):FireServer(100, true)
--                                 end)
--                                 repeat wait() until not PlayerGui:FindFirstChild("reel") or not getgenv().Ready or not Character:FindFirstChild(RodSelect)
--                                 print("Reel Finished")
--                                 -- until not playerbar or not getgenv().Ready or not Character:FindFirstChild(RodSelect)
--                         end
--                     until not getgenv().Ready or not Character:FindFirstChild(RodSelect)
--                 end
--             end)
            
--             if not success then
--                 warn("Error:", result)
--             end
--         else
--             tmssme:SetTitle("Status Farm : False")
--         end
--     end
-- end)

task.spawn(function()
    while task.wait() do
        if getgenv().Ready then
            local BOSS_TARGETS = {
                ["Elder Mossjaw"] = {
                    cframe = CFrame.new(-4861.78271, -1793.96008, -10126.1406, 0.999018729, 9.09287579e-08, -0.0442892015, -9.21281185e-08, 1, -2.50390126e-08, 0.0442892015, 2.90947231e-08, 0.999018729),
                    threshold = 10
                },
                ["MossjawHunt"] = {
                    cframe = CFrame.new(-4861.78271, -1793.96008, -10126.1406, 0.999018729, 9.09287579e-08, -0.0442892015, -9.21281185e-08, 1, -2.50390126e-08, 0.0442892015, 2.90947231e-08, 0.999018729),
                    threshold = 10
                },
                ["Forsaken Veil - Scylla"] = {
                    cframe = CFrame.new(-2508.34229, -11224.4805, 6893.28467, -0.0316809788, -3.53211824e-08, -0.99949801, 2.09912301e-08, 1, -3.60042769e-08, 0.99949801, -2.21213448e-08, -0.0316809788),
                    threshold = 10
                },
                ["Megalodon Default"] = {
                    offset = Vector3.new(0, 20, 0),
                    zone = "Megalodon Default",
                    threshold = 10,
                    platformStand = true
                },
                ["Megalodon Ancient"] = {
                    offset = Vector3.new(0, 20, 0),
                    zone = "Megalodon Ancient",
                    threshold = 10,
                    platformStand = true
                },
                ["The Kraken Pool"] = {
                    offset = Vector3.new(0, 70, 0),
                    zone = "The Kraken Pool",
                    threshold = 10,
                    platformStand = true
                },
                ["Ancient Kraken Pool"] = {
                    offset = Vector3.new(0, 70, 0),
                    zone = "Ancient Kraken Pool",
                    threshold = 10,
                    platformStand = true
                },
                ["Orcas Pool"] = {
                    offset = Vector3.new(0, 90, 0),
                    zone = "Orcas Pool",
                    threshold = 10,
                    platformStand = true
                },
                ["Ancient Orcas Pool"] = {
                    offset = Vector3.new(0, 90, 0),
                    zone = "Ancient Orcas Pool",
                    threshold = 10,
                    platformStand = true
                },
                ["FischFright25"] = {
                    offset = Vector3.new(0, 80, 0),
                    zone = "FischFright25",
                    threshold = 10,
                    platformStand = true
                },
                ["Whales Pool"] = {
                    offset = Vector3.new(0, 80, 0),
                    zone = "Whales Pool",
                    threshold = 10,
                    platformStand = true
                },
                ["Colossal Blue Dragon"] = {
                    offset = Vector3.new(0, -10, 0),
                    zone = "Colossal Blue Dragon",
                    threshold = 10,
                    platformStand = true
                },
                ["Colossal Ethereal Dragon"] = {
                    offset = Vector3.new(0, -10, 0),
                    zone = "Colossal Ethereal Dragon",
                    threshold = 10,
                    platformStand = true
                },
                ["Colossal Ancient Dragon"] = {
                    offset = Vector3.new(0, -10, 0),
                    zone = "Colossal Ancient Dragon",
                    threshold = 10,
                    platformStand = true
                },
            }


            local suc , err = pcall(function()
                tmssme:SetTitle("Status Farm : True")
                local ShakeDelay = _G.Settings.Farm.Shake.Delay
                local CastMode = _G.Settings.Farm.Cast.Mode
                -----------------------------
                local ROD_SCYLLA = _G.Settings.Farm.Rod.ScyllaRod or "Rod Of The Zenith"
                local ROD_MOSSJAW = _G.Settings.Farm.Rod.MossjawRod or "Elder Mossripper"
                local ROD_MAIN = _G.Settings.Farm.Rod.FarmRod or "Tryhard Rod"
                local Rod_Event = _G.Settings.Farm.Rod.Admin_Event or "Cerulean Fang Rod"
                -----------------------------
                local Settings = _G.Settings
                local Farm = Settings.Farm
                local Boss = Settings.Boss
                local ModeFarm = Farm.Mode
                local BossSpawn = CheckBoss() or CheckBoss2()
                local EventState = game:GetService("ReplicatedStorage").world.admin_event.Value


                _G.RodSelect = nil
                if EventState ~= "None" then
                    _G.RodSelect = Rod_Event
                elseif Boss.Enable then
                    if BossSpawn then
                        if BossSpawn == "Forsaken Veil - Scylla" then
                            _G.RodSelect = ROD_SCYLLA
                        elseif BossSpawn == "Elder Mossjaw" or BossSpawn == "MossjawHunt" then
                            _G.RodSelect = ROD_MOSSJAW
                        else 
                            _G.RodSelect = ROD_MAIN
                        end
                    else
                        _G.RodSelect = ROD_MAIN
                    end
                else
                    _G.RodSelect = ROD_MAIN
                end



                if not Character:FindFirstChild(_G.RodSelect) then
                    if not LocalPlayer.Backpack:FindFirstChild(_G.RodSelect) then
                        ChangRod(_G.RodSelect)
                        -- print("Changing Rod to : ",_G.RodSelect)
                    end
                    print("wait for equip tool : ",_G.RodSelect)
                    local equipWait = 0
                    repeat RunService.Heartbeat:Wait() equipWait = equipWait + 1
                    until LocalPlayer.Backpack:FindFirstChild(_G.RodSelect) or not getgenv().Ready or equipWait > 300
                    if LocalPlayer.Backpack:FindFirstChild(_G.RodSelect) then
                        print("Equip Tool : ",_G.RodSelect)
                        LocalPlayer.Character.Humanoid:EquipTool(LocalPlayer.Backpack:FindFirstChild(_G.RodSelect))
                    end
                    local heldWait = 0
                    repeat RunService.Heartbeat:Wait() heldWait = heldWait + 1
                    until Character:FindFirstChild(_G.RodSelect) or not getgenv().Ready or heldWait > 300
                    print("Equiped Rod : ",_G.RodSelect)
                end

                local rodCharacter = Character:FindFirstChild(_G.RodSelect)
                local bobber = rodCharacter and rodCharacter:FindFirstChild("bobber")
                local ShakeUi = PlayerGui:FindFirstChild("shakeui")
                local ReelUi = PlayerGui:FindFirstChild("reel")

                if not bobber and rodCharacter and _G.Settings.Farm.Cast.Enable then
                    print("cast")
                    local castPower = (_G.Settings.Farm.Cast.Mode == "Perfect" and 100) or (_G.Settings.Farm.Cast.Mode == "Random" and math.random(75,100)) or 100
                    rodCharacter.events.castAsync:InvokeServer(castPower, math.huge)
                    task.wait(0.5)
                end

                -- cast just fired: re-read so shake + reel run in the same cycle
                ShakeUi = PlayerGui:FindFirstChild("shakeui")

                if ShakeUi and _G.Settings.Farm.Shake.Enable then
                    print("shake")
                    repeat 
                        RunService.Heartbeat:Wait(ShakeDelay)
                        local safezone = ShakeUi:FindFirstChild("safezone")
                        local button = safezone and safezone:FindFirstChild("button")
                        if button then
                            GuiService.SelectedObject = button
                            if GuiService.SelectedObject == button then
                                VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.Return, false, game)
                                VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.Return, false, game)
                            end
                        end
                        ShakeUi = PlayerGui:FindFirstChild("shakeui")
                    until not ShakeUi or not getgenv().Ready or not Character:FindFirstChild(_G.RodSelect)
                end

                ReelUi = PlayerGui:FindFirstChild("reel")
                if ReelUi and _G.Settings.Farm.Reel.Enable then
                    print("reel")
                    pcall(function()
                        local reel = PlayerGui:FindFirstChild("reel")
                        local bar = reel and reel:FindFirstChild("bar")
                        local playerbar = bar and bar:FindFirstChild("playerbar")
                        if playerbar then
                            local moved, conn = false, nil
                            conn = playerbar:GetPropertyChangedSignal("Position"):Connect(function() moved = true end)
                            local t0 = os.clock()
                            repeat task.wait(0.05) until moved or (os.clock() - t0) > 5 or not PlayerGui:FindFirstChild("reel")
                            if conn then conn:Disconnect() end
                        end
                        print("Reel Position Changed")
                        task.wait(0.8)
                        game.ReplicatedStorage:WaitForChild("events"):WaitForChild("reelfinished"):FireServer(100, true)
                    end)
                    repeat task.wait() until not PlayerGui:FindFirstChild("reel") or not getgenv().Ready or not Character:FindFirstChild(_G.RodSelect)
                    print("Reel Finished")
                end
            end)

            if not suc then
                warn("Error:", err)
            end
        end
    end
end)

local FarmSection = Tabs.Main:AddSection("Setting Farm")

local Mfv = Tabs.Main:AddDropdown("Mfv", {
    Title = "Select Mode Farm",
    Values = {"Money","Trash","Level","Enchant Relic","Save Position","Freez"},
    Multi = false,
    Default = _G.Settings.Farm.Mode,
})

Mfv:OnChanged(function(Value)
    _G.Settings.Farm.Mode = Value
    getgenv().SaveSetting()
end)


local CMV = Tabs.Main:AddDropdown("CMV", {
    Title = "Select Mode Cast",
    Values = {"Perfect","Random"},
    Multi = false,
    Default = _G.Settings.Farm.Cast.Mode,
})

CMV:OnChanged(function(Value)
    _G.Settings.Farm.Cast.Mode = Value
    getgenv().SaveSetting()
end)



local SSDL = Tabs.Main:AddInput("SSDL", {
    Title = "Set Shake Delay",
    Default = _G.Settings.Farm.Shake["Delay"],
    Numeric = true, -- Only allows numbers
    Finished = true, -- Only calls callback when you press enter
    Callback = function(Value)
        _G.Settings.Farm.Shake["Delay"] = Value
        getgenv().SaveSetting()
    end
})

-- local SRBPDL = Tabs.Main:AddInput("SRBPDL", {
--     Title = "Set Reel Barprogress[Fast Mode only]",
--     Default = _G.Settings.Farm.Reel.ReelBarprogress,
--     Numeric = true, -- Only allows numbers
--     Finished = true, -- Only calls callback when you press enter
--     Callback = function(Value)
--         _G.Settings.Farm.Reel.ReelBarprogress = Value
--         getgenv().SaveSetting()
--     end
-- })

-- local RMV = Tabs.Main:AddDropdown("RMV", {
--     Title = "Select Bar Reel",
--     Values = {"Center","Large"},
--     Multi = false,
--     Default = _G.Settings.Farm.Reel.Bar,
-- })

-- RMV:OnChanged(function(Value)
--     _G.Settings.Farm.Reel.Bar = Value
--     getgenv().SaveSetting()
-- end)

-- local RMV = Tabs.Main:AddDropdown("RMV", {
--     Title = "Select Mode Reel",
--     Values = {"Safe 80","Fast[Risk]"},
--     Multi = false,
--     Default = _G.Settings.Farm.Reel.Mode,
-- })

-- RMV:OnChanged(function(Value)
--     _G.Settings.Farm.Reel.Mode = Value
--     getgenv().SaveSetting()
-- end)

local Myboat = {}
local PlayersStats = workspace.PlayerStats[PlayerName].T[PlayerName].Boats
for i,v in pairs(PlayersStats:GetChildren()) do
    table.insert(Myboat,v.Name)
end

table.sort(Myboat,function(a,b) return a:lower() < b:lower() end)

local Selectb = Tabs.Main:AddDropdown("Selectb", {
    Title = "Select Boat",
    Values = Myboat,
    Multi = false,
    Default = _G.Settings.Farm.SelectBoat,
})

Selectb:OnChanged(function(Value)
    _G.Settings.Farm.SelectBoat = Value
    getgenv().SaveSetting()
end)


local FarmSection = Tabs.Main:AddSection("Boss")

bosslist = {
    "FischFright25",
    "Elder Mossjaw",
    "MossjawHunt",
    "Forsaken Veil - Scylla",
    "Megalodon Default",
    "Megalodon Ancient",
    "The Kraken Pool",
    "Ancient Kraken Pool",
    "Orcas Pool",
    "Whales Pool",
    "Ancient Orcas Pool",
    "Colossal Blue Dragon",
    "Colossal Ethereal Dragon",
    "Colossal Ancient Dragon"
}

local MultiDropdown = Tabs.Main:AddDropdown("MultiDropdown", {
    Title = "Select Boss",
    Description = "Select Boss Farm",
    Values = bosslist,
    Multi = true,
    Default = _G.Settings.Boss.SelectBoss,
})


MultiDropdown:OnChanged(function(Value)
    _G.Settings.Boss.SelectBoss = Value
    getgenv().SaveSetting()
end)


local SelectModeFarmBoss = Tabs.Main:AddDropdown("SelectModeFarmBoss", {
    Title = "Select Mode Farm Boss",
    Description = "Select Mode Farm Boss",
    Values = {"With Farm","Re Day"},
    Multi = false,
    Default =  _G.Settings.Boss.Mode,
})


SelectModeFarmBoss:OnChanged(function(Value)
    _G.Settings.Boss.Mode = Value
    getgenv().SaveSetting()
end)


local FarmSection = Tabs.Main:AddSection("Crab Cage")



local PlaceCrabcage = Tabs.Main:AddToggle("PlaceCrabcage", {Title = "Auto Place Crab Cage", Default = false })

PlaceCrabcage:OnChanged(function(value)
    startAutoPlace = value
end)

spawn(function()
    while task.wait() do
        local player = game.Players.LocalPlayer
        local character = player.Character or player.CharacterAdded:Wait()
        local crabCage = character:FindFirstChild("Crab Cage")
        pcall(function()
            if startAutoPlace then
                local events = game:GetService("ReplicatedStorage"):FindFirstChild("events")
                if events then
                    local cancelEmote = events:FindFirstChild("CancelEmote")
                    if cancelEmote then
                        cancelEmote:FireServer()
                    end
                end
                if LocalPlayer.Backpack:FindFirstChild("Crab Cage") then
                    Character.Humanoid:EquipTool(game.Players.LocalPlayer.Backpack:FindFirstChild("Crab Cage"))
                elseif Character:FindFirstChild("Crab Cage") then
                    if crabCage and crabCage:FindFirstChild("Deploy") then
                        -- -- local args = {
                        -- --     [1] = CFrame.new(character.HumanoidRootPart.Position)
                        -- -- }
                        -- crabCage.Deploy:FireServer(CFrame.new(character.HumanoidRootPart.Position))
                    Character:FindFirstChild("Crab Cage").Deploy:FireServer(game.Players.LocalPlayer.Character.HumanoidRootPart.CFrame)
                    end
                    task.wait(0.1)
                else
                    Fluent:Notify({
                        Title = "Hypexz v2",
                        Content = "No Crab Cage",
                        Duration = 3
                    })
                    Options.PlaceCrabcage:SetValue(false)
                    return
                end
            end
        end)
    end
end)

local CollectCrabcage = Tabs.Main:AddToggle("CollectCrabcage", {Title = "Auto Collect Crab Cage", Default = false })

CollectCrabcage:OnChanged(function(value)
    AutoCollectCrabCage = value
end)

local skibidy

spawn(function()
    while task.wait() do
        if AutoCollectCrabCage then
            for i,v in pairs(workspace.active.crabcages:GetDescendants()) do
                if v.Name == PlayerName then
                    local prompt = v.Prompt
                    if prompt then
                        prompt.HoldDuration = 0
                        fireproximityprompt(prompt)
                    end
                end
            end
        end
    end
end)

spawn(function()
    while wait() do
        for i,v in pairs(workspace.active.crabcages:GetDescendants()) do
            if v:IsA("Part") or v:IsA("MeshPart") then
                v.Transparency = 1
            end
        end
    end
end)

local AutobuyCrabCage = Tabs.Main:AddToggle("AutobuyCrabCage", {Title = "Auto Buy Crab Cage", Default = false })

AutobuyCrabCage:OnChanged(function(value)
    AutobuyCrabCagevalue = value
end)

spawn(function()
    while task.wait() do
        if AutobuyCrabCagevalue then
            pcall(function()
                TP(CFrame.new(474.875, 150.50001525878906, 232.84576416015625))
                for i, v in pairs(workspace.world.interactables["Crab Cage"]:GetChildren()) do
                    if v.Name == "Crab Cage" then
                        for j, z in pairs(v:GetChildren()) do
                            if z.Name == "PromptTemplate" and z:IsA("ProximityPrompt") then
                                fireproximityprompt(z)
                            end
                        end
                    end
                end

                task.wait(0.1)
                for i,v in pairs(game:GetService("Players").LocalPlayer.PlayerGui.over:GetDescendants()) do
                    if v:IsA("TextBox") and v.Name == "amount" then
                        v.Text = 50
                    end
                end
                for _, v in pairs(game:GetService("Players").LocalPlayer.PlayerGui.over:GetDescendants()) do
                    if v:IsA("ImageButton") or v:IsA("TextButton") and v.Name == 'confirm' then
                        for i, Signal in pairs(Signals) do
                            firesignal(v[Signal])
                        end
                    end
                end
            end)
        end
    end
end)


local FarmSection = Tabs.Main:AddSection("Treasure Hunt")

local AutoRepairtoggle = Tabs.Main:AddToggle("AutoRepairtoggle", {Title = "Auto Repair Map", Default = false })

AutoRepairtoggle:OnChanged(function(value)
    AutoRepair = value
end)

spawn(function()
    while task.wait() do
        if AutoRepair then
            local Player = game.Players.LocalPlayer
            local Jack = workspace.world.npcs:FindFirstChild("Jack Marrow")
            if not Jack then 
                TP(CFrame.new(-2824.359, 214.311, 1518.130))
                repeat wait() until workspace.world.npcs:FindFirstChild("Jack Marrow") or not  AutoRepair
            else
                for _, v in pairs(Player.Backpack:GetChildren()) do
                    if v.Name == "Treasure Map" then
                        Player.Character.Humanoid:EquipTool(v)
                        workspace.world.npcs["Jack Marrow"].treasure.repairmap:InvokeServer()
                    end
                end
            end
        end
    end
end)


local AutoOpenChestToggle = Tabs.Main:AddToggle("AutoOpenChestToggle", {Title = "Auto Open Cheast", Default = false })

AutoOpenChestToggle:OnChanged(function(value)
    AutoOpenChest = value
end)

spawn(function()
    while task.wait() do
        if AutoOpenChest then
            for _, v in ipairs(workspace.world.chests:GetDescendants()) do
                if v.ClassName == "ProximityPrompt" then
                    v.HoldDuration = 0
                end
            end

            for _, v in pairs(workspace.world.chests:GetDescendants()) do
                if v:IsA("Part") and v:FindFirstChild("ChestSetup") then
                    game.Players.LocalPlayer.Character.HumanoidRootPart.CFrame = v.CFrame
                    for _, prompt in pairs(workspace.world.chests:GetDescendants()) do
                        if prompt.Name == "ProximityPrompt" then
                            fireproximityprompt(prompt)
                        end
                    end
                    task.wait(1)
                end
            end
        end
    end
end)

local FarmSection = Tabs.Main:AddSection("Enable Setting")

local EnableCastToggle = Tabs.Main:AddToggle("EnableCastToggle", {Title = "Enable Cast", Default = _G.Settings.Farm.Cast.Enable })

EnableCastToggle:OnChanged(function(value)
    _G.Settings.Farm.Cast.Enable = value
    getgenv().SaveSetting()
end)

local EnableShakeToggle = Tabs.Main:AddToggle("EnableShakeToggle", {Title = "Enable Shake", Default = _G.Settings.Farm.Shake.Enable })

EnableShakeToggle:OnChanged(function(value)
    _G.Settings.Farm.Shake.Enable = value
    getgenv().SaveSetting()
end)

local EnableReelToggle = Tabs.Main:AddToggle("EnableReelToggle", {Title = "Enable Reel", Default = _G.Settings.Farm.Reel.Enable })

EnableReelToggle:OnChanged(function(value)
    _G.Settings.Farm.Reel.Enable = value
    getgenv().SaveSetting()
end)


local EnableBoatToggle = Tabs.Main:AddToggle("EnableBoatToggle", {Title = "Enable Farm WithBoat", Default = _G.Settings.Farm.EnableBoat })

EnableBoatToggle:OnChanged(function(value)
    _G.Settings.Farm.EnableBoat = value
    getgenv().SaveSetting()
end)

local FarmSection = Tabs.Rod:AddSection("Rod Setting")

local PathRod = workspace.PlayerStats[PlayerName].T[PlayerName].Rods
local RodNames = {}
local RodNameSet = {}

for _, v in pairs(PathRod:GetChildren()) do
    if not RodNameSet[v.Name] then
        table.insert(RodNames, v.Name)
        RodNameSet[v.Name] = true
    end
end

table.sort(RodNames, function(a, b)
    return a:lower() < b:lower()
end)

local SelectRodm = Tabs.Rod:AddDropdown("SelectRodm", {
    Title = "Select Main Rod",
    Values = RodNames,
    Multi = false,
    Default = _G.Settings.Farm.Rod.FarmRod,
})

SelectRodm:OnChanged(function(value)
    _G.Settings.Farm.Rod.FarmRod = value
    getgenv().SaveSetting()
end)

local SelectRodsc = Tabs.Rod:AddDropdown("SelectRodsc", {
    Title = "Select Scylla Rod",
    Values = RodNames,
    Multi = false,
    Default = _G.Settings.Farm.Rod.ScyllaRod,
})

SelectRodsc:OnChanged(function(value)
    _G.Settings.Farm.Rod.ScyllaRod = value
    getgenv().SaveSetting()
end)

local SelectRodmj = Tabs.Rod:AddDropdown("SelectRodmj", {
    Title = "Select MossJaw Rod",
    Values = RodNames,
    Multi = false,
    Default = _G.Settings.Farm.Rod.MossjawRod,
})

SelectRodmj:OnChanged(function(value)
    _G.Settings.Farm.Rod.MossjawRod = value
    getgenv().SaveSetting()
end)


local SelectRodam = Tabs.Rod:AddDropdown("SelectRodam", {
    Title = "Select Admin Event Rod",
    Values = RodNames,
    Multi = false,
    Default = _G.Settings.Farm.Rod.Admin_Event,
})

SelectRodam:OnChanged(function(value)
    _G.Settings.Farm.Rod.Admin_Event = value
    getgenv().SaveSetting()
end)


Tabs.Rod:AddButton({
    Title = "Refresh Rod List",
    Description = "Refresh Rod List",
    Callback = function()
        table.Clear(RodNames)
        for _, v in pairs(PathRod:GetChildren()) do
            RodNameSet[v.Name] = false
            if not RodNameSet[v.Name] then
                table.insert(RodNames, v.Name)
                RodNameSet[v.Name] = true
            end
        end
        table.sort(RodNames, function(a, b)
            return a:lower() < b:lower()
        end)
        Options.SelectRodm:UpdateOptions(RodNames)
        Options.SelectRodsc:UpdateOptions(RodNames)
        Options.SelectRodmj:UpdateOptions(RodNames)
        Options.SelectRodam:UpdateOptions(RodNames)
    end
})


local extraTPs = {
    {
        Name = "Carrot Garden", Position = Vector3.new(3744, -1116, -1108)
    },
    {
        Name = "Crystal Cove",
        Position = Vector3.new(1364, -612, 2472)
    },
    {
        Name = "Underground Music Venue",
        Position = Vector3.new(2043, -645, 2471)
    },
    {
        Name = "Castaway Cliffs",
        Position = Vector3.new(655, 179, -1793)
    },
    {
        Name = "Luminescent Cavern",
        Position = Vector3.new(-1016, -337, -4071)
    },
    {
        Name = "Crimson Cavern",
        Position = Vector3.new(-1013, -340, -4891)
    },
    {
        Name = "Oscar's Locker",
        Position = Vector3.new(266, -387, 3407)
    },
    {
        Name = "The Boom Ball",
        Position = Vector3.new(-1296, -900, -3479)
    },
    {
        Name = "Lost Jungle",
        Position = Vector3.new(-2690, 149, -2051)
    }
}

local tpFolder = workspace:WaitForChild("world"):WaitForChild("spawns"):WaitForChild("TpSpots")

local tpNames = {}
for _, spot in ipairs(tpFolder:GetChildren()) do
    table.insert(tpNames, spot.Name)
end

for _, tp in ipairs(extraTPs) do
    table.insert(tpNames, tp.Name)
end

table.sort(tpNames,function(a,b) return a:lower() < b:lower() end)

local teleport_running = false
local function StartTeleport()
    if teleport_running then return end

    if selectedIsland == nil or selectedIsland == "" then
        warn("[Pish] Teleport: pick a location first")
        return
    end

    teleport_running = true
    local ok, err = pcall(function()
        local char = Character
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        local spot = tpFolder and tpFolder:FindFirstChild(selectedIsland)

        if not spot then
            for _, tp in ipairs(extraTPs or {}) do
                if tp.Name == selectedIsland then
                    spot = {CFrame = CFrame.new(tp.Position)}
                    break
                end
            end
        end

        if hrp and spot then
            hrp.CFrame = spot.CFrame + Vector3.new(0, 5, 0)
        else
            warn("[Pish] Teleport: cannot resolve " .. tostring(selectedIsland))
        end
    end)
    if not ok then
        warn("[Pish] Teleport failed: " .. tostring(err))
    end

    task.wait()
    teleport_running = false
end
local SelectTplocla = Tabs.Teleport:AddDropdown("", {
    Title = "Select Location",
    Values = tpNames,
    Multi = false,
    Default = 1,
})


SelectTplocla:OnChanged(function(Value)
    selectedIsland = Value
end)

Tabs.Teleport:AddButton({
    Title = "Teleport",
    Description = "",
    Callback = function()
        StartTeleport()
    end
})


local FarmSection = Tabs.Teleport:AddSection("Enchant")

local Encchantlist = {
    "Abyssal",
    "Blessed",
    "Blood Reckoning",
    "Breezed",
    "Chaotic",
    "Chronos",
    "Clever",
    "Controlled",
    "Divine",
    "Flashline",
    "Ghastly",
    "Hasty",
    "Insight",
    "Long",
    "Lucky",
    "Momentum",
    "Mutated",
    "Noir",
    "Quality",
    "Resilient",
    "Scavenger",
    "Sea King",
    "Scrapper",
    "Steady",
    "Storming",
    "Swift",
    "Unbreakable",
    "Wormhole"
}

table.sort(Encchantlist,function(a,b) return a:lower() < b:lower() end)

local SelectEnc = Tabs.Teleport:AddDropdown("SelectEnc", {
    Title = "Select Enchant",
    Values = Encchantlist,
    Multi = false,
    Default = 1,
})

SelectEnc:OnChanged(function(value)
    SelectedEnc = value
end)


local SatrtEnchant = Tabs.Teleport:AddToggle("SatrtEnchant", {Title = "Start Enchant", Default = false })


SatrtEnchant:OnChanged(function(value)
    AutoEnchant = value
end)

 spawn(function()
    while task.wait() do
        -- local suc , err = pcall(function()
            if AutoEnchant then
                local RodState = workspace:WaitForChild("PlayerStats")[PlayerName].T[PlayerName].Stats.rod.Value
                if workspace.PlayerStats[PlayerName].T[PlayerName].Rods[RodState].Value == SelectedEnc then
                    Fluent:Notify({
                        Title = "Hypexz v2",
                        Content = (RodState.." : Found Enc : "..SelectedEnc),
                        Duration = 3
                    })
                    Options.SatrtEnchant:SetValue(false)
                    return
                end
                TP(CFrame.new(1309.2786865234375, -802.427001953125, -83.36397552490234))
                wait(.2)
                if not game.Players.LocalPlayer.Character:FindFirstChild("Enchant Relic") then
                    EnchantRelic = nil
                    for _, v in pairs(game.Players.LocalPlayer.Backpack:GetChildren()) do
                        if v:IsA('Tool') and v.Name == 'Enchant Relic' then
                            EnchantRelic = v
                        end
                    end
                    game.Players.LocalPlayer.Character.Humanoid:EquipTool(EnchantRelic)
                else
                    for _, Enchant in pairs(workspace.world.interactables:GetChildren()) do
                        if Enchant:IsA('Model') and Enchant.Name == 'Enchant Altar' then
                            Enchant.PromptTemplate.HoldDuration = 0
                            if workspace.world.interactables["Enchant Altar"].PromptTemplate.Enabled == true then
                                fireproximityprompt(Enchant.PromptTemplate)
                            end
                            wait(0.3)
                            if game:GetService("Players").LocalPlayer.PlayerGui.over:FindFirstChild("prompt") then
                                for _, Button in pairs(game:GetService("Players").LocalPlayer.PlayerGui.over:GetDescendants()) do
                                    if Button:IsA("ImageButton") or Button:IsA("TextButton") and Button.Name == 'confirm' then
                                        for i, Signal in pairs(Signals) do
                                            firesignal(Button[Signal])
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        -- end)
    end
end)


local ExaltedList = {
    "Anomalous",
    "Herculean",
    "Immortal",
    "Invincible",
    "Mystical",
    "Piercing",
    "Quantum",
    "Sea Overlord"
}

table.sort(ExaltedList,function(a,b) return a:lower() < b:lower() end)

local SelectExEnc = Tabs.Teleport:AddDropdown("SelectExEnc", {
    Title = "Select Exalted Enchant",
    Values = ExaltedList,
    Multi = false,
    Default = 1,
})

SelectExEnc:OnChanged(function(value)
    SelectedExEnc = value
end)


local SatrtExEnchant = Tabs.Teleport:AddToggle("SatrtExEnchant", {Title = "Start Exalted Enchant", Default = false })


SatrtExEnchant:OnChanged(function(value)
    AutoExEnchant = value
    local RodState = workspace:WaitForChild("PlayerStats")[PlayerName].T[PlayerName].Stats.rod.Value
    spawn(function()
        while task.wait() do
            -- xpcall(function()
                if AutoExEnchant then
                    if workspace.PlayerStats[PlayerName].T[PlayerName].Rods[RodState].Value == SelectedExEnc then
                        Fluent:Notify({
                            Title = "Hypexz v2",
                            Content = (RodState.." : Found Enc : "..SelectedExEnc),
                            Duration = 3
                        })
                        Options.SatrtEnchant:SetValue(false)
                        return
                    end
                    TP(CFrame.new(1309.2786865234375, -802.427001953125, -83.36397552490234))
                    wait(.2)
                    if not game.Players.LocalPlayer.Character:FindFirstChild("Exalted Relic") then
                        EnchantRelic = nil
                        for _, v in pairs(game.Players.LocalPlayer.Backpack:GetChildren()) do
                            if v:IsA('Tool') and v.Name == 'Exalted Relic' then
                                EnchantRelic = v
                            end
                        end
                        game.Players.LocalPlayer.Character.Humanoid:EquipTool(EnchantRelic)
                    else
                        for _, Enchant in pairs(workspace.world.interactables:GetChildren()) do
                            if Enchant:IsA('Model') and Enchant.Name == 'Enchant Altar' then
                                Enchant.PromptTemplate.HoldDuration = 0
                                if workspace.world.interactables["Enchant Altar"].PromptTemplate.Enabled == true then
                                    fireproximityprompt(Enchant.PromptTemplate)
                                end
                                wait(1)
                                if game:GetService("Players").LocalPlayer.PlayerGui.over:FindFirstChild("prompt") then
                                    for _, Button in pairs(game:GetService("Players").LocalPlayer.PlayerGui.over:GetDescendants()) do
                                        if Button:IsA("ImageButton") or Button:IsA("TextButton") and Button.Name == 'confirm' then
                                            for i, Signal in pairs(Signals) do
                                                firesignal(Button[Signal])
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            -- end,print)
        end
    end)
end)


local CosmicList = {
    "Cryogenic",
    "Glittered",
    "Overclocked",
    "Sea Prince",
    "Tenacity",
    "Tryhard",
    "Wise"
}

local FarmSection = Tabs.Teleport:AddSection("Server")

local TeleportService = game:GetService("TeleportService")
local Players = game:GetService("Players")
local player = Players.LocalPlayer
local placeId = game.PlaceId
local jobId = game.JobId
local function rejoinServer()
    TeleportService:TeleportToPlaceInstance(placeId, jobId, player)
end



Tabs.Teleport:AddButton({
    Title = "Rejoin Server",
    Description = "Rejoin Your Server",
    Callback = function()
       game:GetService("TeleportService"):Teleport(game.PlaceId)
    end
})

Tabs.Teleport:AddButton({
    Title = "Vip Server",
    Description = "Create Vip Server",
    Callback = function()
       local md5 = {}
        local hmac = {}
        local base64 = {}

        do
            do
                local T = {
                    0xd76aa478,
                    0xe8c7b756,
                    0x242070db,
                    0xc1bdceee,
                    0xf57c0faf,
                    0x4787c62a,
                    0xa8304613,
                    0xfd469501,
                    0x698098d8,
                    0x8b44f7af,
                    0xffff5bb1,
                    0x895cd7be,
                    0x6b901122,
                    0xfd987193,
                    0xa679438e,
                    0x49b40821,
                    0xf61e2562,
                    0xc040b340,
                    0x265e5a51,
                    0xe9b6c7aa,
                    0xd62f105d,
                    0x02441453,
                    0xd8a1e681,
                    0xe7d3fbc8,
                    0x21e1cde6,
                    0xc33707d6,
                    0xf4d50d87,
                    0x455a14ed,
                    0xa9e3e905,
                    0xfcefa3f8,
                    0x676f02d9,
                    0x8d2a4c8a,
                    0xfffa3942,
                    0x8771f681,
                    0x6d9d6122,
                    0xfde5380c,
                    0xa4beea44,
                    0x4bdecfa9,
                    0xf6bb4b60,
                    0xbebfbc70,
                    0x289b7ec6,
                    0xeaa127fa,
                    0xd4ef3085,
                    0x04881d05,
                    0xd9d4d039,
                    0xe6db99e5,
                    0x1fa27cf8,
                    0xc4ac5665,
                    0xf4292244,
                    0x432aff97,
                    0xab9423a7,
                    0xfc93a039,
                    0x655b59c3,
                    0x8f0ccc92,
                    0xffeff47d,
                    0x85845dd1,
                    0x6fa87e4f,
                    0xfe2ce6e0,
                    0xa3014314,
                    0x4e0811a1,
                    0xf7537e82,
                    0xbd3af235,
                    0x2ad7d2bb,
                    0xeb86d391,
                }

                local function add(a, b)
                    local lsw = bit32.band(a, 0xFFFF) + bit32.band(b, 0xFFFF)
                    local msw = bit32.rshift(a, 16) + bit32.rshift(b, 16) + bit32.rshift(lsw, 16)
                    return bit32.bor(bit32.lshift(msw, 16), bit32.band(lsw, 0xFFFF))
                end

                local function rol(x, n)
                    return bit32.bor(bit32.lshift(x, n), bit32.rshift(x, 32 - n))
                end

                local function F(x, y, z)
                    return bit32.bor(bit32.band(x, y), bit32.band(bit32.bnot(x), z))
                end
                local function G(x, y, z)
                    return bit32.bor(bit32.band(x, z), bit32.band(y, bit32.bnot(z)))
                end
                local function H(x, y, z)
                    return bit32.bxor(x, bit32.bxor(y, z))
                end
                local function I(x, y, z)
                    return bit32.bxor(y, bit32.bor(x, bit32.bnot(z)))
                end

                function md5.sum(message)
                    local a, b, c, d = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476

                    local message_len = #message
                    local padded_message = message .. "\128"
                    while #padded_message % 64 ~= 56 do
                        padded_message = padded_message .. "\0"
                    end

                    local len_bytes = ""
                    local len_bits = message_len * 8
                    for i = 0, 7 do
                        len_bytes = len_bytes .. string.char(bit32.band(bit32.rshift(len_bits, i * 8), 0xFF))
                    end
                    padded_message = padded_message .. len_bytes

                    for i = 1, #padded_message, 64 do
                        local chunk = padded_message:sub(i, i + 63)
                        local X = {}
                        for j = 0, 15 do
                            local b1, b2, b3, b4 = chunk:byte(j * 4 + 1, j * 4 + 4)
                            X[j] = bit32.bor(b1, bit32.lshift(b2, 8), bit32.lshift(b3, 16), bit32.lshift(b4, 24))
                        end

                        local aa, bb, cc, dd = a, b, c, d

                        local s = { 7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21 }

                        for j = 0, 63 do
                            local f, k, shift_index
                            if j < 16 then
                                f = F(b, c, d)
                                k = j
                                shift_index = j % 4
                            elseif j < 32 then
                                f = G(b, c, d)
                                k = (1 + 5 * j) % 16
                                shift_index = 4 + (j % 4)
                            elseif j < 48 then
                                f = H(b, c, d)
                                k = (5 + 3 * j) % 16
                                shift_index = 8 + (j % 4)
                            else
                                f = I(b, c, d)
                                k = (7 * j) % 16
                                shift_index = 12 + (j % 4)
                            end

                            local temp = add(a, f)
                            temp = add(temp, X[k])
                            temp = add(temp, T[j + 1])
                            temp = rol(temp, s[shift_index + 1])

                            local new_b = add(b, temp)
                            a, b, c, d = d, new_b, b, c
                        end

                        a = add(a, aa)
                        b = add(b, bb)
                        c = add(c, cc)
                        d = add(d, dd)
                    end

                    local function to_le_hex(n)
                        local s = ""
                        for i = 0, 3 do
                            s = s .. string.char(bit32.band(bit32.rshift(n, i * 8), 0xFF))
                        end
                        return s
                    end

                    return to_le_hex(a) .. to_le_hex(b) .. to_le_hex(c) .. to_le_hex(d)
                end
            end

            do
                function hmac.new(key, msg, hash_func)
                    if #key > 64 then
                        key = hash_func(key)
                    end

                    local o_key_pad = ""
                    local i_key_pad = ""
                    for i = 1, 64 do
                        local byte = (i <= #key and string.byte(key, i)) or 0
                        o_key_pad = o_key_pad .. string.char(bit32.bxor(byte, 0x5C))
                        i_key_pad = i_key_pad .. string.char(bit32.bxor(byte, 0x36))
                    end

                    return hash_func(o_key_pad .. hash_func(i_key_pad .. msg))
                end
            end

            do
                local b = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

                function base64.encode(data)
                    return (
                        (data:gsub(".", function(x)
                            local r, b_val = "", x:byte()
                            for i = 8, 1, -1 do
                                r = r .. (b_val % 2 ^ i - b_val % 2 ^ (i - 1) > 0 and "1" or "0")
                            end
                            return r
                        end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
                            if #x < 6 then
                                return ""
                            end
                            local c = 0
                            for i = 1, 6 do
                                c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0)
                            end
                            return b:sub(c + 1, c + 1)
                        end) .. ({ "", "==", "=" })[#data % 3 + 1]
                    )
                end
            end
        end

        local function GenerateReservedServerCode(placeId)
            local uuid = {}
            for i = 1, 16 do
                uuid[i] = math.random(0, 255)
            end

            uuid[7] = bit32.bor(bit32.band(uuid[7], 0x0F), 0x40) -- v4
            uuid[9] = bit32.bor(bit32.band(uuid[9], 0x3F), 0x80) -- RFC 4122

            local firstBytes = ""
            for i = 1, 16 do
                firstBytes = firstBytes .. string.char(uuid[i])
            end

            local gameCode =
                string.format("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", table.unpack(uuid))

            local placeIdBytes = ""
            local pIdRec = placeId
            for _ = 1, 8 do
                placeIdBytes = placeIdBytes .. string.char(pIdRec % 256)
                pIdRec = math.floor(pIdRec / 256)
            end

            local content = firstBytes .. placeIdBytes

            local SUPERDUPERSECRETROBLOXKEYTHATTHEYDIDNTCHANGEEVERSINCEFOREVER = "e4Yn8ckbCJtw2sv7qmbg" -- legacy leaked key from ages ago that still works due to roblox being roblox.
            local signature = hmac.new(SUPERDUPERSECRETROBLOXKEYTHATTHEYDIDNTCHANGEEVERSINCEFOREVER, content, md5.sum)

            local accessCodeBytes = signature .. content

            local accessCode = base64.encode(accessCodeBytes)
            accessCode = accessCode:gsub("+", "-"):gsub("/", "_")

            local pdding = 0
            accessCode, _ = accessCode:gsub("=", function()
                pdding = pdding + 1
                return ""
            end)

            accessCode = accessCode .. tostring(pdding)

            return accessCode, gameCode
        end

        local accessCode, _ = GenerateReservedServerCode(game.PlaceId)
        game.RobloxReplicatedStorage.ContactListIrisInviteTeleport:FireServer(game.PlaceId, "", accessCode)
    end
})


local FarmSection = Tabs.Shop:AddSection("Totem")


local TotemList = {
    "Aurora",
    "Sundial",
    "Windset",
    "Smokescreen",
    "Tempest"
}

table.sort(TotemList,function(a,b) return a:lower() < b:lower() end)

local SelectTotem = Tabs.Shop:AddDropdown("SelectTotem", {
    Title = "Select Totem",
    Values = TotemList,
    Multi = false,
    Default = 1,
})

SelectTotem:OnChanged(function(Value)
    SelectedTOtem = Value
end)

local TotemInfo = {
    ["Aurora"] = CFrame.new(-1811, -137, -3282),
    ["Sundial"] = CFrame.new(-1148, 135, -1075),
    ["Windset"] = CFrame.new(2849, 178, 2702),
    ["Smokescreen"] = CFrame.new(2789, 140, -625),
    ["Tempest"] = CFrame.new(35, 133, 1943)
}

Tabs.Shop:AddButton({
    Title = "Teleport To Totem",
    Description = "warp To Selected Totem",
    Callback = function()
        TP(TotemInfo[SelectedTOtem])
    end
})

local BaitsList = {
    "Bait Crate",
    "Quality Bait Crate",
    "Tropical Bait Crate",
    "Coral Geode"
}


local BaitInfo = {
    ["Bait Crate"] = CFrame.new(-1470, 133, 669),
    ["Quality Bait Crate"] = CFrame.new(-220.0375518798828, 134.93197631835938, 1891.3602294921875),
    ["Tropical Bait Crate"] = CFrame.new(-922.9197998046875, 131.4174041748047, -1104.6754150390625),
    ["Coral Geode"] = CFrame.new(-1645, -210, -2855)
}

table.sort(BaitsList,function(a,b) return a:lower() < b:lower() end)

local SelectBait = Tabs.Shop:AddDropdown("SelectBait", {
    Title = "Select Bait Create",
    Values = BaitsList,
    Multi = false,
    Default = 1,
})


SelectBait:OnChanged(function(Value)
    SelectedBait = Value
end)


local AmountBait = Tabs.Shop:AddInput("AmountBait", {
    Title = "Bait [per 1t ime]",
    Default = 50,
    Numeric = true, 
    Finished = true,
    Callback = function(Value)
        AmountBaitValue = Value
        print(AmountBaitValue)
    end
})

local StatBuyBait = Tabs.Shop:AddToggle("StatBuyBait", {Title = "Start Buy Bait", Default = false })

StatBuyBait:OnChanged(function(value)
    pstartbuy = value
end)

spawn(function()
    while task.wait() do
        if pstartbuy then 
            local suc , err = pcall(function()
                game.Players.LocalPlayer.Character.HumanoidRootPart.CFrame = BaitInfo[SelectedBait]
                if SelectedBait == "Tropical Bait Crate" then
                    for _, v in pairs(workspace:GetDescendants()) do
                        if v:IsA('Model') and v.Name == "Tropical Bait Crate" then
                            local nested = v:FindFirstChild("Tropical Bait Crate")
                            if nested and nested:FindFirstChild("PromptTemplate") then
                                local prompt = nested.PromptTemplate
                                if prompt:IsA("ProximityPrompt") then
                                    fireproximityprompt(prompt)
                                end
                            end
                        end
                    end
                else
                    for _, v in pairs(workspace.world.interactables:GetDescendants()) do
                        if v:IsA('Model') and v.Name == SelectedBait then
                            for _, x in pairs(v:GetDescendants()) do
                                if x:IsA('ProximityPrompt') and x.Name == 'PromptTemplate' then
                                    fireproximityprompt(x)
                                end
                            end
                        end
                    end 
                end
                task.wait()
                for i,v in pairs(game:GetService("Players").LocalPlayer.PlayerGui.over:GetDescendants()) do
                    if v:IsA("TextBox") and v.Name == "amount" then
                        v.Text = tonumber(AmountBaitValue)
                    end
                end

                local Signals = {
                    "Activated",
                    "MouseButton1Down",
                    "MouseButton2Down",
                    "MouseButton1Click",
                    "MouseButton2Click"
                }
                for _, v in pairs(game:GetService("Players").LocalPlayer.PlayerGui.over:GetDescendants()) do
                    if v:IsA("ImageButton") or v:IsA("TextButton") and v.Name == 'confirm' then
                        for i, Signal in pairs(Signals) do
                            firesignal(v[Signal])
                        end
                    end
                end
            end)
            if not suc then
                warn(err)  
            end
        end
    end
end)

local Openbiat = Tabs.Shop:AddToggle("Openbiat", {Title = "Auto Open Bait", Default = false })

Openbiat:OnChanged(function(value)
    AutoOpenBait = value
end)


spawn(function()
    while RunService.Heartbeat:Wait() do
        if AutoOpenBait then 
            if LocalPlayer.Backpack:FindFirstChild(SelectedBait) then
                Character.Humanoid:EquipTool(LocalPlayer.Backpack:FindFirstChild(SelectedBait))
            elseif Character:FindFirstChild(SelectedBait) then
                game:GetService("VirtualUser"):CaptureController()
                game:GetService("VirtualUser"):ClickButton1(Vector2.new(851, 158), game:GetService("Workspace").Camera.CFrame)
            else
                Fluent:Notify({
                    Title = "Hypexz v2",
                    Content = "No have : "..SelectedBait,
                    Duration = 3
                })
                AutoOpenBait = false
                return
            end
        end
    end
end)

local FarmSection = Tabs.Shop:AddSection("Daily Shop")

-- game:GetService("Players").LocalPlayer.PlayerGui.hud.safezone.BlackMarket.Visible 

Tabs.Shop:AddButton({
    Title = "Open Black Market",
    Description = "",
    Callback = function()
        game:GetService("Players").LocalPlayer.PlayerGui.hud.safezone.BlackMarket.Visible = true
    end
})


local FarmSection = Tabs.Shop:AddSection("Daily Shop")

local Itemlist = {
    "Sundial Totem",
    "Enchant Relic",
    "Meteor Totem",
    "Exalted Relic",
    "Mutation Totem",
    "Aurora Totem",
    "Shiny Totem",
    "Scylla Hunt Totem",
    "Megalodon Hunt Totem",
    "Kraken Hunt Totem",
    "Sparkling Totem",
    "Lunar Thread",
    "Moonstone",
    "Nuke"
}


table.sort(Itemlist,function(a,b) return a:lower() < b:lower() end)

local SelectItemDialyShop = Tabs.Shop:AddDropdown("SelectItemDialyShop", {
    Title = "Select Item",
    Values = Itemlist,
    Multi = true,
    Default = _G.Settings.Daily_Shop.SelectItem,
})



SelectItemDialyShop:OnChanged(function(Value)
    _G.Settings.Daily_Shop.SelectItem = Value
    getgenv().SaveSetting()
end)

for i,v in pairs(_G.Settings.Daily_Shop.SelectItem) do
    print(v)
end




local AutoBuyDailyShop = Tabs.Shop:AddToggle("AutoBuyDailyShop", {Title = "Auto Buy", Default = _G.Settings.Daily_Shop.Enable })



AutoBuyDailyShop:OnChanged(function(Value)
    _G.Settings.Daily_Shop.Enable = Value
    getgenv().SaveSetting()
end)

spawn(function()
    while task.wait() do
        if _G.Settings.Daily_Shop.Enable then
            xpcall(function()
                local Players = game:GetService("Players")
                local ReplicatedStorage = game:GetService("ReplicatedStorage")
                local player = Players.LocalPlayer
                local dailyShopList = player.PlayerGui:WaitForChild("hud").safezone.DailyShop.List
                local BuyParent = {}
                local SSr = _G.Settings.Daily_Shop.SelectItem
                for _, v in pairs(dailyShopList:GetDescendants()) do
                    if v.Name == "Label" and v:IsA("TextLabel") then
                        local itemName = v.Text 
                        if table.find(SSr,itemName) then
                            table.insert(BuyParent, v.Parent)
                        end
                    end
                end

                for _, itemFrame in pairs(BuyParent) do
                    local soldOut = itemFrame:FindFirstChild("SoldOut")
                    if soldOut and not soldOut.Visible then
                        local itemName = itemFrame.Name -- or itemFrame.Label.Text
                        pcall(function()
                            ReplicatedStorage
                                :WaitForChild("packages")
                                :WaitForChild("Net")
                                :WaitForChild("RE/DailyShop/Purchase")
                                :FireServer(itemName)
                        end)
                    end
                end
            end,warn)
        end
    end
end)






SaveManager:SetLibrary(Fluent)
InterfaceManager:SetLibrary(Fluent)

-- Ignore keys that are used by ThemeManager.
-- (we dont want configs to save themes, do we?)
SaveManager:IgnoreThemeSettings()

-- You can add indexes of elements the save manager should ignore
SaveManager:SetIgnoreIndexes({})

-- use case for doing it this way:
-- a script hub could have themes in a global folder
-- and game configs in a separate folder per game
InterfaceManager:SetFolder("Hypexzv2ScriptHub")
SaveManager:SetFolder("Hypexzv2ScriptHub/specific-game")

InterfaceManager:BuildInterfaceSection(Tabs.Settings)
SaveManager:BuildConfigSection(Tabs.Settings)
Tabs.Settings:AddSection("Config")
Tabs.Settings:AddParagraph({ Title = "Settings save automatically", Content = "Fluent config slots are not used in this build. Every option is written to Hypexz V2/Fisch/US_<player>.json by the module's own SaveSetting() the moment you change it." })


Window:SelectTab(1)

Fluent:Notify({
    Title = "Hypexz v2",
    Content = "The script has been loaded.",
    Duration = 8
})

SaveManager:LoadAutoloadConfig()



end)
