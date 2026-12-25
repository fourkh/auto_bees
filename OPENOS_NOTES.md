# Особенности OpenOS / OpenComputers, которые легко забыть

Короткая памятка по граблям, уже встречавшимся в этом проекте.

## 1. `file:close()` в OpenOS возвращает `nil` при успехе

В обычном Lua `file:close()` возвращает `true`, а в OpenOS/OpenComputers — **`nil`**
(потому что компонентный метод `close` ничего не возвращает). Если написать:

```lua
local ok, err = handle:close()
if not ok then error(err) end
```

то это всегда будет ошибкой с сообщением `nil`, хотя файл успешно закрылся и записался.

Неправильно:

```lua
local close_ok, close_err = handle:close()
if close_ok == nil or close_ok == false then ... end
if not close_ok then ... end
```

Правильно (учитываем и OpenOS, и обычный Lua):

```lua
local called, result, err = pcall(function() return handle:close() end)
local close_failed = not called
  or result == false
  or (result == nil and err ~= nil)
```

То же касается обёрток над `close()` в `installer.lua`, `transaction.lua`,
`config.lua` и `autofill_config.lua` — во всех них уже стоит такая проверка.

## 2. `write()` буферизуется, `flush()` нужно проверять явно

`io.open(path, "w")` в OpenOS возвращает буфер. `handle:write(data)` может
просто положить данные в буфер и вернуть сам handle. Реальная запись на диск
происходит при `flush()` или `close()`.

При этом `buffer:close()` вызывает `flush()`, но **теряет ошибку flush**.
Поэтому перед `close()` лучше явно делать:

```lua
local handle = assert(io.open(path, "w"))
local ok, err = handle:write(data)
if ok then ok, err = handle:flush() end
-- затем close() с проверкой из пункта 1
```

## 3. Методы HTTP-запроса в OpenComputers — не `function`

`request.finishConnect`, `request.response`, `request.read`, `request.close`
могут быть callable-таблицами/userdata с `__call`, а не функциями.
Проверка `type(request.finishConnect) == "function"` не сработает.

Нужно проверять `__call` и вызывать через обёртку:

```lua
local function is_callable(value)
  if type(value) == "function" then return true end
  local kind = type(value)
  if kind ~= "table" and kind ~= "userdata" then return false end
  local ok, mt = pcall(getmetatable, value)
  return ok and type(mt) == "table" and type(mt.__call) == "function"
end

local function request_member(request, name)
  local ok, member = pcall(function() return request[name] end)
  if not ok or not is_callable(member) then return nil end
  return member
end
```

## 4. Ошибки HTTP в OpenComputers не содержат HTTP-код

`request.finishConnect()`/`read()` при HTTP-ошибке возвращают текст
Java-исключения. В частности, при HTTP 404 Java кидает
`FileNotFoundException` только с URL в сообщении — например:

```text
connect failed: https://api.github.com/repos/user/repo/...
```

Это **404**, а не обязательно проблема сети или соединения.
Для 401/403 в сообщении обычно есть `Server returned HTTP response code: 401 ...`.

`update.lua` разбирает такие сообщения в `classify_http_error()`.

## 5. GitHub приватный репозиторий и заголовки

- Для приватного репозитория `raw.githubusercontent.com` с токеном в
  `Authorization` надёжно не работает.
- Нужно использовать GitHub Contents API:
  `https://api.github.com/repos/OWNER/REPO/contents/PATH?ref=BRANCH`.
- Заголовок авторизации: `Authorization: Bearer <token>`.
- `Accept: application/vnd.github.raw+json` возвращает сырой файл.
  Если GitHub всё же вернул JSON, `update.lua` умеет декодировать base64.
- У fine-grained токена должен быть доступ к репозиторию и
  `Repository permissions -> Contents: Read-only`.
- У classic токена нужен scope `repo`.

## 6. Прочие мелочи OpenOS / Lua 5.2

- Модули для `require("gtnh_bees.*")` должны лежать только в
  `/usr/lib/gtnh_bees/` (с подчёркиванием).
- Lua в OpenOS — 5.2: нет битовых операторов Lua 5.3 (`<<`, `&`, `|`),
  используйте `math.floor`, `%`, `string.char` и т.п.
- Для бинарных/текстовых файлов OpenOS принимает режимы `r`, `rb`, `w`, `wb`,
  `a`, `ab`; для конфигов и скриптов достаточно `r`/`w`.
- `io.open` возвращает `nil, reason`; `reason` иногда может быть `nil`,
  поэтому в сообщении об ошибке всегда печатайте путь и запасной текст.
- Компонентные методы (`component.proxy(...)`) тоже могут быть callable
  userdata/таблицами — не проверяйте их через `type(...) == "function"`.
- `io.open` с относительным путём резолвится через текущую оболочку;
  в скриптах используйте абсолютные пути.
- После записи файла в OpenOS обязательно проверяйте `flush()` и
  корректно трактуйте `close() == nil` как успех.

## 7. Shebang и CRLF в исполняемых файлах

В OpenOS файлы с первой строкой `#!...` разбираются в `lib/process.lua`.
Там есть две ловушки:

- В OpenOS 1.7.x (`process.lua`) из shebang удаляются все пробелы:
  `shebang:gsub("%s","")`. Поэтому `#!/usr/bin/env lua` превращается в
  `/usr/bin/envlua` и падает с `envlua: file not found`.
- Если в файле переводы строк CRLF, `\r` попадает в shebang/токены и тоже
  ломает запуск.

Правила для наших скриптов:

- В репозитории все текстовые файлы должны быть с **LF**, без BOM и CRLF.
  Это закреплено в `.gitattributes`.
- В `bin/bees` используется совместимый одиночный shebang:

  ```lua
  #!/bin/lua
  ```

  В OpenOS `/bin/lua` разрешается в `/bin/lua.lua`.
- `update.lua` при скачивании нормализует `\r\n`/`\r` в `\n` и убирает BOM,
  поэтому установленные файлы не получат CRLF даже при ручной правке на
  Windows.
- Если файл запускается как `lua /usr/bin/bees`, shebang можно не ставить;
  `bin/lua.lua` сам удаляет первую строку `#!...`.
