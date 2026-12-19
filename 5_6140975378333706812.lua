--[[
    DiCi Hub - Blox Fruits Fruit Sniper / Auto Collect / Auto Store / Auto Hop
    Môi trường: Luau chạy trên Executor (syn.request / http_request / request, getgenv, firetouchinterest, TeleportService)
    Lưu ý kỹ thuật:
      - Remote/Event của Blox Fruits có thể đổi tên/đường dẫn sau bản cập nhật -> phần StoreFruit có hàm dò an toàn
        (CommF_ / Remotes / ReplicatedStorage) + cơ chế fallback nếu kho đầy hoặc không tìm thấy remote.
      - Khi test trên Executor, nên gắn vào auto-execute nếu bật Auto Server Hop.
]]

if not game:IsLoaded() then
    game.Loaded:Wait()
end

-- ============================================================================
-- SECTION 1: SERVICES & EXECUTOR WRAPPERS
-- ============================================================================
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
    LocalPlayer = Players.LocalPlayer
end

local function getHttpRequest()
    local candidates = {
        (syn and syn.request),
        http_request,
        request,
        (fluxus and fluxus.request),
        (krnl and krnl.request),
    }
    for _, fn in ipairs(candidates) do
        if type(fn) == "function" then
            return fn
        end
    end
    return nil
end

local HttpRequest = getHttpRequest()

local function safeFireTouch(part0, part1)
    if type(firetouchinterest) ~= "function" then return false end
    if not part0 or not part1 then return false end
    local ok = pcall(function()
        firetouchinterest(part0, part1, 0)
        task.wait(0.05)
        firetouchinterest(part0, part1, 1)
    end)
    return ok
end

local function getUiParent()
    local ok, parent = pcall(function()
        if type(gethui) == "function" then
            return gethui()
        end
        return CoreGui
    end)
    if ok and parent then
        return parent
    end
    return LocalPlayer:WaitForChild("PlayerGui")
end

-- ============================================================================
-- SECTION 2: CONFIG & FILE CACHE (getgenv().DiCiHubConfig)
-- ============================================================================
local DEFAULT_CONFIG = {
    AutoMarine = true,
    AutoCollect = true,
    AutoStore = true,
    AutoServerHop = true,
    HopDelay = 12,          -- Giây chờ khi không có trái trước khi hop
    TweenSpeed = 260,       -- Studs/giây
    ToggleKey = "RightControl",
    Telegram = {
        Enabled = false,
        BotToken = "",
        ChatId = "",
    },
    VisitedJobs = {},
}

local CONFIG_FILE = "DiCiHub_Config.json"
local VISITED_FILE = "DiCiHub_VisitedJobs.json"

local function deepCopy(tbl)
    local copy = {}
    for k, v in pairs(tbl) do
        copy[k] = type(v) == "table" and deepCopy(v) or v
    end
    return copy
end

local function mergeConfig(base, incoming)
    local out = deepCopy(base)
    if type(incoming) ~= "table" then return out end
    for k, v in pairs(incoming) do
        if type(v) == "table" and type(out[k]) == "table" then
            out[k] = mergeConfig(out[k], v)
        else
            out[k] = v
        end
    end
    return out
end

local function loadConfig()
    local env = (type(getgenv) == "function" and getgenv()) or _G
    local cfg = mergeConfig(DEFAULT_CONFIG, env.DiCiHubConfig)

    if type(isfile) == "function" and type(readfile) == "function" then
        local ok, raw = pcall(function()
            if isfile(CONFIG_FILE) then
                return readfile(CONFIG_FILE)
            end
        end)
        if ok and type(raw) == "string" and #raw > 0 then
            local decOk, decoded = pcall(HttpService.JSONDecode, HttpService, raw)
            if decOk and type(decoded) == "table" then
                cfg = mergeConfig(cfg, decoded)
            end
        end
    end

    env.DiCiHubConfig = cfg
    return cfg
end

local Config = loadConfig()

local function saveConfig()
    local env = (type(getgenv) == "function" and getgenv()) or _G
    env.DiCiHubConfig = Config
    if type(writefile) == "function" then
        pcall(function()
            local payload = deepCopy(Config)
            payload.VisitedJobs = nil -- lưu riêng để file config gọn
            writefile(CONFIG_FILE, HttpService:JSONEncode(payload))
        end)
    end
end

local VisitedSet = {}
local function loadVisitedJobs()
    if type(Config.VisitedJobs) == "table" then
        for _, jid in ipairs(Config.VisitedJobs) do
            VisitedSet[tostring(jid)] = true
        end
    end
    if type(isfile) == "function" and type(readfile) == "function" then
        local ok, raw = pcall(function()
            if isfile(VISITED_FILE) then
                return readfile(VISITED_FILE)
            end
        end)
        if ok and type(raw) == "string" and #raw > 0 then
            local decOk, decoded = pcall(HttpService.JSONDecode, HttpService, raw)
            if decOk and type(decoded) == "table" then
                for _, jid in ipairs(decoded) do
                    VisitedSet[tostring(jid)] = true
                end
            end
        end
    end
    if game.JobId and game.JobId ~= "" then
        VisitedSet[tostring(game.JobId)] = true
    end
end

local function saveVisitedJobs()
    local list = {}
    for jid in pairs(VisitedSet) do
        table.insert(list, jid)
    end
    if #list > 250 then
        local trimmed = {}
        for i = #list - 249, #list do
            table.insert(trimmed, list[i])
        end
        list = trimmed
    end
    Config.VisitedJobs = list
    if type(writefile) == "function" then
        pcall(function()
            writefile(VISITED_FILE, HttpService:JSONEncode(list))
        end)
    end
end

loadVisitedJobs()

-- ============================================================================
-- SECTION 3: STATE & UI HOOKS
-- ============================================================================
local State = {
    Status = "Idle",
    Running = true,
    Busy = false,
    LastNoFruitAt = os.clock(),
    NotifiedKeys = {}, -- chống spam gửi trùng Telegram
}

local UiCallbacks = {
    OnStatus = nil,
    OnNotify = nil,
}

local function setStatus(text)
    State.Status = tostring(text)
    if type(UiCallbacks.OnStatus) == "function" then
        pcall(UiCallbacks.OnStatus, State.Status)
    end
end

-- ============================================================================
-- SECTION 4: TELEGRAM NOTIFIER
-- ============================================================================
local function shortJobId(jobId)
    local s = tostring(jobId or "")
    if #s <= 8 then return s end
    return string.sub(s, 1, 8) .. "…"
end

local function sendTelegramMessage(text)
    if not HttpRequest then
        return false, "Executor không hỗ trợ HttpRequest"
    end
    local token = tostring(Config.Telegram.BotToken or ""):gsub("%s+", "")
    local chatId = tostring(Config.Telegram.ChatId or ""):gsub("%s+", "")
    if token == "" or chatId == "" then
        return false, "Thiếu Bot Token hoặc Chat ID"
    end

    local url = string.format("https://api.telegram.org/bot%s/sendMessage", token)
    local ok, res = pcall(function()
        return HttpRequest({
            Url = url,
            Method = "POST",
            Headers = { ["Content-Type"] = "application/json" },
            Body = HttpService:JSONEncode({
                chat_id = chatId,
                text = text,
                disable_web_page_preview = true,
            }),
        })
    end)

    if not ok or type(res) ~= "table" then
        return false, "Lỗi gọi HTTP Telegram"
    end
    local code = tonumber(res.StatusCode or res.Status or 0) or 0
    if code >= 200 and code < 300 then
        return true, "OK"
    end
    return false, "HTTP " .. tostring(code)
end

local function notifyFruitTelegram(fruitName, stored, note)
    if not Config.Telegram.Enabled then return end

    local dedupKey = table.concat({
        tostring(game.JobId),
        tostring(fruitName),
        stored and "1" or "0",
    }, "|")

    local now = os.clock()
    if State.NotifiedKeys[dedupKey] and (now - State.NotifiedKeys[dedupKey]) < 120 then
        return
    end
    State.NotifiedKeys[dedupKey] = now

    local timeStr = os.date("%d/%m/%Y %H:%M:%S")
    local statusText = stored and "Đã lưu" or "Chưa lưu"
    local msg = table.concat({
        "🍎 [DiCi Hub] PHÁT HIỆN TRÁI ÁC QUỶ",
        "• Tên trái       : " .. tostring(fruitName),
        "• Người chơi     : " .. tostring(LocalPlayer.DisplayName) .. " (@" .. tostring(LocalPlayer.Name) .. ")",
        "• Trạng thái lưu : " .. statusText,
        "• Server ID      : " .. shortJobId(game.JobId),
        "• PlaceId        : " .. tostring(game.PlaceId),
        "• Thời gian      : " .. tostring(timeStr),
        "• Ghi chú        : " .. tostring(note or (stored and "Đã lưu qua remote" or "Không thể lưu")),
    }, "\n")

    task.spawn(function()
        local ok, err = sendTelegramMessage(msg)
        if type(UiCallbacks.OnNotify) == "function" then
            pcall(UiCallbacks.OnNotify, ok, ok and "Đã gửi Telegram" or ("Telegram lỗi: " .. tostring(err)))
        end
    end)
end

-- ============================================================================
-- SECTION 5: AUTO MARINE (TỰ ĐỘNG CHỌN PHE HẢI QUÂN)
-- ============================================================================
local function ensureMarineTeam()
    if not Config.AutoMarine then return end
    if LocalPlayer.Team and LocalPlayer.Team.Name == "Marines" then
        return
    end

    local remotes = ReplicatedStorage:FindFirstChild("Remotes")
    local commF = remotes and remotes:FindFirstChild("CommF_")
    if commF then
        pcall(function()
            commF:InvokeServer("SetTeam", "Marines")
        end)
    end

    -- Fallback qua GUI chọn phe nếu remote đổi tên
    pcall(function()
        local pg = LocalPlayer:FindFirstChild("PlayerGui")
        local mainMenu = pg and (pg:FindFirstChild("Main") or pg:FindFirstChild("ChooseTeam"))
        if mainMenu then
            for _, desc in ipairs(mainMenu:GetDescendants()) do
                if desc:IsA("TextButton") or desc:IsA("ImageButton") then
                    local txt = string.lower(tostring(desc.Text or desc.Name))
                    if string.find(txt, "marine") then
                        for _, conn in ipairs(getconnections and getconnections(desc.MouseButton1Click) or {}) do
                            conn:Fire()
                        end
                    end
                end
            end
        end
    end)
end

-- ============================================================================
-- SECTION 6: CHARACTER, NOCLIP & SMOOTH MOVEMENT
-- ============================================================================
local function getCharacterParts()
    local char = LocalPlayer.Character
    if not char then return nil, nil, nil end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hrp or not hum or hum.Health <= 0 then return nil, nil, nil end
    return char, hrp, hum
end

local NoclipConn = nil
local function setNoclip(enabled)
    if enabled then
        if NoclipConn then return end
        NoclipConn = RunService.Stepped:Connect(function()
            local char = LocalPlayer.Character
            if not char then return end
            for _, part in ipairs(char:GetDescendants()) do
                if part:IsA("BasePart") then
                    part.CanCollide = false
                end
            end
        end)
    else
        if NoclipConn then
            NoclipConn:Disconnect()
            NoclipConn = nil
        end
    end
end

local function tweenToPosition(targetPos, timeoutSec)
    local char, hrp, hum = getCharacterParts()
    if not hrp or not hum then return false end

    timeoutSec = timeoutSec or 25
    local distance = (targetPos - hrp.Position).Magnitude
    local speed = math.max(tonumber(Config.TweenSpeed) or 260, 60)
    local duration = math.clamp(distance / speed, 0.15, timeoutSec)

    setNoclip(true)

    -- Giữ nhân vật không rơi trong lúc tween
    local bv = Instance.new("BodyVelocity")
    bv.Name = "DiCiHub_Hold"
    bv.Velocity = Vector3.zero
    bv.MaxForce = Vector3.new(1e5, 1e5, 1e5)
    bv.Parent = hrp

    local tween = TweenService:Create(
        hrp,
        TweenInfo.new(duration, Enum.EasingStyle.Linear),
        { CFrame = CFrame.new(targetPos + Vector3.new(0, 2.5, 0)) }
    )

    local finished = false
    local completed = false
    local conn = tween.Completed:Connect(function(playbackState)
        completed = (playbackState == Enum.PlaybackState.Completed)
        finished = true
    end)

    tween:Play()

    local start = os.clock()
    while not finished do
        if not Config.AutoCollect or not State.Running then
            tween:Cancel()
            break
        end
        local _, curHrp, curHum = getCharacterParts()
        if not curHrp or not curHum then
            tween:Cancel()
            break
        end
        if (os.clock() - start) > timeoutSec then
            tween:Cancel()
            break
        end
        task.wait(0.1)
    end

    conn:Disconnect()
    pcall(function() bv:Destroy() end)
    setNoclip(false)

    local _, finalHrp = getCharacterParts()
    if not finalHrp then return false end
    return completed or ((finalHrp.Position - targetPos).Magnitude <= 14)
end

-- ============================================================================
-- SECTION 7: FRUIT SCANNER (CHỐNG NHẶT NHẦM)
-- ============================================================================
local IGNORED_NAMES = {
    ["combat"] = true,
    ["Melee"] = true,
    ["sword"] = true,
    ["gun"] = true,
    ["compass"] = true,
    ["quest"] = true,
    ["key"] = true,
}

local function isValidFruitName(name)
    if type(name) ~= "string" or name == "" then return false end
    local low = string.lower(name)
    if IGNORED_NAMES[low] then return false end
    if string.find(low, "fruit") then return true end
    -- Một số trái ở Blox Fruits có tên dạng "Dough-Dough", "Leopard-Leopard", "Magma-Magma"
    local knownFruits = {
        "rocket", "spin", "chop", "spring", "bomb", "smoke", "spike", "flame",
        "falcon", "ice", "sand", "dark", "diamond", "light", "rubber", "barrier",
        "ghost", "magma", "quake", "buddha", "love", "spider", "sound", "phoenix",
        "portal", "rumble", "pain", "blizzard", "gravity", "mammoth", "t-rex",
        "dough", "shadow", "venom", "control", "gas", "spirit", "leopard", "kitsune", "dragon", "yeti"
    }
    for _, k in ipairs(knownFruits) do
        if string.find(low, k, 1, true) then
            return true
        end
    end
    return false
end

local function findNearestFruit()
    local _, hrp = getCharacterParts()
    local origin = hrp and hrp.Position or Vector3.zero
    local best = nil
    local bestDist = math.huge

    for _, obj in ipairs(workspace:GetChildren()) do
        if obj:IsA("Tool") and isValidFruitName(obj.Name) then
            local handle = obj:FindFirstChild("Handle") or obj:FindFirstChildWhichIsA("BasePart")
            if handle then
                local dist = (handle.Position - origin).Magnitude
                if dist < bestDist then
                    bestDist = dist
                    best = { Object = obj, Handle = handle, Name = obj.Name, Position = handle.Position }
                end
            end
        elseif (obj:IsA("Model") or obj:IsA("Folder")) and isValidFruitName(obj.Name) then
            local handle = obj:FindFirstChild("Handle") or obj:FindFirstChildWhichIsA("BasePart", true)
            if handle and (obj:FindFirstChild("Handle") or obj:FindFirstChildWhichIsA("TouchTransmitter", true)) then
                local dist = (handle.Position - origin).Magnitude
                if dist < bestDist then
                    bestDist = dist
                    best = { Object = obj, Handle = handle, Name = obj.Name, Position = handle.Position }
                end
            end
        elseif obj:IsA("BasePart") and string.find(string.lower(obj.Name), "fruit") then
            if obj:FindFirstChildWhichIsA("TouchTransmitter") or obj:FindFirstChildOfClass("ClickDetector") then
                local dist = (obj.Position - origin).Magnitude
                if dist < bestDist then
                    bestDist = dist
                    best = { Object = obj, Handle = obj, Name = obj.Name, Position = obj.Position }
                end
            end
        end
    end

    return best
end

-- ============================================================================
-- SECTION 8: AUTO STORE FRUIT (DÒ REMOTE AN TOÀN + FALLBACK)
-- ============================================================================
local function findStoreRemote()
    local remotes = ReplicatedStorage:FindFirstChild("Remotes")
    if remotes then
        local commF = remotes:FindFirstChild("CommF_")
        if commF and commF:IsA("RemoteFunction") then
            return { Kind = "CommF", Remote = commF }
        end
        for _, d in ipairs(remotes:GetDescendants()) do
            local n = string.lower(d.Name)
            if (d:IsA("RemoteFunction") or d:IsA("RemoteEvent")) and (string.find(n, "store") or string.find(n, "fruit")) then
                return { Kind = d.ClassName, Remote = d }
            end
        end
    end
    return nil
end

local function normalizeFruitInternalName(toolName)
    -- Ví dụ "Rocket Fruit" -> "Rocket-Rocket" thường không cố định, giữ nguyên + thử biến thể
    local clean = tostring(toolName or ""):gsub("%s*Fruit%s*$", "")
    return clean
end

local function tryStoreFruit(tool)
    if not Config.AutoStore then
        return false, "Auto Store đang tắt"
    end
    if not tool or not tool.Parent then
        return false, "Không có Tool trái để lưu"
    end

    local storeInfo = findStoreRemote()
    if not storeInfo then
        return false, "Không tìm thấy Store Remote (cần kiểm tra CommF_)"
    end

    local candidates = {
        tool.Name,
        normalizeFruitInternalName(tool.Name),
    }

    local remote = storeInfo.Remote
    for _, fruitArg in ipairs(candidates) do
        if fruitArg ~= "" then
            local ok, res = pcall(function()
                if storeInfo.Kind == "CommF" then
                    return remote:InvokeServer("StoreFruit", fruitArg, tool)
                elseif remote:IsA("RemoteFunction") then
                    return remote:InvokeServer("StoreFruit", fruitArg)
                elseif remote:IsA("RemoteEvent") then
                    remote:FireServer("StoreFruit", fruitArg)
                    return true
                end
            end)
            task.wait(0.35)
            if not tool.Parent or (tool.Parent ~= LocalPlayer.Backpack and tool.Parent ~= LocalPlayer.Character) then
                return true, "Đã lưu qua remote (" .. tostring(remote.Name) .. ")"
            end
            if ok and res == true then
                return true, "Đã lưu qua remote"
            end
        end
    end

    return false, "Kho đầy hoặc remote đổi cấu trúc (giữ trong túi)"
end

local function collectAndStoreFruit(fruitEntry)
    State.Busy = true
    setStatus("Tweening -> " .. fruitEntry.Name)

    local reached = tweenToPosition(fruitEntry.Position, 25)
    if not reached then
        State.Busy = false
        return
    end

    -- Thử nhặt bằng TouchInterest / equip
    local char, hrp, hum = getCharacterParts()
    if hrp and fruitEntry.Handle and fruitEntry.Handle.Parent then
        local touch = fruitEntry.Handle:FindFirstChildWhichIsA("TouchTransmitter")
        if touch then
            safeFireTouch(hrp, fruitEntry.Handle)
        end
        local click = fruitEntry.Handle:FindFirstChildOfClass("ClickDetector") or (fruitEntry.Object and fruitEntry.Object:FindFirstChildOfClass("ClickDetector"))
        if click and type(fireclickdetector) == "function" then
            pcall(fireclickdetector, click)
        end
    end

    -- Chờ trái vào Backpack hoặc Character
    local pickedTool = nil
    local deadline = os.clock() + 4
    while os.clock() < deadline do
        local bp = LocalPlayer:FindFirstChild("Backpack")
        if bp then
            for _, t in ipairs(bp:GetChildren()) do
                if t:IsA("Tool") and isValidFruitName(t.Name) then
                    pickedTool = t
                    break
                end
            end
        end
        if not pickedTool and LocalPlayer.Character then
            for _, t in ipairs(LocalPlayer.Character:GetChildren()) do
                if t:IsA("Tool") and isValidFruitName(t.Name) then
                    pickedTool = t
                    break
                end
            end
        end
        if pickedTool then break end
        task.wait(0.2)
    end

    local fruitName = (pickedTool and pickedTool.Name) or fruitEntry.Name
    local stored = false
    local note = "Đã nhặt trái"

    if pickedTool then
        setStatus("Storing -> " .. fruitName)
        if hum and pickedTool.Parent == LocalPlayer:FindFirstChild("Backpack") then
            pcall(function() hum:EquipTool(pickedTool) end)
            task.wait(0.2)
        end
        stored, note = tryStoreFruit(pickedTool)
    else
        note = "Chưa xác nhận Tool vào túi (có thể bị người khác nhặt)"
    end

    notifyFruitTelegram(fruitName, stored, note)
    State.LastNoFruitAt = os.clock()
    State.Busy = false
end

-- ============================================================================
-- SECTION 9: AUTO SERVER HOP (TRÁNH TRÙNG JOBID)
-- ============================================================================
local function hopServer()
    if not Config.AutoServerHop or not HttpRequest then
        return
    end
    State.Busy = true
    setStatus("Hopping...")
    saveVisitedJobs()

    local placeId = game.PlaceId
    local cursor = ""
    local targetJobId = nil

    for _ = 1, 4 do
        local url = string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100%s",
            placeId,
            cursor ~= "" and ("&cursor=" .. HttpService:UrlEncode(cursor)) or ""
        )
        local ok, res = pcall(function()
            return HttpRequest({ Url = url, Method = "GET" })
        end)
        if not ok or type(res) ~= "table" or type(res.Body) ~= "string" then
            break
        end
        local decOk, data = pcall(HttpService.JSONDecode, HttpService, res.Body)
        if not decOk or type(data) ~= "table" or type(data.data) ~= "table" then
            break
        end

        for _, srv in ipairs(data.data) do
            local jid = tostring(srv.id or "")
            local playing = tonumber(srv.playing or 0) or 0
            local maxPlayers = tonumber(srv.maxPlayers or 0) or 0
            if jid ~= "" and jid ~= tostring(game.JobId) and not VisitedSet[jid] and playing < maxPlayers then
                targetJobId = jid
                break
            end
        end

        if targetJobId then break end
        cursor = tostring(data.nextPageCursor or "")
        if cursor == "" then break end
    end

    if targetJobId then
        VisitedSet[targetJobId] = true
        saveVisitedJobs()
        pcall(function()
            TeleportService:TeleportToPlaceInstance(placeId, targetJobId, LocalPlayer)
        end)
        task.wait(5)
    else
        -- Fallback nếu hết server mới trong cache
        pcall(function()
            TeleportService:Teleport(placeId, LocalPlayer)
        end)
        task.wait(5)
    end

    State.Busy = false
end

-- ============================================================================
-- SECTION 10: UI - "DiCi Hub" (PROFILE + VIEWPORT + TELEGRAM + TOGGLES)
-- ============================================================================
local function buildUi()
    local parent = getUiParent()
    local old = parent:FindFirstChild("DiCiHub_Gui")
    if old then old:Destroy() end

    local gui = Instance.new("ScreenGui")
    gui.Name = "DiCiHub_Gui"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = parent

    local main = Instance.new("Frame")
    main.Name = "MainFrame"
    main.Size = UDim2.fromOffset(390, 445)
    main.Position = UDim2.new(0.5, -195, 0.5, -222)
    main.BackgroundColor3 = Color3.fromRGB(18, 20, 26)
    main.BorderSizePixel = 0
    main.Active = true
    main.Draggable = true
    main.Parent = gui
    Instance.new("UICorner", main).CornerRadius = UDim.new(0, 10)

    local stroke = Instance.new("UIStroke", main)
    stroke.Color = Color3.fromRGB(58, 66, 86)
    stroke.Thickness = 1

    -- Topbar
    local top = Instance.new("Frame")
    top.Size = UDim2.new(1, 0, 0, 38)
    top.BackgroundColor3 = Color3.fromRGB(26, 30, 39)
    top.BorderSizePixel = 0
    top.Parent = main
    Instance.new("UICorner", top).CornerRadius = UDim.new(0, 10)

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -90, 1, 0)
    title.Position = UDim2.fromOffset(12, 0)
    title.BackgroundTransparency = 1
    title.Text = "DiCi Hub  •  Blox Fruits"
    title.TextColor3 = Color3.fromRGB(238, 242, 255)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 14
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = top

    local btnMin = Instance.new("TextButton")
    btnMin.Size = UDim2.fromOffset(30, 26)
    btnMin.Position = UDim2.new(1, -68, 0.5, -13)
    btnMin.BackgroundColor3 = Color3.fromRGB(45, 52, 68)
    btnMin.Text = "-"
    btnMin.TextColor3 = Color3.fromRGB(255, 255, 255)
    btnMin.Font = Enum.Font.GothamBold
    btnMin.TextSize = 16
    btnMin.Parent = top
    Instance.new("UICorner", btnMin).CornerRadius = UDim.new(0, 6)

    local btnClose = Instance.new("TextButton")
    btnClose.Size = UDim2.fromOffset(30, 26)
    btnClose.Position = UDim2.new(1, -34, 0.5, -13)
    btnClose.BackgroundColor3 = Color3.fromRGB(145, 48, 58)
    btnClose.Text = "X"
    btnClose.TextColor3 = Color3.fromRGB(255, 255, 255)
    btnClose.Font = Enum.Font.GothamBold
    btnClose.TextSize = 13
    btnClose.Parent = top
    Instance.new("UICorner", btnClose).CornerRadius = UDim.new(0, 6)

    -- Nút nổi mở lại khi ẩn
    local reopenBtn = Instance.new("TextButton")
    reopenBtn.Size = UDim2.fromOffset(105, 32)
    reopenBtn.Position = UDim2.fromOffset(16, 120)
    reopenBtn.BackgroundColor3 = Color3.fromRGB(28, 34, 46)
    reopenBtn.Text = "Mở DiCi Hub"
    reopenBtn.TextColor3 = Color3.fromRGB(238, 242, 255)
    reopenBtn.Font = Enum.Font.GothamBold
    reopenBtn.TextSize = 12
    reopenBtn.Visible = false
    reopenBtn.Parent = gui
    Instance.new("UICorner", reopenBtn).CornerRadius = UDim.new(0, 8)

    local body = Instance.new("ScrollingFrame")
    body.Size = UDim2.new(1, -16, 1, -48)
    body.Position = UDim2.fromOffset(8, 44)
    body.BackgroundTransparency = 1
    body.ScrollBarThickness = 4
    body.CanvasSize = UDim2.new(0, 0, 0, 560)
    body.Parent = main

    local layout = Instance.new("UIListLayout", body)
    layout.Padding = UDim.new(0, 8)
    layout.SortOrder = Enum.SortOrder.LayoutOrder

    -- Profile Card + ViewportFrame
    local profile = Instance.new("Frame")
    profile.Size = UDim2.new(1, -4, 0, 86)
    profile.BackgroundColor3 = Color3.fromRGB(25, 29, 38)
    profile.BorderSizePixel = 0
    profile.LayoutOrder = 1
    profile.Parent = body
    Instance.new("UICorner", profile).CornerRadius = UDim.new(0, 8)

    local avatarImg = Instance.new("ImageLabel")
    avatarImg.Size = UDim2.fromOffset(58, 58)
    avatarImg.Position = UDim2.fromOffset(10, 14)
    avatarImg.BackgroundColor3 = Color3.fromRGB(38, 44, 58)
    avatarImg.Parent = profile
    Instance.new("UICorner", avatarImg).CornerRadius = UDim.new(1, 0)

    task.spawn(function()
        local ok, content = pcall(function()
            return Players:GetUserThumbnailAsync(LocalPlayer.UserId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150)
        end)
        if ok and content then
            avatarImg.Image = content
        end
    end)

    local vp = Instance.new("ViewportFrame")
    vp.Size = UDim2.fromOffset(66, 72)
    vp.Position = UDim2.new(1, -76, 0.5, -36)
    vp.BackgroundColor3 = Color3.fromRGB(16, 19, 25)
    vp.Parent = profile
    Instance.new("UICorner", vp).CornerRadius = UDim.new(0, 8)

    local cam = Instance.new("Camera")
    vp.CurrentCamera = cam
    cam.Parent = vp

    local function refreshViewport()
        for _, c in ipairs(vp:GetChildren()) do
            if c:IsA("Model") then c:Destroy() end
        end
        local char = LocalPlayer.Character
        if not char then return end
        local ok = pcall(function()
            char.Archivable = true
            local clone = char:Clone()
            clone.Name = "PreviewRig"
            for _, d in ipairs(clone:GetDescendants()) do
                if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("BillboardGui") then
                    d:Destroy()
                end
            end
            clone.Parent = vp
            local root = clone:FindFirstChild("HumanoidRootPart") or clone:FindFirstChildWhichIsA("BasePart")
            if root then
                cam.CFrame = CFrame.new(root.Position + (root.CFrame.LookVector * 5.2) + Vector3.new(0, 1.2, 0), root.Position + Vector3.new(0, 0.8, 0))
            end
        end)
        if not ok then
            avatarImg.Visible = true
        end
    end
    refreshViewport()
    LocalPlayer.CharacterAdded:Connect(function()
        task.wait(1)
        refreshViewport()
    end)

    local nameLbl = Instance.new("TextLabel")
    nameLbl.Size = UDim2.new(1, -156, 0, 22)
    nameLbl.Position = UDim2.fromOffset(78, 12)
    nameLbl.BackgroundTransparency = 1
    nameLbl.Text = string.format("%s (@%s)", LocalPlayer.DisplayName, LocalPlayer.Name)
    nameLbl.TextColor3 = Color3.fromRGB(240, 244, 255)
    nameLbl.Font = Enum.Font.GothamBold
    nameLbl.TextSize = 13
    nameLbl.TextXAlignment = Enum.TextXAlignment.Left
    nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
    nameLbl.Parent = profile

    local statusLbl = Instance.new("TextLabel")
    statusLbl.Size = UDim2.new(1, -156, 0, 20)
    statusLbl.Position = UDim2.fromOffset(78, 36)
    statusLbl.BackgroundTransparency = 1
    statusLbl.Text = "Trạng thái: " .. State.Status
    statusLbl.TextColor3 = Color3.fromRGB(115, 220, 165)
    statusLbl.Font = Enum.Font.Gotham
    statusLbl.TextSize = 11
    statusLbl.TextXAlignment = Enum.TextXAlignment.Left
    statusLbl.Parent = profile

    local jobLbl = Instance.new("TextLabel")
    jobLbl.Size = UDim2.new(1, -156, 0, 18)
    jobLbl.Position = UDim2.fromOffset(78, 56)
    jobLbl.BackgroundTransparency = 1
    jobLbl.Text = "JobId: " .. shortJobId(game.JobId)
    jobLbl.TextColor3 = Color3.fromRGB(165, 175, 198)
    jobLbl.Font = Enum.Font.Code
    jobLbl.TextSize = 11
    jobLbl.TextXAlignment = Enum.TextXAlignment.Left
    jobLbl.Parent = profile

    UiCallbacks.OnStatus = function(st)
        statusLbl.Text = "Trạng thái: " .. tostring(st)
    end

    -- Helper tạo Toggle
    local function makeToggle(labelText, order, getVal, setVal)
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, -4, 0, 36)
        row.BackgroundColor3 = Color3.fromRGB(25, 29, 38)
        row.BorderSizePixel = 0
        row.LayoutOrder = order
        row.Parent = body
        Instance.new("UICorner", row).CornerRadius = UDim.new(0, 8)

        local lbl = Instance.new("TextLabel")
        lbl.Size = UDim2.new(1, -86, 1, 0)
        lbl.Position = UDim2.fromOffset(12, 0)
        lbl.BackgroundTransparency = 1
        lbl.Text = labelText
        lbl.TextColor3 = Color3.fromRGB(230, 234, 245)
        lbl.Font = Enum.Font.GothamMedium
        lbl.TextSize = 12
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Parent = row

        local btn = Instance.new("TextButton")
        btn.Size = UDim2.fromOffset(66, 24)
        btn.Position = UDim2.new(1, -76, 0.5, -12)
        btn.Font = Enum.Font.GothamBold
        btn.TextSize = 11
        btn.Parent = row
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)

        local function sync()
            local v = getVal()
            btn.Text = v and "BẬT" or "TẮT"
            btn.BackgroundColor3 = v and Color3.fromRGB(36, 138, 86) or Color3.fromRGB(72, 78, 92)
            btn.TextColor3 = Color3.fromRGB(255, 255, 255)
        end
        sync()

        btn.MouseButton1Click:Connect(function()
            setVal(not getVal())
            saveConfig()
            sync()
        end)
    end

    makeToggle("Auto Marine (Tự chọn Hải Quân)", 2, function() return Config.AutoMarine end, function(v) Config.AutoMarine = v end)
    makeToggle("Auto Collect (Bay nhặt trái)", 3, function() return Config.AutoCollect end, function(v) Config.AutoCollect = v end)
    makeToggle("Auto Store (Tự lưu kho trái)", 4, function() return Config.AutoStore end, function(v) Config.AutoStore = v end)
    makeToggle("Auto Server Hop (Đổi server)", 5, function() return Config.AutoServerHop end, function(v) Config.AutoServerHop = v end)
    makeToggle("Telegram Notify (Thông báo)", 6, function() return Config.Telegram.Enabled end, function(v) Config.Telegram.Enabled = v end)

    -- Khung Telegram
    local tgFrame = Instance.new("Frame")
    tgFrame.Size = UDim2.new(1, -4, 0, 148)
    tgFrame.BackgroundColor3 = Color3.fromRGB(25, 29, 38)
    tgFrame.BorderSizePixel = 0
    tgFrame.LayoutOrder = 7
    tgFrame.Parent = body
    Instance.new("UICorner", tgFrame).CornerRadius = UDim.new(0, 8)

    local function makeInput(placeholder, textVal, yPos, onFocusLost)
        local box = Instance.new("TextBox")
        box.Size = UDim2.new(1, -20, 0, 32)
        box.Position = UDim2.fromOffset(10, yPos)
        box.BackgroundColor3 = Color3.fromRGB(16, 19, 25)
        box.PlaceholderText = placeholder
        box.Text = tostring(textVal or "")
        box.TextColor3 = Color3.fromRGB(235, 240, 250)
        box.PlaceholderColor3 = Color3.fromRGB(120, 130, 150)
        box.Font = Enum.Font.Code
        box.TextSize = 11
        box.ClearTextOnFocus = false
        box.Parent = tgFrame
        Instance.new("UICorner", box).CornerRadius = UDim.new(0, 6)
        box.FocusLost:Connect(function()
            onFocusLost(box.Text)
            saveConfig()
        end)
        return box
    end

    makeInput("Bot Token (VD: 123456:ABC...)", Config.Telegram.BotToken, 10, function(v) Config.Telegram.BotToken = v end)
    makeInput("Chat ID (VD: -100... hoặc 123456789)", Config.Telegram.ChatId, 48, function(v) Config.Telegram.ChatId = v end)

    local testBtn = Instance.new("TextButton")
    testBtn.Size = UDim2.new(0.48, -12, 0, 30)
    testBtn.Position = UDim2.fromOffset(10, 88)
    testBtn.BackgroundColor3 = Color3.fromRGB(48, 102, 184)
    testBtn.Text = "Test gửi Telegram"
    testBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    testBtn.Font = Enum.Font.GothamBold
    testBtn.TextSize = 11
    testBtn.Parent = tgFrame
    Instance.new("UICorner", testBtn).CornerRadius = UDim.new(0, 6)

    local hopNowBtn = Instance.new("TextButton")
    hopNowBtn.Size = UDim2.new(0.48, -12, 0, 30)
    hopNowBtn.Position = UDim2.new(0.52, 2, 0, 88)
    hopNowBtn.BackgroundColor3 = Color3.fromRGB(92, 68, 156)
    hopNowBtn.Text = "Hop Server Ngay"
    hopNowBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    hopNowBtn.Font = Enum.Font.GothamBold
    hopNowBtn.TextSize = 11
    hopNowBtn.Parent = tgFrame
    Instance.new("UICorner", hopNowBtn).CornerRadius = UDim.new(0, 6)

    local tgFeedback = Instance.new("TextLabel")
    tgFeedback.Size = UDim2.new(1, -20, 0, 20)
    tgFeedback.Position = UDim2.fromOffset(10, 123)
    tgFeedback.BackgroundTransparency = 1
    tgFeedback.Text = "Telegram: sẵn sàng"
    tgFeedback.TextColor3 = Color3.fromRGB(170, 180, 200)
    tgFeedback.Font = Enum.Font.Gotham
    tgFeedback.TextSize = 11
    tgFeedback.TextXAlignment = Enum.TextXAlignment.Left
    tgFeedback.Parent = tgFrame

    UiCallbacks.OnNotify = function(_, msg)
        tgFeedback.Text = tostring(msg)
    end

    testBtn.MouseButton1Click:Connect(function()
        tgFeedback.Text = "Đang gửi test..."
        task.spawn(function()
            local ok, err = sendTelegramMessage("✅ [DiCi Hub] Test thông báo thành công!\nJobId: " .. tostring(game.JobId))
            tgFeedback.Text = ok and "Test gửi thành công!" or ("Lỗi: " .. tostring(err))
        end)
    end)

    hopNowBtn.MouseButton1Click:Connect(function()
        task.spawn(hopServer)
    end)

    -- Thu gọn / Ẩn hiện
    local collapsed = false
    btnMin.MouseButton1Click:Connect(function()
        collapsed = not collapsed
        body.Visible = not collapsed
        main.Size = collapsed and UDim2.fromOffset(390, 38) or UDim2.fromOffset(390, 445)
        btnMin.Text = collapsed and "+" or "-"
    end)

    btnClose.MouseButton1Click:Connect(function()
        main.Visible = false
        reopenBtn.Visible = true
    end)

    reopenBtn.MouseButton1Click:Connect(function()
        main.Visible = true
        reopenBtn.Visible = false
    end)

    UserInputService.InputBegan:Connect(function(input, gp)
        if gp then return end
        local keyName = tostring(Config.ToggleKey or "RightControl")
        local keyEnum = Enum.KeyCode[keyName]
        if keyEnum and input.KeyCode == keyEnum then
            if main.Visible then
                main.Visible = false
                reopenBtn.Visible = true
            else
                main.Visible = true
                reopenBtn.Visible = false
            end
        end
    end)
end

-- ============================================================================
-- SECTION 11: MAIN LOOP
-- ============================================================================
buildUi()
ensureMarineTeam()

LocalPlayer.CharacterAdded:Connect(function()
    task.wait(1.2)
    ensureMarineTeam()
end)

task.spawn(function()
    while State.Running do
        if not State.Busy then
            ensureMarineTeam()

            if Config.AutoCollect then
                setStatus("Scanning...")
                local fruit = findNearestFruit()
                if fruit then
                    collectAndStoreFruit(fruit)
                else
                    local elapsed = os.clock() - State.LastNoFruitAt
                    local delaySec = tonumber(Config.HopDelay) or 12
                    setStatus(string.format("Scanning (Hop sau %.0fs)", math.max(0, delaySec - elapsed)))
                    if Config.AutoServerHop and elapsed >= delaySec then
                        hopServer()
                        State.LastNoFruitAt = os.clock()
                    end
                end
            else
                setStatus("Idle")
            end
        end
        task.wait(1)
