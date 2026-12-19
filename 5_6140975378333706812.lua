--=====================================================================
--  ██████╗ ██╗ ██████╗██╗    ██╗  ██╗██╗   ██╗██████╗
--  ██╔══██╗██║██╔════╝██║    ██║  ██║██║   ██║██╔══██╗
--  ██║  ██║██║██║     ██║    ███████║██║   ██║██████╔╝
--  ██║  ██║██║██║     ██║    ██╔══██║██║   ██║██╔══██╗
--  ██████╔╝██║╚██████╗██║    ██║  ██║╚██████╔╝██████╔╝
--  ╚═════╝ ╚═╝ ╚═════╝╚═╝    ╚═╝  ╚═╝ ╚═════╝ ╚═════╝
--                DiCi HUB  |  Blox Fruits  |  Luau
--=====================================================================
--  Chức năng:
--    [1] Auto chọn phe Hải Quân (Marine)
--    [2] Fruit Sniper  : quét + bay tới + nhặt trái ác quỷ
--    [3] Auto Store    : lưu trái vào kho (remote + fallback GUI)
--    [4] Auto Server Hop: đổi server khi không có trái
--    [5] UI "DiCi Hub" : profile card + avatar + viewport skin + toggle
--    [6] Telegram Alert: thông báo khi nhặt trái (chống spam trùng)
--=====================================================================

--=====================================================================
-- SECTION 1. DỊCH VỤ ROBLOX & MÔI TRƯỜNG EXECUTOR
-- Mục đích: gom toàn bộ service + LocalPlayer + getgenv vào 1 chỗ,
--          đồng thời null-check LocalPlayer trước khi dùng.
--=====================================================================
local Players           = game:GetService("Players")
local TweenService      = game:GetService("TweenService")
local RunService        = game:GetService("RunService")
local UserInputService  = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService       = game:GetService("HttpService")
local TeleportService   = game:GetService("TeleportService")
local Workspace         = workspace

local LP = Players.LocalPlayer
while not LP do                      -- chờ LocalPlayer xuất hiện (null-check)
    task.wait(0.1)
    LP = Players.LocalPlayer
end

-- getgenv: nếu executor không có thì fallback sang _G (bộ nhớ tạm)
local genv = _G
if type(getgenv) == "function" then
    local okGenv, g = pcall(getgenv)
    if okGenv and type(g) == "table" then
        genv = g
    end
end

--=====================================================================
-- SECTION 2. WRAPPER HTTP REQUEST
-- Mục đích: executor nào cũng có 1 hàm HTTP riêng (syn.request,
--          http_request, request...). Ta dò từng cái và giữ hàm đầu
--          tiên hoạt động. Nếu không có -> mọi tính năng Telegram
--          và Server Hop sẽ báo lỗi mềm, script vẫn chạy bình thường.
--=====================================================================
local HttpRequest = nil
do
    local getters = {
        function() return syn and syn.request end,
        function() return http and http.request end,
        function() return fluxus and fluxus.request end,
        function() return krnl and krnl.request end,
        function() return http_request end,
        function() return request end,
    }
    for i = 1, #getters do
        local okCall, fn = pcall(getters[i])
        if okCall and type(fn) == "function" then
            HttpRequest = fn
            break
        end
    end
end

-- Hàm request an toàn: luôn pcall, luôn trả về (ok, result)
local function safeRequest(options)
    if not HttpRequest then
        return false, "Executor không hỗ trợ HTTP request"
    end
    local okCall, res = pcall(HttpRequest, options)
    if not okCall or type(res) ~= "table" then
        return false, "Request thất bại: " .. tostring(res)
    end
    return true, res
end

--=====================================================================
-- SECTION 3. CẤU HÌNH (getgenv().DiCiHubConfig + cache file)
-- Mục đích: mọi setting đọc/ghi qua 1 bảng duy nhất, tự lưu ra file
--          nếu executor có writefile/readfile.
--=====================================================================
local CONFIG_FILE = "DiCiHub_Config.json"

local DEFAULT_CONFIG = {
    AutoCollect   = false,   -- bật/tắt Fruit Sniper
    AutoStore     = true,    -- bật/tắt lưu trái sau khi nhặt
    AutoHop       = false,   -- bật/tắt đổi server
    AutoNavy      = false,   -- tự chọn phe Hải Quân khi khởi động
    NotifyEnabled = false,   -- bật/tắt Telegram
    BotToken      = "",      -- token bot telegram
    ChatId        = "",      -- chat id nhận tin
    HopDelay      = 15,      -- giây chờ không có trái trước khi hop
    FlySpeed      = 70,      -- studs/giây khi bay
    StoreTimeout  = 6,       -- giây chờ tối đa cho 1 lần lưu trái
    VisitedJobs   = {},      -- danh sách JobId đã vào (chống lặp server)
}

local Config = genv.DiCiHubConfig
if type(Config) ~= "table" then
    Config = {}
end
for key, val in pairs(DEFAULT_CONFIG) do
    if Config[key] == nil then
        if type(val) == "table" then
            Config[key] = {}
        else
            Config[key] = val
        end
    end
end
genv.DiCiHubConfig = Config

local function hasFileAPI()
    return type(readfile) == "function" and type(writefile) == "function"
end

-- Lưu cấu hình ra file (nếu có), fallback: chỉ giữ trong bộ nhớ
local function saveConfig()
    if not hasFileAPI() then
        return false
    end
    local okEncode, body = pcall(function()
        return HttpService:JSONEncode(Config)
    end)
    if not okEncode or type(body) ~= "string" then
        return false
    end
    local okWrite = pcall(function()
        writefile(CONFIG_FILE, body)
    end)
    return okWrite
end

-- Đọc cấu hình từ file khi load script
local function loadConfigFromFile()
    if not hasFileAPI() then
        return false
    end
    local exists = true
    if type(isfile) == "function" then
        local okIs, res = pcall(isfile, CONFIG_FILE)
        exists = okIs and res == true
    end
    if not exists then
        return false
    end
    local okRead, content = pcall(readfile, CONFIG_FILE)
    if not okRead or type(content) ~= "string" or #content == 0 then
        return false
    end
    local okDecode, data = pcall(function()
        return HttpService:JSONDecode(content)
    end)
    if not okDecode or type(data) ~= "table" then
        return false
    end
    for k, v in pairs(data) do
        Config[k] = v
    end
    if type(Config.VisitedJobs) ~= "table" then
        Config.VisitedJobs = {}
    end
    return true
end

loadConfigFromFile()

--=====================================================================
-- SECTION 4. TRẠNG THÁI TOÀN CỤC
--=====================================================================
local State = {
    Running = false,      -- vòng lặp auto có đang chạy không
    NavyDone = false,     -- đã chọn phe chưa (chạy 1 lần)
    Status = "Idle",
    LastFruit = nil,
    Busy = false,         -- đang bận bay/nhặt, tránh chạy song song
}

-- Hook UI: label được gán ở SECTION 12, hàm này dùng trước vẫn an toàn
local UI = { StatusLabel = nil, JobLabel = nil }

local function setStatus(text)
    State.Status = tostring(text)
    local lbl = UI.StatusLabel
    if lbl and lbl.Parent then
        pcall(function()
            lbl.Text = "Trạng thái: " .. State.Status
        end)
    end
end

--=====================================================================
-- SECTION 5. TELEGRAM ALERT
-- Mục đích: gửi message tới api.telegram.org, có chống spam trùng
--          theo khóa (tên trái + JobId) trong 45 giây.
--=====================================================================
local NotifyCache = {}

local function currentTimeString()
    return os.date("%d/%m/%Y %H:%M:%S")
end

local function currentServerId()
    local jobId = game.JobId or ""
    if jobId == "" then
        return "Studio/Local"
    end
    return jobId
end

local function telegramSend(text, dedupeKey)
    -- [1] Kiểm tra công tắc và thông tin cấu hình
    if not Config.NotifyEnabled then
        return false, "Thông báo Telegram đang tắt"
    end
    local token = tostring(Config.BotToken or "")
    local chatId = tostring(Config.ChatId or "")
    if token == "" or chatId == "" then
        return false, "Thiếu Bot Token hoặc Chat ID"
    end

    -- [2] Chống spam: cùng 1 khóa thì bỏ qua trong 45s
    if dedupeKey then
        local last = NotifyCache[dedupeKey]
        local nowSec = os.time()
        if last and (nowSec - last) < 45 then
            return false, "Bỏ qua (chống spam trùng)"
        end
        NotifyCache[dedupeKey] = nowSec
    end

    -- [3] Dựng payload + gửi, bọc pcall toàn bộ để không crash script
    local payload = {
        chat_id = chatId,
        text = text,
        disable_web_page_preview = true,
    }
    local okEncode, body = pcall(function()
        return HttpService:JSONEncode(payload)
    end)
    if not okEncode or type(body) ~= "string" then
        return false, "Không encode được JSON"
    end

    local url = "https://api.telegram.org/bot" .. token .. "/sendMessage"
    local okReq, res = safeRequest({
        Url = url,
        Method = "POST",
        Headers = { ["Content-Type"] = "application/json" },
        Body = body,
    })
    if not okReq then
        return false, tostring(res)
    end

    local status = res.StatusCode or res.status_code or res.Status or 0
    local resBody = res.Body or res.body or ""
    if tonumber(status) == 200 then
        return true, "Đã gửi"
    end
    return false, "HTTP " .. tostring(status) .. " | " .. tostring(resBody)
end

--=====================================================================
-- SECTION 6. TIỆN ÍCH NHÂN VẬT (null-check đầy đủ)
--=====================================================================
local function getRig()
    local char = LP.Character
    if not char or not char.Parent then
        return nil, nil, nil
    end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local hrp = char:FindFirstChild("HumanoidRootPart")
    if not hrp then
        hrp = char:FindFirstChild("Torso") or char:FindFirstChild("UpperTorso")
    end
    return char, hum, hrp
end

local function isAlive()
    local _, hum, hrp = getRig()
    if not hum or not hrp then
        return false
    end
    return hum.Health > 0
end

--=====================================================================
-- SECTION 7. BỘ QUÉT TRÁI ÁC QUỶ
-- Nguyên lý: trái ác quỷ spawn dưới dạng Tool (hoặc Model) trong
--           workspace, có part "Handle". Ta lọc theo tên để tránh
--           nhặt nhầm item khác (chest, quest item, fruit box...).
--=====================================================================
local KNOWN_FRUITS = {
    "rocket", "spin", "chop", "spring", "bomb", "smoke", "spike", "flame",
    "falcon", "ice", "sand", "dark", "diamond", "light", "rubber", "barrier",
    "magma", "door", "quake", "human", "buddha", "love", "spider", "sound",
    "phoenix", "portal", "rumble", "pain", "blizzard", "gravity", "mammoth",
    "trex", "dough", "shadow", "venom", "control", "spirit", "dragon",
    "leopard", "kitsune", "yeti", "gas", "tiger", "creation", "eagle",
}
local FRUIT_SET = {}
for i = 1, #KNOWN_FRUITS do
    FRUIT_SET[KNOWN_FRUITS[i]] = true
end

local function normalizeName(name)
    local n = string.lower(tostring(name))
    n = string.gsub(n, "[^%a]", "")
    return n
end

-- Vật phẩm KHÔNG phải trái (bẫy nhặt nhầm): hòm, dealer, shop, chest...
local BLACKLIST_WORDS = { "box", "chest", "dealer", "shop", "stand", "crate", "npc", "spawner" }

local function isBlacklisted(name)
    local lower = string.lower(tostring(name))
    for i = 1, #BLACKLIST_WORDS do
        if string.find(lower, BLACKLIST_WORDS[i], 1, true) then
            return true
        end
    end
    return false
end

local function isFruitName(name)
    if isBlacklisted(name) then
        return false
    end
    local lower = string.lower(tostring(name))
    if string.find(lower, "fruit", 1, true) then
        return true
    end
    return FRUIT_SET[normalizeName(name)] == true
end

-- Quét đệ quy có giới hạn độ sâu để không lag
local function collectFruitFrom(container, out, depth)
    if depth > 3 then
        return
    end
    local children = container:GetChildren()
    for i = 1, #children do
        local obj = children[i]
        if obj:IsA("Tool") then
            local handle = obj:FindFirstChild("Handle")
            if handle and handle:IsA("BasePart") and isFruitName(obj.Name) then
                out[#out + 1] = {
                    obj = obj,
                    part = handle,
                    name = obj.Name,
                    position = handle.Position,
                }
            end
        elseif obj:IsA("Model") then
            if isFruitName(obj.Name) then
                local primary = obj.PrimaryPart
                if not primary then
                    local parts = obj:GetChildren()
                    for p = 1, #parts do
                        if parts[p]:IsA("BasePart") then
                            primary = parts[p]
                            break
                        end
                    end
                end
                if primary then
                    out[#out + 1] = {
                        obj = obj,
                        part = primary,
                        name = obj.Name,
                        position = primary.Position,
                    }
                end
            else
                local low = string.lower(obj.Name)
                if depth < 2 and (string.find(low, "fruit", 1, true) or string.find(low, "spawn", 1, true)) then
                    collectFruitFrom(obj, out, depth + 1)
                end
            end
        elseif obj:IsA("Folder") then
            local low = string.lower(obj.Name)
            if string.find(low, "fruit", 1, true) or string.find(low, "spawn", 1, true) then
                collectFruitFrom(obj, out, depth + 1)
            end
        end
    end
end

local function scanFruits()
    local list = {}
    local okScan = pcall(function()
        collectFruitFrom(Workspace, list, 0)
    end)
    if not okScan then
        return {}
    end
    return list
end

local function findNearestFruit()
    local _, _, hrp = getRig()
    if not hrp then
        return nil, math.huge
    end
    local list = scanFruits()
    local best = nil
    local bestDist = math.huge
    for i = 1, #list do
        local d = (list[i].position - hrp.Position).Magnitude
        if d < bestDist then
            best = list[i]
            bestDist = d
        end
    end
    return best, bestDist
end

--=====================================================================
-- SECTION 8. DI CHUYỂN MƯỢT (Tween) + CHỐNG KẸT / TIMEOUT
-- Nguyên lý: tween CFrame của HumanoidRootPart tới vị trí trái,
--           đồng thời zero velocity mỗi frame để nhân vật không bị
--           vật lý kéo ngược. Có timeout và cơ chế hủy khi trái biến mất.
--=====================================================================
local function flyTo(targetPos, timeout)
    local _, hum, hrp = getRig()
    if not hrp then
        return false
    end
    if not isAlive() then
        return false
    end

    local dist = (hrp.Position - targetPos).Magnitude
    if dist <= 4 then
        return true
    end

    local speed = tonumber(Config.FlySpeed) or 70
    if speed < 10 then speed = 10 end
    local duration = math.clamp(dist / speed, 0.1, 8)

    local velConn = RunService.Heartbeat:Connect(function()
        if hrp and hrp.Parent then
            hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
            hrp.AssemblyAngularVelocity = Vector3.new(0, 0, 0)
        end
    end)

    local tween = TweenService:Create(
        hrp,
        TweenInfo.new(duration, Enum.EasingStyle.Linear),
        { CFrame = CFrame.new(targetPos + Vector3.new(0, 2, 0)) }
    )
    tween:Play()

    local limit = tonumber(timeout) or (duration + 4)
    local startClock = os.clock()
    local finished = true
    while tween.PlaybackState == Enum.PlaybackState.Playing do
        if os.clock() - startClock > limit then
            finished = false
            break
        end
        if not hrp.Parent or not isAlive() then
            finished = false
            break
        end
        task.wait(0.05)
    end

    if not finished then
        pcall(function() tween:Cancel() end)
    end
    if velConn then
        velConn:Disconnect()
    end
    return finished
end

--=====================================================================
-- SECTION 9. NHẶT TRÁI (touch + click detector + chờ vào Backpack)
--=====================================================================
local function findFruitTool()
    local backpack = LP:FindFirstChild("Backpack")
    if backpack then
        local items = backpack:GetChildren()
        for i = 1, #items do
            if items[i]:IsA("Tool") and isFruitName(items[i].Name) then
                return items[i]
            end
        end
    end
    local char = LP.Character
    if char then
        local items = char:GetChildren()
        for i = 1, #items do
            if items[i]:IsA("Tool") and isFruitName(items[i].Name) then
                return items[i]
            end
        end
    end
    return nil
end

local function tryPickup(fruit, timeout)
    local _, _, hrp = getRig()
    if not hrp then
        return false, nil
    end
    local part = fruit and fruit.part
    if not part or not part.Parent then
        return false, nil
    end

    -- [1] Ép va chạm vật lý để game nhận "touch" (chuẩn nhất)
    if type(firetouchinterest) == "function" then
        pcall(firetouchinterest, hrp, part, 0)
        task.wait(0.1)
        pcall(firetouchinterest, hrp, part, 1)
    end

    -- [2] Fallback: ClickDetector (một số bản gắn click để nhặt)
    local clickDetector = nil
    if fruit.obj then
        clickDetector = fruit.obj:FindFirstChildOfClass("ClickDetector")
    end
    if not clickDetector then
        clickDetector = part:FindFirstChildOfClass("ClickDetector")
    end
    if clickDetector and type(fireclickdetector) == "function" then
        pcall(fireclickdetector, clickDetector, 32)
    end

    -- [3] Chờ tool chui vào Backpack
    local limit = tonumber(timeout) or 4
    local startClock = os.clock()
    while os.clock() - startClock < limit do
        local tool = findFruitTool()
        if tool then
            return true, tool
        end
        if not part.Parent then     -- trái biến mất khỏi map
            local lateTool = findFruitTool()
            if lateTool then
                return true, lateTool
            end
            return false, nil
        end
        task.wait(0.1)
    end
    return false, nil
end

--=====================================================================
-- SECTION 10. AUTO STORE TRÁI (remote + fallback GUI)
-- Ghi chú quan trọng: Blox Fruits đổi tên remote theo bản cập nhật.
--   - RemoteFunction chính thường là ReplicatedStorage.Remotes.CommF_
--   - Tên lệnh lưu trái có thể là "StoreFruit" / "Store Fruit" / ...
--   Hàm dưới đây dò remote 1 lần rồi thử lần lượt nhiều biến thể.
--   Nếu tất cả fail -> fallback bấm nút "Store" trong PlayerGui.
--=====================================================================
local cachedCommF = nil

local function getCommF()
    if cachedCommF and cachedCommF.Parent then
        return cachedCommF
    end
    local remotes = ReplicatedStorage:FindFirstChild("Remotes")
    local searchRoot = remotes or ReplicatedStorage
    local found = nil
    local okScan = pcall(function()
        local stack = { searchRoot }
        while #stack > 0 and not found do
            local node = table.remove(stack)
            local children = node:GetChildren()
            for i = 1, #children do
                local child = children[i]
                if child:IsA("RemoteFunction") then
                    if child.Name == "CommF_" or string.find(string.lower(child.Name), "commf", 1, true) then
                        found = child
                        break
                    end
                end
                if child:IsA("Folder") or child:IsA("Model") then
                    stack[#stack + 1] = child
                end
            end
        end
    end)
    if not okScan then
        return nil
    end
    cachedCommF = found
    return found
end

-- Bấm TextButton ảo bằng mọi cách executor hỗ trợ
local function fireButton(button)
    if not button then
        return false
    end
    if type(firesignal) == "function" then
        local okFire = pcall(firesignal, button.MouseButton1Click)
        if okFire then
            return true
        end
    end
    if type(getconnections) == "function" then
        local okGet, conns = pcall(getconnections, button.MouseButton1Click)
        if okGet and type(conns) == "table" then
            for i = 1, #conns do
                pcall(function()
                    conns[i]:Fire()
                end)
            end
            return true
        end
    end
    if type(clickbutton) == "function" then
        local okClick = pcall(clickbutton, button)
        if okClick then
            return true
        end
    end
    return false
end

local function storeViaGui(toolName)
    local playerGui = LP:FindFirstChildOfClass("PlayerGui")
    if not playerGui then
        return false, "Không thấy PlayerGui"
    end

    -- Bước 1: mở túi đồ nếu có nút "Inventory"/"Backpack"
    local opened = false
    local guiItems = playerGui:GetDescendants()
    for i = 1, #guiItems do
        local obj = guiItems[i]
        if obj:IsA("TextButton") and obj.Parent and obj.Visible then
            local txt = string.lower(tostring(obj.Text or ""))
            if string.find(txt, "inventory", 1, true) or string.find(txt, "backpack", 1, true) then
                if fireButton(obj) then
                    opened = true
                    task.wait(0.5)
                    break
                end
            end
        end
    end

    -- Bước 2: tìm nút "Store" trong GUI và bấm
    guiItems = playerGui:GetDescendants()
    for i = 1, #guiItems do
        local obj = guiItems[i]
        if obj:IsA("TextButton") and obj.Parent and obj.Visible then
            local txt = string.lower(tostring(obj.Text or ""))
            if string.find(txt, "store", 1, true) or string.find(txt, "lưu", 1, true) then
                if fireButton(obj) then
                    task.wait(0.4)
                    return true, "Đã bấm nút Store (" .. (opened and "GUI" or "GUI-direct") .. ")"
                end
            end
        end
    end

    return false, "Không tìm thấy nút Store cho " .. tostring(toolName)
end

local function storeFruit(tool)
    if not tool or not tool.Parent then
        return false, "Không có trái trong túi"
    end
    local toolName = tool.Name

    -- [1] Thử qua RemoteFunction với nhiều biến thể tên lệnh
    local commF = getCommF()
    if commF then
        local attempts = {
            { "StoreFruit", toolName },
            { "StoreFruit", toolName, true },
            { "Store Fruit", toolName },
            { "FruitStore", toolName },
            { "StoreFruit", normalizeName(toolName) },
        }
        for i = 1, #attempts do
            local okInvoke = pcall(function()
                return commF:InvokeServer(table.unpack(attempts[i]))
            end)
            task.wait(0.25)
            if not tool.Parent then     -- tool bị xóa khỏi Backpack => lưu thành công
                return true, "Đã lưu qua remote (" .. tostring(attempts[i][1]) .. ")"
            end
            if not okInvoke and i == #attempts then
                break
            end
        end
    end

    -- [2] Fallback: thao tác GUI
    local okGui, guiMsg = storeViaGui(toolName)
    if okGui and not tool.Parent then
        return true, guiMsg
    end

    return false, "Remote & GUI đều thất bại (có thể kho đầy hoặc remote đã đổi tên)"
end

--=====================================================================
-- SECTION 11. AUTO CHỌN PHE HẢI QUÂN
-- Nguyên lý: Blox Fruits set team qua CommF_:InvokeServer("SetTeam", ...).
--   - Ưu tiên "SetTeam" + tên phe.
--   - Fallback: tìm NPC Marine/Navy, fireclickdetector mở hội thoại,
--     rồi bấm nút xác nhận trong PlayerGui.
--   Ghi chú: tên phe có thể là "Marines" / "Marine" / "Navy" tuỳ bản.
--=====================================================================
local function isNavy()
    -- Kiểm tra mềm: Team service, attribute, hoặc tag trên nhân vật
    local team = LP.Team
    if team then
        local tName = string.lower(team.Name)
        if string.find(tName, "marine", 1, true) or string.find(tName, "navy", 1, true) then
            return true
        end
    end
    local okAttr, attr = pcall(function()
        return LP:GetAttribute("Team") or LP:GetAttribute("Faction")
    end)
    if okAttr and type(attr) == "string" then
        local low = string.lower(attr)
        if string.find(low, "marine", 1, true) or string.find(low, "navy", 1, true) then
            return true
        end
    end
    return false
end

local function joinNavy()
    setStatus("Chọn phe Hải Quân")

    -- [1] Remote chính
    local commF = getCommF()
    if commF then
        local variants = { "Marines", "Marine", "Navy" }
        for i = 1, #variants do
            pcall(function()
                commF:InvokeServer("SetTeam", variants[i])
            end)
            task.wait(1)
            if isNavy() then
                setStatus("Đã vào phe Hải Quân")
                return true, "SetTeam " .. variants[i]
            end
        end
        -- thử thêm biến thể tên lệnh khác
        pcall(function()
            commF:InvokeServer("JoinTeam", "Marines")
        end)
        task.wait(0.8)
    end

    -- [2] Fallback: click NPC
    local targets = {}
    local okScan = pcall(function()
        local children = Workspace:GetChildren()
        for i = 1, #children do
            local obj = children[i]
            local lowName = string.lower(obj.Name)
            local matched = string.find(lowName, "marine", 1, true)
                or string.find(lowName, "navy", 1, true)
                or string.find(lowName, "military", 1, true)
                or string.find(lowName, "soldier", 1, true)
            if matched then
                local cd = obj:FindFirstChildWhichIsA("ClickDetector", true)
                if cd then
                    targets[#targets + 1] = cd
                end
            end
        end
    end)
    if okScan then
        for i = 1, #targets do
            if type(fireclickdetector) == "function" then
                pcall(fireclickdetector, targets[i], 32)
                task.wait(0.8)
            end
            local playerGui = LP:FindFirstChildOfClass("PlayerGui")
            if playerGui then
                local descendants = playerGui:GetDescendants()
                for j = 1, #descendants do
                    local btn = descendants[j]
                    if btn:IsA("TextButton") and btn.Parent and btn.Visible then
                        local txt = string.lower(tostring(btn.Text or ""))
                        if string.find(txt, "marine", 1, true) or string.find(txt, "hải quân", 1, true) then
                            if fireButton(btn) then
                                task.wait(0.8)
                                setStatus("Đã vào phe Hải Quân")
                                return true, "Click GUI NPC"
                            end
                        end
                    end
                end
            end
        end
    end

    setStatus("Chọn phe thất bại (kiểm tra remote SetTeam)")
    return false, "Không đổi được phe, remote có thể đã đổi"
end

--=====================================================================
-- SECTION 12. AUTO SERVER HOP
-- Nguyên lý: gọi API công khai liệt kê server public của PlaceId,
--           lọc server còn chỗ, bỏ JobId đã vào (cache), rồi teleport
--           bằng TeleportToPlaceInstance.
--=====================================================================
local function isJobVisited(jobId)
    if type(Config.VisitedJobs) ~= "table" then
        Config.VisitedJobs = {}
    end
    for i = 1, #Config.VisitedJobs do
        if Config.VisitedJobs[i] == jobId then
            return true
        end
    end
    return false
end

local function markJobVisited(jobId)
    if type(Config.VisitedJobs) ~= "table" then
        Config.VisitedJobs = {}
    end
    Config.VisitedJobs[#Config.VisitedJobs + 1] = jobId
    while #Config.VisitedJobs > 40 do
        table.remove(Config.VisitedJobs, 1)
    end
    saveConfig()
end

local function fetchPublicServers()
    local collected = {}
    local cursor = nil
    local pages = 0

    while pages < 3 do
        pages = pages + 1
        local url = string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100",
            game.PlaceId
        )
        if cursor and cursor ~= "" then
            url = url .. "&cursor=" .. cursor
        end

        local okReq, res = safeRequest({ Url = url, Method = "GET" })
        if not okReq then
            break
        end
        local body = res.Body or res.body
        if type(body) ~= "string" or #body == 0 then
            break
        end

        local okDecode, data = pcall(function()
            return HttpService:JSONDecode(body)
        end)
        if not okDecode or type(data) ~= "table" then
            break
        end

        local list = data.data
        if type(list) ~= "table" then
            break
        end
        for i = 1, #list do
            local item = list[i]
            if type(item) == "table" and type(item.id) == "string" then
                local playing = tonumber(item.playing) or 0
                local maxPlayers = tonumber(item.maxPlayers) or 0
                if item.id ~= game.JobId and playing < maxPlayers and not isJobVisited(item.id) then
                    collected[#collected + 1] = {
                        id = item.id,
                        playing = playing,
                        maxPlayers = maxPlayers,
                    }
                end
            end
        end

        cursor = data.nextPageCursor
        if not cursor or cursor == "" then
            break
        end
    end

    return collected
end

local function hopServer()
    setStatus("Hopping (tìm server)")
    local servers = fetchPublicServers()
    if #servers == 0 then
        setStatus("Không tìm được server trống")
        return false, "Danh sách server rỗng hoặc API bị chặn"
    end

    -- Ưu tiên server ít người nhất để dễ gặp trái
    table.sort(servers, function(a, b)
        return a.playing < b.playing
    end)

    local target = servers[1]
    markJobVisited(target.id)
    setStatus("Hopping -> " .. string.sub(target.id, 1, 8))

    local okTeleport = pcall(function()
        TeleportService:TeleportToPlaceInstance(game.PlaceId, target.id, LP)
    end)

    if not okTeleport then
        setStatus("Teleport thất bại")
        return false, "TeleportToPlaceInstance lỗi"
    end
    return true, "Đang chuyển server " .. target.id
end

--=====================================================================
-- SECTION 13. VÒNG LẶP CHÍNH (state machine)
-- Trạng thái: Scanning -> Tweening -> Picking -> Storing -> (Hop)
--=====================================================================
local lastFruitSeen = os.clock()

local function notifyFruit(fruitName, stored, storeMessage)
    local displayName = LP.DisplayName or LP.Name
    local userName = LP.Name
    local message = table.concat({
        "🍎 [DiCi Hub] PHÁT HIỆN TRÁI ÁC QUỶ",
        "• Tên trái       : " .. tostring(fruitName),
        "• Người chơi     : " .. tostring(displayName) .. " (@" .. tostring(userName) .. ")",
        "• Trạng thái lưu : " .. (stored and "Đã lưu" or "Chưa lưu"),
        "• Server ID      : " .. currentServerId(),
        "• PlaceId        : " .. tostring(game.PlaceId),
        "• Thời gian      : " .. currentTimeString(),
        "• Ghi chú        : " .. tostring(storeMessage or ""),
    }, "\n")
    local dedupeKey = tostring(fruitName) .. "|" .. currentServerId()
    telegramSend(message, dedupeKey)
end

local function handleOneFruit(fruit)
    State.LastFruit = fruit
    setStatus("Tweening -> " .. fruit.name)

    local okMove = flyTo(fruit.position, 12)
    if not okMove then
        setStatus("Bay thất bại / trái biến mất")
        return false
    end
    if not fruit.part or not fruit.part.Parent then
        setStatus("Trái đã biến mất khi đang bay")
        return false
    end

    setStatus("Picking -> " .. fruit.name)
    local picked, tool = tryPickup(fruit, 4)
    if not picked then
        -- thử lại 1 lần: nhích sát hơn rồi touch lại
        local _, _, hrp = getRig()
        if hrp and fruit.part and fruit.part.Parent then
            hrp.CFrame = CFrame.new(fruit.part.Position + Vector3.new(0, 2, 0))
            task.wait(0.2)
            picked, tool = tryPickup(fruit, 3)
        end
    end

    if not picked or not tool then
        setStatus("Nhặt thất bại -> " .. fruit.name)
        return false
    end

    local fruitName = tool.Name
    local stored = false
    local storeMessage = "Auto Store đang tắt"

    if Config.AutoStore then
        setStatus("Storing -> " .. fruitName)
        local okStore, msg = storeFruit(tool)
        stored = okStore
        storeMessage = msg
        if not okStore and tool.Parent then
            -- fallback lần 2: equip rồi lưu lại
            local _, hum = getRig()
            if hum then
                pcall(function()
                    hum:EquipTool(tool)
                end)
                task.wait(0.5)
                local okRetry, msgRetry = storeFruit(tool)
                stored = okRetry
                storeMessage = msgRetry
            end
        end
    end

    setStatus(stored and "Đã lưu: " .. fruitName or "Đã nhặt (chưa lưu): " .. fruitName)
    notifyFruit(fruitName, stored, storeMessage)
    return true
end

local function mainLoop()
    if State.Running then
        return
    end
    State.Running = true
    setStatus("Bắt đầu")

    task.spawn(function()
        while State.Running do
            local _, hum, hrp = getRig()

            -- [A] Null-check nhân vật
            if not hrp or not hum or hum.Health <= 0 then
                setStatus("Chờ hồi sinh")
                task.wait(1)
            else
                -- [B] Auto chọn phe (chạy 1 lần)
                if Config.AutoNavy and not State.NavyDone then
                    State.NavyDone = true
                    joinNavy()
                    task.wait(1)
                end

                -- [C] Auto Collect
                if Config.AutoCollect then
                    setStatus("Scanning")
                    local fruit, dist = findNearestFruit()
                    if fruit then
                        lastFruitSeen = os.clock()
                        State.Busy = true
                        handleOneFruit(fruit)
                        State.Busy = false
                        task.wait(0.6)
                    else
                        -- Không có trái: đợi HopDelay rồi đổi server
                        local waited = os.clock() - lastFruitSeen
                        setStatus(string.format("Scanning (trống %.0fs)", waited))
                        if Config.AutoHop and waited >= (tonumber(Config.HopDelay) or 15) then
                            local okHop, msg = hopServer()
                            if okHop then
                                task.wait(5)     -- chờ teleport, nếu fail thì vòng sau chạy tiếp
                            else
                                setStatus("Hop thất bại: " .. tostring(msg))
                                lastFruitSeen = os.clock()   -- reset để không spam hop
                                task.wait(3)
                            end
                        else
                            task.wait(1)
                        end
                    end
                else
                    setStatus("Chờ bật Auto Collect")
                    task.wait(0.5)
                end
            end
        end
        setStatus("Đã dừng")
    end)
end

local function stopLoop()
    State.Running = false
    State.Busy = false
    setStatus("Đã dừng")
end

--=====================================================================
-- SECTION 14. GIAO DIỆN "DiCi HUB"
-- Mục đích: UI tối, gọn, kéo được, thu gọn/mở, phím tắt RightControl.
--          Profile card: avatar thật + ViewportFrame clone nhân vật.
--=====================================================================
local COLORS = {
    bg        = Color3.fromRGB(16, 16, 20),
    card      = Color3.fromRGB(26, 26, 33),
    card2     = Color3.fromRGB(34, 34, 44),
    accent    = Color3.fromRGB(124, 92, 255),
    accent2   = Color3.fromRGB(76, 190, 255),
    text      = Color3.fromRGB(240, 240, 250),
    subtext   = Color3.fromRGB(150, 150, 170),
    green     = Color3.fromRGB(72, 214, 130),
    red       = Color3.fromRGB(240, 90, 110),
}

local function new(class, props, parent)
    local inst = Instance.new(class)
    for k, v in pairs(props) do
        inst[k] = v
    end
    if parent then
        inst.Parent = parent
    end
    return inst
end

local function corner(parent, radius)
    return new("UICorner", { CornerRadius = UDim.new(0, radius or 8) }, parent)
end

local function getAvatarUrl(userId)
    local okThumb, url = pcall(function()
        return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150)
    end)
    if okThumb and type(url) == "string" and #url > 0 then
        return url
    end
    return string.format(
        "https://www.roblox.com/headshot-thumbnail/image?userId=%d&width=150&height=150&format=png",
        tonumber(userId) or 0
    )
end

-- Clone nhân vật vào ViewportFrame (có fallback an toàn nếu lỗi)
local function renderCharacterPreview(viewport)
    local okRender = pcall(function()
        for _, child in ipairs(viewport:GetChildren()) do
            if child:IsA("WorldModel") or child:IsA("Model") or child:IsA("Camera") then
                child:Destroy()
            end
        end

        local char = LP.Character
        if not char then
            return
        end
        local clone = char:Clone()
        if not clone then
            return
        end

        -- Xóa script/humanoid phụ để tránh lỗi trong WorldModel
        for _, desc in ipairs(clone:GetDescendants()) do
            if desc:IsA("Script") or desc:IsA("LocalScript") then
                desc:Destroy()
            end
        end

        local world = new("WorldModel", {}, viewport)
        clone.Parent = world

        -- Đưa nhân vật về gốc tọa độ để camera dễ canh
        if clone:IsA("Model") then
            pcall(function()
                clone:PivotTo(CFrame.new(0, 0, 0))
            end)
        end

        local cam = new("Camera", {
            CFrame = CFrame.new(Vector3.new(0, 1.6, 5), Vector3.new(0, 1.2, 0)),
            FieldOfView = 40,
        }, viewport)
        viewport.CurrentCamera = cam
    end)
    return okRender
end

local function makeDraggable(frame, dragArea)
    local dragging = false
    local dragStart = nil
    local startPos = nil

    dragArea.InputBegan:Connect(function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = frame.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end)

    UserInputService.InputChanged:Connect(function(input)
        if not dragging or not dragStart or not startPos then
            return
        end
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseMovement or t == Enum.UserInputType.Touch then
            local delta = input.Position - dragStart
            frame.Position = UDim2.new(
                startPos.X.Scale,
                startPos.X.Offset + delta.X,
                startPos.Y.Scale,
                startPos.Y.Offset + delta.Y
            )
        end
    end)
end

local function createToggle(parent, labelText, initialValue, onChange)
    local row = new("Frame", {
        Size = UDim2.new(1, 0, 0, 28),
        BackgroundTransparency = 1,
        Parent = parent,
    })

    local label = new("TextLabel", {
        Size = UDim2.new(1, -60, 1, 0),
        BackgroundTransparency = 1,
        Font = Enum.Font.GothamMedium,
        TextSize = 13,
        TextColor3 = COLORS.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = labelText,
        Parent = row,
    })

    local switch = new("TextButton", {
        Size = UDim2.fromOffset(46, 22),
        Position = UDim2.new(1, -46, 0.5, -11),
        BackgroundColor3 = COLORS.card2,
        Text = "",
        AutoButtonColor = false,
        Parent = row,
    })
    corner(switch, 11)

    local knob = new("Frame", {
        Size = UDim2.fromOffset(18, 18),
        Position = UDim2.new(0, 2, 0.5, -9),
        BackgroundColor3 = COLORS.text,
        Parent = switch,
    })
    corner(knob, 9)

    local state = initialValue and true or false

    local function render()
        if state then
            switch.BackgroundColor3 = COLORS.green
            TweenService:Create(knob, TweenInfo.new(0.15), { Position = UDim2.new(1, -20, 0.5, -9) }):Play()
        else
            switch.BackgroundColor3 = COLORS.card2
            TweenService:Create(knob, TweenInfo.new(0.15), { Position = UDim2.new(0, 2, 0.5, -9) }):Play()
        end
    end

    switch.MouseButton1Click:Connect(function()
        state = not state
        render()
        if onChange then
            onChange(state)
        end
        saveConfig()
    end)

    render()

    return {
        Set = function(value)
            state = value and true or false
            render()
        end,
        Get = function()
            return state
        end,
    }
end

local function buildUI()
    local playerGui = LP:WaitForChild("PlayerGui")
    local old = playerGui:FindFirstChild("DiCiHub")
    if old then
        old:Destroy()
    end

    local gui = new("ScreenGui", {
        Name = "DiCiHub",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, playerGui)

    ---------------------------------------------------------------
    -- Khung chính
    ---------------------------------------------------------------
    local root = new("Frame", {
        Size = UDim2.fromOffset(460, 600),
        Position = UDim2.new(0.5, -230, 0.5, -300),
        BackgroundColor3 = COLORS.bg,
        BorderSizePixel = 0,
        Parent = gui,
    })
    corner(root, 14)
    new("UIStroke", { Color = COLORS.accent, Thickness = 1.4, Transparency = 0.35 }, root)

    ---------------------------------------------------------------
    -- Header
    ---------------------------------------------------------------
    local header = new("Frame", {
        Size = UDim2.new(1, 0, 0, 40),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        Parent = root,
    })
    corner(header, 14)
    new("Frame", {
        Size = UDim2.new(1, 0, 0, 14),
        Position = UDim2.new(0, 0, 1, -14),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        Parent = header,
    })

    new("TextLabel", {
        Size = UDim2.new(1, -110, 1, 0),
        Position = UDim2.fromOffset(12, 0),
        BackgroundTransparency = 1,
        Font = Enum.Font.GothamBlack,
        TextSize = 17,
        TextColor3 = COLORS.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "DiCi HUB",
        Parent = header,
    })

    new("TextLabel", {
        Size = UDim2.fromOffset(120, 14),
        Position = UDim2.new(0, 96, 0, 22),
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 10,
        TextColor3 = COLORS.subtext,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "Blox Fruits • v1.0",
        Parent = header,
    })

    local minBtn = new("TextButton", {
        Size = UDim2.fromOffset(24, 24),
        Position = UDim2.new(1, -58, 0, 8),
        BackgroundColor3 = COLORS.card2,
        Font = Enum.Font.GothamBold,
        TextSize = 14,
        TextColor3 = COLORS.text,
        Text = "–",
        AutoButtonColor = false,
        Parent = header,
    })
    corner(minBtn, 6)

    local hideBtn = new("TextButton", {
        Size = UDim2.fromOffset(24, 24),
        Position = UDim2.new(1, -30, 0, 8),
        BackgroundColor3 = COLORS.red,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = COLORS.text,
        Text = "×",
        AutoButtonColor = false,
        Parent = header,
    })
    corner(hideBtn, 6)

    ---------------------------------------------------------------
    -- Body
    ---------------------------------------------------------------
    local body = new("Frame", {
        Size = UDim2.new(1, -20, 1, -50),
        Position = UDim2.fromOffset(10, 44),
        BackgroundTransparency = 1,
        Parent = root,
    })
    new("UIListLayout", {
        FillDirection = Enum.FillDirection.Vertical,
        Padding = UDim.new(0, 8),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, body)

    ---------------------------------------------------------------
    -- [1] Profile card
    ---------------------------------------------------------------
    local profileCard = new("Frame", {
        Size = UDim2.new(1, 0, 0, 92),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        LayoutOrder = 1,
        Parent = body,
    })
    corner(profileCard, 10)

    local avatar = new("ImageLabel", {
        Size = UDim2.fromOffset(68, 68),
        Position = UDim2.fromOffset(12, 12),
        BackgroundColor3 = COLORS.card2,
        Image = getAvatarUrl(LP.UserId),
        BorderSizePixel = 0,
        Parent = profileCard,
    })
    corner(avatar, 10)

    local displayLabel = new("TextLabel", {
        Size = UDim2.new(1, -110, 0, 20),
        Position = UDim2.fromOffset(92, 14),
        BackgroundTransparency = 1,
        Font = Enum.Font.GothamBold,
        TextSize = 14,
        TextColor3 = COLORS.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = LP.DisplayName or LP.Name,
        Parent = profileCard,
    })

    local userLabel = new("TextLabel", {
        Size = UDim2.new(1, -110, 0, 16),
        Position = UDim2.fromOffset(92, 34),
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 12,
        TextColor3 = COLORS.subtext,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "@" .. LP.Name .. "  •  ID " .. tostring(LP.UserId),
        Parent = profileCard,
    })

    local jobLabel = new("TextLabel", {
        Size = UDim2.new(1, -110, 0, 16),
        Position = UDim2.fromOffset(92, 52),
        BackgroundTransparency = 1,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = COLORS.accent2,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "Server: " .. string.sub(currentServerId(), 1, 18),
        Parent = profileCard,
    })
    UI.JobLabel = jobLabel

    local viewport = new("ViewportFrame", {
        Size = UDim2.fromOffset(84, 84),
        Position = UDim2.new(1, -96, 0, 4),
        BackgroundColor3 = COLORS.card2,
        BackgroundTransparency = 0.25,
        Parent = profileCard,
    })
    corner(viewport, 10)
    renderCharacterPreview(viewport)

    ---------------------------------------------------------------
    -- [2] Status card
    ---------------------------------------------------------------
    local statusCard = new("Frame", {
        Size = UDim2.new(1, 0, 0, 52),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        LayoutOrder = 2,
        Parent = body,
    })
    corner(statusCard, 10)

    local statusLabel = new("TextLabel", {
        Size = UDim2.new(1, -20, 0, 20),
        Position = UDim2.fromOffset(10, 8),
        BackgroundTransparency = 1,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = COLORS.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "Trạng thái: Idle",
        Parent = statusCard,
    })
    UI.StatusLabel = statusLabel
    State.Status = "Idle"

    local hintLabel = new("TextLabel", {
        Size = UDim2.new(1, -20, 0, 16),
        Position = UDim2.fromOffset(10, 28),
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextColor3 = COLORS.subtext,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "Phím tắt ẩn/hiện: RightCtrl",
        Parent = statusCard,
    })

    ---------------------------------------------------------------
    -- [3] Toggle card
    ---------------------------------------------------------------
    local toggleCard = new("Frame", {
        Size = UDim2.new(1, 0, 0, 144),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        LayoutOrder = 3,
        Parent = body,
    })
    corner(toggleCard, 10)

    local toggleList = new("Frame", {
        Size = UDim2.new(1, -20, 1, -16),
        Position = UDim2.fromOffset(10, 8),
        BackgroundTransparency = 1,
        Parent = toggleCard,
    })
    new("UIListLayout", {
        FillDirection = Enum.FillDirection.Vertical,
        Padding = UDim.new(0, 4),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, toggleList)

    createToggle(toggleList, "Auto Collect (Fruit Sniper)", Config.AutoCollect, function(v)
        Config.AutoCollect = v
        if v then lastFruitSeen = os.clock() end
    end)
    createToggle(toggleList, "Auto Store Fruit", Config.AutoStore, function(v)
        Config.AutoStore = v
    end)
    createToggle(toggleList, "Auto Server Hop", Config.AutoHop, function(v)
        Config.AutoHop = v
    end)
    createToggle(toggleList, "Auto chọn phe Hải Quân", Config.AutoNavy, function(v)
        Config.AutoNavy = v
        if not v then State.NavyDone = false end
    end)

    ---------------------------------------------------------------
    -- [4] Telegram card
    ---------------------------------------------------------------
    local tgCard = new("Frame", {
        Size = UDim2.new(1, 0, 0, 140),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        LayoutOrder = 4,
        Parent = body,
    })
    corner(tgCard, 10)

    new("TextLabel", {
        Size = UDim2.new(1, -20, 0, 16),
        Position = UDim2.fromOffset(10, 6),
        BackgroundTransparency = 1,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextColor3 = COLORS.accent2,
        TextXAlignment = Enum.TextXAlignment.Left,
        Text = "TELEGRAM ALERT",
        Parent = tgCard,
    })

    local tokenBox = new("TextBox", {
        Size = UDim2.new(1, -20, 0, 26),
        Position = UDim2.fromOffset(10, 26),
        BackgroundColor3 = COLORS.card2,
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = COLORS.text,
        PlaceholderText = "Bot Token (123456:ABC-DEF...)",
        PlaceholderColor3 = COLORS.subtext,
        TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false,
        Text = tostring(Config.BotToken or ""),
        Parent = tgCard,
    })
    corner(tokenBox, 6)
    new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, tokenBox)

    local chatBox = new("TextBox", {
        Size = UDim2.new(1, -20, 0, 26),
        Position = UDim2.fromOffset(10, 58),
        BackgroundColor3 = COLORS.card2,
        BorderSizePixel = 0,
        Font = Enum.Font.Code,
        TextSize = 11,
        TextColor3 = COLORS.text,
        PlaceholderText = "Chat ID (vd: 123456789)",
        PlaceholderColor3 = COLORS.subtext,
        TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false,
        Text = tostring(Config.ChatId or ""),
        Parent = tgCard,
    })
    corner(chatBox, 6)
    new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, chatBox)

    tokenBox.FocusLost:Connect(function()
        Config.BotToken = tokenBox.Text
        saveConfig()
    end)
    chatBox.FocusLost:Connect(function()
        Config.ChatId = chatBox.Text
        saveConfig()
    end)

    local tgToggleRow = new("Frame", {
        Size = UDim2.new(1, -20, 0, 28),
        Position = UDim2.fromOffset(10, 90),
        BackgroundTransparency = 1,
        Parent = tgCard,
    })
    createToggle(tgToggleRow, "Bật thông báo Telegram", Config.NotifyEnabled, function(v)
        Config.NotifyEnabled = v
    end)

    local testBtn = new("TextButton", {
        Size = UDim2.fromOffset(120, 24),
        Position = UDim2.new(1, -130, 0, 108),
        BackgroundColor3 = COLORS.accent,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextColor3 = COLORS.text,
        Text = "Test gửi tin",
        AutoButtonColor = true,
        Parent = tgCard,
    })
    corner(testBtn, 6)

    local tgResult = new("TextLabel", {
        Size = UDim2.new(1, -140, 0, 24),
        Position = UDim2.fromOffset(10, 106),
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextColor3 = COLORS.subtext,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = "Chưa gửi tin nào",
        Parent = tgCard,
    })

    testBtn.MouseButton1Click:Connect(function()
        Config.BotToken = tokenBox.Text
        Config.ChatId = chatBox.Text
        saveConfig()
        local msg = table.concat({
            "🔔 [DiCi Hub] TEST THÔNG BÁO",
            "• Người chơi : " .. tostring(LP.DisplayName) .. " (@" .. tostring(LP.Name) .. ")",
            "• Server ID  : " .. currentServerId(),
            "• PlaceId    : " .. tostring(game.PlaceId),
            "• Thời gian  : " .. currentTimeString(),
            "Nếu bạn đọc được tin này, cấu hình Telegram đã đúng.",
        }, "\n")
        local oldNotify = Config.NotifyEnabled
        Config.NotifyEnabled = true      -- test phải gửi được kể cả khi công tắc đang tắt
        local okSend, msgSend = telegramSend(msg, nil)
        Config.NotifyEnabled = oldNotify
        if okSend then
            tgResult.TextColor3 = COLORS.green
            tgResult.Text = "Đã gửi tin test thành công"
        else
            tgResult.TextColor3 = COLORS.red
            tgResult.Text = tostring(msgSend)
        end
    end)

    ---------------------------------------------------------------
    -- [5] Action row
    ---------------------------------------------------------------
    local actionRow = new("Frame", {
        Size = UDim2.new(1, 0, 0, 34),
        BackgroundTransparency = 1,
        LayoutOrder = 5,
        Parent = body,
    })

    local startBtn = new("TextButton", {
        Size = UDim2.new(0.5, -4, 1, 0),
        BackgroundColor3 = COLORS.green,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = COLORS.text,
        Text = "BẮT ĐẦU",
        AutoButtonColor = true,
        Parent = actionRow,
    })
    corner(startBtn, 8)

    local navyBtn = new("TextButton", {
        Size = UDim2.new(0.5, -4, 1, 0),
        Position = UDim2.new(0.5, 4, 0, 0),
        BackgroundColor3 = COLORS.accent,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextColor3 = COLORS.text,
        Text = "VÀO HẢI QUÂN",
        AutoButtonColor = true,
        Parent = actionRow,
    })
    corner(navyBtn, 8)

    startBtn.MouseButton1Click:Connect(function()
        if State.Running then
            stopLoop()
            startBtn.Text = "BẮT ĐẦU"
            startBtn.BackgroundColor3 = COLORS.green
        else
            startBtn.Text = "DỪNG"
            startBtn.BackgroundColor3 = COLORS.red
            mainLoop()
        end
    end)

    navyBtn.MouseButton1Click:Connect(function()
        task.spawn(function()
            local okJoin, msgJoin = joinNavy()
            if not okJoin then
                setStatus("Hải Quân: " .. tostring(msgJoin))
            end
        end)
    end)

    ---------------------------------------------------------------
    -- Nút nổi khi ẩn UI
    ---------------------------------------------------------------
    local floatBtn = new("TextButton", {
        Size = UDim2.fromOffset(44, 44),
        Position = UDim2.fromOffset(20, 120),
        BackgroundColor3 = COLORS.accent,
        Font = Enum.Font.GothamBlack,
        TextSize = 14,
        TextColor3 = COLORS.text,
        Text = "DiCi",
        Visible = false,
        AutoButtonColor = true,
        Parent = gui,
    })
    corner(floatBtn, 22)
    new("UIStroke", { Color = COLORS.text, Thickness = 1, Transparency = 0.6 }, floatBtn)
    makeDraggable(floatBtn, floatBtn)

    hideBtn.MouseButton1Click:Connect(function()
        root.Visible = false
        floatBtn.Visible = true
    end)
    floatBtn.MouseButton1Click:Connect(function()
        root.Visible = true
        floatBtn.Visible = false
    end)

    ---------------------------------------------------------------
    -- Thu gọn / mở rộng
    ---------------------------------------------------------------
    local minimized = false
    local fullSize = root.Size
    minBtn.MouseButton1Click:Connect(function()
        minimized = not minimized
        if minimized then
            body.Visible = false
            root.Size = UDim2.fromOffset(460, 40)
            minBtn.Text = "+"
        else
            body.Visible = true
            root.Size = fullSize
            minBtn.Text = "–"
        end
    end)

    makeDraggable(root, header)

    -- Cập nhật avatar / viewport khi respawn hoặc đổi nhân vật
    local function refreshProfile()
        displayLabel.Text = LP.DisplayName or LP.Name
        userLabel.Text = "@" .. LP.Name .. "  •  ID " .. tostring(LP.UserId)
        jobLabel.Text = "Server: " .. string.sub(currentServerId(), 1, 18)
        avatar.Image = getAvatarUrl(LP.UserId)
        renderCharacterPreview(viewport)
    end

    LP.CharacterAdded:Connect(function()
        task.wait(1.5)
        refreshProfile()
    end)
    LP.OnTeleport:Connect(function()
        jobLabel.Text = "Server: đang teleport..."
    end)

    -- Cập nhật JobId định kỳ (tránh trường hợp đổi server)
    task.spawn(function()
        while gui.Parent do
            pcall(function()
                if UI.JobLabel and UI.JobLabel.Parent then
                    UI.JobLabel.Text = "Server: " .. string.sub(currentServerId(), 1, 18)
                end
            end)
            task.wait(3)
        end
    end)

    -- Phím tắt ẩn/hiện
    UserInputService.InputBegan:Connect(function(input, processed)
        if processed then
            return
        end
        if input.KeyCode == Enum.KeyCode.RightControl then
            root.Visible = not root.Visible
            floatBtn.Visible = not root.Visible
        end
    end)

    return gui
end

--=====================================================================
-- SECTION 15. KHỞI ĐỘNG
--=====================================================================
local okUI, uiResult = pcall(buildUI)
if not okUI then
    warn("[DiCi Hub] Lỗi build UI: " .. tostring(uiResult))
end

setStatus("Sẵn sàng")

-- Thông báo khởi động ra console để dễ debug
print("[DiCi Hub] Loaded | Player: " .. tostring(LP.Name)
    .. " | PlaceId: " .. tostring(game.PlaceId)
    .. " | JobId: " .. currentServerId()
    .. " | HTTP: " .. (HttpRequest and "OK" or "KHÔNG HỖ TRỢ"))

-- Tự chạy auto ngay nếu người dùng đã bật trong config cũ
if Config.AutoCollect or Config.AutoHop or Config.AutoNavy then
    if State.Running == false then
        task.spawn(function()
            task.wait(1)
            mainLoop()
        end)
    end
end