local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local VirtualUser = game:GetService("VirtualUser")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local Camera = Workspace.CurrentCamera

local Events = ReplicatedStorage:WaitForChild("Events")
local EventCore = Events:WaitForChild("EventCore")
local BankEvent = Events:WaitForChild("Bank")

-------------------------------------------------------------------------
-- CONFIG & SETTINGS (GLOBAL)
-------------------------------------------------------------------------
local Config = {
    AutoFarm = false,
    Noclip = false,
    TweenSpeed = 50,
    UndergroundOffset = 0,
    DesiredJob = "Deliver the crate",
    ForbiddenJob = "Clean the floors",

    -- BANK
    BankThreshold = 100000,         -- nếu tiền trong người > số này thì đi gửi bank
    BankDepositAmount = "100000",   -- số tiền gửi mỗi lần
    BankCFrame = CFrame.new(
        -1774.307, 4.250, -1445.856,
        -0.999698, 0.000000, -0.024557,
         0.000000, 1.000000,  0.000000,
         0.024557, 0.000000, -0.999698
    ),

    DepositCooldown = 2,
    RespawnWait = 2
}

-------------------------------------------------------------------------
-- STATE
-------------------------------------------------------------------------
local currentTween = nil
local tmpNoclipConnection = nil
local cachedTarget = nil
local lastScanTime = 0
local cachedCashLabel = nil

local isBanking = false
local isRecoveringDeath = false
local lastDepositTick = 0

-------------------------------------------------------------------------
-- MENU UI
-------------------------------------------------------------------------
local function LoadUI()
    local Rayfield = loadstring(game:HttpGet('https://sirius.menu/rayfield'))()

    local Window = Rayfield:CreateWindow({
       Name = "🔥 Auto Delivery Hub 🔥",
       LoadingTitle = "Asura Hub by AI",
       LoadingSubtitle = "by Antigravity",
       Theme = "Default",

       DisableRayfieldPrompts = false,
       DisableBuildWarnings = false,

       ConfigurationSaving = {
          Enabled = true,
          FolderName = "DeliveryAuto",
          FileName = "BigHub"
       },
       KeySystem = false
    })

    local MainTab = Window:CreateTab("Auto Farm", 4483362458)

    MainTab:CreateToggle({
       Name = "Bật Auto Giao Hàng",
       CurrentValue = false,
       Flag = "ToggleAutoFarm",
       Callback = function(Value)
            Config.AutoFarm = Value
       end,
    })

    MainTab:CreateSlider({
       Name = "Tốc độ di chuyển (Tween Speed)",
       Range = {20, 200},
       Increment = 1,
       Suffix = " Speed",
       CurrentValue = 50,
       Flag = "SliderTweenSpeed",
       Callback = function(Value)
           Config.TweenSpeed = Value
       end,
    })

    MainTab:CreateSlider({
       Name = "Khoảng cách độn thổ (Trục Y)",
       Range = {-50, 10},
       Increment = 1,
       Suffix = " Độ cao",
       CurrentValue = 0,
       Flag = "SliderUnderground",
       Callback = function(Value)
           Config.UndergroundOffset = Value
       end,
    })

    local MiscTab = Window:CreateTab("Tính năng", 4483362458)

    MiscTab:CreateToggle({
       Name = "Bật Xuyên Tường (Noclip Vĩnh viễn)",
       CurrentValue = false,
       Flag = "ToggleNoclip",
       Callback = function(Value)
            Config.Noclip = Value
       end,
    })

    Rayfield:LoadConfiguration()
end

-------------------------------------------------------------------------
-- BASIC HELPERS
-------------------------------------------------------------------------
local function getCharacter()
    return LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
end

local function getHumanoid()
    local char = getCharacter()
    return char and char:FindFirstChildOfClass("Humanoid")
end

local function getHRP()
    local char = getCharacter()
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function isAlive()
    local hum = getHumanoid()
    return hum and hum.Health > 0
end

local function teleportToCFrame(cf)
    local hrp = getHRP()
    if not hrp or not cf then return false end
    hrp.CFrame = cf
    return true
end

local function stopCurrentTween()
    if currentTween then
        pcall(function()
            currentTween:Cancel()
        end)
        currentTween = nil
    end
end

-------------------------------------------------------------------------
-- ANTI AFK
-------------------------------------------------------------------------
LocalPlayer.Idled:Connect(function()
    pcall(function()
        VirtualUser:Button2Down(Vector2.new(0, 0), Camera.CFrame)
        task.wait(1)
        VirtualUser:Button2Up(Vector2.new(0, 0), Camera.CFrame)
    end)
end)

-------------------------------------------------------------------------
-- NOCLIP
-------------------------------------------------------------------------
RunService.Stepped:Connect(function()
    if Config.Noclip then
        local character = LocalPlayer.Character
        if character then
            for _, part in pairs(character:GetDescendants()) do
                if part:IsA("BasePart") and part.CanCollide then
                    part.CanCollide = false
                end
            end
        end
    end
end)

local function enableTmpNoclip(state)
    if Config.Noclip then return end

    if state then
        if not tmpNoclipConnection then
            tmpNoclipConnection = RunService.Stepped:Connect(function()
                local character = LocalPlayer.Character
                if character then
                    for _, part in pairs(character:GetDescendants()) do
                        if part:IsA("BasePart") and part.CanCollide then
                            part.CanCollide = false
                        end
                    end
                end
            end)
        end
    else
        if tmpNoclipConnection then
            tmpNoclipConnection:Disconnect()
            tmpNoclipConnection = nil
        end
    end
end

-------------------------------------------------------------------------
-- MONEY SCAN
-------------------------------------------------------------------------
local function parseMoney(text)
    local cleaned = tostring(text or ""):gsub("[^%d%-]", "")
    return tonumber(cleaned) or 0
end

local function isMoneyText(text)
    text = tostring(text or "")
    return text:find("¥") ~= nil and parseMoney(text) >= 0
end

local function findBestCashLabel()
    if not Camera then
        Camera = Workspace.CurrentCamera
    end
    if not Camera then return nil end

    local viewport = Camera.ViewportSize
    local bestObj = nil
    local bestScore = math.huge

    for _, obj in ipairs(PlayerGui:GetDescendants()) do
        if (obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox")) and obj.Visible then
            local txt = tostring(obj.Text or "")
            if isMoneyText(txt) and obj.AbsoluteSize.X > 0 and obj.AbsoluteSize.Y > 0 then
                local cy = obj.AbsolutePosition.Y + obj.AbsoluteSize.Y / 2
                local score = cy

                if cy > viewport.Y * 0.35 then
                    score = score + 5000
                end

                local area = obj.AbsoluteSize.X * obj.AbsoluteSize.Y
                score = score + math.min(area / 50, 500)

                if score < bestScore then
                    bestScore = score
                    bestObj = obj
                end
            end
        end
    end

    return bestObj
end

local function getCashAmount()
    if not cachedCashLabel
        or not cachedCashLabel.Parent
        or not cachedCashLabel.Visible
        or not isMoneyText(cachedCashLabel.Text) then
        cachedCashLabel = findBestCashLabel()
    end

    if cachedCashLabel then
        return parseMoney(cachedCashLabel.Text)
    end

    return 0
end

-------------------------------------------------------------------------
-- JOB HELPERS
-------------------------------------------------------------------------
local function takeJob()
    print("Taking a new job...")
    EventCore:FireServer("Job")
end

local function cancelJob()
    print("Cancelling current job...")
    EventCore:FireServer("CancelJob")
end

local function getCurrentJobText()
    local foundJob = nil
    for _, v in pairs(PlayerGui:GetDescendants()) do
        if v:IsA("TextLabel") or v:IsA("TextBox") then
            pcall(function()
                local text = v.Text:lower()
                if text:find(Config.DesiredJob:lower()) then
                    foundJob = Config.DesiredJob
                elseif text:find(Config.ForbiddenJob:lower()) then
                    foundJob = Config.ForbiddenJob
                end
            end)
            if foundJob then break end
        end
    end
    return foundJob
end

-------------------------------------------------------------------------
-- TARGET SCAN
-------------------------------------------------------------------------
local function isPlayerCharacter(instance)
    if not instance then return false end

    local current = instance
    local characterModel = nil
    for _ = 1, 5 do
        if not current then break end
        if current:IsA("Model") and current:FindFirstChild("Humanoid") then
            characterModel = current
            break
        end
        current = current.Parent
    end

    if not characterModel and (instance:IsA("GuiBase3d") or instance:IsA("SelectionBox")) and instance.Adornee then
        return isPlayerCharacter(instance.Adornee)
    end

    if characterModel then
        if Players:GetPlayerFromCharacter(characterModel) then
            return true
        end
    end

    return false
end

local function getTargetPosition()
    if cachedTarget and tick() - lastScanTime < 5 then
        if typeof(cachedTarget) == "Instance" and cachedTarget.Parent then
            if cachedTarget:IsA("BasePart") then return cachedTarget.Position end
            if cachedTarget:IsA("Attachment") then return cachedTarget.WorldPosition end
            if cachedTarget:IsA("Model") and cachedTarget.PrimaryPart then return cachedTarget.PrimaryPart.Position end
        else
            cachedTarget = nil
        end
    end

    local potentialTargets = {}
    local maxScore = -100
    local bestTargetNode = nil

    local function scanElement(v)
        if isPlayerCharacter(v) then return end

        local isObjectiveName = false
        local n = v.Name:lower()
        if n:find("crate") or n:find("job") or n:find("deliver") or n:find("drop") or n:find("pickup") or n:find("clean") or n:find("dirt") or n:find("marker") then
            isObjectiveName = true
        end

        local added = false
        if v:IsA("BasePart") then
            if isObjectiveName then
                table.insert(potentialTargets, {node = v, pos = v.Position, score = 100})
                added = true
            elseif v.Material == Enum.Material.Neon and v.Color.R > 0.8 and v.Color.G < 0.4 and v.Color.B < 0.4 then
                table.insert(potentialTargets, {node = v, pos = v.Position, score = 5})
                added = true
            end
        end

        if not added and v:IsA("BillboardGui") and v.Enabled then
            if v.Name == "Health" or v.Name == "Nametag" then return end

            local isObjective = false
            local icon = v:FindFirstChildOfClass("ImageLabel") or v:FindFirstChildOfClass("Frame")
            if icon then
                local imgId = tostring(icon:IsA("ImageLabel") and icon.Image or "")
                if imgId:find("13454805423") or imgId:find("13581400407") then
                    isObjective = true
                else
                    local color = icon:IsA("ImageLabel") and icon.ImageColor3 or icon.BackgroundColor3
                    if color.R > 0.6 and color.G < 0.4 and color.B < 0.4 then
                        isObjective = true
                    end
                end
            end

            if isObjective or isObjectiveName then
                local node = v.Adornee or v.Parent
                local pos = nil
                if node then
                    if node:IsA("BasePart") then pos = node.Position end
                    if node:IsA("Attachment") then pos = node.WorldPosition end
                    if node:IsA("Model") and node.PrimaryPart then pos = node.PrimaryPart.Position end
                end

                if pos then
                    local matchScore = isObjective and 500 or (isObjectiveName and 80 or 10)
                    table.insert(potentialTargets, {node = node, pos = pos, score = matchScore})
                    added = true
                end
            end
        end

        if not added and (v:IsA("Highlight") or v:IsA("Beam") or v:IsA("ImageHandleAdornment") or v:IsA("ParticleEmitter")) then
            if isObjectiveName or (v:IsA("Highlight") and v.FillColor.R > 0.8 and v.FillColor.G < 0.4) then
                local parent = v.Parent
                if parent and parent:IsA("BasePart") then
                    table.insert(potentialTargets, {node = parent, pos = parent.Position, score = isObjectiveName and 80 or 8})
                end
            end
        end
    end

    for _, v in pairs(Workspace:GetDescendants()) do
        scanElement(v)
    end
    for _, v in pairs(PlayerGui:GetDescendants()) do
        scanElement(v)
    end

    local hrp = getHRP()
    for _, item in ipairs(potentialTargets) do
        local distScore = hrp and (1 / ((hrp.Position - item.pos).Magnitude + 1)) * 5 or 0
        local finalScore = item.score + distScore

        if finalScore > maxScore then
            maxScore = finalScore
            bestTargetNode = item.node
        end
    end

    if bestTargetNode then
        cachedTarget = bestTargetNode
        lastScanTime = tick()

        if cachedTarget:IsA("BasePart") then return cachedTarget.Position end
        if cachedTarget:IsA("Attachment") then return cachedTarget.WorldPosition end
        if cachedTarget:IsA("Model") and cachedTarget.PrimaryPart then return cachedTarget.PrimaryPart.Position end
    else
        cachedTarget = nil
    end

    return nil
end

-------------------------------------------------------------------------
-- MOVEMENT
-------------------------------------------------------------------------
local function tweenTo(targetPos)
    local character = LocalPlayer.Character
    if not character or not character:FindFirstChild("HumanoidRootPart") then return end

    local hrp = character.HumanoidRootPart
    local distance = (hrp.Position - targetPos).Magnitude
    if distance < 6 then return end

    local duration = distance / Config.TweenSpeed
    local tweenInfo = TweenInfo.new(duration, Enum.EasingStyle.Linear)

    stopCurrentTween()
    enableTmpNoclip(true)

    local bv = Instance.new("BodyVelocity")
    bv.Velocity = Vector3.new(0, 0, 0)
    bv.MaxForce = Vector3.new(9e9, 9e9, 9e9)
    bv.Parent = hrp

    local finalCFrame = CFrame.new(targetPos + Vector3.new(0, Config.UndergroundOffset, 0))
    currentTween = TweenService:Create(hrp, tweenInfo, {CFrame = finalCFrame})

    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if humanoid then
        humanoid.PlatformStand = true
    end

    currentTween:Play()
    currentTween.Completed:Wait()

    enableTmpNoclip(false)
    if bv then
        bv:Destroy()
    end

    if humanoid then
        humanoid.PlatformStand = false
    end

    currentTween = nil
end

-------------------------------------------------------------------------
-- BANK LOGIC
-------------------------------------------------------------------------
local function doBankDeposit()
    if isBanking then return end

    if tick() - lastDepositTick < Config.DepositCooldown then
        return
    end

    isBanking = true
    print("[BANK] Cash vượt ngưỡng, bắt đầu đi gửi.")

    stopCurrentTween()

    pcall(function()
        cancelJob()
    end)

    task.wait(0.5)

    local ok = teleportToCFrame(Config.BankCFrame)
    if ok then
        task.wait(0.8)

        pcall(function()
            BankEvent:FireServer("Deposit", Config.BankDepositAmount)
        end)

        print("[BANK] Đã gửi " .. tostring(Config.BankDepositAmount) .. " vào bank.")
        lastDepositTick = tick()
        task.wait(1.2)
    else
        warn("[BANK] Không teleport được tới bank.")
    end

    isBanking = false
end

-------------------------------------------------------------------------
-- DEATH / RESPAWN LOGIC
-------------------------------------------------------------------------
local function handleDeathRecovery()
    if isRecoveringDeath then return end
    isRecoveringDeath = true

    print("[DEATH] Phát hiện chết, chờ respawn...")

    stopCurrentTween()

    repeat
        task.wait(0.5)
    until LocalPlayer.Character and getHumanoid() and getHRP() and isAlive()

    task.wait(Config.RespawnWait)

    print("[DEATH] Respawn xong, TP bank...")
    teleportToCFrame(Config.BankCFrame)
    task.wait(1)

    -- giữ AutoFarm tiếp tục chạy
    Config.AutoFarm = true

    isRecoveringDeath = false
end

local function bindCharacter(character)
    local humanoid = character:WaitForChild("Humanoid", 10)
    character:WaitForChild("HumanoidRootPart", 10)
    cachedCashLabel = nil

    if humanoid then
        humanoid.Died:Connect(function()
            task.spawn(handleDeathRecovery)
        end)

        humanoid:GetPropertyChangedSignal("Health"):Connect(function()
            if humanoid.Health <= 0 then
                task.spawn(handleDeathRecovery)
            end
        end)
    end
end

if LocalPlayer.Character then
    task.spawn(function()
        bindCharacter(LocalPlayer.Character)
    end)
end

LocalPlayer.CharacterAdded:Connect(function(character)
    task.spawn(function()
        bindCharacter(character)
    end)
end)

-------------------------------------------------------------------------
-- START SYSTEM
-------------------------------------------------------------------------
pcall(LoadUI)

task.spawn(function()
    while true do
        if Config.AutoFarm then
            if isRecoveringDeath then
                task.wait(1)

            elseif not isAlive() then
                handleDeathRecovery()
                task.wait(1)

            else
                local cash = getCashAmount()

                if cash > Config.BankThreshold and not isBanking then
                    doBankDeposit()

                elseif not isBanking then
                    local currentJob = getCurrentJobText()

                    if currentJob == Config.DesiredJob then
                        local targetPos = getTargetPosition()
                        if targetPos then
                            tweenTo(targetPos)
                            task.wait(1)
                        else
                            task.wait(0.5)
                        end

                    elseif currentJob == Config.ForbiddenJob then
                        print("Received unwanted job: " .. Config.ForbiddenJob .. ". Rerolling...")
                        cancelJob()
                        task.wait(1)
                        takeJob()

                    else
                        print("No active job detected. Taking a job...")
                        takeJob()
                    end
                end
            end
        end

        task.wait(1)
    end
end)
