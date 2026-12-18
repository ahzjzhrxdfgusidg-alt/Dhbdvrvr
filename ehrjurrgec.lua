--!strict
-- Клиентский шаблон MM2: ESP Highlight + Murderer Knife Lead Aim + Sheriff Center FOV Circle + Mini GUI.
-- Константы баллистики ножа и репликация ролей не верифицированы на текущем билде MM2.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local Camera: Camera? = Workspace.CurrentCamera

local Config = {
	EspEnabled = true,
	AimEnabled = true,
	AimMode = "AUTO", -- "AUTO" | "MURDERER" | "SHERIFF"
	AimSmoothness = 0.35, -- 0.01..1
	FovCircleRadiusPx = 120,
	RequireLineOfSight = true,
	HighlightFolderName = "RebaseEspHighlights",
	RoleCacheTtlSec = 0.5,
	-- UNVERIFIED: подбирается замером на реальном билде MM2 (studs/sec).
	KnifeProjectileSpeed = 120,
	KnifeGravityScale = 0.0,
}

type RoleEntry = {
	role: string,
	updatedAt: number,
}

local roleCache: { [Player]: RoleEntry } = {}
local highlights: { [Player]: Highlight } = {}
local playerConns: { [Player]: { RBXScriptConnection } } = {}

local fovCircle: any = nil
local fovCircleAvailable = false

local function initFovCircle()
	local okDrawing, drawingLib = pcall(function()
		return (getgenv and (getgenv() :: any).Drawing) or (Drawing :: any)
	end)
	if not okDrawing or not drawingLib or type(drawingLib.new) ~= "function" then
		fovCircleAvailable = false
		return
	end

	local okCircle, circle = pcall(function()
		return drawingLib.new("Circle")
	end)
	if not okCircle or not circle then
		fovCircleAvailable = false
		return
	end

	circle.Thickness = 1.5
	circle.NumSides = 64
	circle.Filled = false
	circle.Transparency = 0.85
	circle.Color = Color3.fromRGB(52, 152, 219)
	circle.Visible = false
	fovCircle = circle
	fovCircleAvailable = true
end

local function resolveUiRoot(): Instance
	local okCore, coreGui = pcall(function()
		return game:GetService("CoreGui")
	end)
	if okCore and coreGui then
		local okTest = pcall(function()
			local probe = Instance.new("Folder")
			probe.Name = "RebaseProbe"
			probe.Parent = coreGui
			probe:Destroy()
		end)
		if okTest then
			return coreGui
		end
	end
	return LocalPlayer:WaitForChild("PlayerGui")
end

local uiRoot: Instance = resolveUiRoot()

local function getOrCreateEspFolder(): Folder
	local existing = uiRoot:FindFirstChild(Config.HighlightFolderName)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = Config.HighlightFolderName
	folder.Parent = uiRoot
	return folder
end

local espContainer: Folder = getOrCreateEspFolder()

-- Не верифицировано на текущем билде MM2: проверь атрибуты/репликацию ролей в новом раунде.
local function computeRoleUncached(player: Player): string
	local char = player.Character
	local backpack = player:FindFirstChildOfClass("Backpack")

	local function hasToolNamed(container: Instance?, name: string): boolean
		if not container then
			return false
		end
		return container:FindFirstChild(name) ~= nil
	end

	if hasToolNamed(char, "Knife") or hasToolNamed(backpack, "Knife") then
		return "Murderer"
	end
	if hasToolNamed(char, "Gun") or hasToolNamed(char, "Revolver") or hasToolNamed(backpack, "Gun") then
		return "Sheriff"
	end
	return "Innocent"
end

local function invalidateRole(player: Player)
	roleCache[player] = nil
end

local function resolvePlayerRole(player: Player): string
	local now = os.clock()
	local cached = roleCache[player]
	if cached and (now - cached.updatedAt) <= Config.RoleCacheTtlSec then
		return cached.role
	end
	local role = computeRoleUncached(player)
	roleCache[player] = { role = role, updatedAt = now }
	return role
end

local function resolveActiveAimRole(): string?
	if Config.AimMode == "MURDERER" or Config.AimMode == "SHERIFF" then
		return Config.AimMode
	end

	local myRole = resolvePlayerRole(LocalPlayer)
	if myRole == "Murderer" then
		return "Sheriff" -- Убийца целится в шерифа/цель раунда; при необходимости переключи в GUI.
	elseif myRole == "Sheriff" then
		return "Murderer"
	end
	return "Murderer"
end

local function roleColor(role: string): Color3
	if role == "Murderer" then
		return Color3.fromRGB(235, 64, 52)
	elseif role == "Sheriff" then
		return Color3.fromRGB(52, 152, 219)
	end
	return Color3.fromRGB(80, 200, 120)
end

local function disconnectPlayer(player: Player)
	local list = playerConns[player]
	if list then
		for _, conn in ipairs(list) do
			conn:Disconnect()
		end
		playerConns[player] = nil
	end
end

local function clearHighlight(player: Player)
	local h = highlights[player]
	if h then
		h:Destroy()
		highlights[player] = nil
	end
end

local function cleanupPlayer(player: Player)
	disconnectPlayer(player)
	clearHighlight(player)
	roleCache[player] = nil
end

local function bindPlayerLifecycle(player: Player)
	disconnectPlayer(player)
	local conns: { RBXScriptConnection } = {}

	table.insert(conns, player.CharacterAdded:Connect(function()
		invalidateRole(player)
		clearHighlight(player)
	end))
	table.insert(conns, player.CharacterRemoving:Connect(function()
		invalidateRole(player)
		clearHighlight(player)
	end))
	table.insert(conns, player.ChildAdded:Connect(function(child)
		if child:IsA("Backpack") then
			invalidateRole(player)
			table.insert(conns, child.ChildAdded:Connect(function()
				invalidateRole(player)
			end))
			table.insert(conns, child.ChildRemoved:Connect(function()
				invalidateRole(player)
			end))
		end
	end))

	local backpack = player:FindFirstChildOfClass("Backpack")
	if backpack then
		table.insert(conns, backpack.ChildAdded:Connect(function()
			invalidateRole(player)
		end))
		table.insert(conns, backpack.ChildRemoved:Connect(function()
			invalidateRole(player)
		end))
	end

	playerConns[player] = conns
end

local function syncHighlight(player: Player)
	if player == LocalPlayer then
		return
	end
	local char = player.Character
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	if not Config.EspEnabled or not char or not humanoid or humanoid.Health <= 0 then
		clearHighlight(player)
		return
	end

	if not espContainer.Parent then
		uiRoot = resolveUiRoot()
		espContainer = getOrCreateEspFolder()
	end

	local h = highlights[player]
	if not h or not h.Parent then
		h = Instance.new("Highlight")
		h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		h.FillTransparency = 0.65
		h.OutlineTransparency = 0.1
		h.Parent = espContainer
		highlights[player] = h
	end

	local role = resolvePlayerRole(player)
	h.Adornee = char
	h.FillColor = roleColor(role)
	h.OutlineColor = Color3.new(1, 1, 1)
	h.Enabled = true
end

local function hasLineOfSight(origin: Vector3, targetPos: Vector3, targetCharacter: Model): boolean
	if not Config.RequireLineOfSight then
		return true
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local filter: { Instance } = { targetCharacter }
	if LocalPlayer.Character then
		table.insert(filter, LocalPlayer.Character)
	end
	params.FilterDescendantsInstances = filter

	local delta = targetPos - origin
	local result = Workspace:Raycast(origin, delta, params)
	return result == nil
end

local function ensureCamera(): Camera?
	local current = Workspace.CurrentCamera
	if current then
		Camera = current
	end
	return Camera
end

local function solveInterceptPosition(
	origin: Vector3,
	targetPos: Vector3,
	targetVel: Vector3,
	projectileSpeed: number,
	gravityScale: number
): Vector3
	if projectileSpeed <= 1 then
		return targetPos
	end

	local distance = (targetPos - origin).Magnitude
	local t = distance / projectileSpeed
	for _ = 1, 3 do
		local predicted = targetPos + targetVel * t
		local gravityDrop = 0.5 * math.abs(Workspace.Gravity) * gravityScale * (t * t)
		predicted = Vector3.new(predicted.X, predicted.Y + gravityDrop, predicted.Z)
		t = (predicted - origin).Magnitude / projectileSpeed
	end

	local finalPos = targetPos + targetVel * t
	local finalDrop = 0.5 * math.abs(Workspace.Gravity) * gravityScale * (t * t)
	return Vector3.new(finalPos.X, finalPos.Y + finalDrop, finalPos.Z)
end

local function findBestAimPoint(activeRole: string): Vector3?
	local cam = ensureCamera()
	if not cam then
		return nil
	end

	local center = Vector2.new(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5)
	local bestPoint: Vector3? = nil
	local bestDist = Config.FovCircleRadiusPx
	local isKnifeLead = (resolvePlayerRole(LocalPlayer) == "Murderer")

	for _, player in ipairs(Players:GetPlayers()) do
		if player == LocalPlayer then
			continue
		end
		if resolvePlayerRole(player) ~= activeRole then
			continue
		end

		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local part: BasePart? = nil
		if isKnifeLead then
			part = (char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Head"))) :: BasePart?
		else
			part = (char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))) :: BasePart?
		end

		if not humanoid or humanoid.Health <= 0 or not part or not part:IsA("BasePart") then
			continue
		end

		local aimWorldPos = part.Position
		if isKnifeLead then
			aimWorldPos = solveInterceptPosition(
				cam.CFrame.Position,
				part.Position,
				part.AssemblyLinearVelocity,
				Config.KnifeProjectileSpeed,
				Config.KnifeGravityScale
			)
		end

		local screenPos, onScreen = cam:WorldToViewportPoint(aimWorldPos)
		if not onScreen or screenPos.Z <= 0 then
			continue
		end

		local dist = (Vector2.new(screenPos.X, screenPos.Y) - center).Magnitude
		if dist < bestDist and hasLineOfSight(cam.CFrame.Position, aimWorldPos, char :: Model) then
			bestDist = dist
			bestPoint = aimWorldPos
		end
	end

	return bestPoint
end

local function updateFovCircle(activeRole: string?)
	if not fovCircleAvailable or not fovCircle then
		return
	end
	local cam = ensureCamera()
	if not cam or not Config.AimEnabled or activeRole ~= "Sheriff" then
		fovCircle.Visible = false
		return
	end

	fovCircle.Position = Vector2.new(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5)
	fovCircle.Radius = Config.FovCircleRadiusPx
	fovCircle.Color = Color3.fromRGB(52, 152, 219)
	fovCircle.Visible = true
end

local function mountMiniGui()
	local existing = uiRoot:FindFirstChild("RebaseMm2MiniGui")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "RebaseMm2MiniGui"
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = uiRoot

	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromOffset(196, 146)
	frame.Position = UDim2.new(0, 12, 0.5, -73)
	frame.BackgroundColor3 = Color3.fromRGB(20, 22, 27)
	frame.BorderSizePixel = 0
	frame.Active = true
	frame.Draggable = true
	frame.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -34, 0, 24)
	title.Position = UDim2.fromOffset(8, 2)
	title.BackgroundTransparency = 1
	title.Text = "MM2 MINI"
	title.TextColor3 = Color3.fromRGB(235, 240, 245)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Font = Enum.Font.Code
	title.TextSize = 13
	title.Parent = frame

	local collapseBtn = Instance.new("TextButton")
	collapseBtn.Size = UDim2.fromOffset(22, 20)
	collapseBtn.Position = UDim2.new(1, -26, 0, 4)
	collapseBtn.BackgroundColor3 = Color3.fromRGB(42, 46, 56)
	collapseBtn.Text = "-"
	collapseBtn.TextColor3 = Color3.new(1, 1, 1)
	collapseBtn.Font = Enum.Font.Code
	collapseBtn.TextSize = 14
	collapseBtn.Parent = frame

	local body = Instance.new("Frame")
	body.Size = UDim2.new(1, -12, 1, -32)
	body.Position = UDim2.fromOffset(6, 28)
	body.BackgroundTransparency = 1
	body.Parent = frame

	local function makeToggle(textPrefix: string, yOffset: number, initial: boolean, onToggle: (boolean) -> ())
		local state = initial
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(1, 0, 0, 30)
		btn.Position = UDim2.fromOffset(0, yOffset)
		btn.BorderSizePixel = 0
		btn.Font = Enum.Font.Code
		btn.TextSize = 12
		btn.TextColor3 = Color3.new(1, 1, 1)
		btn.Parent = body

		local function refresh()
			btn.Text = string.format("%s: %s", textPrefix, state and "ON" or "OFF")
			btn.BackgroundColor3 = state and Color3.fromRGB(46, 125, 50) or Color3.fromRGB(55, 60, 72)
		end
		refresh()

		btn.MouseButton1Click:Connect(function()
			state = not state
			refresh()
			onToggle(state)
		end)
	end

	makeToggle("ESP", 0, Config.EspEnabled, function(v)
		Config.EspEnabled = v
	end)
	makeToggle("AIM", 35, Config.AimEnabled, function(v)
		Config.AimEnabled = v
	end)

	local modeBtn = Instance.new("TextButton")
	modeBtn.Size = UDim2.new(1, 0, 0, 30)
	modeBtn.Position = UDim2.fromOffset(0, 70)
	modeBtn.BorderSizePixel = 0
	modeBtn.Font = Enum.Font.Code
	modeBtn.TextSize = 11
	modeBtn.TextColor3 = Color3.new(1, 1, 1)
	modeBtn.BackgroundColor3 = Color3.fromRGB(38, 66, 108)
	modeBtn.Text = "MODE: AUTO"
	modeBtn.Parent = body

	local modes = { "AUTO", "SHERIFF", "MURDERER" }
	local modeIdx = 1
	modeBtn.MouseButton1Click:Connect(function()
		modeIdx = (modeIdx % #modes) + 1
		Config.AimMode = modes[modeIdx]
		modeBtn.Text = "MODE: " .. Config.AimMode
	end)

	local collapsed = false
	collapseBtn.MouseButton1Click:Connect(function()
		collapsed = not collapsed
		body.Visible = not collapsed
		collapseBtn.Text = collapsed and "+" or "-"
		frame.Size = collapsed and UDim2.fromOffset(196, 30) or UDim2.fromOffset(196, 146)
	end)

	gui.AncestryChanged:Connect(function(_, parent)
		if not parent then
			task.defer(function()
				uiRoot = resolveUiRoot()
				mountMiniGui()
			end)
		end
	end)
end

initFovCircle()

for _, player in ipairs(Players:GetPlayers()) do
	bindPlayerLifecycle(player)
end
Players.PlayerAdded:Connect(bindPlayerLifecycle)
Players.PlayerRemoving:Connect(cleanupPlayer)

Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	Camera = Workspace.CurrentCamera
end)

mountMiniGui()

RunService.RenderStepped:Connect(function()
	for _, player in ipairs(Players:GetPlayers()) do
		syncHighlight(player)
	end

	local activeRole = resolveActiveAimRole()
	updateFovCircle(activeRole)

	local aimHeld = Config.AimEnabled and UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
	local cam = ensureCamera()
	if aimHeld and cam and activeRole then
		local targetPos = findBestAimPoint(activeRole)
		if targetPos then
			local currentCf = cam.CFrame
			local desiredCf = CFrame.lookAt(currentCf.Position, targetPos)
			cam.CFrame = currentCf:Lerp(desiredCf, math.clamp(Config.AimSmoothness, 0.01, 1))
		end
	end
end)
