--=== MM2 Minimal Menu (Mobile) ===--
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local VIM = game:GetService("VirtualInputManager")
local WS = game:GetService("Workspace")
local lp = Players.LocalPlayer
local cam = WS.CurrentCamera
local IS_MOBILE = UIS.TouchEnabled and not UIS.MouseEnabled

local CFG = {
    ESP = true, Aimbot = true, AutoShoot = true, AutoGun = true,
    FOV = 240, HeadOffset = 0.35,
}

--=== РОЛИ ===--
local function hasTool(plr, name)
    local function scan(p)
        if not p then return false end
        for _, v in ipairs(p:GetChildren()) do
            if v:IsA("Tool") and string.find(string.lower(v.Name), name, 1, true) then
                return true
            end
        end
        return false
    end
    return scan(plr:FindFirstChild("Backpack")) or scan(plr.Character)
end

local function getRole(plr)
    local char = plr.Character
    if not char then return "?" end
    if hasTool(plr, "knife") then return "MURDERER" end
    if hasTool(plr, "gun") or hasTool(plr, "revolver") then return "SHERIFF" end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum and hum.Health <= 0 then return "DEAD" end
    return "Innocent"
end

local COL = {
    MURDERER = Color3.fromRGB(255, 70, 70),
    SHERIFF  = Color3.fromRGB(70, 150, 255),
    Innocent = Color3.fromRGB(120, 255, 130),
    DEAD     = Color3.fromRGB(145, 145, 145),
    ["?"]    = Color3.fromRGB(200, 200, 200),
}

--=== МЕНЮ (минимализм) ===--
local par = lp:WaitForChild("PlayerGui")
pcall(function() if gethui then par = gethui() end end)

local gui = Instance.new("ScreenGui")
gui.Name, gui.ResetOnSpawn, gui.IgnoreGuiInset = "MM2Menu", false, true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.DisplayOrder = 999
gui.Parent = par

local BG     = Color3.fromRGB(18, 18, 22)
local ACCENT = Color3.fromRGB(90, 200, 255)
local OFF    = Color3.fromRGB(70, 70, 78)
local FONT   = Enum.Font.Gotham

-- кнопка "≡"
local btn = Instance.new("TextButton")
btn.Size, btn.Position = UDim2.fromOffset(46, 46), UDim2.new(0, 16, 0, 60)
btn.BackgroundColor3, btn.BackgroundTransparency = BG, 0.15
btn.Text, btn.TextColor3, btn.TextSize, btn.Font = "≡", Color3.new(1, 1, 1), 22, FONT
btn.AutoButtonColor, btn.Parent = false, gui
local bc = Instance.new("UICorner"); bc.CornerRadius = UDim.new(1, 0); bc.Parent = btn

-- панель
local panel = Instance.new("Frame")
panel.Size = UDim2.fromOffset(212, 0)
panel.Position = UDim2.new(0, 16, 0, 114)
panel.BackgroundColor3, panel.BackgroundTransparency = BG, 0.08
panel.AutomaticSize = Enum.AutomaticSize.Y
panel.Visible = false
panel.Parent = gui
local pc = Instance.new("UICorner"); pc.CornerRadius = UDim.new(0, 16); pc.Parent = panel

local pad = Instance.new("UIPadding")
pad.PaddingTop, pad.PaddingBottom = UDim.new(0, 10), UDim.new(0, 10)
pad.PaddingLeft, pad.PaddingRight = UDim.new(0, 12), UDim.new(0, 12)
pad.Parent = panel

local list = Instance.new("UIListLayout")
list.SortOrder, list.Padding = Enum.SortOrder.LayoutOrder, UDim.new(0, 3)
list.Parent = panel

local title = Instance.new("TextLabel")
title.Size, title.LayoutOrder = UDim2.new(1, 0, 0, 22), 0
title.BackgroundTransparency, title.Text = 1, "MM2"
title.Font, title.TextSize, title.TextColor3 = FONT, 14, Color3.fromRGB(150, 150, 160)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = panel

local rows = {}
local function makeToggle(text, key, order)
    aiming = true
    aimBtn.BackgroundColor3 = ACCENT
end)
aimBtn.InputEnded:Connect(function()
    aiming = false
    aimBtn.BackgroundColor3 = BG
end)

-- открыть/закрыть + перетаскивание панели
btn.MouseButton1Click:Connect(function() panel.Visible = not panel.Visible end)

local pdrag, poff = false, nil
title.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
        pdrag = true
        poff = Vector2.new(i.Position.X, i.Position.Y) - panel.AbsolutePosition
    end
end)
UIS.InputChanged:Connect(function(i)
    if pdrag and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
        panel.Position = UDim2.fromOffset(i.Position.X - poff.X, i.Position.Y - poff.Y)
    end
end)
UIS.InputEnded:Connect(function()
    pdrag = false
end)

refresh()

--=== ESP ===--
local okDraw = pcall(function() return Drawing end) and Drawing ~= nil
local espObjs, hlCache = {}, {}
local guiFallback

local function makeLabel()
    if okDraw then
        local t = Drawing.new("Text")
        t.Size, t.Center, t.Outline, t.OutlineColor, t.Visible = 15, true, true, Color3.new(0,0,0), false
        return t
    end
    if not guiFallback then
        guiFallback = Instance.new("ScreenGui")
        guiFallback.Name, guiFallback.ResetOnSpawn = "MM2_ESP", false
        guiFallback.IgnoreGuiInset, guiFallback.Parent = true, par
    end
    local l = Instance.new("TextLabel")
    l.Size, l.AnchorPoint = Vector2.new(240, 30), Vector2.new(0.5, 0.5)
    l.BackgroundTransparency, l.TextStrokeTransparency = 1, 0
    l.Font, l.TextSize, l.Visible, l.Parent = FONT, 15, false, guiFallback
    return l
end

local function updateHL(char, color)
    local h = hlCache[char]
    if not h or not h.Parent then
        h = Instance.new("Highlight")
        h.Name, h.DepthMode = "MM2_Walls", Enum.HighlightDepthMode.AlwaysOnTop
        h.FillTransparency, h.OutlineTransparency = 0.55, 0
        h.Adornee, h.Parent = char, char
        hlCache[char] = h
    end
    h.Enabled, h.FillColor, h.OutlineColor = true, color, color
end

local function equipGun()
    local char = lp.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then return end
    local bp = lp:FindFirstChild("Backpack")
    for _, t in ipairs((bp and bp:GetChildren()) or {}) do
        if t:IsA("Tool") and string.find(string.lower(t.Name), "gun") then
            hum:EquipTool(t); break
        end
    end
end

--=== ЦИКЛ ===--
local lastShot = 0
RunService.RenderStepped:Connect(function()
    pcall(function()
        cam = WS.CurrentCamera
        local myChar = lp.Character
        local best, aimScr, aimWorld = CFG.FOV, nil, nil
        local mousePos = UIS:GetMouseLocation()

        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= lp then
                local char = plr.Character
                local head = char and char:FindFirstChild("Head")
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local label = espObjs[plr]
                if not label then label = makeLabel(); espObjs[plr] = label end

                if char and head and hum and hum.Health > 0 then
                    local role = getRole(plr)
                    local color = COL[role] or COL["?"]

                    if role == "MURDERER" then
                        local row = Instance.new("TextButton")
    row.Size, row.LayoutOrder = UDim2.new(1, 0, 0, 32), order
    row.BackgroundTransparency, row.Text, row.AutoButtonColor = 1, "", false
    row.Parent = panel

    local lbl = Instance.new("TextLabel")
    lbl.Size, lbl.Position = UDim2.new(1, -22, 1, 0), UDim2.new(0, 0, 0, 0)
    lbl.BackgroundTransparency, lbl.Text = 1, text
    lbl.Font, lbl.TextSize, lbl.TextColor3 = FONT, 14, Color3.fromRGB(235, 235, 240)
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Parent = row

    local dot = Instance.new("Frame")
    dot.Size, dot.Position, dot.AnchorPoint = UDim2.fromOffset(12, 12), UDim2.new(1, 0, 0.5, 0), Vector2.new(1, 0.5)
    dot.Parent = row
    local dc = Instance.new("UICorner"); dc.CornerRadius = UDim.new(1, 0); dc.Parent = dot

    rows[key] = dot
    row.InputBegan:Connect(function() CFG[key] = not CFG[key]; row:SetBackgroundTransparency1() end)
    return row
end
-- (метод-заглушка ниже заменён на реальное обновление)
function rows:SetBackgroundTransparency1() end

local function refresh()
    for key, dot in pairs(rows) do
        if typeof(dot) == "Instance" then
            dot.BackgroundColor3 = CFG[key] and ACCENT or OFF
        end
    end
end

makeToggle("ESP / сквозь стены", "ESP", 1)
makeToggle("Aimbot", "Aimbot", 2)
makeToggle("Авто-выстрел", "AutoShoot", 3)
makeToggle("Сам достаёт револьвер", "AutoGun", 4)

-- ползунок FOV
local sBox = Instance.new("Frame")
sBox.Size, sBox.LayoutOrder, sBox.BackgroundTransparency = UDim2.new(1, 0, 0, 46), 5, 1
sBox.Parent = panel

local sLbl = Instance.new("TextLabel")
sLbl.Size, sLbl.BackgroundTransparency = UDim2.new(1, 0, 0, 18), 1
sLbl.Text, sLbl.Font, sLbl.TextSize = "FOV 240", FONT, 13
sLbl.TextColor3, sLbl.TextXAlignment = Color3.fromRGB(200, 200, 210), Enum.TextXAlignment.Left
sLbl.Parent = sBox

local bar = Instance.new("Frame")
bar.Size, bar.Position = UDim2.new(1, 0, 0, 6), UDim2.new(0, 0, 0, 28)
bar.BackgroundColor3, bar.BorderSizePixel = OFF, 0
bar.Parent = sBox
local brc = Instance.new("UICorner"); brc.CornerRadius = UDim.new(1, 0); brc.Parent = bar

local knob = Instance.new("Frame")
knob.Size, knob.AnchorPoint, knob.BackgroundColor3 = UDim2.fromOffset(14, 14), Vector2.new(0.5, 0.5), ACCENT
knob.Position = UDim2.new(0, 0, 0.5, 0)
knob.Parent = bar
local krc = Instance.new("UICorner"); krc.CornerRadius = UDim.new(1, 0); krc.Parent = knob

local function setFov(x)
    local t = math.clamp((x - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
    CFG.FOV = math.floor(120 + t * 380)
    knob.Position = UDim2.new(t, 0, 0.5, 0)
    sLbl.Text = "FOV " .. CFG.FOV
end

local sDrag = false
bar.InputBegan:Connect(function(i) sDrag = true; setFov(i.Position.X) end)
UIS.InputChanged:Connect(function(i)
    if sDrag and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
        setFov(i.Position.X)
    end
end)
UIS.InputEnded:Connect(function() sDrag = false end)

-- кнопка AIM
local aimBtn = Instance.new("TextButton")
aimBtn.Size, aimBtn.Position = UDim2.fromOffset(72, 72), UDim2.new(1, -96, 1, -150)
aimBtn.BackgroundColor3, aimBtn.BackgroundTransparency = BG, 0.12
aimBtn.Text, aimBtn.TextColor3, aimBtn.TextSize, aimBtn.Font = "AIM", Color3.new(1, 1, 1), 15, FONT
aimBtn.AutoButtonColor, aimBtn.Parent = false, gui
local arc = Instance.new("UICorner"); arc.CornerRadius = UDim.new(1, 0); arc.Parent = aimBtn

local aiming = false
aimBtn.InputBegan:Connect(function()
                        local wp = head.Position + Vector3.new(0, CFG.HeadOffset, 0)
                        local scr, on = cam:WorldToViewportPoint(wp)
                        if on then
                            local d = (scr - mousePos).Magnitude
                            if d < best then best, aimScr, aimWorld = d, scr, wp end
                        end
                    end

                    if CFG.ESP then
                        updateHL(char, color)
                        local pos, on = cam:WorldToViewportPoint(head.Position + Vector3.new(0, 1.4, 0))
                        local text = plr.Name .. " | " .. role
                        if okDraw then
                            label.Visible = on
                            if on then label.Text, label.Color, label.Position = text, color, Vector2.new(pos.X, pos.Y) end
                        else
                            label.Visible = on
                            if on then label.Text, label.TextColor3, label.Position = text, color, Vector2.new(pos.X, pos.Y) end
                        end
                    else
                        label.Visible = false
                        if hlCache[char] then hlCache[char].Enabled = false end
                    end
                else
                    label.Visible = false
                    if hlCache[char] then hlCache[char].Enabled = false end
                end
            end
        end

        -- аим
        local wantAim = aiming or UIS:IsKeyDown(Enum.KeyCode.E)
        if CFG.Aimbot and wantAim and aimScr and myChar then
            if CFG.AutoGun and not myChar:FindFirstChildOfClass("Tool") then equipGun() end

            if IS_MOBILE then
                cam.CFrame = CFrame.new(cam.CFrame.Position, aimWorld)
            elseif VIM then
                VIM:SendMouseMoveEvent(aimScr.X, aimScr.Y, game)
            end

            local gun = myChar:FindFirstChildOfClass("Tool")
            if CFG.AutoShoot and gun and tick() - lastShot > 0.25 then
                lastShot = tick()
                local x, y = aimScr.X, aimScr.Y
                task.spawn(function()
                    VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
                    task.wait(0.03)
                    VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
                end)
            end
        end
    end)
end)