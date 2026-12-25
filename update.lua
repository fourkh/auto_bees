local internet = require("internet")
local fs = require("filesystem")
local computer = require("computer")

-- === НАСТРОЙКИ РЕПОЗИТОРИЯ ===
local DEFAULT_USER   = "fourkh"
local DEFAULT_REPO   = "auto_bees"
-- Тестовая ветка: main не обновляем, пока ветка не станет стабильной.
local DEFAULT_BRANCH = "feature/live-status-sort-climate"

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

-- OpenOS ждёт LF, особенно в shebang исполняемых файлов: CRLF в первой
-- строке ломает запуск (Interpreter\r / envlua: file not found). Все файлы
-- репозитория текстовые, поэтому нормализуем переводы строк при установке.
local function normalize_text(content)
  if type(content) ~= "string" then return content end
  content = content:gsub("^\239\187\191", "")
  content = content:gsub("\r\n", "\n")
  content = content:gsub("\r", "\n")
  return content
end

local function sanitize_token(text)
  if not text then return nil end
  text = tostring(text):gsub("^\239\187\191", "")
  local first_line = text:match("[^\r\n]+")
  if not first_line then return nil end
  local token = trim(first_line)
  local unquoted = token:match('^"(.*)"$') or token:match("^'(.*)'$")
  if unquoted then token = trim(unquoted) end
  local lower = token:lower()
  if lower:sub(1, 7) == "bearer " then
    token = trim(token:sub(8))
  elseif lower:sub(1, 6) == "token " then
    token = trim(token:sub(7))
  end
  if token == "" then return nil end
  return token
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
  if opts.token and opts.token ~= "" then return sanitize_token(opts.token) end
  local handle = io.open(TOKEN_FILE, "r")
  if not handle then return nil end
  local text = handle:read("*a")
  handle:close()
  return sanitize_token(text)
end

local function is_callable(value)
  if type(value) == "function" then return true end
  local kind = type(value)
  if kind ~= "table" and kind ~= "userdata" then return false end
  local ok, metatable = pcall(getmetatable, value)
  return ok and type(metatable) == "table" and type(metatable.__call) == "function"
end

local function request_member(request, name)
  local ok, member = pcall(function() return request[name] end)
  if not ok or not is_callable(member) then
    return nil, "request method '" .. name .. "' is unavailable"
  end
  return member
end

-- OpenComputers отдаёт текст Java-исключения вместо HTTP-кода.
-- Для 404 Java бросает FileNotFoundException только с URL в сообщении.
local function classify_http_error(url, err)
  local message = tostring(err or "unknown error")
  local code = tonumber(message:match("HTTP response code:%s*(%d+)"))
    or tonumber(message:match("HTTP%s+(%d+)"))
  if not code then
    local lower = message:lower()
    if message == url
      or message:sub(1, #url) == url
      or message:match("^https?://%S+$")
      or lower == "file not found"
      or lower == "http 404" then
      code = 404
    end
  end
  return message, code
end

local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function decode_base64(data)
  data = tostring(data or ""):gsub("[^%w%+/=]", "")
  local out = {}
  local index = 1
  while index <= #data do
    local c1 = data:sub(index, index)
    if c1 == "" or c1 == "=" then break end
    local c2 = data:sub(index + 1, index + 1)
    local c3 = data:sub(index + 2, index + 2)
    local c4 = data:sub(index + 3, index + 3)
    local p1 = B64_CHARS:find(c1, 1, true)
    local p2 = B64_CHARS:find(c2, 1, true)
    if not p1 or not p2 then return nil end
    local a = p1 - 1
    local b = p2 - 1
    out[#out + 1] = string.char(a * 4 + math.floor(b / 16))
    if c3 ~= "" and c3 ~= "=" then
      local p3 = B64_CHARS:find(c3, 1, true)
      if not p3 then return nil end
      local c = p3 - 1
      out[#out + 1] = string.char((b % 16) * 16 + math.floor(c / 4))
      if c4 ~= "" and c4 ~= "=" then
        local p4 = B64_CHARS:find(c4, 1, true)
        if not p4 then return nil end
        out[#out + 1] = string.char((c % 4) * 64 + (p4 - 1))
      end
    end
    index = index + 4
  end
  return table.concat(out)
end

-- Если GitHub вернул JSON вместо raw (например, из-за Accept), достаём base64.
local function extract_api_content(body, repo_path)
  if type(body) ~= "string" then
    return nil, "empty API response for " .. tostring(repo_path)
  end
  if body:find('"encoding"%s*:%s*"base64"') then
    local encoded = body:match('"content"%s*:%s*"([^"]*)"')
    if not encoded then
      return nil, "API response has no content field for " .. tostring(repo_path)
    end
    encoded = encoded:gsub("\\n", ""):gsub("\\r", ""):gsub("\\/", "/")
    local decoded = decode_base64(encoded)
    if not decoded then
      return nil, "cannot decode base64 API response for " .. tostring(repo_path)
    end
    return decoded
  end
  if body:sub(1, 1) == "{" then
    return nil, "unexpected JSON API response for " .. tostring(repo_path)
  end
  return body
end

-- GET через internet card. Возвращает тело ответа, ошибку и HTTP-код.
local function http_get(url, headers)
  local requested, request, request_err = pcall(internet.request, url, nil, headers)
  if not requested then return nil, "request error: " .. tostring(request), nil end
  if not request then return nil, "request failed: " .. tostring(request_err), nil end

  local function close()
    local close_member = request_member(request, "close")
    if close_member then pcall(function() close_member() end) end
  end

  local function fail(message, code)
    close()
    return nil, message, code
  end

  local finish_connect = request_member(request, "finishConnect")
  if finish_connect then
    local started = computer.uptime()
    while true do
      local ok, connected, connect_err = pcall(function() return finish_connect() end)
      if not ok then return fail("connect error: " .. tostring(connected)) end
      if connected == true then break end
      if connect_err then
        local message, code = classify_http_error(url, connect_err)
        return fail("connect failed: " .. message, code)
      end
      if computer.uptime() - started > 15 then return fail("connection timeout") end
      computer.pullSignal(0.05)
    end
  end

  local response = request_member(request, "response")
  if not response then return fail("request has no response method") end
  local ok_response, code, message = pcall(function() return response() end)
  if not ok_response then return fail("response error: " .. tostring(code)) end
  if type(code) ~= "number" then
    return fail("invalid HTTP response: " .. tostring(code) .. " " .. tostring(message))
  end
  if code ~= 200 then
    return fail(string.format("HTTP %d %s", code, tostring(message or "")), code)
  end

  local read = request_member(request, "read")
  if not read then return fail("request has no read method") end
  local chunks, total = {}, 0
  local idle_since = computer.uptime()
  while true do
    local ok_read, chunk, read_err = pcall(function() return read(8192) end)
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
  repo_path = tostring(repo_path):gsub("^/+", "")
  local cache_buster = tostring(os.time())
  local raw_url = string.format(
    "https://raw.githubusercontent.com/%s/%s/%s/%s?t=%s",
    opts.user, opts.repo, opts.branch, repo_path, cache_buster
  )
  local api_url = string.format(
    "https://api.github.com/repos/%s/%s/contents/%s?ref=%s",
    opts.user, opts.repo, repo_path, opts.branch
  )
  local candidates = {}
  if token then
    -- Приватный репозиторий: основной путь — Contents API с Bearer-токеном.
    -- raw.githubusercontent не используем с токеном (он его не авторизует).
    candidates[#candidates + 1] = { url = api_url, api = true }
    -- Fallback для публичного репозитория, если токен вдруг не подошёл.
    candidates[#candidates + 1] = { url = raw_url, api = false }
  else
    candidates[#candidates + 1] = { url = raw_url, api = false }
  end

  local last_error, last_code
  for _, candidate in ipairs(candidates) do
    local headers = {
      ["User-Agent"] = "OpenComputers-Updater",
      ["Cache-Control"] = "no-cache",
    }
    if candidate.api then
      headers["Accept"] = "application/vnd.github.raw+json"
      if token then headers["Authorization"] = "Bearer " .. token end
    end

    local content, err, code = http_get(candidate.url, headers)
    if content ~= nil then
      if candidate.api then
        local processed, process_err = extract_api_content(content, repo_path)
        if processed ~= nil then return normalize_text(processed) end
        return nil, process_err, nil
      end
      return normalize_text(content)
    end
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
  elseif opts.token and opts.token ~= "" then
    print("Using GitHub token from --token.")
  else
    print("Using GitHub token from " .. TOKEN_FILE .. ".")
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
        if token then
          hint = " (HTTP 404: check branch/path; token in " .. TOKEN_FILE
            .. " must have access to " .. opts.user .. "/" .. opts.repo
            .. " with Contents: Read-only, or classic token with repo scope)"
        else
          hint = " (HTTP 404: check branch/path; private repo needs a token in " .. TOKEN_FILE .. ")"
        end
      end
      return nil, "failed " .. item.repo_path .. ": " .. tostring(err) .. hint
    end

    local temp = item.local_path .. ".new"
    local handle, open_err = io.open(temp, "w")
    if not handle then
      cleanup_staged()
      return nil, "cannot write " .. temp .. ": " .. tostring(open_err)
    end
    local write_ok, write_err = handle:write(content)
    local flush_ok, flush_err = true, nil
    if write_ok then flush_ok, flush_err = handle:flush() end
    -- В OpenOS file:close() при успехе возвращает nil (а не true, как в
    -- стандартном Lua). Ошибкой считается только false или nil с текстом ошибки.
    local close_called, close_result, close_err = pcall(function() return handle:close() end)
    local close_failed = not close_called
      or close_result == false
      or (close_result == nil and close_err ~= nil)
    if not write_ok or not flush_ok or close_failed then
      pcall(fs.remove, temp)
      cleanup_staged()
      local detail = write_err or flush_err or close_err
        or (not close_called and close_result) or close_result or "write failed"
      return nil, "cannot write " .. temp .. ": " .. tostring(detail)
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
