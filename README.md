<img src="Moonforge/Assets.xcassets/AppIcon.appiconset/Moonforge.png" width="88" alt="Moonforge" />

# Moonforge

[![CI](https://github.com/YauheniKozich/Moonforge/actions/workflows/ci.yml/badge.svg)](https://github.com/YauheniKozich/Moonforge/actions/workflows/ci.yml) · **Русский** · [English](README.en.md)

Интерактивная 3D-сцена для iOS на **Metal, MetalFX, SwiftUI и Swift 6**. По умолчанию открывается модель Sorceress из USDZ. Вращайте камеру, меняйте положение Луны и наблюдайте, как тени и отражения меняются под дождём.

<table>
  <tr>
    <td align="center">
      <img src="docs/moonforge-portrait.gif" width="240" alt="Moonforge — портретный режим на iPhone 12" /><br />
      <sub>Портретный режим · <a href="docs/moonforge-portrait.mp4">полное видео (MP4, 3.6 МБ)</a></sub>
    </td>
    <td align="center">
      <img src="docs/moonforge-landscape.gif" width="440" alt="Moonforge — альбомный режим на iPhone 12" /><br />
      <sub>Альбомный режим · <a href="docs/moonforge-landscape.mp4">полное видео (MP4, 2.6 МБ)</a></sub>
    </td>
  </tr>
</table>

*Записи работы приложения на физическом **iPhone 12** (EDR HDR, дождь, лужи на постаменте, капли с плаща и управление углом Луны).*

[Быстрый старт](#быстрый-старт) · [Рендеринг сцены](#рендеринг-сцены) · [Performance](#performance) · [Архитектура](#архитектура) · [Debug-панель](#debug-панель) · [Сборка и запуск](#сборка-и-запуск)

## Быстрый старт

1. Откройте `Moonforge.xcodeproj` в Xcode и выберите схему `Moonforge`.
2. Выберите симулятор или устройство с iOS 18+ и поддержкой Metal. Запустите приложение через **Run**.
3. Проведите по сцене, чтобы повернуть камеру. Сведите или разведите пальцы для изменения расстояния. В симуляторе можно также удерживать **Shift** и перетаскивать указатель по вертикали.
4. Нажмите кнопку с ползунками, чтобы переключаться между `usdz` (Sorceress), `model` (икосфера) и `cube`. Кнопка с шестерёнкой открывает настройки темы, частоты кадров, чувствительности камеры и лунного освещения.

## О проекте

[SceneView](Moonforge/Features/Scene/Views/SceneView.swift) встраивает `MTKView` в SwiftUI. [SceneRenderer](Moonforge/MetalEngine/Rendering/SceneRenderer.swift) подготавливает окружение и начальную геометрию. Модели USDZ и OBJ загружаются через ModelIO, MetalKit и встроенный [USDZArchiveReader](Moonforge/MetalEngine/Resources/Meshes/USDZArchiveReader.swift), куб создаётся программно.

Сцена включает панораму, каменные арки, фонари, светлячков и мокрый постамент. В лужах видны отражение силуэта и круги от капель. Мягкое контактное затенение подчёркивает опору модели на камень.

Интерфейс использует SwiftUI и Observation. Английские и русские строки интерфейса и сообщений об ошибках хранятся в [Localizable.xcstrings](Moonforge/App/Resources/Localizable.xcstrings). В отладочной панели используются технические названия на английском языке.

## Рендеринг сцены

### Как строится кадр

```mermaid
flowchart TD
    Model["Модель и камера"] --> Snapshot["SnapshotBuilder · снимок сцены"]
    Setup["GothicEnvironment.prepare"] --> Env["Окружение и конвейер теней USDZ"]
    Snapshot --> Frame["FrameRenderer.submit · MainActor"]
    Env --> Frame
    Frame --> Depth["Карты теней и глубины дождя · при необходимости"]
    Depth --> Scene["HDR · геометрия, небо, светлячки и дождь"]
    Scene --> Bloom["Пирамида Bloom"]
    Bloom --> Output["Запрос drawable · MetalFX при поддержке · композит"]
    Output --> Display["Показ кадра в EDR или SDR"]
```

- **Тени.** [GothicEnvironment.prepare](Moonforge/MetalEngine/Rendering/GothicEnvironment+Setup.swift) заранее создаёт конвейер теней с проверкой альфа-канала для стандартного формата вершин USDZ. Для остальных форматов и режимов проверки конвейер создаётся при первом использовании. Ключ кэша включает `ShadowVertexLayout` и `alphaTested`.
- **Карты глубины.** [GothicEnvironment](Moonforge/MetalEngine/Rendering/GothicEnvironment.swift) повторно использует карты теней и глубины дождя при движении камеры. Смена геометрии, поворот объекта, переключение текстур или изменение направления лунного света требуют обновления карт.
- **Геометрия.** [GeometryDrawEncoder](Moonforge/MetalEngine/Rendering/Components/GeometryDrawEncoder.swift) отсекает части модели за пределами поля зрения. Для материалов с альфа-маской предусмотрен предварительный проход глубины. Непрозрачная геометрия рисуется до неба, прозрачная — после него.
- **Вывод.** [FrameRenderer](Moonforge/MetalEngine/Rendering/FrameRenderer.swift) запрашивает drawable после построения пирамиды Bloom. Если drawable недоступен, рендерер отправляет команды только при наличии обновлений карт глубины.

### Дождь и брызги

[RainSystem](Moonforge/MetalEngine/Rendering/RainSystem.swift) задаёт направление дождя с учётом ветра. По карте глубины [шейдер дождя](Moonforge/MetalEngine/Shaders/Environment/Rain.metal) находит точки попадания на поверхности и места, откуда вода стекает с плаща.

В каждом цикле шейдер выбирает новые псевдослучайные координаты. До конца падения исходная точка остаётся неизменной. Брызги от капли с плаща возникают там, где она приземлилась, даже если следующая капля уже появилась в другом месте. [Центры кругов на воде](Moonforge/MetalEngine/Shaders/Common/SceneRain.h) меняются между циклами ряби. CPU не хранит состояние отдельных капель.

### HDR, EDR, MetalFX и Bloom

[BloomPostProcessor](Moonforge/MetalEngine/Rendering/BloomPostProcessor.swift) выделяет буферы сцены в линейном HDR (`rgba16Float`) при 75% ширины и высоты drawable. При поддержке устройства используется MSAA 4×. Из ярких областей строится четырёхуровневая пирамида Bloom. Перед финальным смешиванием MetalFX Spatial Upscaling восстанавливает полное разрешение сцены на поддерживаемых устройствах.

Финальный проход применяет тональную компрессию ACES. Для EDR [SceneMetalView](Moonforge/Integrations/MetalEngine/UI/SceneMetalView.swift) настраивает `rgba16Float` и линейное пространство extended sRGB. Яркость бликов учитывает доступный запас яркости дисплея. Для SDR используется `bgra8Unorm_srgb` с дитерингом.

### Шейдеры и загрузка ресурсов

- **Освещение и материалы.** Шейдеры используют `half` для части вычислений цвета и освещения. CPU вычисляет яркость фонарей один раз на кадр. При подготовке окружения GPU создаёт текстуру шума камня и кубическую карту окружения.
- **Прямое чтение USDZ через memory-mapping**: [USDZArchiveReader](Moonforge/MetalEngine/Resources/Meshes/USDZArchiveReader.swift) читает несжатые записи USDZ через `Data(contentsOf:options:.mappedIfSafe)` и передаёт текстуры в `MTKTextureLoader` напрямую вместо `MDLAsset.loadTextures()`, избегая лишних копирований и ошибок декодера CoreVideo (`err -6680`).
- **Память.** [MetalResourceMemory](Moonforge/MetalEngine/Utilities/Data/MetalResourceMemory.swift) оценивает объём буферов и текстур для [LRUCache](Moonforge/MetalEngine/Utilities/Data/LRUCache.swift). При предупреждении о нехватке памяти приложение очищает кэши текстур и геометрии.

## Performance

### Xcode Debug Navigator

Моментальные показания Xcode Debug Navigator во время работы Moonforge на **физическом iPhone 12**. Они не отражают средние значения за сессию или стабильность частоты кадров.

| Показатель | Значение |
| --- | ---: |
| Частота кадров | 60 FPS |
| Загрузка CPU | 46% |
| Память приложения | 301 МБ |

### Metal GPU Capture

В Xcode Metal GPU Capture для **одного кадра на iPhone 12 (Apple A14)** показатель Effective GPU Time составил **7,30 мс**. По этому замеру нельзя оценить среднее время кадра или стабильность FPS при длительной работе.

| Показатель | Значение |
| --- | ---: |
| Внутреннее разрешение сцены до масштабирования MetalFX | 878 × 1899 пикселей |
| Время GPU основного прохода (`RenderEncoder`) | 6,15 мс |
| Количество энкодеров | 9 |
| Состояния конвейеров (Pipeline States) | 14 |
| Команды GPU | 27 |

В этом кадре на основной `RenderEncoder` пришлось 84,31% по столбцу **Cost** в Xcode. Среди шейдеров наибольшая доля пришлась на `fragment_model` (28,99% суммарно по двум конвейерам) и `fragment_stone_floor` (17,47%).

## Требования

- Минимальная версия системы в проекте — iOS 18.0.
- Для сборки нужен Xcode 26+ с компилятором Swift 6.2+ для `@concurrent` и инструментами компиляции Metal. Языковой режим обоих таргетов — Swift 6 (`SWIFT_VERSION = 6.0`).
- Для рендеринга и тестов Metal требуется доступный `MTLDevice`. SwiftLint запускается отдельно и для сборки приложения не требуется.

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

[SceneViewModel](Moonforge/Features/Scene/ViewModels/SceneViewModel.swift) хранит список доступных моделей, текущий выбор и состояние текстур. Она читает их при создании и после загрузки сцены, затем обновляет при действиях пользователя. [SceneDebugService](Moonforge/Features/Scene/Services/SceneDebugService.swift) хранит FPS и опрашивает рендерер для получения диагностики. Выбор модели и текстур работает и при закрытой панели.

### Что считается публичным API движка

Внешний контракт движка находится в `MetalEngine/Public/`:

- `GeometrySwitching`
- `CameraControlling`
- `LightingControlling`
- `ObjectRotating`
- `ModelTextureSwitching`
- `MetalRenderable` и `MetalRendererDelegate`
- `MetalViewRendering`
- Debug API (`RenderDebugInfo`, `RenderDebugInfoProvider`, `ModelLoadStatus`) в `MetalEngine/Public/Debug/`

Внутренние компоненты рендера находятся в `MetalEngine/Rendering/` (`BaseRenderer`, `SceneRenderer`, `GothicEnvironment`, `RainSystem`, `SceneEnvironmentRendering`, `BloomPostProcessor`, `MetalViewDelegate`, `Components/`).

### Где живёт интеграция с приложением

[SceneRendererBootstrap](Moonforge/Integrations/MetalEngine/Composition/SceneRendererBootstrap.swift) регистрирует геометрию демо-сцены. [SceneServiceAdapter](Moonforge/Integrations/MetalEngine/Adapters/SceneServiceAdapter.swift) реализует `SceneServiceProtocol` через протоколы движка. `GestureCoordinator` передаёт жесты камере и удерживает делегат `MTKView`.

### Компоненты рендера

| Компонент | Ответственность |
| --- | --- |
| `CameraComponent` | Управляет поворотом, перемещением и масштабированием камеры. Передаёт копию её состояния в `SnapshotBuilder`. |
| `SnapshotBuilder` | Собирает матрицы, буферы, текстуры, конвейеры и параметры теней в неизменяемый `RenderSnapshot`. |
| `FrameRenderer` | Защищает снимок и окружение отдельными блокировками. Кодирование кадра и доступ к `BloomPostProcessor` изолированы на `@MainActor`. |
| `RenderTimingComponent` | Считает FPS по кадрам, отправленным на показ, за интервал от 0,25 с. Обновления снимка от жестов не увеличивают счётчик. |
| `GothicEnvironment` | Рисует окружение, включая каменную геометрию из [StoneMeshBuilder](Moonforge/MetalEngine/Rendering/StoneMeshBuilder.swift), и координирует проходы теней и дождя. |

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
| Коэффициент разрешения рендера (`renderScale`) | `0.75` (с MetalFX-апскейлингом до `1.0`) |
| Макс. анизотропия сэмплера | `4` |
| Карта теней / depth-карта дождя | `2048 × 2048` / `1024 × 1024` |
| Капли дождя / с плаща / брызги / светлячки | `1600` / `48` / `360` / `50` |
| Уровни Bloom-пирамиды | `4` (`rgba16Float`) |
| Размер fallback-текстуры | `256 × 256` |
| Лимит pipeline-кэша | `128` записей |
| Лимит texture-кэша | `64 MiB` |
| Лимит geometry-кэша | `16` моделей / `128 MiB` |

### Настройки приложения

[Settings](Moonforge/Features/Settings/Models/Settings.swift) задаёт значения по умолчанию. [SettingsViewModel](Moonforge/Features/Settings/ViewModels/SettingsViewModel.swift) проверяет входные значения до сравнения с текущими. Если после проверки значение осталось прежним, повторной записи в `UserDefaults` нет.

| Параметр | По умолчанию | Доступные значения |
| --- | --- | --- |
| Тема | Системная | Системная, светлая, тёмная. При загрузке учитывается прежний ключ `isDarkModeEnabled`. |
| Целевая частота кадров | 60 FPS | 30, 60 или 120 FPS |
| Чувствительность вращения | `0.005` (1×) | Ползунок от `0.001` до `0.015` с шагом `0.0005`. Модель допускает диапазон `0.000001...0.1`. |
| Азимут луны | `2.60` рад (`149°`) | Ползунок от `0` до `2π` (`0°–360°`, шаг `0.05`). Управляет направлением света и теней в реальном времени. |
| Высота луны | `0.65` рад (`37°`) | Ползунок от `0.15` до `1.45` (`9°–83°`, шаг `0.02`) + кнопка сброса освещения к значениям по умолчанию. |

## Потоки и кадрирование

[MetalViewDelegate](Moonforge/MetalEngine/Rendering/MetalViewDelegate.swift) обновляет снимок на `MainActor` при изменении размера и перед отрисовкой. Если ширина или высота области отрисовки неположительна, `BaseRenderer` сбрасывает снимок. Когда размер снова становится допустимым, снимок строится заново. Для отправки кадра нужны и снимок, и подготовленное окружение с текстурами и сэмплером.

При переходе на дочерний экран или выходе приложения из активного состояния рендеринг и опрос отладочных данных приостанавливаются. При возврате таймер сбрасывается. Каждый вызов `setup` начинает новое поколение рендерера. Отложенная очистка проверяет поколение, прежде чем освобождать ресурсы. Подробности приведены в [THREAD_SAFETY.md](MetalEngine/THREAD_SAFETY.md).

### Загрузка и переключение моделей

Начальная загрузка и выбор модели в интерфейсе используют `switchGeometryAsync(named:)`. Подготовка модели и окружения выполняется вне `MainActor` через `@concurrent`. `PipelineManager.createPipelineAsync` асинхронно компилирует состояние конвейера. Перед заменой геометрии рендерер проверяет отмену, идентификатор запроса и поколение текущей сессии. При успешной замене модели общий метод `applyGeometry` устанавливает имя и сбрасывает камеру с учётом дистанции модели и смещения постамента. При ошибке или отмене текущий ракурс сохраняется.

### Восстановление после ошибки

[SceneViewModel](Moonforge/Features/Scene/ViewModels/SceneViewModel.swift) хранит ошибки рендерера и геометрии отдельно. Действие кнопки «Повторить» зависит от этапа сбоя.

| Сбой | Поведение приложения |
| --- | --- |
| Настройка рендерера или подготовка окружения | Ошибка остаётся видимой даже после успешного выбора другой модели. «Повторить» заново запускает настройку сцены. |
| Загрузка начальной модели | «Повторить» запускает настройку сцены с начальной геометрией. |
| Переключение модели вручную | Предыдущая геометрия остаётся на экране. «Повторить» загружает выбранную модель ещё раз. |

Если во время переключения модели произошёл сбой окружения, приоритет получает восстановление рендерера.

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

В [каталоге моделей](Moonforge/App/Resources/Models/) находятся `Sorceress.usdz` и `icosphere.obj`. Текстуры материалов загружает [ModelIOGeometryMaterials](Moonforge/MetalEngine/Resources/Meshes/ModelIOGeometryMaterials.swift) через `MTKTextureLoader`, а встроенные ресурсы USDZ извлекаются напрямую через [USDZArchiveReader](Moonforge/MetalEngine/Resources/Meshes/USDZArchiveReader.swift) без `MDLAsset.loadTextures()`.

- [ModelIOGeometryCache](Moonforge/MetalEngine/Resources/Meshes/ModelIOGeometryCache.swift) хранит до `16` вариантов модели с общим бюджетом GPU-памяти до `128 MiB`. Ключ включает имя ресурса, расширение, URL бандла и начальную дистанцию камеры. Одновременные асинхронные запросы одного ключа разделяют одну задачу. Отмена одного запроса сохраняет работу для остальных. `remove` и `clear` исключают повторную запись устаревших результатов.
- [TextureRepository](Moonforge/MetalEngine/Resources/Textures/TextureRepository.swift) и [TextureCache](Moonforge/MetalEngine/Resources/Textures/TextureCache.swift) ограничивают кэш текстур бюджетом `64 MiB` (через `MetalResourceMemory`) и проверяют поколение загрузки при публикации. Если один из параллельных запросов уже завершился успешно, поздняя ошибка другого запроса не заменит текстуру резервной шахматной текстурой.
- [PipelineManager](Moonforge/MetalEngine/Pipeline/PipelineManager.swift) обновляет поколение при `cleanup()` и очищает кэши конвейеров и состояний глубины. Результат компиляции из предыдущего поколения отклоняется с `CancellationError`.

## Локальная проверка

[Версия `e8b119c`](https://github.com/YauheniKozich/Moonforge/commit/e8b119c9523eaaaee63846cbdb509e049151bf2f) проверена в Xcode 27.3 с Apple Swift 6.4.4 и iOS Simulator SDK 27.3. Симулятор — iPhone 18 Pro с iOS 27.2.

| Проверка | Результат |
| --- | --- |
| Сборки Debug и Release | Обе успешны |
| Swift Testing в Debug | 175 тестов в 18 наборах, 0 ошибок, 0 пропусков |
| SwiftLint 0.65.1 в строгом режиме | Нарушений нет |

Ранее на iPhone 18 Pro с iOS 27.0 под Thread Sanitizer прошли 173 теста без пропусков и сообщений о гонках. Для текущих 175 тестов Thread Sanitizer отдельно не запускался.

## Тестирование

[MoonforgeTests](MoonforgeTests/) использует Swift Testing. [Схема Moonforge](Moonforge.xcodeproj/xcshareddata/xcschemes/Moonforge.xcscheme) запускает тесты в Debug. Принудительная сборка тестов в Release завершается ошибкой, поскольку тесты используют `@testable import Moonforge`, а приложение в Release собирается без `-enable-testing`.

| Набор | Что проверяет |
| --- | --- |
| [GeometrySwitchTests](MoonforgeTests/MetalEngine/Rendering/GeometrySwitchTests.swift) | Кадрирование при трёх способах смены модели, сброс камеры, ошибка и отмена |
| [SceneViewModelTests](MoonforgeTests/Features/Scene/SceneViewModelTests.swift) | Повторная загрузка, приоритет ошибок, смена геометрии, независимость выбора модели и текстур от опроса диагностики, восстановление снимка после нулевого размера |
| [SettingsViewModelTests](MoonforgeTests/Features/Settings/SettingsViewModelTests.swift) | Миграция темы, проверка настроек и исключение лишних сохранений |
| [ResourceInvalidationTests](MoonforgeTests/MetalEngine/Resources/ResourceInvalidationTests.swift) | Совместная загрузка модели, отмена отдельного запроса и очистка кэшей во время работы |
| [TextureRepositoryConcurrencyTests](MoonforgeTests/MetalEngine/Resources/TextureRepositoryConcurrencyTests.swift) | Попадание в кэш, отмена, поздняя ошибка загрузки и публикация после очистки |
| [TextureCacheTests](MoonforgeTests/MetalEngine/Resources/TextureCacheTests.swift) | Лимит по количеству и бюджету GPU-памяти в байтах |
| [USDZLoadingTests](MoonforgeTests/MetalEngine/Resources/USDZLoadingTests.swift) | Извлечение и разбор встроенных ресурсов USDZ через `USDZArchiveReader` |
| [LRUCacheTests](MoonforgeTests/MetalEngine/Utilities/LRUCacheTests.swift) | Вытеснение по ёмкости и по суммарной стоимости (`maxTotalCost`) |
| [SnapshotBuilderTests](MoonforgeTests/MetalEngine/Rendering/SnapshotBuilderTests.swift) | Матрицы, соответствие структур Swift и Metal, готовность конвейера теней модели до первого кадра и создание конвейера куба по запросу |
| [BloomAndEnvironmentTests](MoonforgeTests/MetalEngine/Rendering/BloomAndEnvironmentTests.swift) | Bloom-пирамида, MetalFX-совместимость, `FrameRenderer`, дождь и рябь |
| [RenderTimingComponentTests](MoonforgeTests/MetalEngine/Rendering/RenderTimingComponentTests.swift) | Ограничение времени кадра, интервалы обновления FPS и сброс таймера |

## Сборка и запуск

Из корня проекта в Bash с Python 3 и [SwiftLint](SWIFTLINT.md). [Скрипт выбора симулятора](.github/scripts/simulator.py) предпочитает запущенный iPhone с iOS 18+, затем новейшую доступную версию iOS. [GitHub Actions](.github/workflows/ci.yml) проверяет SDK и компилятор, запускает SwiftLint, сборку Release и тесты Debug. Thread Sanitizer запускается отдельно локально.

```bash
set -eo pipefail
destination=$(xcrun simctl list devices available -j | python3 .github/scripts/simulator.py)
xcrun simctl bootstatus "${destination##*=}" -b
args=(-project Moonforge.xcodeproj -scheme Moonforge -destination "$destination")

swiftlint lint --strict --no-cache
xcodebuild "${args[@]}" -configuration Debug build
xcodebuild "${args[@]}" -configuration Release build
xcodebuild "${args[@]}" -configuration Debug -parallel-testing-enabled NO test
xcodebuild "${args[@]}" -configuration Debug -parallel-testing-enabled NO -enableThreadSanitizer YES test
```

## Лицензии и ресурсы

Исходный код распространяется по [лицензии MIT](LICENSE). У моделей и текстур отдельные условия.

- [Sorceress](https://sketchfab.com/3d-models/sorceress-b4fcc5cda7124489beada46851676d15) · [rudolfs](https://sketchfab.com/rudolfs) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Автор, ссылка и лицензия записаны в `customLayerData` файла [Sorceress.usdz](Moonforge/App/Resources/Models/Sorceress.usdz). Модель показана в приложении и демонстрационных роликах с освещением и эффектами Moonforge. В этой доработке файл не менялся.
- Для `icosphere.obj`, `GothicPanorama.png`, `GothicPanoramaMoonless.png`, `GothicStone.png` и `texture.imageset/texture.png` в репозитории не подтверждены авторство и условия распространения. Перед повторным использованием уточните права на эти ресурсы.
- Иконка создана для Moonforge с помощью генератора изображений OpenAI.
