# Moonforge

Интерактивная 3D-сцена для iOS на **Metal, SwiftUI и Swift 6**. По умолчанию открывается модель Sorceress из USDZ. Камера вращается вокруг модели, а расстояние до неё плавно меняется жестом масштабирования.

<img src="docs/moonforge-simulator.jpg" width="300" alt="Модель Sorceress на фоне каменных арок в сцене Moonforge" />

*Кадр из приложения на симуляторе iPhone 18 Pro.*

[Сборка и запуск](#сборка-и-запуск) · [Debug-панель](#debug-панель) · [Архитектура](#архитектура) · [Результаты проверок](#проверенная-среда-и-результаты)

## Быстрый старт

1. Откройте `Moonforge.xcodeproj` в Xcode и выберите схему `Moonforge`.
2. Выберите симулятор или устройство с iOS 18+ и поддержкой Metal. Запустите приложение через **Run**.
3. Проведите по сцене, чтобы повернуть камеру. Сведите или разведите пальцы для изменения расстояния. В симуляторе можно также удерживать **Shift** и перетаскивать указатель по вертикали.
4. Нажмите кнопку с ползунками, чтобы переключаться между `usdz` (Sorceress), `model` (икосфера) и `cube`. Кнопка с шестерёнкой открывает настройки темы, частоты кадров и чувствительности камеры.

## О проекте

[SceneView](Moonforge/Features/Scene/Views/SceneView.swift) встраивает `MTKView` в SwiftUI. [SceneRenderer](Moonforge/MetalEngine/Rendering/SceneRenderer.swift) подготавливает окружение и начальную геометрию. Модели USDZ и OBJ загружаются через ModelIO и MetalKit, куб создаётся программно.

Сцена включает панораму, каменные арки, постамент, тени и анимированные светлячки. Отдельная карта глубины определяет столкновения капель дождя с геометрией. Шейдеры имитируют брызги, намокание поверхностей и рябь в лужах. Рендерер обрабатывает освещение и Bloom в HDR и выводит результат в SDR.

Интерфейс использует SwiftUI и Observation. Английские и русские строки интерфейса и сообщений об ошибках хранятся в [Localizable.xcstrings](Moonforge/App/Resources/Localizable.xcstrings). В отладочной панели используются технические названия на английском языке.

## Требования

- Минимальная версия системы в проекте — iOS 18.0.
- Для сборки нужен Xcode с компилятором Swift, который поддерживает `@concurrent`, и инструментами компиляции Metal. Языковой режим обоих таргетов — Swift 6 (`SWIFT_VERSION = 6.0`).
- Для рендеринга и тестов Metal требуется доступный `MTLDevice`. SwiftLint запускается отдельно и для сборки приложения не требуется.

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

Дерево показывает исходники приложения. В корне репозитория также находятся проект `Moonforge.xcodeproj`, [тесты](MoonforgeTests/), [руководство по потокобезопасности](MetalEngine/THREAD_SAFETY.md) и [инструкция по SwiftLint](SWIFTLINT.md). Xcode синхронизирует каталоги приложения и тестов с соответствующими таргетами через `PBXFileSystemSynchronizedRootGroup`.

## Архитектура

### Слои и зависимости

| Каталог | Ответственность |
| --- | --- |
| [App](Moonforge/App/) | Запуск, навигация, ресурсы и сборка зависимостей. [DIContainer](Moonforge/App/DI/DIContainer.swift) создаёт `SceneRenderer` и передаёт его в сценарии и модель экрана. |
| [Features](Moonforge/Features/) | Экраны сцены, настроек и информации о приложении, их модели и сервисы. |
| [Domain](Moonforge/Domain/) | Сценарии переключения геометрии и текстур, протоколы сервисов, логирование и ошибки приложения. |
| [Integrations/MetalEngine](Moonforge/Integrations/MetalEngine/) | Адаптеры сервисов и логирования, регистрация демо-сцены и связь SwiftUI с MetalKit. |
| [MetalEngine](Moonforge/MetalEngine/) | Рендеринг, камера, шейдеры, загрузка ресурсов и кэши. |

Движок и приложение собираются в одном таргете `Moonforge`. Каталоги задают логические границы внутри общего Swift-модуля. Например, [SceneMetalView](Moonforge/Integrations/MetalEngine/UI/SceneMetalView.swift) использует частоту кадров из настроек приложения, а для управления камерой обращается к контрактам движка.

### Что считается публичным API движка

Внешний контракт движка находится в `MetalEngine/Public/`:

- `GeometrySwitching`
- `CameraControlling`
- `ObjectRotating`
- `ModelTextureSwitching`
- `MetalRenderable` и `MetalRendererDelegate`
- `MetalViewRendering`
- Debug API (`RenderDebugInfo`, `RenderDebugInfoProvider`, `ModelLoadStatus`) в `MetalEngine/Public/Debug/`

Внутренние компоненты рендера находятся в `MetalEngine/Rendering/` (`BaseRenderer`, `SceneRenderer`, `GothicEnvironment`, `RainSystem`, `SceneEnvironmentRendering`, `BloomPostProcessor`, `MetalViewDelegate`, `Components/`).

### Где живёт интеграция с приложением

[SceneRendererBootstrap](Moonforge/Integrations/MetalEngine/Composition/SceneRendererBootstrap.swift) регистрирует геометрию демо-сцены. [SceneServiceAdapter](Moonforge/Integrations/MetalEngine/Adapters/SceneServiceAdapter.swift) реализует `SceneServiceProtocol` через протоколы движка. `GestureCoordinator` передаёт жесты камере и удерживает делегат `MTKView`.

### Компоненты рендера

**`CameraComponent`**

- потокобезопасно управляет камерой (`OSAllocatedUnfairLock`)
- поддерживает `orbit`, `pan`, `applyPinch` и `reset`
- отдаёт snapshot состояния для `SnapshotBuilder`

**[`FrameRenderer`](Moonforge/MetalEngine/Rendering/FrameRenderer.swift)**

- хранит снимок сцены, окружение и процессор Bloom под отдельными блокировками
- кодирует карты глубины, основной проход и Bloom, затем отправляет командный буфер на выполнение
- возвращает `true`, если кадр отправлен на показ. По этому признаку `BaseRenderer` обновляет счётчик FPS

**`RenderTimingComponent`**

- отслеживает `deltaTime`
- вычисляет средний FPS по отправленным кадрам за интервал от 0,25 с. Обновления снимка сцены от жестов не увеличивают счётчик
- принимает явную метку времени в `updateFrame(at:)`, чтобы тесты могли проверять интервалы без ожидания по таймеру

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

Для добавления модели зарегистрируйте фабрику `GeometrySource` в `SceneRendererBootstrap`. [GeometryRegistry](Moonforge/MetalEngine/ExtensionPoints/GeometryRegistry.swift) поддерживает синхронную и асинхронную фабрики для одного имени. При вызове `makeAsync` приоритет получает асинхронная фабрика. Параметр `GeometrySource.isBlendingEnabled` управляет смешиванием цветов.

Для собственного окружения реализуйте [SceneEnvironmentRendering](Moonforge/MetalEngine/Rendering/SceneEnvironmentRendering.swift) и подключите его через `attachEnvironment(_:)`. Общие структуры для Swift и Metal определены в [ShaderTypes.h](Moonforge/MetalEngine/Shaders/Common/ShaderTypes.h) и доступны в Swift через [Moonforge-Bridging-Header.h](Moonforge/Moonforge-Bridging-Header.h).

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

### Настройки приложения

[Settings](Moonforge/Features/Settings/Models/Settings.swift) задаёт значения по умолчанию. [SettingsViewModel](Moonforge/Features/Settings/ViewModels/SettingsViewModel.swift) проверяет входные значения до сравнения с текущими. Если после проверки значение осталось прежним, повторной записи в `UserDefaults` нет.

| Параметр | По умолчанию | Доступные значения |
| --- | --- | --- |
| Тема | Системная | Системная, светлая, тёмная. При загрузке учитывается прежний ключ `isDarkModeEnabled`. |
| Целевая частота кадров | 60 FPS | 30, 60 или 120 FPS |
| Чувствительность вращения | `0.005` (1×) | Ползунок от `0.001` до `0.015` с шагом `0.0005`. Модель допускает диапазон `0.000001...0.1`. |

## Потоки и кадрирование

[MetalViewDelegate](Moonforge/MetalEngine/Rendering/MetalViewDelegate.swift) обновляет снимок на `MainActor` при изменении размера и перед отрисовкой. Если ширина или высота области отрисовки неположительна, `BaseRenderer` сбрасывает снимок. Когда размер снова становится допустимым, снимок строится заново. Для отправки кадра нужны и снимок, и подготовленное окружение с текстурами и сэмплером.

При переходе на дочерний экран или выходе приложения из активного состояния рендеринг и опрос отладочных данных приостанавливаются. При возврате таймер сбрасывается. Каждый вызов `setup` начинает новое поколение рендерера. Отложенная очистка проверяет поколение, прежде чем освобождать ресурсы. Подробности приведены в [THREAD_SAFETY.md](MetalEngine/THREAD_SAFETY.md).

### Загрузка и переключение моделей

Начальная загрузка и выбор модели в интерфейсе используют `switchGeometryAsync(named:)`. Подготовка модели и окружения выполняется вне `MainActor` через `@concurrent`. `PipelineManager.createPipelineAsync` асинхронно компилирует состояние конвейера. Перед заменой геометрии рендерер проверяет отмену, идентификатор запроса и поколение текущей сессии.

### Восстановление после ошибки

[SceneViewModel](Moonforge/Features/Scene/ViewModels/SceneViewModel.swift) хранит ошибки рендерера и геометрии отдельно. Действие кнопки «Повторить» зависит от этапа сбоя.

| Сбой | Поведение приложения |
| --- | --- |
| Настройка рендерера или подготовка окружения | Ошибка остаётся видимой даже после успешного выбора другой модели. «Повторить» заново запускает настройку сцены. |
| Загрузка начальной модели | «Повторить» запускает настройку сцены с начальной геометрией. |
| Переключение модели вручную | Предыдущая геометрия остаётся на экране. «Повторить» загружает выбранную модель ещё раз. |

Если во время переключения модели произошёл сбой окружения, приоритет получает восстановление рендерера.

### HDR и Bloom

Сцена и промежуточный MSAA-буфер используют `rgba16Float`, сохраняя значения яркости выше `1` до извлечения Bloom. Для Bloom яркие участки извлекаются в текстуру с четвертью ширины и высоты кадра. Затем три прохода уменьшают разрешение, а три обратных прохода объединяют уровни пирамиды. Результат смешивается с исходной сценой. Перед выводом в SDR-drawable (`bgra8Unorm_srgb`) применяется fitted ACES tone mapping. При поддержке устройства используется MSAA 4×, иначе 1×.

## Debug-панель

В левом верхнем углу сцены виден счётчик FPS. До первого замера он показывает `-- FPS`. В настройках можно выбрать целевую частоту 30, 60 или 120 FPS. Приложение передаёт её в `MTKView.preferredFramesPerSecond`. В [Info.plist](Moonforge/Info.plist) включён `CADisableMinimumFrameDurationOnPhone`. Фактическая частота зависит от дисплея и нагрузки. Счётчик измеряет отправку кадров на показ, а не физическую частоту обновления экрана.

[Панель отладки](Moonforge/Features/Scene/Views/RenderDebugPanel.swift) открывается кнопкой с ползунками. Потяните панель вверх, чтобы развернуть её. При увеличенном размере текста подписи и значения размещаются друг под другом. При переходе в настройки панель закрывается.

| Поле | Что показывает или меняет |
| --- | --- |
| `FPS`, `Session` | Частота отправки кадров и первые восемь символов идентификатора сессии |
| `Geometry`, `Select` | Текущая геометрия и выбор другой модели |
| `Pipelines` | Число записей в кэше конвейеров |
| `Snapshot`, `Texture` | Готовность снимка и основной текстуры |
| `Model`, `Submeshes` | Статус модели, количество частей сетки и число частей с текстурой базового цвета |
| `CamZ` | Текущее расстояние камеры |
| `ModelTex` | Включение и отключение текстур модели. Цвет процедурного куба задаётся в вершинах. |

## Модели, кэши и ограничения

В [каталоге моделей](Moonforge/App/Resources/Models/) находятся `Sorceress.usdz` и `icosphere.obj`. Текстуры материалов загружает `ModelIOGeometry` через `MTKTextureLoader`.

- [ModelIOGeometryCache](Moonforge/MetalEngine/Resources/Meshes/ModelIOGeometryCache.swift) хранит до пяти вариантов модели. Ключ включает имя ресурса, расширение, URL бандла и начальную дистанцию камеры. Одновременные асинхронные запросы одного ключа разделяют одну задачу. Отмена одного запроса сохраняет работу для остальных. `remove` и `clear` исключают повторную запись устаревших результатов.
- [TextureRepository](Moonforge/MetalEngine/Resources/Textures/TextureRepository.swift) проверяет поколение загрузки при публикации. Параллельные запросы текстуры могут выполняться независимо. Если один из них уже завершился успешно, поздняя ошибка другого запроса не заменит текстуру резервной шахматной текстурой.
- [PipelineManager](Moonforge/MetalEngine/Pipeline/PipelineManager.swift) обновляет поколение при `cleanup()` и очищает кэши конвейеров и состояний глубины. Результат компиляции из предыдущего поколения отклоняется с `CancellationError`.

Лимиты кэшей задаются числом записей. Расход памяти зависит от размеров моделей и текстур. Специальной обработки предупреждений о нехватке памяти пока нет.

## Диагностика JPEG-текстур Sorceress

При диагностике на симуляторе iPhone 18 Pro с iOS 27 наблюдались следующие сообщения.

```text
CVPixelBufferCreate returned err -6680. width 2048, height 2048, pixel format RGBA
CVPixelBufferCreate returned err -6680. width 1024, height 1024, pixel format RGBA
```

`-6680` — [`kCVReturnInvalidPixelFormat`](https://developer.apple.com/documentation/corevideo/kcvreturninvalidpixelformat): запрошенный формат не поддерживается для этого буфера. Это не код ошибки нехватки памяти.

Диагностика LLDB 14 октября 2026 года установила источник: `ModelIOGeometry.init` → `asset.loadTextures()` → ModelIO → CoreGraphics → JPEG-декодер ImageIO → CMPhoto → `CVPixelBufferCreate`. Размеры соответствуют двум emission-картам внутри `Sorceress.usdz`:

- `0/Material.002_emissive_scale0.jpg` — 2048×2048;
- `0/Material_emissive.jpg` — 1024×1024.

В том запуске подготовка модели завершилась корректно. Текстуры свечения для всех частей сетки были созданы в формате `rgba8Unorm_srgb`.

## Проверенная среда и результаты

Последняя локальная проверка — **19 декабря 2026 года**. Использовались Xcode 27.3 (27C47), компилятор Swift 6.4.4 и симулятор iPhone 18 Pro с iOS 27.3.

| Проверка | Результат |
| --- | --- |
| Сборка приложения для симулятора | Debug и Release успешно собраны |
| Swift Testing, Debug | 158 из 158 тестов в 15 наборах, без пропусков |
| Swift Testing, Debug с Thread Sanitizer | 158 из 158 тестов, без пропусков и сообщений о гонках данных |
| SwiftLint 0.65.1, строгий режим без кэша | 87 Swift-файлов, 0 нарушений |

На симуляторе проверены поворот экрана, закрытие панели при переходе в настройки и её вёрстка с увеличенным текстом. В отдельной диагностической сборке с искусственным сбоем окружения проверены русское сообщение об ошибке, сохранение кнопки «Повторить» при смене модели и восстановление сцены.

На физическом устройстве в этом прогоне не проверялись стабильность 120 FPS, нагрузка на GPU, расход памяти и энергии, мультитач и VoiceOver.

## Тестирование

[MoonforgeTests](MoonforgeTests/) использует Swift Testing. [Схема Moonforge](Moonforge.xcodeproj/xcshareddata/xcschemes/Moonforge.xcscheme) запускает тесты в Debug. Принудительная сборка тестов в Release завершается ошибкой, поскольку тесты используют `@testable import Moonforge`, а приложение в Release собирается без `-enable-testing`.

| Набор | Что проверяет |
| --- | --- |
| [SceneViewModelTests](MoonforgeTests/Features/Scene/SceneViewModelTests.swift) | Повторная загрузка, приоритет ошибок, смена геометрии, пауза и восстановление снимка после нулевого размера |
| [SettingsViewModelTests](MoonforgeTests/Features/Settings/SettingsViewModelTests.swift) | Миграция темы, проверка настроек и исключение лишних сохранений |
| [ResourceInvalidationTests](MoonforgeTests/MetalEngine/Resources/ResourceInvalidationTests.swift) | Совместная загрузка модели, отмена отдельного запроса и очистка кэшей во время работы |
| [TextureRepositoryConcurrencyTests](MoonforgeTests/MetalEngine/Resources/TextureRepositoryConcurrencyTests.swift) | Попадание в кэш, отмена, поздняя ошибка загрузки и публикация после очистки |
| [SnapshotBuilderTests](MoonforgeTests/MetalEngine/Rendering/SnapshotBuilderTests.swift) | Матрицы, соответствие структур Swift и Metal, отсутствие окружения, Bloom, дождь и рябь |
| [RenderTimingComponentTests](MoonforgeTests/MetalEngine/Rendering/RenderTimingComponentTests.swift) | Ограничение времени кадра, интервалы обновления FPS и сброс таймера |

## Сборка и запуск

Выполняйте команды из корня репозитория. Сначала найдите доступный симулятор.

```bash
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge -showdestinations
```

В примере используется симулятор из последней проверки. Подставьте имя устройства и версию iOS из вашего списка в `destination`.

```bash
destination='platform=iOS Simulator,name=iPhone 18 Pro,OS=27.3'

# Сборка приложения
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge \
  -configuration Debug -destination "$destination" build

xcodebuild -project Moonforge.xcodeproj -scheme Moonforge \
  -configuration Release -destination "$destination" build

# Полный прогон тестов
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge \
  -configuration Debug -destination "$destination" -parallel-testing-enabled NO test

# Тесты с Thread Sanitizer
xcodebuild -project Moonforge.xcodeproj -scheme Moonforge \
  -configuration Debug -destination "$destination" -parallel-testing-enabled NO \
  -enableThreadSanitizer YES test

# Отдельная проверка стиля
swiftlint lint --strict --no-cache
```

В таргете приложения нет фазы запуска SwiftLint. Установка и правила описаны в [SWIFTLINT.md](SWIFTLINT.md).

Имя продукта, модуля Swift и приложения — `Moonforge`. Идентификаторы бандлов сохранены для совместимости с прежними настройками сборки. Приложение использует `qwerty.MyMetal`, тесты — `qwerty.MyMetalTests`.

## Лицензии

Для кода проекта заявлена лицензия MIT. Отдельного файла `LICENSE` в репозитории нет. Модель Sorceress/USDZ, панорама и текстуры — отдельные ресурсы; перед распространением приложения необходимо проверить и указать условия лицензии каждого ассета.
