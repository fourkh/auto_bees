# Контекст проекта и ТЗ для OpenCode (`gtnh-bees` / GTNH 1.7.10 / OpenOS Lua 5.2)

## 1. Окружение и железо
- **Среда:** Minecraft 1.7.10, сборка **GregTech: New Horizons (GTNH)**, мод **OpenComputers** (OpenOS, Lua 5.2).
- **Железо на стенде:**
  - `breeder`: **Forestry Alveary** (с модулями Frame Housing, Stimulator и др.). Слоты: `1` (Princess), `2` (Drone), `3..9` (Output).
  - `scanner`: **Forestry Analyzer**. Слоты: `1..2` (Honey), `3` (Input), `9..12` (Output).
  - `bee_storage`: основной сундук с пчёлами (Diamond Chest / Apiarist's Chest). Последний слот (`reserved_slot`) зарезервирован под 1 шаблонного трутня (`Template drone`).
  - `recovery`: вспомогательный сундук (Compressed Chest) для восстановления при сбоях и сброса попутной продукции (сот/пыльцы).
  - `overflow_storage` *(новая роль, нужно добавить)*: нижний сундук под тем же `transposer` (например, `side = 0`), куда будут сбрасываться лишние трутни и пчёлы, не подходящие под климат текущего биома.
  - `mutator` *(новая опциональная роль, нужно добавить)*: блок **Alveary Mutator** (1 слот), подключённый к транспозеру, для подачи катализатора (`minecraft:ender_pearl`) перед редкими мутациями.

---

## 2. Что уже было пропатчено и НЕЛЬЗЯ сломать
В файлы `official_driver.lua`, `hardware.lua` и `/etc/gtnh-bees.cfg` уже внесены критические фиксы под специфику GTNH. При рефакторинге строго сохраняй это поведение:
1. **`official_driver.lua -> M.list_species`**: авто-добавление 19 базовых ульевых видов GTNH из `getBeeBreedingData()`, которые отсутствуют в `listAllSpecies()`.
2. **`official_driver.lua -> M.list_mutations` (`resolve`)**: разрешение дубликатов имён видов (*Lapis, Iron, Diamond* и др.) с приоритетом `forestry.` / `gregtech.`.
3. **`official_driver.lua -> M.inspect_stack`**: разделение проверки по `context.role == "scanner"`: пчёлы из улья/сундука с `isAnalyzed ~= true` обязаны возвращать `"bee analysis is required"`, а пчёлы с выхода сканнера принимаются по факту наличия генов `active`/`inactive`.
4. **`official_driver.lua -> M.scan_generation` и `machine_cycle`**:
   - Forestry Analyzer в GTNH очищает `getIndividualOnDisplay()` после завершения работы, поэтому готовность пчелы проверяется напрямую по `raw.individual` в `output_slots`.
   - В `machine_cycle` перед стартом выполняется авто-очистка слотов (`restore`), соты/пыльца сбрасываются в `recovery`, а запоздалые трутни в улье принудительно досканируются перед завершением цикла.
5. **`hardware.lua -> transfer_verified`**: учтён флаг `instant_consumed` для `scanner` (когда анализатор мгновенно забирает пчелу из входного слота в работу в том же тике после переноса).

---

## 3. Задачи на реализацию (4 фичи)

### Задача 1. Живой статус-лог в консоль во время работы
Сделать информативный вывод в консоль на каждом шаге цикла:
- **Кого выводим:** имя и UID целевого вида (`target_species`), а также текущий шаг дерева мутаций (например: `[Target: Imperial] Step: Noble (Princess) + Majestic (Drone)`).
- **Текущее действие:** `Scanning [species] from slot X`, `Conversion [species] (gen N)`, `Breeding [A + B -> C]`, `Imprint from template`.
- **Итог цикла улья:** перечень вылупившихся особей (`caste`, `active`, `inactive`).

### Задача 2. Сортировка и Garbage Collection пчёл в `overflow_storage`
Добавить роль `overflow_storage` в конфиг (тот же `address` транспозера, отдельная `side`).
1. **Меню CLI:** добавить пункт ручного запуска очистки `Sort & Clean Bee Storage`.
2. **Авто-триггер:** автоматически запускать очистку, если в `bee_storage` осталось меньше 6 свободных слотов.
3. **Алгоритм фильтрации (`bee_storage` -> `overflow_storage`):**
   - **Неприкосновенны:** `reserved_slot` (шаблон) и все **принцессы** (если их климат совместим с ульем).
   - **Чистые трутни (`active == inactive`):** оставлять максимум **2–3 лучших трутня** каждого вида. Приоритет выбора лучших: быстрее скорость (`speed`), короче жизнь (`lifespan`), шире допуски климата (`temperatureTolerance`, `humidityTolerance`). Излишки отправлять в `overflow_storage`.
   - **Гибридные трутни (`active ~= inactive`):** оставлять только тех, у кого хотя бы один ген (`active` или `inactive`) нужен для ещё не открытых видов коллекции. Все остальные гибриды — в `overflow_storage`.

### Задача 3. Фильтрация несовместимых по климату и особым условиям пчёл
Улей стоит в фиксированном биоме (например, Personal Dimension: биом `Plains`, температура `Normal`, влажность `Normal`, без специальных блоков-фундаментов под ульем).
1. **Фильтр климата пчелы:**
   - Определять климат улья (через методы компонента `forestry_alveary` или через явные настройки `breeder.climate = { temperature = "Normal", humidity = "Normal" }` в конфиге).
   - После сканирования проверять, может ли пчела (принцесса или трутень) жить в этом климате с учётом её `temperatureTolerance` и `humidityTolerance`.
   - Если пчела даст *Hostile Environment* — не запускать её в улей, а **сразу перемещать в `overflow_storage`** (для ручной акклиматизации игроком).
2. **Фильтр условий мутации (`specialConditions`):**
   - При выборе следующей мутации из графа пропускать ветки, у которых в `conditions` есть невыполнимые в текущем улье требования (другой биом типа `Hell`/`Sky`/`Snowy` или требование блока-фундамента под ульем), и выводить в консоль причину пропуска.

### Задача 4. Авто-подача `Ender Pearl` в `Alveary Mutator`
Добавить опциональную роль `mutator` в `/etc/gtnh-bees.cfg` (`address`, `side`, `slot = 1`, `catalyst_item = "minecraft:ender_pearl"`).
- **Правило работы:** перед стартом цикла в `machine_cycle` проверять тип текущей операции:
  - Если операция **`breeding`** (выведение нового вида) и базовый шанс мутации `< 0.50` — перенести **1 штуку** `catalyst_item` из `bee_storage` (или `overflow_storage`) в `mutator` (`slot = 1`).
  - Если операция **`conversion`**, **`archive`** или **`imprint`** — катализатор **НЕ подавать** (и убедиться, что слот `mutator` пуст), чтобы исключить случайные паразитные мутации.

---

## 4. Правила работы для нейросети
1. Сначала проанализируй все файлы в репозитории (особенно валидатор конфига, `cli`/`session`, `catalog`, `hardware`, `official_driver`), чтобы новые поля конфига (`overflow_storage`, `mutator`, `breeder.climate`) прошли строгую проверку схемы при запуске.
2. Не сокращай код при выводе изменений — пиши полные функции или полные файлы, совместимые с Lua 5.2 без внешних зависимостей.
3. Проверь все edge-cases: что делать, если в сундуке закончились `Ender Pearl` (не крашиться, а просто продолжить скрещивание без буста с предупреждением в лог) и если забит `overflow_storage`.
