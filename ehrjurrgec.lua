--!strict
-- Клиентский шаблон MM2: ESP Highlight + Murderer-only Aim + Center FOV Circle + Mini GUI + Client Invisibility + Dropped Gun Pickup + Local Noclip + Kill Murderer Assist.
-- Серверная невидимость с клиента невозможна; регистрация выстрела/удара и репликация ролей не верифицированы на текущем билде MM2.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local Camera: Camera? = Workspace.CurrentCamera

local Config = {
	EspEnabled = true,
	AimEnabled = true,
	DebugAimLog = false,
	AimMode = "MURDERER", -- "MURDERER" | "AUTO" (в этом скрипте всегда только Murderer)
	AimMethod = "CAMERA_LERP", -- "CAMERA_LERP" | "MOUSE_DELTA"
	AimRequireRmb = false,
	AimSmoothness = 0.55,
	AimMouseGain = 0.9,
	AimMaxMouseStepPx = 140,
	FovCircleRadiusPx = 130,
	FovMinRadiusPx = 40,
	FovMaxRadiusPx = 650,
	FovStepPx = 30,
	RequireLineOfSight = false,
	InvisEnabled = false, -- CLIENT-ONLY
	InvisTargetTransparency = 1.0,
	InvisUseLocalModifier = true,
	NoclipEnabled = false, -- CLIENT-ONLY
	NoclipKey = Enum.KeyCode.N,
	GunPickupKey = Enum.KeyCode.G,
	GunPickupMode = "TELEPORT", -- "TELEPORT" | "BRING"
	GunSearchMaxStuds = 500,
	GunHoldDurationSec = 0.6,
	GunReturnAfterTeleport = false,
	GunRequireInteractTrigger = true,
	KillShotWindowSec = 0.45,
	AllowKnifeTeleportKill = false, -- UNVERIFIED: телепорт к убийце с ножом может откатываться сервером MM2.
	HighlightFolderName = "RebaseEspHighlights",
	RoleCacheTtlSec = 0.4,
	-- UNVERIFIED: подбирается замером на реальном билде MM2 (studs/sec).
	KnifeProjectileSpeed = 120,
	KnifeGravityScale = 0.0,
}

type RoleEntry = {
	role: string,
	updatedAt: number,
}

type PartSnapshot = {
	transparency: number,
	castShadow: boolean,
	localTransparencyModifier: number,
}

local roleCache: { [Player]: RoleEntry } = {}
local highlights: { [Player]: Highlight } = {}
local roleTags: { [Player]: BillboardGui } = {}
local playerConns: { [Player]: { RBXScriptConnection } } = {}

local partSnapshots: { [BasePart]: PartSnapshot } = {}
local decalSnapshots: { [Instance]: number } = {}
local invisCharConns: { RBXScriptConnection } = {}
local invisApplied = false

local noclipCollideSnapshots: { [BasePart]: boolean } = {}
local noclipCharConns: { RBXScriptConnection } = {}
local noclipApplied = false

local fovCircle: any = nil
local fovCircleAvailable = false
local fovGuiCircle: Frame? = nil
local lastDebugPrint = 0.0
local gunPickupBusy = false
local killAssistBusy = false

local function debugAim(msg: string)
	if not Config.DebugAimLog then
		return
	end
	local now = os.clock()
	if now - lastDebugPrint >= 0.75 then
		lastDebugPrint = now
		warn("[REBASE AIM] " .. msg)
	end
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

local function initFovCircle()
	local okDrawing, drawingLib = pcall(function()
		return (getgenv and (getgenv() :: any).Drawing) or (Drawing :: any)
	end)
	if okDrawing and drawingLib and type(drawingLib.new) == "function" then
		local okCircle, circle = pcall(function()
			return drawingLib.new("Circle")
		end)
		if okCircle and circle then
			circle.Thickness = 1.5
			circle.NumSides = 64
			circle.Filled = false
			circle.Transparency = 0.85
			circle.Color = Color3.fromRGB(235, 64, 52)
			circle.Visible = false
			fovCircle = circle
			fovCircleAvailable = true
			return
		end
	end

	local oldGui = uiRoot:FindFirstChild("RebaseFovGui")
	if oldGui then
		oldGui:Destroy()
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "RebaseFovGui"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Parent = uiRoot

	local frame = Instance.new("Frame")
	frame.Name = "Circle"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.BackgroundTransparency = 1
	frame.Visible = false
	frame.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = frame

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 1.5
	stroke.Color = Color3.fromRGB(235, 64, 52)
	stroke.Transparency = 0.15
	stroke.Parent = frame

	fovGuiCircle = frame
	fovCircleAvailable = false
end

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

local function isPlayerCharacter(inst: Instance): boolean
	for _, player in ipairs(Players:GetPlayers()) do
		local char = player.Character
		if char and (inst == char or inst:IsDescendantOf(char)) then
			return true
		end
	end
	return false
end

local function isMapOrLobbyProp(inst: Instance): boolean
	local cur: Instance? = inst
	while cur and cur ~= Workspace do
		local nameLower = string.lower(cur.Name)
		if nameLower == "lobby" or nameLower == "spawn" or nameLower == "spawns" or nameLower == "decor" or nameLower == "props" then
			return true
		end
		cur = cur.Parent
	end
	return false
end

local function findGunTouchPart(dropInst: Instance, fallback: BasePart?): BasePart?
	for _, desc in ipairs(dropInst:GetDescendants()) do
		if desc:IsA("TouchTransmitter") and desc.Parent and desc.Parent:IsA("BasePart") then
			return desc.Parent
		end
	end
	for _, desc in ipairs(dropInst:GetDescendants()) do
		if desc:IsA("ProximityPrompt") and desc.Parent and desc.Parent:IsA("BasePart") then
			return desc.Parent
		end
	end
	return fallback
end

local function hasDropTrigger(dropInst: Instance): boolean
	for _, desc in ipairs(dropInst:GetDescendants()) do
		if desc:IsA("TouchTransmitter") or desc:IsA("ProximityPrompt") or desc:IsA("ClickDetector") then
			return true
		end
	end
	return false
end

local function getInstanceAnchorPart(inst: Instance): BasePart?
	if inst:IsA("BasePart") then
		return inst
	end
	if inst:IsA("Tool") or inst:IsA("Model") then
		local handle = inst:FindFirstChild("Handle")
		if handle and handle:IsA("BasePart") then
			return handle
		end
		if inst:IsA("Model") and inst.PrimaryPart then
			return inst.PrimaryPart
		end
		return inst:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function findDroppedGun(rootPos: Vector3): (Instance?, BasePart?)
	local bestInst: Instance? = nil
	local bestPart: BasePart? = nil
	local bestDist = Config.GunSearchMaxStuds

	for _, desc in ipairs(Workspace:GetDescendants()) do
		if isPlayerCharacter(desc) or isMapOrLobbyProp(desc) then
			continue
		end

		local nameLower = string.lower(desc.Name)
		local matchesName = (desc.Name == "GunDrop")
			or (nameLower == "droppedgun")
			or (nameLower == "gun")
			or (nameLower == "revolver")

		if not matchesName then
			continue
		end

		if desc:IsA("Tool") and desc.Parent and desc.Parent:IsA("Backpack") then
			continue
		end

		local anchor = getInstanceAnchorPart(desc)
		if not anchor then
			continue
		end

		local touchPart = findGunTouchPart(desc, anchor)
		if not touchPart then
			continue
		end

		if Config.GunRequireInteractTrigger and not hasDropTrigger(desc) then
			continue
		end

		if anchor.Anchored and not hasDropTrigger(desc) then
			continue
		end

		local dist = (touchPart.Position - rootPos).Magnitude
		if dist < bestDist then
			bestDist = dist
			bestInst = desc
			bestPart = touchPart
		end
	end

	return bestInst, bestPart
end

local function findToolByPredicate(pred: (string) -> boolean): Tool?
	local char = LocalPlayer.Character
	local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
	for _, container in ipairs({ char, backpack }) do
		if container then
			for _, item in ipairs(container:GetChildren()) do
				if item:IsA("Tool") and pred(string.lower(item.Name)) then
					return item
				end
			end
		end
	end
	return nil
end

local function hasGunInInventory(): boolean
	return findToolByPredicate(function(n: string)
		return n == "gun"
			or n == "revolver"
			or string.find(n, "gun", 1, true) ~= nil
			or string.find(n, "revolver", 1, true) ~= nil
			or string.find(n, "pistol", 1, true) ~= nil
	end) ~= nil
end

local function tryFireTouchInterest(hrp: BasePart, touchPart: BasePart)
	local fn = (getgenv and (getgenv() :: any).firetouchinterest) or (firetouchinterest :: any)
	if type(fn) ~= "function" then
		return
	end
	pcall(function()
		fn(hrp, touchPart, 0)
		fn(hrp, touchPart, 1)
	end)
end

local function tryTriggerProximityPrompt(dropInst: Instance)
	for _, desc in ipairs(dropInst:GetDescendants()) do
		if desc:IsA("ProximityPrompt") and desc.Enabled then
			pcall(function()
				if fireproximityprompt then
					fireproximityprompt(desc)
				end
			end)
		end
	end
end

local function tryGrabDroppedGun(): (boolean, string)
	if gunPickupBusy then
		return false, "BUSY"
	end

	local char = LocalPlayer.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	if not hrp or not hrp:IsA("BasePart") or not humanoid or humanoid.Health <= 0 then
		return false, "NO_CHAR"
	end

	local dropInst, dropPart = findDroppedGun(hrp.Position)
	if not dropInst or not dropPart then
		return false, "NOT_FOUND"
	end

	local touchPart = findGunTouchPart(dropInst, dropPart) or dropPart
	warn("[REBASE GUN]", dropInst:GetFullName(), touchPart:GetFullName())

	gunPickupBusy = true
	local okResult = false
	local status = "ERR"
	local oldCf = hrp.CFrame

	if Config.GunPickupMode == "BRING" then
		local okMove = pcall(function()
			if dropInst:IsA("Model") then
				dropInst:PivotTo(hrp.CFrame * CFrame.new(0, 0, -2))
			else
				touchPart.CFrame = hrp.CFrame * CFrame.new(0, 0, -2)
			end
		end)
		tryFireTouchInterest(hrp, touchPart)
		tryTriggerProximityPrompt(dropInst)
		okResult = okMove
		status = okMove and "BRUNG" or "BRING_FAIL"
	else
		local deadline = os.clock() + math.max(0.2, Config.GunHoldDurationSec)
		local picked = false
		while os.clock() < deadline do
			if not char.Parent or not hrp.Parent or humanoid.Health <= 0 then
				status = "NO_CHAR"
				break
			end
			local targetCf = CFrame.new(touchPart.Position + Vector3.new(0, 0.5, 0))
			local okTp = pcall(function()
				(char :: Model):PivotTo(targetCf)
			end)
			if not okTp then
				status = "TP_FAIL"
				break
			end
			tryFireTouchInterest(hrp, touchPart)
			tryTriggerProximityPrompt(dropInst)
			if hasGunInInventory() then
				picked = true
				break
			end
			RunService.Heartbeat:Wait()
		end

		if hasGunInInventory() then
			picked = true
		end

		if picked then
			okResult = true
			status = "GRABBED"
			if Config.GunReturnAfterTeleport and hrp.Parent then
				pcall(function()
					(char :: Model):PivotTo(oldCf)
				end)
			end
		elseif status == "ERR" then
			status = "TIMEOUT"
		end
	end

	gunPickupBusy = false
	return okResult, status
end

local function normalizeRoleValue(raw: any): string?
	if type(raw) ~= "string" then
		return nil
	end
	local s = string.lower(raw)
	if string.find(s, "murd", 1, true) or s == "killer" then
		return "Murderer"
	end
	if string.find(s, "sher", 1, true) or string.find(s, "hero", 1, true) then
		return "Sheriff"
	end
	if string.find(s, "inno", 1, true) then
		return "Innocent"
	end
	return nil
end

local function computeRoleUncached(player: Player): string
	for _, attrName in ipairs({ "Role", "PlayerRole", "Team" }) do
		local normalized = normalizeRoleValue(player:GetAttribute(attrName))
		if normalized then
			return normalized
		end
	end

	local char = player.Character
	if char then
		for _, attrName in ipairs({ "Role", "PlayerRole", "Team" }) do
			local normalized = normalizeRoleValue(char:GetAttribute(attrName))
			if normalized then
				return normalized
			end
		end
	end

	local backpack = player:FindFirstChildOfClass("Backpack")
	local function hasToolMatching(container: Instance?, pred: (string) -> boolean): boolean
		if not container then
			return false
		end
		for _, item in ipairs(container:GetChildren()) do
			if item:IsA("Tool") and pred(string.lower(item.Name)) then
				return true
			end
		end
		return false
	end

	local function isKnife(n: string): boolean
		return n == "knife" or string.find(n, "knife", 1, true) ~= nil or string.find(n, "blade", 1, true) ~= nil
	end
	local function isGun(n: string): boolean
		return n == "gun"
			or n == "revolver"
			or string.find(n, "gun", 1, true) ~= nil
			or string.find(n, "revolver", 1, true) ~= nil
			or string.find(n, "pistol", 1, true) ~= nil
	end

	if hasToolMatching(char, isKnife) or hasToolMatching(backpack, isKnife) then
		return "Murderer"
	end
	if hasToolMatching(char, isGun) or hasToolMatching(backpack, isGun) then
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

local function findAliveMurderer(): (Player?, BasePart?)
	for _, player in ipairs(Players:GetPlayers()) do
		if player == LocalPlayer then
			continue
		end
		if resolvePlayerRole(player) ~= "Murderer" then
			continue
		end
		local char = player.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		local part = char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))
		if hum and hum.Health > 0 and part and part:IsA("BasePart") then
			return player, part
		end
	end
	return nil, nil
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

local function applyAimToCamera(cam: Camera, targetPos: Vector3)
	if Config.AimMethod == "MOUSE_DELTA" then
		local mousemoverelFn = (getgenv and (getgenv() :: any).mousemoverel) or (mousemoverel :: any)
		if type(mousemoverelFn) == "function" then
			local screenPos = cam:WorldToViewportPoint(targetPos)
			local center = Vector2.new(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5)
			local delta = Vector2.new(screenPos.X, screenPos.Y) - center
			local maxStep = math.max(10, Config.AimMaxMouseStepPx)
			local dx = math.clamp(delta.X * Config.AimMouseGain, -maxStep, maxStep)
			local dy = math.clamp(delta.Y * Config.AimMouseGain, -maxStep, maxStep)
			pcall(function()
				mousemoverelFn(dx, dy)
			end)
			return
		end
	end

	local currentCf = cam.CFrame
	local desiredCf = CFrame.lookAt(currentCf.Position, targetPos)
	local alpha = math.clamp(Config.AimSmoothness, 0.01, 1)
	cam.CFrame = currentCf:Lerp(desiredCf, alpha)
end

local function tryKillMurderer(): (boolean, string)
	if killAssistBusy then
		return false, "BUSY"
	end

	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not char or not hum or hum.Health <= 0 or not hrp or not hrp:IsA("BasePart") then
		return false, "NO_CHAR"
	end

	local murderer, targetPart = findAliveMurderer()
	if not murderer or not targetPart then
		return false, "NO_MURD"
	end

	killAssistBusy = true

	local gunTool = findToolByPredicate(function(n: string)
		return n == "gun"
			or n == "revolver"
			or string.find(n, "gun", 1, true) ~= nil
			or string.find(n, "revolver", 1, true) ~= nil
			or string.find(n, "pistol", 1, true) ~= nil
	end)
	local knifeTool = findToolByPredicate(function(n: string)
		return n == "knife" or string.find(n, "knife", 1, true) ~= nil or string.find(n, "blade", 1, true) ~= nil
	end)

	local activeTool: Tool? = gunTool or knifeTool
	if activeTool and activeTool.Parent ~= char then
		pcall(function()
			hum:EquipTool(activeTool)
		end)
	end

	local deadline = os.clock() + math.max(0.15, Config.KillShotWindowSec)
	local fired = false
	while os.clock() < deadline do
		local mChar = murderer.Character
		local mHum = mChar and mChar:FindFirstChildOfClass("Humanoid")
		local mPart = mChar and (mChar:FindFirstChild("Head") or mChar:FindFirstChild("HumanoidRootPart"))
		if not mHum or mHum.Health <= 0 or not mPart or not mPart:IsA("BasePart") then
			break
		end

		local cam = ensureCamera()
		local aimPos = mPart.Position
		if gunTool == nil and knifeTool ~= nil then
			aimPos = solveInterceptPosition(
				cam and cam.CFrame.Position or hrp.Position,
				mPart.Position,
				mPart.AssemblyLinearVelocity,
				Config.KnifeProjectileSpeed,
				Config.KnifeGravityScale
			)
			if Config.AllowKnifeTeleportKill then
				pcall(function()
					(char :: Model):PivotTo(CFrame.new(mPart.Position - mPart.CFrame.LookVector * 3))
				end)
			end
		end

		if cam then
			local desired = CFrame.lookAt(cam.CFrame.Position, aimPos)
			cam.CFrame = cam.CFrame:Lerp(desired, 0.85)
		end

		local equipped = char:FindFirstChildOfClass("Tool")
		if equipped then
			pcall(function()
				equipped:Activate()
			end)
			fired = true
		end

		RunService.Heartbeat:Wait()
	end

	killAssistBusy = false
	if fired then
		return true, "SHOT"
	end
	return false, "NO_TOOL"
end

local function clearInvisConnections()
	for _, conn in ipairs(invisCharConns) do
		conn:Disconnect()
	end
	table.clear(invisCharConns)
end

local function applyInvisToInstance(inst: Instance)
	local targetT = math.clamp(Config.InvisTargetTransparency, 0, 1)

	if inst:IsA("BasePart") then
		if inst.Name == "HumanoidRootPart" then
			return
		end
		if not partSnapshots[inst] then
			local oldMod = 0
			pcall(function()
				oldMod = inst.LocalTransparencyModifier
			end)
			partSnapshots[inst] = {
				transparency = inst.Transparency,
				castShadow = inst.CastShadow,
				localTransparencyModifier = oldMod,
			}
		end
		if inst.Transparency ~= targetT then
			inst.Transparency = targetT
		end
		if inst.CastShadow then
			inst.CastShadow = false
		end
		if Config.InvisUseLocalModifier then
			pcall(function()
				inst.LocalTransparencyModifier = targetT
			end)
		end
	elseif inst:IsA("Decal") or inst:IsA("Texture") then
		if decalSnapshots[inst] == nil then
			decalSnapshots[inst] = inst.Transparency
		end
		if inst.Transparency ~= targetT then
			inst.Transparency = targetT
		end
	end
end

local function restoreLocalVisibility()
	for part, snap in pairs(partSnapshots) do
		if part and part.Parent then
			pcall(function()
				part.Transparency = snap.transparency
				part.CastShadow = snap.castShadow
				part.LocalTransparencyModifier = snap.localTransparencyModifier
			end)
		end
		partSnapshots[part] = nil
	end

	for inst, oldT in pairs(decalSnapshots) do
		if inst and inst.Parent then
			pcall(function()
				(inst :: any).Transparency = oldT
			end)
		end
		decalSnapshots[inst] = nil
	end

	invisApplied = false
end

local function syncLocalNoclip()
	local char = LocalPlayer.Character
	if not Config.NoclipEnabled then
		clearNoclipConnections()
		if noclipApplied or next(noclipCollideSnapshots) ~= nil then
			restoreLocalNoclip()
		end
		return
	end

	if not char then
		return
	end

	if #noclipCharConns == 0 then
		table.insert(noclipCharConns, char.DescendantAdded:Connect(function(desc)
			if Config.NoclipEnabled and desc:IsA("BasePart") then
				applyNoclipToPart(desc)
			end
		end))
	end

	for _, desc in ipairs(char:GetDescendants()) do
		if desc:IsA("BasePart") then
			applyNoclipToPart(desc)
		end
	end
	noclipApplied = true
end

local function resolveActiveAimRole(): string?
	return "MURDERER"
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
	local tag = roleTags[player]
	if tag then
		tag:Destroy()
		roleTags[player] = nil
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
		if player == LocalPlayer then
			clearInvisConnections()
			table.clear(partSnapshots)
			table.clear(decalSnapshots)
			invisApplied = false
			clearNoclipConnections()
			table.clear(noclipCollideSnapshots)
			noclipApplied = false
			if Config.InvisEnabled then
				task.defer(syncLocalInvisibility)
			end
			if Config.NoclipEnabled then
				task.defer(syncLocalNoclip)
			end
		end
	end))
	table.insert(conns, player.CharacterRemoving:Connect(function()
		invalidateRole(player)
		clearHighlight(player)
		if player == LocalPlayer then
			clearInvisConnections()
			table.clear(partSnapshots)
			table.clear(decalSnapshots)
			invisApplied = false
			clearNoclipConnections()
			table.clear(noclipCollideSnapshots)
			noclipApplied = false
		end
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

local function syncRoleTag(player: Player, char: Model, role: string)
	if player == LocalPlayer then
		return
	end

	local head = char:FindFirstChild("Head")
	if not head or not head:IsA("BasePart") then
		head = char:FindFirstChild("HumanoidRootPart")
	end
	if not head or not head:IsA("BasePart") then
		local old = roleTags[player]
		if old then
			old:Destroy()
			roleTags[player] = nil
		end
		return
	end

	local tag = roleTags[player]
	if not tag or not tag.Parent then
		tag = Instance.new("BillboardGui")
		tag.Name = "RebaseRoleTag"
		tag.Size = UDim2.fromOffset(190, 44)
		tag.StudsOffset = Vector3.new(0, 2.8, 0)
		tag.AlwaysOnTop = true
		tag.MaxDistance = 1000
		tag.Adornee = head
		tag.Parent = uiRoot

		local label = Instance.new("TextLabel")
		label.Name = "Text"
		label.Size = UDim2.fromScale(1, 1)
		label.BackgroundTransparency = 1
		label.TextStrokeTransparency = 0.15
		label.TextStrokeColor3 = Color3.new(0, 0, 0)
		label.Font = Enum.Font.GothamBold
		label.TextSize = 14
		label.TextWrapped = true
		label.Parent = tag

		roleTags[player] = tag
	end

	tag.Adornee = head
	tag.Enabled = Config.EspEnabled

	local label = tag:FindFirstChild("Text")
	if label and label:IsA("TextLabel") then
		label.Text = string.format("%s\n[%s]", player.DisplayName, role)
		label.TextColor3 = roleColor(role)
	end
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
	syncRoleTag(player, char, role)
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

local function matchesAimRole(playerRole: string, activeRole: string): boolean
	return activeRole == "MURDERER" and playerRole == "Murderer"
end

local function findBestAimPoint(activeRole: string): Vector3?
	local cam = ensureCamera()
	if not cam then
		debugAim("cam is nil")
		return nil
	end

	local center = Vector2.new(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5)
	local bestPoint: Vector3? = nil
	local bestDist = Config.FovCircleRadiusPx

	for _, player in ipairs(Players:GetPlayers()) do
		if player == LocalPlayer then
			continue
		end
		local role = resolvePlayerRole(player)
		if not matchesAimRole(role, activeRole) then
			continue
		end

		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local part: BasePart? = (char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))) :: BasePart?

		if not humanoid or humanoid.Health <= 0 or not part or not part:IsA("BasePart") then
			continue
		end

		local aimWorldPos = part.Position
		local screenPos, onScreen = cam:WorldToViewportPoint(aimWorldPos)
		if not onScreen or screenPos.Z <= 0 then
			continue
		end

		local dist = (Vector2.new(screenPos.X, screenPos.Y) - center).Magnitude
		if dist >= bestDist then
			continue
		end

		if not hasLineOfSight(cam.CFrame.Position, aimWorldPos, char :: Model) then
			continue
		end

		bestDist = dist
		bestPoint = aimWorldPos
	end

	return bestPoint
end

local function updateFovCircle(activeRole: string?)
	local cam = ensureCamera()
	local visible = (cam ~= nil) and Config.AimEnabled and (activeRole == "MURDERER")
	local center = cam and Vector2.new(cam.ViewportSize.X * 0.5, cam.ViewportSize.Y * 0.5) or Vector2.zero
	local color = Color3.fromRGB(235, 64, 52)

	if fovCircleAvailable and fovCircle then
		fovCircle.Position = center
		fovCircle.Radius = Config.FovCircleRadiusPx
		fovCircle.Color = color
		fovCircle.Visible = visible
		return
	end

	if fovGuiCircle then
		local diameter = Config.FovCircleRadiusPx * 2
		fovGuiCircle.Position = UDim2.fromOffset(center.X, center.Y)
		fovGuiCircle.Size = UDim2.fromOffset(diameter, diameter)
		fovGuiCircle.Visible = visible
		local stroke = fovGuiCircle:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color = color
		end
	end
end

local function mountMiniGui()
	local existing = uiRoot:FindFirstChild("RebaseMm2MiniGui")
	if existing then
		existing:Destroy()
	end

	local expandedHeight = 327
	local collapsedHeight = 30

	local gui = Instance.new("ScreenGui")
	gui.Name = "RebaseMm2MiniGui"
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = uiRoot

	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromOffset(196, expandedHeight)
	frame.Position = UDim2.new(0, 12, 0.5, -math.floor(expandedHeight / 2))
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

	local function makeToggle(
		textPrefix: string,
		yOffset: number,
		initial: boolean,
		getExternalState: (() -> boolean)?,
		onToggle: (boolean) -> ()
	)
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
			if getExternalState then
				state = getExternalState()
			end
			btn.Text = string.format("%s: %s", textPrefix, state and "ON" or "OFF")
			btn.BackgroundColor3 = state and Color3.fromRGB(46, 125, 50) or Color3.fromRGB(55, 60, 72)
		end
		refresh()

		btn.MouseButton1Click:Connect(function()
			state = not state
			onToggle(state)
			refresh()
		end)

		return refresh
	end

	makeToggle("ESP", 0, Config.EspEnabled, nil, function(v)
		Config.EspEnabled = v
	end)
	makeToggle("AIM", 35, Config.AimEnabled, nil, function(v)
		Config.AimEnabled = v
	end)

	local modeBtn = Instance.new("TextButton")
	modeBtn.Size = UDim2.new(1, 0, 0, 30)
	modeBtn.Position = UDim2.fromOffset(0, 70)
	modeBtn.BorderSizePixel = 0
	modeBtn.Font = Enum.Font.Code
	modeBtn.TextSize = 11
	modeBtn.TextColor3 = Color3.new(1, 1, 1)
	modeBtn.BackgroundColor3 = Color3.fromRGB(120, 36, 36)
	modeBtn.Text = "MODE: MURDERER"
	modeBtn.Parent = body

	modeBtn.MouseButton1Click:Connect(function()
		Config.AimMode = "MURDERER"
		modeBtn.Text = "MODE: MURDERER"
	end)

	local fovRow = Instance.new("Frame")
	fovRow.Size = UDim2.new(1, 0, 0, 30)
	fovRow.Position = UDim2.fromOffset(0, 105)
	fovRow.BackgroundTransparency = 1
	fovRow.Parent = body

	local fovMinus = Instance.new("TextButton")
	fovMinus.Size = UDim2.new(0.24, -2, 1, 0)
	fovMinus.Position = UDim2.fromOffset(0, 0)
	fovMinus.BorderSizePixel = 0
	fovMinus.Font = Enum.Font.Code
	fovMinus.TextSize = 14
	fovMinus.TextColor3 = Color3.new(1, 1, 1)
	fovMinus.BackgroundColor3 = Color3.fromRGB(55, 60, 72)
	fovMinus.Text = "-"
	fovMinus.Parent = fovRow

	local fovLabel = Instance.new("TextLabel")
	fovLabel.Size = UDim2.new(0.52, 0, 1, 0)
	fovLabel.Position = UDim2.new(0.24, 0, 0, 0)
	fovLabel.BorderSizePixel = 0
	fovLabel.Font = Enum.Font.Code
	fovLabel.TextSize = 11
	fovLabel.TextColor3 = Color3.new(1, 1, 1)
	fovLabel.BackgroundColor3 = Color3.fromRGB(32, 36, 45)
	fovLabel.Text = "FOV: " .. tostring(math.floor(Config.FovCircleRadiusPx))
	fovLabel.Parent = fovRow

	local fovPlus = Instance.new("TextButton")
	fovPlus.Size = UDim2.new(0.24, -2, 1, 0)
	fovPlus.Position = UDim2.new(0.76, 2, 0, 0)
	fovPlus.BorderSizePixel = 0
	fovPlus.Font = Enum.Font.Code
	fovPlus.TextSize = 14
	fovPlus.TextColor3 = Color3.new(1, 1, 1)
	fovPlus.BackgroundColor3 = Color3.fromRGB(55, 60, 72)
	fovPlus.Text = "+"
	fovPlus.Parent = fovRow

	local function refreshFovLabel()
		fovLabel.Text = "FOV: " .. tostring(math.floor(Config.FovCircleRadiusPx))
	end

	fovMinus.MouseButton1Click:Connect(function()
		Config.FovCircleRadiusPx = math.clamp(Config.FovCircleRadiusPx - Config.FovStepPx, Config.FovMinRadiusPx, Config.FovMaxRadiusPx)
		refreshFovLabel()
	end)
	fovPlus.MouseButton1Click:Connect(function()
		Config.FovCircleRadiusPx = math.clamp(Config.FovCircleRadiusPx + Config.FovStepPx, Config.FovMinRadiusPx, Config.FovMaxRadiusPx)
		refreshFovLabel()
	end)

	makeToggle("INVIS(LOC)", 140, Config.InvisEnabled, nil, function(v)
		Config.InvisEnabled = v
		syncLocalInvisibility()
	end)

	local refreshNoclipBtn = makeToggle("NOCLIP", 175, Config.NoclipEnabled, function()
		return Config.NoclipEnabled
	end, function(v)
		Config.NoclipEnabled = v
		syncLocalNoclip()
	end)

	local gunBtn = Instance.new("TextButton")
	gunBtn.Size = UDim2.new(1, 0, 0, 30)
	gunBtn.Position = UDim2.fromOffset(0, 210)
	gunBtn.BorderSizePixel = 0
	gunBtn.Font = Enum.Font.Code
	gunBtn.TextSize = 11
	gunBtn.TextColor3 = Color3.new(1, 1, 1)
	gunBtn.BackgroundColor3 = Color3.fromRGB(140, 88, 28)
	gunBtn.Text = "GUN [G]"
	gunBtn.Parent = body

	gunBtn.MouseButton1Click:Connect(function()
		task.spawn(function()
			gunBtn.Text = "GUN: ..."
			local _, status = tryGrabDroppedGun()
			gunBtn.Text = "GUN: " .. status
			task.wait(1.0)
			gunBtn.Text = "GUN [G]"
		end)
	end)

	local killBtn = Instance.new("TextButton")
	killBtn.Size = UDim2.new(1, 0, 0, 30)
	killBtn.Position = UDim2.fromOffset(0, 245)
	killBtn.BorderSizePixel = 0
	killBtn.Font = Enum.Font.Code
	killBtn.TextSize = 11
	killBtn.TextColor3 = Color3.new(1, 1, 1)
	killBtn.BackgroundColor3 = Color3.fromRGB(165, 36, 36)
	killBtn.Text = "KILL MURD"
	killBtn.Parent = body

	killBtn.MouseButton1Click:Connect(function()
		task.spawn(function()
			killBtn.Text = "KILL: ..."
			local _, status = tryKillMurderer()
			killBtn.Text = "KILL: " .. status
			task.wait(1.0)
			killBtn.Text = "KILL MURD"
		end)
	end)

	local hotkeyConn = UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed then
			return
		end
		if input.KeyCode == Config.NoclipKey then
			Config.NoclipEnabled = not Config.NoclipEnabled
			syncLocalNoclip()
			refreshNoclipBtn()
		end
	end)

	local collapsed = false
	collapseBtn.MouseButton1Click:Connect(function()
		collapsed = not collapsed
		body.Visible = not collapsed
		collapseBtn.Text = collapsed and "+" or "-"
		frame.Size = collapsed and UDim2.fromOffset(196, collapsedHeight) or UDim2.fromOffset(196, expandedHeight)
	end)

	gui.AncestryChanged:Connect(function(_, parent)
		if not parent then
			hotkeyConn:Disconnect()
			task.defer(function()
				uiRoot = resolveUiRoot()
				mountMiniGui()
			end)
		end
	end)
end

UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed then
		return
	end
	if input.KeyCode == Config.GunPickupKey then
		task.spawn(function()
			tryGrabDroppedGun()
		end)
	end
end)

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

	syncLocalInvisibility()
	syncLocalNoclip()

	local activeRole = resolveActiveAimRole()
	updateFovCircle(activeRole)
end)

local aimBindName = "RebaseMm2AimPostCam"
pcall(function()
	RunService:UnbindFromRenderStep(aimBindName)
end)
RunService:BindToRenderStep(aimBindName, Enum.RenderPriority.Camera.Value + 1, function()
	if not Config.AimEnabled then
		return
	end
	local rmbOk = (not Config.AimRequireRmb) or UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
	if not rmbOk then
		return
	end
	local activeRole = resolveActiveAimRole()
	if not activeRole then
		return
	end
	local cam = ensureCamera()
	if not cam then
		return
	end
	local targetPos = findBestAimPoint(activeRole)
	if targetPos then
		applyAimToCamera(cam, targetPos)
	end
end)