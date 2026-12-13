script_name("SofterRadmira Hub")
script_description("SofterRadmira Hub: fishing, trucking, train, hunting, Svalka, and metal detector")
script_author("SofterRadmira")
script_version("6.2")

local imgui    = require("mimgui")
local encoding = require("encoding")
local ffi      = require("ffi")
local inicfg   = require("inicfg")
local raknet   = require("samp.raknet")
local sampfuncs = require("sampfuncs")
local bit = require("bit")
local vkeys = require("vkeys")
local trainbot = {
    enabled = false,
    station = "",
    distance = 99999,
    speed = { min = 0, max = 0 },
    checkpoint = { position = { x = 0, y = 0, z = 0 }, isFinish = false },
    key = 0,
    dissync = false,
    moveToken = 0,
}
local ev = require("lib.samp.events")

ffi.cdef[[
void keybd_event(unsigned char bVk, unsigned char bScan, unsigned long dwFlags, unsigned long dwExtraInfo);
]]

-- Real Windows key events so overlay tools (NohBoard) can see the train autopilot keys.
trainbot.keyDown = {}
trainbot.keyScan = { [0x57] = 0x11, [0x53] = 0x1F } -- W, S

function trainbot.showKey(vk, down)
    if (trainbot.keyDown[vk] or false) == down then return end
    if down and (sampIsChatInputActive() or sampIsDialogActive()) then return end
    trainbot.keyDown[vk] = down
    ffi.C.keybd_event(vk, trainbot.keyScan[vk] or 0, down and 0 or 2, 0)
end

function trainbot.releaseKeys()
    trainbot.showKey(0x57, false)
    trainbot.showKey(0x53, false)
end

local math_floor = math.floor
local math_abs   = math.abs
local math_cos   = math.cos
local math_sin   = math.sin

local OHOTA_KEY_DOWN_MS = 300
local OHOTA_KEY_REPEAT_DELAY_MS = 600
local STILL_ANIMAL_TIMEOUT_SECONDS = 20
local ANIMAL_MOVE_EPSILON = 0.01
local ANIMAL_PICKUP_DISTANCE = 5.0
local CAMERA_MODE_ADDRESS = 0xB6F1A8
local SCREEN_ASPECT_RATIO_ADDRESS = 0xC3EFA4
local CROSSHAIR_OFFSET_X_ADDRESS = 0xB6EC10
local CROSSHAIR_OFFSET_Y_ADDRESS = 0xB6EC14
local BONE_POSITION_ADDRESS = 0x5E4280
local CAMERA_MODE_SNIPER, CAMERA_MODE_RIFLE = 53, 55
local CAMERA_MODE_AIM_3, CAMERA_MODE_AIM_4 = 7, 8
local AIM_CAMERA_MODES = {
    [CAMERA_MODE_SNIPER] = true,
    [CAMERA_MODE_RIFLE] = true,
    [CAMERA_MODE_AIM_3] = true,
    [CAMERA_MODE_AIM_4] = true,
}
local AIM_CROSSHAIR_X, AIM_CROSSHAIR_Y = 339.1, 179.1
local HEAD_BONE_ID = 8
local OHOTA_DEG_TO_RAD = 0.017453292
local OHOTA_PI = 3.14159265
local animalLastState, deadAnimals, collectedDeadAnimals = {}, {}, {}

local getBonePosition = ffi.cast("int (__thiscall*)(void*, float*, int, bool)", BONE_POSITION_ADDRESS)
local function getBodyPartCoordinates(id, handle)
    local pedptr = getCharPointer(handle)
    local vec = ffi.new("float[3]")
    getBonePosition(ffi.cast("void*", pedptr), vec, id, true)
    return vec[0], vec[1], vec[2]
end

local OhotaClicker = {}
OhotaClicker.__index = OhotaClicker

function OhotaClicker:new(button, repeatDelay)
    return setmetatable({
        button = button,
        repeatDelay = repeatDelay,
        running = false,
        keyDown = false,
        generation = 0,
    }, self)
end

function OhotaClicker:Start()
    if self.running then return end
    self.generation = self.generation + 1
    local generation = self.generation
    self.running = true
    lua_thread.create(function()
        while self.running and generation == self.generation do
            setVirtualKeyDown(self.button, true)
            self.keyDown = true
            wait(OHOTA_KEY_DOWN_MS)
            if generation ~= self.generation then return end
            setVirtualKeyDown(self.button, false)
            self.keyDown = false
            wait(self.repeatDelay)
        end
        if generation == self.generation then self.running = false end
    end)
end

function OhotaClicker:Stop()
    self.generation = self.generation + 1
    self.running = false
    if self.keyDown then
        setVirtualKeyDown(self.button, false)
        self.keyDown = false
    end
end

local animalInfo = {
    [15555] = {
        name = "\206\235\229\237\252",
        health = {
            [100] = { 3, 0xFF00FF00 },
            [65] = { 2, 0xFFFF9D00 },
            [30] = { 1, 0xFFFF0000 },
        },
    },
    [15556] = {
        name = "\202\224\225\224\237",
        health = {
            [100] = { 7, 0xFF00FF00 },
            [85] = { 6, 0xFF55E100 },
            [70] = { 5, 0xFFAAC300 },
            [55] = { 4, 0xFFFFA500 },
            [40] = { 3, 0xFFFF6E00 },
            [25] = { 2, 0xFFFF3700 },
            [10] = { 1, 0xFFFF0000 },
        },
    },
}

local ohotaTracerColors = {
    { name = "\199\229\235\184\237\251\233", value = 0xFF00FF00 },
    { name = "\202\240\224\241\237\251\233", value = 0xFFFF3030 },
    { name = "\209\232\237\232\233", value = 0xFF3399FF },
    { name = "\198\184\235\242\251\233", value = 0xFFFFFF00 },
    { name = "\193\229\235\251\233", value = 0xFFFFFFFF },
}
local ohotaLiveLabelColors = {
    { name = "\207\238 \231\228\238\240\238\226\252\254" },
    { name = "\199\229\235\184\237\251\233", value = 0xFF00FF00 },
    { name = "\202\240\224\241\237\251\233", value = 0xFFFF3030 },
    { name = "\209\232\237\232\233", value = 0xFF3399FF },
    { name = "\198\184\235\242\251\233", value = 0xFFFFFF00 },
    { name = "\193\229\235\251\233", value = 0xFFFFFFFF },
}
local ohotaDeadLabelColors = {
    { name = "\209\229\240\251\233", value = 0xFF808080 },
    { name = "\199\229\235\184\237\251\233", value = 0xFF00FF00 },
    { name = "\202\240\224\241\237\251\233", value = 0xFFFF3030 },
    { name = "\209\232\237\232\233", value = 0xFF3399FF },
    { name = "\198\184\235\242\251\233", value = 0xFFFFFF00 },
    { name = "\193\229\235\251\233", value = 0xFFFFFFFF },
}

encoding.default = "CP1251"
local u8 = encoding.UTF8
local function ru(text) return u8:decode(text) end

ffi.cdef[[
int __stdcall MoveFileExA(const char* existing, const char* new, unsigned long flags);
]]

local svalka = {
    active = imgui.new.bool(false),
    iniName = "softerradmiraSvalka.ini",
    command = "softerradmiraSvalka",
    page = 1,
    font = renderCreateFont("Arial", 11, 5),
    drawColors = {
        4294641158, 4294670598, 4294441734, 4278640123,
        4278590715, 4287563515, 4278647573, 4281726305,
    },
    colorNames = {
        "Красный", "Оранжевый", "Желтый", "Голубой",
        "Синий", "Фиолетовый", "Зеленый", "Мятно-Зеленый",
    },
    items = {},
    itemsByModel = {},
}

-- Предмет: { "ключ_в_ini", "Название", ID_модели, [доп. ID], label = "подпись на экране" }
-- Чтобы добавить предмет, допишите строку в нужную группу: меню, ini и ВХ подхватят его сами.
svalka.pages = {
    { name = "Техника", groups = {
        { title = "Целая техника", column = 1, items = {
            { "tsm", "Телефон Samsung", 10709 },
            { "tonok", "Телефон Nokia 3310", 10707 },
            { "sothp", "Телефон Nokia", 10708 },
            { "tiph", "Телефон iPhone", 10710 },
            { "nout", "Ноутбук", 10505 },
            { "nouappl", "Ноутбук Apple", 10723 },
            { "sysblock", "Системный блок", 10715 },
            { "gitoskut", "Гироскутер", 13930 },
            { "sputnik", "Спутник", 13922 },
            { "telek", "Телевизор", 10508 },
        } },
        { title = "Сломанная техника / запчасти", column = 2, items = {
            { "siph", "Сломанный iPhone", 10826 },
            { "sltelik", "Сломанный Телевизор", 10509, label = "Сломанный телевизор" },
            { "zapcknoutu", "Запчасти к ноутбуку", 10828 },
            { "zapiph", "Запчасти к iPhone", 10827 },
        } },
    } },
    { name = "Запчасти", groups = {
        { title = "Детали и агрегаты", column = 1, items = {
            { "akkum", "Аккумулятор", 10834 },
            { "inst", "Инструменты", 10831 },
            { "zapkrulamg", "Запчасти к рулю AMG", 13951 },
            { "svarka", "Сварка", 10832 },
            { "dvigalo", "Двигатель", 13949 },
            { "lobglass", "Лобовое стекло", 13952 },
            { "diski", "Колесо", 10833, 10722 },
        } },
        { title = "Сиденья", column = 2, items = {
            { "gonsiden", "Гоночное сиденье", 10706 },
            { "oldsiden", "Старое сиденье", 10704 },
            { "blacksiden", "Черное сиденье", 634, 10705 },
        } },
        { title = "Рули", column = 2, items = {
            { "oldrulamg", "Старый руль AMG", 13950 },
            { "rulmersamg", "Руль Mercedes AMG", 10718 },
            { "rulnissgtr", "Руль Nissan GTR", 10719 },
            { "rultaz", "Руль TAZ 2101", 10717 },
        } },
    } },
    { name = "Монеты и модели", groups = {
        { title = "Золотые монеты", column = 1, items = {
            { "gdrub", "Золотой Рубль", 10711, label = "Золотой рубль" },
            { "gdtworub", "Золотые Два Рубля", 10712, label = "Золотые два рубля" },
            { "gdcherv", "Золотой Червонец", 10713, label = "Золотой червонец" },
            { "gdpatdes", "Золотые Пятьдесят", 10714, label = "Золотые пятьдесят" },
        } },
        { title = "Модели автомобилей", column = 2, items = {
            { "modvolg", "Модель Волга", 13927, label = "Модель \"Волга\"" },
            { "modrafik", "Модель РАФ-2203", 13929 },
            { "vazik", "Модель ВАЗ-2109", 13928 },
        } },
    } },
    { name = "Разное / Мусор", groups = {
        { title = "Кристаллы и полезный лут", column = 1, items = {
            { "zcrist", "Зеленый кристалл", 13925 },
            { "scrist", "Синий кристалл", 13926 },
            { "fcrist", "Фиолетовый кристалл", 13924 },
            { "rcrist", "Красный кристалл", 13923 },
            { "trapka", "Тряпка", 10816 },
            { "ximia", "Химия", 13948 },
            { "shpric", "Шприц", 10819 },
            { "butalka", "Бутылка", 10818 },
            { "ahikspatr", "Ящик с патронами", 10702 },
            { "otmach", "Отмычка", 10716 },
            { "metall", "Металл", 1044 },
            { "glushak", "Глушитель", 10825 },
        } },
        { title = "Сейфы, станки и ключи", column = 2, items = {
            { "crackbank", "Сломанный банкомат", 10703 },
            { "stanok", "Станок", 10721 },
            { "ceif", "Старый сейф", 10720 },
            { "key", "КЛЮЧИ", 15411 },
        } },
    } },
    { name = "Новые предметы", groups = {
        { title = "Антиквариат", column = 1, items = {
            { "n_binokl", "Бинокль", 13931 },
            { "n_teleskop", "Телескоп", 13932 },
            { "n_comspider", "Комиксы (Spider Man)", 13933 },
            { "n_comninja", "Комиксы (Ninja)", 13934 },
            { "n_combakugan", "Комиксы (Bakugan)", 13935 },
            { "n_klavrgb", "Клавиатура RGB", 13936 },
            { "n_klav", "Клавиатура", 13937 },
            { "n_shahmaty", "Шахматы", 13938 },
            { "n_zontskl", "Складной зонтик", 13939 },
            { "n_zont", "Зонтик", 13940 },
            { "n_piramidka", "Пирамидка", 13941 },
            { "n_samokat", "Самокат", 13942 },
            { "n_prishelec", "Фигурка пришельца", 13943 },
            { "n_poni", "Фигурка пони", 13944 },
            { "n_psp", "PSP", 13945 },
            { "n_console", "Игровая консоль", 16196 },
            { "n_vinil", "Виниловая пластинка", 16197 },
        } },
        { title = "Сломанное и запчасти", column = 2, items = {
            { "n_slproig", "Сломанный проигрыватель", 16198 },
            { "n_zapproig", "Запчасти проигрывателя", 16199 },
            { "n_slsabv", "Сломанный сабвуфер", 16200 },
            { "n_zapsabv", "Запчасти сабвуфера", 16201 },
            { "n_slmetdet", "Сломанный металлоискатель", 16202 },
            { "n_zapmetdet", "Запчасти металлоискателя", 16203 },
            { "n_polotno", "Полотно для лопаты", 16204 },
            { "n_cherenok", "Черенок для лопаты", 16205 },
            { "n_sldiag", "Сломанный аппарат диагн-ки", 16206 },
            { "n_zapdiag", "Запчасти аппарата диагн-ки", 16207 },
        } },
        { title = "Часы, одежда, прочее", column = 2, items = {
            { "n_chkorpus", "Корпус наручных часов", 16208 },
            { "n_chremesh", "Ремешок наручных часов", 16209 },
            { "n_chmech", "Механизм наручных часов", 16210 },
            { "n_chsteklo", "Стекло наручных часов", 16211 },
            { "n_meshok", "Мешочек для драгоценностей", 16212 },
            { "n_futbolka", "Футболка", 16213 },
            { "n_krossovki", "Кроссовки", 16214 },
            { "n_jeans", "Джинсы", 16215 },
        } },
    } },
}

do
    local defaults = { whobjects = {}, settings = { colortr = 0, sizetr = 1, colortx = 0 } }
    for _, page in ipairs(svalka.pages) do
        for _, group in ipairs(page.groups) do
            for _, item in ipairs(group.items) do
                defaults.whobjects[item[1]] = false
            end
        end
    end

    -- тот же ini, что и у VoltSvalka: ранее выбранные предметы сохраняются
    svalka.cfg = inicfg.load(defaults, svalka.iniName)
    if not doesFileExist(getWorkingDirectory() .. "\\config\\" .. svalka.iniName) then
        inicfg.save(svalka.cfg, svalka.iniName)
    end

    for _, page in ipairs(svalka.pages) do
        for _, group in ipairs(page.groups) do
            for _, item in ipairs(group.items) do
                item.key, item.name = item[1], item[2]
                item.checkbox = item.name .. "##svalka_" .. item.key
                item.label = ru(item.label or item.name)
                item.enabled = imgui.new.bool(svalka.cfg.whobjects[item.key] and true or false)
                svalka.items[#svalka.items + 1] = item
                for i = 3, #item do svalka.itemsByModel[item[i]] = item end
            end
        end
    end

    local settings = svalka.cfg.settings
    svalka.thickness = imgui.new.int(tonumber(settings.sizetr) or 1)
    svalka.lineColor = imgui.new.int(tonumber(settings.colortr) or 0)
    svalka.textColor = imgui.new.int(tonumber(settings.colortx) or 0)
end
svalka.colorsConst = imgui.new["const char*"][#svalka.colorNames](svalka.colorNames)

svalka.saveConfig = function()
    svalka.cfg.settings.sizetr = svalka.thickness[0]
    svalka.cfg.settings.colortr = svalka.lineColor[0]
    svalka.cfg.settings.colortx = svalka.textColor[0]
    for _, item in ipairs(svalka.items) do svalka.cfg.whobjects[item.key] = item.enabled[0] end
    if not inicfg.save(svalka.cfg, svalka.iniName) then
        print("[SofterRadmira Hub] Failed to save " .. svalka.iniName)
    end
end

svalka.setItems = function(groups, state)
    for _, group in ipairs(groups) do
        for _, item in ipairs(group.items) do item.enabled[0] = state end
    end
    svalka.saveConfig()
end

local ImVec2 = imgui.ImVec2
local ImVec4 = imgui.ImVec4
local Cond   = imgui.Cond

local VERSION  = "6.2"
local INI_NAME = "SofterRadmiraFish_red.ini"

--================= =================--
local DEFAULTS = {
    Opacity = 0.97,
    AccentR = 0.92, AccentG = 0.16, AccentB = 0.22,
    HookMin = 65, HookMax = 75, HookDelay = 0,
    Timeout1 = 20, Timeout2 = 5, Timeout3 = 10,
    Watchdog = true,
    PressEnter = true, EnterDelay = 150,
    CloseEsc = true, EscDelay = 100,
    AutoRestart = true,
    StopAfter = 0,
    ChatMsgs = true,
    Notifs = true,
    Hud = true, HudPos = 0,
    MenuKey = 0,
    TruckMax = true, TruckMinPrice = "10000", TruckType = 0, TruckDebug = false,
    AutoUpdate = false,
    TelegramEnabled = false,
    TelegramChatId = "",
    TelegramToken = "",
    TelegramDisconnect = true,
    TelegramAdmin = true,
    MetFound = 93, MetSearchTime = 90, MetHold = 1.3,
    UgonDelay = 100,
    UgonPanel = true, UgonPanelSide = 0, UgonDiag = true,
    MotoInterval = 100,
    Rainbow = false, RainbowSpeed = 3,
    Particles = 0, Round = 12, Glow = 1.0, Surface = 0, Shimmer = false,
    FontName = "Segoe UI", FontSize = 100,
}

local config = inicfg.load({ Settings = DEFAULTS }, INI_NAME)
if not config.Settings then config.Settings = {} end
for k, v in pairs(DEFAULTS) do
    if config.Settings[k] == nil then config.Settings[k] = v end
end
local cs = config.Settings

local OHOTA_CONFIG_NAME = "Ohota_v_lesy.ini"
local OHOTA_DEFAULTS = {
    Wh = false,
    Players = false,
    HeadDot = false,
    Dead = false,
    Distance = false,
    LiveLabelColor = 1,
    DeadLabelColor = 1,
    Tracers = false,
    TracerColor = 1,
    TracerWidth = 1.5,
    Aim = false,
    AutoY = false,
    Clear = false,
    BoarCorpse = 0,
}
local ohotaConfig = inicfg.load({ Ohota = OHOTA_DEFAULTS }, OHOTA_CONFIG_NAME)
if not ohotaConfig or not ohotaConfig.Ohota then
    error("Failed to load configuration: " .. OHOTA_CONFIG_NAME)
end
for key, value in pairs(OHOTA_DEFAULTS) do
    if ohotaConfig.Ohota[key] == nil then ohotaConfig.Ohota[key] = value end
end

local function validOhotaIndex(value, maximum)
    value = math.floor(tonumber(value) or 1)
    if value < 1 or value > maximum then return 1 end
    return value
end

local Ohota = {
    enabled = false,
    wh = imgui.new.bool(ohotaConfig.Ohota.Wh),
    players = imgui.new.bool(ohotaConfig.Ohota.Players),
    headDot = imgui.new.bool(ohotaConfig.Ohota.HeadDot),
    dead = imgui.new.bool(ohotaConfig.Ohota.Dead),
    distance = imgui.new.bool(ohotaConfig.Ohota.Distance),
    liveLabelColor = imgui.new.int(validOhotaIndex(ohotaConfig.Ohota.LiveLabelColor, 6) - 1),
    deadLabelColor = imgui.new.int(validOhotaIndex(ohotaConfig.Ohota.DeadLabelColor, 6) - 1),
    tracers = imgui.new.bool(ohotaConfig.Ohota.Tracers),
    tracerColor = imgui.new.int(validOhotaIndex(ohotaConfig.Ohota.TracerColor, 5) - 1),
    tracerWidth = imgui.new.float(math.max(1, math.min(5, tonumber(ohotaConfig.Ohota.TracerWidth) or 1.5))),
    aim = imgui.new.bool(ohotaConfig.Ohota.Aim),
    autoY = imgui.new.bool(ohotaConfig.Ohota.AutoY),
    clear = imgui.new.bool(ohotaConfig.Ohota.Clear),
    autoYClicker = OhotaClicker:new(vkeys.VK_Y, OHOTA_KEY_REPEAT_DELAY_MS),
    aimHandle = nil,
}

local OHOTA_LIVE_COLORS = {
    u8("\207\238 \231\228\238\240\238\226\252\254"), u8("\199\229\235\184\237\251\233"),
    u8("\202\240\224\241\237\251\233"), u8("\209\232\237\232\233"),
    u8("\198\184\235\242\251\233"), u8("\193\229\235\251\233"),
}
local OHOTA_DEAD_COLORS = {
    u8("\209\229\240\251\233"), u8("\199\229\235\184\237\251\233"),
    u8("\202\240\224\241\237\251\233"), u8("\209\232\237\232\233"),
    u8("\198\184\235\242\251\233"), u8("\193\229\235\251\233"),
}
local OHOTA_TRACER_COLORS = {
    u8("\199\229\235\184\237\251\233"), u8("\202\240\224\241\237\251\233"),
    u8("\209\232\237\232\233"), u8("\198\184\235\242\251\233"),
    u8("\193\229\235\251\233"),
}
local ohotaLiveColorItems = imgui.new["const char*"][#OHOTA_LIVE_COLORS](OHOTA_LIVE_COLORS)
local ohotaDeadColorItems = imgui.new["const char*"][#OHOTA_DEAD_COLORS](OHOTA_DEAD_COLORS)
local ohotaTracerColorItems = imgui.new["const char*"][#OHOTA_TRACER_COLORS](OHOTA_TRACER_COLORS)

local ohotaDirty, ohotaLastSave = false, 0
local function markOhotaDirty() ohotaDirty = true end

local function saveOhotaConfig()
    local settings = ohotaConfig.Ohota
    settings.Wh = Ohota.wh[0]
    settings.Players = Ohota.players[0]
    settings.HeadDot = Ohota.headDot[0]
    settings.Dead = Ohota.dead[0]
    settings.Distance = Ohota.distance[0]
    settings.LiveLabelColor = Ohota.liveLabelColor[0] + 1
    settings.DeadLabelColor = Ohota.deadLabelColor[0] + 1
    settings.Tracers = Ohota.tracers[0]
    settings.TracerColor = Ohota.tracerColor[0] + 1
    settings.TracerWidth = Ohota.tracerWidth[0]
    settings.Aim = Ohota.aim[0]
    settings.AutoY = Ohota.autoY[0]
    settings.Clear = Ohota.clear[0]
    if not inicfg.save(ohotaConfig, OHOTA_CONFIG_NAME) then
        error("Failed to save configuration: " .. OHOTA_CONFIG_NAME)
    end
    ohotaDirty = false
    ohotaLastSave = os.clock()
end

local S = {
    opacity     = imgui.new.float(cs.Opacity),
    accent      = imgui.new.float[3](cs.AccentR, cs.AccentG, cs.AccentB),
    hookMin     = imgui.new.int(cs.HookMin),
    hookMax     = imgui.new.int(cs.HookMax),
    hookDelay   = imgui.new.int(cs.HookDelay),
    t1          = imgui.new.int(cs.Timeout1),
    t2          = imgui.new.int(cs.Timeout2),
    t3          = imgui.new.int(cs.Timeout3),
    watchdog    = imgui.new.bool(cs.Watchdog),
    pressEnter  = imgui.new.bool(cs.PressEnter),
    enterDelay  = imgui.new.int(cs.EnterDelay),
    closeEsc    = imgui.new.bool(cs.CloseEsc),
    escDelay    = imgui.new.int(cs.EscDelay),
    autoRestart = imgui.new.bool(cs.AutoRestart),
    stopAfter   = imgui.new.int(cs.StopAfter),
    chat        = imgui.new.bool(cs.ChatMsgs),
    notifs      = imgui.new.bool(cs.Notifs),
    hud         = imgui.new.bool(cs.Hud),
    hudPos      = imgui.new.int(cs.HudPos),
    menuKey     = imgui.new.int(cs.MenuKey),
    truckMax    = imgui.new.bool(cs.TruckMax),
    truckPrice  = imgui.new.char[128](tostring(cs.TruckMinPrice)),
    truckType   = imgui.new.int(tonumber(cs.TruckType) or 0),
    truckDebug  = imgui.new.bool(cs.TruckDebug),
    autoUpdate  = imgui.new.bool(cs.AutoUpdate),
    telegramEnabled = imgui.new.bool(cs.TelegramEnabled),
    telegramChatId = imgui.new.char[64](tostring(cs.TelegramChatId)),
    telegramToken = imgui.new.char[128](tostring(cs.TelegramToken)),
    telegramDisconnect = imgui.new.bool(cs.TelegramDisconnect),
    telegramAdmin = imgui.new.bool(cs.TelegramAdmin),
    metFound = imgui.new.int(tonumber(cs.MetFound) or 93),
    metTime = imgui.new.int(tonumber(cs.MetSearchTime) or 90),
    metHold = imgui.new.float(tonumber(cs.MetHold) or 1.3),
    ugonDelay = imgui.new.int(tonumber(cs.UgonDelay) or 100),
    motoInterval = imgui.new.int(tonumber(cs.MotoInterval) or 100),
    ugonPanel = imgui.new.bool(cs.UgonPanel),
    ugonPanelSide = imgui.new.int(tonumber(cs.UgonPanelSide) or 0),
    ugonDiag = imgui.new.bool(cs.UgonDiag),
    rainbow = imgui.new.bool(cs.Rainbow),
    rainbowSpeed = imgui.new.int(tonumber(cs.RainbowSpeed) or 3),
    particles = imgui.new.int(tonumber(cs.Particles) or 0),
    round = imgui.new.int(tonumber(cs.Round) or 12),
    glow = imgui.new.float(tonumber(cs.Glow) or 1.0),
    surface = imgui.new.int(tonumber(cs.Surface) or 0),
    shimmer = imgui.new.bool(cs.Shimmer),
    fontFamily = imgui.new.int(0),
    fontSize = imgui.new.int(tonumber(cs.FontSize) or 100),
}

local dirty, lastSave = false, 0
local function markDirty() dirty = true end

local function save_config()
    cs.Opacity = S.opacity[0]
    cs.AccentR, cs.AccentG, cs.AccentB = S.accent[0], S.accent[1], S.accent[2]
    cs.HookMin, cs.HookMax, cs.HookDelay = S.hookMin[0], S.hookMax[0], S.hookDelay[0]
    cs.Timeout1, cs.Timeout2, cs.Timeout3 = S.t1[0], S.t2[0], S.t3[0]
    cs.Watchdog = S.watchdog[0]
    cs.PressEnter, cs.EnterDelay = S.pressEnter[0], S.enterDelay[0]
    cs.CloseEsc, cs.EscDelay = S.closeEsc[0], S.escDelay[0]
    cs.AutoRestart = S.autoRestart[0]
    cs.StopAfter = S.stopAfter[0]
    cs.ChatMsgs, cs.Notifs = S.chat[0], S.notifs[0]
    cs.Hud, cs.HudPos = S.hud[0], S.hudPos[0]
    cs.MenuKey = S.menuKey[0]
    cs.TruckMax = S.truckMax[0]
    cs.TruckMinPrice = ffi.string(S.truckPrice)
    cs.TruckType = S.truckType[0]
    cs.TruckDebug = S.truckDebug[0]
    cs.AutoUpdate = S.autoUpdate[0]
    cs.TelegramEnabled = S.telegramEnabled[0]
    cs.TelegramChatId = ffi.string(S.telegramChatId)
    cs.TelegramToken = ffi.string(S.telegramToken)
    cs.TelegramDisconnect = S.telegramDisconnect[0]
    cs.TelegramAdmin = S.telegramAdmin[0]
    cs.MetFound, cs.MetSearchTime, cs.MetHold = S.metFound[0], S.metTime[0], S.metHold[0]
    cs.UgonDelay = S.ugonDelay[0]
    cs.UgonPanel, cs.UgonPanelSide, cs.UgonDiag = S.ugonPanel[0], S.ugonPanelSide[0], S.ugonDiag[0]
    cs.MotoInterval = S.motoInterval[0]
    cs.Rainbow, cs.RainbowSpeed = S.rainbow[0], S.rainbowSpeed[0]
    cs.Particles, cs.Round, cs.Glow = S.particles[0], S.round[0], S.glow[0]
    cs.Surface, cs.Shimmer = S.surface[0], S.shimmer[0]
    cs.FontSize = S.fontSize[0]
    if S.fontName then cs.FontName = S.fontName end
    inicfg.save(config, INI_NAME)
    dirty = false
    lastSave = os.clock()
end

do
    ffi.cdef[[
    typedef struct {
        unsigned long cb; char* lpReserved; char* lpDesktop; char* lpTitle;
        unsigned long dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars;
        unsigned long dwFillAttribute, dwFlags;
        unsigned short wShowWindow, cbReserved2;
        char* lpReserved2;
        void* hStdInput;
        void* hStdOutput;
        void* hStdError;
    } SR_TG_STARTUPINFO;
    typedef struct { void* hProcess; void* hThread; unsigned long dwProcessId, dwThreadId; } SR_TG_PROCESS_INFO;
    int CreateProcessA(const char* app, char* cmd, void* pa, void* ta, int inherit, unsigned long flags, void* env, const char* dir, SR_TG_STARTUPINFO* si, SR_TG_PROCESS_INFO* pi);
    unsigned long WaitForSingleObject(void* h, unsigned long ms);
    int TerminateProcess(void* h, unsigned int exitCode);
    int CloseHandle(void* h);
    ]]

    local TG = {
        queue = {},
        running = false,
        initializedFor = "",
        updateId = 0,
        nextPoll = 0,
        curlPath = nil,
        requestId = 0,
        tmpDir = os.getenv("TEMP") or os.getenv("TMP") or ".",
    }

    do
        local root = os.getenv("SystemRoot") or "C:\\Windows"
        for _, path in ipairs({ root .. "\\Sysnative\\curl.exe", root .. "\\System32\\curl.exe" }) do
            local file = io.open(path, "rb")
            if file then
                file:close()
                TG.curlPath = path
                break
            end
        end
    end

    function TG.credentials()
        local chatId = ffi.string(S.telegramChatId):match("^%s*(.-)%s*$")
        local token = ffi.string(S.telegramToken):match("^%s*(.-)%s*$")
        if not S.telegramEnabled[0] or chatId == "" or token == "" then return nil, nil end
        return chatId, token
    end

    function TG.encodeUrl(text)
        return (text:gsub("[^%w%-_%.~]", function(char)
            return string.format("%%%02X", string.byte(char))
        end))
    end

    function TG.request(url)
        if not TG.curlPath then return nil, "curl.exe is unavailable" end
        TG.requestId = TG.requestId + 1
        local output = TG.tmpDir .. "\\sr_tg_" .. TG.requestId .. ".tmp"
        local command = string.format('"%s" -s -m 8 --ssl-no-revoke -o "%s" "%s"', TG.curlPath, output, url)
        local commandBuffer = ffi.new("char[?]", #command + 1)
        ffi.copy(commandBuffer, command)
        local startup = ffi.new("SR_TG_STARTUPINFO")
        startup.cb = ffi.sizeof(startup)
        local process = ffi.new("SR_TG_PROCESS_INFO")
        if ffi.C.CreateProcessA(nil, commandBuffer, nil, nil, 0, 0x08000000, nil, nil, startup, process) == 0 then
            os.remove(output)
            return nil, "CreateProcessA failed"
        end
        local waited = 0
        while ffi.C.WaitForSingleObject(process.hProcess, 0) ~= 0 and waited < 10000 do
            wait(50)
            waited = waited + 50
        end
        if waited >= 10000 then ffi.C.TerminateProcess(process.hProcess, 1) end
        ffi.C.CloseHandle(process.hProcess)
        ffi.C.CloseHandle(process.hThread)
        local body
        local file = io.open(output, "rb")
        if file then
            body = file:read("*a")
            file:close()
        end
        os.remove(output)
        if body and #body > 0 then return body end
        return nil, waited >= 10000 and "Telegram request timed out" or "Telegram returned an empty response"
    end

    function TG.enqueue(text)
        if not TG.credentials() then return end
        if #TG.queue >= 50 then
            print("[SofterRadmira Hub] Telegram queue is full; notification was dropped")
            return
        end
        TG.queue[#TG.queue + 1] = { method = "sendMessage", text = text }
    end

    function TG.api(method, params)
        local chatId, token = TG.credentials()
        if not chatId then return nil, "Telegram is disabled or not configured" end
        local url = "https://api.telegram.org/bot" .. token .. "/" .. method
        if params then url = url .. "?" .. params end
        local body, err = TG.request(url)
        if not body then return nil, err end
        local ok, data = pcall(decodeJson, body)
        if not ok or type(data) ~= "table" or not data.ok then
            return nil, "Telegram API error: " .. tostring(body)
        end
        return data
    end

    function TG.send(text)
        local chatId = select(1, TG.credentials())
        if not chatId then return end
        local nickname = u8:encode(TG.nickname or "Unknown", "CP1251")
        local message = string.format("[%s][%s]", nickname, TG.playerId or -1) ..
            os.date(" %H:%M:%S\n") .. tostring(text):gsub("{......}", "")
        TG.enqueue("chat_id=" .. TG.encodeUrl(chatId) ..
            "&text=" .. TG.encodeUrl(message))
    end

    function TG.processUpdate(update)
        local message = update.message
        local chatId = select(1, TG.credentials())
        if not (message and message.chat and tostring(message.chat.id) == tostring(chatId) and message.text) then return end
        local text = u8:decode(message.text)
        local command, argument = text:match("^/(%S+)%s*(.-)%s*$")
        if command == "info" then
            local id = select(2, sampGetPlayerIdByCharHandle(PLAYER_PED))
            TG.send("[" .. u8:encode(sampGetCurrentServerName(), "CP1251") .. "]\n" ..
                u8:encode(sampGetPlayerNickname(id), "CP1251") .. "\nID: " .. id ..
                "\nHP: " .. math.floor(getCharHealth(PLAYER_PED)))
        elseif command == "chat" and argument ~= "" then
            sampSendChat(argument)
            TG.send("Сообщение отправлено в чат: " .. u8:encode(argument, "CP1251"))
        elseif command == "q" then
            TG.send("Выходим из игры!")
            deleteChar(PLAYER_PED)
        elseif command == "getplayers" then
            TG.send("Игроков на сервере: " .. tostring(#getAllChars() - 1))
        elseif command == "poweroff" then
            TG.send("Выключаем компьютер...")
            os.execute("shutdown -s -t 0")
        elseif command == "help" then
            TG.send("/info\n/chat <текст>\n/q\n/getplayers\n/poweroff")
        end
    end

    function TG.handleUpdates(data)
        for _, update in ipairs(data.result or {}) do
            if update.update_id and update.update_id > TG.updateId then
                TG.updateId = update.update_id
            end
            TG.processUpdate(update)
        end
    end

    function TG.worker()
        if TG.running then return end
        TG.running = true
        lua_thread.create(function()
            while true do
                local chatId, token = TG.credentials()
                if chatId then
                    local identity = chatId .. "|" .. token
                    if TG.initializedFor ~= identity then
                        local ok, data, err = pcall(TG.api, "getUpdates", "offset=-1")
                        if ok and data then
                            local last = data.result and data.result[#data.result]
                            TG.updateId = last and last.update_id or 0
                            TG.initializedFor = identity
                            TG.nextPoll = 0
                            TG.enqueue("chat_id=" .. TG.encodeUrl(chatId) ..
                                "&text=" .. TG.encodeUrl("ХАБ подключён к Telegram."))
                        else
                            print("[SofterRadmira Hub] Telegram init failed: " .. tostring(err or data))
                            wait(5000)
                        end
                    elseif #TG.queue > 0 then
                        local item = table.remove(TG.queue, 1)
                        local ok, data, err = pcall(TG.api, item.method, item.text)
                        if not ok or not data then
                            print("[SofterRadmira Hub] Telegram send failed: " .. tostring(err or data))
                        end
                    elseif os.clock() >= TG.nextPoll then
                        local ok, data, err = pcall(TG.api, "getUpdates", "offset=" .. (TG.updateId + 1))
                        if ok and data then
                            local updateOk, updateError = pcall(TG.handleUpdates, data)
                            if not updateOk then
                                print("[SofterRadmira Hub] Telegram update failed: " .. tostring(updateError))
                            end
                            TG.nextPoll = os.clock() + 5
                        else
                            print("[SofterRadmira Hub] Telegram poll failed: " .. tostring(err or data))
                            TG.nextPoll = os.clock() + 10
                        end
                    else
                        wait(250)
                    end
                else
                    TG.initializedFor = ""
                    wait(1000)
                end
            end
        end)
    end

    function TG.onDisconnectPacket(id)
        if (id == 32 or id == 33 or id == 36 or id == 37)
            and not TG.disconnected and S.telegramDisconnect[0] and TG.credentials() then
            TG.disconnected = true
            TG.send("Отключились от сервера.")
        end
    end

    function TG.onSendRpc(id)
        if id == 25 and TG.disconnected and S.telegramDisconnect[0] and TG.credentials() then
            TG.disconnected = false
            TG.send("Вошли обратно на сервер.")
        end
    end

    function TG.onServerMessage(text)
        if not S.telegramAdmin[0] or not TG.credentials() then return end
        local adminWord = string.char(192, 228, 236, 232, 237, 232, 241, 242, 240, 224, 242, 238, 240)
        local toWord = string.char(228, 235, 255)
        local name = TG.nickname or ""
        local isReportReply = text:find("[RADMIR]", 1, true) ~= nil
        local isAdminChat = text:find("[A]", 1, true) ~= nil and text:find(name, 1, true) == nil
        local isAdminPm = text:find(adminWord, 1, true) ~= nil
            and text:find(toWord .. " " .. name, 1, true) ~= nil
        if isReportReply or isAdminChat or isAdminPm then
            TG.send("Написал админ: " .. u8:encode(text, "CP1251"))
        end
    end

    function TG.start()
        TG.playerId = select(2, sampGetPlayerIdByCharHandle(PLAYER_PED))
        TG.nickname = sampGetPlayerNickname(TG.playerId)
        if not TG.curlPath then
            print("[SofterRadmira Hub] Telegram disabled: curl.exe not found")
        end
        TG.worker()
    end

    S.telegram = TG
end

--================= ������ � ������� =================--
local Fonts = { body = nil, bold = nil, smallBold = nil, heading = nil }
local hubLogoTexture

local P = {
    bg       = { 0.035, 0.035, 0.043 },
    card     = { 0.070, 0.068, 0.080 },
    cardHi   = { 0.105, 0.098, 0.113 },
    border   = { 0.155, 0.135, 0.145 },
    borderHi = { 0.280, 0.170, 0.185 },
    text     = { 0.945, 0.935, 0.935 },
    muted    = { 0.620, 0.580, 0.590 },
    dim      = { 0.400, 0.365, 0.375 },
    success  = { 0.298, 0.780, 0.500 },
    warning  = { 0.960, 0.640, 0.200 },
    danger   = { 1.000, 0.280, 0.300 },
    accent   = { 0.92, 0.16, 0.22 },
}

local function update_accent()
    P.accent[1], P.accent[2], P.accent[3] = S.accent[0], S.accent[1], S.accent[2]
end
update_accent()

local function u32(c, a)
    local alpha = a
    if alpha == nil then
        if type(c[4]) == "number" then alpha = c[4] else alpha = 1.0 end
    end
    return imgui.ColorConvertFloat4ToU32(ImVec4(c[1], c[2], c[3], alpha))
end

local function clamp(v, lo, hi)
    if v < lo then return lo elseif v > hi then return hi end
    return v
end

local function now() return getGameTimer() / 1000 end

local function fmtTime(sec)
    sec = math_floor(sec)
    return string.format("%02d:%02d:%02d", math_floor(sec / 3600), math_floor((sec % 3600) / 60), sec % 60)
end

local function text(dl, x, y, col, str, font)
    if font then imgui.PushFont(font) end
    dl:AddText(ImVec2(x, y), col, str)
    if font then imgui.PopFont() end
end

local ohotaTextQueue = {}
local function queueOhotaLabel(label, x, y, color)
    ohotaTextQueue[#ohotaTextQueue + 1] = {
        label = u8(label),
        x = x,
        y = y,
        color = color,
    }
end

local function textWidth(str, font)
    if font then imgui.PushFont(font) end
    local s = imgui.CalcTextSize(str)
    if font then imgui.PopFont() end
    return s.x
end

--================= ����� ��������� =================--
local Log = {}
local function pushLog(msg, kind)
    table.insert(Log, 1, { time = os.date("%H:%M:%S"), msg = msg, kind = kind or "muted" })
    while #Log > 12 do table.remove(Log) end
end

local Notifications = { items = {}, maximum = 4, duration = 3.8 }

function Notifications.push(kind, title, description)
    if not S.notifs[0] then return end
    table.insert(Notifications.items, 1, {
        kind = kind or "info", title = title or "", description = description or "",
        createdAt = now(),
    })
    while #Notifications.items > Notifications.maximum do table.remove(Notifications.items) end
end

function Notifications.color(kind)
    if kind == "success" then return P.success end
    if kind == "warning" then return P.warning end
    if kind == "danger"  then return P.danger  end
    return P.accent
end

local function chatMsg(color, str)
    if S.chat[0] then sampAddChatMessage("{" .. color .. "}" .. ru("[Рыбалка]") .. " {FFFFFF}" .. str, -1) end
end

local function truckChat(str)
    if S.chat[0] then sampAddChatMessage("{FF3B3B}" .. ru("[Дальнобойщик]") .. " {FFFFFF}" .. str, -1) end
end

local function sendBytes(data)
    local bs = raknetNewBitStream()
    for i = 1, #data do raknetBitStreamWriteInt8(bs, data[i]) end
    raknetSendBitStream(bs)
    raknetDeleteBitStream(bs)
end

--================= ������: ������� =================--
local bot = {
    on = false,
    state = 0,
    timer = os.time(),
    startedAt = 0,
    runAccum = 0,
}
local stats = { catches = 0, restarts = 0 }

local STATE_NAMES = {
    [0] = ru("Остановлена"),
    [1] = ru("Ожидание поклёвки"),
    [2] = ru("Подсечка"),
    [3] = ru("Сбор улова"),
}

local function runTime()
    if bot.on then return bot.runAccum + (os.time() - bot.startedAt) end
    return bot.runAccum
end

local pktStart = {215, 2, 0, 0, 0, 0, 0, 21, 0, 0, 0, 79, 110, 80, 108, 97, 121, 101, 114, 67, 108, 105, 101, 110, 116, 83, 105, 100, 101, 75, 101, 121, 2, 0, 0, 0, 100, 18, 0, 0, 0}
local pktHook  = {215, 2, 0, 0, 0, 0, 0, 19, 0, 0, 0, 79, 110, 73, 110, 116, 101, 114, 97, 99, 116, 105, 111, 110, 115, 67, 108, 105, 99, 107, 2, 0, 0, 0, 100, 69, 0, 0, 0}
local pktTake  = {215, 2, 0, 0, 0, 0, 0, 16, 0, 0, 0, 79, 110, 68, 105, 97, 108, 111, 103, 82, 101, 115, 112, 111, 110, 115, 101, 8, 0, 0, 0, 100, 0, 0, 0, 0, 100, 1, 0, 0, 0, 100, 255, 255, 255, 255, 115, 0, 0, 0, 0}

local function sendFishPacket(data) sendBytes(data) end

local function fishRestart()
    bot.state = 1
    bot.timer = os.time()
    sendFishPacket(pktStart)
end

--================= ������: ������������ =================--
local truck = { enabled = false, last = "" }
local stopOhota
local stopTrucking -- Stop the truck module before starting another module

local function startBot()
    if bot.on then return end
    if truck.enabled then stopTrucking(true) end
    if trainbot.enabled then trainbot.stop() end
    if stopOhota then stopOhota(true) end
    if svalka.stop then svalka.stop(true) end
    if ezsim then ezsim.stop(true) end
    if metsearch then metsearch.stop(true) end
    bot.on = true
    bot.startedAt = os.time()
    fishRestart()
    pushLog(ru("Рыбалка запущена"), "success")
    Notifications.push("success", ru("Рыбалка"), ru("Бот включён"))
    chatMsg("00FF00", ru("Рыбалка запущена."))
end

local function stopBot(reason)
    if not bot.on then return end
    bot.runAccum = runTime()
    bot.on = false
    bot.state = 0
    pushLog(reason or ru("Рыбалка остановлена"), "muted")
    Notifications.push("info", ru("Рыбалка"), reason or ru("Бот выключен"))
    chatMsg("FF0000", reason and (reason .. ".") or ru("Рыбалка остановлена."))
end

local function toggleBot()
    if bot.on then stopBot() else startBot() end
end

svalka.start = function()
    if svalka.active[0] then return end
    if bot.on then stopBot(ru("Остановлено для запуска Свалки")) end
    if truck.enabled then stopTrucking(true) end
    if trainbot.enabled then trainbot.stop() end
    if stopOhota then stopOhota(true) end
    if ezsim then ezsim.stop(true) end
    if metsearch then metsearch.stop(true) end
    svalka.active[0] = true
    pushLog(ru("Поиск предметов на свалке запущен"), "success")
    Notifications.push("success", ru("Свалка"), ru("Метки предметов включены"))
end

svalka.stop = function(silent)
    if not svalka.active[0] then return end
    svalka.active[0] = false
    if not silent then
        pushLog(ru("Поиск предметов на свалке остановлен"), "muted")
        Notifications.push("info", ru("Свалка"), ru("Метки предметов выключены"))
    end
end

svalka.toggle = function()
    if svalka.active[0] then svalka.stop() else svalka.start() end
end

svalka.drawObjects = function()
    local pX, pY, pZ = getCharCoordinates(PLAYER_PED)
    local poX, poY = convert3DCoordsToScreen(pX, pY, pZ)
    local lineColor = svalka.drawColors[svalka.lineColor[0] + 1] or svalka.drawColors[1]
    local textColor = svalka.drawColors[svalka.textColor[0] + 1] or svalka.drawColors[1]

    for _, obj in pairs(getAllObjects()) do
        local item = svalka.itemsByModel[getObjectModel(obj)]
        if item and item.enabled[0] and isObjectOnScreen(obj) then
            local res, oX, oY, oZ = getObjectCoordinates(obj)
            local dist = res and getDistanceBetweenCoords3d(oX, oY, oZ, pX, pY, pZ)
            if dist and dist > 1.2 then
                local soX, soY = convert3DCoordsToScreen(oX, oY, oZ)
                renderDrawLine(poX, poY, soX, soY, svalka.thickness[0], lineColor)
                renderFontDrawText(svalka.font, string.format("%s %dm.", item.label, math_floor(dist)),
                    soX, soY, textColor)
            end
        end
    end
end

local function fishPacket(bs)
    local _style = raknetBitStreamReadInt16(bs)
    local _type = raknetBitStreamReadInt32(bs)
    local l = raknetBitStreamReadInt8(bs)
    local style3 = raknetBitStreamReadInt8(bs)
    local length = raknetBitStreamReadInt32(bs)
    local str = nil
    if length > 0 and length < 10000 then str = raknetBitStreamReadString(bs, length) end
    raknetBitStreamResetReadPointer(bs)

    if not str then return end
    local state = bot.state

    if state == 1 and str:find("updateFishingInfo", 1, true) then
        local percent = 0
        for num in str:gmatch("%d+") do percent = tonumber(num) end
        if percent >= S.hookMin[0] and percent <= S.hookMax[0] then
            bot.state = 2
            bot.timer = os.time()
            local delay = S.hookDelay[0]
            if delay > 0 then
                lua_thread.create(function()
                    wait(delay)
                    if bot.on then sendFishPacket(pktHook) end
                end)
            else
                sendFishPacket(pktHook)
            end
            pushLog(ru("Подсечка на ") .. percent .. "%", "muted")
        end
    end

    -- ����� �������� ������ ��������� ������ �����: �������� ���� ��� �������� � ������
    if state == 2 and str:find("addDialogInQueue", 1, true) then
        sendFishPacket(pktTake)
        bot.state = 3
        bot.timer = os.time()
        stats.catches = stats.catches + 1
        pushLog(ru("Улов получен (#") .. stats.catches .. ")", "success")
        if S.pressEnter[0] or S.closeEsc[0] then
            lua_thread.create(function()
                if S.pressEnter[0] then
                    wait(S.enterDelay[0])
                    setVirtualKeyDown(0x0D, true)
                    wait(60)
                    setVirtualKeyDown(0x0D, false)
                end
                if S.closeEsc[0] then
                    wait(S.escDelay[0])
                    setVirtualKeyDown(0x1B, true)
                    wait(50)
                    setVirtualKeyDown(0x1B, false)
                end
            end)
        end
    end

    if state == 3 and str:find("Interactions[[161", 1, true) then
        if not S.autoRestart[0] then
            stopBot(ru("Остановлено вручную"))
        elseif S.stopAfter[0] > 0 and stats.catches >= S.stopAfter[0] then
            stopBot(ru("Достигнут лимит уловов"))
        else
            fishRestart()
        end
    end
end

--================= ������������: ������ =================--
local LOG_PATH = getWorkingDirectory() .. "\\SofterRadmiraTrucking_debug.log"
local function dbgLog(line)
    if not S.truckDebug[0] then return end
    local f = io.open(LOG_PATH, "a")
    if f then f:write(os.date("%H:%M:%S ") .. line .. "\n"); f:close() end
end

local function rawPacket(bs)
    raknetBitStreamResetReadPointer(bs)
    local n = raknetBitStreamGetNumberOfBytesUsed(bs)
    local t = {}
    for i = 1, n do t[i] = string.char(bit.band(raknetBitStreamReadInt8(bs), 0xFF)) end
    raknetBitStreamResetReadPointer(bs)
    return table.concat(t), n
end

local function hexAscii(str)
    local hex, asc = {}, {}
    for i = 1, #str do
        local b = str:byte(i)
        hex[#hex + 1] = string.format("%02X", b)
        asc[#asc + 1] = (b >= 32 and b < 127) and string.char(b) or "."
    end
    return table.concat(hex, " "), table.concat(asc)
end

local function sendSelectOrder(index0)
    sendBytes({215, 2, 0, 0, 0, 0, 0, 16, 0, 0, 0, 79, 110, 68, 105, 97, 108, 111, 103, 82, 101, 115, 112, 111, 110, 115, 101, 8, 0, 0, 0, 100, 0, 0, 0, 0, 100, 1, 0, 0, 0, 100, index0, 0, 0, 0, 115, 0, 0, 0, 0})
end

local function detectType(order)
    local qty = order:match("<t>(.-)<t>") or ""
    if qty:find(ru("л."), 1, true) then return "fuel" end
    if qty:find(ru("ед."), 1, true) then return "goods" end
    return "unknown"
end

local function truckPacket(bs)
    local raw, n = rawPacket(bs)
    if not raw:find("addDialogInQueue", 1, true) then return end

    local hex, asc = hexAscii(raw:sub(1, 600))
    dbgLog(string.format("PACKET bytes=%d", n))
    dbgLog("  HEX: " .. hex)
    dbgLog("  ASC: " .. asc)

    local cleanText = raw:gsub("%{[%x]+}", ""):gsub("[%c]", "")
    if not cleanText:find("<t>", 1, true) or not cleanText:find("<n>", 1, true) then return end

    local startPos = 1
    local endPos = cleanText:find('", 0)', startPos, true) or cleanText:find('")', startPos, true) or (#cleanText + 1)
    local ordersPart = cleanText:sub(startPos, endPos - 1)

    local payList, nameList, typeList = {}, {}, {}
    for rawOrder in ordersPart:gmatch("(.-)<n>") do
        local order = rawOrder:match("^%s*(.-)%s*$")
        if order ~= "" then
            local pay = order:match("<t>(%d+)%s*" .. ru("руб")) or order:match("<t>(%d+)%s*" .. ru("р"))
            if pay then
                payList[#payList + 1] = tonumber(pay)
                local name = order:match("^(.-)<t>")
                if name then
                    name = name:gsub("%{[%x]+}", ""):gsub("\\'", "'"):match("^%s*(.-)%s*$")
                else
                    name = ru("Заказ ") .. #payList
                end
                nameList[#nameList + 1] = name
                typeList[#typeList + 1] = detectType(order)
            end
        end
    end

    dbgLog("  Orders found: " .. #payList)
    for i = 1, #payList do dbgLog(string.format("   #%d type=%s pay=%d name=%s", i, typeList[i], payList[i], nameList[i])) end
    if #payList == 0 then return end

    local minPay = tonumber(ffi.string(S.truckPrice)) or 0
    local requiredType = (S.truckType[0] == 0) and "goods" or "fuel"

    local bestIndex, bestPay = nil, -1
    local maxIndex, maxPay = nil, -1
    for i, pay in ipairs(payList) do
        if typeList[i] == requiredType then
            if pay > maxPay then maxPay, maxIndex = pay, i end
            if pay > minPay and pay > bestPay then bestPay, bestIndex = pay, i end
        end
    end

    local selected = bestIndex or (S.truckMax[0] and maxIndex or nil)

    if selected then
        sendSelectOrder(selected - 1)
        sendBytes(pktTake)
        truck.enabled = false
        truck.last = ru("Заказ: ") .. nameList[selected] .. " - " .. payList[selected]
        pushLog(ru("Заказ выбран: ") .. payList[selected] .. ru(" руб."), "success")
        Notifications.push("success", ru("Дальнобойщик"), ru("Заказ выбран: ") .. payList[selected])
        truckChat(ru("Выбран заказ: ") .. nameList[selected] .. " (" .. payList[selected] .. ")")
        return false
    else
        truck.last = ru("Подходящий заказ не найден")
        truckChat(ru("Подходящий заказ не найден, повторный поиск..."))
        sendBytes(pktTake)
        lua_thread.create(function() wait(1500); if truck.enabled then sampSendChat("/bizlist") end end)
        return false
    end
end

local function startTrucking()
    if truck.enabled then return end
    if bot.on then stopBot(ru("Остановлено: запуск дальнобойщика")) end
    if trainbot.enabled then trainbot.stop() end
    if stopOhota then stopOhota(true) end
    if svalka.stop then svalka.stop(true) end
    if ezsim then ezsim.stop(true) end
    if metsearch then metsearch.stop(true) end
    truck.enabled = true
    truck.last = ""
    pushLog(ru("Дальнобойщик: поиск заказа"), "success")
    Notifications.push("success", ru("Дальнобойщик"), ru("Поиск заказа запущен"))
    lua_thread.create(function() wait(500); sampSendChat("/bizlist") end)
    truckChat(ru("Поиск заказа запущен"))
end

stopTrucking = function(silent)
    if not truck.enabled then return end
    truck.enabled = false
    if not silent then
        pushLog(ru("Дальнобойщик остановлен"), "muted")
        Notifications.push("info", ru("Дальнобойщик"), ru("Остановлен"))
        truckChat(ru("Дальнобойщик остановлен"))
    end
end

local function toggleTrucking()
    if truck.enabled then stopTrucking() else startTrucking() end
end

local TRAIN_STOP_MARGIN = 3.0   -- stop this many meters before the checkpoint centre
local TRAIN_KMH = 3.67          -- m/s -> "km/h" factor used by the original script
local TRAIN_MIN_CREEP = 8       -- km/h, keeps the train rolling until the final approach

local function trainbotDebug(fmt, ...)
    if trainbot.debug then print("[TrainBot] " .. string.format(fmt, ...)) end
end

local function trainbotHandleText(text)
    if text:find("setStation", 1, true) then
        trainbotDebug("setStation: %s", text:sub(1, 200))
        local json = text:match("setStation%('(.*)'%)") or text:match("setStation%((.*)%)")
        if json then
            local ok, data = pcall(decodeJson, json)
            if ok and type(data) == "table" then
                trainbot.station = tostring(data[1] or "")
                trainbot.distance = tonumber(data[2]) or trainbot.distance
            end
        end
    end

    if text:find("setSpeed", 1, true) then
        trainbotDebug("setSpeed: %s", text:sub(1, 200))
        local minSpeed, maxSpeed = text:match('setSpeed%(.-"(%d+)%s*%-%s*(%d+)"')
        if minSpeed and maxSpeed then
            trainbot.speed.min = tonumber(minSpeed) or trainbot.speed.min
            trainbot.speed.max = tonumber(maxSpeed) or trainbot.speed.max
        end
    end
end

function trainbot.onPacket(id, bs)
    if id ~= 215 or not trainbot.enabled then return end

    local startOffset = raknetBitStreamGetReadOffset(bs)
    local ok, err = pcall(function()
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 24 then return end
        raknetBitStreamIgnoreBits(bs, 8)
        if raknetBitStreamReadInt16(bs) ~= 2 then return end
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 40 then return end

        raknetBitStreamReadInt32(bs)
        local count = raknetBitStreamReadInt8(bs)
        if count <= 0 or count > 16 then return end

        for _ = 1, count do
            if raknetBitStreamGetNumberOfUnreadBits(bs) < 32 then break end
            local length = raknetBitStreamReadInt32(bs)
            if length <= 0 or length > 65535
                or length * 8 > raknetBitStreamGetNumberOfUnreadBits(bs) then
                break
            end
            trainbotHandleText(raknetBitStreamReadString(bs, length))
        end
    end)

    raknetBitStreamSetReadOffset(bs, startOffset)
    if not ok then print("[TrainBot] Packet parse failed: " .. tostring(err)) end
end

function trainbot.start()
    if trainbot.enabled then return end
    trainbot.enabled = true
    trainbot.brakeSample = nil
end

function trainbot.stop()
    if not trainbot.enabled then return end
    trainbot.enabled = false
    trainbot.key = 0
    trainbot.brakeSample = nil
    trainbot.moveToken = trainbot.moveToken + 1
    trainbot.dissync = false
    setGameKeyState(16, 0)
    setGameKeyState(14, 0)
    trainbot.releaseKeys()
end

local function trainbotBrake()
    setGameKeyState(16, 0)
    setGameKeyState(14, 255)
    writeMemory(0xB73458 + 0x1C, 1, 255, false)
    trainbot.showKey(0x57, false)
    trainbot.showKey(0x53, true) -- S
end

local function trainbotAccelerate()
    setGameKeyState(14, 0)
    setGameKeyState(16, 255)
    writeMemory(0xB73458 + 0x20, 1, 255, false)
    trainbot.showKey(0x53, false)
    trainbot.showKey(0x57, true) -- W
end

-- Learns the real braking deceleration (m/s^2) while the brake is held.
local function trainbotLearnDecel(braking, speedMs)
    if not braking then
        trainbot.brakeSample = nil
        return
    end
    local nowTime = os.clock()
    local sample = trainbot.brakeSample
    if not sample then
        trainbot.brakeSample = { t = nowTime, v = speedMs }
    elseif nowTime - sample.t >= 0.5 then
        local measured = (sample.v - speedMs) / (nowTime - sample.t)
        if measured > 0.3 and speedMs > 1 then
            trainbot.decel = clamp((trainbot.decel or 1.2) * 0.7 + measured * 0.3, 0.6, 8)
        end
        trainbot.brakeSample = { t = nowTime, v = speedMs }
    end
end

function trainbot.update()
    if not trainbot.enabled then return end
    if not isCharInAnyTrain(PLAYER_PED) then
        trainbot.key = 0
        trainbot.brakeSample = nil
        setGameKeyState(16, 0)
        setGameKeyState(14, 0)
        trainbot.releaseKeys()
        return
    end

    local car = storeCarCharIsInNoSave(PLAYER_PED)
    local speedMs = getCarSpeed(car)
    local speed = speedMs * TRAIN_KMH
    local x, y, z = getCharCoordinates(PLAYER_PED)
    local checkpoint = trainbot.checkpoint

    local minSpeed, maxSpeed = trainbot.speed.min, trainbot.speed.max
    local cruise = maxSpeed > 0 and (minSpeed + (maxSpeed - minSpeed) / 2) or 40
    local speedLimit = maxSpeed > 0 and maxSpeed or (cruise + 10)
    trainbot.decel = trainbot.decel or 1.2

    local braking, target, distance = false, cruise, -1

    -- Brake only for the station (finish) checkpoint. Regular route checkpoints are just driven through.
    if checkpoint.active and checkpoint.isFinish then
        distance = math.max(0, getDistanceBetweenCoords3d(
            x, y, z, checkpoint.position.x, checkpoint.position.y, checkpoint.position.z) - 1)

        -- Speed profile: the highest speed from which we can still stop at the checkpoint.
        local usable = math.max(0, distance - TRAIN_STOP_MARGIN)
        local profile = math.sqrt(2 * trainbot.decel * 0.8 * usable) * TRAIN_KMH
        target = math.min(cruise, profile, speedLimit)
        if distance > 6 then target = math.max(target, math.min(TRAIN_MIN_CREEP, cruise)) end
        if distance <= TRAIN_STOP_MARGIN then target = 0 end

        if target <= 0 then
            braking = true
            trainbotBrake()
            if distance < 6 and speed < 6 then setTrainSpeed(car, 0) end
        elseif speed > target + 1.5 then
            braking = true
            trainbotBrake()
        elseif speed < target - 3 then
            trainbotAccelerate()
        else
            setGameKeyState(14, 0)
            setGameKeyState(16, 0)
            trainbot.releaseKeys()
        end
    else
        if checkpoint.active then
            distance = math.max(0, getDistanceBetweenCoords3d(
                x, y, z, checkpoint.position.x, checkpoint.position.y, checkpoint.position.z) - 1)
        end
        if speed > speedLimit then
            braking = true
            trainbotBrake()
        elseif speed < cruise then
            trainbotAccelerate()
        else
            trainbot.releaseKeys()
        end
    end

    trainbotLearnDecel(braking, speedMs)

    printStringNow(string.format("%d>%d ; %d ; a=%.1f", math.floor(speed), math.floor(target),
        math.floor(distance), trainbot.decel), 250)

    if trainbot.debug and os.clock() - (trainbot.debugTime or 0) >= 1 then
        trainbot.debugTime = os.clock()
        trainbotDebug("speed=%.1f target=%.1f dist=%.1f cp=%s finish=%s decel=%.2f brake=%s uiDist=%s",
            speed, target, distance, tostring(checkpoint.active), tostring(checkpoint.isFinish),
            trainbot.decel, tostring(braking), tostring(trainbot.distance))
    end

    local moveSpeed = getCarSpeed(car)
    local moveDirection = moveSpeed > 0 and 1 or (moveSpeed < 0 and -1 or 0)
    trainbot.key = moveDirection == 1 and 8 or (moveDirection == -1 and 32 or 0)
end

function trainbot.setTarget(position, isFinish, kind)
    trainbot.checkpoint.position = position
    trainbot.checkpoint.isFinish = isFinish
    trainbot.checkpoint.active = true
    local x, y, z = getCharCoordinates(PLAYER_PED)
    trainbotDebug("%s set: pos=%.1f %.1f %.1f finish=%s dist=%.1f",
        kind or "checkpoint", position.x, position.y, position.z, tostring(isFinish),
        getDistanceBetweenCoords3d(x, y, z, position.x, position.y, position.z))
end

function trainbot.onSetRaceCheckpoint(checkpointType, position)
    trainbotDebug("race checkpoint type=%s", tostring(checkpointType))
    trainbot.setTarget(position, checkpointType == 1, "race checkpoint")
end

function trainbot.onDisableRaceCheckpoint()
    trainbotDebug("checkpoint disabled")
    trainbot.checkpoint.isFinish = false
    trainbot.checkpoint.active = false
end

local function trainbotSendPosition(x, y, z)
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt8(bs, 207)
    raknetBitStreamWriteInt16(bs, 0)
    raknetBitStreamWriteInt16(bs, 0)
    raknetBitStreamWriteInt16(bs, 0)
    raknetBitStreamWriteFloat(bs, x)
    raknetBitStreamWriteFloat(bs, y)
    raknetBitStreamWriteFloat(bs, z)
    for _ = 1, 7 do raknetBitStreamWriteFloat(bs, 0) end
    raknetBitStreamWriteInt8(bs, getCharHealth(PLAYER_PED))
    raknetBitStreamWriteInt8(bs, getCharArmour(PLAYER_PED))
    raknetBitStreamWriteInt8(bs, getCurrentCharWeapon(PLAYER_PED))
    raknetBitStreamWriteInt8(bs, 0)
    for _ = 1, 6 do raknetBitStreamWriteFloat(bs, 0) end
    raknetBitStreamWriteInt16(bs, 0)
    raknetBitStreamWriteInt16(bs, 0)
    raknetBitStreamWriteInt16(bs, 0)
    raknetSendBitStreamEx(bs, 2, 8, 0)
    raknetDeleteBitStream(bs)
end

function trainbot.onSetCheckpoint(position)
    if trainbot.enabled and isCharInAnyTrain(PLAYER_PED) then
        trainbotDebug("regular checkpoint ignored: %.1f %.1f %.1f", position.x, position.y, position.z)
    end
    if not trainbot.enabled or not isCharOnFoot(PLAYER_PED) then return end

    trainbot.moveToken = trainbot.moveToken + 1
    local moveToken = trainbot.moveToken
    lua_thread.create(function()
        local x, y, z = getCharCoordinates(PLAYER_PED)
        trainbot.dissync = true
        while getDistanceBetweenCoords3d(position.x, position.y, position.z, x, y, z) > 1
            and trainbot.enabled and trainbot.moveToken == moveToken
            and isCharOnFoot(PLAYER_PED) do
            x = x + (x > position.x and -1 or 1)
            y = y + (y > position.y and -1 or 1)
            z = z + (z > position.z and -1 or 1)
            trainbotSendPosition(x, y, z)
            printStringNow(ru("Поезд: движение к станции"), 110)
            wait(100)
        end
        if trainbot.enabled and trainbot.moveToken == moveToken and isCharOnFoot(PLAYER_PED) then
            setCharCoordinates(PLAYER_PED, position.x, position.y, position.z)
        end
        if trainbot.moveToken == moveToken then trainbot.dissync = false end
    end)
end

function trainbot.onSendVehicleSync(data)
    if trainbot.key ~= 0 then data.keysData = bit.bor(data.keysData or 0, trainbot.key) end
end

function trainbot.onSendPlayerSync()
    if trainbot.dissync then return false end
end

local function ohotaIsAnimal(handle)
    return animalInfo[getCharModel(handle)] ~= nil
end

local function ohotaAnimalHealthInfo(info, health)
    local nearestInfo
    local nearestDifference = math.huge
    for threshold, healthInfo in pairs(info.health) do
        local difference = math.abs(health - threshold)
        if difference < nearestDifference then
            nearestInfo = healthInfo
            nearestDifference = difference
        end
    end
    return nearestInfo
end

local function ohotaIsDead(handle)
    return isCharDead(handle) or getCharHealth(handle) <= 0
end

local function ohotaDistance3D(x1, y1, z1, x2, y2, z2)
    local dx, dy, dz = x1 - x2, y1 - y2, z1 - z2
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function ohotaIsValidAimTarget(handle)
    return handle and handle ~= PLAYER_PED and doesCharExist(handle)
        and getCharHealth(handle) > 0 and ohotaIsAnimal(handle)
        and isCharOnScreen(handle)
end

-- Убитое животное: сервер удаляет персонажа и создаёт на его месте объект-тушу.
-- Туша оленя известна (15970). Тушу кабана скрипт запоминает при первом убийстве.
Ohota.corpseModels = { [15970] = 15555 }
if ohotaConfig.Ohota.BoarCorpse > 0 then Ohota.corpseModels[ohotaConfig.Ohota.BoarCorpse] = 15556 end
Ohota.seen, Ohota.vanished, Ohota.created = {}, {}, {}
Ohota.MATCH_SECONDS, Ohota.MATCH_METERS = 3, 3

function ev.onCreateObject(objectId, data)
    -- интересны только объекты, появившиеся рядом с только что видимым животным
    local x, y, z = data.position.x, data.position.y, data.position.z
    for _, list in ipairs({ Ohota.seen, Ohota.vanished }) do
        for _, animal in pairs(list) do
            if ohotaDistance3D(x, y, z, animal.x, animal.y, animal.z) <= Ohota.MATCH_METERS then
                Ohota.created[#Ohota.created + 1] = { model = data.modelId, x = x, y = y, z = z, time = os.clock() }
                return
            end
        end
    end
end

-- сопоставляет пропавших животных с появившимися объектами и запоминает модель туши
Ohota.learnCorpses = function(chars)
    local nowTime, seen = os.clock(), {}
    for _, handle in pairs(chars) do
        if handle ~= PLAYER_PED and doesCharExist(handle) and ohotaIsAnimal(handle) then
            local x, y, z = getCharCoordinates(handle)
            seen[handle] = { model = getCharModel(handle), x = x, y = y, z = z }
        end
    end
    for handle, animal in pairs(Ohota.seen) do
        if not seen[handle] then
            animal.time = nowTime
            Ohota.vanished[#Ohota.vanished + 1] = animal
        end
    end
    Ohota.seen = seen

    for _, list in ipairs({ Ohota.vanished, Ohota.created }) do
        for i = #list, 1, -1 do
            if nowTime - list[i].time > Ohota.MATCH_SECONDS then table.remove(list, i) end
        end
    end

    for i = #Ohota.created, 1, -1 do
        local object = Ohota.created[i]
        for j = #Ohota.vanished, 1, -1 do
            local animal = Ohota.vanished[j]
            if ohotaDistance3D(object.x, object.y, object.z, animal.x, animal.y, animal.z) <= Ohota.MATCH_METERS then
                if not Ohota.corpseModels[object.model] then
                    Ohota.corpseModels[object.model] = animal.model
                    if animal.model == 15556 then
                        ohotaConfig.Ohota.BoarCorpse = object.model
                        markOhotaDirty()
                    end
                end
                table.remove(Ohota.created, i)
                table.remove(Ohota.vanished, j)
                break
            end
        end
    end
end

local function ohotaUpdateDeadAnimals(chars)
    Ohota.learnCorpses(chars)
    -- список строится заново: собранная туша исчезает вместе с объектом
    for key in pairs(deadAnimals) do deadAnimals[key] = nil end
    if not Ohota.dead[0] and not Ohota.tracers[0] then return end

    for _, obj in pairs(getAllObjects()) do
        local animalModel = Ohota.corpseModels[getObjectModel(obj)]
        if animalModel then
            local res, x, y, z = getObjectCoordinates(obj)
            if res then deadAnimals[obj] = { model = animalModel, x = x, y = y, z = z } end
        end
    end
end

local function ohotaDrawAnimals(chars)
    ohotaTextQueue = {}
    if not Ohota.wh[0] and not Ohota.dead[0] then return end

    local playerX, playerY, playerZ = getCharCoordinates(PLAYER_PED)
    local screenX, screenY = convert3DCoordsToScreen(playerX, playerY, playerZ)
    local aimHandle = Ohota.aim[0] and Ohota.aimHandle or nil
    local hasAimHandle = ohotaIsValidAimTarget(aimHandle)

    for _, handle in pairs(Ohota.wh[0] and chars or {}) do
        if handle ~= PLAYER_PED and doesCharExist(handle) and isCharOnScreen(handle) then
            local model = getCharModel(handle)
            local info = animalInfo[model]
            local health = getCharHealth(handle)
            local x, y, z = getCharCoordinates(handle)
            local labelX, labelY = convert3DCoordsToScreen(x, y, z)

            if health > 0 and not isCharDead(handle) and (info or Ohota.players[0]) then
                local healthInfo
                if info then
                    healthInfo = ohotaAnimalHealthInfo(info, health)
                    if healthInfo then
                        local label = info.name .. " (" .. healthInfo[1] .. ")"
                        local color = ohotaLiveLabelColors[Ohota.liveLabelColor[0] + 1].value or healthInfo[2]
                        if Ohota.distance[0] then
                            local distance = ohotaDistance3D(playerX, playerY, playerZ, x, y, z)
                            label = label .. " [" .. math.floor(distance + 0.5) .. " \236]"
                        end
                        queueOhotaLabel(label, labelX, labelY, color)
                    end

                    if Ohota.headDot[0] or (hasAimHandle and aimHandle == handle) then
                        local hx, hy, hz = getBodyPartCoordinates(HEAD_BONE_ID, handle)
                        local headX, headY = convert3DCoordsToScreen(hx, hy, hz)
                        if Ohota.headDot[0] then
                            renderDrawBoxWithBorder(headX, headY, 3, 3, 0xFF00FF00, 1, 0xFF00FF00)
                        end
                        if hasAimHandle and aimHandle == handle then
                            renderDrawLine(screenX, screenY, headX, headY, 1.0,
                                healthInfo and healthInfo[2] or 0xFF00FF00)
                        end
                    end
                end

                if Ohota.players[0] then
                    local resultPlayerId = sampGetPlayerIdByCharHandle(handle)
                    if resultPlayerId then
                        queueOhotaLabel("\200\227\240\238\234", labelX, labelY, 0xFF8C8C8C)
                    end
                end
            end
        end
    end

    if Ohota.dead[0] then
        local screenWidth, screenHeight = getScreenResolution()
        for _, state in pairs(deadAnimals) do
            if isPointOnScreen(state.x, state.y, state.z, 1.0) then
                local labelX, labelY = convert3DCoordsToScreen(state.x, state.y, state.z)
                if labelX >= 0 and labelX <= screenWidth and labelY >= 0 and labelY <= screenHeight then
                    local info = animalInfo[state.model]
                    local label = info.name .. " (\243\225\232\242)"
                    if Ohota.distance[0] then
                        local distance = ohotaDistance3D(playerX, playerY, playerZ, state.x, state.y, state.z)
                        label = label .. " [" .. math.floor(distance + 0.5) .. " \236]"
                    end
                    queueOhotaLabel(label, labelX, labelY,
                        ohotaDeadLabelColors[Ohota.deadLabelColor[0] + 1].value)
                end
            end
        end
    end
end

local function ohotaDrawTracers(chars)
    if not Ohota.tracers[0] then return end
    local screenWidth, screenHeight = getScreenResolution()
    local centerX, centerY = screenWidth / 2, screenHeight / 2
    local color = ohotaTracerColors[Ohota.tracerColor[0] + 1].value
    local thickness = Ohota.tracerWidth[0]

    for _, handle in pairs(chars) do
        if handle ~= PLAYER_PED and doesCharExist(handle) and ohotaIsAnimal(handle)
            and getCharHealth(handle) > 0 and isCharOnScreen(handle) then
            local x, y, z = getCharCoordinates(handle)
            local targetX, targetY = convert3DCoordsToScreen(x, y, z)
            if targetX >= 0 and targetX <= screenWidth and targetY >= 0 and targetY <= screenHeight then
                renderDrawLine(centerX, centerY, targetX, targetY, thickness, color)
            end
        end
    end

    for _, state in pairs(deadAnimals) do
        if isPointOnScreen(state.x, state.y, state.z, 1.0) then
            local targetX, targetY = convert3DCoordsToScreen(state.x, state.y, state.z)
            if targetX >= 0 and targetX <= screenWidth and targetY >= 0 and targetY <= screenHeight then
                renderDrawLine(centerX, centerY, targetX, targetY, thickness, color)
            end
        end
    end
end

local function ohotaCleanStillAnimals(chars)
    if not Ohota.clear[0] then
        for handle in pairs(animalLastState) do animalLastState[handle] = nil end
        return
    end

    local nowTime, seen = os.clock(), {}
    for _, handle in pairs(chars) do
        if handle ~= PLAYER_PED and doesCharExist(handle) and ohotaIsAnimal(handle)
            and not ohotaIsDead(handle) then
            seen[handle] = true
            local x, y, z = getCharCoordinates(handle)
            local state, model = animalLastState[handle], getCharModel(handle)
            if not state or state.model ~= model then
                animalLastState[handle] = { model = model, x = x, y = y, z = z, lastMoveTime = nowTime }
            elseif math.abs(x - state.x) > ANIMAL_MOVE_EPSILON
                or math.abs(y - state.y) > ANIMAL_MOVE_EPSILON
                or math.abs(z - state.z) > ANIMAL_MOVE_EPSILON then
                state.x, state.y, state.z = x, y, z
                state.lastMoveTime = nowTime
            elseif nowTime - state.lastMoveTime >= STILL_ANIMAL_TIMEOUT_SECONDS then
                deleteChar(handle)
                animalLastState[handle] = nil
                seen[handle] = nil
            end
        end
    end

    for handle in pairs(animalLastState) do
        if not seen[handle] or not doesCharExist(handle) then animalLastState[handle] = nil end
    end
end

local function ohotaGetAimFrame()
    local screenWidth = getScreenResolution()
    local distance = 0.025 * screenWidth / (getCameraFov() * OHOTA_DEG_TO_RAD)
    local centerX, centerY = convertGameScreenCoordsToWindowScreenCoords(339.1, 179.1)
    return centerX, centerY, distance
end

local ohotaTargetAtCoords

local function ohotaUpdateAim(chars)
    Ohota.aimHandle = nil
    if not Ohota.aim[0] then return end
    local cameraMode = readMemory(CAMERA_MODE_ADDRESS, 1, false)
    if not AIM_CAMERA_MODES[cameraMode] then return end

    local centerX, centerY, distance = ohotaGetAimFrame()
    renderDrawBoxWithBorder(centerX - distance / 2, centerY - distance / 2,
        distance, distance, nil, 2, 0xFF5AE053)
    local playerX, playerY, playerZ = getCharCoordinates(PLAYER_PED)
    local candidates = {}
    local maxScreenDistance, maxWorldDistance = 0, 0

    for _, handle in pairs(chars) do
        if ohotaIsValidAimTarget(handle) then
            local x, y, z = getBodyPartCoordinates(HEAD_BONE_ID, handle)
            local screenX, screenY = convert3DCoordsToScreen(x, y, z)
            if screenX > centerX - distance / 2 and screenX < centerX + distance / 2
                and screenY > centerY - distance / 2 and screenY < centerY + distance / 2 then
                local screenDistance = math.sqrt((screenX - centerX) ^ 2 + (screenY - centerY) ^ 2)
                local targetX, targetY, targetZ = getCharCoordinates(handle)
                local worldDistance = ohotaDistance3D(targetX, targetY, targetZ, playerX, playerY, playerZ)
                candidates[#candidates + 1] = {
                    handle = handle, screenDistance = screenDistance, worldDistance = worldDistance,
                    x = x, y = y, z = z,
                }
                maxScreenDistance = math.max(maxScreenDistance, screenDistance)
                maxWorldDistance = math.max(maxWorldDistance, worldDistance)
            end
        end
    end

    local bestScore, target = math.huge, nil
    for _, candidate in ipairs(candidates) do
        local screenScore = maxScreenDistance > 0 and candidate.screenDistance / maxScreenDistance or 0
        local worldScore = maxWorldDistance > 0 and candidate.worldDistance / maxWorldDistance or 0
        local score = screenScore + worldScore
        if score < bestScore then bestScore, target = score, candidate end
    end

    if target and ohotaIsValidAimTarget(target.handle) then
        Ohota.aimHandle = target.handle
        ohotaTargetAtCoords(target.x, target.y, target.z)
    end
end

local function ohotaGetCameraTargetAtCoords(x, y, z)
    local cx, cy, cz = getActiveCameraCoordinates()
    local aspectRatio = representIntAsFloat(readMemory(SCREEN_ASPECT_RATIO_ADDRESS, 4, false))
    local offsetX = representIntAsFloat(readMemory(CROSSHAIR_OFFSET_X_ADDRESS, 4, false))
    local offsetY = representIntAsFloat(readMemory(CROSSHAIR_OFFSET_Y_ADDRESS, 4, false))
    local multiplier = math.tan(getCameraFov() * 0.5 * OHOTA_DEG_TO_RAD)
    local targetZ = OHOTA_PI - math.atan2(1.0, multiplier * ((0.5 - offsetX) * (2 / aspectRatio)))
    local targetX = OHOTA_PI - math.atan2(1.0, multiplier * 2 * (offsetY - 0.5))
    local cameraMode = readMemory(CAMERA_MODE_ADDRESS, 1, false)
    if cameraMode ~= CAMERA_MODE_SNIPER and cameraMode ~= CAMERA_MODE_RIFLE then
        targetX, targetZ = OHOTA_PI / 2, OHOTA_PI / 2
    end
    local dx, dy, dz = cx - x, cy - y, cz - z
    local angleX = math.atan2(dy, -dx) - OHOTA_PI / 2
    local angleZ = math.atan2(math.sqrt(dx * dx + dy * dy), dz)
    return angleZ - targetZ, targetX - angleX
end

ohotaTargetAtCoords = function(x, y, z)
    local angleZ, angleX = ohotaGetCameraTargetAtCoords(x, y, z)
    setCameraPositionUnfixed(angleZ, angleX)
end

local function ohotaOnPacket(bs)
    if not Ohota.enabled then return end
    local startOffset = raknetBitStreamGetReadOffset(bs)
    local ok, err = pcall(function()
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 96 then return end
        raknetBitStreamReadInt16(bs)
        raknetBitStreamReadInt32(bs)
        raknetBitStreamReadInt8(bs)
        raknetBitStreamReadInt8(bs)
        local length = raknetBitStreamReadInt32(bs)
        if not length or length <= 0 or length >= 10000
            or length * 8 > raknetBitStreamGetNumberOfUnreadBits(bs) then return end
        local text = raknetBitStreamReadString(bs, length)
        local started = text:find("interface('ProgressBar').setFill(0, 3)", 1, true)
        local finished = text:find("interface('ProgressBar').setFill(0, 100)", 1, true)
        if Ohota.autoY[0] then
            if started then Ohota.autoYClicker:Start()
            elseif finished then Ohota.autoYClicker:Stop() end
        end
    end)
    raknetBitStreamSetReadOffset(bs, startOffset)
    if not ok then print("[\206\245\238\242\224] \206\248\232\225\234\224 \240\224\241\239\224\234\238\226\234\232 \239\224\234\229\242\224: " .. tostring(err)) end
end

local function toggleTrain()
    if trainbot.enabled then
        trainbot.stop()
        pushLog(ru("Автопилот поезда остановлен"), "muted")
        Notifications.push("info", ru("Поезд"), ru("Автопилот остановлен"))
    else
        if bot.on then stopBot(ru("Остановлено для запуска автопилота поезда")) end
        if truck.enabled then stopTrucking(true) end
        if stopOhota then stopOhota(true) end
        if svalka.stop then svalka.stop(true) end
        if ezsim then ezsim.stop(true) end
        if metsearch then metsearch.stop(true) end
        trainbot.start()
        pushLog(ru("Автопилот поезда запущен"), "success")
        Notifications.push("success", ru("Поезд"), ru("Автопилот включён"))
    end
end

stopOhota = function(silent)
    if not Ohota.enabled then return end
    Ohota.enabled = false
    Ohota.aimHandle = nil
    Ohota.autoYClicker:Stop()
    if not silent then
        pushLog("\206\245\238\242\224 \238\241\242\224\237\238\226\235\229\237\224", "muted")
        Notifications.push("info", "\206\245\238\242\224", "\204\238\228\243\235\252 \238\241\242\224\237\238\226\235\229\237")
    end
end

local function toggleOhota()
    if Ohota.enabled then
        stopOhota()
        return
    end
    if bot.on then stopBot("\206\241\242\224\237\238\226\235\229\237\238 \228\235\255 \238\245\238\242\251") end
    if truck.enabled then stopTrucking(true) end
    if trainbot.enabled then trainbot.stop() end
    if svalka.stop then svalka.stop(true) end
    if ezsim then ezsim.stop(true) end
    if metsearch then metsearch.stop(true) end
    Ohota.enabled = true
    pushLog("\206\245\238\242\224 \231\224\239\243\249\229\237\224", "success")
    Notifications.push("success", "\206\245\238\242\224", "\204\238\228\243\235\252 \226\234\235\254\247\229\237")
end

function ev.onSetRaceCheckpoint(checkpointType, position)
    trainbot.onSetRaceCheckpoint(checkpointType, position)
end

function ev.onDisableRaceCheckpoint()
    trainbot.onDisableRaceCheckpoint()
end

function ev.onSetCheckpoint(position)
    trainbot.onSetCheckpoint(position)
end

function ev.onSendVehicleSync(data)
    trainbot.onSendVehicleSync(data)
end

function ev.onSendPlayerSync(data)
    return trainbot.onSendPlayerSync(data)
end

function onReceivePacket(id, bs)
    if S.telegram then S.telegram.onDisconnectPacket(id) end
    if id ~= 215 then return end
    if caseCatcher then
        local okCase, errCase = pcall(caseCatcher.onPacket, id, bs)
        if not okCase then print("[Case] onPacket error: " .. tostring(errCase)) end
    end
    ohotaOnPacket(bs)
    trainbot.onPacket(id, bs)
    if shkola then shkola.onPacket(id, bs) end
    if ezsim then ezsim.onPacket(id, bs) end
    if ugon then ugon.onPacket(id, bs) end
    if ugonLog then
        local okLog, errLog = pcall(ugonLog.onPacket, bs)
        if not okLog then print("[ugonLog] onPacket error: " .. tostring(errLog)) end
    end
    if metsearch then metsearch.onPacket(id, bs) end
    if truck.enabled then
        if truckPacket(bs) == false then return false end
    end
    if bot.on then fishPacket(bs) end
end

function onSendRpc(id)
    if S.telegram then S.telegram.onSendRpc(id) end
end

function ev.onServerMessage(color, text)
    if S.telegram then S.telegram.onServerMessage(text) end
    if metsearch then metsearch.onServerMessage(color, text) end
    if ugonLog then
        local okLog, errLog = pcall(ugonLog.check, "chat", text)
        if not okLog then print("[ugonLog] chat error: " .. tostring(errLog)) end
    end
end

--================= ������ =================--
local function drawFishIcon(dl, cx, cy, iconCol)
    local c = u32(iconCol)
    for i = 0, 15 do
        local a = math.pi * 2 * (i / 15)
        local nxt_a = math.pi * 2 * ((i + 1) / 15)
        dl:AddLine(
            ImVec2(cx - 4 + math_cos(a) * 8, cy + math_sin(a) * 5),
            ImVec2(cx - 4 + math_cos(nxt_a) * 8, cy + math_sin(nxt_a) * 5),
            c, 1.5
        )
    end
    dl:AddTriangleFilled(ImVec2(cx + 4, cy), ImVec2(cx + 12, cy - 6), ImVec2(cx + 12, cy + 6), c)
    dl:AddCircleFilled(ImVec2(cx - 8, cy - 1), 1.5, c)
end

local function drawClose(dl, cx, cy, size, color)
    local s = size * 0.25
    local c = u32(color)
    dl:AddLine(ImVec2(cx - s, cy - s), ImVec2(cx + s, cy + s), c, 1.5)
    dl:AddLine(ImVec2(cx + s, cy - s), ImVec2(cx - s, cy + s), c, 1.5)
end

-- 1 �������, 2 �������, 3 ����������, 4 ���������, 5 ��������
local function drawNavIcon(dl, kind, cx, cy, col)
    local c = u32(col)
    if kind == 1 then
        dl:AddRect(ImVec2(cx - 8, cy - 8), ImVec2(cx - 1, cy - 1), c, 2, nil, 1.5)
        dl:AddRect(ImVec2(cx + 1, cy - 8), ImVec2(cx + 8, cy - 1), c, 2, nil, 1.5)
        dl:AddRect(ImVec2(cx - 8, cy + 1), ImVec2(cx - 1, cy + 8), c, 2, nil, 1.5)
        dl:AddRect(ImVec2(cx + 1, cy + 1), ImVec2(cx + 8, cy + 8), c, 2, nil, 1.5)
    elseif kind == 2 then
        drawFishIcon(dl, cx, cy, col)
    elseif kind == 3 then
        dl:AddCircle(ImVec2(cx, cy), 8, c, 20, 1.5)
        dl:AddCircleFilled(ImVec2(cx - 3, cy - 2), 1.8, c, 8)
        dl:AddCircleFilled(ImVec2(cx + 3, cy - 2), 1.8, c, 8)
        dl:AddCircleFilled(ImVec2(cx, cy + 3), 1.8, c, 8)
    elseif kind == 5 then
        dl:AddRect(ImVec2(cx - 10, cy - 6), ImVec2(cx + 1, cy + 3), c, 1, nil, 1.5)
        dl:AddRect(ImVec2(cx + 1, cy - 2), ImVec2(cx + 9, cy + 3), c, 1, nil, 1.5)
        dl:AddCircleFilled(ImVec2(cx - 5, cy + 5), 2.2, c, 10)
        dl:AddCircleFilled(ImVec2(cx + 5, cy + 5), 2.2, c, 10)
    elseif kind == 6 then -- SIM-карта
        dl:AddRect(ImVec2(cx - 7, cy - 9), ImVec2(cx + 7, cy + 9), c, 2, nil, 1.5)
        dl:AddLine(ImVec2(cx + 2, cy - 9), ImVec2(cx + 7, cy - 4), c, 1.5)
        dl:AddRect(ImVec2(cx - 3.5, cy - 2), ImVec2(cx + 3.5, cy + 5), c, 1, nil, 1.5)
        dl:AddLine(ImVec2(cx - 3.5, cy + 1.5), ImVec2(cx + 3.5, cy + 1.5), c, 1)
    elseif kind == 7 then -- кейс
        dl:AddRect(ImVec2(cx - 9, cy - 4), ImVec2(cx + 9, cy + 8), c, 2, nil, 1.5)
        dl:AddRect(ImVec2(cx - 4, cy - 8), ImVec2(cx + 4, cy - 4), c, 1, nil, 1.5)
        dl:AddLine(ImVec2(cx - 9, cy + 1), ImVec2(cx + 9, cy + 1), c, 1.5)
        dl:AddRectFilled(ImVec2(cx - 1.5, cy - 0.5), ImVec2(cx + 1.5, cy + 3), c, 1)
    elseif kind == 8 then -- танцы (нота)
        dl:AddCircleFilled(ImVec2(cx - 4, cy + 6), 3.2, c, 12)
        dl:AddCircleFilled(ImVec2(cx + 5, cy + 4), 3.2, c, 12)
        dl:AddLine(ImVec2(cx - 1, cy + 6), ImVec2(cx - 1, cy - 8), c, 1.5)
        dl:AddLine(ImVec2(cx + 8, cy + 4), ImVec2(cx + 8, cy - 10), c, 1.5)
        dl:AddLine(ImVec2(cx - 1, cy - 8), ImVec2(cx + 8, cy - 10), c, 2)
    elseif kind == 9 then -- металлоискатель
        dl:AddCircle(ImVec2(cx - 4, cy + 6), 4.5, c, 14, 1.5)
        dl:AddCircle(ImVec2(cx - 4, cy + 6), 1.5, c, 8, 1.2)
        dl:AddLine(ImVec2(cx - 1, cy + 3), ImVec2(cx + 7, cy - 8), c, 1.5)
        dl:AddLine(ImVec2(cx + 4, cy - 9), ImVec2(cx + 10, cy - 5), c, 1.5)
    elseif kind == 10 then -- прицел (охота)
        dl:AddCircle(ImVec2(cx, cy), 6.5, c, 18, 1.5)
        dl:AddLine(ImVec2(cx - 10, cy), ImVec2(cx - 3, cy), c, 1.5)
        dl:AddLine(ImVec2(cx + 3, cy), ImVec2(cx + 10, cy), c, 1.5)
        dl:AddLine(ImVec2(cx, cy - 10), ImVec2(cx, cy - 3), c, 1.5)
        dl:AddLine(ImVec2(cx, cy + 3), ImVec2(cx, cy + 10), c, 1.5)
        dl:AddCircleFilled(ImVec2(cx, cy), 1.3, c, 6)
    elseif kind == 11 then -- поезд
        dl:AddRect(ImVec2(cx - 7, cy - 9), ImVec2(cx + 7, cy + 5), c, 3, nil, 1.5)
        dl:AddRect(ImVec2(cx - 4, cy - 6), ImVec2(cx + 4, cy - 1), c, 1, nil, 1.5)
        dl:AddCircleFilled(ImVec2(cx - 3.5, cy + 2), 1.1, c, 6)
        dl:AddCircleFilled(ImVec2(cx + 3.5, cy + 2), 1.1, c, 6)
        dl:AddLine(ImVec2(cx - 5, cy + 5), ImVec2(cx - 8, cy + 10), c, 1.5)
        dl:AddLine(ImVec2(cx + 5, cy + 5), ImVec2(cx + 8, cy + 10), c, 1.5)
    elseif kind == 12 then -- мусорный бак (свалка)
        dl:AddLine(ImVec2(cx - 9, cy - 5), ImVec2(cx + 9, cy - 5), c, 1.5)
        dl:AddRect(ImVec2(cx - 3, cy - 9), ImVec2(cx + 3, cy - 5), c, 1, nil, 1.5)
        dl:AddLine(ImVec2(cx - 6.5, cy - 5), ImVec2(cx - 5.5, cy + 9), c, 1.5)
        dl:AddLine(ImVec2(cx + 6.5, cy - 5), ImVec2(cx + 5.5, cy + 9), c, 1.5)
        dl:AddLine(ImVec2(cx - 5.5, cy + 9), ImVec2(cx + 5.5, cy + 9), c, 1.5)
        dl:AddLine(ImVec2(cx - 2, cy - 2), ImVec2(cx - 2, cy + 6), c, 1.2)
        dl:AddLine(ImVec2(cx + 2, cy - 2), ImVec2(cx + 2, cy + 6), c, 1.2)
    elseif kind == 15 then -- машина (каталог авто)
        dl:AddRect(ImVec2(cx - 10, cy - 1), ImVec2(cx + 10, cy + 5), c, 2, nil, 1.5)
        dl:AddLine(ImVec2(cx - 6, cy - 1), ImVec2(cx - 3, cy - 7), c, 1.5)
        dl:AddLine(ImVec2(cx - 3, cy - 7), ImVec2(cx + 4, cy - 7), c, 1.5)
        dl:AddLine(ImVec2(cx + 4, cy - 7), ImVec2(cx + 7, cy - 1), c, 1.5)
        dl:AddCircleFilled(ImVec2(cx - 5, cy + 6), 2.2, c, 10)
        dl:AddCircleFilled(ImVec2(cx + 5, cy + 6), 2.2, c, 10)
    elseif kind == 16 then -- замок (автоугон)
        dl:AddRect(ImVec2(cx - 8, cy - 1), ImVec2(cx + 8, cy + 9), c, 2, nil, 1.5)
        dl:AddLine(ImVec2(cx - 5, cy - 1), ImVec2(cx - 5, cy - 5), c, 1.5)
        dl:AddLine(ImVec2(cx - 5, cy - 5), ImVec2(cx - 3, cy - 8), c, 1.5)
        dl:AddLine(ImVec2(cx - 3, cy - 8), ImVec2(cx + 3, cy - 8), c, 1.5)
        dl:AddLine(ImVec2(cx + 3, cy - 8), ImVec2(cx + 5, cy - 5), c, 1.5)
        dl:AddLine(ImVec2(cx + 5, cy - 5), ImVec2(cx + 5, cy - 1), c, 1.5)
        dl:AddCircleFilled(ImVec2(cx, cy + 4), 1.7, c, 8)
    elseif kind == 17 then -- мотоцикл (Moto Catcher)
        dl:AddCircle(ImVec2(cx - 7, cy + 4), 3.6, c, 14, 1.5)
        dl:AddCircle(ImVec2(cx + 7, cy + 4), 3.6, c, 14, 1.5)
        dl:AddLine(ImVec2(cx - 7, cy + 4), ImVec2(cx - 1, cy - 2), c, 1.5)
        dl:AddLine(ImVec2(cx - 1, cy - 2), ImVec2(cx + 4, cy - 2), c, 1.5)
        dl:AddLine(ImVec2(cx + 4, cy - 2), ImVec2(cx + 7, cy + 4), c, 1.5)
        dl:AddLine(ImVec2(cx + 4, cy - 2), ImVec2(cx + 3, cy - 6), c, 1.5)
        dl:AddLine(ImVec2(cx + 3, cy - 6), ImVec2(cx + 6, cy - 6), c, 1.5)
    elseif kind == 14 then -- шестерёнка (настройки)
        dl:AddCircle(ImVec2(cx, cy), 6, c, 18, 1.5)
        dl:AddCircleFilled(ImVec2(cx, cy), 2, c, 8)
        for i = 0, 7 do
            local a = i * math.pi / 4
            dl:AddLine(ImVec2(cx + math_cos(a) * 6, cy + math_sin(a) * 6),
                ImVec2(cx + math_cos(a) * 9.5, cy + math_sin(a) * 9.5), c, 2.2)
        end
    else
        dl:AddCircle(ImVec2(cx, cy), 7, c, 16, 2.5)
        dl:AddCircleFilled(ImVec2(cx, cy), 2.2, c, 8)
    end
end

--================= UI �������� =================--
local Ui = {}
local ROW_H = 54

-- ===== плюшки оформления =====
function Ui.r(v)
    return math_floor(v * S.round[0] / 12 + 0.5)
end

Ui.surfaces = {
    { bg = { 0.035, 0.035, 0.043 }, card = { 0.070, 0.068, 0.080 }, cardHi = { 0.105, 0.098, 0.113 }, border = { 0.155, 0.135, 0.145 } },
    { bg = { 0.040, 0.042, 0.046 }, card = { 0.075, 0.078, 0.084 }, cardHi = { 0.110, 0.114, 0.122 }, border = { 0.160, 0.165, 0.175 } },
    { bg = { 0.028, 0.034, 0.056 }, card = { 0.058, 0.068, 0.100 }, cardHi = { 0.090, 0.104, 0.145 }, border = { 0.130, 0.150, 0.210 } },
    { bg = { 0.050, 0.030, 0.036 }, card = { 0.088, 0.056, 0.064 }, cardHi = { 0.125, 0.082, 0.092 }, border = { 0.200, 0.125, 0.140 } },
    { bg = { 0.000, 0.000, 0.000 }, card = { 0.040, 0.040, 0.045 }, cardHi = { 0.075, 0.075, 0.085 }, border = { 0.130, 0.130, 0.140 } },
}
Ui.surfNames = { ru("Классика"), ru("Графит"), ru("Полночь"), ru("Бордо"), ru("OLED чёрный") }
for i, v in ipairs(Ui.surfNames) do Ui.surfNames[i] = u8(v) end
Ui.surfItems = imgui.new["const char*"][#Ui.surfNames](Ui.surfNames)

Ui.partNames = { ru("Выключены"), ru("Немного"), ru("Много") }
for i, v in ipairs(Ui.partNames) do Ui.partNames[i] = u8(v) end
Ui.partItems = imgui.new["const char*"][#Ui.partNames](Ui.partNames)

function Ui.fontIndex(name)
    for i, set in ipairs(Fonts.sets or {}) do
        if set.name == name then return i - 1 end
    end
    return 0
end

-- применяет выбранное семейство шрифтов и размер (масштаб 80-125%)
function Ui.applyFont()
    local set = Fonts.sets and (Fonts.sets[S.fontFamily[0] + 1] or Fonts.sets[1])
    if set then
        Fonts.body, Fonts.bold, Fonts.smallBold, Fonts.heading = set.body, set.bold, set.smallBold, set.heading
        S.fontName = set.name
    end
    imgui.GetIO().FontGlobalScale = clamp(S.fontSize[0], 80, 125) / 100
end

function Ui.applySurface(idx)
    local s = Ui.surfaces[(tonumber(idx) or 0) + 1] or Ui.surfaces[1]
    for k, v in pairs(s) do
        local t = P[k]
        t[1], t[2], t[3] = v[1], v[2], v[3]
    end
end
Ui.applySurface(S.surface[0])

function Ui.hsv(h, s, v)
    local i = math_floor(h * 6)
    local f = h * 6 - i
    local p, q, t = v * (1 - s), v * (1 - f * s), v * (1 - (1 - f) * s)
    i = i % 6
    if i == 0 then return v, t, p
    elseif i == 1 then return q, v, p
    elseif i == 2 then return p, v, t
    elseif i == 3 then return p, q, v
    elseif i == 4 then return t, p, v end
    return v, p, q
end

-- переливание акцента: меняет только P.accent, сохранённый цвет не трогает
function Ui.tickAccent()
    if S.rainbow[0] then
        local r, g, b = Ui.hsv((now() * (0.02 + S.rainbowSpeed[0] * 0.02)) % 1, 0.78, 1.0)
        P.accent[1], P.accent[2], P.accent[3] = r, g, b
        Ui.rainbowOn = true
    elseif Ui.rainbowOn then
        Ui.rainbowOn = false
        update_accent()
    end
end

Ui.parts = {}
function Ui.drawParticles(dl, x, y, w, h)
    local want = ({ 0, 18, 40 })[(tonumber(S.particles[0]) or 0) + 1] or 0
    local list = Ui.parts
    while #list < want do
        list[#list + 1] = { x = math.random(), y = math.random(), s = 0.02 + math.random() * 0.05,
            r = 1 + math.random() * 2.2, ph = math.random() * 6.28 }
    end
    while #list > want do list[#list] = nil end
    if want == 0 then Ui.partT = nil; return end
    local t = now()
    local dt = clamp(t - (Ui.partT or t), 0, 0.1)
    Ui.partT = t
    for _, p in ipairs(list) do
        p.y = p.y - p.s * dt
        if p.y < 0 then p.y = 1; p.x = math.random() end
        local px = clamp(x + 6 + (w - 12) * (p.x + 0.015 * math_sin(t * 0.8 + p.ph)), x + 6, x + w - 6)
        local py = y + 6 + (h - 12) * p.y
        local edge = math.min(1, p.y * 6, (1 - p.y) * 6)
        local a = (0.10 + 0.10 * math_sin(t * 1.5 + p.ph)) * edge
        dl:AddCircleFilled(ImVec2(px, py), p.r, u32(P.accent, a), 10)
    end
end

-- бегущий блик по верхней линии окна
function Ui.drawShimmer(dl, x, y, w)
    if not S.shimmer[0] then return end
    local x0, span, half = x + 20, w - 40, 90
    local center = x0 + ((now() * 0.28) % 1.4 - 0.2) * span
    local left = math.max(center - half, x0)
    local mid = clamp(center, x0, x0 + span)
    local right = math.min(center + half, x0 + span)
    local c0, c1 = u32({ 1, 1, 1 }, 0), u32({ 1, 0.92, 0.92 }, 0.95)
    if left < mid then dl:AddRectFilledMultiColor(ImVec2(left, y), ImVec2(mid, y + 2), c0, c1, c1, c0) end
    if mid < right then dl:AddRectFilledMultiColor(ImVec2(mid, y), ImVec2(right, y + 2), c1, c0, c0, c1) end
end

-- живой предпросмотр: переключатели, кнопка, статус и полоса прогресса
function Ui.preview(x, y, w, h)
    local dl = imgui.GetWindowDrawList()
    local cy = y + h * 0.5
    local sx = x + 18
    dl:AddRectFilled(ImVec2(sx, cy - 10), ImVec2(sx + 38, cy + 10), u32(P.accent), 10)
    dl:AddCircleFilled(ImVec2(sx + 28, cy), 7, u32({ 0.96, 0.95, 0.95 }), 20)
    dl:AddRectFilled(ImVec2(sx + 50, cy - 10), ImVec2(sx + 88, cy + 10), u32(P.cardHi, 0.8), 10)
    dl:AddRect(ImVec2(sx + 50, cy - 10), ImVec2(sx + 88, cy + 10), u32(P.border, 0.9), 10, nil, 1)
    dl:AddCircleFilled(ImVec2(sx + 60, cy), 7, u32({ 0.96, 0.95, 0.95 }), 20)

    local bx, bw, bh = sx + 108, 120, 34
    local by = cy - bh * 0.5
    if S.glow[0] > 0.02 then
        for i = 8, 1, -2 do
            dl:AddRect(ImVec2(bx - i * 0.5, by - i * 0.5), ImVec2(bx + bw + i * 0.5, by + bh + i * 0.5),
                u32(P.accent, 0.035 * S.glow[0] * (8 - i + 2) / 2), Ui.r(8) + i * 0.5, nil, 1.5)
        end
    end
    dl:AddRectFilled(ImVec2(bx, by), ImVec2(bx + bw, by + bh), u32(P.accent, 0.8), Ui.r(8))
    dl:AddRectFilledMultiColor(ImVec2(bx, by), ImVec2(bx + bw, by + bh * 0.5),
        u32({ 1, 1, 1 }, 0.16), u32({ 1, 1, 1 }, 0.16), u32({ 1, 1, 1 }, 0), u32({ 1, 1, 1 }, 0))
    local label = u8(ru("Кнопка"))
    local ts = imgui.CalcTextSize(label)
    text(dl, bx + (bw - ts.x) * 0.5, by + (bh - ts.y) * 0.5, u32({ 1, 1, 1 }), label, Fonts.bold)

    local chipX, chipW = bx + bw + 20, 112
    dl:AddRectFilled(ImVec2(chipX, cy - 13), ImVec2(chipX + chipW, cy + 13), u32(P.success, 0.14), Ui.r(13))
    dl:AddRect(ImVec2(chipX, cy - 13), ImVec2(chipX + chipW, cy + 13), u32(P.success, 0.4), Ui.r(13), nil, 1)
    dl:AddCircleFilled(ImVec2(chipX + 14, cy), 3.5 + 0.8 * math_sin(now() * 4), u32(P.success), 12)
    text(dl, chipX + 26, cy - 8, u32(P.success), u8(ru("Работает")), Fonts.smallBold)

    local px = chipX + chipW + 20
    local pw = x + w - 18 - px
    if pw > 40 then
        local frac = 0.5 + 0.5 * math_sin(now() * 1.2)
        dl:AddRectFilled(ImVec2(px, cy - 4), ImVec2(px + pw, cy + 4), u32(P.cardHi), 4)
        dl:AddRectFilledMultiColor(ImVec2(px, cy - 4), ImVec2(px + math.max(6, pw * frac), cy + 4),
            u32(P.accent, 0.55), u32(P.accent, 1), u32(P.accent, 1), u32(P.accent, 0.55))
    end
end

function Ui.switch(id, value)
    local w, h = 38, 20
    local p = imgui.GetCursorScreenPos()
    imgui.InvisibleButton("##sw_" .. id, ImVec2(w, h))
    local hovered = imgui.IsItemHovered()
    local clicked = imgui.IsItemClicked()
    if clicked then value[0] = not value[0] end

    local dl = imgui.GetWindowDrawList()
    local trackCol = value[0] and u32(P.accent) or u32(P.cardHi, hovered and 1.0 or 0.8)
    dl:AddRectFilled(p, ImVec2(p.x + w, p.y + h), trackCol, h * 0.5)
    if not value[0] then
        dl:AddRect(p, ImVec2(p.x + w, p.y + h), u32(P.border, 0.9), h * 0.5, nil, 1)
    end
    local kx = value[0] and (p.x + w - h * 0.5) or (p.x + h * 0.5)
    dl:AddCircleFilled(ImVec2(kx, p.y + h * 0.5), h * 0.5 - 3, u32({ 0.96, 0.95, 0.95 }), 20)
    return clicked
end

function Ui.button(id, label, w, h, variant, disabled)
    if w == -1 then w = imgui.GetContentRegionAvail().x end
    w = w or imgui.GetContentRegionAvail().x
    h = h or 34
    variant = variant or "default"
    local p = imgui.GetCursorScreenPos()
    imgui.InvisibleButton("##btn_" .. id, ImVec2(w, h))
    local hovered = not disabled and imgui.IsItemHovered()
    local active  = not disabled and imgui.IsItemActive()
    local clicked = not disabled and imgui.IsItemClicked()

    local dl = imgui.GetWindowDrawList()
    local bg, border, tc
    if disabled then
        bg = u32(P.card, 0.4); border = u32(P.border, 0.3); tc = u32(P.dim)
    elseif variant == "accent" then
        bg = u32(P.accent, active and 0.95 or (hovered and 0.88 or 0.78))
        border = bg
        tc = u32({ 1, 1, 1 })
    elseif variant == "danger" then
        bg = u32(P.danger, active and 0.35 or (hovered and 0.25 or 0.15))
        border = u32(P.danger, hovered and 0.6 or 0.35)
        tc = u32(P.danger)
    else
        bg = u32(P.cardHi, active and 1.0 or (hovered and 0.85 or 0.55))
        border = u32(P.border, hovered and 0.85 or 0.55)
        tc = u32(P.text)
    end

    if variant == "accent" and not disabled and S.glow[0] > 0.02 then
        local g = hovered and 14 or 8
        for i = g, 1, -2 do
            dl:AddRect(ImVec2(p.x - i * 0.5, p.y - i * 0.5), ImVec2(p.x + w + i * 0.5, p.y + h + i * 0.5),
                u32(P.accent, 0.035 * S.glow[0] * (g - i + 2) / 2), Ui.r(8) + i * 0.5, nil, 1.5)
        end
    end
    dl:AddRectFilled(p, ImVec2(p.x + w, p.y + h), bg, Ui.r(8))
    if variant == "accent" and not disabled then
        dl:AddRectFilledMultiColor(p, ImVec2(p.x + w, p.y + h * 0.5),
            u32({1,1,1}, 0.16), u32({1,1,1}, 0.16), u32({1,1,1}, 0), u32({1,1,1}, 0))
    end
    if variant ~= "accent" then
        dl:AddRect(p, ImVec2(p.x + w, p.y + h), border, Ui.r(8), nil, 1)
    end

    local rendered = u8(label)
    if Fonts.bold then imgui.PushFont(Fonts.bold) end
    local ts = imgui.CalcTextSize(rendered)
    dl:AddText(ImVec2(p.x + (w - ts.x) * 0.5, p.y + (h - ts.y) * 0.5), tc, rendered)
    if Fonts.bold then imgui.PopFont() end
    return clicked
end

function Ui.label(title)
    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetCursorScreenPos()
    dl:AddRectFilled(ImVec2(p.x + 2, p.y + 5), ImVec2(p.x + 5, p.y + 17), u32(P.accent), 1)
    text(dl, p.x + 12, p.y + 3, u32(P.muted), u8(title), Fonts.smallBold)
    imgui.Dummy(ImVec2(10, 26))
end

-- ������ ��������: ���� ��������, ������ ������ � �������������
function Ui.group(title, items)
    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetCursorScreenPos()
    local w = imgui.GetContentRegionAvail().x
    local total = 0
    for _, it in ipairs(items) do total = total + (it.h or ROW_H) end

    if title then
        dl:AddRectFilled(ImVec2(p.x + 2, p.y + 5), ImVec2(p.x + 5, p.y + 17), u32(P.accent), 1)
        text(dl, p.x + 12, p.y + 3, u32(P.muted), u8(title), Fonts.smallBold)
    end
    local top = p.y + (title and 26 or 0)
    dl:AddRectFilled(ImVec2(p.x, top), ImVec2(p.x + w, top + total), u32(P.card), Ui.r(12))
    dl:AddRect(ImVec2(p.x, top), ImVec2(p.x + w, top + total), u32(P.border, 0.7), Ui.r(12), nil, 1)

    local y = top
    for i, it in ipairs(items) do
        local h = it.h or ROW_H
        if i > 1 then
            dl:AddLine(ImVec2(p.x + 16, y), ImVec2(p.x + w - 16, y), u32(P.border, 0.45), 1)
        end
        if it.title then
            if it.desc and it.desc ~= "" then
                text(dl, p.x + 16, y + 9, u32(P.text), u8(it.title), Fonts.bold)
                text(dl, p.x + 16, y + 30, u32(P.text, 0.85), u8(it.desc), Fonts.body)
            else
                text(dl, p.x + 16, y + (h - 18) * 0.5, u32(P.text), u8(it.title), Fonts.bold)
            end
        end

        local rx = p.x + w - 16
        local k = it.kind
        if k == "switch" then
            imgui.SetCursorScreenPos(ImVec2(rx - 38, y + (h - 20) * 0.5))
            if Ui.switch(it.id, it.ptr) then
                markDirty()
                if it.onChange then it.onChange() end
            end
        elseif k == "slider" then
            imgui.SetCursorScreenPos(ImVec2(rx - 210, y + (h - 20) * 0.5))
            imgui.PushItemWidth(210)
            if imgui.SliderInt("##" .. it.id, it.ptr, it.mn, it.mx, u8(it.fmt)) then
                if it.onChange then it.onChange() end
                markDirty()
            end
            imgui.PopItemWidth()
        elseif k == "sliderf" then
            local sw = it.sw or 210
            imgui.SetCursorScreenPos(ImVec2(rx - sw, y + (h - 20) * 0.5))
            imgui.PushItemWidth(sw)
            if imgui.SliderFloat("##" .. it.id, it.ptr, it.mn, it.mx, it.fmt) then
                if it.onChange then it.onChange() end
                markDirty()
            end
            imgui.PopItemWidth()
        elseif k == "combo" then
            local cw = it.cw or 170
            imgui.SetCursorScreenPos(ImVec2(rx - cw, y + (h - 22) * 0.5))
            imgui.PushItemWidth(cw)
            if imgui.Combo("##" .. it.id, it.ptr, it.items, it.count) then
                if it.onChange then it.onChange() end
                markDirty()
            end
            imgui.PopItemWidth()
        elseif k == "button" then
            local bw = it.bw or 140
            imgui.SetCursorScreenPos(ImVec2(rx - bw, y + (h - 32) * 0.5))
            if Ui.button(it.id, it.label, bw, 32, it.variant) then it.onClick() end
        elseif k == "custom" then
            it.draw(p.x, y, w, h)
        end
        y = y + h
    end

    imgui.SetCursorScreenPos(ImVec2(p.x, top + total))
    imgui.Dummy(ImVec2(w, 16))
end

function Ui.statCard(title, value, accent, w, h)
    local p = imgui.GetCursorScreenPos()
    local dl = imgui.GetWindowDrawList()
    dl:AddRectFilled(p, ImVec2(p.x + w, p.y + h), u32(P.card), Ui.r(12))
    dl:AddRect(p, ImVec2(p.x + w, p.y + h), u32(P.border, 0.7), Ui.r(12), nil, 1)
    dl:AddRectFilled(ImVec2(p.x + 1, p.y + 16), ImVec2(p.x + 4, p.y + h - 16), u32(accent), 2)
    text(dl, p.x + 16, p.y + 12, u32(P.muted), u8(title), Fonts.smallBold)
    text(dl, p.x + 16, p.y + 32, u32(P.text), u8(value), Fonts.heading)
    imgui.Dummy(ImVec2(w, h))
end

-- �������� ������ ��� ��������
function Ui.moduleCard(id, title, desc, icon, running, status, w, onToggle, onOpen)
    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetCursorScreenPos()
    local h = 108
    dl:AddRectFilled(p, ImVec2(p.x + w, p.y + h), u32(P.card), Ui.r(14))
    if running then
        dl:AddRectFilledMultiColor(p, ImVec2(p.x + w, p.y + h),
            u32(P.accent, 0.14), u32(P.accent, 0.02), u32(P.accent, 0.02), u32(P.accent, 0.14))
    end
    dl:AddRect(p, ImVec2(p.x + w, p.y + h), u32(running and P.accent or P.border, running and 0.55 or 0.7), Ui.r(14), nil, 1)

    local ix, iy = p.x + 18, p.y + 22
    dl:AddRectFilled(ImVec2(ix, iy), ImVec2(ix + 52, iy + 52), u32(P.accent, 0.18), 12)
    dl:AddRect(ImVec2(ix, iy), ImVec2(ix + 52, iy + 52), u32(P.accent, 0.7), 12, nil, 1.2)
    drawNavIcon(dl, icon, ix + 26, iy + 26, { 1.0, 0.45, 0.48 })

    text(dl, p.x + 84, p.y + 16, u32(P.text), u8(title), Fonts.heading)
    text(dl, p.x + 84, p.y + 46, u32(P.muted), u8(desc), Fonts.smallBold)
    local pulse = running and (1.2 * math_sin(now() * 4)) or 0
    dl:AddCircleFilled(ImVec2(p.x + 90, p.y + 82), 4 + pulse, u32(running and P.success or P.dim), 12)
    text(dl, p.x + 102, p.y + 75, u32(running and P.success or P.dim), u8(status), Fonts.smallBold)

    local by = p.y + (h - 36) * 0.5
    imgui.SetCursorScreenPos(ImVec2(p.x + w - 16 - 110, by))
    if Ui.button(id .. "_o", ru("Настроить"), 110, 36) then onOpen() end
    imgui.SetCursorScreenPos(ImVec2(p.x + w - 16 - 110 - 10 - 124, by))
    if Ui.button(id .. "_t", running and ru("Остановить") or ru("Запустить"), 124, 36, running and "danger" or "accent") then onToggle() end

    imgui.SetCursorScreenPos(ImVec2(p.x, p.y + h))
    imgui.Dummy(ImVec2(w, 12))
end

--================= ������ ���� =================--
local W, H = 820, 560
local SB_X, SB_W = 10, 188
local CONTENT_X = 214
local TOP_H = 64

local TAB_HOME, TAB_FISH, TAB_TRUCK, TAB_TRAIN, TAB_OHOTA, TAB_SVALKA, TAB_CASE, TAB_LOOK, TAB_SET = 1, 2, 3, 4, 5, 6, 7, 14, 15
TAB_SCHOOL = 8
TAB_SIM = 9
TAB_MET = 10
TAB_CARS = 11
TAB_UGON = 12
TAB_MOTO = 13

local Tabs = {
    { ru("Главная"), ru("Обзор модулей и управление"), 1 },
    { ru("Рыбалка"), ru("Автоматическая ловля и сбор улова"), 2 },
    { ru("Дальнобойщик"), ru("Автоматический выбор заказов"), 5 },
    { ru("Оформление"), ru("Темы, шрифт, анимации и HUD"), 3 },
    { ru("Настройки"), ru("Управление, уведомления и выход"), 4 },
    { ru("Поезд"), ru("Автопилот машиниста"), 5 },
}

local trainTab = table.remove(Tabs, 6)
table.insert(Tabs, 4, trainTab)
table.insert(Tabs, 5, { "\206\245\238\242\224", "\204\229\242\234\232, \239\240\232\246\229\235 \232 \243\242\232\235\232\242\251", 4 })
table.insert(Tabs, 6, { ru("Свалка"), ru("Метки предметов на свалке"), 3 })
table.insert(Tabs, 7, { ru("Кейсы"), ru("Автопокупка кейсов по таймеру"), 5 })
table.insert(Tabs, 8, { ru("Школа Танцев"), ru("Автонажатие клавиш в танцах"), 5 })
table.insert(Tabs, 9, { ru("SIM-карта"), ru("Перебор номеров телефона"), 5 })
table.insert(Tabs, 10, { ru("Металлопоиск"), ru("Автопоиск и раскопка кладов"), 4 })
table.insert(Tabs, 11, { ru("Каталог авто"), ru("Иконки, ID и WH машин в мире"), 15 })
table.insert(Tabs, 12, { ru("Автоугон"), ru("Автоввод кода взлома авто"), 16 })
table.insert(Tabs, 13, { ru("Мото"), ru("Автоотправка пакетов Moto Catcher"), 17 })
Tabs[TAB_TRAIN][3] = 11
Tabs[TAB_OHOTA][3] = 10
Tabs[TAB_SVALKA][3] = 12
Tabs[TAB_CASE][3] = 7
Tabs[TAB_SCHOOL][3] = 8
Tabs[TAB_SIM][3] = 6
Tabs[TAB_MET][3] = 9
Tabs[TAB_SET][3] = 14

local State = {
    window = imgui.new.bool(false),
    tab = 1,
    dragPos = nil,
    lastMouse = nil,
}

--================= Кейсы =================--
caseCatcher = {
    enabled = imgui.new.bool(false),
    timerDuration = nil,
    timerStartedAt = nil,
    lastBuy = 0,
    quantities = {},
}

caseCatcher.categories = {
    { id = 30, name = ru("Форсаж") },
    { id = 31, name = ru("Темные дела") },
    { id = 32, name = ru("Весёлая ночь") },
    { id = 33, name = ru("Оперской") },
    { id = 34, name = ru("Новогодний") },
    { id = 35, name = ru("Черное золото") },
    { id = 36, name = ru("Охотники") },
    { id = 37, name = ru("Египетская сила") },
    { id = 38, name = ru("Весёлая ночь 2") },
    { id = 39, name = ru("Рождественский экспресс") },
    { id = 40, name = ru("Путь воина") },
    { id = 41, name = ru("Пиратский") },
    { id = 42, name = ru("Проклятие") },
    { id = 43, name = ru("Зимняя сказка") },
    { id = 44, name = ru("Бандитский кейс") },
    { id = 45, name = ru("Клоунский кейс") },
    { id = 46, name = ru("Мандариновый кейс") },
    { id = 47, name = ru("Тихая роскошь") },
    { id = 48, name = ru("Проклятие Велеса") },
}

for _, category in ipairs(caseCatcher.categories) do
    caseCatcher.quantities[category.id] = imgui.new.int(0)
end

local function sendCasePacket()
    local lines = {}
    for _, category in ipairs(caseCatcher.categories) do
        local quantity = caseCatcher.quantities[category.id][0]
        if quantity > 0 then lines[#lines + 1] = string.format("%d|0|0|%d", category.id, quantity) end
    end
    if #lines == 0 then return false end

    local bytes = {}
    local function wB(value) bytes[#bytes + 1] = value end
    local function wI32(value)
        for _ = 1, 4 do
            wB(value % 256)
            value = math.floor(value / 256)
        end
    end
    local function wS(value)
        wI32(#value)
        for i = 1, #value do wB(value:byte(i)) end
    end

    wB(0xD7); wB(0x02); wB(0x00); wI32(0)
    wS("DS_OnPlayerBuyCart")
    wI32(4); wB(100); wI32(#lines); wB(0x73)
    local encoded = {}
    for _, line in ipairs(lines) do encoded[#encoded + 1] = '"' .. line .. '"' end
    wS("[" .. table.concat(encoded, ",") .. "]")

    local bs = raknetNewBitStream()
    if not bs then return false end
    local ok, result = pcall(function()
        for i = 1, #bytes do raknetBitStreamWriteInt8(bs, bytes[i]) end
        return raknetSendBitStream(bs)
    end)
    pcall(raknetDeleteBitStream, bs)
    return ok and result ~= false
end

function caseCatcher.basketTotal()
    local total = 0
    for _, quantity in pairs(caseCatcher.quantities) do total = total + quantity[0] end
    return total
end

function caseCatcher.update()
    if not caseCatcher.enabled[0] or not caseCatcher.timerDuration or not caseCatcher.timerStartedAt then return end
    local currentTime = getGameTimer() / 1000
    local remaining = caseCatcher.timerDuration - (currentTime - caseCatcher.timerStartedAt)
    if remaining <= 0 and (currentTime - caseCatcher.lastBuy) >= 2 then
        local hasItems = false
        for _, quantity in pairs(caseCatcher.quantities) do
            if quantity[0] > 0 then hasItems = true break end
        end
        if not hasItems then
            if not caseCatcher.warnedEmpty then
                caseCatcher.warnedEmpty = true
                Notifications.push("warning", ru("Кейсы"), ru("Таймер истёк, но корзина пуста: задайте количества"))
            end
        elseif sendCasePacket() then
            caseCatcher.lastBuy = currentTime
            caseCatcher.timerStartedAt = currentTime - caseCatcher.timerDuration
            caseCatcher.sentCount = (caseCatcher.sentCount or 0) + 1
            Notifications.push("success", ru("Кейсы"), ru("Заказ кейсов отправлен"))
            print("[Case] order sent")
        elseif not caseCatcher.warnedSend then
            caseCatcher.warnedSend = true
            Notifications.push("danger", ru("Кейсы"), ru("Не удалось отправить заказ"))
            print("[Case] sendCasePacket failed")
        end
    end
end

function caseCatcher.onPacket(id, bs)
    if id ~= 215 then return end
    local startOffset = raknetBitStreamGetReadOffset(bs)
    raknetBitStreamResetReadPointer(bs)
    raknetBitStreamReadInt8(bs)
    local rpcId = raknetBitStreamReadInt16(bs)
    raknetBitStreamReadInt32(bs)
    local count = raknetBitStreamReadInt8(bs)
    if rpcId == 2 and count and count > 0 and count < 128 then
        local parts = {}
        for _ = 1, count do
            local len = raknetBitStreamReadInt32(bs)
            if len and len > 0 and len < 10000 then
                local success, value = pcall(raknetBitStreamReadString, bs, len)
                if success and value and value ~= "" then parts[#parts + 1] = value end
            end
        end
        local text = table.concat(parts)
        if text:find("onServerResponse(22", 1, true) then
            local seconds = text:match("onServerResponse%(22,%s*'%[%[[^%]]*%],%s*%[[^%]]*%],%s*(%d+),")
            if seconds then
                caseCatcher.timerDuration = tonumber(seconds)
                caseCatcher.timerStartedAt = getGameTimer() / 1000
                caseCatcher.warnedEmpty, caseCatcher.warnedSend = false, false
                print("[Case] timer received: " .. seconds .. " s")
            else
                print("[Case] onServerResponse(22 found, timer format not recognized: " .. text:sub(1, 160))
            end
        end
    end
    raknetBitStreamSetReadOffset(bs, startOffset)
end

--================= Школа (автотанцы) =================--
shkola = {
    enabled = imgui.new.bool(false),
    pressed = 0,
    last = "",
}

shkola.keys = {
    { pattern = "[0]", name = "W",     code = 87 },
    { pattern = "[1]", name = "A",     code = 65 },
    { pattern = "[2]", name = "S",     code = 83 },
    { pattern = "[3]", name = "D",     code = 68 },
    { pattern = "[4]", name = "SHIFT", code = 16 },
    { pattern = "[5]", name = "SPACE", code = 32 },
    { pattern = "[6]", name = "CTRL",  code = 17 },
}

function shkola.buildPacket(keyCode)
    local data = { 215, 2, 0, 0, 0, 0, 0, 21, 0, 0, 0 }
    for c in ("OnPlayerClientSideKey"):gmatch(".") do data[#data + 1] = c:byte() end
    for _, b in ipairs({ 2, 0, 0, 0, 100, keyCode, 0, 0, 0 }) do data[#data + 1] = b end
    return data
end

for _, key in ipairs(shkola.keys) do key.packet = shkola.buildPacket(key.code) end

function shkola.toggle()
    shkola.enabled[0] = not shkola.enabled[0]
    pushLog(shkola.enabled[0] and ru("Школа запущена") or ru("Школа остановлена"), shkola.enabled[0] and "success" or "muted")
    Notifications.push(shkola.enabled[0] and "success" or "info", ru("Школа"),
        shkola.enabled[0] and ru("Автотанцы включены") or ru("Автотанцы выключены"))
end

function shkola.onPacket(id, bs)
    if id ~= 215 or not shkola.enabled[0] then return end

    local startOffset = raknetBitStreamGetReadOffset(bs)
    local first
    local ok, err = pcall(function()
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 24 then return end
        raknetBitStreamIgnoreBits(bs, 8)
        if raknetBitStreamReadInt16(bs) ~= 2 then return end
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 40 then return end

        raknetBitStreamReadInt32(bs)
        local count = raknetBitStreamReadInt8(bs)
        if count <= 0 then return end

        for n = 1, count do
            if raknetBitStreamGetNumberOfUnreadBits(bs) < 32 then break end
            local length = raknetBitStreamReadInt32(bs)
            if length <= 0 or length > 65535 or length * 8 > raknetBitStreamGetNumberOfUnreadBits(bs) then break end
            local str = raknetBitStreamReadString(bs, length)
            if n == 1 then first = str end
        end
    end)
    raknetBitStreamSetReadOffset(bs, startOffset)
    if not ok then print("[Shkola] Packet parse failed: " .. tostring(err)) return end
    if not first then return end

    if first:find("interface") and first:find("DanceTrack") and first:find("showButton") then
        for _, key in ipairs(shkola.keys) do
            if first:find(key.pattern) then
                sendBytes(key.packet)
                shkola.pressed = shkola.pressed + 1
                shkola.last = key.name
                if S.chat[0] then sampAddChatMessage("{FF3B3B}[Школа] {FFFFFF}" .. ru("Нажата клавиша ") .. key.name, -1) end
            end
        end
    end
end

--================= SIM-карта (перебор номеров) =================--
ezsim = {
    enabled = false,
    index = 1,
    nextAt = 0,
    sent = 0,
    last = "",
    startDelay = 444,
    interval = 794,
}

ezsim.numbers = {
    111111, 222222, 333333, 444444, 555555, 666666, 777777, 888888, 999999, 100000,
    200000, 300000, 400000, 500000, 600000, 700000, 800000, 900000, 333221, 100001,
    200002, 300003, 400004, 500005, 600006, 700007, 800008, 900009, 123456, 654321,
    543210, 202222, 220222, 222022, 222202, 222220, 303333, 330333, 333033, 333303,
    333330, 404444, 440444, 444044, 444404, 444440, 505555, 550555, 555055, 555505,
    555550, 606666, 660666, 666066, 666606, 666660, 707777, 770777, 777077, 777707,
    777770, 808888, 880888, 888088, 888808, 888880, 909999, 990999, 999099, 999909,
    999990, 101111, 110111, 111011, 111101, 111110, 212222, 221222, 222122, 222212,
    222221, 313333, 331333, 333133, 333313, 333331, 414444, 441444, 444144, 444414,
    444441, 515555, 551555, 555155, 555515, 555551, 616666, 661666, 666166, 666616,
    666661, 717777, 771777, 777177, 777717, 777771, 818888, 881888, 888188, 888818,
    888881, 919999, 991999, 999199, 999919, 999991, 323333, 332333, 333233, 333323,
    333332, 424444, 442444, 444244, 444424, 444442, 525555, 552555, 555255, 555525,
    555552, 626666, 662666, 666266, 666626, 666662, 727777, 772777, 777277, 777727,
    777772, 828888, 882888, 888288, 888828, 888882, 929999, 992999, 999299, 999929,
    999992, 121111, 112111, 111211, 111121, 111112, 232222, 223222, 222322, 222232,
    222223, 434444, 443444, 444344, 444434, 444443, 535555, 553555, 555355, 555535,
    555553, 636666, 663666, 666366, 666636, 666663, 737777, 773777, 777377, 777737,
    777773, 838888, 883888, 888388, 888838, 888883, 939999, 993999, 999399, 999939,
    999993, 131111, 113111, 111311, 111131, 111113, 242222, 224222, 222422, 222242,
    222224, 343333, 334333, 333433, 333343, 333334, 545555, 554555, 555455, 555545,
    555554, 646666, 664666, 666466, 666646, 666664, 747777, 774777, 777477, 777747,
    777774, 848888, 884888, 888488, 888848, 888884, 949999, 994999, 999499, 999949,
    999994, 141111, 114111, 111411, 111141, 111114, 252222, 225222, 222522, 222252,
    222225, 353333, 335333, 333533, 333353, 333335, 454444, 445444, 444544, 444454,
    444445, 656666, 665666, 666566, 666656, 666665, 757777, 775777, 777577, 777757,
    777775, 858888, 885888, 888588, 888858, 888885, 959999, 995999, 999599, 999959,
    999995, 151111, 115111, 111511, 111151, 111115, 262222, 226222, 222622, 222262,
    222226, 363333, 336333, 333633, 333363, 333336, 464444, 446444, 444644, 444464,
    444446, 565555, 556555, 555655, 555565, 555556, 767777, 776777, 777677, 777767,
    777776, 868888, 886888, 888688, 888868, 888886, 969999, 996999, 999699, 999969,
    999996, 161111, 116111, 111611, 111161, 111116, 272222, 227222, 222722, 222272,
    222227, 373333, 337333, 333733, 333373, 333337, 474444, 447444, 444744, 444474,
    444447, 575555, 557555, 555755, 555575, 555557, 676666, 667666, 666766, 666676,
    666667, 878888, 887888, 888788, 888878, 888887, 979999, 997999, 999799, 999979,
    999997, 171111, 117111, 111711, 111171, 111117, 282222, 228222, 222822, 222282,
    222228, 383333, 338333, 333833, 333383, 333338, 484444, 448444, 444844, 444484,
    444448, 585555, 558555, 555855, 555585, 555558, 686666, 668666, 666866, 666686,
    666668, 787777, 778777, 777877, 777787, 777778, 989999, 998999, 999899, 999989,
    999998, 181111, 118111, 111811, 111181, 111118, 292222, 229222, 222922, 222292,
    222229, 393333, 339333, 333933, 333393, 333339, 494444, 449444, 444944, 444494,
    444449, 595555, 559555, 555955, 555595, 555559, 696666, 669666, 666966, 666696,
    666669, 797777, 779777, 777977, 777797, 777779, 898888, 889888, 888988, 888898,
    888889, 191111, 119111, 111911, 111191, 111119, 110000, 120000, 130000, 140000,
    150000, 160000, 170000, 180000, 190000, 210000, 220000, 230000, 240000, 250000,
    260000, 270000, 280000, 290000, 310000, 320000, 330000, 340000, 350000, 360000,
    370000, 380000, 390000, 410000, 420000, 430000, 440000, 450000, 460000, 470000,
    480000, 490000, 510000, 520000, 530000, 540000, 550000, 560000, 570000, 580000,
    590000, 610000, 620000, 630000, 640000, 650000, 660000, 670000, 680000, 690000,
    710000, 720000, 730000, 740000, 750000, 760000, 770000, 780000, 790000, 810000,
    820000, 830000, 840000, 850000, 860000, 870000, 880000, 890000, 910000, 920000,
    930000, 940000, 950000, 960000, 970000, 980000, 990000, 221122, 331133, 441144,
    551155, 661166, 771177, 881188, 991199, 112211, 332233, 442244, 552255, 662266,
    772277, 882288, 992299, 113311, 223322, 443344, 553355, 663366, 773377, 883388,
    993399, 114411, 224422, 334433, 554455, 664466, 774477, 884488, 994499, 115511,
    225522, 335533, 445544, 665566, 775577, 885588, 995599, 116611, 226622, 336633,
    446644, 556655, 776677, 886688, 996699, 117711, 227722, 337733, 447744, 557755,
    667766, 887788, 997799, 118811, 228822, 338833, 448844, 558855, 668866, 778877,
    998899, 119911, 229922, 339933, 449944, 559955, 669966, 779977, 889988, 111222,
    111333, 111444, 111555, 111666, 111777, 111888, 111999, 222333, 222444, 222555,
    222666, 222777, 222888, 222999, 333222, 333444, 333555, 333666, 333777, 333888,
    333999, 444222, 444333, 444555, 444666, 444777, 444888, 444999, 555222, 555333,
    555444, 555666, 555777, 555888, 555999, 666222, 666333, 666444, 666555, 666777,
    666888, 666999, 777222, 777333, 777444, 777555, 777666, 777888, 777999, 888222,
    888333, 888444, 888555, 888666, 888777, 888999, 999222, 999333, 999444, 999555,
    999666, 999777, 999888, 221111, 331111, 441111, 551111, 661111, 771111, 881111,
    991111, 332222, 442222, 552222, 662222, 772222, 882222, 992222, 223333, 443333,
    553333, 663333, 773333, 883333, 993333, 224444, 334444, 554444, 664444, 774444,
    884444, 994444, 225555, 335555, 445555, 665555, 775555, 885555, 995555, 226666,
    336666, 446666, 556666, 776666, 886666, 996666, 227777, 337777, 447777, 557777,
    667777, 887777, 997777, 228888, 338888, 448888, 558888, 668888, 778888, 998888,
    229999, 339999, 449999, 559999, 669999, 779999, 889999
}

-- OnDialogResponse: button = 1, list = 1, text = number
function ezsim.buildPacket(number)
    local data = { 215, 2, 0, 0, 0, 0, 0, 16, 0, 0, 0 }
    for c in ("OnDialogResponse"):gmatch(".") do data[#data + 1] = c:byte() end
    for _, b in ipairs({ 8, 0, 0, 0, 100, 0, 0, 0, 0, 100, 1, 0, 0, 0, 100, 1, 0, 0, 0, 115, #number, 0, 0, 0 }) do
        data[#data + 1] = b
    end
    for c in number:gmatch(".") do data[#data + 1] = c:byte() end
    return data
end

function ezsim.start()
    if ezsim.enabled then return end
    if bot.on then stopBot(ru("Остановлено для запуска перебора номеров")) end
    if truck.enabled then stopTrucking(true) end
    if trainbot.enabled then trainbot.stop() end
    if stopOhota then stopOhota(true) end
    if svalka.stop then svalka.stop(true) end
    if metsearch then metsearch.stop(true) end
    ezsim.enabled = true
    ezsim.index, ezsim.sent, ezsim.last = 1, 0, ""
    ezsim.nextAt = getGameTimer() + ezsim.startDelay
    pushLog(ru("Перебор номеров запущен"), "success")
    Notifications.push("success", ru("SIM-карта"), ru("Перебор номеров включён"))
end

function ezsim.stop(silent)
    if not ezsim.enabled then return end
    ezsim.enabled = false
    if not silent then
        pushLog(ru("Перебор номеров остановлен"), "muted")
        Notifications.push("info", ru("SIM-карта"), ru("Перебор номеров выключен"))
    end
end

function ezsim.toggle()
    if ezsim.enabled then ezsim.stop() else ezsim.start() end
end

function ezsim.update()
    if not ezsim.enabled or getGameTimer() < ezsim.nextAt then return end
    local number = tostring(ezsim.numbers[ezsim.index])
    sendBytes(ezsim.buildPacket(number))
    ezsim.nextAt = getGameTimer() + ezsim.interval
    ezsim.index = ezsim.index % #ezsim.numbers + 1
    ezsim.sent = ezsim.sent + 1
    ezsim.last = number
    if S.chat[0] then sampAddChatMessage("{FF3B3B}[SIM] {FFFFFF}" .. number, -1) end
end

function ezsim.isSuccess(str)
    return str:find(ru("Номер телефона изменен"), 1, true) ~= nil
        and str:find(ru("Теперь с Вами"), 1, true) ~= nil
        and str:find(ru("можно связаться по номеру"), 1, true) ~= nil
end

function ezsim.onPacket(id, bs)
    if id ~= 215 or not ezsim.enabled then return end

    local startOffset = raknetBitStreamGetReadOffset(bs)
    local success = false
    local ok, err = pcall(function()
        raknetBitStreamResetReadPointer(bs)
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 64 then return end
        raknetBitStreamIgnoreBits(bs, 8)
        if raknetBitStreamReadInt16(bs) ~= 2 then return end
        raknetBitStreamReadInt32(bs)
        for _ = 1, raknetBitStreamReadInt8(bs) do
            if raknetBitStreamGetNumberOfUnreadBits(bs) < 32 then break end
            local length = raknetBitStreamReadInt32(bs)
            if length <= 0 or length > 65535 or length * 8 > raknetBitStreamGetNumberOfUnreadBits(bs) then break end
            if ezsim.isSuccess(raknetBitStreamReadString(bs, length)) then
                success = true
                break
            end
        end
    end)
    raknetBitStreamSetReadOffset(bs, startOffset)
    if not ok then print("[SIM] Packet parse failed: " .. tostring(err)) return end
    if success then
        ezsim.stop(true)
        pushLog(ru("Номер телефона изменён"), "success")
        Notifications.push("success", ru("SIM-карта"), ru("Номер телефона изменён"))
        if S.chat[0] then sampAddChatMessage("{FF3B3B}[SIM] {FFFFFF}" .. ru("Номер изменён, перебор остановлен"), -1) end
    end
end

function ezsim.render(w)
    Ui.group(nil, {
        { kind = "custom", h = 70, title = ru("Перебор номеров"),
          desc = ezsim.enabled and ru("Работает") or ru("Выключен"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 132, y + (h - 34) * 0.5))
            if Ui.button("sim_toggle", ezsim.enabled and ru("Остановить") or ru("Запустить"), 132, 34,
                ezsim.enabled and "danger" or "accent") then
                ezsim.toggle()
            end
        end },
    })

    Ui.group(ru("Статистика"), {
        { title = ru("Отправлено номеров"), desc = tostring(ezsim.sent) .. " (" .. ru("в списке ") .. #ezsim.numbers .. ")" },
        { title = ru("Последний номер"), desc = ezsim.last ~= "" and ezsim.last or "-" },
        { title = ru("Как пользоваться"), desc = ru("Откройте окно ввода номера и введите /ezsim") },
    })
end

--================= Автоугон (код Hacking) =================--
-- Глобальная таблица (как ezsim): в основном чанке почти исчерпан лимит локальных переменных.
ugon = { armed = false, last = "", sent = 0 }

function ugon.chat(str)
    sampAddChatMessage(str, -1)
end

function ugon.sendCode(code)
    local bs = raknetNewBitStream()
    local head = {
        215, 2, 0, 0, 0, 0, 0, 23, 0, 0, 0,
        72, 97, 99, 107, 71, 97, 109, 101, 95, 79, 110,
        80, 108, 97, 121, 101, 114, 67, 104, 97, 110, 103, 101,
        2, 0, 0, 0,
        115, 32, 0, 0, 0
    }
    for i = 1, #head do raknetBitStreamWriteInt8(bs, head[i]) end
    local str = tostring(code)
    if #str < 32 then str = str .. string.rep(" ", 32 - #str) elseif #str > 32 then str = str:sub(1, 32) end
    for i = 1, 32 do raknetBitStreamWriteInt8(bs, string.byte(str, i)) end
    raknetSendBitStream(bs)
    raknetDeleteBitStream(bs)
end

function ugon.readText(bs)
    local out = ""
    for _ = 1, raknetBitStreamGetNumberOfBytesUsed(bs) do
        local b = raknetBitStreamReadInt8(bs)
        if b >= 32 and b <= 255 and b ~= 37 then out = out .. string.char(b) end
    end
    raknetBitStreamResetReadPointer(bs)
    return out
end

function ugon.arm()
    ugon.armed = true
    ugon.chat("{00FF00}[ugon]{FFFFFF} " .. ru("Ожидание пакета Hacking..."))
end

function ugon.disarm() ugon.armed = false end

function ugon.toggle()
    if ugon.armed then ugon.disarm() else ugon.arm() end
end

function ugon.onPacket(id, bs)
    if not ugon.armed then return end
    local txt = ugon.readText(bs)
    if not txt:find("Hacking") then return end
    local code = txt:match('Hacking[^"]*"([^"]+)"')
    if not code then
        ugon.chat("{FF0000}[ugon]{FFFFFF} " .. ru("Не удалось получить код"))
        return
    end
    ugon.last = code
    ugon.armed = false
    ugonLog.hackAt = os.time()
    lua_thread.create(function()
        local delay = math.max(0, tonumber(S.ugonDelay[0]) or 100)
        wait(delay) ugon.sendCode(code)
        wait(delay) ugon.sendCode(code)
        wait(delay) ugon.sendCode(code)
        ugon.sent = ugon.sent + 1
    end)
    ugon.chat("{00FF00}[ugon]{FFFFFF} " .. ru("Код: ") .. "{FFFF00}" .. code)
end

function ugon.render(w)
    Ui.group(nil, {
        { kind = "custom", h = 70, title = ru("Автоугон"),
          desc = ugon.armed and ru("Ожидание пакета Hacking...") or ru("Выключен"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 140, y + (h - 34) * 0.5))
            if Ui.button("ugon_toggle", ugon.armed and ru("Отменить") or ru("Ожидать код"), 140, 34,
                ugon.armed and "danger" or "accent") then
                ugon.toggle()
            end
        end },
    })

    Ui.group(ru("Настройки"), {
        { kind = "slider", id = "ugon_delay", title = ru("Задержка отправки"), desc = ru("Пауза перед каждым отправлением кода"),
          ptr = S.ugonDelay, mn = 0, mx = 20000, fmt = "%d " .. ru("мс") },
    })

    Ui.group(ru("Статистика"), {
        { title = ru("Последний код"), desc = ugon.last ~= "" and ugon.last or "-" },
        { title = ru("Отправок кода"), desc = tostring(ugon.sent) },
        { title = ru("Как пользоваться"), desc = ru("Включите ожидание (или /ugon), затем начните взлом авто") },
    })

    ugonLog.render(w)
end

--================= Логгер угонов =================--
-- Глобальная таблица (как ugon): в основном чанке почти исчерпан лимит локальных переменных.
ugonLog = {
    path = getWorkingDirectory() .. "\\config\\SofterRadmira_ugon_log.tsv",
    diagPath = getWorkingDirectory() .. "\\config\\SofterRadmira_ugon_diag.log",
    records = {}, loadedAt = -10,
    session = {}, sessionTotal = 0,
    hackAt = nil, lastModel = 0, lastModelAt = 0,
    lastAmount = 0, lastAmountAt = -100,
    lastMoney = nil, nextTick = 0,
    filter = nil, -- nil = все аккаунты
    -- Слова в CP1251, строчные. Если сервер пишет о выплате иначе, правьте эти списки.
    theftWords = { ru("угон"), ru("угнан"), ru("разборк"), ru("скупщик") },
    carWords = { ru("транспорт"), ru("автомобил"), ru("машин"), ru("авто ") },
    payWords = { ru("получил"), ru("заработал"), ru("выплат"), ru("заплатил") },
}

function ugonLog.lower(s)
    return (s:gsub("[A-Z\168\192-\223]", function(c)
        local b = c:byte()
        if b == 168 then return string.char(184) end
        return string.char(b + 32)
    end))
end

function ugonLog.has(s, words)
    for _, word in ipairs(words) do
        if s:find(word, 1, true) then return true end
    end
    return false
end

function ugonLog.money(n)
    local s = tostring(math.floor(n))
    return (s:reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")) .. " руб."
end

-- Достаёт сумму из строки: сначала ищем число рядом с валютой, затем после слова о выплате.
function ugonLog.amount(s)
    s = s:gsub("(%d)[ %.,\160](%d%d%d)%f[%D]", "%1%2")
    s = s:gsub("(%d)[ %.,\160](%d%d%d)%f[%D]", "%1%2")
    local n = s:match("(%d+)%s*" .. ru("руб")) or s:match("(%d+)%s*" .. ru("р%."))
        or s:match("%$%s*(%d+)") or s:match("(%d+)%s*%$")
    if not n then
        for _, word in ipairs(ugonLog.payWords) do
            local from = s:find(word, 1, true)
            if from then
                n = s:sub(from):match("%f[%d](%d%d%d+)%f[%D]")
                if n then break end
            end
        end
    end
    n = tonumber(n)
    if n and n >= 100 and n <= 100000000 then return n end
end

-- Чат игроков, объявления и админ-чат не должны попадать в статистику.
function ugonLog.isPlayerText(s)
    return s:find("%[%d+%][^:]-:") ~= nil
        or s:find("^%s*[%a_]+_[%a_]+[^:]-:") ~= nil
        or s:find(ru("говорит"), 1, true) ~= nil
        or s:find(ru("объявление"), 1, true) ~= nil
        or s:find("[a]", 1, true) ~= nil
end

-- Возвращает сумму, если строка похожа на выплату за угон.
function ugonLog.parse(raw)
    local s = ugonLog.lower((raw:gsub("{%x%x%x%x%x%x}", "")))
    if ugonLog.isPlayerText(s) or not ugonLog.has(s, ugonLog.payWords) then return nil end
    local theft = ugonLog.has(s, ugonLog.theftWords)
    -- после взлома (30 минут) достаточно упоминания транспорта
    if not theft and ugonLog.hackAt and os.time() - ugonLog.hackAt < 1800 then
        theft = ugonLog.has(s, ugonLog.carWords)
    end
    if theft then return ugonLog.amount(s) end
end

function ugonLog.account()
    local nick, server = "?", "?"
    pcall(function()
        local ok, id = sampGetPlayerIdByCharHandle(PLAYER_PED)
        if ok then nick = sampGetPlayerNickname(id) end
        server = sampGetCurrentServerName()
    end)
    return (nick:gsub("[\t\r\n]", " ")), (server:gsub("[\t\r\n]", " "))
end

-- Файл общий для всех аккаунтов на этом ПК: только дописываем и периодически перечитываем.
function ugonLog.load(force)
    if not force and os.clock() - ugonLog.loadedAt < 2 then return end
    ugonLog.loadedAt = os.clock()
    local file = io.open(ugonLog.path, "r")
    local records = {}
    if file then
        for line in file:lines() do
            local t, date, nick, server, amount, model =
                line:match("^(%d+)\t([%d%-]+)\t([^\t]*)\t([^\t]*)\t(%d+)\t(%d+)")
            if t then
                records[#records + 1] = { time = tonumber(t), date = date, nick = nick,
                    server = server, amount = tonumber(amount), model = tonumber(model), line = line }
            end
        end
        file:close()
    end
    ugonLog.records = records
end

function ugonLog.add(amount)
    local nick, server = ugonLog.account()
    local t = os.time()
    local model = 0
    if t - ugonLog.lastModelAt < 900 then model = ugonLog.lastModel end
    local rec = { time = t, date = os.date("%Y-%m-%d", t), nick = nick, server = server,
        amount = amount, model = model }
    rec.line = string.format("%d\t%s\t%s\t%s\t%d\t%d", t, rec.date, nick, server, amount, model)

    local file = io.open(ugonLog.path, "a")
    if file then
        file:write(rec.line, "\n")
        file:close()
    else
        sampAddChatMessage("{FF0000}[ugon]{FFFFFF} " .. ru("Не удалось записать лог угонов"), -1)
    end
    table.insert(ugonLog.session, rec)
    ugonLog.sessionTotal = ugonLog.sessionTotal + amount
    ugonLog.hackAt = nil
    ugonLog.load(true)

    sampAddChatMessage("{00FF00}[ugon]{FFFFFF} +" .. ru(ugonLog.money(amount)) ..
        ru(" | за сессию: ") .. ru(ugonLog.money(ugonLog.sessionTotal)), -1)
    Notifications.push("success", ru("Угон сдан"), "+" .. ru(ugonLog.money(amount)))
end

function ugonLog.removeLast()
    ugonLog.load(true)
    local nick = ugonLog.account()
    local index
    for i = #ugonLog.records, 1, -1 do
        if ugonLog.records[i].nick == nick then index = i break end
    end
    if not index then return end
    local removed = table.remove(ugonLog.records, index)
    local file = io.open(ugonLog.path, "w")
    if not file then return end
    for _, rec in ipairs(ugonLog.records) do file:write(rec.line, "\n") end
    file:close()
    for i = #ugonLog.session, 1, -1 do
        if ugonLog.session[i].line == removed.line then
            ugonLog.sessionTotal = ugonLog.sessionTotal - table.remove(ugonLog.session, i).amount
            break
        end
    end
    sampAddChatMessage("{00FF00}[ugon]{FFFFFF} " .. ru("Удалена запись: ") .. ru(ugonLog.money(removed.amount)), -1)
end

function ugonLog.diag(source, s)
    if not S.ugonDiag[0] then return end
    local file = io.open(ugonLog.diagPath, "a")
    if not file then return end
    if file:seek("end") < 512 * 1024 then
        file:write(os.date("%d.%m %H:%M:%S "), source, " | ", u8:encode(s:sub(1, 600), "CP1251"), "\n")
    end
    file:close()
end

function ugonLog.check(source, s)
    if source == "chat" then
        if not ugonLog.isPlayerText(ugonLog.lower(s)) and s:find("%d") then ugonLog.diag(source, s) end
    else
        local low = ugonLog.lower(s)
        if ugonLog.has(low, ugonLog.payWords) or ugonLog.has(low, ugonLog.theftWords) then
            ugonLog.diag(source, s)
        end
    end
    local amount = ugonLog.parse(s)
    if not amount then return end
    -- одна и та же выплата может прийти и в чат, и в интерфейс
    if amount == ugonLog.lastAmount and os.clock() - ugonLog.lastAmountAt < 10 then return end
    ugonLog.lastAmount, ugonLog.lastAmountAt = amount, os.clock()
    ugonLog.add(amount)
end

function ugonLog.onPacket(bs)
    local chars = {}
    raknetBitStreamResetReadPointer(bs)
    for i = 1, math.min(raknetBitStreamGetNumberOfBytesUsed(bs), 4096) do
        local b = raknetBitStreamReadInt8(bs)
        if b < 0 then b = b + 256 end
        if b >= 32 then chars[#chars + 1] = string.char(b) end
    end
    raknetBitStreamResetReadPointer(bs)
    local s = table.concat(chars)
    if s:find("\208[\176-\191]") then s = u8:decode(s) end -- интерфейс прислал UTF-8
    ugonLog.check("ui", s)
end

function ugonLog.update()
    if os.clock() < ugonLog.nextTick then return end
    ugonLog.nextTick = os.clock() + 0.5
    if isCharInAnyCar(PLAYER_PED) then
        ugonLog.lastModel = getCarModel(storeCarCharIsInNoSave(PLAYER_PED))
        ugonLog.lastModelAt = os.time()
    end
    local ok, money = pcall(getPlayerMoney, PLAYER_HANDLE)
    if ok and money then
        if ugonLog.lastMoney and money ~= ugonLog.lastMoney then
            ugonLog.diag("money", tostring(money - ugonLog.lastMoney))
        end
        ugonLog.lastMoney = money
    end
end

function ugonLog.carName(model)
    if not model or model == 0 then return "Авто" end
    return RadmirCars.nameOf(model) or ("ID " .. model)
end

function ugonLog.dateLabel(date)
    local y, m, d = date:match("(%d+)-(%d+)-(%d+)")
    return d .. "." .. m .. "." .. y
end

-- Панель на главном экране
function ugonLog.renderPanel()
    local display = imgui.GetIO().DisplaySize
    local rows = math.min(#ugonLog.session, 5)
    local W, H = 290, 66 + math.max(rows, 1) * 22
    local x = S.ugonPanelSide[0] == 1 and 14 or display.x - W - 14
    imgui.SetNextWindowPos(ImVec2(x, display.y * 0.36), Cond.Always)
    imgui.SetNextWindowSize(ImVec2(W, H), Cond.Always)
    imgui.PushStyleColor(imgui.Col.WindowBg, ImVec4(0, 0, 0, 0))
    imgui.PushStyleColor(imgui.Col.Border, ImVec4(0, 0, 0, 0))
    imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, ImVec2(0, 0))
    imgui.Begin("##sr_ugon_panel", nil,
        imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoResize + imgui.WindowFlags.NoMove +
        imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoInputs + imgui.WindowFlags.NoBringToFrontOnFocus)
    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetWindowPos()
    dl:AddRectFilled(p, ImVec2(p.x + W, p.y + H), u32(P.bg, 0.88), 12)
    dl:AddRect(p, ImVec2(p.x + W, p.y + H), u32(P.accent, 0.5), 12, nil, 1)
    text(dl, p.x + 14, p.y + 10, u32(P.text), u8(ru("Угоны за сессию: ") .. #ugonLog.session), Fonts.bold)
    local y = p.y + 34
    if rows == 0 then
        text(dl, p.x + 14, y, u32(P.muted), u8(ru("Пока нет сданных машин")), Fonts.smallBold)
        y = y + 22
    end
    for i = #ugonLog.session, #ugonLog.session - rows + 1, -1 do
        local rec = ugonLog.session[i]
        local price = "+" .. ugonLog.money(rec.amount)
        local name = ugonLog.carName(rec.model)
        imgui.PushFont(Fonts.smallBold)
        dl:PushClipRect(ImVec2(p.x + 14, y), ImVec2(p.x + W - textWidth(price, Fonts.smallBold) - 24, y + 20), true)
        dl:AddText(ImVec2(p.x + 14, y + 2), u32(P.muted), name)
        dl:PopClipRect()
        imgui.PopFont()
        text(dl, p.x + W - textWidth(price, Fonts.smallBold) - 14, y + 2, u32(P.success), price, Fonts.smallBold)
        y = y + 22
    end
    dl:AddLine(ImVec2(p.x + 14, y + 2), ImVec2(p.x + W - 14, y + 2), u32(P.border), 1)
    local total = ugonLog.money(ugonLog.sessionTotal)
    text(dl, p.x + 14, y + 8, u32(P.text), u8(ru("Итого")), Fonts.bold)
    text(dl, p.x + W - textWidth(total, Fonts.bold) - 14, y + 8, u32(P.success), total, Fonts.bold)
    imgui.End()
    imgui.PopStyleVar(1)
    imgui.PopStyleColor(2)
end

-- Блоки статистики во вкладке "Автоугон"
function ugonLog.render(w)
    ugonLog.load()
    local nicks, seen = {}, {}
    for _, rec in ipairs(ugonLog.records) do
        if not seen[rec.nick] then seen[rec.nick] = true nicks[#nicks + 1] = rec.nick end
    end

    local today = os.date("%Y-%m-%d")
    local todaySum, allSum, todayCount = 0, 0, 0
    local days, dayList, accounts = {}, {}, {}
    for _, rec in ipairs(ugonLog.records) do
        local acc = accounts[rec.nick] or { today = 0, all = 0, count = 0 }
        accounts[rec.nick] = acc
        acc.all, acc.count = acc.all + rec.amount, acc.count + 1
        if rec.date == today then acc.today = acc.today + rec.amount end
        if not ugonLog.filter or ugonLog.filter == rec.nick then
            allSum = allSum + rec.amount
            if rec.date == today then todaySum, todayCount = todaySum + rec.amount, todayCount + 1 end
            local day = days[rec.date]
            if not day then
                day = { date = rec.date, sum = 0, count = 0 }
                days[rec.date] = day
                dayList[#dayList + 1] = day
            end
            day.sum, day.count = day.sum + rec.amount, day.count + 1
        end
    end
    table.sort(dayList, function(a, b) return a.date > b.date end)

    Ui.label(ru("Заработок с угонов"))
    local cw = (w - 16) / 3
    Ui.statCard(ru("За сессию"), ru(ugonLog.money(ugonLog.sessionTotal)), P.success, cw, 66)
    imgui.SameLine()
    Ui.statCard(ru("Сегодня: ") .. todayCount, ru(ugonLog.money(todaySum)), P.accent, cw, 66)
    imgui.SameLine()
    Ui.statCard(ru("За всё время"), ru(ugonLog.money(allSum)), P.warning, cw, 66)
    imgui.Dummy(ImVec2(10, 16))

    if #nicks > 0 then
        local items = {
            { title = ru("Все аккаунты"), kind = "button", id = "ugon_acc_all", bw = 110,
              label = ugonLog.filter and ru("Показать") or ru("Выбрано"),
              variant = ugonLog.filter and "ghost" or "accent", onClick = function() ugonLog.filter = nil end },
        }
        for i, nick in ipairs(nicks) do
            local acc = accounts[nick]
            items[#items + 1] = {
                title = nick,
                desc = ru("Сегодня: " .. ugonLog.money(acc.today) .. "  |  всего: " .. ugonLog.money(acc.all) ..
                    "  |  угонов: " .. acc.count),
                h = 54, kind = "button", id = "ugon_acc_" .. i, bw = 110,
                label = ugonLog.filter == nick and ru("Выбрано") or ru("Показать"),
                variant = ugonLog.filter == nick and "accent" or "ghost",
                onClick = function() ugonLog.filter = nick end,
            }
        end
        Ui.group(ru("Аккаунты"), items)
    end

    local dayItems = {}
    for i = 1, math.min(#dayList, 30) do
        local day = dayList[i]
        dayItems[#dayItems + 1] = { title = ru(ugonLog.dateLabel(day.date) .. "  —  " .. ugonLog.money(day.sum)),
            desc = ru("Угонов: " .. day.count), h = 54 }
    end
    if #dayItems == 0 then dayItems[1] = { title = ru("Записей пока нет") } end
    Ui.group(ru("По датам"), dayItems)

    local last = {}
    for i = #ugonLog.records, 1, -1 do
        local rec = ugonLog.records[i]
        if not ugonLog.filter or ugonLog.filter == rec.nick then
            last[#last + 1] = { title = ru(ugonLog.carName(rec.model) .. "  —  " .. ugonLog.money(rec.amount)),
                desc = ru(os.date("%d.%m %H:%M", rec.time) .. "  |  ") .. rec.nick, h = 54 }
            if #last == 10 then break end
        end
    end
    if #last > 0 then Ui.group(ru("Последние угоны"), last) end

    Ui.group(ru("Логгер"), {
        { kind = "switch", id = "ugon_panel", title = ru("Панель на экране"),
          desc = ru("Цены сданных машин и сумма за сессию"), ptr = S.ugonPanel, h = 54 },
        { kind = "combo", id = "ugon_side", title = ru("Сторона панели"), ptr = S.ugonPanelSide,
          items = ugonLog.sideItems, count = 2 },
        { kind = "switch", id = "ugon_diag", title = ru("Диагностика"),
          desc = ru("config\\SofterRadmira_ugon_diag.log"), ptr = S.ugonDiag, h = 54 },
        { title = ru("Удалить последнюю запись"), desc = ru("Текущего аккаунта, если посчиталось лишнее"), h = 54,
          kind = "button", id = "ugon_del", label = ru("Удалить"), variant = "danger", bw = 110,
          onClick = ugonLog.removeLast },
        { title = ru("Добавить вручную"), desc = ru("Команда /ugonadd сумма") },
    })
end

ugonLog.sideLabels = { u8(ru("Справа")), u8(ru("Слева")) }
ugonLog.sideItems = imgui.new["const char*"][2](ugonLog.sideLabels)

function ugonLog.command(arg)
    local n = tonumber((tostring(arg):gsub("%s", "")))
    if n and n > 0 and n <= 100000000 then
        ugonLog.add(math.floor(n))
    else
        sampAddChatMessage("{FF3844}[ugon]{FFFFFF} " .. ru("Пример: /ugonadd 45000"), -1)
    end
end

--================= Moto Catcher =================--
-- Глобальная таблица (как ugon): в основном чанке почти исчерпан лимит локальных переменных.
moto = { enabled = false, timer = 0, sent = 0 }

moto.packet1 = {215, 2, 0, 0, 0, 0, 0, 20, 0, 0, 0, 79, 110, 80, 108, 97, 121, 101, 114, 83, 104, 111, 119, 114, 111, 111, 109, 77, 101, 110, 117, 6, 0, 0, 0, 100, 1, 0, 0, 0, 100, 16, 0, 0, 0, 100, 30, 59, 0, 0}
moto.packet2 = {215, 2, 0, 0, 0, 0, 0, 20, 0, 0, 0, 79, 110, 80, 108, 97, 121, 101, 114, 83, 104, 111, 119, 114, 111, 111, 109, 77, 101, 110, 117, 6, 0, 0, 0, 100, 6, 0, 0, 0, 100, 16, 0, 0, 0, 100, 30, 59, 0, 0}

function moto.chat(str)
    sampAddChatMessage(str, -1)
end

function moto.sendPacket(data)
    local bs = raknetNewBitStream()
    for i = 1, #data do raknetBitStreamWriteInt8(bs, data[i]) end
    raknetSendBitStream(bs)
    raknetDeleteBitStream(bs)
end

function moto.set(state)
    moto.enabled = state and true or false
    moto.timer = 0
    moto.chat("{8899D0}[MotoCatcher] {FFFFFF}" .. (moto.enabled and ru("Активировано") or ru("Выключено")))
end

function moto.toggle()
    moto.set(not moto.enabled)
end

function moto.update()
    if not moto.enabled then return end
    local t = getGameTimer()
    if t - moto.timer >= math.max(0, tonumber(S.motoInterval[0]) or 100) then
        moto.timer = t
        moto.sendPacket(moto.packet1)
        moto.sendPacket(moto.packet2)
        moto.sent = moto.sent + 1
    end
end

function moto.render(w)
    Ui.group(nil, {
        { kind = "custom", h = 70, title = ru("Moto Catcher"),
          desc = moto.enabled and ru("Пакеты отправляются") or ru("Выключен"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 140, y + (h - 34) * 0.5))
            if Ui.button("moto_toggle", moto.enabled and ru("Остановить") or ru("Запустить"), 140, 34,
                moto.enabled and "danger" or "accent") then
                moto.toggle()
            end
        end },
    })

    Ui.group(ru("Настройки"), {
        { kind = "slider", id = "moto_interval", title = ru("Интервал отправки"), desc = ru("Пауза между отправками пары пакетов"),
          ptr = S.motoInterval, mn = 0, mx = 1000, fmt = "%d " .. ru("мс") },
    })

    Ui.group(ru("Статистика"), {
        { title = ru("Отправок пар пакетов"), desc = tostring(moto.sent) },
        { title = ru("Как пользоваться"), desc = ru("Включите модуль (или команда /moto) и откройте меню автосалона") },
    })
end

--================= Металлоискатель =================--
-- Глобальная таблица (как ezsim): в основном чанке почти исчерпан лимит локальных переменных.
metsearch = {
    enabled = false,
    token = 0,           -- поколение потока: старый поток сам завершается после stop/start
    digging = false,
    state = "",
    points = {},         -- углы зоны, отмечаются командой /metp
    samples = {},        -- замеры {x, y, s, t}, пишутся в момент прихода пакета
    signal = 0,          -- последнее ненулевое показание прибора
    lastSignalTime = 0,
    dug = 0,
    debug = false,
    BASE = 113.5,        -- по логу: сигнал = 113.5 - 16.6 * расстояние (м)
    PER_M = 16.6,
}

function metsearch.chat(str, force)
    if force or S.chat[0] then
        sampAddChatMessage("{FF3B3B}" .. ru("[Металлоискатель]") .. " {FFFFFF}" .. str, -1)
    end
end

function metsearch.log(str)
    if not metsearch.debug then return end
    local f = io.open(getWorkingDirectory() .. "\\metbot.txt", "a")
    if f then
        f:write(string.format("%.2f;%s\n", os.clock(), str))
        f:close()
    end
end

-- текущий сигнал с учётом устаревания: нули между тиками игнорируются
function metsearch.sig()
    if os.clock() - metsearch.lastSignalTime > S.metHold[0] then return 0 end
    return metsearch.signal
end

function metsearch.alive(tok)
    return metsearch.enabled and metsearch.token == tok
end

function metsearch.resetSignal()
    metsearch.signal, metsearch.lastSignalTime, metsearch.samples = 0, 0, {}
end

function metsearch.inZone(x, y)
    local pts = metsearch.points
    local inside = false
    local j = #pts
    for i = 1, #pts do
        local a, b = pts[i], pts[j]
        if (a.y > y) ~= (b.y > y) and x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x then
            inside = not inside
        end
        j = i
    end
    return inside
end

function metsearch.randomPoint()
    local pts = metsearch.points
    if #pts < 3 then return end
    local minX, maxX, minY, maxY = pts[1].x, pts[1].x, pts[1].y, pts[1].y
    for _, p in ipairs(pts) do
        minX, maxX = math.min(minX, p.x), math.max(maxX, p.x)
        minY, maxY = math.min(minY, p.y), math.max(maxY, p.y)
    end
    for _ = 1, 200 do
        local x = minX + math.random() * (maxX - minX)
        local y = minY + math.random() * (maxY - minY)
        if metsearch.inZone(x, y) then return x, y end
    end
end

function metsearch.addPoint()
    local x, y = getCharCoordinates(PLAYER_PED)
    table.insert(metsearch.points, { x = x, y = y })
    metsearch.chat(string.format(ru("Угол %d отмечен"), #metsearch.points), true)
end

function metsearch.clear()
    metsearch.stop(true)
    metsearch.points = {}
    metsearch.chat(ru("Зона сброшена"), true)
end

function metsearch.toggleDebug()
    metsearch.debug = not metsearch.debug
    metsearch.chat("debug: " .. tostring(metsearch.debug) .. " (metbot.txt)", true)
end

-- пакет 215: getSearchInfo('[1,N,..]'), N - показание; [0,0,..] - пустые тики
function metsearch.onPacket(id, bs)
    if id ~= 215 or not metsearch.enabled then return end
    local startOffset = raknetBitStreamGetReadOffset(bs)
    local signal
    local ok, err = pcall(function()
        raknetBitStreamResetReadPointer(bs)
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 64 then return end
        raknetBitStreamIgnoreBits(bs, 8)
        if raknetBitStreamReadInt16(bs) ~= 2 then return end
        raknetBitStreamReadInt32(bs)
        local count = raknetBitStreamReadInt8(bs)
        if count < 1 then return end
        if raknetBitStreamGetNumberOfUnreadBits(bs) < 32 then return end
        local length = raknetBitStreamReadInt32(bs)
        if length <= 0 or length > 65535 or length * 8 > raknetBitStreamGetNumberOfUnreadBits(bs) then return end
        local str = raknetBitStreamReadString(bs, length)
        if str:find("GarbageMetalSearch", 1, true) and str:find("getSearchInfo", 1, true) then
            local raw = str:match("getSearchInfo%('(.*)'%)")
            local data = raw and decodeJson(raw)
            if type(data) == "table" then signal = tonumber(data[2]) or 0 end
        end
    end)
    raknetBitStreamSetReadOffset(bs, startOffset)
    if not ok then print("[Metal detector] Packet parse failed: " .. tostring(err)) return end
    -- ноль не затирает сигнал: прибор чередует [1,N,..] и [0,0,..]
    if signal and signal > 0 then
        metsearch.signal = signal
        metsearch.lastSignalTime = os.clock()
        local x, y = getCharCoordinates(PLAYER_PED)
        local samples = metsearch.samples
        samples[#samples + 1] = { x = x, y = y, s = signal, t = os.clock() }
        if #samples > 40 then table.remove(samples, 1) end
    end
end

function metsearch.onServerMessage(color, msg)
    if not metsearch.enabled or type(msg) ~= "string" then return end
    if msg:find(ru("Вы откопали"), 1, true) then
        metsearch.dug = metsearch.dug + 1
        metsearch.digging = false
    elseif msg:find(ru("Вы ничего не нашли"), 1, true) then
        metsearch.digging = false
    end
end

function metsearch.stopWalk()
    setGameKeyState(1, 0)
    setVirtualKeyDown(18, false)
end

function metsearch.stepTo(posX, posY)
    local x, y = getCharCoordinates(PLAYER_PED)
    local angle = getHeadingFromVector2d(posX - x, posY - y)
    setCameraPositionUnfixed(0.2, math.rad(angle - 90))
    setVirtualKeyDown(18, true)
    setGameKeyState(1, -255)
end

-- обход зоны, пока нет сигнала
function metsearch.patrol(tok)
    local posX, posY = metsearch.randomPoint()
    if not posX then
        metsearch.chat(ru("Не удалось выбрать точку внутри зоны, проверьте углы"), true)
        metsearch.stop()
        return
    end
    local start = os.clock()
    while metsearch.alive(tok) and metsearch.sig() == 0 do
        local x, y = getCharCoordinates(PLAYER_PED)
        if getDistanceBetweenCoords2d(x, y, posX, posY) < 1.0 then break end
        if os.clock() - start > 30 then break end
        metsearch.stepTo(posX, posY)
        wait(0)
    end
    if metsearch.alive(tok) then metsearch.stopWalk() end
end

-- идём к точке, замеры пишутся по ходу движения (в onPacket)
function metsearch.walkTo(tok, posX, posY, allowOutside)
    local sx, sy = getCharCoordinates(PLAYER_PED)
    if not allowOutside and not metsearch.inZone(posX, posY) then
        metsearch.log(string.format("outside zone;target %.2f %.2f;at %.2f %.2f", posX, posY, sx, sy))
        return false
    end
    local start = os.clock()
    while metsearch.alive(tok) and metsearch.sig() < S.metFound[0] and os.clock() - start < 8 do
        local x, y = getCharCoordinates(PLAYER_PED)
        if getDistanceBetweenCoords2d(x, y, posX, posY) < 0.3 then break end
        metsearch.stepTo(posX, posY)
        wait(0)
    end
    if metsearch.alive(tok) then metsearch.stopWalk() end
    local ex, ey = getCharCoordinates(PLAYER_PED)
    metsearch.log(string.format("start %.2f %.2f;target %.2f %.2f;end %.2f %.2f;time %.1f;signal %d",
        sx, sy, posX, posY, ex, ey, os.clock() - start, metsearch.sig()))
    return true
end

function metsearch.bestSample()
    local best
    for _, p in ipairs(metsearch.samples) do
        if not best or p.s > best.s then best = p end
    end
    return best
end

-- точка, лучше всего совпадающая с замерами (последние замеры + лучший)
function metsearch.estimate(best)
    local samples = metsearch.samples
    local BASE, PER_M = metsearch.BASE, metsearch.PER_M
    local sqrt, max = math.sqrt, math.max
    local used = { best }
    for i = math.max(1, #samples - 14), #samples do used[#used + 1] = samples[i] end
    local R = (BASE - best.s) / PER_M + 1.0
    local resX, resY, resErr = best.x, best.y, math.huge
    for gx = best.x - R, best.x + R, 0.15 do
        for gy = best.y - R, best.y + R, 0.15 do
            local err = 0
            for _, p in ipairs(used) do
                local dx, dy = gx - p.x, gy - p.y
                local e = p.s - max(0, BASE - PER_M * sqrt(dx * dx + dy * dy))
                err = err + e * e
            end
            if err < resErr then resX, resY, resErr = gx, gy, err end
        end
    end
    return resX, resY
end

function metsearch.searchSignal(tok)
    local probes = { {2, 0}, {0, 2}, {-2, 0}, {0, -2} }
    local probe = 1
    local startT = os.clock()
    local attempt, stall, lost = 0, 0, 0
    local lastBestS = 0
    local spiralAng, spiralR = 0, 1.0

    while metsearch.alive(tok) and os.clock() - startT < S.metTime[0] do
        wait(0) -- защита от бесконечного цикла без yield
        if not metsearch.alive(tok) then return end
        attempt = attempt + 1
        if metsearch.sig() >= S.metFound[0] then return end
        local best = metsearch.bestSample()
        if not best then return end

        if metsearch.sig() == 0 then
            -- сигнал пропал: возвращаемся к лучшему замеру, а не сдаёмся
            lost = lost + 1
            if lost > 6 then break end
            metsearch.walkTo(tok, best.x, best.y, true)
            wait(200)
        else
            lost = 0
            -- застой: лучший замер давно не растёт
            if best.s > lastBestS then stall = 0; lastBestS = best.s else stall = stall + 1 end

            local x, y = getCharCoordinates(PLAYER_PED)
            local posX, posY
            if #metsearch.samples < 3 then
                local pr = probes[probe]
                probe = probe % #probes + 1
                posX, posY = best.x + pr[1], best.y + pr[2]
            elseif stall >= 5 then
                -- спираль вокруг лучшей точки с растущим радиусом
                spiralAng = spiralAng + math.rad(60)
                if spiralAng >= math.rad(360) then spiralAng = 0; spiralR = math.min(spiralR + 0.7, 4.0) end
                posX, posY = best.x + math.cos(spiralAng) * spiralR, best.y + math.sin(spiralAng) * spiralR
                if stall >= 12 then stall = 0 end
            else
                posX, posY = metsearch.estimate(best)
                if getDistanceBetweenCoords2d(x, y, posX, posY) < 0.5 then
                    local ang = math.rad(attempt * 90)
                    posX, posY = posX + math.cos(ang) * 0.7, posY + math.sin(ang) * 0.7
                end
            end
            -- у края зоны искать можно чуть за границей, место может быть рядом
            metsearch.walkTo(tok, posX, posY, true)
        end
    end
    if not metsearch.alive(tok) then return end
    metsearch.chat(ru("Не удалось найти точку, иду дальше"))
    metsearch.resetSignal()
    local posX, posY = metsearch.randomPoint()
    if posX then metsearch.walkTo(tok, posX, posY) end
end

function metsearch.dig(tok)
    metsearch.digging = true
    metsearch.stopWalk()
    metsearch.chat(ru("Место найдено, копаю"))
    setCurrentCharWeapon(PLAYER_PED, 6)
    wait(500)
    setVirtualKeyDown(67, true)
    wait(100)
    setVirtualKeyDown(67, false)
    local start = os.clock()
    while metsearch.digging and metsearch.alive(tok) and os.clock() - start < 20 do wait(100) end
    metsearch.digging = false
    metsearch.resetSignal()
    setCurrentCharWeapon(PLAYER_PED, 0)
    wait(1500)
end

function metsearch.run(tok)
    local ok, err = pcall(function()
        while metsearch.alive(tok) do
            wait(0)
            if not metsearch.alive(tok) then break end
            local s = metsearch.sig()
            if s >= S.metFound[0] then
                metsearch.state = "dig"
                metsearch.dig(tok)
            elseif s > 0 then
                metsearch.state = "search"
                metsearch.searchSignal(tok)
            else
                metsearch.state = "patrol"
                metsearch.samples = {}
                metsearch.patrol(tok)
            end
        end
    end)
    if not ok then
        print("[SofterRadmira Hub] Metal detector error: " .. tostring(err))
        if metsearch.token == tok then
            metsearch.stop(true)
            pushLog(ru("Металлоискатель: ошибка, модуль остановлен"), "muted")
            Notifications.push("danger", ru("Металлоискатель"), ru("Ошибка, модуль остановлен"))
        end
    end
end

function metsearch.start()
    if metsearch.enabled then return end
    if #metsearch.points < 3 then
        metsearch.chat(ru("Сначала отметьте минимум 3 угла зоны командой /metp"), true)
        Notifications.push("warning", ru("Металлоискатель"), ru("Отметьте минимум 3 угла зоны"))
        return
    end
    local x, y = getCharCoordinates(PLAYER_PED)
    if not metsearch.inZone(x, y) then
        metsearch.chat(ru("Вы вне отмеченной зоны"), true)
        Notifications.push("warning", ru("Металлоискатель"), ru("Вы вне отмеченной зоны"))
        return
    end
    if bot.on then stopBot(ru("Остановлено для запуска металлоискателя")) end
    if truck.enabled then stopTrucking(true) end
    if trainbot.enabled then trainbot.stop() end
    if stopOhota then stopOhota(true) end
    if svalka.stop then svalka.stop(true) end
    if ezsim then ezsim.stop(true) end
    metsearch.resetSignal()
    metsearch.digging = false
    metsearch.dug = 0
    metsearch.state = "patrol"
    metsearch.enabled = true
    metsearch.token = metsearch.token + 1
    local tok = metsearch.token
    pushLog(ru("Металлоискатель запущен"), "success")
    Notifications.push("success", ru("Металлоискатель"), ru("Поиск кладов включён"))
    metsearch.chat("{00FF00}" .. ru("Активирован"))
    lua_thread.create(function() metsearch.run(tok) end)
end

function metsearch.stop(silent)
    if not metsearch.enabled then return end
    metsearch.enabled = false
    metsearch.token = metsearch.token + 1
    metsearch.digging = false
    metsearch.state = ""
    metsearch.resetSignal()
    metsearch.stopWalk()
    if not silent then
        pushLog(ru("Металлоискатель остановлен"), "muted")
        Notifications.push("info", ru("Металлоискатель"), ru("Поиск кладов выключен"))
        metsearch.chat("{FF0000}" .. ru("Деактивирован"))
    end
end

function metsearch.toggle()
    if metsearch.enabled then metsearch.stop() else metsearch.start() end
end

function metsearch.stateName()
    if metsearch.state == "dig" then return ru("Копаю") end
    if metsearch.state == "search" then return ru("Ищу точку") end
    return ru("Обход зоны")
end

metsearch.feedbackUrl = "https://t.me/+oKIrpZ4DT-03ZTMy"

function metsearch.openFeedback()
    local ok, err = pcall(function()
        if not metsearch.shell then
            ffi.cdef[[ void* ShellExecuteA(void* hwnd, const char* op, const char* file, const char* params, const char* dir, int show); ]]
            metsearch.shell = ffi.load("shell32")
        end
        metsearch.shell.ShellExecuteA(nil, "open", metsearch.feedbackUrl, nil, nil, 1)
    end)
    if not ok then
        print("[Metal detector] Failed to open link: " .. tostring(err))
        metsearch.chat(ru("Не удалось открыть ссылку: ") .. metsearch.feedbackUrl, true)
    end
end

function metsearch.render(w)
    Ui.group(nil, {
        { kind = "custom", h = 92, draw = function(x, y, wd, h)
            local dl = imgui.GetWindowDrawList()
            dl:AddRectFilled(ImVec2(x, y), ImVec2(x + wd, y + h), u32(P.warning, 0.10), 12)
            dl:AddRectFilled(ImVec2(x + 2, y + 14), ImVec2(x + 5, y + h - 14), u32(P.warning), 1)
            text(dl, x + 18, y + 12, u32(P.warning), u8(ru("Модуль в тестировании")), Fonts.bold)
            text(dl, x + 18, y + 38, u32(P.text), u8(ru("Металлоискатель проходит тестирование, возможны ошибки и сбои.")), Fonts.smallBold)
            text(dl, x + 18, y + 60, u32(P.muted), u8(ru("Разработчик не несёт ответственности за последствия его использования.")), Fonts.smallBold)
        end },
        { kind = "button", id = "met_feedback", title = ru("Нашли баг или проблему?"),
          desc = ru("Напишите разработчику в Telegram"),
          label = ru("Написать"), variant = "accent", onClick = metsearch.openFeedback },
    })

    Ui.group(nil, {
        { kind = "custom", h = 70, title = ru("Металлоискатель"),
          desc = metsearch.enabled and metsearch.stateName() or ru("Выключен"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 132, y + (h - 34) * 0.5))
            if Ui.button("met_toggle", metsearch.enabled and ru("Остановить") or ru("Запустить"), 132, 34,
                metsearch.enabled and "danger" or "accent") then
                metsearch.toggle()
            end
        end },
    })

    Ui.group(ru("Зона поиска"), {
        { title = ru("Углов отмечено"), desc = tostring(#metsearch.points) .. ru(" (нужно минимум 3)") },
        { kind = "button", id = "met_addpoint", title = ru("Отметить угол"),
          desc = ru("Встаньте в угол зоны и нажмите (/metp)"),
          label = ru("Отметить"), variant = "accent", onClick = metsearch.addPoint },
        { kind = "button", id = "met_clear", title = ru("Сбросить зону"),
          desc = ru("Удалить все углы и остановить поиск (/metclear)"),
          label = ru("Сбросить"), variant = "danger", onClick = metsearch.clear },
    })

    Ui.group(ru("Параметры"), {
        { kind = "slider", id = "met_found", title = ru("Порог раскопки"),
          desc = ru("С какого показания прибора начинать копать"),
          ptr = S.metFound, mn = 70, mx = 110, fmt = "%d" },
        { kind = "slider", id = "met_time", title = ru("Время поиска точки"),
          desc = ru("Сколько секунд искать, прежде чем сдаться"),
          ptr = S.metTime, mn = 20, mx = 180, fmt = ru("%d с") },
        { kind = "sliderf", id = "met_hold", title = ru("Удержание сигнала"),
          desc = ru("Сколько секунд держать показание между тиками"),
          ptr = S.metHold, mn = 0.5, mx = 3.0, fmt = "%.1f", sw = 140 },
    })

    Ui.group(ru("Статистика"), {
        { title = ru("Текущий сигнал"), desc = tostring(metsearch.enabled and metsearch.sig() or 0) },
        { title = ru("Откопано"), desc = tostring(metsearch.dug) },
        { title = ru("Как пользоваться"), desc = ru("Отметьте углы /metp, встаньте в зону, запустите /met") },
    })
end

svalka.showPage = function()
    -- повторный ввод команды закрывает страницу, как в VoltSvalka
    if State.window[0] and State.tab == TAB_SVALKA then
        State.window[0] = false
    else
        State.tab = TAB_SVALKA
        State.window[0] = true
    end
end

local keyNames = { "INSERT", "F4", "HOME", "DELETE", "END" }
local keyCodes = { 0x2D, 0x73, 0x24, 0x2E, 0x23 }
local keyItems = imgui.new["const char*"][#keyNames](keyNames)

local posNames = { ru("Сверху по центру"), ru("Сверху слева"), ru("Сверху справа") }
for i, v in ipairs(posNames) do posNames[i] = u8(v) end
local posItems = imgui.new["const char*"][#posNames](posNames)

local function menuKeyCode() return keyCodes[S.menuKey[0] + 1] or 0x2D end

--================= Каталог авто (Radmir Cars + WH) =================--
-- Модуль radmir_cars, встроенный в хаб (вкладка "Каталог авто", команда /cars, F2, /whcar).
-- Внутри модуля все строки в UTF-8 (так их ожидает mimgui); в чат и команды они
-- конвертируются в CP1251 через u8:decode. Для хаба строки отдаются через ru().
-- Модуль - глобальная таблица RadmirCars (не local: в хабе почти исчерпан лимит
-- локальных переменных и upvalue для одной функции).
RadmirCars = (function()
    local M = {}

    -- Обход папок через WinAPI (библиотека lfs в клиенте отсутствует)
    pcall(ffi.cdef, [[
typedef struct { uint32_t lo; uint32_t hi; } RC_FILETIME;
typedef struct {
    uint32_t dwFileAttributes;
    RC_FILETIME ftCreationTime;
    RC_FILETIME ftLastAccessTime;
    RC_FILETIME ftLastWriteTime;
    uint32_t nFileSizeHigh;
    uint32_t nFileSizeLow;
    uint32_t dwReserved0;
    uint32_t dwReserved1;
    char cFileName[260];
    char cAlternateFileName[14];
} RC_FIND_DATA;
void* FindFirstFileA(const char* lpFileName, RC_FIND_DATA* lpFindFileData);
int FindNextFileA(void* hFindFile, RC_FIND_DATA* lpFindFileData);
int FindClose(void* hFindFile);
]])

    -- ------------------------------------------------------------------
    -- Настройки
    -- ------------------------------------------------------------------
    local COLS                = 4
    local OPEN_KEY            = 0x71   -- F2
    local TEX_CACHE_MAX       = 96
    local MAX_LOADS_PER_FRAME = 2
    local IDE_DIRS            = { 'data', 'CustomSAA2', 'multiplayer_c' }
    local IMG_EXT             = { png = true, jpg = true, jpeg = true, bmp = true, dds = true, tga = true }
    local CACHE_VERSION       = 3
    local RUNTIME_MAX_ID      = 19999
    local VEH_CHECKS = { 'isThisModelACar', 'isThisModelABike', 'isThisModelAHeli',
                         'isThisModelAPlane', 'isThisModelABoat', 'isThisModelAQuadbike' }
    local NAME_H, BADGE_H, FOOT_H = 16, 22, 96

    -- ------------------------------------------------------------------
    -- UI-помощники (только отрисовка: анимации, чипы, подсказки, спиннер)
    -- ------------------------------------------------------------------
    local ux = {
        vals = {}, dt = 0.016, last = nil,
        fade = 1, fadeT = 0, lastRender = 0,
        hid = nil, hsince = 0,
        flashId = nil, flashT = 0,
        toastUntil = 0, toastT = 0,
    }

    -- Русский ввод: GTA передаёт буквы кодами CP1251, а ImGui ждёт Unicode.
    -- Фильтр переводит каждый такой символ до того, как он попадёт в строку поиска.
    ux.ruFilter = ffi.cast('int (*)(ImGuiInputTextCallbackData*)', function(data)
        local c = data.EventChar
        if c >= 0xC0 and c <= 0xFF then
            data.EventChar = c + 0x350      -- А..я
        elseif c == 0xA8 then
            data.EventChar = 0x401          -- Ё
        elseif c == 0xB8 then
            data.EventChar = 0x451          -- ё
        end
        return 0
    end)

    function ux.searchInput(buf)
        return imgui.InputTextWithHint('##rc_search', 'Поиск по ID или названию...', buf, ffi.sizeof(buf),
            imgui.InputTextFlags.CallbackCharFilter, ux.ruFilter)
    end
    -- LuaJIT: вызов с обратным вызовом из C нельзя JIT-компилировать
    jit.off(ux.searchInput)
    pcall(jit.off, imgui.InputTextWithHint)

    -- вызывается один раз за кадр в начале M.render
    function ux.tick()
        local t = os.clock()
        ux.dt = math.min(0.05, t - (ux.last or t))
        ux.last = t
        if t - ux.lastRender > 0.4 then ux.fadeT = t end -- вкладку открыли заново
        ux.lastRender = t
        local f = math.max(0, math.min(1, (t - ux.fadeT) / 0.22))
        ux.fade = 1 - (1 - f) * (1 - f) -- ease-out
    end

    -- плавное значение 0..1 к цели target (для hover/переключателей)
    function ux.anim(key, target, speed)
        local v = ux.vals[key] or 0
        v = v + (target - v) * math.min(1, ux.dt * (speed or 14))
        if math.abs(target - v) < 0.003 then v = target end
        if v == 0 then ux.vals[key] = nil else ux.vals[key] = v end
        return v
    end

    function ux.mix(a, b, t)
        return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
    end

    -- подсказка появляется после небольшой задержки наведения
    function ux.tipReady(id, hovered)
        if not hovered then
            if ux.hid == id then ux.hid = nil end
            return false
        end
        if ux.hid ~= id then ux.hid = id; ux.hsince = os.clock() end
        return os.clock() - ux.hsince > 0.4
    end

    function ux.tip(title, sub, hint)
        local tu = imgui.TextUnformatted or imgui.Text
        imgui.BeginTooltip()
        tu(title)
        if sub and sub ~= '' then
            imgui.PushStyleColor(imgui.Col.Text, ImVec4(P.muted[1], P.muted[2], P.muted[3], 1))
            tu(sub)
            imgui.PopStyleColor()
        end
        if hint and hint ~= '' then
            imgui.PushStyleColor(imgui.Col.Text, ImVec4(P.muted[1] * 0.8, P.muted[2] * 0.8, P.muted[3] * 0.8, 1))
            tu(hint)
            imgui.PopStyleColor()
        end
        imgui.EndTooltip()
    end

    function ux.spinner(dl, cx, cy, r, col, a)
        local head = math.floor(os.clock() * 10) % 8
        for i = 0, 7 do
            local age = (head - i) % 8
            local ang = i * math.pi / 4
            dl:AddCircleFilled(ImVec2(cx + math.cos(ang) * r, cy + math.sin(ang) * r), 1.7,
                u32(col, (a or 1) * (1 - age / 9)), 8)
        end
    end

    -- чип-переключатель; возвращает (кликнули?, ширина)
    function ux.chip(id, label, on, col, x, y, h, tip)
        local dl = imgui.GetWindowDrawList()
        local w = math.floor(textWidth(label, Fonts.smallBold) + 38)
        imgui.SetCursorScreenPos(ImVec2(x, y))
        imgui.InvisibleButton('##rcchip_' .. id, ImVec2(w, h))
        local hov = imgui.IsItemHovered()
        local clicked = imgui.IsItemClicked()
        local k  = ux.anim('chip_' .. id, on and 1 or 0, 16)
        local hk = ux.anim('chiph_' .. id, hov and 1 or 0, 18)

        local a, b = ImVec2(x, y), ImVec2(x + w, y + h)
        dl:AddRectFilled(a, b, u32(ux.mix(P.cardHi, col, 0.30 * k), 0.60 + 0.25 * hk + 0.15 * k), h * 0.5)
        dl:AddRect(a, b, u32(ux.mix(P.border, col, k), 0.55 + 0.25 * hk + 0.20 * k), h * 0.5, nil, 1)

        -- индикатор слева: кольцо (выкл) -> заполненная точка (вкл)
        local cx, cy = x + 17, y + h * 0.5
        dl:AddCircle(ImVec2(cx, cy), 5.5, u32(P.dim, 0.9 * (1 - k)), 14, 1.4)
        dl:AddCircleFilled(ImVec2(cx, cy), 2 + 3.5 * k, u32(col, k), 14)

        text(dl, x + 29, y + (h - 14) * 0.5, u32(ux.mix(P.muted, P.text, k)), label, Fonts.smallBold)

        if tip and ux.tipReady('chip_' .. id, hov) then ux.tip(tip) end
        return clicked, w
    end


    -- ------------------------------------------------------------------
    -- Утилиты
    -- ------------------------------------------------------------------
    local function trim(s) return (s:gsub('^%s+', ''):gsub('%s+$', '')) end

    local function readFile(path)
        local f = io.open(path, 'rb')
        if not f then return nil end
        local data = f:read('*a')
        f:close()
        return data
    end

    local function writeFile(path, data)
        local f = io.open(path, 'wb')
        if not f then return false end
        f:write(data)
        f:close()
        return true
    end

    local function isValidUtf8(s)
        local i, n = 1, #s
        while i <= n do
            local c = s:byte(i)
            local len = (c < 0x80 and 1) or (c >= 0xC2 and c < 0xE0 and 2)
                     or (c >= 0xE0 and c < 0xF0 and 3) or (c >= 0xF0 and c < 0xF5 and 4) or 0
            if len == 0 or i + len - 1 > n then return false end
            for j = 1, len - 1 do
                local b = s:byte(i + j)
                if b < 0x80 or b > 0xBF then return false end
            end
            i = i + len
        end
        return true
    end

    -- Нижний регистр для ASCII + кириллицы в UTF-8 (string.lower зависит от локали)
    local function lowerUtf8(s)
        s = s:gsub('[A-Z]', function(c) return string.char(c:byte() + 32) end)
        s = s:gsub('\208([\144-\159])', function(c) return '\208' .. string.char(c:byte() + 32) end)
        s = s:gsub('\208([\160-\175])', function(c) return '\209' .. string.char(c:byte() - 32) end)
        s = s:gsub('\208\129', '\209\145')
        return s
    end

    local function isNull(p) return p == nil or p == ffi.NULL end

    local function scriptDir()
        return (thisScript().path:match('^(.*)[\\/][^\\/]*$')) or getWorkingDirectory()
    end

    local function configDir()
        local dir = getWorkingDirectory() .. '\\config'
        if not doesDirectoryExist(dir) then createDirectory(dir) end
        return dir
    end

    local function pngSize(path)
        local f = io.open(path, 'rb')
        if not f then return nil end
        local h = f:read(24)
        f:close()
        if not h or #h < 24 or h:sub(2, 4) ~= 'PNG' then return nil end
        local function be(s)
            local a, b, c, d = s:byte(1, 4)
            return ((a * 256 + b) * 256 + c) * 256 + d
        end
        return be(h:sub(17, 20)), be(h:sub(21, 24))
    end

    -- ------------------------------------------------------------------
    -- Состояние
    -- ------------------------------------------------------------------
    local state = {
        cars        = {},     -- {id, sys, name, lname, idstr}
        filtered    = {},
        images      = {},     -- [id] = {path, score}
        imgCount    = 0,
        webpSkipped = 0,
        busy        = false,
        status      = '',
        dbVer       = 0,
        filterVer   = -1,
        lastQuery   = nil,
        resetScroll = false,
        frame       = 0,
        toast       = '',
        toastUntil  = 0,
        wh          = {},     -- [modelId] = true: машины, подсвечиваемые в мире (WH)
        byId        = {},     -- [modelId] = car
    }

    local searchBuf = imgui.new.char[128]()
    local cfg = {
        copy     = imgui.new.bool(true),
        chat     = imgui.new.bool(true),
        spawn    = imgui.new.bool(false),
        spawnCmd = imgui.new.char[64](),
        whOn     = imgui.new.bool(true),
        whColor  = imgui.new.float[4](1, 1, 1, 1),
    }

    local texCache, texFailed, texCount = {}, {}, 0
    local loadsThisFrame = 0
    local outbox = {}
    local whLabels = {}      -- кэш названий (CP1251) для render-шрифта
    local saveAt = nil
    local inited, autoScanned = false, false
    local whFont = renderCreateFont('arial', 10, 0x4)

    -- ------------------------------------------------------------------
    -- Настройки на диске
    -- ------------------------------------------------------------------
    local function settingsPath() return configDir() .. '\\radmir_cars_settings.json' end

    local function loadSettings()
        local raw = readFile(settingsPath())
        if not raw then return end
        local ok, t = pcall(decodeJson, raw)
        if not ok or type(t) ~= 'table' then return end
        cfg.copy[0]  = t.copy  ~= false
        cfg.chat[0]  = t.chat  ~= false
        cfg.spawn[0] = t.spawn == true
        if type(t.cmd) == 'string' then ffi.copy(cfg.spawnCmd, t.cmd:sub(1, 63)) end
        cfg.whOn[0] = t.whOn ~= false
        if type(t.whColor) == 'table' then
            for i = 1, 4 do
                local v = tonumber(t.whColor[i])
                if v then cfg.whColor[i - 1] = math.max(0, math.min(1, v)) end
            end
        end
        if type(t.wh) == 'table' then
            state.wh = {}
            for _, id in ipairs(t.wh) do
                id = tonumber(id)
                if id then state.wh[id] = true end
            end
        end
    end

    local function saveSettings()
        pcall(function()
            local ids = {}
            for id in pairs(state.wh) do ids[#ids + 1] = id end
            table.sort(ids)
            writeFile(settingsPath(), encodeJson({
                copy = cfg.copy[0], chat = cfg.chat[0], spawn = cfg.spawn[0],
                cmd = ffi.string(cfg.spawnCmd),
                whOn = cfg.whOn[0],
                whColor = { cfg.whColor[0], cfg.whColor[1], cfg.whColor[2], cfg.whColor[3] },
                wh = ids,
            }))
        end)
    end

    -- отложенное сохранение (не писать файл на каждый кадр при перетаскивании цвета)
    local function markSave() saveAt = os.clock() + 1 end

    -- ------------------------------------------------------------------
    -- Обход файловой системы (вызывать только из lua_thread: внутри wait)
    -- ------------------------------------------------------------------
    local walkCounter = 0
    local function walk(dir, cb, depth)
        depth = depth or 0
        if depth > 8 then return end
        local fd = ffi.new('RC_FIND_DATA')
        local h = ffi.C.FindFirstFileA(dir .. '\\*', fd)
        if tonumber(ffi.cast('intptr_t', h)) == -1 then return end
        repeat
            local name = ffi.string(fd.cFileName)
            if name ~= '.' and name ~= '..' then
                local full = dir .. '\\' .. name
                if bit.band(fd.dwFileAttributes, 0x10) ~= 0 then
                    walk(full, cb, depth + 1)
                else
                    cb(full, name, {
                        size = fd.nFileSizeLow,
                        modification = fd.ftLastWriteTime.lo .. ':' .. fd.ftLastWriteTime.hi,
                    })
                end
                walkCounter = walkCounter + 1
                if walkCounter % 300 == 0 then wait(0) end
            end
        until ffi.C.FindNextFileA(h, fd) == 0
        ffi.C.FindClose(h)
    end

    -- ------------------------------------------------------------------
    -- Парсинг IDE / DAT
    -- ------------------------------------------------------------------
    local function parseIde(text, out)
        local inCars, added = false, 0
        for line in text:gmatch('[^\r\n]+') do
            line = trim((line:gsub('#.*$', '')))
            if line ~= '' then
                local low = line:lower()
                if low == 'cars' then
                    inCars = true
                elseif low == 'end' then
                    inCars = false
                elseif inCars then
                    local id, dff = line:match('^(%d+)%s*,%s*([^,%s]+)')
                    if id then out[tonumber(id)] = dff; added = added + 1 end
                end
            end
        end
        return added
    end

    local function collectSources()
        local files, gd = {}, getGameDirectory()
        for _, rel in ipairs(IDE_DIRS) do
            walk(gd .. '\\' .. rel, function(full, name, attr)
                local ext = name:match('%.([^.]+)$')
                ext = ext and ext:lower()
                if ext == 'ide' or (ext == 'dat' and attr.size < 2 * 1024 * 1024) then
                    files[#files + 1] = { path = full, size = attr.size, mtime = attr.modification, ext = ext }
                end
            end)
        end
        if #files == 0 then
            -- в штатных папках пусто: ищем .ide по всей папке игры (кроме cef)
            print('[radmir_cars] в ' .. table.concat(IDE_DIRS, ', ') .. ' файлов IDE нет, сканирую всю папку игры')
            walk(gd, function(full, name, attr)
                local ext = name:match('%.([^.]+)$')
                ext = ext and ext:lower()
                if ext == 'ide' and not full:lower():find('\\cef\\', 1, true) then
                    files[#files + 1] = { path = full, size = attr.size, mtime = attr.modification, ext = ext }
                end
            end)
        end
        return files
    end

    local function buildSignature(files)
        local parts = { 'v' .. CACHE_VERSION }
        for _, f in ipairs(files) do
            parts[#parts + 1] = string.format('%s|%d|%s', f.path:lower(), f.size, tostring(f.mtime or 0))
        end
        return table.concat(parts, ';')
    end

    local function parseAllSources(files)
        local out, visited, gd = {}, {}, getGameDirectory()

        local function parseIdeFile(path)
            local key = (path:lower():gsub('/', '\\'))
            if visited[key] then return end
            visited[key] = true
            local text = readFile(path)
            if text then
                local n = parseIde(text, out)
                local low = path:lower()
                if n > 0 or low:find('vehic', 1, true) or low:find('car', 1, true) then
                    print(string.format('[radmir_cars] IDE: %s | %d байт | машин: %d', path, #text, n))
                end
            end
        end

        for _, f in ipairs(files) do
            if f.ext == 'ide' then
                parseIdeFile(f.path)
            else -- .dat: ищем строки "IDE path"
                local text = readFile(f.path)
                if text then
                    for line in text:gmatch('[^\r\n]+') do
                        local p = line:match('^%s*[Ii][Dd][Ee]%s+(.-)%s*$')
                        if p and p ~= '' then
                            p = p:gsub('/', '\\')
                            if not p:find(':', 1, true) then p = gd .. '\\' .. p end
                            parseIdeFile(p)
                        end
                    end
                end
            end
            wait(0)
        end
        return out
    end

    local function cachePath() return configDir() .. '\\radmir_cars_cache.json' end

    local function loadCache(sig)
        local raw = readFile(cachePath())
        if not raw then return nil end
        local ok, t = pcall(decodeJson, raw)
        if not ok or type(t) ~= 'table' or t.sig ~= sig or type(t.cars) ~= 'table' then return nil end
        local out, gx = {}, {}
        for _, e in ipairs(t.cars) do
            if type(e) == 'table' and e[1] and e[2] then
                out[tonumber(e[1])] = tostring(e[2])
                if type(e[3]) == 'string' then gx[tonumber(e[1])] = e[3] end
            end
        end
        if not next(out) then return nil end
        return out, gx
    end

    local function saveCache(sig, base, gxt)
        local arr = {}
        for id, sys in pairs(base) do arr[#arr + 1] = { id, sys, gxt and gxt[id] or '' } end
        table.sort(arr, function(a, b) return a[1] < b[1] end)
        pcall(function() writeFile(cachePath(), encodeJson({ sig = sig, cars = arr })) end)
    end

    -- ------------------------------------------------------------------
    -- Названия
    -- ------------------------------------------------------------------
    -- Встроенный список названий (формат: "ID Название"). Внешние cars_names.json / cars_names.txt
    -- рядом со скриптом, если есть, имеют приоритет и могут дополнять/переопределять этот список.
    local EMBEDDED_NAMES = [==[
400 Porsche Cayenne
401 ИЖ 2712
402 E63s AMG W212
403 XF 105
404 Volvo 940
405 Audi RS-6 Avant
406 ЗИЛ 130 (Самосвал)
407 КАМАЗ (пожарный)
408 Зил (Мусоровоз)
409 Rolls-Royce
410 C63s AMG W205
411 Lancer EVO IX
412 Mercedes W123
413 Toyota GR GT
414 Автобус ЛиАЗ-5256
415 Lamborghini Aventador
416 Sprinter W907 A (Медицинский)
417 Ми-8 АМТ
418 Moonbeam (Автобус)
419 Opel Astra GTC
420 Ford Focus 3 (Такси)
421 Peugeout 406
422 JEEP GC
423 Развозчик мороженного
424 Mahindra retriever
425 Военный вертолет
426 Daewoo Matiz Limousine
427 Газель Автозак
428 Ford Transit Инкассация
429 MAYBACH X222
430 Полицейская лодка
431 Автобус Setra
432 Танк
433 КРАЗ (военный)
434 Hotknife Хотрод
435 Прицеп
436 KIA Rio
437 Автобус Икаруc
438 Renault Logan (Такси)
439 ВАЗ 2101
440 Yamaha гидроскутер
441 Гоночная игрушечная машинка RC Bandit
442 ГАЗ М1
443 Автовоз Packer
444 БРДМ Охотник
445 Skoda Octavia RS
446 Лодка SQUALO
447 Водный вертолет Seasparrow
448 Скутер (Пиццовоз)
449 Грузовой трамвай
450 Прицеп
451 FERRARI 488 GTB
452 Лодка SPEEDER
453 Рыбацкая лодка
454 Яхта TROPIC
455 Снегоуборщик
456 ГАЗ NEXT
457 Ferrari Purosangue Mansory
458 Audi A4 B5
459 Mercedes-Benz Vito
460 Водный самолёт
461 Honda CB 750
462 Scooter
463 Harley Chopper
464 Игрушечный самолет
465 Игрушечный вертолет
466 BMW G30
467 ВАЗ 2107
468 MotoCross
469 Вертолет Robinson R22
470 Тигр
471 Snowmobile
472 Патрульная лодка
473 Лодка DINGHY
474 Volkswagen Passat (ВАИ)
475 BMW X5
476 Советский истребитель
477 Mazda Rx-7
478 ИЖ 27151
479 Renault Logan
480 AUDI R8
481 Велосипед BMX
482 Газель
483 Автобус ПАЗ - 3205
484 Теплоход
485 ГАЗ-24 «Волга»
486 Бульдозер
487 Вертолет Robinson R44
488 Вертолет (СМИ)
489 TLC 200
490 RANGE ROVER VOGUE
491 Honda Civic
492 ВАЗ 2109
493 Лодка Amber Wave
494 Ch.SRT Hellcat
495 Ford Raptor
496 Opel Ascona
497 Полицейский вертолет
498 Автобус ЛАЗ - 695
499 GAZ 3309
500 Старая модель УАЗ Hunter
501 Игрушечный вертолет
502 Rolls Royce Wraith
503 NISSAN GT-R 35
504 Дербикар
505 Bentley Bentyaga
506 PORSCHE 911
507 BMW E34
508 Ford Raptor (Ranger F150)
509 Сноуборд
510 Велосипед BTBike
511 Длинный самолет
512 Самолет кукурузник
513 Самолет трюковый
514 KAMAZ 53212 K1
515 Peterbilt 389
516 Ford Focus 3
517 РАФ-2203 «Латвия»
518 GAZ Газель 3302
519 Частный самолет
520 Истребитель
521 ИЖ (Юпитер)
522 Ducati Desmosed.RR
523 Полицейский мотоцикл
524 МАЗ бензовоз
525 Эвакуатор
526 Ford Sierra
527 Volkswagen Golf
528 УАЗ Patriot
529 Mercedes-Benz W126
530 Погрузчик
531 МТЗ 82.1
532 Комбайн
533 Audi TTRS
534 BMW E30
535 Subaru Impreza RS SPORT
536 Volvo 240
539 Воздушная подушка
540 Mercedes E55
541 Ferrari Portofino
542 ЛуАЗ 969
543 TESLA MODEL S
544 ZIL 131 АЦ-40 (Пожарный)
545 Москвич (АЗЛК - 400)
546 ИЖ 2125 Комби
547 Audi 80
548 Военный грузовой вертолет
549 ОКА
550 ВАЗ 2170
551 BMW E39
552 Mercedes Benz Unimog (ремонт дорог)
553 Грузовой самолет
554 UAZ Patriot
555 ЗАЗ 968М
556 Бигфут (раскраска №1) Monster
557 Бигфут (раскраска №2) Monster
558 BMW M4
559 Toyota Supra
560 Subaru WRX Sti
561 ВАЗ 2115
562 Nissan Skyline GT-R 34
563 Вертолет Ми-8
564 Игрушечный танк
565 ВАЗ 2108
566 Daewoo Lanos
567 ВАЗ 2106
568 Bandito Багги
571 MB Brabus Kart
572 MB Brabus Iseki 26
573 MERCEDES G65 6X6
574 Ferrari F80
575 ГАЗ-М-20 "Победа"
576 АЗЛК-408
577 Пассажирский самолет Aeroflot
578 Урал NEXT (Военный)
579 MERCEDES G65
580 ГАЗ-13 "Чайка"
581 Suzuki Hayabusa
582 Mercedes Benz Sprinter СМИ
583 Мини-машинка «БПАН»
584 Цистерна
585 Mercedes S600
586 Harley Fat Boy
587 AUDI QUATTRO
588 Автобус ЛиАЗ
589 VW Golf GTI 2021
590 Вагон
591 Дом на колесах
592 Большой грузовой самолет
593 Винтовой самолет Cessna 172
594 Горшок
595 Лодка Cartagena Dream
596 ВАЗ 2107 (МВД)
597 Renault Logan (МВД)
598 BMW M5 G30 (МВД)
599 УАЗ 469 (МВД)
600 ИЖ 2717
601 БТР-4
602 Lexus RC-F
603 Dodge Charger 1969
604 Porsche Panamera T.
605 Lamborghini Huracan
606 Прицеп (лодка)
607 Прицеп (багаж)
608 Посадочный трап
609 Avia A31
610 Культиватор
611 Прицеп (бочка)
612 BMW M5 E60
613 NIVA Urban
614 BMW X6M E71
699 MINI John Cooper Works GP [R56]
793 AUDI Q7
794 BMW M2
795 Mercedes-Benz 4X4*2
796 Mercedes-Benz G-CLASS W464
797 FORD MUSTANG GT 5.0
798 Mercedes-Benz W221 S63
799 ГАЗ 31105 "Волга"
907 BMW X5 F15
908 BMW X5M E70
909 Hyundai Santa Fe
965 Mercedes-Maybach PULLMAN
999 LAMBORGHINI URUS
1326 Mercedes-Benz ML63 AMG W164
15065 Toyota Chaser
15066 Volkswagen Touareg
15067 BMW E38 740
15068 Toyota Mark 2
15069 Toyota Camry V50
15070 УАЗ Буханка
15071 Lexus LX570
15072 Lexus IS200
15073 BMW 740 F02
15074 Lada 2114
15075 Jeep Grand Cherokee Trackhawk
15076 Cadillac Escalade
15077 Honda Accord
15078 Lada 2110
15079 Lada 2104
15080 ВАЗ 2105
15081 Volkswagen Scirocco
15082 Mercedes-Benz 560 SEC
15083 ГАЗ 66 "ШИШИГА"
15084 Alfa Romeo 155
15085 BUGATTI CHIRON
15086 Lexus IS F
15087 Mazda 3 MPS
15088 Mazda MX-5
15089 AUDI RS7
15091 Mercedes-Benz 300 SL
15090 Nissan Silvia S15
15092 VOLVO XC90
15093 Mercedes-Benz W124 E
15094 BMW X6M F16
15095 Mercedes-Benz Actros
15096 Volvo FH16
15097 Камаз Volvo
15098 Kaмаз 54115
15099 МАЗ
15100 Scania R700
15101 ЗИЛ 130 (тягач)
15102 MAN TGS
15103 ЗИЛ 131
15104 Tesla Cybertruck
15105 BMW M1
15106 BMW Z4 M40 2019
15107 BMW M5 F90
15108 BMW X3M F97
15109 BMW I8 ROADSTER
15110 Новогодняя Tesla Cybertruck
15111 Прицеп Tesla Cybertruck
15112 Прицеп новогодней Tesla Cybertruck
15113 CHEVROLET CORVETTE ZR1
15114 Mercedes-Benz GT63S
15115 Jeep Grand Cherokee
15116 MCLAREN P1
15117 Буханка «Инкассация»
15118 Toyota Prado 2016
15119 УАЗ Хантер
15120 E63s AMG W213
15121 Lada Vesta
15122 BMW E34 525i
15123 Lada Vesta (МВД)
15124 ГАЗ 3102
15125 Mitsubishi Lancer EVO X
15126 TESLA X
15127 BMW 1000R
15128 Toyota Camry 40
15129 KTM
15130 CrossBike
15131 Subaru Impreza WRX
15132 DUCATI Diavel
15133 ИЖ-5
15134 Kawasaki Ninja H2R
15135 Quad квадроцикл
15136 Suzuki Hayabusa
15137 FENYR SUPERSPORT
15138 BMW 1000R
15139 HARLEY-DAVIDSON RSR-2
15140 Mercedes C63 Седан
15141 Mercedes Benz CLS63
15142 E63 A.W213 FL
15143 Mercedes AMG C63 S
15144 AUDI S3
15145 ВАЗ 21099
15146 Rolls Royce CULLINAN
15147 Mercedes-Benz X
15148 RANGE ROVER VELAR
15149 AUDI RS6 C5
15150 LADA 2112 купэ
15151 LADA 2112
15152 Volvo V40
15153 BMW X7
15154 Прицеп
15155 Mercedes W124 Coupe AMG
15156 Bentley Turbo R
15157 Toyota Camry V70
15158 BMW M5 F90 R
15159 Acura NSX
15160 Mercedes Benz AMG McLaren SLR
15161 BMW 850
15162 Toyota Mark 2
15163 Honda S2000
15164 BMW M8 F9
15165 BMW M4 G82
15166 Mercedes-Benz S63 AMG
15167 Mercedes-Benz S500
15168 BMW M3 E36
15169 Chevrolet Corvette C8
15170 Ferrari F40
15171 Honda Civic Type-R
15172 Lexus LFA
15173 Porsche 911 992
15174 Shelby Cobra Шелби Кобра
15175 BMW M5 F90 CS
15176 Mercedes-Benz SLS AMG
15177 HUMMER H1
15178 Mercedes-Benz SL65 AMG
15179 Bentley 1928 8 litr
15180 BMW M3 E46
15181 BMW M1 E82
15182 Ferrari LaFerrari
15183 Volkswagen Golf 5 GTI
15184 Toyota Hachiroku AE86
15185 Skoda Octavia VRS
15186 Skoda Octavia (ДПС)
15187 Ferrari 599XX
15188 BMW X6M F96
15189 Dodge RAM srt
15190 Mercedes-Benz 280sl
15191 Nissan 370Z
15192 Porsche Taycan Turbo S
15193 Урал 4320 Лесовоз
15194 GAZon Next А
15195 УАЗ 469 Разбойник
15196 Ford Focus 3 (Каршеринг)
15197 VW Golf 7 2019
15198 Kia Rio (Каршеринг)
15199 Mercedes E500 W212
15200 Panamera 970
15201 RR L322
15202 МТЗ 82.1
15203 Alfa Romeo Gulia Quadrifoglio
15204 Audi RS7 C8
15205 Austin Seven 24
15206 BMW M635CSI E24 1986
15207 BMW M5 E28
15208 Gladiator
15209 BMW M3 E92
15210 BMW M5 F10
15211 BMW M6 F13
15212 BMW Z8 E52
15213 Chevrolet Camaro 2017
15214 Chevrolet Suburban
15215 Citroёn DS 23
15216 DMC DeLorean
15217 Dodge Charger SRT HellCat
15218 Hennessey VelociRaptor 6x6
15219 Ford Mustang Shelby
15220 infinity Q50
15221 Jeep Rubicon
15222 Koenigsegg Jesko
15223 Lamborghini Aventador J
15224 Lamborghini Aventador SVJ
15225 Lamborghini Countach
15226 Land Rover Defender
15227 McLaren Senna
15228 Mercedes Benz AMG GTR
15229 Mercedes Benz CLK-GTR
15230 Porsche 918 Spyder
15231 Mercedes Benz W221 S320d
15232 Mercedes Benz Unimog U5023
15233 Napier Railton
15234 Gladiator
15235 Noble M600
15236 Pagani Huayra
15237 Porsche 911 Turbo 1975
15238 Quadra V-Tech
15239 ШЕРП
15240 Toyota Land Cruiser 100
15241 Toyota Camry (МВД-МЧС-СМП)
15242 ЗИЛ мойщик улиц
15243 Яхта
15244 Парусная Яхта
15245 Мотоблок
15246 Audi RS4 Avant
15247 Audi RS5 2018
15248 Audi Q8
15249 BMW X7 Facelit
15250 Bugatti Divo
15251 Вертолёт СМП
15252 Ferrari SF90
15253 Dodge Charger (Форсаж 7)
15254 Mazda RX-7 (Форсаж 1)
15255 Mazdaq RX-7 (Форсаж 3)
15256 MMC Lancer Evo (Форсаж 3)
15257 Nissan Skyline GTR (Форсаж 2)
15258 Toyota Supra (Форсаж 1)
15259 Ford GT
15260 Ford Transit TK
15261 Lamborghini Centenario
15262 Land-Rover Range Rover Series I
15263 McLaren 765LT
15264 Mercedes Benz C63 W204 Coupe BE
15265 Mercedes Benz GL63 X166
15266 Mercedes Benz Maybach G650 Landaulet
15267 Volga Gladiator
15268 Mercedes Benz Sprinter TK
15269 Mercedes Benz S63 AMG W223
15270 Mercedes Benz S500 W223
15271 Nissan 400 Fairlady
15272 Saab 9-3
15273 Subaru Impreza WRX
15274 Toyota 4Runner TRD Pro 2019
15275 Toyota Tundra
15276 Volkswagen Touareg NF
15277 КАМАЗ (Автодом)
15278 Mercedes Benz Sprinter (Автодом)
15279 Toyota Tundra (Кемпер)
15280 Volga Gladiator
15281 СМЗ Инвалидка
15282 Rolls-Royce Cullinan Bunker
15283 Rolls-Royce Phantom Bunker
15284 Dodge RAM TRX
15285 Helicopter
15286 Mercedes Benz GLS 63 AMG
15287 Rolls-Royce Phantom
15288 Audi Etron GT
15289 BMW X5M
15290 Tayota LC 300
15291 Helicopter
15292 Regina
15293 Ford Mustang Shelby
15294 Mercedes Benz Brabus P900 R.Halloween
15295 HotRod
15296 Daewoo Matiz
15297 Mercedes Benz Brabus P900 R
15298 Porshe 959
15299 Ferrari Monza
15600 Zaz Tavria
15601 Ferrari 512 TR
15602 Mercedes Benz CLS 53
15603 Lada Granta
15604 Волга КГБ
15605 Hummer H2
15606 Mercedes Benz GLS 63 AMG (МВД)
15607 Lada Granta (МВД)
15608 BMW X5M (МВД)
15609 Porshe 911 992 (МВД
15610 BMW 1000R (МВД)
15611 Bugatti Veyron
15612 Газель 52 (Тайга)
15613 Koenigsegg Gemera
15614 Lamborghini Countach
15615 Snow
15616 Bentley UltraTank
15617 ВАЗ 2101 Pickup
15618 International ProStar LT
15619 Kia K5
15620 Kia K5 (МВД)
15621 Газель 2401
15622 BMW M3 F80 CS
15623 Bentley Continental
15624 Ferrari Enzo
15625 Газель Next
15626 Lamborghini Sian
15627 Mercedes EQG
15628 Porsche Cayenne Turbo GT
15629 УАЗ Пикап
15630 Mercedes V Class
15631 УАЗ 452 Koncept
15632 Tayota LC300 Safari
15633 BMW M4 CSL
15634 Mercedes-Benz Puch
15635 УАЗ-452 Пикап
15636 BMW M3 G80 CS
15637 Audi RS6 C8 Avant
15638 ZAZ Project 965
15639 ZAZ-4
15640 Bentley Flying Spur
15641 Citroën Ami
15642 Lamborghini Urus Mansory Travis edition
15643 Mercedes-AMG Project One
15644 Скейтборд
15645 Mercedes-Benz CLS 63 W219
15646 Яхта Lamborghini Tecnomar
15647 GMC Hummer EV
15648 Lada 2103
15649 Chevrolet Fleetwood Bounder Breaking Bad edition (Автодом)
15650 Lamborghini Diablo
15651 BMW 3
15652 BMW 760i G70
15653 BMW M3 Touring
15654 Lada 2113
15655 Audi A4 B6 Avant
15656 Toyota Supra A90 H
15657 Мотоцикл "Призрачный гонщик"
15658 Rolls-Royce Phantom 6x6 Halloween
15659 BMW G90 Mansory
15660 Lamborghini Sterrato
15661 Buggatti Mistral
15662 Mercedes E63s AMG
15663 Lada 2102
15664 Mercedes S320 CDI
15665 Tesla Semi
15666 BMW XM
15667 BMW XM OffRoad
15668 BMW M4 G82 Camper
15669 M8 GC
15670 К3 Мусоровоз
15671 Viper ACR
15672 Camaro Yenko
15673 Ferrari 812 Superfast
15674 911 GT3
15675 Sotiladi ZEERK 001
15676 M2 G87
15677 Corvette C6
15678 GLS Maybach
15679 Maybach Vision 6
15680 Зил 131
15681 Зил 131 600
15682 911 Mansory
15683 Гидроцикл
15684 Mercedes-Benz SL 63
15685 Mercedes-Benz SL 63 Mansory
15686 Rolls Royce Spectre
15687 Lada Niva (ФСИН)
15688 Porsche Gemballa Marsien
15689 Lamborghini Revuelto
15690 Rolls-Royce Cullinan II
15691 Gaz 21 Volga Coupe V12
15692 Gaz Schoolbus Spooky
15693 Toyota LC 200 II
15694 GAZ 21 Волга
15695 Lixiang Li9
15696 BMW M5 G90
15697 BMW G99
15698 Volkswagen Passat B3
15699 IG Педальный
17400 Dodge Reaper
17401 Koenigsegg Agera RS
17402 BIKE Hearse
17403 Moskvich 2141
17404 Audi R8 Titan
17405 GAZ 24-95 Кочевник
17406 Mercedes 190E W201 EVO II
17407 Ferrari Purosangue
17408 Aston Martin Victor
17409 Lamborghini Aventador Pickup
17410 КАМАZ Тайфун
17411 ZAZ 965
17412 Nissan 180SX
17413 Ford GT40
17414 Dodge Challenger R/T
17415 Audi S8 D4
17416 Mercedes GLE63s W166
17417 Mercedes GLE63s C292
17418 Mercedes GLE63s W167
17419 Porsche 911/993 GT2
17420 KAMAZ Hooligan
17421 LADA 2106 Hooligan
17422 Mercedes Benz Sprinter W901 Автобус
17423 Паз Вектор Next
17424 BMW M6 E64 Cabrio
17425 GAZ Volgatti
17426 Porsche 911/993 RWB
17427 Lamborghini Urus FL
17428 Mercedes Benz Sprinter W901 Cargo
17429 Mercedes Benz Sprinter W907 Cargo
17430 Chevrolet Impala
17431 Mercedes-Benz GT63S AMG
17432 Ferrari SF90 XX
17433 BMW M4 GT3
17434 Lamborghini Murcielago
17435 Range Rover Autobiography L460
17436 Range Rover Autobiography L460 Бункер
17437 Viper ZB2
17438 Impala
17439 Continental GT III
17440 Bell 430
17441 Mitsubishi Lancer EVO IX W
17442 Ferrari 12 Cilindri
17443 Mercedes Brabus ROCKET G
17444 Ford GT MK II
17445 Mercedes G-EVO
17446 Cadilac Escalade V T1XX
17447 BMW M3 E46 Drift
17448 Скейт
17449 Lamborghini Fenomeno
17450 Volkswagen Multivan
17451 Volkswagen Multivan Bunker
17452 Ford Mustang GT 2024
17453 Bugatti Tourbillon
17454 Toyota Yaris GR
17455 Toyota Yaris GR Varis
17456 Xiaomi Su 7
17457 Xiaomi Su 7 Ultra
17458 Zeekr 009
17459 Zeekr 009 Mansory
17460 Audi RS6 C8 Avant GT
17461 Porsche 911 993 Kart
17462 Ваз 21099
17463 BMW X5 E53
17464 Mazda RX-8
17465 BMW 330i F30
]==]

    local function loadNamesJson()
        local out = {}
        local raw = readFile(scriptDir() .. '\\cars_names.json')
        if not raw then return out end
        raw = raw:gsub('^\239\187\191', '')
        if not isValidUtf8(raw) then raw = u8:encode(raw) end -- файл в CP1251 -> UTF-8
        local ok, t = pcall(decodeJson, raw)
        if ok and type(t) == 'table' then
            for k, v in pairs(t) do
                local id = tonumber(k)
                if id and type(v) == 'string' then out[id] = v end
            end
        end
        return out
    end

    -- cars_names.json ({"15065": "BMW M5 F90"}) и/или cars_names.txt (строки вида "15065 BMW M5 F90")
    local function loadNames()
        local out = loadNamesJson()
        local raw = readFile(scriptDir() .. '\\cars_names.txt')
        if raw then
            raw = raw:gsub('^\239\187\191', '')
            if not isValidUtf8(raw) then raw = u8:encode(raw) end
            for line in raw:gmatch('[^\r\n]+') do
                local id, nm = line:match('^%s*(%d+)%s+(.-)%s*$')
                if id and nm ~= '' then
                    local n = tonumber(id)
                    if not out[n] then out[n] = nm end
                end
            end
        end
        -- встроенный список: заполняет всё, чего нет во внешних файлах
        for line in EMBEDDED_NAMES:gmatch('[^\r\n]+') do
            local id, nm = line:match('^%s*(%d+)%s+(.-)%s*$')
            if id and nm ~= '' then
                local n = tonumber(id)
                if not out[n] then out[n] = nm end
            end
        end
        return out
    end

    local function buildCarList(base, names)
        local list = {}
        for id, sys in pairs(base) do
            local name = names[id] or sys
            list[#list + 1] = {
                id = id, sys = sys, name = name,
                lname = lowerUtf8(name .. ' ' .. sys),
                idstr = tostring(id),
            }
        end
        table.sort(list, function(a, b) return a.id < b.id end)
        return list
    end

    -- ------------------------------------------------------------------
    -- Индекс иконок
    -- ------------------------------------------------------------------
    local function buildImageIndex()
        local idx, webp = {}, 0
        local extCount, samples = {}, {}
        local gd, wd = getGameDirectory(), getWorkingDirectory()
        local roots = {
            { path = wd .. '\\resource\\car_icons', base = 3 },
            { path = gd .. '\\resource\\car_icons', base = 3 },
            { path = gd .. '\\cef',                 base = 0 },
        }
        for _, root in ipairs(roots) do
            walk(root.path, function(full, name)
                local base, ext = name:match('^(.+)%.([^.]+)$')
                if not base then return end
                ext = ext:lower()
                if IMG_EXT[ext] or ext == 'webp' then
                    extCount[ext] = (extCount[ext] or 0) + 1
                    if #samples < 12 and (ext == 'png' or ext == 'webp') then
                        samples[#samples + 1] = full:sub(#gd + 2)
                    end
                end
                if not IMG_EXT[ext] and ext ~= 'webp' then return end
                local idstr = base:match('^(%d+)$') or base:match('^[Cc][Aa][Rr][_%-]?(%d+)$')
                if not idstr then return end
                if ext == 'webp' then webp = webp + 1; return end -- D3DX не умеет WebP
                local id = tonumber(idstr)
                local rel = full:lower():sub(#root.path + 1)
                local score = root.base
                if rel:find('car', 1, true) or rel:find('veh', 1, true) or rel:find('transport', 1, true) then
                    score = score + 1
                end
                if not idx[id] or score > idx[id].score then idx[id] = { path = full, score = score } end
            end)
        end
        local parts = {}
        for e, c in pairs(extCount) do parts[#parts + 1] = e .. '=' .. c end
        print('[radmir_cars] картинки в cef/car_icons по расширениям: ' .. (next(parts) and table.concat(parts, ', ') or 'нет'))
        print('[radmir_cars] примеры путей: ' .. table.concat(samples, ' ; '))
        return idx, webp
    end

    -- ------------------------------------------------------------------
    -- Текстуры: ленивая загрузка + LRU
    -- ------------------------------------------------------------------
    local function releaseTexture(tex)
        -- Если в вашей версии mimgui есть явное освобождение - используем его,
        -- иначе просто отпускаем ссылку (текстуру заберёт GC).
        if type(imgui.ReleaseTexture) == 'function' then pcall(imgui.ReleaseTexture, tex) end
    end

    local function releaseAllTextures()
        for id, c in pairs(texCache) do releaseTexture(c.tex); texCache[id] = nil end
        texCount = 0
        texFailed = {}
        collectgarbage()
    end

    local function getTexture(id)
        local c = texCache[id]
        if c then c.used = state.frame; return c.tex, c.w, c.h end
        local info = state.images[id]
        if not info then return nil, 'missing' end
        if texFailed[id] then return nil, 'failed' end
        if loadsThisFrame >= MAX_LOADS_PER_FRAME then return nil, 'loading' end
        loadsThisFrame = loadsThisFrame + 1
        local ok, tex = pcall(imgui.CreateTextureFromFile, info.path)
        if not ok or isNull(tex) then texFailed[id] = true; return nil, 'failed' end
        local w, h = pngSize(info.path)
        texCache[id] = { tex = tex, w = w, h = h, used = state.frame }
        texCount = texCount + 1
        return tex, w, h
    end

    local function trimTextures()
        if texCount <= TEX_CACHE_MAX then return end
        local list = {}
        for id, c in pairs(texCache) do
            if c.used < state.frame - 1 then list[#list + 1] = { id = id, used = c.used } end
        end
        table.sort(list, function(a, b) return a.used < b.used end)
        local target = math.floor(TEX_CACHE_MAX * 0.75)
        for _, e in ipairs(list) do
            if texCount <= target then break end
            releaseTexture(texCache[e.id].tex)
            texCache[e.id] = nil
            texCount = texCount - 1
        end
    end

    -- ------------------------------------------------------------------
    -- Обновление базы (в отдельном потоке)
    -- ------------------------------------------------------------------
    -- Список транспорта из самой игры: IDE-файлы Radmir зашифрованы, поэтому опрашиваем
    -- движок через функции MoonLoader. Работает после входа на сервер (когда модели зарегистрированы).
    local function scanRuntimeModels(base, gxt)
        local added = 0
        for id = 400, RUNTIME_MAX_ID do
            local isVeh = false
            for _, fname in ipairs(VEH_CHECKS) do
                local fn = _G[fname]
                if fn then
                    local ok, r = pcall(fn, id)
                    if ok and r then isVeh = true; break end
                end
            end

            local key
            if isVeh or id <= 611 then
                local ok, k = pcall(getNameOfVehicleModel, id)
                if ok and type(k) == 'string' and #k > 0 and k:match('^[%w_%-%. ]+$') then key = k end
            end

            if isVeh or (id <= 611 and key) then
                if not base[id] then base[id] = key or ('model_' .. id); added = added + 1 end
                if key and getGxtText then
                    local ok, txt = pcall(getGxtText, key)
                    if ok and type(txt) == 'string' and #txt > 0 and not txt:find('ERROR', 1, true) then
                        -- GXT с кириллицей идёт в кодировке шрифта игры и читается как мусор,
                        -- поэтому берём только чистый ASCII; русские названия - из списка названий
                        if not txt:find('[\128-\255]') and not txt:find('?', 1, true) then
                            gxt[id] = txt
                        end
                    end
                end
            end
            if id % 400 == 0 then wait(0) end
        end
        return added
    end

    local function refreshDatabase(force, rt)
        if state.busy then return end
        state.busy = true
        lua_thread.create(function()
            local ok, err = xpcall(function()
                state.status = 'Поиск файлов транспорта...'
                print('[radmir_cars] папка игры: ' .. getGameDirectory())
                local files = collectSources()
                print('[radmir_cars] найдено файлов IDE/DAT: ' .. #files)
                local vp = getGameDirectory() .. '\\data\\vehicles.ide'
                local vtext = readFile(vp)
                print('[radmir_cars] data\\vehicles.ide: ' .. (vtext and (#vtext .. ' байт') or 'НЕ НАЙДЕН'))
                local sig = buildSignature(files)

                local base, gxt
                if not force then base, gxt = loadCache(sig) end
                local fromCache = base ~= nil
                gxt = gxt or {}
                if fromCache then
                    state.status = 'База загружена из кэша'
                else
                    state.status = 'Парсинг IDE (' .. #files .. ' файлов)...'
                    base = parseAllSources(files)
                end

                local spawned = false
                pcall(function() spawned = sampIsLocalPlayerSpawned() end)
                if spawned and (force or rt or not fromCache) then
                    state.status = 'Сканирование моделей транспорта в игре...'
                    local n = scanRuntimeModels(base, gxt)
                    print('[radmir_cars] из игры добавлено машин: ' .. n)
                elseif not spawned and not next(base) then
                    print('[radmir_cars] IDE пусты, ждём спавна на сервере для сканирования моделей')
                end
                if next(base) then saveCache(sig, base, gxt) end

                local names = loadNames()
                -- ID из списка названий, которых не нашлось в игре, тоже показываем
                for id in pairs(names) do
                    if not base[id] then base[id] = 'model_' .. id end
                end
                for id, g in pairs(gxt) do
                    if not names[id] then names[id] = g end
                end
                state.cars = buildCarList(base, names)
                state.byId = {}
                for _, c in ipairs(state.cars) do state.byId[c.id] = c end
                whLabels = {}
                state.dbVer = state.dbVer + 1
                print('[radmir_cars] машин в базе: ' .. #state.cars)

                state.status = 'Индексация иконок...'
                local idx, webp = buildImageIndex()
                local n = 0
                for _ in pairs(idx) do n = n + 1 end
                state.images, state.imgCount, state.webpSkipped = idx, n, webp
                releaseAllTextures()
                print('[radmir_cars] иконок найдено: ' .. n .. ', webp пропущено: ' .. webp)
                state.status = string.format('Файлов IDE: %d | машин: %d', #files, #state.cars)
            end, debug.traceback)
            if not ok then
                print('[radmir_cars] ОШИБКА: ' .. tostring(err))
                state.status = 'Ошибка (см. консоль MoonLoader)'
            end
            state.busy = false
        end)
    end

    -- ------------------------------------------------------------------
    -- Фильтр
    -- ------------------------------------------------------------------
    local function rebuildFilter(q)
        local out = {}
        if q == '' then
            out = state.cars
        else
            for _, car in ipairs(state.cars) do
                if car.idstr:find(q, 1, true) or car.lname:find(q, 1, true) then out[#out + 1] = car end
            end
        end
        state.filtered  = out
        state.lastQuery = q
        state.filterVer = state.dbVer
        state.resetScroll = true
    end

    -- ------------------------------------------------------------------
    -- Действие по клику
    -- ------------------------------------------------------------------
    local function later(fn) outbox[#outbox + 1] = fn end

    local function onCarClicked(car, idOnly)
        local label = idOnly and tostring(car.id) or (car.id .. ' - ' .. car.name)
        if cfg.copy[0] then imgui.SetClipboardText(label) end

        if cfg.chat[0] then
            later(function()
                pcall(function()
                    local msg = string.format('{FF3844}[Cars] {FFFFFF}ID: {8CC8FF}%d{FFFFFF} | %s%s',
                        car.id, car.name, cfg.copy[0] and ' {AAAAAA}(скопировано)' or '')
                    sampAddChatMessage(u8:decode(msg), -1)
                end)
            end)
        end

        if cfg.spawn[0] then
            local tpl = trim(ffi.string(cfg.spawnCmd))
            if tpl ~= '' then
                local cmd
                if tpl:find('%%d') then cmd = tpl:gsub('%%d', tostring(car.id)) else cmd = tpl .. ' ' .. car.id end
                later(function() pcall(function() sampSendChat(u8:decode(cmd)) end) end)
            end
        end

        state.toast = (idOnly and 'ID скопирован: ' or 'Выбрано: ') .. label
        state.toastUntil = os.clock() + 2.5
    end

    -- ------------------------------------------------------------------
    -- WH: линии и названия выбранных машин в мире
    -- ------------------------------------------------------------------
    local function whCount()
        local n = 0
        for _ in pairs(state.wh) do n = n + 1 end
        return n
    end

    local function toggleWh(car)
        if state.wh[car.id] then
            state.wh[car.id] = nil
            state.toast = 'WH выключен: ' .. car.name
        else
            state.wh[car.id] = true
            cfg.whOn[0] = true -- выбрали машину - подсветка сразу работает
            state.toast = 'WH включён: ' .. car.name
        end
        state.toastUntil = os.clock() + 2.5
        markSave()
    end

    local function whColorArgb()
        local function c(v) return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5) end
        local a, r, g, b = c(cfg.whColor[3]), c(cfg.whColor[0]), c(cfg.whColor[1]), c(cfg.whColor[2])
        return bit.bor(b, bit.lshift(g, 8), bit.lshift(r, 16), bit.lshift(a, 24))
    end

    local function whLabel(id)
        local l = whLabels[id]
        if not l then
            local car = state.byId[id]
            l = u8:decode(car and car.name or ('ID ' .. id)) -- UTF-8 -> CP1251 для render-шрифта
            whLabels[id] = l
        end
        return l
    end

    -- Трейсеры не пропадают: если машина за спиной или за краем экрана,
    -- линия уходит к границе экрана в её сторону, а не скрывается.
    local function renderWh()
        local sw, sh = getScreenResolution()
        local camX, camY, camZ = getActiveCameraCoordinates()
        local atX, atY, atZ = getActiveCameraPointAt()
        local fx, fy, fz = atX - camX, atY - camY, atZ - camZ
        local fl = math.sqrt(fx * fx + fy * fy + fz * fz)
        if fl < 0.0001 then return end
        fx, fy, fz = fx / fl, fy / fl, fz / fl
        -- оси камеры: вправо и вверх
        local rx, ry = fy, -fx
        local rl = math.sqrt(rx * rx + ry * ry)
        if rl < 0.0001 then rx, ry, rl = 1, 0, 1 end
        rx, ry = rx / rl, ry / rl
        local ux, uy, uz = ry * fz, -rx * fz, rx * fy - ry * fx

        local col = whColorArgb()
        local px, py, pz = getCharCoordinates(PLAYER_PED)

        -- начало линии: игрок на экране, а если он за камерой или вне кадра - низ по центру
        local ox, oy = sw * 0.5, sh - 6
        if (px - camX) * fx + (py - camY) * fy + (pz - camZ) * fz > 0.5 then
            local sx0, sy0 = convert3DCoordsToScreen(px, py, pz)
            if sx0 and sy0 and sx0 > 0 and sx0 < sw and sy0 > 0 and sy0 < sh then ox, oy = sx0, sy0 end
        end

        local myCar
        if isCharInAnyCar(PLAYER_PED) then myCar = storeCarCharIsInNoSave(PLAYER_PED) end

        local margin = 28
        local hw, hh = sw * 0.5 - margin, sh * 0.5 - margin
        for _, veh in ipairs(getAllVehicles()) do
            if veh ~= myCar and state.wh[getCarModel(veh)] then
                pcall(function()
                    local model = getCarModel(veh)
                    local x, y, z = getCarCoordinates(veh)
                    local vx, vy, vz = x - camX, y - camY, z - camZ
                    local dx, dy
                    if vx * fx + vy * fy + vz * fz > 0.3 then
                        local sx, sy = convert3DCoordsToScreen(x, y, z)
                        dx, dy = sx - sw * 0.5, sy - sh * 0.5
                    else
                        -- за камерой: направление берём из осей камеры
                        dx = vx * rx + vy * ry
                        dy = -(vx * ux + vy * uy + vz * uz)
                        if math.abs(dx) + math.abs(dy) < 0.001 then dy = 1 end
                        local n = math.max(math.abs(dx), math.abs(dy))
                        dx, dy = dx / n * 100000, dy / n * 100000
                    end
                    local k = math.max(math.abs(dx) / hw, math.abs(dy) / hh)
                    local edge = k > 1
                    if edge then dx, dy = dx / k, dy / k end
                    local ex, ey = sw * 0.5 + dx, sh * 0.5 + dy

                    renderDrawLine(ox, oy, ex, ey, 2, col)
                    if edge then pcall(renderDrawPolygon, ex, ey, 5, 12, 0, col) end

                    local dist = math.floor(math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2))
                    local label = whLabel(model) .. ' ' .. dist .. 'm'
                    local lw = renderGetFontDrawTextLength(whFont, label)
                    local lx = math.max(4, math.min(sw - lw - 4, ex - lw / 2))
                    local ly = math.max(4, math.min(sh - 20, edge and ey - 18 or ey))
                    renderFontDrawText(whFont, label, lx, ly, col)
                end)
            end
        end
    end

    -- ------------------------------------------------------------------
    -- Карточка
    -- ------------------------------------------------------------------
    local function drawCard(car, cardW, cardH, imgH, pad)
        local dl = imgui.GetWindowDrawList()
        local pressed = imgui.InvisibleButton('##rc_card' .. car.id, ImVec2(cardW, cardH))
        local hovered = imgui.IsItemHovered()
        local rclick  = hovered and imgui.IsMouseClicked(1)
        local p1, p2  = imgui.GetItemRectMin(), imgui.GetItemRectMax()
        local fa      = ux.fade
        local whOn    = state.wh[car.id]
        local fnt     = Fonts.smallBold

        -- геометрия
        local b1 = ImVec2(p1.x + pad, p1.y + pad)
        local b2 = ImVec2(p2.x - pad, p1.y + pad + imgH)
        local ty = b2.y + 6
        local by = ty + NAME_H + 4
        local whW = 46
        local idLabel = 'ID ' .. car.idstr
        if textWidth(idLabel, fnt) + 12 + whW + 4 > (p2.x - p1.x) - pad * 2 then idLabel = car.idstr end
        local idW = textWidth(idLabel, fnt) + 12
        local wmin = ImVec2(p2.x - pad - whW, by)
        local wmax = ImVec2(p2.x - pad, by + BADGE_H)
        local whHover = hovered and imgui.IsMouseHoveringRect(wmin, wmax)

        local hk = ux.anim('c' .. car.id, hovered and 1 or 0, 14)
        local wk = ux.anim('w' .. car.id, whHover and 1 or 0, 18)

        -- фон и рамка карточки
        local bg = ux.mix(P.card, P.cardHi, hk)
        dl:AddRectFilled(p1, p2, u32(bg, fa), 10)
        if whOn then dl:AddRectFilled(p1, p2, u32(P.success, 0.06 * fa), 10) end
        if whOn then
            dl:AddRect(p1, p2, u32(P.success, (0.55 + 0.35 * hk) * fa), 10, nil, 1.2)
        else
            dl:AddRect(p1, p2, u32(ux.mix(P.border, P.accent, hk), (0.6 + 0.35 * hk) * fa), 10, nil, 1)
        end

        -- превью
        dl:AddRectFilled(b1, b2, u32(P.bg, fa), 8)
        local tex, tw, th = getTexture(car.id)
        if tex then
            local aw, ah = b2.x - b1.x, b2.y - b1.y
            local dw, dh = aw, ah
            if tw and th and tw > 0 and th > 0 then
                local sc = math.min(aw / tw, ah / th)
                dw, dh = tw * sc, th * sc
            end
            local z = 1 + 0.06 * hk -- лёгкий zoom при наведении
            dw, dh = dw * z, dh * z
            local x1 = b1.x + (aw - dw) / 2
            local y1 = b1.y + (ah - dh) / 2
            local tint = math.floor(255 * fa + 0.5) * 16777216 + 16777215
            dl:PushClipRect(b1, b2, true)
            dl:AddImage(tex, ImVec2(x1, y1), ImVec2(x1 + dw, y1 + dh), ImVec2(0, 0), ImVec2(1, 1), tint)
            dl:PopClipRect()
        else
            local cx, cy = (b1.x + b2.x) / 2, (b1.y + b2.y) / 2
            drawNavIcon(dl, 15, cx, cy - 20, { 0.32, 0.29, 0.30 })
            local ts = textWidth(car.idstr, Fonts.heading)
            text(dl, cx - ts / 2, cy - 8, u32(P.text, fa), car.idstr, Fonts.heading)
            local loading = (th == 'loading')
            local label = loading and 'LOADING...' or 'NO IMAGE'
            local la = loading and (0.55 + 0.35 * math.sin(os.clock() * 5)) or 1
            local lw = textWidth(label, fnt)
            text(dl, cx - lw / 2, cy + 14, u32(P.dim, la * fa), label, fnt)
        end

        -- название (с плавным затуханием, если не влезло)
        local nx1, nx2 = p1.x + pad, p2.x - pad
        dl:PushClipRect(ImVec2(nx1, ty), ImVec2(nx2, ty + NAME_H + 2), true)
        text(dl, nx1, ty, u32(P.text, fa), car.name, fnt)
        dl:PopClipRect()
        if textWidth(car.name, fnt) > nx2 - nx1 then
            local c0, c1 = u32(bg, 0), u32(bg, fa)
            dl:AddRectFilledMultiColor(ImVec2(nx2 - 22, ty), ImVec2(nx2, ty + NAME_H + 2), c0, c1, c1, c0)
        end

        -- ID слева
        dl:AddRectFilled(ImVec2(nx1, by), ImVec2(nx1 + idW, by + BADGE_H), u32(P.accent, 0.20 * fa), 7)
        text(dl, nx1 + 6, by + 4, u32(P.text, fa), idLabel, fnt)

        -- кнопка WH справа
        if whOn then
            dl:AddRectFilled(wmin, wmax, u32(P.success, (0.85 + 0.15 * wk) * fa), 7)
        else
            dl:AddRectFilled(wmin, wmax, u32(ux.mix(P.cardHi, P.border, wk), (0.55 + 0.45 * wk) * fa), 7)
            dl:AddRect(wmin, wmax, u32(ux.mix(P.border, P.text, wk), 0.8 * fa), 7, nil, 1)
        end
        local icx, icy = wmin.x + 11, wmin.y + BADGE_H * 0.5
        if whOn then
            local dk = u32({ 0.02, 0.08, 0.04 }, fa)
            dl:AddLine(ImVec2(icx - 3.5, icy), ImVec2(icx - 1, icy + 3), dk, 1.8)
            dl:AddLine(ImVec2(icx - 1, icy + 3), ImVec2(icx + 3.5, icy - 3), dk, 1.8)
        else
            dl:AddCircle(ImVec2(icx, icy), 3.5, u32(ux.mix(P.muted, P.text, wk), fa), 12, 1.4)
        end
        local wcol = whOn and u32({ 0.02, 0.08, 0.04 }, fa) or u32(ux.mix(P.muted, P.text, wk), fa)
        text(dl, wmin.x + 20, wmin.y + 4, wcol, 'WH', fnt)

        -- короткая вспышка после выбора
        if ux.flashId == car.id then
            local k = 1 - (os.clock() - ux.flashT) / 0.3
            if k > 0 then
                dl:AddRectFilled(p1, p2, u32({ 1, 1, 1 }, 0.10 * k * fa), 10)
            else
                ux.flashId = nil
            end
        end

        -- подсказка
        if ux.tipReady(car.id, hovered) then
            if whHover then
                ux.tip(whOn and 'Убрать подсветку в мире' or 'Подсветить эту машину в мире (WH)')
            else
                ux.tip(car.name, 'ID ' .. car.idstr .. ' | ' .. car.sys, 'ЛКМ - выбрать   ПКМ - скопировать только ID')
            end
        end

        if pressed then
            if whHover then
                toggleWh(car)
            else
                ux.flashId, ux.flashT = car.id, os.clock()
                onCarClicked(car, false)
            end
        elseif rclick and not whHover then
            ux.flashId, ux.flashT = car.id, os.clock()
            onCarClicked(car, true)
        end
    end

    -- ------------------------------------------------------------------
    -- Сетка (виртуализация вручную: рисуем только видимые ряды)
    -- ------------------------------------------------------------------
    local function drawGrid(w, gridH)
        local style = imgui.GetStyle()
        imgui.BeginChild('##rc_grid', ImVec2(w, gridH), false)
        if state.resetScroll then imgui.SetScrollY(0); state.resetScroll = false end

        local dl = imgui.GetWindowDrawList()
        local filtered, shown = state.filtered, #state.filtered
        local gap  = 8
        local gridW = imgui.GetWindowWidth() - style.ScrollbarSize - 2
        local cardW = math.floor((gridW - gap * (COLS - 1)) / COLS)
        local pad   = 8
        local imgH  = math.floor((cardW - pad * 2) * 0.62)
        local cardH = pad + imgH + 6 + NAME_H + 4 + BADGE_H + pad
        local rowH  = cardH + gap
        local rows  = math.ceil(shown / COLS)

        if shown == 0 then
            -- пустое состояние: загрузка / база пуста / ничего не найдено
            local p = imgui.GetCursorScreenPos()
            local cx = p.x + gridW / 2
            local top = p.y + math.max(8, (gridH - 170) / 2)
            local f = ux.fade
            dl:AddRectFilled(ImVec2(cx - 28, top), ImVec2(cx + 28, top + 56), u32(P.accent, 0.16 * f), 14)
            dl:AddRect(ImVec2(cx - 28, top), ImVec2(cx + 28, top + 56), u32(P.accent, 0.6 * f), 14, nil, 1.2)
            local title, l1, l2
            if state.busy then
                ux.spinner(dl, cx, top + 28, 12, P.accent)
                title, l1 = 'Загрузка базы...', state.status
            else
                drawNavIcon(dl, 15, cx, top + 28, { 1.0, 0.45, 0.48 })
                if #state.cars == 0 then
                    title = 'База машин пуста'
                    l1 = 'Зайдите на сервер - после спавна список соберётся сам,'
                    l2 = 'или нажмите "Обновить базу" вверху.'
                else
                    title = 'Ничего не найдено'
                    l1 = 'Проверьте ID или название машины.'
                end
            end
            text(dl, cx - textWidth(title, Fonts.heading) / 2, top + 68, u32(P.text, f), title, Fonts.heading)
            text(dl, cx - textWidth(l1, Fonts.smallBold) / 2, top + 98, u32(P.muted, f), l1, Fonts.smallBold)
            if l2 then
                text(dl, cx - textWidth(l2, Fonts.smallBold) / 2, top + 118, u32(P.muted, f), l2, Fonts.smallBold)
            end
            imgui.Dummy(ImVec2(1, 1))
        else
            local scrollY = imgui.GetScrollY()
            local viewH   = imgui.GetWindowHeight()
            local first   = math.max(0, math.floor(scrollY / rowH))
            local last    = math.min(rows - 1, math.floor((scrollY + viewH) / rowH))
            for row = first, last do
                local y = row * rowH
                for col = 0, COLS - 1 do
                    local car = filtered[row * COLS + col + 1]
                    if not car then break end
                    imgui.SetCursorPos(ImVec2(col * (cardW + gap), y))
                    drawCard(car, cardW, cardH, imgH, pad)
                end
            end
            imgui.SetCursorPos(ImVec2(0, rows * rowH))
            imgui.Dummy(ImVec2(1, 1))
        end
        imgui.EndChild()
        trimTextures()
    end

    -- ------------------------------------------------------------------
    -- Вкладка хаба
    -- ------------------------------------------------------------------
    function M.render(w)
        state.frame = state.frame + 1
        loadsThisFrame = 0
        ux.tick()
        local dl  = imgui.GetWindowDrawList()
        local fnt = Fonts.smallBold

        -- верхняя панель: поиск + очистка + обновление базы
        local clrW, btnW, gp = 36, 140, 6
        imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, ImVec2(40, 9))
        imgui.PushStyleVarFloat(imgui.StyleVar.FrameRounding, 9)
        imgui.PushItemWidth(w - btnW - clrW - gp * 2)
        ux.searchInput(searchBuf)
        imgui.PopItemWidth()
        imgui.PopStyleVar(2)
        local focused = imgui.IsItemActive()
        local imin, imax = imgui.GetItemRectMin(), imgui.GetItemRectMax()
        local hh = imax.y - imin.y

        -- подсветка рамки при фокусе + лупа
        local fk = ux.anim('search_focus', focused and 1 or 0, 14)
        if fk > 0 then
            dl:AddRect(ImVec2(imin.x - 1, imin.y - 1), ImVec2(imax.x + 1, imax.y + 1),
                u32(P.accent, 0.7 * fk), 9, nil, 1.5)
        end
        local lc = u32(ux.mix(P.muted, P.text, fk))
        local mx, my = imin.x + 20, imin.y + hh / 2
        dl:AddCircle(ImVec2(mx - 1.5, my - 1.5), 5.5, lc, 14, 1.6)
        dl:AddLine(ImVec2(mx + 2.5, my + 2.5), ImVec2(mx + 7, my + 7), lc, 1.8)

        -- кнопка "очистить поиск"
        imgui.SameLine(0, gp)
        local has = searchBuf[0] ~= 0
        local cp = imgui.GetCursorScreenPos()
        imgui.InvisibleButton('##rc_clear', ImVec2(clrW, hh))
        local chov = has and imgui.IsItemHovered()
        if has and imgui.IsItemClicked() then ffi.fill(searchBuf, ffi.sizeof(searchBuf), 0) end
        local ck = ux.anim('clear_hover', chov and 1 or 0, 18)
        dl:AddRectFilled(cp, ImVec2(cp.x + clrW, cp.y + hh), u32(P.cardHi, has and (0.55 + 0.40 * ck) or 0.30), 9)
        dl:AddRect(cp, ImVec2(cp.x + clrW, cp.y + hh), u32(P.border, has and (0.55 + 0.30 * ck) or 0.30), 9, nil, 1)
        local xc = u32(ux.mix(has and P.muted or P.dim, P.text, ck), has and 1 or 0.6)
        local ccx, ccy = cp.x + clrW / 2, cp.y + hh / 2
        dl:AddLine(ImVec2(ccx - 4, ccy - 4), ImVec2(ccx + 4, ccy + 4), xc, 1.8)
        dl:AddLine(ImVec2(ccx + 4, ccy - 4), ImVec2(ccx - 4, ccy + 4), xc, 1.8)
        if has and ux.tipReady('rc_clear', chov) then ux.tip('Очистить поиск') end

        -- кнопка обновления базы
        imgui.SameLine(0, gp)
        local rp = imgui.GetCursorScreenPos()
        if Ui.button('rc_refresh', ru(state.busy and 'Обновление' or 'Обновить базу'), btnW, hh, nil, state.busy)
            and not state.busy then
            refreshDatabase(true)
        end
        if state.busy then ux.spinner(dl, rp.x + 16, rp.y + hh / 2, 5.5, P.warning) end

        local q = lowerUtf8(trim(ffi.string(searchBuf)))
        if q ~= state.lastQuery or state.filterVer ~= state.dbVer then
            local dbChanged = state.filterVer ~= state.dbVer
            rebuildFilter(q)
            ux.fadeT = os.clock() - (dbChanged and 0 or 0.12) -- при вводе анимация мягче
        end

        imgui.Dummy(ImVec2(1, 8))

        -- строка состояния: счётчик слева, статус/уведомление справа
        local ip = imgui.GetCursorScreenPos()
        text(dl, ip.x + 2, ip.y + 4, u32(P.muted),
            string.format('Показано: %d из %d', #state.filtered, #state.cars), fnt)

        local t = os.clock()
        local rtext, rcol, rmode
        if t < state.toastUntil then
            rtext, rcol, rmode = state.toast, P.success, 'toast'
        elseif state.busy then
            rtext, rcol, rmode = state.status, P.warning, 'busy'
        else
            rtext, rcol, rmode = string.format('Иконок: %d | webp пропущено: %d | в VRAM: %d',
                state.imgCount, state.webpSkipped, texCount), P.dim, 'idle'
        end
        if rmode == 'idle' then
            text(dl, ip.x + w - textWidth(rtext, fnt) - 2, ip.y + 4, u32(rcol), rtext, fnt)
        else
            if state.toastUntil ~= ux.toastUntil then ux.toastUntil = state.toastUntil; ux.toastT = t end
            local a = 1
            if rmode == 'toast' then
                a = math.max(0, math.min(1, (t - ux.toastT) / 0.18, (state.toastUntil - t) / 0.35))
            end
            local pw = math.min(w - 170, textWidth(rtext, fnt) + 34)
            local px = ip.x + w - pw
            dl:AddRectFilled(ImVec2(px, ip.y), ImVec2(px + pw, ip.y + 22), u32(rcol, 0.14 * a), 11)
            dl:AddRect(ImVec2(px, ip.y), ImVec2(px + pw, ip.y + 22), u32(rcol, 0.45 * a), 11, nil, 1)
            if rmode == 'busy' then
                ux.spinner(dl, px + 12, ip.y + 11, 4, rcol, a)
            else
                dl:AddCircleFilled(ImVec2(px + 12, ip.y + 11), 3.2, u32(rcol, a), 10)
            end
            dl:PushClipRect(ImVec2(px + 22, ip.y), ImVec2(px + pw - 6, ip.y + 22), true)
            text(dl, px + 22, ip.y + 4, u32(rcol, a), rtext, fnt)
            dl:PopClipRect()
        end

        -- бегущая полоска, пока идёт обновление базы
        if state.busy then
            local ly = ip.y + 24
            dl:AddRectFilled(ImVec2(ip.x, ly), ImVec2(ip.x + w, ly + 2), u32(P.border, 0.5), 1)
            local seg = w * 0.28
            local sx = ip.x - seg + (w + seg) * ((t * 0.9) % 1)
            local x1, x2 = math.max(ip.x, sx), math.min(ip.x + w, sx + seg)
            if x2 > x1 then dl:AddRectFilled(ImVec2(x1, ly), ImVec2(x2, ly + 2), u32(P.warning, 0.9), 1) end
        end
        imgui.Dummy(ImVec2(w, 28))

        -- сетка
        local gridH = math.max(120, imgui.GetContentRegionAvail().y - FOOT_H - 18)
        drawGrid(w, gridH)
        imgui.Dummy(ImVec2(1, 8))

        -- нижняя панель: две понятные строки с подписями
        local fp = imgui.GetCursorScreenPos()
        dl:AddRectFilled(fp, ImVec2(fp.x + w, fp.y + FOOT_H), u32(P.card), 12)
        dl:AddRect(fp, ImVec2(fp.x + w, fp.y + FOOT_H), u32(P.border, 0.7), 12, nil, 1)

        local rowH, capW = 32, 100
        local y1, y2 = fp.y + 12, fp.y + 12 + 32 + 8
        dl:AddLine(ImVec2(fp.x + 16, y1 + rowH + 4), ImVec2(fp.x + w - 16, y1 + rowH + 4), u32(P.border, 0.45), 1)
        local x0 = fp.x + 16 + capW

        -- строка 1: что происходит при клике по машине
        text(dl, fp.x + 16, y1 + 9, u32(P.muted), 'При клике:', fnt)
        local x = x0
        local cl, cw = ux.chip('copy', 'В буфер', cfg.copy[0], P.accent, x, y1, rowH,
            'Копировать "ID - название" в буфер обмена')
        if cl then cfg.copy[0] = not cfg.copy[0]; markSave() end
        x = x + cw + 6
        cl, cw = ux.chip('chat', 'В чат', cfg.chat[0], P.accent, x, y1, rowH,
            'Писать выбранную машину в чат')
        if cl then cfg.chat[0] = not cfg.chat[0]; markSave() end
        x = x + cw + 6
        cl, cw = ux.chip('spawn', 'Команда', cfg.spawn[0], P.accent, x, y1, rowH,
            'Отправлять команду при выборе машины. %d в команде заменится на ID')
        if cl then cfg.spawn[0] = not cfg.spawn[0]; markSave() end
        x = x + cw + 10
        local rest = fp.x + w - 16 - x
        if cfg.spawn[0] then
            imgui.SetCursorScreenPos(ImVec2(x, y1 + 2))
            imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, ImVec2(10, 6))
            imgui.PushStyleVarFloat(imgui.StyleVar.FrameRounding, 8)
            imgui.PushItemWidth(math.max(60, rest))
            if imgui.InputTextWithHint('##rc_cmd', '/команда %d', cfg.spawnCmd, ffi.sizeof(cfg.spawnCmd)) then
                markSave()
            end
            imgui.PopItemWidth()
            imgui.PopStyleVar(2)
        else
            dl:PushClipRect(ImVec2(x, y1), ImVec2(x + math.max(0, rest), y1 + rowH), true)
            text(dl, x, y1 + 9, u32(P.dim), 'ЛКМ - выбрать | ПКМ - только ID', fnt)
            dl:PopClipRect()
        end

        -- строка 2: WH (подсветка машин в мире)
        text(dl, fp.x + 16, y2 + 9, u32(P.muted), 'Подсветка WH:', fnt)
        x = x0
        cl, cw = ux.chip('wh', 'Включена', cfg.whOn[0], P.success, x, y2, rowH,
            'Линии и названия выбранных машин прямо в игровом мире')
        if cl then cfg.whOn[0] = not cfg.whOn[0]; markSave() end
        x = x + cw + 8
        imgui.SetCursorScreenPos(ImVec2(x, y2 + 6))
        imgui.PushStyleVarFloat(imgui.StyleVar.FrameRounding, 6)
        if imgui.ColorEdit4('##rc_whcolor', cfg.whColor, imgui.ColorEditFlags.NoInputs) then markSave() end
        imgui.PopStyleVar()
        x = x + imgui.GetItemRectSize().x + 12

        local n = whCount()
        local rw = 140
        local info = (n > 0) and ('Выбрано машин: ' .. n) or 'Нажмите WH на карточке'
        dl:PushClipRect(ImVec2(x, y2), ImVec2(fp.x + w - 16 - rw - 8, y2 + rowH), true)
        text(dl, x, y2 + 9, u32(n > 0 and P.muted or P.dim), info, fnt)
        dl:PopClipRect()

        imgui.SetCursorScreenPos(ImVec2(fp.x + w - 16 - rw, y2 + 1))
        if Ui.button('rc_whclear', ru('Сбросить WH (' .. n .. ')'), rw, 30, nil, n == 0) then
            state.wh = {}
            markSave()
        end

        imgui.SetCursorScreenPos(ImVec2(fp.x, fp.y + FOOT_H))
        imgui.Dummy(ImVec2(w, 4))
    end

    -- ------------------------------------------------------------------
    -- Интерфейс для хаба
    -- ------------------------------------------------------------------
    function M.nameOf(model) -- UTF-8 или nil
        for _, car in ipairs(state.cars) do
            if car.id == model then return car.name end
        end
    end

    function M.whActive() return cfg.whOn[0] and next(state.wh) ~= nil end

    function M.setWh(v)
        cfg.whOn[0] = v and true or false
        if v and whCount() == 0 then
            state.toast = 'Выберите машины: значок WH на карточке'
            state.toastUntil = os.clock() + 3
        end
        markSave()
    end

    function M.toggleMaster() M.setWh(not M.whActive()) end

    function M.statusText() -- CP1251 для Ui.moduleCard
        local n = whCount()
        if M.whActive() then return ru('WH: выбрано машин ' .. n) end
        if n > 0 then return ru('WH выключен, выбрано: ' .. n) end
        return ru('Выберите машины для WH')
    end

    function M.infoText() -- CP1251 для боковой панели
        local n = whCount()
        if M.whActive() then return ru('WH: машин ' .. n) end
        return ru('Каталог: ' .. #state.cars .. ' машин')
    end

    function M.open()
        if State.window[0] and State.tab == TAB_CARS then
            State.window[0] = false
        else
            State.tab = TAB_CARS
            State.window[0] = true
        end
    end

    function M.init()
        if inited then return end
        inited = true
        loadSettings()
        sampRegisterChatCommand('cars', M.open)
        sampRegisterChatCommand('whcar', function()
            cfg.whOn[0] = not cfg.whOn[0]
            markSave()
            sampAddChatMessage(u8:decode('{FF3844}[Cars] {FFFFFF}WH: ' .. (cfg.whOn[0] and 'включён' or 'выключен')), -1)
        end)
        refreshDatabase(false)
    end

    -- вызывается каждый кадр из main() хаба
    function M.update()
        if not inited then return end

        if cfg.whOn[0] and next(state.wh) then pcall(renderWh) end

        -- после спавна один раз опрашиваем модели игры
        if not autoScanned and not state.busy then
            local spawned = false
            pcall(function() spawned = sampIsLocalPlayerSpawned() end)
            if spawned then
                autoScanned = true
                refreshDatabase(false, true)
            end
        end

        if wasKeyPressed(OPEN_KEY) and not sampIsChatInputActive() and not sampIsDialogActive()
            and not isPauseMenuActive() then
            M.open()
        end

        -- окно скрыто или открыта другая вкладка: освобождаем VRAM
        if texCount > 0 and not (State.window[0] and State.tab == TAB_CARS) then
            releaseAllTextures()
        end

        if saveAt and os.clock() >= saveAt then
            saveAt = nil
            saveSettings()
        end

        while #outbox > 0 do
            local fn = table.remove(outbox, 1)
            pcall(fn)
        end
    end

    function M.shutdown()
        if inited then saveSettings() end
        releaseAllTextures()
    end

    return M
end)()

local function runningModule()
    if bot.on then return "fish" elseif truck.enabled then return "truck" elseif trainbot.enabled then return "train" elseif Ohota.enabled then return "hunt" elseif svalka.active[0] then return "svalka" elseif caseCatcher.enabled[0] then return "case" elseif shkola.enabled[0] then return "school" elseif ezsim.enabled then return "sim" elseif metsearch.enabled then return "met" elseif ugon.armed then return "ugon" elseif moto.enabled then return "moto" elseif RadmirCars.whActive() then return "cars" end
    return nil
end

local function currentModule()
    if State.tab == TAB_TRUCK then return "truck" end
    if State.tab == TAB_TRAIN then return "train" end
    if State.tab == TAB_OHOTA then return "hunt" end
    if State.tab == TAB_SVALKA then return "svalka" end
    if State.tab == TAB_CASE then return "case" end
    if State.tab == TAB_SCHOOL then return "school" end
    if State.tab == TAB_SIM then return "sim" end
    if State.tab == TAB_MET then return "met" end
    if State.tab == TAB_CARS then return "cars" end
    if State.tab == TAB_UGON then return "ugon" end
    if State.tab == TAB_MOTO then return "moto" end
    return "fish"
end

local MODULE_NAMES = {
    fish = "\208\251\225\224\235\234\224",
    truck = "\196\224\235\252\237\238\225\238\233\249\232\234",
    train = "\207\238\229\231\228",
    hunt = "\206\245\238\242\224",
    svalka = ru("Свалка"),
    case = ru("Кейсы"),
    school = ru("Школа"),
    sim = ru("SIM-карта"),
    met = ru("Металлоискатель"),
    cars = ru("Каталог авто"),
    ugon = ru("Автоугон"),
    moto = ru("Moto Catcher"),
}

local function resetSettings()
    S.opacity[0] = DEFAULTS.Opacity
    S.accent[0], S.accent[1], S.accent[2] = DEFAULTS.AccentR, DEFAULTS.AccentG, DEFAULTS.AccentB
    S.hookMin[0], S.hookMax[0], S.hookDelay[0] = DEFAULTS.HookMin, DEFAULTS.HookMax, DEFAULTS.HookDelay
    S.t1[0], S.t2[0], S.t3[0] = DEFAULTS.Timeout1, DEFAULTS.Timeout2, DEFAULTS.Timeout3
    S.watchdog[0] = DEFAULTS.Watchdog
    S.pressEnter[0], S.enterDelay[0] = DEFAULTS.PressEnter, DEFAULTS.EnterDelay
    S.closeEsc[0], S.escDelay[0] = DEFAULTS.CloseEsc, DEFAULTS.EscDelay
    S.autoRestart[0] = DEFAULTS.AutoRestart
    S.stopAfter[0] = DEFAULTS.StopAfter
    S.chat[0], S.notifs[0] = DEFAULTS.ChatMsgs, DEFAULTS.Notifs
    S.hud[0], S.hudPos[0] = DEFAULTS.Hud, DEFAULTS.HudPos
    S.menuKey[0] = DEFAULTS.MenuKey
    S.truckMax[0] = DEFAULTS.TruckMax
    ffi.copy(S.truckPrice, tostring(DEFAULTS.TruckMinPrice))
    S.truckType[0] = DEFAULTS.TruckType
    S.truckDebug[0] = DEFAULTS.TruckDebug
    S.autoUpdate[0] = DEFAULTS.AutoUpdate
    S.telegramEnabled[0] = DEFAULTS.TelegramEnabled
    ffi.copy(S.telegramChatId, tostring(DEFAULTS.TelegramChatId))
    ffi.copy(S.telegramToken, tostring(DEFAULTS.TelegramToken))
    S.telegramDisconnect[0] = DEFAULTS.TelegramDisconnect
    S.telegramAdmin[0] = DEFAULTS.TelegramAdmin
    S.metFound[0], S.metTime[0], S.metHold[0] = DEFAULTS.MetFound, DEFAULTS.MetSearchTime, DEFAULTS.MetHold
    S.ugonDelay[0] = DEFAULTS.UgonDelay
    S.ugonPanel[0], S.ugonPanelSide[0], S.ugonDiag[0] = DEFAULTS.UgonPanel, DEFAULTS.UgonPanelSide, DEFAULTS.UgonDiag
    S.motoInterval[0] = DEFAULTS.MotoInterval
    S.rainbow[0], S.rainbowSpeed[0] = DEFAULTS.Rainbow, DEFAULTS.RainbowSpeed
    S.particles[0], S.round[0], S.glow[0] = DEFAULTS.Particles, DEFAULTS.Round, DEFAULTS.Glow
    S.surface[0], S.shimmer[0] = DEFAULTS.Surface, DEFAULTS.Shimmer
    Ui.applySurface(S.surface[0])
    S.fontSize[0] = DEFAULTS.FontSize
    S.fontFamily[0] = Ui.fontIndex(DEFAULTS.FontName)
    Ui.applyFont()
    update_accent()
    save_config()
    Notifications.push("info", ru("Настройки"), ru("Настройки сброшены"))
end

--================= �������� =================--
local function renderHome(w)
    local dl = imgui.GetWindowDrawList()

    Ui.label(ru("Модули"))

    local fishStatus = bot.on and (STATE_NAMES[bot.state] .. "  |  " .. ru("Улов: ") .. stats.catches) or ru("Не запущена")
    Ui.moduleCard("m_fish", ru("Рыбалка"), ru("Автоматическая ловля и сбор улова"), 2, bot.on, fishStatus, w,
        toggleBot, function() State.tab = TAB_FISH end)

    local truckStatus = truck.enabled and ru("Идёт поиск заказа...") or (truck.last ~= "" and truck.last or ru("Не запущен"))
    Ui.moduleCard("m_truck", ru("Дальнобойщик"), ru("Автоматический выбор заказов"), 5, truck.enabled, truckStatus, w,
        toggleTrucking, function() State.tab = TAB_TRUCK end)

    Ui.moduleCard("m_train", ru("Поезд"), ru("Автопилот машиниста"), 11, trainbot.enabled,
        trainbot.enabled and ru("Автопилот включён") or ru("Ожидает запуска"), w,
        toggleTrain, function() State.tab = TAB_TRAIN end)

    Ui.moduleCard("m_hunt", ru("Охота"), ru("Метки, прицел и утилиты"), 10, Ohota.enabled,
        Ohota.enabled and ru("Охота включена") or ru("Готов к запуску"), w,
        toggleOhota, function() State.tab = TAB_OHOTA end)

    local enabledSvalkaItems = 0
    for _, item in ipairs(svalka.items) do
        if item.enabled[0] then enabledSvalkaItems = enabledSvalkaItems + 1 end
    end
    local svalkaStatus = svalka.active[0] and ru("Метки включены")
        or (ru("Предметов выбрано: ") .. enabledSvalkaItems)
    Ui.moduleCard("m_svalka", ru("Свалка"), ru("Метки предметов на свалке"), 12, svalka.active[0], svalkaStatus, w,
        svalka.toggle, svalka.showPage)

    local caseStatus = caseCatcher.enabled[0] and ru("Автопокупка включена") or ru("Ожидает запуска")
    Ui.moduleCard("m_case", ru("Кейсы"), ru("Автопокупка кейсов по таймеру"), 7, caseCatcher.enabled[0], caseStatus, w,
        function() caseCatcher.enabled[0] = not caseCatcher.enabled[0] end,
        function() State.tab = TAB_CASE end)

    local schoolStatus = shkola.enabled[0] and (ru("Нажатий: ") .. shkola.pressed) or ru("Ожидает запуска")
    Ui.moduleCard("m_school", ru("Школа"), ru("Автонажатие клавиш в танцах"), 8, shkola.enabled[0], schoolStatus, w,
        shkola.toggle, function() State.tab = TAB_SCHOOL end)

    local simStatus = ezsim.enabled and (ru("Отправлено: ") .. ezsim.sent) or ru("Ожидает запуска")
    Ui.moduleCard("m_sim", ru("SIM-карта"), ru("Перебор номеров телефона"), 6, ezsim.enabled, simStatus, w,
        ezsim.toggle, function() State.tab = TAB_SIM end)

    local metStatus = metsearch.enabled and (metsearch.stateName() .. "  |  " .. ru("Откопано: ") .. metsearch.dug)
        or (#metsearch.points >= 3 and (ru("Углов зоны: ") .. #metsearch.points) or ru("Зона не задана"))
    Ui.moduleCard("m_met", ru("Металлоискатель"), ru("Автопоиск и раскопка кладов"), 9, metsearch.enabled, metStatus, w,
        metsearch.toggle, function() State.tab = TAB_MET end)

    Ui.moduleCard("m_ugon", ru("Автоугон"), ru("Автоввод кода взлома авто"), 16, ugon.armed,
        ugon.armed and ru("Ожидание пакета Hacking...") or (ugon.last ~= "" and (ru("Последний код: ") .. ugon.last) or ru("Ожидает запуска")), w,
        ugon.toggle, function() State.tab = TAB_UGON end)

    Ui.moduleCard("m_moto", ru("Moto Catcher"), ru("Автоотправка пакетов Moto Catcher"), 17, moto.enabled,
        moto.enabled and (ru("Отправок: ") .. moto.sent) or ru("Ожидает запуска"), w,
        moto.toggle, function() State.tab = TAB_MOTO end)

    Ui.moduleCard("m_cars", ru("Каталог авто"), ru("Иконки, ID и WH машин в мире"), 15, RadmirCars.whActive(),
        RadmirCars.statusText(), w,
        RadmirCars.toggleMaster, function() State.tab = TAB_CARS end)

    -- ����� ��� ������� ������
    local pp = imgui.GetCursorScreenPos()
    dl:AddRect(pp, ImVec2(pp.x + w, pp.y + 56), u32(P.border, 0.6), 14, nil, 1)
    local msg = u8(ru("+  Здесь появится новый модуль"))
    text(dl, pp.x + (w - textWidth(msg, Fonts.smallBold)) * 0.5, pp.y + 20, u32(P.dim), msg, Fonts.smallBold)
    imgui.Dummy(ImVec2(w, 56))
    imgui.Dummy(ImVec2(w, 16))

    -- ������
    local lp = imgui.GetCursorScreenPos()
    dl:AddRectFilled(ImVec2(lp.x + 2, lp.y + 5), ImVec2(lp.x + 5, lp.y + 17), u32(P.accent), 1)
    text(dl, lp.x + 12, lp.y + 3, u32(P.muted), u8(ru("Журнал событий")), Fonts.smallBold)
    local n = math.min(#Log, 5)
    local hh = math.max(n, 1) * 30 + 8
    local top = lp.y + 26
    dl:AddRectFilled(ImVec2(lp.x, top), ImVec2(lp.x + w, top + hh), u32(P.card), 12)
    dl:AddRect(ImVec2(lp.x, top), ImVec2(lp.x + w, top + hh), u32(P.border, 0.7), 12, nil, 1)
    if n == 0 then
        text(dl, lp.x + 16, top + 14, u32(P.dim), u8(ru("Записей пока нет")), Fonts.smallBold)
    else
        for i = 1, n do
            local e = Log[i]
            local ry = top + 4 + (i - 1) * 30
            dl:AddCircleFilled(ImVec2(lp.x + 20, ry + 15), 3, u32(e.kind == "success" and P.success or P.dim), 10)
            text(dl, lp.x + 34, ry + 8, u32(P.dim), u8(e.time), Fonts.smallBold)
            text(dl, lp.x + 108, ry + 8, u32(P.text), u8(e.msg), Fonts.smallBold)
            if i < n then
                dl:AddLine(ImVec2(lp.x + 16, ry + 30), ImVec2(lp.x + w - 16, ry + 30), u32(P.border, 0.35), 1)
            end
        end
    end
    imgui.SetCursorScreenPos(ImVec2(lp.x, top + hh))
    imgui.Dummy(ImVec2(w, 12))
end

local function renderFishOverview(w)
    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetCursorScreenPos()
    local ch = 112

    dl:AddRectFilled(p, ImVec2(p.x + w, p.y + ch), u32(P.card), 14)
    if bot.on then
        dl:AddRectFilledMultiColor(p, ImVec2(p.x + w, p.y + ch),
            u32(P.accent, 0.14), u32(P.accent, 0.02), u32(P.accent, 0.02), u32(P.accent, 0.14))
    end
    dl:AddRect(p, ImVec2(p.x + w, p.y + ch), u32(bot.on and P.accent or P.border, bot.on and 0.55 or 0.7), 14, nil, 1)

    local pulse = bot.on and (1.5 * math_sin(now() * 4)) or 0
    dl:AddCircleFilled(ImVec2(p.x + 28, p.y + 29), 6 + pulse, u32(bot.on and P.success or P.dim), 16)
    text(dl, p.x + 46, p.y + 16, u32(P.text), u8(bot.on and ru("Запущена") or ru("Остановлена")), Fonts.heading)
    local range = u8(ru("Порог подсечки: ") .. S.hookMin[0] .. "-" .. S.hookMax[0] .. "%")
    text(dl, p.x + w - 16 - textWidth(range, Fonts.smallBold), p.y + 22, u32(P.dim), range, Fonts.smallBold)

    local steps = { ru("Ожидание"), ru("Подсечка"), ru("Сбор улова") }
    local sx = p.x + 20
    for i, name in ipairs(steps) do
        local label = u8(name)
        local tw = textWidth(label, Fonts.smallBold) + 28
        local isActive = bot.on and bot.state == i
        local isDone = bot.on and bot.state > i
        local col = isActive and P.accent or (isDone and P.success or P.dim)
        local sy = p.y + 66
        dl:AddRectFilled(ImVec2(sx, sy), ImVec2(sx + tw, sy + 28), u32(col, isActive and 0.28 or 0.10), 14)
        dl:AddRect(ImVec2(sx, sy), ImVec2(sx + tw, sy + 28), u32(col, isActive and 0.9 or 0.35), 14, nil, 1)
        text(dl, sx + 14, sy + 7, u32(isActive and P.text or (isDone and P.success or P.muted)), label, Fonts.smallBold)
        sx = sx + tw
        if i < #steps then
            dl:AddLine(ImVec2(sx + 6, p.y + 80), ImVec2(sx + 22, p.y + 80), u32(P.border, 0.9), 1.5)
            sx = sx + 28
        end
    end
    imgui.SetCursorScreenPos(ImVec2(p.x, p.y + ch))
    imgui.Dummy(ImVec2(w, 12))

    local gap = 10
    local cw = (w - gap * 3) / 4
    local sp = imgui.GetCursorScreenPos()
    local rt = runTime()
    local perHour = rt >= 60 and (stats.catches / (rt / 3600)) or 0
    Ui.statCard(ru("Улов"), tostring(stats.catches), P.success, cw, 68)
    imgui.SetCursorScreenPos(ImVec2(sp.x + (cw + gap), sp.y))
    Ui.statCard(ru("Время работы"), fmtTime(rt), P.accent, cw, 68)
    imgui.SetCursorScreenPos(ImVec2(sp.x + (cw + gap) * 2, sp.y))
    Ui.statCard(ru("Улов в час"), string.format("%.0f", perHour), P.warning, cw, 68)
    imgui.SetCursorScreenPos(ImVec2(sp.x + (cw + gap) * 3, sp.y))
    Ui.statCard(ru("Перезапуски"), tostring(stats.restarts), P.muted, cw, 68)
    imgui.SetCursorScreenPos(ImVec2(sp.x, sp.y + 68))
    imgui.Dummy(ImVec2(w, 16))
end

local function renderBot(w)
    renderFishOverview(w)

    Ui.group(ru("Подсечка"), {
        { kind = "custom", h = 66, draw = function(x, y, wd, h)
            local dl = imgui.GetWindowDrawList()
            local mn, mx = S.hookMin[0], S.hookMax[0]
            text(dl, x + 16, y + 10, u32(P.text), u8(ru("Порог подсечки")), Fonts.bold)
            local rng = mn .. "% - " .. mx .. "%"
            text(dl, x + wd - 16 - textWidth(rng, Fonts.bold), y + 10, u32(P.accent), rng, Fonts.bold)
            local bx1, bx2, by = x + 16, x + wd - 16, y + 44
            local bw = bx2 - bx1
            dl:AddRectFilled(ImVec2(bx1, by), ImVec2(bx2, by + 8), u32(P.cardHi), 4)
            local zx1, zx2 = bx1 + bw * mn / 100, bx1 + bw * mx / 100
            dl:AddRectFilledMultiColor(ImVec2(zx1, by), ImVec2(math.max(zx2, zx1 + 2), by + 8),
                u32(P.accent, 0.55), u32(P.accent, 1), u32(P.accent, 1), u32(P.accent, 0.55))
            dl:AddCircleFilled(ImVec2(zx1, by + 4), 6, u32(P.text), 14)
            dl:AddCircleFilled(ImVec2(zx2, by + 4), 6, u32(P.text), 14)
            dl:AddCircleFilled(ImVec2(zx1, by + 4), 3, u32(P.accent), 10)
            dl:AddCircleFilled(ImVec2(zx2, by + 4), 3, u32(P.accent), 10)
        end },
        { kind = "slider", id = "hmin", title = "Мин.", desc = ru("Минимальный порог подсечки"),
          ptr = S.hookMin, mn = 0, mx = 100, fmt = "%d%%",
          onChange = function() if S.hookMin[0] > S.hookMax[0] then S.hookMax[0] = S.hookMin[0] end end },
        { kind = "slider", id = "hmax", title = "Макс.", desc = ru("Максимальный порог подсечки"),
          ptr = S.hookMax, mn = 0, mx = 100, fmt = "%d%%",
          onChange = function() if S.hookMax[0] < S.hookMin[0] then S.hookMin[0] = S.hookMax[0] end end },
        { kind = "slider", id = "hdelay", title = ru("Задержка"), desc = ru("Пауза перед подсечкой, 0 — без задержки"),
          ptr = S.hookDelay, mn = 0, mx = 500, fmt = "%d " .. ru("мс") },
    })

    Ui.group(ru("Действия после улова"), {
        { kind = "switch", id = "enter", title = ru("Нажимать Enter"), desc = ru("Подтверждать окно после улова"), ptr = S.pressEnter },
        { kind = "slider", id = "enterdelay", title = ru("Задержка Enter"), desc = ru("Пауза перед нажатием Enter"),
          ptr = S.enterDelay, mn = 0, mx = 1000, fmt = "%d " .. ru("мс") },
        { kind = "switch", id = "esc", title = ru("Закрывать окно (ESC)"), desc = ru("Нажать ESC после улова"), ptr = S.closeEsc },
        { kind = "slider", id = "escdelay", title = ru("Задержка ESC"), desc = ru("Пауза перед закрытием окна"),
          ptr = S.escDelay, mn = 0, mx = 1000, fmt = "%d " .. ru("мс") },
        { kind = "switch", id = "autorestart", title = ru("Автоперезапуск"), desc = ru("Перезапускать рыбалку после улова"), ptr = S.autoRestart },
        { kind = "slider", id = "stopafter", title = ru("Остановить после N уловов"), desc = ru("0 — без ограничений"),
          ptr = S.stopAfter, mn = 0, mx = 500, fmt = "%d " .. ru("шт.") },
    })

    Ui.group(ru("Защита от зависания"), {
        { kind = "switch", id = "watchdog", title = ru("Автоперезапуск"), desc = ru("Перезапускать рыбалку при зависании"), ptr = S.watchdog },
        { kind = "slider", id = "t1", title = ru("Таймаут ожидания"), desc = ru("Время ожидания поклёвки"),
          ptr = S.t1, mn = 5, mx = 90, fmt = "%d " .. ru("сек.") },
        { kind = "slider", id = "t2", title = ru("Таймаут подсечки"), desc = ru("Время ожидания подсечки"),
          ptr = S.t2, mn = 2, mx = 60, fmt = "%d " .. ru("сек.") },
        { kind = "slider", id = "t3", title = ru("Таймаут сбора"), desc = ru("Время ожидания сбора улова"),
          ptr = S.t3, mn = 2, mx = 60, fmt = "%d " .. ru("сек.") },
    })
end

local function renderTruck(w)
    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetCursorScreenPos()
    local ch = 92

    dl:AddRectFilled(p, ImVec2(p.x + w, p.y + ch), u32(P.card), 14)
    if truck.enabled then
        dl:AddRectFilledMultiColor(p, ImVec2(p.x + w, p.y + ch),
            u32(P.accent, 0.14), u32(P.accent, 0.02), u32(P.accent, 0.02), u32(P.accent, 0.14))
    end
    dl:AddRect(p, ImVec2(p.x + w, p.y + ch), u32(truck.enabled and P.accent or P.border, truck.enabled and 0.55 or 0.7), 14, nil, 1)

    local pulse = truck.enabled and (1.5 * math_sin(now() * 4)) or 0
    dl:AddCircleFilled(ImVec2(p.x + 28, p.y + 29), 6 + pulse, u32(truck.enabled and P.success or P.dim), 16)
    text(dl, p.x + 46, p.y + 16, u32(P.text), u8(truck.enabled and ru("Идёт поиск заказа...") or ru("Остановлен")), Fonts.heading)
    local last = truck.last ~= "" and truck.last or ru("Заказы не найдены — будет повторный поиск")
    text(dl, p.x + 46, p.y + 52, u32(P.muted), u8(last), Fonts.smallBold)
    local info = u8((S.truckType[0] == 0 and ru("Товары") or ru("Топливо")) .. "  |  " .. ru("от ") .. ffi.string(S.truckPrice) .. ru(" руб."))
    text(dl, p.x + w - 16 - textWidth(info, Fonts.smallBold), p.y + 22, u32(P.dim), info, Fonts.smallBold)
    imgui.SetCursorScreenPos(ImVec2(p.x, p.y + ch))
    imgui.Dummy(ImVec2(w, 16))

    Ui.group(ru("Параметры заказа"), {
        { kind = "custom", title = ru("Тип груза"), desc = ru("Выберите нужную категорию"), draw = function(x, y, wd, h)
            local bw = 104
            local bx = x + wd - 16 - bw * 2 - 8
            imgui.SetCursorScreenPos(ImVec2(bx, y + (h - 32) * 0.5))
            if Ui.button("t_goods", ru("Товары"), bw, 32, S.truckType[0] == 0 and "accent" or "default") then
                S.truckType[0] = 0; markDirty()
            end
            imgui.SetCursorScreenPos(ImVec2(bx + bw + 8, y + (h - 32) * 0.5))
            if Ui.button("t_fuel", ru("Топливо"), bw, 32, S.truckType[0] == 1 and "accent" or "default") then
                S.truckType[0] = 1; markDirty()
            end
        end },
        { kind = "custom", title = ru("Минимальная выплата"), desc = ru("Брать только заказы дороже этой суммы"), draw = function(x, y, wd, h)
            local dl2 = imgui.GetWindowDrawList()
            text(dl2, x + wd - 16 - 34, y + (h - 18) * 0.5, u32(P.accent), u8(ru("руб.")), Fonts.bold)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 34 - 10 - 130, y + (h - 22) * 0.5))
            imgui.PushItemWidth(130)
            if imgui.InputText("##minprice", S.truckPrice, 128, imgui.InputTextFlags.CharsDecimal) then markDirty() end
            imgui.PopItemWidth()
        end },
        { kind = "switch", id = "tmax", title = ru("Брать максимальный заказ"), desc = ru("Выбрать самый дорогой, если нет заказа выше минимума"), ptr = S.truckMax },
    })

    Ui.group(ru("Отладка"), {
        { kind = "switch", id = "tdebug", title = ru("Запись лога пакетов"), desc = ru("Файл SofterRadmiraTrucking_debug.log в папке moonloader"), ptr = S.truckDebug },
    })
end

local function renderTrain(w)
    Ui.group(ru("Состояние автопилота"), {
        { title = trainbot.enabled and ru("В пути") or ru("Остановлен"),
          desc = ru("Автоматическое управление поездом") },
        { title = ru("Станция"), desc = trainbot.station ~= "" and trainbot.station or ru("Ожидание станции") },
        { title = ru("Расстояние"), desc = trainbot.distance < 99999 and string.format("%.0f " .. ru("м"), trainbot.distance) or ru("Нет данных") },
        { title = ru("Скорость"), desc = string.format("%d-%d " .. ru("км/ч"), trainbot.speed.min, trainbot.speed.max) },
        { kind = "button", id = "train_toggle", title = ru("Управление поездом"),
          desc = ru("Запустить или остановить автопилот"), label = trainbot.enabled and ru("Остановить") or ru("Запустить"),
          variant = trainbot.enabled and "danger" or "accent", onClick = toggleTrain },
    })
end

local function renderCase(w)
    local remainingText = "--:--:--"
    if caseCatcher.timerDuration and caseCatcher.timerStartedAt then
        local remaining = caseCatcher.timerDuration - (getGameTimer() / 1000 - caseCatcher.timerStartedAt)
        if remaining > 0 then
            remainingText = string.format("%02d:%02d:%02d",
                math.floor(remaining / 3600),
                math.floor((remaining % 3600) / 60),
                math.floor(remaining % 60))
        else
            remainingText = "00:00:00"
        end
    end

    Ui.group(ru("Автопокупка кейсов"), {
        { kind = "switch", id = "case_enabled", title = ru("Автопокупка"),
          desc = ru("Отправлять корзину при истечении таймера"), ptr = caseCatcher.enabled },
        { title = ru("До следующей покупки"), desc = remainingText },
        { title = ru("Состояние"), desc = caseCatcher.timerDuration
            and (ru("Таймер получен, в корзине: ") .. caseCatcher.basketTotal() .. ru(" шт., отправлено заказов: ") .. (caseCatcher.sentCount or 0))
            or ru("Таймер не получен: откройте окно кейсов в игре") },
    })

    Ui.group(ru("Количества"), {
        { kind = "custom", h = #caseCatcher.categories * 42, draw = function(x, y, wd, h)
            local cy = y
            for _, category in ipairs(caseCatcher.categories) do
                local quantity = caseCatcher.quantities[category.id]
                text(imgui.GetWindowDrawList(), x + 16, cy + 10, u32(P.text), u8(category.name), Fonts.bold)
                local controlsX = x + wd - 118
                imgui.SetCursorScreenPos(ImVec2(controlsX, cy))
                if Ui.button("case_minus_" .. category.id, "-", 32, 32, "default") then
                    quantity[0] = math.max(0, quantity[0] - 1)
                end
                text(imgui.GetWindowDrawList(), controlsX + 38, cy + 8, u32(P.text), tostring(quantity[0]), Fonts.bold)
                imgui.SetCursorScreenPos(ImVec2(controlsX + 54, cy))
                if Ui.button("case_plus_" .. category.id, "+", 32, 32, "accent") then
                    quantity[0] = math.min(99, quantity[0] + 1)
                end
                cy = cy + 42
            end
        end },
    })
end

function shkola.render(w)
    Ui.group(nil, {
        { kind = "custom", h = 70, title = ru("Модуль школы"),
          desc = shkola.enabled[0] and ru("Работает") or ru("Выключен"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 132, y + (h - 34) * 0.5))
            if Ui.button("school_toggle", shkola.enabled[0] and ru("Остановить") or ru("Запустить"), 132, 34,
                shkola.enabled[0] and "danger" or "accent") then
                shkola.toggle()
            end
        end },
    })

    Ui.group(ru("Статистика"), {
        { title = ru("Нажато клавиш"), desc = tostring(shkola.pressed) },
        { title = ru("Последняя клавиша"), desc = shkola.last ~= "" and shkola.last or "-" },
    })
end

local function renderOhota(w)
    Ui.group(nil, {
        { kind = "custom", h = 70, title = "\204\238\228\243\235\252 \238\245\238\242\251",
          desc = Ohota.enabled and "\208\224\225\238\242\224\229\242" or "\194\251\234\235\254\247\229\237", draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 132, y + (h - 34) * 0.5))
            if Ui.button("hunt_toggle", Ohota.enabled and "\206\241\242\224\237\238\226\232\242\252" or "\199\224\239\243\241\242\232\242\252", 132, 34,
                Ohota.enabled and "danger" or "accent") then
                toggleOhota()
            end
        end },
    })

    local availableWidth = imgui.GetContentRegionAvail().x
    local columnGap = 10
    local columnWidth = (availableWidth - columnGap) * 0.5

    imgui.BeginChild("##ohota_display", ImVec2(columnWidth, 462), false)
    Ui.group("\206\242\238\225\240\224\230\229\237\232\229", {
        { kind = "switch", id = "hunt_esp", title = "\207\238\234\224\231\251\226\224\242\252 \230\232\226\238\242\237\251\245", desc = "\207\238\228\239\232\241\232 \232 \231\228\238\240\238\226\252\229", ptr = Ohota.wh, onChange = markOhotaDirty },
        { kind = "switch", id = "hunt_players", title = "\194\232\228\229\242\252 \232\227\240\238\234\238\226", desc = "\206\242\236\229\247\224\242\252 \240\255\228\238\236 \241 \230\232\226\238\242\237\251\236\232", ptr = Ohota.players, onChange = markOhotaDirty },
        { kind = "switch", id = "hunt_headdot", title = "\204\229\242\234\224 \227\238\235\238\226\251", desc = "\206\242\236\229\247\224\242\252 \227\238\235\238\226\243 \230\232\226\238\242\237\238\227\238", ptr = Ohota.headDot, onChange = markOhotaDirty },
        { kind = "switch", id = "hunt_dead", title = "\211\225\232\242\251\229 \230\232\226\238\242\237\251\229", desc = "\204\229\242\234\232 \238\241\242\224\254\242\241\255 \228\238 \241\225\238\240\224", ptr = Ohota.dead, onChange = markOhotaDirty },
        { kind = "switch", id = "hunt_distance", title = "\208\224\241\241\242\238\255\237\232\229", desc = "\196\238\225\224\226\235\255\242\252 \236\229\242\240\251 \226 \239\238\228\239\232\241\252", ptr = Ohota.distance, onChange = markOhotaDirty },
    })
    Ui.group("\214\226\229\242\224 \239\238\228\239\232\241\229\233", {
        { kind = "combo", id = "hunt_live_color", title = "\214\226\229\242 \230\232\226\251\245", ptr = Ohota.liveLabelColor,
          items = ohotaLiveColorItems, count = #OHOTA_LIVE_COLORS, cw = 120, onChange = markOhotaDirty },
        { kind = "combo", id = "hunt_dead_color", title = "\214\226\229\242 \243\225\232\242\251\245", ptr = Ohota.deadLabelColor,
          items = ohotaDeadColorItems, count = #OHOTA_DEAD_COLORS, cw = 120, onChange = markOhotaDirty },
    })
    imgui.EndChild()
    imgui.SameLine(0, columnGap)

    imgui.BeginChild("##ohota_tools", ImVec2(columnWidth, 462), false)
    Ui.group("\203\232\237\232\232 \228\238 \230\232\226\238\242\237\251\245", {
        { kind = "switch", id = "hunt_tracers", title = "\207\238\234\224\231\251\226\224\242\252 \235\232\237\232\232", desc = "\203\232\237\232\232 \234 \230\232\226\251\236 \232 \243\225\232\242\251\236", ptr = Ohota.tracers, onChange = markOhotaDirty },
        { kind = "combo", id = "hunt_tracer_color", title = "\214\226\229\242", ptr = Ohota.tracerColor,
          items = ohotaTracerColorItems, count = #OHOTA_TRACER_COLORS, cw = 120, onChange = markOhotaDirty },
        { kind = "sliderf", id = "hunt_tracer_width", title = "\210\238\235\249\232\237\224 \235\232\237\232\232",
          ptr = Ohota.tracerWidth, mn = 1, mx = 5, fmt = "%.1f", sw = 120, onChange = markOhotaDirty },
    })
    Ui.group("\207\240\232\246\229\235 \232 \243\242\232\235\232\242\251", {
        { kind = "switch", id = "hunt_aim", title = "\192\226\242\238\237\224\226\229\228\229\237\232\229", desc = "\205\224\226\229\228\229\237\232\229 \237\224 \227\238\235\238\226\243", ptr = Ohota.aim, onChange = function()
            if not Ohota.aim[0] then Ohota.aimHandle = nil end
            markOhotaDirty()
        end },
        { kind = "switch", id = "hunt_clearanimals", title = "\206\247\232\241\242\234\224 \237\229\239\238\228\226\232\230\237\251\245", desc = "\211\228\224\235\255\242\252 \247\229\240\229\231 20 \241\229\234\243\237\228", ptr = Ohota.clear, onChange = markOhotaDirty },
        { kind = "switch", id = "hunt_autoy", title = "\192\226\242\238\237\224\230\224\242\232\229 Y", desc = "\207\238\226\242\238\240\255\242\252 Y \239\240\232 \241\225\238\240\229", ptr = Ohota.autoY, onChange = function()
            if not Ohota.autoY[0] then Ohota.autoYClicker:Stop() end
            markOhotaDirty()
        end },
        { title = "\192\226\242\238\241\238\245\240\224\237\229\237\232\229", desc = "\205\224\241\242\240\238\233\234\232 \241\238\245\240\224\237\255\254\242\241\255 \224\226\242\238\236\224\242\232\247\229\241\234\232" },
    })
    imgui.EndChild()
end

svalka.drawGroup = function(group)
    Ui.label(ru(group.title))
    for _, item in ipairs(group.items) do
        if imgui.Checkbox(item.checkbox, item.enabled) then svalka.saveConfig() end
    end
    imgui.Spacing()
end

svalka.render = function(w)
    Ui.group(ru("Состояние"), {
        { kind = "custom", h = 70,
          title = svalka.active[0] and ru("ВХ активен") or ru("ВХ выключен"),
          desc = ru("Отображение выбранных предметов на свалке"),
          draw = function(x, y, wd, h)
              imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 132, y + (h - 34) * 0.5))
              if Ui.button("svalka_toggle", svalka.active[0] and ru("Остановить") or ru("Запустить"),
                  132, 34, svalka.active[0] and "danger" or "accent") then
                  svalka.toggle()
              end
          end },
    })

    Ui.group(ru("Помощь"), {
        { kind = "button", id = "svalka_prices", title = ru("Цены предметов"),
          desc = ru("Мини-окно с ценами, команда /svprice"),
          label = ru("Цены"), variant = "accent", onClick = svalka.togglePrices },
    })

    local half = (w - 8) * 0.5
    if Ui.button("svalka_all_on", ru("Включить всё"), half, 30) then
        for _, page in ipairs(svalka.pages) do svalka.setItems(page.groups, true) end
    end
    imgui.SameLine(nil, 8)
    if Ui.button("svalka_all_off", ru("Выключить всё"), half, 30) then
        for _, page in ipairs(svalka.pages) do svalka.setItems(page.groups, false) end
    end
    imgui.Dummy(ImVec2(w, 8))

    Ui.label(ru("Категории"))
    local third = (w - 16) / 3
    for i, page in ipairs(svalka.pages) do
        if (i - 1) % 3 ~= 0 then imgui.SameLine(nil, 8) end
        if Ui.button("svalka_page" .. i, ru(page.name), third, 30, svalka.page == i and "accent" or "default") then
            svalka.page = i
        end
    end
    imgui.Dummy(ImVec2(w, 8))

    local page = svalka.pages[svalka.page]
    if Ui.button("svalka_page_on", ru("Выбрать всю категорию"), half, 28) then
        svalka.setItems(page.groups, true)
    end
    imgui.SameLine(nil, 8)
    if Ui.button("svalka_page_off", ru("Снять категорию"), half, 28) then
        svalka.setItems(page.groups, false)
    end
    imgui.Dummy(ImVec2(w, 8))

    imgui.Columns(2, "##svalka_cols", false)
    for column = 1, 2 do
        for _, group in ipairs(page.groups) do
            if group.column == column then svalka.drawGroup(group) end
        end
        imgui.NextColumn()
    end
    imgui.Columns(1)
    imgui.Dummy(ImVec2(w, 8))

    Ui.group(ru("Настройки отображения"), {
        { kind = "custom", title = ru("Толщина линии"), desc = ru("Толщина трейсера до предмета"),
          draw = function(x, y, wd, h)
              imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 150, y + (h - 22) * 0.5))
              imgui.PushItemWidth(150)
              if imgui.SliderInt("##svalka_thickness", svalka.thickness, 1, 5) then svalka.saveConfig() end
              imgui.PopItemWidth()
          end },
        { kind = "custom", title = ru("Цвет линий"), desc = ru("Цвет трейсеров"),
          draw = function(x, y, wd, h)
              imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 150, y + (h - 22) * 0.5))
              imgui.PushItemWidth(150)
              if imgui.Combo("##svalka_line_color", svalka.lineColor, svalka.colorsConst, #svalka.colorNames) then
                  svalka.saveConfig()
              end
              imgui.PopItemWidth()
          end },
        { kind = "custom", title = ru("Цвет текста"), desc = ru("Цвет названий и расстояния"),
          draw = function(x, y, wd, h)
              imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 150, y + (h - 22) * 0.5))
              imgui.PushItemWidth(150)
              if imgui.Combo("##svalka_text_color", svalka.textColor, svalka.colorsConst, #svalka.colorNames) then
                  svalka.saveConfig()
              end
              imgui.PopItemWidth()
          end },
        { title = ru("Команда"), desc = ru("/") .. svalka.command .. ru(" — открыть или закрыть страницу Свалки") },
    })

    imgui.TextDisabled("Бесплатный бот | Telegram: t.me/softerradmira")
end

-- Справка по ценам: { "Предмет", "цена", "примечание" }
svalka.pricesOpen = imgui.new.bool(false)
svalka.prices = {
    { "Техника", {
        { "Телефон Brick 3310", "3.000 р." },
        { "Телефон Brick", "9.000 - 14.000 р." },
        { "Телефон Galaxy", "12.000 - 22.000 р." },
        { "Телефон Orange", "33.000 - 40.000 р." },
        { "Ноутбук", "52.000 р.", "всегда" },
        { "Ноутбук Apple", "41.000 - 72.000 р." },
        { "Системный блок", "9.000 - 16.000 р." },
        { "Телевизор", "22.000 р.", "всегда" },
        { "Разбитый телевизор", "7.000 р.", "всегда, так же и для крафта" },
        { "Гироскутер", "40.000 р.", "всегда" },
        { "Спутник", "60.000 р.", "всегда" },
        { "Игровая консоль (20.000 р.)", "25.000 - 40.000 р.", "антиквар до 40.000 р., игрокам дороже для крафта ЗАЗ 4" },
    } },
    { "Запчасти и авто", {
        { "Старое сиденье", "3.000 - 5.000 р." },
        { "Чёрное сиденье", "7.000 - 12.000 р." },
        { "Гоночное сиденье", "13.000 - 21.000 р." },
        { "Руль ВАЗ 2101", "4.000 - 7.000 р." },
        { "Руль Nissan GT-R", "19.000 - 31.000 р." },
        { "Руль Mercedes AMG", "21.000 - 37.000 р." },
        { "Запчасти к рулю AMG", "200.000 - 500.000 р." },
        { "Диски", "25.000 - 44.000 р." },
        { "Колесо", "до 50.000 р." },
        { "Лобовое стекло", "до 50.000 р." },
        { "Аккумулятор", "до 50.000 р." },
        { "Двигатель", "до 30.000 р." },
        { "Сварка", "до 50.000 р." },
        { "Инструменты", "до 100.000 р." },
    } },
    { "Монеты и драгоценности", {
        { "Золотой рубль", "35.000 - 52.000 р." },
        { "Золотые два рубля", "41.000 - 70.000 р." },
        { "Золотой червонец", "62.000 - 108.000 р." },
        { "Золотые пятьдесят", "101.000 - 179.000 р." },
        { "Золотые серьги (500.000 р.)", "600.000 - 1.400.000 р." },
        { "Бриллиант (1.000.000 р.)", "1.100.000 - 1.800.000 р." },
        { "Мешочек для драгоценностей (100.000 р.)", "разная",
          "можно открыть: деньги (10.000 р.), любые монеты, драгоценности" },
    } },
    { "Разное", {
        { "Фиолетовый кристалл", "7.000 р." },
        { "Зелёный кристалл", "8.000 р." },
        { "Синий кристалл", "9.000 р." },
        { "Красный кристалл", "10.000 р." },
        { "Станок", "11.000 - 16.000 р." },
        { "Сейф", "15.000 - 26.000 р." },
        { "Сломанный банкомат", "15.000 - 25.000 р." },
        { "Отмычки", "2.000 - 3.000 р." },
        { "Мини машинки", "4.000 р.", "всегда" },
        { "Химия", "3.200 р." },
        { "Тряпка", "3.000 р.", "используется для крафта запчастей" },
        { "Кейс \"Форсаж\" (10.000 р.)", "55.000 р." },
        { "Ключ от кейса (100.000 р.)", "2.000.000 - 3.000.000 р.", "продажа игрокам" },
    } },
}

svalka.togglePrices = function()
    svalka.pricesOpen[0] = not svalka.pricesOpen[0]
end

imgui.OnFrame(
    function() return svalka.pricesOpen[0] and not isPauseMenuActive() end,
    function(frame)
        frame.HideCursor = false
        local display = imgui.GetIO().DisplaySize
        imgui.SetNextWindowSize(ImVec2(440, 460), Cond.FirstUseEver)
        imgui.SetNextWindowPos(ImVec2(display.x - 460, display.y * 0.5 - 230), Cond.FirstUseEver)
        imgui.PushStyleColor(imgui.Col.WindowBg, ImVec4(P.bg[1], P.bg[2], P.bg[3], S.opacity[0]))
        imgui.PushStyleColor(imgui.Col.TitleBg, ImVec4(P.card[1], P.card[2], P.card[3], 1))
        imgui.PushStyleColor(imgui.Col.TitleBgActive, ImVec4(P.card[1], P.card[2], P.card[3], 1))
        if imgui.Begin("Цены свалки##svalka_prices", svalka.pricesOpen, imgui.WindowFlags.NoCollapse) then
            for _, section in ipairs(svalka.prices) do
                if imgui.CollapsingHeader(section[1], imgui.TreeNodeFlags.DefaultOpen) then
                    imgui.Columns(2, "##prices_" .. section[1], false)
                    imgui.SetColumnWidth(0, 225)
                    for _, row in ipairs(section[2]) do
                        imgui.TextWrapped("%s", row[1])
                        imgui.NextColumn()
                        imgui.TextColored(ImVec4(P.success[1], P.success[2], P.success[3], 1), row[2])
                        if row[3] then
                            imgui.PushStyleColor(imgui.Col.Text, ImVec4(P.muted[1], P.muted[2], P.muted[3], 1))
                            imgui.TextWrapped("%s", row[3])
                            imgui.PopStyleColor(1)
                        end
                        imgui.NextColumn()
                    end
                    imgui.Columns(1)
                end
            end
        end
        imgui.End()
        imgui.PopStyleColor(3)
    end
)

local function renderInterface(w)
    local presets = {
        { 0.92, 0.16, 0.22 }, { 1.00, 0.30, 0.15 }, { 0.98, 0.74, 0.18 }, { 0.30, 0.78, 0.50 },
        { 0.10, 0.78, 0.72 }, { 0.25, 0.55, 1.00 }, { 0.58, 0.30, 0.95 }, { 0.80, 0.08, 0.35 },
        { 1.00, 0.45, 0.50 }, { 0.90, 0.90, 0.92 },
    }
    local presetNames = {
        ru("Рубин"), ru("Закат"), ru("Золото"), ru("Мята"), ru("Бирюза"),
        ru("Океан"), ru("Фиолет"), ru("Малина"), ru("Коралл"), ru("Серебро"),
    }

    Ui.group(ru("Предпросмотр"), {
        { kind = "custom", h = 84, draw = Ui.preview },
    })

    Ui.group(ru("Цвет интерфейса"), {
        { kind = "custom", title = ru("Цветовая тема"), desc = ru("Готовые цвета — наведите для названия"), draw = function(x, y, wd, h)
            local dl = imgui.GetWindowDrawList()
            local swSize = 28
            local sx = x + wd - 16 - (#presets * (swSize + 4) - 4)
            for i, preset in ipairs(presets) do
                imgui.SetCursorScreenPos(ImVec2(sx + (i - 1) * (swSize + 4), y + (h - swSize) * 0.5))
                local p = imgui.GetCursorScreenPos()
                imgui.InvisibleButton("##preset" .. i, ImVec2(swSize, swSize))
                local hovered = imgui.IsItemHovered()
                local cx, cy = p.x + swSize * 0.5, p.y + swSize * 0.5
                dl:AddCircleFilled(ImVec2(cx, cy), swSize * (hovered and 0.38 or 0.34), u32(preset), 24)
                if hovered then
                    dl:AddCircle(ImVec2(cx, cy), swSize * 0.45, u32(P.text, 0.6), 28, 1)
                    imgui.SetTooltip(u8(presetNames[i]))
                end
                local selected = not S.rainbow[0]
                             and math_abs(preset[1] - S.accent[0]) < 0.01
                             and math_abs(preset[2] - S.accent[1]) < 0.01
                             and math_abs(preset[3] - S.accent[2]) < 0.01
                if selected then dl:AddCircle(ImVec2(cx, cy), swSize * 0.5, u32(P.text), 28, 1.5) end
                if imgui.IsItemClicked() then
                    S.accent[0], S.accent[1], S.accent[2] = preset[1], preset[2], preset[3]
                    S.rainbow[0] = false
                    update_accent()
                    markDirty()
                end
            end
        end },
        { kind = "custom", title = ru("Свой цвет"), desc = ru("Точная настройка оттенка"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 190, y + (h - 22) * 0.5))
            imgui.PushItemWidth(190)
            if imgui.ColorEdit3("##custom", S.accent) then
                S.rainbow[0] = false
                update_accent()
                markDirty()
            end
            imgui.PopItemWidth()
        end },
        { kind = "switch", id = "rainbow", title = ru("Переливание цвета"), desc = ru("Акцент плавно меняет оттенок"), ptr = S.rainbow },
        { kind = "slider", id = "rainbowspeed", title = ru("Скорость переливания"), desc = ru("От медленной до быстрой"),
          ptr = S.rainbowSpeed, mn = 1, mx = 10, fmt = "%d" },
    })

    Ui.group(ru("Окно"), {
        { kind = "sliderf", id = "opacity", title = ru("Прозрачность окна"), desc = ru("Общая прозрачность меню"),
          ptr = S.opacity, mn = 0.3, mx = 1.0, fmt = "%.2f" },
        { kind = "combo", id = "surface", title = ru("Стиль фона"), desc = ru("Оттенок окна и карточек"),
          ptr = S.surface, items = Ui.surfItems, count = #Ui.surfNames, cw = 170,
          onChange = function() Ui.applySurface(S.surface[0]) end },
        { kind = "slider", id = "round", title = ru("Скругление углов"), desc = ru("От строгих до мягких форм"),
          ptr = S.round, mn = 0, mx = 24, fmt = "%d px" },
        { kind = "sliderf", id = "glow", title = ru("Свечение"), desc = ru("Сияние кнопок и логотипа"),
          ptr = S.glow, mn = 0.0, mx = 1.5, fmt = "%.2f" },
    })

    if Ui.fontItems then
        Ui.group(ru("Шрифт"), {
            { kind = "combo", id = "fontfamily", title = ru("Шрифт интерфейса"), desc = ru("Семейство шрифтов, найденных в Windows"),
              ptr = S.fontFamily, items = Ui.fontItems, count = #Ui.fontNames, cw = 170,
              onChange = function() Ui.applyFont() end },
            { kind = "slider", id = "fontsize", title = ru("Размер шрифта"), desc = ru("Масштаб текста во всём меню"),
              ptr = S.fontSize, mn = 80, mx = 125, fmt = "%d%%",
              onChange = function() Ui.applyFont() end },
        })
    end

    Ui.group(ru("Анимация"), {
        { kind = "switch", id = "shimmer", title = ru("Бегущий блик"), desc = ru("Световой отблеск по верхней кромке окна"), ptr = S.shimmer },
        { kind = "combo", id = "particles", title = ru("Частицы фона"), desc = ru("Лёгкие огоньки, плывущие вверх"),
          ptr = S.particles, items = Ui.partItems, count = #Ui.partNames, cw = 170 },
    })

    Ui.group(ru("Интерфейс HUD"), {
        { kind = "switch", id = "hud", title = ru("Показывать HUD"), desc = ru("Отображать статус работающего модуля"), ptr = S.hud },
        { kind = "combo", id = "hudpos", title = ru("Позиция HUD"), ptr = S.hudPos, items = posItems, count = #posNames, cw = 190 },
    })
end

local function renderScript(w)
    Ui.group(ru("Управление"), {
        { kind = "combo", id = "menukey", title = ru("Клавиша меню"), desc = ru("Открыть или закрыть меню"),
          ptr = S.menuKey, items = keyItems, count = #keyNames, cw = 140 },
        { title = ru("Команды"), desc = ru("/sfradmira — меню, /fb — рыбалка, /truck — дальнобойщик") },
        { title = ru("Поезд"), desc = ru("/msh — переключить, /train — открыть страницу поезда") },
        { title = "\206\245\238\242\224", desc = "/les - \238\242\234\240\251\242\252 \241\242\240\224\237\232\246\243, /ohota - \239\229\240\229\234\235\254\247\232\242\252 \236\238\228\243\235\252" },
        { title = ru("Свалка"), desc = ru("/") .. svalka.command .. ru(" — открыть страницу Свалки") },
        { title = ru("Кейсы"), desc = ru("/case — открыть страницу автопокупки кейсов") },
        { title = ru("SIM-карта"), desc = ru("/ezsim — включить или выключить перебор номеров") },
        { title = ru("Металлоискатель"), desc = ru("/met — старт/стоп, /metp — угол зоны, /metclear — сброс зоны") },
    })

    Ui.group(ru("Обновления"), {
        { title = ru("Источник"), desc = "github.com/lunguvictor/SofterRadmiraHub / main" },
        { title = ru("Состояние"), desc = svalka.updater.message },
        { kind = "switch", id = "auto_update", title = ru("Автообновление"),
          desc = ru("Проверять GitHub при запуске ХАБа"), ptr = S.autoUpdate, onChange = markDirty },
        { kind = "button", id = "check_hub_update", title = ru("Проверить сейчас"),
          desc = ru("Получить изменения из GitHub без создания релиза"),
          label = ru("Проверить"), variant = "accent", onClick = svalka.checkUpdate },
    })

    Ui.group(ru("Уведомления"), {
        { kind = "switch", id = "chat", title = ru("Сообщения в чате"), desc = ru("Показывать сообщения о работе модулей"), ptr = S.chat },
        { kind = "switch", id = "notifs", title = ru("Экранные уведомления"), desc = ru("Показывать уведомления при запуске и остановке"), ptr = S.notifs },
    })

    Ui.group(ru("Telegram"), {
        { kind = "switch", id = "telegram_enabled", title = ru("Включить Telegram"),
          desc = ru("Управление бота и уведомления"), ptr = S.telegramEnabled, onChange = markDirty },
        { kind = "custom", h = 42, title = ru("Chat ID"), desc = ru("Идентификатор чата или группы"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 220, y + (h - 22) * 0.5))
            imgui.PushItemWidth(220)
            if imgui.InputText("##telegram_chat_id", S.telegramChatId, ffi.sizeof(S.telegramChatId)) then markDirty() end
            imgui.PopItemWidth()
        end },
        { kind = "custom", h = 42, title = ru("Bot Token"), desc = ru("Токен бота из @BotFather"), draw = function(x, y, wd, h)
            imgui.SetCursorScreenPos(ImVec2(x + wd - 16 - 220, y + (h - 22) * 0.5))
            imgui.PushItemWidth(220)
            if imgui.InputText("##telegram_token", S.telegramToken, ffi.sizeof(S.telegramToken)) then markDirty() end
            imgui.PopItemWidth()
        end },
        { kind = "switch", id = "telegram_disconnect", title = ru("Отключения от сервера"),
          desc = ru("Уведомлять о потере и восстановлении сети"), ptr = S.telegramDisconnect, onChange = markDirty },
        { kind = "switch", id = "telegram_admin", title = ru("Сообщения администрации"),
          desc = ru("Пересылать ответы репортов и админ-чата"), ptr = S.telegramAdmin, onChange = markDirty },
        { title = ru("Команды бота"), desc = "/info, /chat <текст>, /getplayers, /help, /q, /poweroff" },
        { kind = "button", id = "telegram_save", title = ru("Применить Telegram"),
          desc = ru("Сохранить настройки Telegram прямо в ХАБе"),
          label = ru("Сохранить"), variant = "accent", onClick = function()
            save_config()
            Notifications.push("info", ru("Telegram"), ru("Настройки сохранены"))
        end },
        { kind = "button", id = "telegram_test", title = ru("Тестовое сообщение"),
          desc = ru("Отправить проверочное сообщение в Telegram"),
          label = ru("Отправить"), variant = "default", onClick = function()
            save_config()
            S.telegram.send("Проверка Telegram: ХАБ работает.")
        end },
    })

    Ui.group(ru("Действия"), {
        { kind = "button", id = "resetstats", title = ru("Сбросить статистику"), desc = ru("Очистить улов, время и журнал"),
          label = ru("Сбросить"), onClick = function()
            stats.catches, stats.restarts = 0, 0
            bot.runAccum = 0
            bot.startedAt = os.time()
            Log = {}
            Notifications.push("info", ru("Статистика"), ru("Статистика сброшена"))
        end },
        { kind = "button", id = "resetcfg", title = ru("Сбросить настройки"), desc = ru("Вернуть настройки по умолчанию"),
          label = ru("Сбросить"), variant = "danger", onClick = resetSettings },
    })

    Ui.group(ru("Перезапуск и выход v") .. VERSION, {
        { kind = "button", id = "reload", title = ru("Перезагрузить скрипт"), desc = ru("Сохранить настройки и перезапустить"),
          label = ru("Перезагрузить"), variant = "accent", onClick = function()
            save_config()
            thisScript():reload()
        end },
        { kind = "button", id = "unload", title = ru("Выгрузить скрипт"), desc = ru("Остановить и выгрузить скрипт"),
          label = ru("Выгрузить"), variant = "danger", onClick = function()
            save_config()
            thisScript():unload()
        end },
    })
end

--================= ����� ���� =================--
local function dragArea(id, x, y, w, h, winPos)
    imgui.SetCursorPos(ImVec2(x, y))
    imgui.InvisibleButton(id, ImVec2(w, h))
    if imgui.IsItemActive() then
        local mp = imgui.GetIO().MousePos
        if State.lastMouse then
            local cur = State.dragPos or winPos
            State.dragPos = ImVec2(cur.x + mp.x - State.lastMouse.x, cur.y + mp.y - State.lastMouse.y)
        end
        State.lastMouse = ImVec2(mp.x, mp.y)
    elseif State.lastMouse and not imgui.IsMouseDown(0) then
        State.lastMouse = nil
    end
end

local function renderSidebar(winPos)
    local dl = imgui.GetWindowDrawList()
    local px, py = winPos.x + SB_X, winPos.y + SB_X

    dl:AddRectFilled(ImVec2(px, py), ImVec2(px + SB_W, py + H - SB_X * 2), u32(P.card, 0.92), Ui.r(14))
    dl:AddRectFilledMultiColor(ImVec2(px + 1, py + 1), ImVec2(px + SB_W - 1, py + 150),
        u32(P.accent, 0.10), u32(P.accent, 0.10), u32(P.accent, 0), u32(P.accent, 0))
    dl:AddRect(ImVec2(px, py), ImVec2(px + SB_W, py + H - SB_X * 2), u32(P.border, 0.8), Ui.r(14), nil, 1)

    dragArea("##drag_logo", SB_X, SB_X, SB_W, 66, winPos)
    local lx, ly = px + 14, py + 14
    for i = 6, 1, -1 do
        dl:AddRect(ImVec2(lx - i, ly - i), ImVec2(lx + 36 + i, ly + 36 + i), u32(P.accent, 0.03 * S.glow[0] * (7 - i)), 10 + i, nil, 1.5)
    end
    dl:AddRectFilled(ImVec2(lx, ly), ImVec2(lx + 36, ly + 36), u32(P.accent, 0.22), 10)
    if hubLogoTexture then
        dl:AddImageRounded(hubLogoTexture, ImVec2(lx, ly), ImVec2(lx + 36, ly + 36),
            ImVec2(0, 0), ImVec2(1, 1), 0xFFFFFFFF, 10)
    else
        drawFishIcon(dl, lx + 18, ly + 18, { 1.0, 0.45, 0.48 })
    end
    dl:AddRect(ImVec2(lx, ly), ImVec2(lx + 36, ly + 36), u32(P.accent, 0.85), 10, nil, 1.2)
    text(dl, lx + 46, ly + 2, u32(P.text), "SofterRadmira", Fonts.bold)
    text(dl, lx + 46, ly + 21, u32(P.dim), u8("Hub  v" .. VERSION), Fonts.smallBold)

    -- ���������
    local navY = 78
    local navAvail = (SB_X + H - SB_X * 2 - 174) - navY - 6
    local rowH = math.max(26, math.min(32, math_floor(navAvail / math.max(#Tabs, 1))))
    -- список вкладок в прокручиваемой области (колесо мыши над списком)
    imgui.SetCursorPos(ImVec2(SB_X + 10, navY))
    imgui.BeginChild("##nav_scroll", ImVec2(SB_W - 20, navAvail), false, imgui.WindowFlags.NoScrollbar)
    do
    local dl = imgui.GetWindowDrawList()
    local cwp = imgui.GetWindowPos()
    for i, tab in ipairs(Tabs) do
        imgui.SetCursorPos(ImVec2(0, (i - 1) * rowH))
        imgui.InvisibleButton("##nav" .. i, ImVec2(SB_W - 20, rowH))
        local hovered = imgui.IsItemHovered()
        if imgui.IsItemClicked() then State.tab = i end
        local mn = imgui.GetItemRectMin()
        local active = (i == State.tab)
        local x1, y1, x2, y2 = mn.x, mn.y, mn.x + SB_W - 20, mn.y + rowH
        if active then
            dl:AddRectFilledMultiColor(ImVec2(x1, y1), ImVec2(x2, y2),
                u32(P.accent, 0.30), u32(P.accent, 0.06), u32(P.accent, 0.06), u32(P.accent, 0.30))
            dl:AddRectFilled(ImVec2(x1, y1 + (rowH - 16) * 0.5), ImVec2(x1 + 3, y2 - (rowH - 16) * 0.5), u32(P.accent), 2)
        elseif hovered then
            dl:AddRectFilled(ImVec2(x1, y1), ImVec2(x2, y2), u32(P.cardHi, 0.6), Ui.r(10))
        end
        local col = active and P.text or (hovered and P.text or P.muted)
        drawNavIcon(dl, tab[3], x1 + 24, y1 + rowH * 0.5, active and P.accent or col)
        text(dl, x1 + 46, y1 + (rowH - 18) * 0.5, u32(col), u8(tab[1]), Fonts.bold)
        -- ��������� ����������� ������
        if (i == TAB_FISH and bot.on) or (i == TAB_TRUCK and truck.enabled)
            or (i == TAB_TRAIN and trainbot.enabled) or (i == TAB_OHOTA and Ohota.enabled)
            or (i == TAB_SVALKA and svalka.active[0]) or (i == TAB_CASE and caseCatcher.enabled[0]) or (i == TAB_SCHOOL and shkola.enabled[0])
            or (i == TAB_SIM and ezsim.enabled) or (i == TAB_MET and metsearch.enabled)
            or (i == TAB_UGON and ugon.armed) or (i == TAB_MOTO and moto.enabled) or (i == TAB_CARS and RadmirCars.whActive()) then
            dl:AddCircleFilled(ImVec2(x2 - 14, y1 + rowH * 0.5), 3.5 + 0.8 * math_sin(now() * 4), u32(P.success), 12)
        end
    end

    local sy, smax = imgui.GetScrollY(), imgui.GetScrollMaxY()
    -- при смене вкладки (например, с главной) прокручиваем список к активной
    if State.navTab ~= State.tab then
        State.navTab = State.tab
        local ty = (State.tab - 1) * rowH
        if ty < sy then imgui.SetScrollY(ty)
        elseif ty + rowH > sy + navAvail then imgui.SetScrollY(ty + rowH - navAvail) end
    end
    if smax > 0 then
        local fw = SB_W - 20
        -- затухание краёв, если есть что листать
        if sy > 1 then
            dl:AddRectFilledMultiColor(ImVec2(cwp.x, cwp.y), ImVec2(cwp.x + fw, cwp.y + 18),
                u32(P.card, 0.95), u32(P.card, 0.95), u32(P.card, 0), u32(P.card, 0))
        end
        if sy < smax - 1 then
            dl:AddRectFilledMultiColor(ImVec2(cwp.x, cwp.y + navAvail - 18), ImVec2(cwp.x + fw, cwp.y + navAvail),
                u32(P.card, 0), u32(P.card, 0), u32(P.card, 0.95), u32(P.card, 0.95))
        end
        -- тонкий ползунок
        local thumbH = math.max(20, navAvail * navAvail / (navAvail + smax))
        local thumbY = cwp.y + (navAvail - thumbH) * (sy / smax)
        dl:AddRectFilled(ImVec2(cwp.x + fw - 3, thumbY), ImVec2(cwp.x + fw - 1, thumbY + thumbH), u32(P.muted, 0.45), 1)
    end
    end
    imgui.EndChild()

    -- ���� ���������� ������� ������� (������ �� ����)
    local running = runningModule()
    local cur = currentModule()
    local bx, by = px + 10, py + H - SB_X * 2 - 174
    dl:AddRectFilled(ImVec2(bx, by), ImVec2(bx + SB_W - 20, by + 164), u32(P.bg, 0.7), 12)
    dl:AddRect(ImVec2(bx, by), ImVec2(bx + SB_W - 20, by + 164),
        u32(running and P.accent or P.border, running and 0.5 or 0.7), 12, nil, 1)
    local pulse = running and (1.2 * math_sin(now() * 4)) or 0
    dl:AddCircleFilled(ImVec2(bx + 18, by + 22), 4.5 + pulse, u32(running and P.success or P.dim), 14)
    text(dl, bx + 32, by + 13, u32(P.text), u8(running and ru("Работает") or ru("Не активен")), Fonts.bold)
    local shown = running or cur
    text(dl, bx + 14, by + 36, u32(P.muted), u8(MODULE_NAMES[shown]), Fonts.smallBold)
    local info
    if shown == "fish" then
        info = bot.on and (fmtTime(runTime()) .. "   |   " .. "\243\235\238\226: " .. stats.catches) or "\208\251\225\224\235\234\224"
    elseif shown == "truck" then
        info = truck.enabled and ru("Идёт поиск заказа...") or ru("Дальнобойщик")
    elseif shown == "svalka" then
        info = ru("Метки предметов на свалке")
    else
        info = ru("Выберите модуль")
    end
    if shown == "school" then info = ru("Автотанцы") end
    if shown == "cars" then info = RadmirCars.infoText() end
    if shown == "sim" then info = ru("Перебор номеров") end
    if shown == "ugon" then info = ru("Ждём код Hacking") end
    if shown == "moto" then info = ru("Отправка пакетов") end
    if shown == "met" then info = ru("Поиск кладов") end
    if shown == "train" then info = ru("Автопилот машиниста") end
    if shown == "hunt" then info = "\204\238\228\243\235\252 \238\245\238\242\251" end
    if running then text(dl, bx + 14, by + 54, u32(P.dim), u8(info), Fonts.smallBold) end

    imgui.SetCursorScreenPos(ImVec2(bx + 12, by + 74))
    if Ui.button("toggle", running and ru("Остановить") or ru("Запустить"), SB_W - 44, 40, running and "danger" or "accent") then
        if running == "met" then metsearch.stop()
        elseif cur == "met" and not running then metsearch.start()
        elseif running == "sim" then ezsim.stop()
        elseif cur == "sim" and not running then ezsim.start()
        elseif running == "school" then shkola.enabled[0] = false
        elseif cur == "school" and not running then shkola.enabled[0] = true
        elseif running == "case" then caseCatcher.enabled[0] = false
        elseif cur == "case" and not running then caseCatcher.enabled[0] = true
        elseif running == "fish" then stopBot()
        elseif running == "truck" then stopTrucking()
        elseif running == "train" then toggleTrain()
        elseif running == "hunt" then toggleOhota()
        elseif running == "svalka" then svalka.toggle()
        elseif running == "ugon" then ugon.disarm()
        elseif cur == "ugon" and not running then ugon.arm()
        elseif running == "moto" then moto.set(false)
        elseif cur == "moto" and not running then moto.set(true)
        elseif running == "cars" then RadmirCars.setWh(false)
        elseif cur == "truck" then startTrucking()
        elseif cur == "train" then toggleTrain()
        elseif cur == "hunt" then toggleOhota()
        elseif cur == "svalka" then svalka.toggle()
        elseif cur == "cars" then RadmirCars.setWh(true)
        else startBot() end
    end
    text(dl, bx + 14, by + 126, u32(P.dim), u8(keyNames[S.menuKey[0] + 1] .. ru(" — открыть меню")), Fonts.smallBold)
    text(dl, bx + 14, by + 142, u32(P.dim), u8("/sfradmira  |  /fb"), Fonts.smallBold)
end

local function renderTopbar(winPos, winSize)
    local dl = imgui.GetWindowDrawList()
    local tab = Tabs[State.tab]

    dragArea("##drag_top", CONTENT_X, 0, W - CONTENT_X - 120, TOP_H, winPos)

    text(dl, winPos.x + CONTENT_X, winPos.y + 12, u32(P.text), u8(tab[1]), Fonts.heading)
    text(dl, winPos.x + CONTENT_X, winPos.y + 38, u32(P.dim), u8(tab[2]), Fonts.smallBold)

    local cx, cy = winPos.x + winSize.x - 16 - 32, winPos.y + 14
    imgui.SetCursorScreenPos(ImVec2(cx, cy))
    imgui.InvisibleButton("##close", ImVec2(32, 32))
    local hov = imgui.IsItemHovered()
    dl:AddRectFilled(ImVec2(cx, cy), ImVec2(cx + 32, cy + 32), hov and u32(P.danger, 0.2) or u32(P.cardHi, 0.6), 9)
    drawClose(dl, cx + 16, cy + 16, 32, hov and P.danger or P.muted)
    if imgui.IsItemClicked() then State.window[0] = false end

    local running = runningModule()
    local label = u8(running and (ru("Работает: ") .. MODULE_NAMES[running]) or ru("Ожидание"))
    local chipW = textWidth(label, Fonts.smallBold) + 38
    local chipX = cx - 10 - chipW
    local chipY = winPos.y + 17
    local chipCol = running and P.success or P.dim
    dl:AddRectFilled(ImVec2(chipX, chipY), ImVec2(chipX + chipW, chipY + 26), u32(chipCol, 0.14), 13)
    dl:AddRect(ImVec2(chipX, chipY), ImVec2(chipX + chipW, chipY + 26), u32(chipCol, 0.4), 13, nil, 1)
    dl:AddCircleFilled(ImVec2(chipX + 14, chipY + 13), 3.5, u32(chipCol), 12)
    text(dl, chipX + 26, chipY + 6, u32(running and P.success or P.muted), label, Fonts.smallBold)

    dl:AddLine(ImVec2(winPos.x + CONTENT_X, winPos.y + TOP_H), ImVec2(winPos.x + winSize.x - 16, winPos.y + TOP_H),
        u32(P.border, 0.6), 1)
end

local function renderMain()
    Ui.tickAccent()
    local display = imgui.GetIO().DisplaySize
    imgui.SetNextWindowSize(ImVec2(W, H), Cond.Always)
    if State.dragPos then
        imgui.SetNextWindowPos(State.dragPos, Cond.Always)
    else
        imgui.SetNextWindowPos(ImVec2(display.x * 0.5, display.y * 0.5), Cond.Always, ImVec2(0.5, 0.5))
    end

    imgui.PushStyleColor(imgui.Col.WindowBg, ImVec4(0, 0, 0, 0))
    imgui.PushStyleColor(imgui.Col.Border, ImVec4(0, 0, 0, 0))
    imgui.PushStyleColor(imgui.Col.ChildBg, ImVec4(0, 0, 0, 0))
    imgui.PushStyleVarFloat(imgui.StyleVar.WindowRounding, Ui.r(16))
    imgui.PushStyleVarFloat(imgui.StyleVar.WindowBorderSize, 0)
    imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, ImVec2(0, 0))

    imgui.Begin("##softerradmira_fish", State.window,
        imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoResize +
        imgui.WindowFlags.NoCollapse + imgui.WindowFlags.NoScrollbar)

    local winPos = imgui.GetWindowPos()
    local winSize = imgui.GetWindowSize()
    local dl = imgui.GetWindowDrawList()

    dl:AddRectFilled(winPos, ImVec2(winPos.x + winSize.x, winPos.y + winSize.y), u32(P.bg, S.opacity[0]), Ui.r(16))
    dl:AddRectFilledMultiColor(ImVec2(winPos.x + 2, winPos.y + 2), ImVec2(winPos.x + winSize.x - 2, winPos.y + 160),
        u32(P.accent, 0.07 * S.opacity[0]), u32(P.accent, 0.03 * S.opacity[0]), u32(P.accent, 0), u32(P.accent, 0))
    dl:AddRect(winPos, ImVec2(winPos.x + winSize.x, winPos.y + winSize.y), u32(P.border, 0.8), Ui.r(16), nil, 1)
    dl:AddRectFilledMultiColor(ImVec2(winPos.x + 20, winPos.y), ImVec2(winPos.x + winSize.x - 20, winPos.y + 2),
        u32(P.accent, 0), u32(P.accent, 1), u32(P.accent, 1), u32(P.accent, 0))

    Ui.drawParticles(dl, winPos.x, winPos.y, winSize.x, winSize.y)
    Ui.drawShimmer(dl, winPos.x, winPos.y, winSize.x)

    renderSidebar(winPos)
    renderTopbar(winPos, winSize)

    imgui.SetCursorPos(ImVec2(CONTENT_X, TOP_H + 10))
    imgui.BeginChild("##content", ImVec2(W - CONTENT_X - 14, H - TOP_H - 10 - 14), false)
    local w = imgui.GetContentRegionAvail().x - 4
    if State.tab == TAB_HOME then
        renderHome(w)
    elseif State.tab == TAB_FISH then
        renderBot(w)
    elseif State.tab == TAB_TRUCK then
        renderTruck(w)
    elseif State.tab == TAB_LOOK then
        renderInterface(w)
    elseif State.tab == TAB_SET then
        renderScript(w)
    elseif State.tab == TAB_OHOTA then
        renderOhota(w)
    elseif State.tab == TAB_SVALKA then
        svalka.render(w)
    elseif State.tab == TAB_CASE then
        renderCase(w)
    elseif State.tab == TAB_SCHOOL then
        shkola.render(w)
    elseif State.tab == TAB_SIM then
        ezsim.render(w)
    elseif State.tab == TAB_MET then
        metsearch.render(w)
    elseif State.tab == TAB_UGON then
        ugon.render(w)
    elseif State.tab == TAB_MOTO then
        moto.render(w)
    elseif State.tab == TAB_CARS then
        RadmirCars.render(w)
    else
        renderTrain(w)
    end
    imgui.EndChild()

    imgui.End()
    imgui.PopStyleVar(3)
    imgui.PopStyleColor(3)
end

--================= ����������� � HUD =================--
function Notifications.render()
    if #Notifications.items == 0 then return end
    local t = now()
    local NW, NH, gap, pad = 300, 60, 8, 14
    local display = imgui.GetIO().DisplaySize
    local winH = #Notifications.items * NH + (#Notifications.items - 1) * gap + pad * 2

    imgui.SetNextWindowPos(ImVec2(display.x - NW - pad * 2 - 14, display.y - winH - 14), Cond.Always)
    imgui.SetNextWindowSize(ImVec2(NW + pad * 2, winH), Cond.Always)
    imgui.PushStyleColor(imgui.Col.WindowBg, ImVec4(0, 0, 0, 0))
    imgui.PushStyleColor(imgui.Col.Border,  ImVec4(0, 0, 0, 0))
    imgui.Begin("##sr_notif", nil,
        imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoResize + imgui.WindowFlags.NoMove +
        imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoScrollWithMouse + imgui.WindowFlags.NoInputs +
        imgui.WindowFlags.NoBringToFrontOnFocus)

    local dl = imgui.GetWindowDrawList()
    local origin = imgui.GetCursorScreenPos()

    for i = #Notifications.items, 1, -1 do
        local n = Notifications.items[i]
        local age = t - n.createdAt
        if age >= Notifications.duration then
            table.remove(Notifications.items, i)
        else
            local alpha
            if age < 0.35 then alpha = age / 0.35
            elseif age > Notifications.duration - 0.45 then alpha = (Notifications.duration - age) / 0.45
            else alpha = 1 end
            alpha = clamp(alpha, 0, 1)

            local slide = (1 - alpha) * 60
            if age < 0.4 then
                local tt = age / 0.4
                slide = (1 - tt) * (1 - tt) * 80
            end

            local x, y = origin.x + slide, origin.y + (i - 1) * (NH + gap)
            local ac = Notifications.color(n.kind)

            dl:AddRectFilled(ImVec2(x, y), ImVec2(x + NW, y + NH), u32(P.card, 0.95 * alpha), 10)
            dl:AddRect(ImVec2(x, y), ImVec2(x + NW, y + NH), u32(P.border, alpha), 10, nil, 1)
            dl:AddRectFilled(ImVec2(x + 1, y + 10), ImVec2(x + 4, y + NH - 10), u32(ac, alpha), 2)
            dl:AddCircleFilled(ImVec2(x + 22, y + NH * 0.5), 4, u32(ac, alpha), 12)
            text(dl, x + 36, y + 12, u32(P.text, alpha), u8(n.title), Fonts.bold)
            if n.description ~= "" then
                text(dl, x + 36, y + 32, u32(P.muted, alpha), u8(n.description), Fonts.smallBold)
            end
        end
    end

    imgui.End()
    imgui.PopStyleColor(2)
end

local function renderHud()
    local display = imgui.GetIO().DisplaySize
    local HW, HH = 280, 38
    local x
    if S.hudPos[0] == 1 then x = 14
    elseif S.hudPos[0] == 2 then x = display.x - HW - 14
    else x = (display.x - HW) * 0.5 end

    imgui.SetNextWindowPos(ImVec2(x, 14), Cond.Always)
    imgui.SetNextWindowSize(ImVec2(HW, HH), Cond.Always)
    imgui.PushStyleColor(imgui.Col.WindowBg, ImVec4(0, 0, 0, 0))
    imgui.PushStyleColor(imgui.Col.Border, ImVec4(0, 0, 0, 0))
    imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, ImVec2(0, 0))
    imgui.Begin("##sr_hud", nil,
        imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoResize + imgui.WindowFlags.NoMove +
        imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoInputs + imgui.WindowFlags.NoBringToFrontOnFocus)

    local dl = imgui.GetWindowDrawList()
    local p = imgui.GetWindowPos()
    dl:AddRectFilled(p, ImVec2(p.x + HW, p.y + HH), u32(P.bg, 0.88), 12)
    dl:AddRectFilledMultiColor(ImVec2(p.x + 1, p.y + 1), ImVec2(p.x + HW - 1, p.y + HH - 1),
        u32(P.accent, 0.16), u32(P.accent, 0.02), u32(P.accent, 0.02), u32(P.accent, 0.16))
    dl:AddRect(p, ImVec2(p.x + HW, p.y + HH), u32(P.accent, 0.5), 12, nil, 1)
    dl:AddCircleFilled(ImVec2(p.x + 18, p.y + HH * 0.5), 4 + 1.2 * math_sin(now() * 4), u32(P.success), 14)
    dl:AddRectFilled(ImVec2(p.x + 28, p.y + 5), ImVec2(p.x + HW - 6, p.y + HH - 5), u32(P.bg, 0.96), 5)
    if bot.on then
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("Рыбалка")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted),
            u8(ru("Улов: ") .. stats.catches .. "  |  " .. fmtTime(runTime())), Fonts.smallBold)
    elseif truck.enabled then
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("Дальнобойщик")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted), u8(ru("Поиск заказа...")), Fonts.smallBold)
    elseif trainbot.enabled then
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("Поезд")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted),
            u8(trainbot.station ~= "" and trainbot.station or ru("Автопилот активен")), Fonts.smallBold)
    elseif ezsim.enabled then
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("SIM-карта")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted), u8(ru("Отправлено: ") .. ezsim.sent), Fonts.smallBold)
    elseif metsearch.enabled then
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("Металлопоиск")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted),
            u8(ru("Сигнал: ") .. metsearch.sig() .. "  |  " .. ru("Клады: ") .. metsearch.dug), Fonts.smallBold)
    elseif svalka.active[0] then
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("Свалка")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted), u8(ru("Метки предметов включены")), Fonts.smallBold)
    else
        text(dl, p.x + 32, p.y + 11, u32(P.text), u8(ru("Охота")), Fonts.bold)
        text(dl, p.x + 104, p.y + 13, u32(P.muted), u8(ru("Метки, прицел и утилиты")), Fonts.smallBold)
    end

    imgui.End()
    imgui.PopStyleVar(1)
    imgui.PopStyleColor(2)
end

imgui.OnFrame(
    function() return S.notifs[0] and #Notifications.items > 0 end,
    function(frame)
        frame.HideCursor = true
        Notifications.render()
    end
)

imgui.OnFrame(
    function() return State.window[0] and not isPauseMenuActive() end,
    function(frame)
        frame.HideCursor = false
        renderMain()
    end
)

imgui.OnFrame(
    function() return S.hud[0] and (bot.on or truck.enabled or trainbot.enabled or Ohota.enabled or svalka.active[0] or ezsim.enabled or metsearch.enabled) and not isPauseMenuActive() end,
    function(frame)
        frame.HideCursor = true
        renderHud()
    end
)

imgui.OnFrame(
    function()
        return S.ugonPanel[0] and (ugon.armed or ugonLog.hackAt ~= nil or #ugonLog.session > 0)
            and not isPauseMenuActive()
    end,
    function(frame)
        frame.HideCursor = true
        ugonLog.renderPanel()
    end
)

imgui.OnFrame(
    function() return Ohota.enabled and #ohotaTextQueue > 0 and not isPauseMenuActive() end,
    function(frame)
        frame.HideCursor = true
        local dl = imgui.GetBackgroundDrawList()
        local display = imgui.GetIO().DisplaySize
        local screenWidth, screenHeight = getScreenResolution()
        for _, item in ipairs(ohotaTextQueue) do
            local color = item.color
            local alpha = bit.band(bit.rshift(color, 24), 0xFF) / 255
            local red = bit.band(bit.rshift(color, 16), 0xFF) / 255
            local green = bit.band(bit.rshift(color, 8), 0xFF) / 255
            local blue = bit.band(color, 0xFF) / 255
            local imguiColor = imgui.ColorConvertFloat4ToU32(ImVec4(red, green, blue, alpha))
            text(dl, item.x * display.x / screenWidth, item.y * display.y / screenHeight,
                imguiColor, item.label, Fonts.smallBold)
        end
    end
)

imgui.OnInitialize(function()
    imgui.GetIO().IniFilename = nil
    local logoPath = getWorkingDirectory() .. "\\SofterRadmiraHub_logo.png"
    hubLogoTexture = imgui.CreateTextureFromFile(logoPath)
    if not hubLogoTexture then
        print("[SofterRadmira Hub] Failed to load logo image: " .. logoPath)
    end

    local fonts = imgui.GetIO().Fonts
    local winFonts = getFolderPath(0x14) .. "\\"
    local cyrillic = fonts:GetGlyphRangesCyrillic()

    local function load(path, size)
        if not doesFileExist(path) then return end
        local ok, f = pcall(function() return fonts:AddFontFromFileTTF(path, size, nil, cyrillic) end)
        if ok and f then return f end
    end

    local families = {
        { "Segoe UI", "segoeui.ttf", "segoeuib.ttf" },
        { "Arial", "arial.ttf", "arialbd.ttf" },
        { "Tahoma", "tahoma.ttf", "tahomabd.ttf" },
        { "Verdana", "verdana.ttf", "verdanab.ttf" },
        { "Calibri", "calibri.ttf", "calibrib.ttf" },
        { "Trebuchet MS", "trebuc.ttf", "trebucbd.ttf" },
        { "Consolas", "consola.ttf", "consolab.ttf" },
        { "Comic Sans", "comic.ttf", "comicbd.ttf" },
    }
    Fonts.sets = {}
    for _, fam in ipairs(families) do
        local reg, bld = winFonts .. fam[2], winFonts .. fam[3]
        local body = load(reg, 15)
        if body then
            Fonts.sets[#Fonts.sets + 1] = {
                name = fam[1], body = body,
                bold = load(bld, 15) or body,
                smallBold = load(bld, 12) or load(reg, 12) or body,
                heading = load(bld, 20) or load(reg, 20) or body,
            }
        end
    end
    if #Fonts.sets == 0 then
        local d = fonts:AddFontDefault()
        Fonts.sets[1] = { name = "Default", body = d, bold = d, smallBold = d, heading = d }
    end
    Ui.fontNames = {}
    for i, set in ipairs(Fonts.sets) do Ui.fontNames[i] = set.name end
    Ui.fontItems = imgui.new["const char*"][#Ui.fontNames](Ui.fontNames)
    S.fontFamily[0] = Ui.fontIndex(cs.FontName)
    Ui.applyFont()

    imgui.SwitchContext()
    local style = imgui.GetStyle()
    style.WindowRounding = 16
    style.ChildRounding  = 8
    style.FrameRounding  = 6
    style.PopupRounding  = 8
    style.ScrollbarRounding = 6
    style.GrabRounding   = 6
    style.ItemSpacing    = ImVec2(8, 0)
    style.ScrollbarSize  = 6
    style.Colors[imgui.Col.ScrollbarBg]          = ImVec4(0, 0, 0, 0)
    style.Colors[imgui.Col.ScrollbarGrab]        = ImVec4(P.border[1], P.border[2], P.border[3], 0.6)
    style.Colors[imgui.Col.ScrollbarGrabHovered] = ImVec4(P.borderHi[1], P.borderHi[2], P.borderHi[3], 1)
    style.Colors[imgui.Col.ScrollbarGrabActive]  = ImVec4(P.accent[1], P.accent[2], P.accent[3], 1)
    style.Colors[imgui.Col.FrameBg]              = ImVec4(P.cardHi[1], P.cardHi[2], P.cardHi[3], 1)
    style.Colors[imgui.Col.FrameBgHovered]       = ImVec4(P.borderHi[1], P.borderHi[2], P.borderHi[3], 1)
    style.Colors[imgui.Col.FrameBgActive]        = ImVec4(P.borderHi[1], P.borderHi[2], P.borderHi[3], 1)
    style.Colors[imgui.Col.SliderGrab]           = ImVec4(P.accent[1], P.accent[2], P.accent[3], 1)
    style.Colors[imgui.Col.SliderGrabActive]     = ImVec4(P.accent[1], P.accent[2], P.accent[3], 1)
    style.Colors[imgui.Col.PopupBg]              = ImVec4(P.card[1], P.card[2], P.card[3], 1)
    style.Colors[imgui.Col.Header]               = ImVec4(P.accent[1], P.accent[2], P.accent[3], 0.25)
    style.Colors[imgui.Col.HeaderHovered]        = ImVec4(P.accent[1], P.accent[2], P.accent[3], 0.35)
    style.Colors[imgui.Col.HeaderActive]         = ImVec4(P.accent[1], P.accent[2], P.accent[3], 0.45)
    style.Colors[imgui.Col.Text]                 = ImVec4(P.text[1], P.text[2], P.text[3], 1)
end)

--================= MAIN =================--
svalka.updater = {
    apiUrl = "https://api.github.com/repos/lunguvictor/SofterRadmiraHub/commits/main",
    rawUrl = "https://raw.githubusercontent.com/lunguvictor/SofterRadmiraHub/",
    status = require("moonloader").download_status,
    apiTempPath = getWorkingDirectory() .. "\\SofterRadmiraHub.commit.tmp",
    tempPath = getWorkingDirectory() .. "\\SofterRadmiraHub.update.tmp",
    targetPath = nil,
    inProgress = false,
    startedAt = 0,
    message = ru("Автопроверка при запуске"),
}

local function openHubUpdateFile(path)
    for attempt = 1, 10 do
        if not svalka.updater.inProgress then return nil end
        local file = io.open(path, "rb")
        if file then return file end
        wait(100)
    end
end

local function failHubUpdate(message, logMessage)
    svalka.updater.inProgress = false
    svalka.updater.message = ru(message)
    os.remove(svalka.updater.apiTempPath)
    os.remove(svalka.updater.tempPath)
    print("[SofterRadmira Hub] " .. logMessage)
end

local function downloadHubScript(commitSha)
    svalka.updater.message = ru("Загрузка коммита ") .. commitSha:sub(1, 7)
    local updateUrl = svalka.updater.rawUrl .. commitSha .. "/SofterRadmiraHub.lua"
    downloadUrlToFile(updateUrl, svalka.updater.tempPath, function(id, status)
        if not svalka.updater.inProgress then return end
        if status ~= svalka.updater.status.STATUS_ENDDOWNLOADDATA then return end

        lua_thread.create(function()
            wait(0)
            if not svalka.updater.inProgress then return end

            local updateFile = openHubUpdateFile(svalka.updater.tempPath)
            if not updateFile then
                if not svalka.updater.inProgress then return end
                failHubUpdate("Не удалось прочитать файл обновления", "Failed to read downloaded update")
                return
            end

            local updatedCode = updateFile:read("*a")
            updateFile:close()
            if not updatedCode or not updatedCode:find('script_name("SofterRadmira Hub")', 1, true) then
                failHubUpdate("В репозитории нет корректного файла Hub", "GitHub file is not a valid Hub script")
                return
            end

            local currentFile = io.open(svalka.updater.targetPath, "rb")
            if not currentFile then
                failHubUpdate("Не удалось прочитать текущий файл Hub", "Failed to read the installed Hub script")
                return
            end
            local currentCode = currentFile:read("*a")
            currentFile:close()
            if currentCode == updatedCode then
                os.remove(svalka.updater.tempPath)
                svalka.updater.inProgress = false
                svalka.updater.message = ru("Установлен актуальный файл")
                return
            end

            if ffi.C.MoveFileExA(svalka.updater.tempPath, svalka.updater.targetPath, 1) == 0 then
                failHubUpdate("Не удалось установить обновление", "Failed to replace the installed Hub script")
                return
            end
            svalka.updater.inProgress = false
            sampAddChatMessage("{FF3844}[SofterRadmira] {FFFFFF}" .. ru("Обновление установлено. Перезапуск Hub..."), -1)
            thisScript():reload()
        end)
    end)
end

svalka.checkUpdate = function()
    if svalka.updater.inProgress then return end
    svalka.updater.inProgress = true
    svalka.updater.startedAt = os.time()
    svalka.updater.message = ru("Проверка GitHub...")
    svalka.updater.targetPath = thisScript().path
    os.remove(svalka.updater.apiTempPath)
    os.remove(svalka.updater.tempPath)

    local nonce = tostring(os.time()) .. tostring(getGameTimer())
    local commitApiUrl = svalka.updater.apiUrl .. "?t=" .. nonce
    downloadUrlToFile(commitApiUrl, svalka.updater.apiTempPath, function(id, status)
        if not svalka.updater.inProgress then return end
        if status ~= svalka.updater.status.STATUS_ENDDOWNLOADDATA then return end

        lua_thread.create(function()
            wait(0)
            if not svalka.updater.inProgress then return end

            local apiFile = openHubUpdateFile(svalka.updater.apiTempPath)
            if not apiFile then
                if not svalka.updater.inProgress then return end
                failHubUpdate("Не удалось прочитать ответ GitHub", "Failed to read the GitHub commit response")
                return
            end
            local apiResponse = apiFile:read("*a")
            apiFile:close()
            os.remove(svalka.updater.apiTempPath)

            local ok, commitData = pcall(decodeJson, apiResponse)
            local commitSha = ok and type(commitData) == "table" and commitData.sha or nil
            if type(commitSha) ~= "string" or #commitSha ~= 40 or not commitSha:match("^[%da-fA-F]+$") then
                failHubUpdate("Не удалось получить SHA коммита GitHub", "GitHub did not return a valid commit SHA")
                return
            end

            downloadHubScript(commitSha)
        end)
    end)
end
local function toggleMenu() State.window[0] = not State.window[0] end
local function hotkeyAvailable() return not isPauseMenuActive() and not sampIsChatInputActive() and not sampIsDialogActive() end

function main()
    if not isSampLoaded() then return end
    while not isSampAvailable() do wait(100) end

    S.telegram.start()

    sampRegisterChatCommand("fish", toggleMenu)
    local openHubMenu = function()
        -- ��������� ����� ���� �� �������, ��� ����� ����� ��� ������
        if State.window[0] then
            State.window[0] = false
        else
            State.tab = TAB_HOME
            State.window[0] = true
        end
    end
    sampRegisterChatCommand("sfradmira", openHubMenu)
    sampRegisterChatCommand("sfradmria", openHubMenu)
    sampRegisterChatCommand("fb", toggleBot)
    sampRegisterChatCommand("truck", function()
        State.tab = TAB_TRUCK
        State.window[0] = true
    end)
    sampRegisterChatCommand("msh", toggleTrain)
    sampRegisterChatCommand("trdebug", function()
        trainbot.debug = not trainbot.debug
        sampAddChatMessage("{FF3844}[TrainBot] {FFFFFF}debug: " .. tostring(trainbot.debug) .. " (moonloader.log)", -1)
    end)
    sampRegisterChatCommand("train", function()
        State.tab = TAB_TRAIN
        State.window[0] = true
    end)
    sampRegisterChatCommand("les", function()
        State.tab = TAB_OHOTA
        State.window[0] = true
    end)
    sampRegisterChatCommand("ohota", toggleOhota)
    sampRegisterChatCommand("case", function()
        State.tab = TAB_CASE
        State.window[0] = true
    end)
    sampRegisterChatCommand("school", shkola.toggle)
    sampRegisterChatCommand("ezsim", ezsim.toggle)
    sampRegisterChatCommand("ugon", ugon.arm)
    sampRegisterChatCommand("ugonadd", ugonLog.command)
    sampRegisterChatCommand("moto", moto.toggle)
    sampRegisterChatCommand("met", metsearch.toggle)
    sampRegisterChatCommand("metp", metsearch.addPoint)
    sampRegisterChatCommand("metclear", metsearch.clear)
    sampRegisterChatCommand("metdebug", metsearch.toggleDebug)
    RadmirCars.init()
    sampRegisterChatCommand(svalka.command, svalka.showPage)
    sampRegisterChatCommand("svprice", svalka.togglePrices)

    sampAddChatMessage("{FF3844}[SofterRadmira] {FFFFFF}" .. ru("Hub запущен 6.2 . Меню: ") .. keyNames[S.menuKey[0] + 1] .. ru(" или /sfradmira"), -1)
    if S.autoUpdate[0] then
        svalka.checkUpdate()
    end

    while true do
        wait(0)

        if svalka.updater.inProgress and os.time() - svalka.updater.startedAt > 30 then
            svalka.updater.inProgress = false
            svalka.updater.message = ru("Не удалось получить обновление за 30 секунд")
            os.remove(svalka.updater.apiTempPath)
            os.remove(svalka.updater.tempPath)
            print("[SofterRadmira Hub] GitHub update download timed out")
        end

        if bot.on and S.watchdog[0] then
            local limit = (bot.state == 1 and S.t1[0]) or (bot.state == 2 and S.t2[0]) or (bot.state == 3 and S.t3[0])
            if limit and os.time() - bot.timer > limit then
                stats.restarts = stats.restarts + 1
                pushLog(ru("Перезапуск после зависания"), "muted")
                fishRestart()
            end
        end

        trainbot.update()

        if svalka.active[0] then
            svalka.drawObjects()
        end

        if Ohota.enabled then
            local chars = {}
            if Ohota.wh[0] or Ohota.dead[0] or Ohota.clear[0] or Ohota.aim[0] or Ohota.tracers[0] then
                chars = getAllChars()
            end
            ohotaCleanStillAnimals(chars)
            ohotaUpdateAim(chars)
            ohotaUpdateDeadAnimals(chars)
            ohotaDrawAnimals(chars)
            ohotaDrawTracers(chars)
        end

        if dirty and os.clock() - lastSave > 1 then save_config() end
        if ohotaDirty and os.clock() - ohotaLastSave > 1 then saveOhotaConfig() end

        RadmirCars.update()
        caseCatcher.update()
        ezsim.update()
        moto.update()
        ugonLog.update()

        if hotkeyAvailable() and isKeyDown(vkeys.VK_CONTROL) and wasKeyPressed(vkeys.VK_B) then
            State.tab = TAB_SVALKA
            State.window[0] = not State.window[0]
        end
        if hotkeyAvailable() and isKeyJustPressed(menuKeyCode()) then
            toggleMenu()
        end
    end
end

function onScriptTerminate(scr, quitGame)
    if scr == thisScript() then
        trainbot.stop()
        trainbot.releaseKeys()
        Ohota.autoYClicker:Stop()
        Ohota.enabled = false
        if shkola then shkola.enabled[0] = false end
        if ezsim then ezsim.enabled = false end
        if moto then moto.enabled = false end
        if metsearch then metsearch.enabled = false; metsearch.stopWalk() end
        if dirty then save_config() end
        if ohotaDirty then saveOhotaConfig() end
        if RadmirCars then RadmirCars.shutdown() end
    end
end
