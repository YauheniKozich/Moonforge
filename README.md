# Moonforge

Интерактивная 3D-сцена для iOS на **Metal, SwiftUI и Swift 6**. В сцене можно вращать камеру вокруг модели, менять расстояние жестом и следить за FPS прямо на экране сцены. Рендер поддерживает тени, дождь с картой глубины и рябью на воде, HDR, bloom и частицы.

<img src="docs/moonforge-simulator.jpg" width="300" alt="Moonforge на симуляторе iPhone: трёхмерная сцена с моделью Sorceress, тенями и частицами" />

*Кадр из приложения на симуляторе iPhone 18 Pro.*

**Что посмотреть в коде:** [рендер сцены](Moonforge/MetalEngine/Rendering/SceneRenderer.swift) и [SwiftUI-экран](Moonforge/Features/Scene/Views/SceneView.swift). Модели, окружение (`GothicEnvironment.prepare`) и компиляция `MTLRenderPipelineState` подготавливаются асинхронно вне `MainActor`; отменённая или устаревшая загрузка не заменяет текущую сцену. [Результаты сборки, тестов и SwiftLint](#проверенная-среда-и-результаты).

**Быстрый старт:** откройте `Moonforge.xcodeproj`, выберите схему `Moonforge` и симулятор или устройство с iOS 18+ и поддержкой Metal. Запустите приложение, проведите по сцене для вращения камеры и сведите или разведите пальцы для изменения расстояния. [Команды сборки и тестов](#сборка-и-запуск).

## Описание

Проект демонстрирует рендеринг 3D-сцен на `Metal + SwiftUI` с архитектурой, ориентированной на расширяемость, потокобезопасность и чёткое разделение движка и приложения.

Ключевые возможности:

- рендеринг USDZ/OBJ-моделей и процедурной геометрии через `MetalEngine`
- асинхронная подготовка моделей, `GothicEnvironment` и `MTLRenderPipelineState` с индикацией загрузки и без pop-in первого кадра
- runtime-переключение геометрии и текстур модели
- debug-панель с FPS, состоянием рендера, submeshes и дистанцией камеры
- snapshot-подход (`RenderSnapshot`) для безопасной передачи состояния в render loop
- компонентная архитектура рендера (`GeometryDrawEncoder`, `SceneEnvironmentRendering`, `CameraComponent`, `RenderTimingComponent`, `SnapshotBuilder`)
- единый источник истины для GPU-структур и параметров сцены ([`ShaderTypes.h`](Moonforge/MetalEngine/Shaders/Common/ShaderTypes.h) и [`MetalConfiguration.swift`](Moonforge/MetalEngine/Core/MetalConfiguration.swift))
- разделение движка и приложения на уровне исходной структуры и зависимостей; `MetalEngine` пока собирается в составе app target
- жест pinch задаёт целевую дистанцию камеры, а `CameraZoomSmoother` сглаживает приближение и отдаление между кадрами
- локализация интерфейса через String Catalog ([`Localizable.xcstrings`](Moonforge/App/Resources/Localizable.xcstrings)) на английском и русском языках

## О проекте

Moonforge — iOS-приложение для просмотра интерактивных 3D-сцен на Metal. Текущая демо-сцена показывает персонажа Sorceress из USDZ-модели на готическом фоне. Пользователь может вращать камеру вокруг модели, плавно менять расстояние до неё и регулировать чувствительность вращения в настройках.

В сцене используются панорамный фон, каменные арки и постамент, источники света, карта теней (как для моделей с submeshes, так и для процедурной геометрии), 3D-дождь с глубинной картой столкновений, брызгами, процедурными лужами, рябью на воде и намоканием модели, а также HDR/Bloom и анимированные светлячки. Геометрия и материалы модели загружаются через ModelIO и MetalKit. Приложение подготавливает модели, окружение и render pipeline вне `MainActor`, затем переключает сцену на `MainActor`. Первый кадр сцены дожидается готовности окружения, а во время загрузки или переключения отображается `ProgressView`. При ошибке сохраняется предыдущая сцена и показывается сообщение; устаревшие и отменённые запросы не заменяют её.

Интерфейс включает экран сцены, настройки (`Appearance`: `System` / `Light` / `Dark`, `Frame Rate`, `Orbit Sensitivity`), экран `About` и отладочную панель.

## Технологии

- Swift: языковой режим 6 (Swift 6 Strict Concurrency, `SWIFT_VERSION = 6.0`)
- SwiftUI + Observation (`@Observable`) + String Catalog (`Localizable.xcstrings`)
- Swift Testing (`Testing`)
- Metal / MetalKit
- ModelIO
- simd
- iOS 18+

## Структура проекта

```text
Moonforge/
├── App/
│   ├── Coordinator/
│   ├── DI/
│   ├── Resources/
│   │   ├── Models/
│   │   ├── Localizable.xcstrings
│   │   └── *.png
│   └── MoonforgeApp.swift
│
├── Domain/
│   ├── Errors/
│   ├── Logging/
│   ├── Protocols/
│   └── Scene/
│       ├── Protocols/
│       └── UseCases/
│
├── Features/
│   ├── About/
│   ├── Scene/
│   │   ├── Services/
│   │   ├── ViewModels/
│   │   └── Views/
│   └── Settings/
│       ├── Models/
│       ├── Services/
│       ├── ViewModels/
│       └── Views/
│
├── Integrations/
│   └── MetalEngine/
│       ├── Adapters/
│       ├── Composition/
│       ├── Logging/
│       └── UI/
│
├── MetalEngine/
│   ├── Core/
│   ├── ExtensionPoints/
│   ├── Pipeline/
│   ├── Public/
│   │   └── Debug/
│   ├── Rendering/
│   │   ├── Components/
│   │   ├── BaseRenderer.swift
│   │   ├── FrameRenderer.swift
│   │   ├── CameraZoomSmoother.swift
│   │   ├── StoneMeshBuilder.swift
│   │   └── …
│   ├── Resources/
│   │   ├── Meshes/
│   │   └── Textures/
│   ├── Shaders/
│   │   ├── Common/
│   │   ├── Environment/
│   │   ├── Geometry/
│   │   └── PostProcess/
│   └── Utilities/
│       ├── Data/
│       └── Math/
│
├── Info.plist
├── Assets.xcassets
├── Moonforge-Bridging-Header.h
└── Preview Content/
```

`MoonforgeTests/` (повторяет структуру `Features/` и `MetalEngine/`) и `Moonforge.xcodeproj/` находятся рядом с каталогом `Moonforge/` в корне репозитория. В `Moonforge.xcodeproj` используется механизм `PBXFileSystemSynchronizedRootGroup` (Xcode 16+), автоматически синхронизирующий файловую структуру с таргетами сборки: ресурсы из `Moonforge/App/Resources/` (PNG-текстуры, 3D-модели USDZ/OBJ и каталог строк) обрабатываются при сборке. В бандл попадают модели, изображения и скомпилированные локализации.

## Архитектура

### Слои и зависимости

Проект разделён на четыре основные зоны:

- `MetalEngine/` — автономное ядро рендеринга (не зависит от `Domain`, `Features`, `App` и `Integrations`)
- `Domain/` — чистые use cases и app-level контракты (`SceneServiceProtocol`, `Logger`, `ErrorHandler`, `AppError`)
- `Integrations/MetalEngine/` — glue-слой между движком, DI/Domain-слоем и SwiftUI/UIKit
- `App/` и `Features/` — UI, навигация (координатор), DI-контейнер и presentation logic

Фактическое направление зависимостей:

```text
App / Features / Integrations -> Domain
Integrations -> MetalEngine
Features (UI) -> только capability-контракты MetalEngine/Public (и SceneMetalView через UI)
MetalEngine -> только системные фреймворки и собственные типы
```

Ресурсные протоколы (`TextureProtocols.swift`) находятся внутри `MetalEngine/Resources/Textures/`, а use cases в `Domain/Scene/UseCases/` зависят исключительно от `SceneServiceProtocol` и `Logger` (без импорта или знания внутренностей `MetalEngine`).

### Почему `MetalEngine` пока в одном target

На текущем этапе `MetalEngine` собирается в составе основного app target ради простоты разработки:

- зависимости движка от `Domain` и `App` уже устранены, внешний контракт вынесен в `MetalEngine/Public/`
- для compile-time изоляции `public` vs `internal` в будущем достаточно оформить `MetalEngine` как отдельный локальный Swift Package без переписывания внутренних слоёв

### Что считается публичным API движка

Внешний контракт движка находится в `MetalEngine/Public/`:

- `GeometrySwitching`
- `CameraControlling`
- `ObjectRotating`
- `ModelTextureSwitching`
- `MetalRenderable`
- `MetalViewRendering`
- Debug API (`RenderDebugInfo`, `RenderDebugInfoProvider`, `ModelLoadStatus`) в `MetalEngine/Public/Debug/`

Внутренние компоненты рендера находятся в `MetalEngine/Rendering/` (`BaseRenderer`, `SceneRenderer`, `GothicEnvironment`, `RainSystem`, `SceneEnvironmentRendering`, `BloomPostProcessor`, `MetalViewDelegate`, `Components/`).

### Где живёт интеграция с приложением

Всё, что связывает приложение с `MetalEngine`, находится в `Integrations/MetalEngine/`:

- `Adapters/` — адаптер [`SceneServiceAdapter`](Moonforge/Integrations/MetalEngine/Adapters/SceneServiceAdapter.swift), реализующий `SceneServiceProtocol` поверх capability-протоколов движка
- `Composition/` — app-specific bootstrap и настройка сцены (`SceneRendererBootstrap`)
- `Logging/` — bridge между app `Logger` и `MetalLogger`
- `UI/` — SwiftUI/MTKView интеграция (`SceneMetalView` и `GestureCoordinator`)

Если тип можно использовать повторно без знания о `App`, `Features` и `Domain`, он живёт в `MetalEngine/`, а не в `Integrations/`.

### Компоненты рендера

**`CameraComponent`**

- потокобезопасно управляет камерой (`OSAllocatedUnfairLock`)
- поддерживает `orbit`, `pan`, `zoom`, `reset`
- отдаёт snapshot состояния для `SnapshotBuilder`

**[`FrameRenderer`](Moonforge/MetalEngine/Rendering/FrameRenderer.swift)**

- хранит снимок сцены, окружение и процессор Bloom под отдельными блокировками
- кодирует карты глубины, основной проход и Bloom, затем отправляет командный буфер на выполнение
- возвращает `true`, если кадр отправлен на показ. По этому признаку `BaseRenderer` обновляет счётчик FPS

**`RenderTimingComponent`**

- отслеживает `deltaTime`
- вычисляет средний FPS по отправленным кадрам за интервал от 0,25 с. Обновления снимка сцены от жестов не увеличивают счётчик
- используется для render diagnostics

**`SnapshotBuilder`**

- строит immutable `RenderSnapshot` (включая `ShadowVertexLayout` из `vertexDescriptor`)
- связывает камеру, матрицы (`Uniforms`), pipeline, submeshes и текстуры

**`GeometryDrawEncoder`**

- инкапсулирует рендеринг модели: раздельные opaque и отсортированные по глубине transparent проходы для submeshes, а также отрисовку процедурной геометрии

**`SceneEnvironmentRendering`, `GothicEnvironment` и `RainSystem`**

- [`StoneMeshBuilder`](Moonforge/MetalEngine/Rendering/StoneMeshBuilder.swift) создаёт геометрию пола, постамента, арок и фонарей
- `SceneEnvironmentRendering` и его реализации отделяют рендер окружения (небо, каменный постамент и арки, лужи с рябью, туман, параметры луны, карту теней, частицы-светлячки и дождь) от `BaseRenderer`
- `GothicEnvironment` кэширует shadow pipelines по `ShadowVertexLayout`, поддерживая тени как от `ModelIOGeometry`, так и от процедурной геометрии без жёстко зашитого vertex stride
- `RainSystem` строит карту глубины вдоль направления падения капель с учётом ветра для столкновений дождя с геометрией, рендерит капли, брызги и передаёт параметры намокания/подтёков модели и поверхности (`SceneRain.h`)

## Расширение движка

`MetalEngine` спроектирован так, чтобы его можно было расширять без размывания границ:

- `ExtensionPoints/GeometryRegistry.swift` — регистрация новых `GeometrySource`
- `Resources/` — новые mesh/texture/resource providers
- `Rendering/SceneEnvironmentRendering.swift` — подключаемые окружения сцены через `attachEnvironment(_:)`
- `Core/RendererFactory.swift` и `Integrations/MetalEngine/Composition/` — создание и сборка renderer и демо-сцены
- `Public/` capability-протоколы — внешний способ управления renderer

Ориентиры развития:

- product policy не зашивается в core renderer
- включение blending задаётся явно на уровне `GeometrySource.isBlendingEnabled`, а не по имени шейдера
- общие структуры `Uniforms`, `FogParameters`, `MoonParameters`, `ModelParams`, `SceneLightingParameters`, `SceneEnvironmentParameters`, `RainParameters`, `FireflyParameters`, `BloomParameters` и `BufferIndex` берутся напрямую из [`ShaderTypes.h`](Moonforge/MetalEngine/Shaders/Common/ShaderTypes.h) через `Moonforge-Bridging-Header.h`

## Конфигурация

Единый файл настроек движка и тонкой настройки сцены находится в [`Moonforge/MetalEngine/Core/MetalConfiguration.swift`](Moonforge/MetalEngine/Core/MetalConfiguration.swift). Он объединяет CPU-конфигурацию (`Shaders`, `Scene`, `Camera`, `Geometry`, `Rotation`, `Performance`, `Resources`) и GPU-параметры (`Moon`, `Fog`, `Lighting`, `Shadows`, `Environment`, `Rain`, `Fireflies`, `Bloom`), которые упаковываются через `.shaderParameters` в bridged-структуры из `ShaderTypes.h`.

| Параметр | Значение |
| --- | --- |
| Обычная дистанция камеры | `2.8` |
| Начальная дистанция для Sorceress/USDZ | `3.6` |
| Допустимая дистанция камеры | `0.5...5.0` |
| Поле зрения | `π / 4` |
| Near / far clipping | `0.1 / 100.0` |
| Карта теней / depth-карта дождя | `2048 × 2048` / `1024 × 1024` |
| Капли дождя / брызги / светлячки | `1600` / `360` / `50` |
| Уровни Bloom-пирамиды | `4` (`rgba16Float`) |
| Размер fallback-текстуры | `256 × 256` |
| Лимит pipeline-кэша | `128` записей |

Настройки приложения ([`Settings`](Moonforge/Features/Settings/Models/Settings.swift)): тема оформления (`appearance`: `AppAppearance` — `system` по умолчанию, `light`, `dark`, с обратной миграцией со старого ключа `isDarkModeEnabled`), частота кадров (`30`, `60` или `120` FPS, по умолчанию `60`) и чувствительность орбиты камеры (`rotationSensitivity`, по умолчанию `0.005`, допустимый диапазон `0.000001...0.1`, диапазон UI-слайдера `0.001...0.015`).

## Правила развития структуры

- Код, не знающий о приложении (`App`, `Features`, `Domain`), идёт в `MetalEngine/`
- Код, связывающий движок с UI, DI, логированием приложения или domain-слоем, идёт в `Integrations/MetalEngine/`
- Продуктовые сценарии, экраны, настройки и навигация остаются в `App/`, `Features/` и `Domain/`
- Новые capability-контракты renderer добавляются в `MetalEngine/Public/` (debug-модели — в `MetalEngine/Public/Debug/`)

## Потоки и кадрирование

`MTKView` работает в режиме непрерывного рендеринга (`enableSetNeedsDisplay = false`) и ставится на паузу (`isPaused`) при уходе приложения из активного состояния (`scenePhase != .active`) или при переходе на дочерние экраны `NavigationStack` (`Settings`, `About`, `Error`), одновременно останавливая фоновый debug-поллинг и сбрасывая тайминг (`resetTiming()`) при возврате. Вызов `updateRenderSnapshot()` выполняется синхронно перед кодированием кадра без лишних `Task { @MainActor }`.

UI-жесты и изменения камеры выполняются на `@MainActor`. `SnapshotBuilder` собирает immutable `RenderSnapshot`, а `FrameRenderer` защищает публикацию и чтение снимка и окружения с помощью `OSAllocatedUnfairLock`. Настройка, загрузка окружения и отложенная очистка renderer связаны поколением (`lifecycleGeneration`), чтобы очистка старого setup не удаляла ресурсы нового; `MTLLibrary` создаётся один раз и переиспользуется в `BaseRenderer`, `BloomPostProcessor` и `GothicEnvironment`.

### Загрузка и переключение моделей

Начальная загрузка и переключение моделей из UI используют `switchGeometryAsync(named:)`. `GeometryRegistry` поддерживает асинхронные фабрики, `ModelIOGeometryCache.prepare` и `GothicEnvironment.prepare` помечены `@concurrent` (чтение ассета, подготовка mesh и текстур выполняются вне `MainActor`), а `PipelineManager.createPipelineAsync` компилирует и кэширует `MTLRenderPipelineState` асинхронно до коммита сцены на `@MainActor`.

Старая сцена продолжает использовать свой snapshot до готовности новой при переключении, а на холодном старте первый кадр ожидает готовности `GothicEnvironment` при активном индикаторе загрузки. Перед заменой проверяются отмена задачи, актуальность запроса и поколение renderer.

### HDR и Bloom

Сцена и промежуточный MSAA-буфер используют `rgba16Float`, сохраняя значения яркости выше `1` до извлечения Bloom. Для Bloom яркие участки извлекаются в текстуру с четвертью ширины и высоты кадра. Затем три прохода уменьшают разрешение, а три обратных прохода объединяют уровни пирамиды. Результат смешивается с исходной сценой. Перед выводом в SDR-drawable (`bgra8Unorm_srgb`) применяется fitted ACES tone mapping. При поддержке устройства используется MSAA 4×, иначе 1×.

## Debug-панель

В левом верхнем углу сцены виден счётчик FPS. До первого замера он показывает `-- FPS`. В настройках можно выбрать целевую частоту 30, 60 или 120 FPS. Приложение передаёт её в `MTKView.preferredFramesPerSecond`. В [Info.plist](Moonforge/Info.plist) включён `CADisableMinimumFrameDurationOnPhone`. Фактическая частота зависит от дисплея и нагрузки. Счётчик измеряет отправку кадров на показ, а не физическую частоту обновления экрана.

Кнопка с ползунками открывает отладочную панель. В ней можно выбрать `usdz` (Sorceress), `model` (икосфера) или `cube` и переключить текстуры модели.

Панель [`RenderDebugPanel`](Moonforge/Features/Scene/Views/RenderDebugPanel.swift) (внутри прокручиваемого `.sheet` с адаптацией под Dynamic Type) отображает:

- FPS
- Session ID
- Geometry и переключение доступных геометрий
- Pipelines (размер кэша)
- Snapshot / Texture status
- Model status
- Submeshes (общее число и с текстурами)
- CamZ (текущее расстояние камеры)
- переключатель ModelTex (вкл/выкл текстур модели)

## Модели, кэши и ограничения

Ресурсы моделей хранятся в:

```text
Moonforge/App/Resources/Models/
```

Сейчас в бандле лежат `Sorceress.usdz` и `icosphere.obj`; `cube` создаётся процедурно через `CubeGeometry`. Геометрия ModelIO хранится в LRU-кэше вместимостью до 5 вариантов; ключ учитывает имя, расширение, bundle и начальную дистанцию камеры.

`TextureRepository` использует внедрённые `TextureLoading`, `StringTextureCaching` и `TextureFactory`, загружает текстуры асинхронно, защищает публикацию проверкой `generation` под `stateLock` и при ошибке создаёт checkerboard fallback-текстуру с mipmap-уровнями. Текстуры материалов ModelIO загружаются внутри `ModelIOGeometry` через `MTKTextureLoader`. Кэши ограничивают число записей (а не объём памяти в байтах); уход в фон (`scenePhase != .active`) и переходы по `NavigationStack` ставят рендер и debug-поллинг на паузу, специальной обработки memory warnings пока нет.

## Диагностика JPEG-текстур Sorceress

В симуляторе iPhone 18 Pro с iOS 27 воспроизводятся сообщения:

```text
CVPixelBufferCreate returned err -6680. width 2048, height 2048, pixel format RGBA
CVPixelBufferCreate returned err -6680. width 1024, height 1024, pixel format RGBA
```

`-6680` — [`kCVReturnInvalidPixelFormat`](https://developer.apple.com/documentation/corevideo/kcvreturninvalidpixelformat): запрошенный формат не поддерживается для этого буфера. Это не код ошибки нехватки памяти.

Диагностика LLDB 14 октября 2026 года установила источник: `ModelIOGeometry.init` → `asset.loadTextures()` → ModelIO → CoreGraphics → JPEG-декодер ImageIO → CMPhoto → `CVPixelBufferCreate`. Размеры соответствуют двум emission-картам внутри `Sorceress.usdz`:

- `0/Material.002_emissive_scale0.jpg` — 2048×2048;
- `0/Material_emissive.jpg` — 1024×1024.

После сообщений подготовка модели завершается корректно, а emission-текстуры у всех submesh создаются в формате `rgba8Unorm_srgb`.

## Проверенная среда и результаты

Локальная проверка прошла 18 декабря 2026 года.

- `Moonforge` и `MoonforgeTests` собираются в режиме Swift 6 (`BuildProject`) без ошибок.
- Полный прогон `MoonforgeTests` (`RunAllTests`): **141 из 141**, без ошибок и пропусков.
- SwiftLint 0.65.1 проверил 86 Swift-файлов в строгом режиме без кеша. **0 предупреждений и 0 ошибок**.
- Включены регрессионные проверки ABI bridged-структур (`Uniforms`, `FogParameters`, `MoonParameters`, `ModelParams`, `SceneLightingParameters`, `SceneEnvironmentParameters`, `RainParameters`, `FireflyParameters`, `BloomParameters`, `BufferIndex`), существования шейдеров из `MetalConfiguration.Shaders`, `RainSystem`, `GothicEnvironment` (дождь и рябь), `BloomPostProcessor`, динамического `ShadowVertexLayout`, `PipelineManager.createPipelineAsync`, миграции `AppAppearance` в `SettingsViewModel`, жизненного цикла загрузки/паузы в `SceneViewModel` и конкурентности (`TextureRepositoryConcurrencyTests`, `LRUCacheTests`, `TextureCacheTests`).

## Тестирование

`MoonforgeTests/` структурирован по слоям (`Features/Scene/`, `Features/Settings/`, `MetalEngine/Rendering/`, `MetalEngine/Resources/`, `MetalEngine/Utilities/`) и использует **Swift Testing** (`@Suite`, `@Test`, `#expect`, `#require`). Тесты покрывают управление камерой, матрицы проекции/вида, построение `RenderSnapshot` и `ShadowVertexLayout`, `SubmeshColorPass` и сортировку прозрачных submeshes, bridged C/Metal-структуры и `MetalConfiguration`, `BloomPostProcessor`, `RainSystem` и `GothicEnvironment`, кэши и асинхронную компиляцию пайплайнов, тайминг рендера и интервалы обновления FPS, use cases, debug-сервис, локализованную модель настроек и view models сцены и настроек.

## Сборка и запуск

Открывайте `Moonforge.xcodeproj`, схема приложения — `Moonforge`, тестовый target — `MoonforgeTests`. Имя продукта, Swift-модуль и отображаемое имя приложения — `Moonforge`.

Bundle ID приложения `qwerty.MyMetal` и тестового bundle `qwerty.MyMetalTests` сохранены при переименовании для совместимости с существующими настройками.

```bash
# Проверка стиля из корня репозитория при установленном SwiftLint
swiftlint lint --strict --no-cache

# Сборка
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge -destination 'generic/platform=iOS Simulator' build

# Тесты
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

Если iPhone 18 Pro не установлен, выберите доступный симулятор следующей командой и подставьте его имя в команду запуска тестов.

```bash
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge -showdestinations
```

## Требования

- iOS 18+ (deployment target проекта).
- Xcode с поддержкой Swift 6 (`SWIFT_VERSION = 6.0` со строгой проверкой параллелизма).
- Metal-устройство для рендеринга и соответствующих тестов.

## Лицензии

Для кода проекта заявлена лицензия MIT. Отдельного файла `LICENSE` в репозитории нет. Модель Sorceress/USDZ, панорама и текстуры — отдельные ресурсы; перед распространением приложения необходимо проверить и указать условия лицензии каждого ассета.
