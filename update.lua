local internet = require("component").internet
local fs = require("filesystem")
local computer = require("computer")

-- === НАСТРОЙКИ РЕПОЗИТОРИЯ ===
local DEFAULT_USER   = "fourkh"
local DEFAULT_REPO   = "auto_bees"
local DEFAULT_BRANCH = "main"

-- Токен не хранится в скрипте. Для приватного репозитория положи его в файл
-- (одной строкой) или передай через --token=... при запуске.
local TOKEN_FILE = "/etc/github_token"

-- Куда устанавливать файлы в OpenOS.
-- Модули должны лежать именно в /usr/lib/gtnh_bees (с подчёркиванием),
-- иначе require("gtnh_bees.official_driver") их не найдёт.
local LIB_DIR      = "/usr/lib/gtnh_bees"
local BEES_BIN     = "/usr/bin/bees"
local AUTOFILL_DST = "/etc/autofill_config.lua"
-- /etc/gtnh-bees.cfg НЕ перезаписывается: там твои адреса и ручные настройки.

local FILES = {
  ["bin/bees"] = BEES_BIN,
  ["bin/update_bot"] = "/usr/bin/update_bot",
  ["autofill_config.lua"] = AUTOFILL_DST,

  ["lib/gtnh_bees/application.lua"]    = LIB_DIR .. "/application.lua",
  ["lib/gtnh_bees/bounded.lua"]        = LIB_DIR .. "/bounded.lua",
  ["lib/gtnh_bees/catalog.lua"]        = LIB_DIR .. "/catalog.lua",
  ["lib/gtnh_bees/command.lua"]        = LIB_DIR .. "/command.lua",
  ["lib/gtnh_bees/component_call.lua"] = LIB_DIR .. "/component_call.lua",
  ["lib/gtnh_bees/config.lua"]         = LIB_DIR .. "/config.lua",
  ["lib/gtnh_bees/foundation.lua"]     = LIB_DIR .. "/foundation.lua",
  ["lib/gtnh_bees/hardware.lua"]       = LIB_DIR .. "/hardware.lua",
  ["lib/gtnh_bees/identity.lua"]       = LIB_DIR .. "/identity.lua",
  ["lib/gtnh_bees/installer.lua"]      = LIB_DIR .. "/installer.lua",
  ["lib/gtnh_bees/install_manifest.lua"] = LIB_DIR .. "/install_manifest.lua",
  ["lib/gtnh_bees/inventory.lua"]      = LIB_DIR .. "/inventory.lua",
  ["lib/gtnh_bees/imprint.lua"]         = LIB_DIR .. "/imprint.lua",
  ["lib/gtnh_bees/main.lua"]           = LIB_DIR .. "/main.lua",
  ["lib/gtnh_bees/menu.lua"]           = LIB_DIR .. "/menu.lua",
  ["lib/gtnh_bees/official_driver.lua"] = LIB_DIR .. "/official_driver.lua",
  ["lib/gtnh_bees/operations.lua"]     = LIB_DIR .. "/operations.lua",
  ["lib/gtnh_bees/planner.lua"]        = LIB_DIR .. "/planner.lua",
  ["lib/gtnh_bees/robot_main.lua"]     = LIB_DIR .. "/robot_main.lua",
  ["lib/gtnh_bees/robot_service.lua"]  = LIB_DIR .. "/robot_service.lua",
  ["lib/gtnh_bees/transaction.lua"]    = LIB_DIR .. "/transaction.lua",
  ["lib/gtnh_bees/util.lua"]           = LIB_DIR .. "/util.lua",
}

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function parse_args(argv)
  local opts = {
    user = DEFAULT_USER,
    repo = DEFAULT_REPO,
    branch = DEFAULT_BRANCH,
    autofill = false,
  }
  for _, arg in ipairs(argv or {}) do
    local key, value = arg:match("^%-%-([%w%-]+)=(.*)$")
    if not key then key = arg:match("^%-%-([%w%-]+)$") end
    if key == "user" or key == "repo" or key == "branch" or key == "token" then
      if not value or value == "" then error("option --" .. key .. " needs a value") end
      opts[key] = value
    elseif key == "autofill" then
      opts.autofill = true
    elseif key == "help" or key == "h" then
      opts.help = true
    else
      error("unknown option '" .. tostring(arg) .. "'")
    end
  end
  return opts
end

local function read_token(opts)
  if opts.token and opts.token ~= "" then return trim(opts.token) end
  local handle = io.open(TOKEN_FILE, "r")
  if not handle then return nil end
  local text = handle:read("*a")
  handle:close()
  text = trim(text)
  if text == "" then return nil end
  return text
end

-- GET через internet card. Возвращает тело ответа, ошибку и HTTP-код.
local function http_get(url, headers)
  local requested, request, request_err = pcall(internet.request, url, nil, headers)
  if not requested then return nil, "request error: " .. tostring(request), nil end
  if not request then return nil, "request failed: " .. tostring(request_err), nil end

  local function close()
    if request and request.close then pcall(request.close) end
  end

  local function fail(message, code)
    close()
    return nil, message, code
  end

  -- OpenComputers may expose Java proxy methods as callable userdata,
  -- so checking type(...) == "function" can incorrectly skip the handshake.
  if request.finishConnect then
    local started = computer.uptime()
    while true do
      local ok, connected, connect_err = pcall(request.finishConnect)
      if not ok then return fail("connect error: " .. tostring(connected)) end
      if connected == true then break end
      if connect_err then return fail("connect failed: " .. tostring(connect_err)) end
      if computer.uptime() - started > 15 then return fail("connection timeout") end
      computer.pullSignal(0.05)
    end
  end

  local ok_response, code, message = pcall(request.response)
  if not ok_response then return fail("response error: " .. tostring(code)) end
  if type(code) ~= "number" then
    return fail("invalid HTTP response: " .. tostring(code) .. " " .. tostring(message))
  end
  if code ~= 200 then
    return fail(string.format("HTTP %d %s", code, tostring(message or "")), code)
  end

  local chunks, total = {}, 0
  local idle_since = computer.uptime()
  while true do
    local ok_read, chunk, read_err = pcall(request.read, 8192)
    if not ok_read then return fail("read error: " .. tostring(chunk)) end
    if chunk == nil then
      if read_err then return fail("read failed: " .. tostring(read_err)) end
      break
    end
    if type(chunk) ~= "string" then return fail("malformed response chunk") end
    if #chunk > 0 then
      total = total + #chunk
      if total > 4 * 1024 * 1024 then return fail("response is too large") end
      chunks[#chunks + 1] = chunk
      idle_since = computer.uptime()
    else
      if computer.uptime() - idle_since > 15 then return fail("read timeout") end
      computer.pullSignal(0.05)
    end
  end

  close()
  return table.concat(chunks), nil, 200
end

local function download_file(opts, token, repo_path)
  local raw_url = string.format(
    "https://raw.githubusercontent.com/%s/%s/%s/%s",
    opts.user, opts.repo, opts.branch, repo_path
  )
  local urls = { { url = raw_url, api = false } }

  -- Для приватного репозитория raw.githubusercontent может не отдать файл
  -- даже с токеном, поэтому пробуем GitHub Contents API.
  if token then
    urls[#urls + 1] = {
      url = string.format(
        "https://api.github.com/repos/%s/%s/contents/%s?ref=%s",
        opts.user, opts.repo, repo_path, opts.branch
      ),
      api = true,
    }
  end

  local last_error, last_code
  for _, candidate in ipairs(urls) do
    local headers = {
      ["User-Agent"] = "OpenComputers-Updater",
      ["Cache-Control"] = "no-cache",
    }
    if token then headers["Authorization"] = "token " .. token end
    if candidate.api then headers["Accept"] = "application/vnd.github.raw" end

    local content, err, code = http_get(candidate.url, headers)
    if content ~= nil then return content end
    last_error, last_code = err, code
  end
  return nil, last_error, last_code
end

local function ensure_directory(path)
  if not path or path == "" or path == "/" or path == "." then return true end
  if fs.exists(path) then
    if fs.isDirectory and not fs.isDirectory(path) then
      return nil, path .. " is not a directory"
    end
    return true
  end
  local parent = path:match("^(.*)/[^/]+$")
  if parent and parent ~= "" and parent ~= path then
    local ok, err = ensure_directory(parent)
    if not ok then return nil, err end
  end
  local ok, err = fs.makeDirectory(path)
  if not ok and not fs.exists(path) then
    return nil, "cannot create directory " .. path .. ": " .. tostring(err)
  end
  return true
end

local function sort_key(item)
  return item.repo_path
end

local function main(argv)
  local opts = parse_args(argv)
  if opts.help then
    print("Usage: update.lua [--branch=NAME] [--user=OWNER] [--repo=NAME]")
    print("                  [--token=TOKEN] [--autofill]")
    print("Token can also be stored in " .. TOKEN_FILE)
    return true
  end

  local token = read_token(opts)
  if not token then
    print("No GitHub token found in " .. TOKEN_FILE .. " (using public access).")
  end

  print("=== gtnh-bees update ===")
  print(("Repository: %s/%s @ %s"):format(opts.user, opts.repo, opts.branch))
  print(("Target modules: %s"):format(LIB_DIR))

  local order = {}
  for repo_path, local_path in pairs(FILES) do
    order[#order + 1] = { repo_path = repo_path, local_path = local_path }
  end
  table.sort(order, function(a, b) return sort_key(a) < sort_key(b) end)

  local staged = {}
  local function cleanup_staged()
    for _, item in ipairs(staged) do pcall(fs.remove, item.temp) end
  end

  -- 1. Скачиваем ВСЁ во временные файлы. Пока все файлы не скачаны,
  --    установленные файлы не трогаем.
  for _, item in ipairs(order) do
    local directory = item.local_path:match("^(.*)/[^/]+$") or "."
    local dir_ok, dir_err = ensure_directory(directory)
    if not dir_ok then
      cleanup_staged()
      return nil, dir_err
    end

    io.write("Downloading " .. item.repo_path .. " ... ")
    local content, err, code = download_file(opts, token, item.repo_path)
    if not content then
      cleanup_staged()
      local hint = ""
      if code == 401 or code == 403 then
        hint = " (check/renew token in " .. TOKEN_FILE .. ")"
      elseif code == 404 then
        hint = " (check branch/path; private repo needs a token in " .. TOKEN_FILE .. ")"
      end
      return nil, "failed " .. item.repo_path .. ": " .. tostring(err) .. hint
    end

    local temp = item.local_path .. ".new"
    local handle, open_err = io.open(temp, "wb")
    if not handle then
      cleanup_staged()
      return nil, "cannot write " .. temp .. ": " .. tostring(open_err)
    end
    local write_ok, write_err = handle:write(content)
    local flush_called, flush_result, flush_err = pcall(function()
      if write_ok then return handle:flush() end
      return nil, write_err
    end)
    local close_called, close_result, close_err = pcall(function()
      return handle:close()
    end)

    local flush_failed = not flush_called
      or flush_result == false
      or (flush_result == nil and flush_err ~= nil)
    local close_failed = not close_called
      or close_result == false
      or (close_result == nil and close_err ~= nil)

    if not write_ok or flush_failed or close_failed then
      pcall(fs.remove, temp)
      cleanup_staged()
      local reason = write_err or flush_err or close_err
        or (not flush_called and flush_result)
        or (not close_called and close_result)
        or "write/flush/close failed"
      return nil, "cannot write " .. temp .. ": " .. tostring(reason)
    end

    item.temp = temp
    staged[#staged + 1] = item
    print(string.format("OK (%d bytes)", #content))
  end

  -- 2. Заменяем файлы с сохранением .old для отката при ошибке.
  local applied = {}
  local function rollback()
    for index = #applied, 1, -1 do
      local entry = applied[index]
      pcall(fs.remove, entry.target)
      if entry.backup then pcall(fs.rename, entry.backup, entry.target) end
    end
  end

  for _, item in ipairs(staged) do
    local target = item.local_path
    local backup = target .. ".old"
    local had_old = fs.exists(target)
    if fs.exists(backup) then pcall(fs.remove, backup) end

    if had_old then
      local moved, move_err = fs.rename(target, backup)
      if not moved then
        rollback()
        cleanup_staged()
        return nil, "cannot replace " .. target .. ": " .. tostring(move_err)
      end
    end

    local installed, install_err = fs.rename(item.temp, target)
    if not installed then
      if had_old then pcall(fs.rename, backup, target) end
      rollback()
      cleanup_staged()
      return nil, "cannot install " .. target .. ": " .. tostring(install_err)
    end

    applied[#applied + 1] = {
      target = target,
      backup = had_old and backup or nil,
    }
  end

  for _, entry in ipairs(applied) do
    if entry.backup then pcall(fs.remove, entry.backup) end
  end

  print(string.format("\nUpdated %d file(s).", #staged))
  print("Config /etc/gtnh-bees.cfg was preserved.")

  -- 3. По желанию пересобираем конфиг autofill-скриптом.
  local run_autofill = opts.autofill
  if not run_autofill then
    io.write("Run " .. AUTOFILL_DST .. " now to refresh config? [y/N]: ")
    local answer = trim(io.read())
    run_autofill = answer:lower():sub(1, 1) == "y"
  end
  if run_autofill then
    print("Running " .. AUTOFILL_DST .. " ...")
    local ok, err = pcall(function() return dofile(AUTOFILL_DST) end)
    if ok then
      print("Autofill finished.")
    else
      print("Autofill failed: " .. tostring(err))
    end
  end

  -- 4. Перезагрузка для применения обновлённых модулей.
  io.write("Reboot now to load updated modules? [y/N]: ")
  local answer = trim(io.read())
  if answer:lower():sub(1, 1) == "y" then
    local reboot_ok = pcall(function() computer.shutdown(true) end)
    if not reboot_ok then
      print("Automatic reboot unavailable. Press Ctrl+R or reboot manually.")
    end
  end

  return true
end

local ok, result, failure = pcall(main, { ... })
if not ok then
  print("ERROR: " .. tostring(result))
elseif result == nil then
  print("Update was not applied: " .. tostring(failure))
end
return result, failure
