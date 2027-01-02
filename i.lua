-- i.lua — загрузчик программ из приватного репозитория GitHub.
--   /tmp/i <программа> [аргументы программы]
-- Токен загрузчик спросит сам, на экране вместо него звёздочки.
-- Можно и по-старому: /tmp/i <программа> <токен> [аргументы] (так работает автозапуск).
-- Программа скачивается прямо в память и на диск не пишется.
-- Перед запуском из /home удаляется всё, что этой программе не нужно.
-- Сам загрузчик удаляет себя сразу после запуска.

local OWNER, REPO, BRANCH = "NazzLin", "OpenComputers", "main"
local LOADER_URL = "https://raw.githubusercontent.com/NazzLin/OpenComputersP/main/i.lua"

local component = require("component")
local computer  = require("computer")
local fs        = require("filesystem")

local args = { ... }

-- 0. сразу убрать с экрана набранную команду (в ней токен)
pcall(function() require("term").clear() end)

-- 1. удалить себя (код уже в памяти)
do
  local self
  local okP, process = pcall(require, "process")
  if okP and process and process.info then
    local okI, info = pcall(process.info)
    if okI and info and info.path then self = info.path end
  end
  self = self or os.getenv("_")
  if self and self ~= "" then
    local okS, shell = pcall(require, "shell")
    if okS and shell and shell.resolve then self = shell.resolve(self) or self end
    if fs.exists(self) and not fs.isDirectory(self) then fs.remove(self) end
  end
end

-- name: какой файл главный, group: какие программы живут на одном ПК (общие настройки)
local PROGS = {
  monitor = { main = "monitor/monitor.lua",      group = "monitor", data = { ["helper.lua"] = "monitor/helper.lua" } },
  helper  = { main = "monitor/flash.lua",        noClean = true },      -- прошивка помощников, чужие файлы не трогает
  schema  = { main = "monitor/schema.lua",       group = "schema" },
  vyvod   = { main = "vyvod/vyvod.lua",          group = "bees", data = { ["recipes.lua"] = "vyvod/recipes.lua" } },
  perekid = { main = "vyvod/perekid.lua",        group = "bees" },
  reactor = { main = "reactor/reactor_gui.lua",  group = "reactor" },
  safari  = { main = "safari/safari.lua",        group = "safari" },
  lovec   = { main = "lovec/lovec.lua",          group = "lovec" },
  stroitel = { main = "stroitel/stroitel.lua",   group = "stroitel" },
  skupka  = { main = "skupka/skupka.lua",        group = "skupka", data = { ["skupka_icons.dat"] = "skupka/skupka_icons.dat" } },
  su57    = { main = "su57/su57.lua",            save = "su57.lua" },   -- только скачать в /home, остальное не трогать
  an225   = { main = "an225/an225.lua",          save = "an225.lua" },
  an225t  = { main = "an225t/an225t.lua",        save = "an225t.lua" },
  buran   = { main = "buran/buran.lua",          save = "buran.lua" },
}
-- что оставить в /home (настройки, иконки, логи). Остальное удаляется.
local KEEP = {
  monitor = { "cfg.lua", "mon_settings.lua", "mon_addr.lua", "layout.lua", "names.txt", "monitor_crash.log" },
  schema  = { "schema_link.txt" },
  bees    = { "vyvod_config.lua", "recipes.lua", "vyvod_log.txt", "vyvod_analiz.txt", "vyvod_otchet.txt",
              "perekid_side.txt" },
  reactor = { "reactor_rods.txt", "reactor_rods2.txt", "reactor_cfg.lua" },
  safari  = { "safari_cfg.lua" },
  lovec   = { "lovec_cfg.lua" },
  stroitel = { "plans", "names.txt" },
  skupka  = { "skupka", "names.txt" },
}

local function usage()
  print("Запуск:  /tmp/i <программа> [аргументы]")
  local n = {}
  for k in pairs(PROGS) do n[#n + 1] = k end
  table.sort(n)
  print("Программы: " .. table.concat(n, ", "))
end

local name = args[1]
local prog = name and PROGS[name]
if not prog then usage() return end

-- второй аргумент — токен, только если он на него похож; иначе это аргумент программы
local function isToken(s)
  return s and (s:match("^github_pat_[%w_]+$") or s:match("^gh%a_%w+$") or #s == 40 and s:match("^%x+$")) and true or false
end
local token, restFrom = nil, 2
if isToken(args[2]) then token, restFrom = args[2], 3 end
local rest = {}
for i = restFrom, #args do rest[#rest + 1] = args[i] end

if not token then
  local term = require("term")
  print("Вставь токен (средняя кнопка мыши или Insert) и нажми Enter.")
  io.write("Токен: ")
  local s = term.read({}, true, nil, "*")
  token = type(s) == "string" and s:gsub("%s+", "") or ""
  if token == "" then print("Токен не введён.") return end
  if not isToken(token) then
    io.stderr:write("Это не похоже на токен GitHub (начинается с github_pat_ или ghp_).\n")
    return
  end
end

if not component.isAvailable("internet") then
  io.stderr:write("Нет интернет-карты\n")
  return
end
local inet = component.internet

-- 2. скачать файл из приватного репозитория (GitHub API, токен в заголовке)
local function open(path)
  local url = "https://api.github.com/repos/" .. OWNER .. "/" .. REPO .. "/contents/" .. path .. "?ref=" .. BRANCH
  local ok, h, err = pcall(inet.request, url, nil, {
    ["Authorization"] = "Bearer " .. token,
    ["Accept"]        = "application/vnd.github.raw",
    ["User-Agent"]    = "oc-loader",
  })
  if not ok then return nil, tostring(h) end
  if not h then return nil, tostring(err) end
  local deadline = computer.uptime() + 30
  while true do
    local c, e = h.finishConnect()
    if c then break end
    if c == nil then
      -- OpenComputers при ошибке HTTP отдаёт вместо текста адрес; код берём из ответа
      local okC, rc = pcall(h.response)
      rc = okC and tonumber(rc) or nil
      h.close()
      if rc == 401 then return nil, "токен неверный или просрочен (HTTP 401)" end
      if rc == 403 then return nil, "у токена нет прав на чтение (HTTP 403)" end
      if rc == 404 then return nil, "токен не видит репозиторий " .. REPO .. " или файла нет (HTTP 404)" end
      if rc then return nil, "GitHub ответил HTTP " .. rc end
      return nil, "GitHub ответил ошибкой (401/403/404): проверь токен — доступ к " .. OWNER .. "/" .. REPO
        .. ", Contents: Read-only. Подробно: " .. tostring(e)
    end
    if computer.uptime() > deadline then h.close() return nil, "нет ответа от GitHub" end
    os.sleep(0.05)
  end
  local okR, code = pcall(h.response)
  code = okR and tonumber(code) or nil
  if code and code ~= 200 then
    h.close()
    if code == 401 then return nil, "токен неверный или просрочен (HTTP 401)" end
    if code == 404 then return nil, "нет доступа к репозиторию или файла " .. path .. " (HTTP 404)" end
    return nil, "HTTP " .. code
  end
  -- читатель по кускам: весь файл целиком в памяти не держим
  -- обрыв — это когда данных нет целую минуту; сама загрузка может идти сколько угодно
  local done, fail, last = false, nil, computer.uptime()
  local function reader()
    if done then return nil end
    while true do
      local chunk, e = h.read(math.huge)
      if chunk == nil then
        done = true h.close()
        if e then fail = tostring(e) end
        return nil
      end
      if #chunk > 0 then last = computer.uptime() return chunk end
      if computer.uptime() > last + 60 then done = true fail = "обрыв загрузки" h.close() return nil end
      os.sleep(0.05)
    end
  end
  return reader, function() return fail end
end

local function fetch(path)
  local rd, err = open(path)
  if not rd then return nil, err end
  local buf = {}
  for chunk in rd do buf[#buf + 1] = chunk end
  if err() then return nil, err() end
  return table.concat(buf)
end

local function need(path)
  local data, err = fetch(path)
  if not data then
    io.stderr:write("Не скачалось " .. path .. ": " .. tostring(err) .. "\n")
    return nil
  end
  return data
end

-- проверить доступ до того, как что-то удалять: открыть главный файл
print("Скачиваю " .. name .. "...")
local mainRd, mainErr = open(prog.main)
if not mainRd then
  io.stderr:write("Не скачалось " .. prog.main .. ": " .. tostring(mainErr) .. "\n")
  return
end

-- программа читает данные из своего файла, поэтому её надо сохранить на диск, а не запускать из памяти
if prog.save then
  local file = "/home/" .. prog.save
  local tmp = file .. ".tmp"
  fs.makeDirectory("/home")
  local bad
  for try = 1, 3 do                        -- оборвалось — качаем заново, до трёх раз
    local f, got, shown, full = nil, 0, 0, false
    f, bad = io.open(tmp, "w")
    full = not f
    while f do
      local chunk = mainRd()
      if not chunk then bad = mainErr() break end
      local ok, e = f:write(chunk)
      if not ok then bad = "не хватает места на диске: " .. tostring(e) full = true break end
      got = got + #chunk
      if got >= shown + 100 * 1024 then shown = got print("  " .. math.floor(got / 1024) .. " КБ") end
    end
    if f then
      local ok, e = f:close()
      if not ok and e then bad = bad or tostring(e) full = true end
    end
    if not bad or full or try == 3 then break end
    print("Оборвалось на " .. math.floor(got / 1024) .. " КБ, пробую ещё раз...")
    os.sleep(3)
    local rd, err = open(prog.main)
    if rd then mainRd, mainErr = rd, err
    else mainRd, mainErr = function() end, function() return err end end
  end
  if bad then
    fs.remove(tmp)
    io.stderr:write("Не сохранилось: " .. tostring(bad) .. "\n")
    return
  end
  fs.remove(file)
  fs.rename(tmp, file)
  print("Готово: " .. file)
  print("На компьютере с принтером:  /home/" .. name .. " print")
  print("На роботе:                  /home/" .. name .. " build")
  return
end

-- 3. убрать из /home всё, что этой программе не нужно
if not prog.noClean then
  local keep = { [".shrc"] = true }
  for _, n in ipairs(KEEP[prog.group] or {}) do keep[n] = true end
  local gone = {}
  if fs.isDirectory("/home") then
    local list = {}
    for n in fs.list("/home") do list[#list + 1] = n end
    for _, n in ipairs(list) do
      local clean = n:gsub("/$", "")
      if not keep[clean] then
        if fs.remove("/home/" .. clean) then gone[#gone + 1] = n end
      end
    end
  else
    fs.makeDirectory("/home")
  end
  if #gone > 0 then print("Удалено лишнее из /home: " .. table.concat(gone, ", ")) end
end

-- 4. файлы данных программы (рецепты и т.п.) — всегда свежие из репозитория
for file, path in pairs(prog.data or {}) do
  local data = need(path)
  if not data then return end
  local f = io.open("/home/" .. file, "w")
  if f then f:write(data) f:close() end
end

-- словарь названий для строителя, скупки (валюта) и мониторинга (поиск предметов в очках): пишем на диск по кускам, в память он целиком не лезет
if name == "stroitel" or name == "monitor" or name == "skupka" then
  local NAMES_VER = "stroitel-names 4"   -- первая строка файла; поднять, когда словарь меняется
  local cur
  local fv = io.open("/home/names.txt", "r")
  if fv then cur = fv:read("*l") fv:close() end
  if cur ~= NAMES_VER then
    print("Скачиваю названия предметов...")
    fs.remove("/home/names.txt")
    local rd, err = open("stroitel/names.txt")
    local bad = not rd and tostring(err) or nil
    if rd then
      local f, e = io.open("/home/names.tmp", "w")
      if not f then bad = tostring(e) end
      while f and not bad do
        local chunk = rd()
        if not chunk then bad = err() break end
        local okW, eW = f:write(chunk)
        if not okW then bad = tostring(eW) end
      end
      if f then
        local okC, eC = f:close()
        if okC == false or okC == nil and eC then bad = bad or tostring(eC) end
      end
    end
    if bad then
      fs.remove("/home/names.tmp")
      print("Названия не скачались (" .. bad .. "). Программа будет работать без них.")
      os.sleep(3)
    else
      fs.rename("/home/names.tmp", "/home/names.txt")
    end
  end
end

-- 5. запуск из памяти
os.setenv("OCP_DIR", "/home/")
os.setenv("OCP_UPD", "1")      -- программа может вернуть "update": тогда скачать всё заново и запустить
os.setenv("OCP_AUTO", "wget -fq " .. LOADER_URL .. " /tmp/i && /tmp/i " .. name .. " " .. token)
-- код программы: сначала скачать кусками (тут можно ждать сеть),
-- потом отдать компилятору по куску, выбрасывая каждый сразу.
-- Целой строкой код в памяти не лежит. Внутри load ждать нельзя (os.sleep там ломается).
local parts = {}
for chunk in mainRd do parts[#parts + 1] = chunk end
mainRd = nil
if mainErr() then io.stderr:write("Не скачалось " .. prog.main .. ": " .. mainErr() .. "\n") return end
print("Запускаю " .. name .. "...")
local pi = 0
local fn, err = load(function()
  pi = pi + 1
  local c = parts[pi]
  parts[pi] = nil
  return c
end, "=" .. name, "t", _ENV)
parts = nil
if not fn then io.stderr:write("Ошибка в " .. prog.main .. ": " .. tostring(err) .. "\n") return end
while true do
  local res = table.pack(fn(table.unpack(rest)))
  if res[1] ~= "update" then return table.unpack(res, 1, res.n) end
  print("Обновляю...")
  for _ = 1, 5 do os.sleep(0.05) end
  -- свежий загрузчик (публичный, без токена); не скачался — снова запустить то, что уже в памяти
  local src
  local ok, h = pcall(inet.request, LOADER_URL)
  if ok and h then
    local buf, till = {}, computer.uptime() + 30
    while computer.uptime() < till do
      local c, e = h.finishConnect()
      if c or c == nil then ok = c break end
      os.sleep(0.05)
    end
    while ok and computer.uptime() < till do
      local chunk, e = h.read(math.huge)
      if chunk == nil then if not e then src = table.concat(buf) end break end
      if #chunk > 0 then buf[#buf + 1] = chunk else os.sleep(0.05) end
    end
    pcall(h.close)
  end
  local new = src and #src > 0 and load(src, "=i", "t", _ENV)
  if new then
    fn, src = nil, nil
    return new(name, token, table.unpack(rest))
  end
  print("Загрузчик не скачался, запускаю прежнюю версию")
  os.sleep(2)
end
