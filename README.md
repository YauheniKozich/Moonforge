# Moonforge

Интерактивная 3D-сцена для iOS на **Metal, MetalFX, SwiftUI и Swift 6**. По умолчанию открывается модель Sorceress из USDZ. Камера вращается вокруг модели, а расстояние до неё плавно меняется жестом масштабирования.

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

[Быстрый старт](#быстрый-старт) · [Оптимизация под iPhone 12](#оптимизация-под-iphone-12) · [Архитектура](#архитектура) · [Debug-панель](#debug-панель) · [Сборка и запуск](#сборка-и-запуск)

## Быстрый старт

1. Откройте `Moonforge.xcodeproj` в Xcode и выберите схему `Moonforge`.
2. Выберите симулятор или устройство с iOS 18+ и поддержкой Metal. Запустите приложение через **Run**.
3. Проведите по сцене, чтобы повернуть камеру. Сведите или разведите пальцы для изменения расстояния. В симуляторе можно также удерживать **Shift** и перетаскивать указатель по вертикали.
4. Нажмите кнопку с ползунками, чтобы переключаться между `usdz` (Sorceress), `model` (икосфера) и `cube`. Кнопка с шестерёнкой открывает настройки темы, частоты кадров и чувствительности камеры.

## О проекте

[SceneView](Moonforge/Features/Scene/Views/SceneView.swift) встраивает `MTKView` в SwiftUI. [SceneRenderer](Moonforge/MetalEngine/Rendering/SceneRenderer.swift) подготавливает окружение и начальную геометрию. Модели USDZ и OBJ загружаются через ModelIO, MetalKit и встроенный [USDZArchiveReader](Moonforge/MetalEngine/Resources/Meshes/USDZArchiveReader.swift), куб создаётся программно.

Сцена включает панораму, каменные арки, постамент, тени и анимированные светлячки. Отдельная карта глубины определяет столкновения капель дождя с геометрией и находит нижние края плаща модели для стекающих капель. Шейдеры имитируют брызги (синхронизированные с падением капель с плаща), намокание поверхностей, рябь и отражение силуэта в лужах постамента, а также мягкое контактное затенение (contact AO) под ногами модели. Рендерер обрабатывает освещение и Bloom в линейном HDR (`rgba16Float`, при поддержке устройства — с масштабированием через MetalFX) и выводит результат в **EDR HDR** на поддерживаемых дисплеях (например, iPhone 12) либо в SDR.

Интерфейс использует SwiftUI и Observation. Английские и русские строки интерфейса и сообщений об ошибках хранятся в [Localizable.xcstrings](Moonforge/App/Resources/Localizable.xcstrings). В отладочной панели используются технические названия на английском языке.

## Оптимизация под iPhone 12

Движок оптимизирован для мобильных GPU Apple Silicon (TBDR, базовый профиль — **iPhone 12 / A14 Bionic**):

### Рендеринг и пост-обработка
- **Масштабирование рендера + MetalFX Spatial Upscaling**: основной HDR-проход (с MSAA 4× при поддержке устройства) рендерится с коэффициентом `renderScale = 0.75` ([MetalConfiguration](Moonforge/MetalEngine/Core/MetalConfiguration.swift)), после чего при поддержке устройства (`MTLFXSpatialScalerDescriptor.supportsDevice`) восстанавливается до полного разрешения drawable через `MTLFXSpatialScaler` в [BloomPostProcessor](Moonforge/MetalEngine/Rendering/BloomPostProcessor.swift). Самому `MTKView` не выделяются MSAA и depth-буферы (`sampleCount = 1`, `depthStencilPixelFormat = .invalid`), так как композит выводится напрямую в drawable.
- **Сохранение Apple Silicon TBDR HSR (Hidden Surface Removal) и отсечение геометрии**: в [ModelIOGeometryMaterials](Moonforge/MetalEngine/Resources/Meshes/ModelIOGeometryMaterials.swift) определяется непрозрачность текстуры базового цвета (`isBaseColorTextureOpaque`). Непрозрачные части сетки рисуются отдельным шейдером `fragment_model_opaque` без `discard_fragment()` и с отсечением нелицевых граней (`.back`) в [GeometryDrawEncoder](Moonforge/MetalEngine/Rendering/Components/GeometryDrawEncoder.swift). Сабмеши модели также проходят CPU frustum culling по локальному AABB (`SubmeshBounds`) до кодирования draw calls.
- **Порядок проходов и жизненный цикл командных буферов**: в [FrameRenderer](Moonforge/MetalEngine/Rendering/FrameRenderer.swift) небо рисуется после непрозрачной геометрии (`drawBackground` → `drawOpaque` → `drawSky` → `drawTransparent` → `drawOverlays`), чтобы отсечь закрытые пиксели неба ранним Z-тестом. При недоступности drawable командный буфер не отправляется на GPU впустую (если не обновлялись тени).
- **Предварительный depth-проход для alpha-tested геометрии**: для сабмешей с альфа-каналом в базовой текстуре выполняется предварительный проход глубины `fragment_model_depth` (`colorAttachments[0].writeMask = []`), уменьшающий overdraw на основном цветном проходе.
- **Кэширование карт теней и глубины дождя**: `GothicEnvironment` хранит `shadowCache` по ключу `RenderSnapshot.ShadowKey` (`geometryID`, `rotation`, `texturesEnabled`). Вращение и масштабирование камеры больше не вызывают перерисовку карты теней (`2048×2048`) и depth-карты дождя (`1024×1024`) на каждом кадре.
- **Разделение проходов окружения и запекание на GPU**: при инициализации [GothicEnvironment](Moonforge/MetalEngine/Rendering/GothicEnvironment.swift) compute-ядра `generate_stone_noise` и `bake_environment_cubemap` заранее запекают 2D-шум камня и cubemap окружения. Каменная геометрия разделена на `fragment_stone_wall` и `fragment_stone_floor`, чтобы стены не выполняли вычисления луж и ряби.

### Шейдеры и загрузка ресурсов
- **FP16 (`half`) и перенос вычислений на CPU**: фрагментные шейдеры сцены, материалов (`SceneMaterials.h`), освещения, тумана и дождя используют `half`-точность (`half3`/`half4`, `texture2d<half>`), цикл по фонарям отсекает источники дальше `3 м` (`distSq > 9.0`), а рябь/подтёки дождя на модели ограничиваются по дистанции. Мерцание фонарей (`lanternIntensities`) вычисляется на CPU один раз на кадр. Анизотропия сэмплера снижена с `16` до `4`.
- **Прямое чтение USDZ через memory-mapping**: [USDZArchiveReader](Moonforge/MetalEngine/Resources/Meshes/USDZArchiveReader.swift) читает несжатые записи USDZ через `Data(contentsOf:options:.mappedIfSafe)` и передаёт текстуры в `MTKTextureLoader` напрямую вместо `MDLAsset.loadTextures()`, избегая лишних копирований и ошибок декодера CoreVideo (`err -6680`).
- **Бюджеты GPU-памяти и реакция на нехватку памяти**: [LRUCache](Moonforge/MetalEngine/Utilities/Data/LRUCache.swift) поддерживает лимит по суммарному объёму в байтах (`maxTotalCost`), а [MetalResourceMemory](Moonforge/MetalEngine/Utilities/Data/MetalResourceMemory.swift) вычисляет размер буферов и текстур. Кэш текстур ограничен `64 MiB`, кэш геометрии — `16` записями и `128 MiB`; оба кэша очищаются при `didReceiveMemoryWarningNotification`.

### Профилирование на iPhone 12 (Xcode Metal Debugger)
Замеры счётчиков GPU для основного прохода `Command 58 - RenderEncoder - MTLCommandBuffer 1` на **iPhone 12**:

| Метрика | Базовый (ракурс 1) | Базовый (ракурс 2) | После FP16-оптимизации шейдеров (ракурс 2) |
| --- | --- | --- | --- |
| Potential Hotspots / Bottlenecks | `No potential bottlenecks detected` | `Primitive culling is high - 53.05%` | `Primitive culling is high - 53.82%` |
| GPU Time (Draw / Encoder) | `2.52 ms` / `8.09 ms` | `3.11 ms` / `8.53 ms` | `2.79 ms` / `7.46 ms` |
| Bytes Read / Written | `64.23` / `10.29 MiB` | `68.36` / `10.54 MiB` | `70.68` / `10.60 MiB` |
| ALU Limiter | `84.44%` | `85.41%` | `83.30%` |
| F32 / F16 Utilization | `60.31%` / `16.46%` | `61.18%` / `16.76%` | `51.89%` / `21.86%` |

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
│   │   ├── BaseRenderer+Extensions.swift
│   │   ├── BloomPostProcessor.swift
│   │   ├── FrameRenderer.swift
│   │   ├── GothicEnvironment.swift
│   │   ├── GothicEnvironment+Setup.swift
│   │   ├── CameraZoomSmoother.swift
│   │   ├── StoneMeshBuilder.swift
│   │   └── …
│   ├── Resources/
│   │   ├── Meshes/
│   │   │   ├── ModelIOGeometry.swift
│   │   │   ├── ModelIOGeometryMaterials.swift
│   │   │   ├── ModelIOGeometryCache.swift
│   │   │   └── USDZArchiveReader.swift
│   │   └── Textures/
│   ├── Shaders/
│   │   ├── Common/
│   │   ├── Environment/
│   │   ├── Geometry/
│   │   └── PostProcess/
│   └── Utilities/
│       ├── Data/
│       │   ├── LRUCache.swift
│       │   └── MetalResourceMemory.swift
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

**`CameraComponent`**

- потокобезопасно управляет камерой (`OSAllocatedUnfairLock`)
- поддерживает `orbit`, `pan`, `applyPinch` и `reset`
- отдаёт snapshot состояния для `SnapshotBuilder`

**[`FrameRenderer`](Moonforge/MetalEngine/Rendering/FrameRenderer.swift)**

- хранит снимок сцены, окружение и процессор Bloom под отдельными блокировками
- вычисляет целевой размер рендера с учётом `renderScale`, кодирует карты глубины (при изменении `ShadowKey`), основной HDR-проход (включая предварительный depth-проход `drawDepth`), MetalFX-апскейлинг и Bloom, затем отправляет командный буфер на выполнение
- запрашивает `MTLDrawable` только перед финальным полноэкранным композитингом, чтобы не удерживать drawable во время рендера сцены
- возвращает `true`, если кадр отправлен на показ. По этому признаку `BaseRenderer` обновляет счётчик FPS

**`RenderTimingComponent`**

- отслеживает `deltaTime`
- вычисляет средний FPS по отправленным кадрам за интервал от 0,25 с. Обновления снимка сцены от жестов не увеличивают счётчик
- принимает явную метку времени в `updateFrame(at:)`, чтобы тесты могли проверять интервалы без ожидания по таймеру

**`SnapshotBuilder`**

- строит immutable `RenderSnapshot` (включая `ShadowKey`, `ShadowVertexLayout` из `vertexDescriptor`, `opaquePipeline` и `alphaTestPipelines`)
- связывает камеру, матрицы (`Uniforms`), pipeline, submeshes и текстуры

**`GeometryDrawEncoder`**

- инкапсулирует предварительный проход глубины (`drawDepth`) для alpha-tested геометрии, раздельные opaque (с back-face culling), masked и отсортированные по глубине transparent проходы для submeshes, а также отрисовку процедурной геометрии

**`SceneEnvironmentRendering`, `GothicEnvironment` и `RainSystem`**

- [`StoneMeshBuilder`](Moonforge/MetalEngine/Rendering/StoneMeshBuilder.swift) создаёт геометрию пола, постамента, арок и фонарей; `GothicEnvironment` разделяет её на буферы стен и пола
- `SceneEnvironmentRendering` и его реализации отделяют рендер окружения (небо, запечённый cubemap окружения, каменный постамент и арки, лужи с рябью и отражением силуэта модели, contact AO под моделью, туман, параметры луны с обновлением через `updateMoon(azimuth:elevation:)`, кэшируемую карту теней, частицы-светлячки и дождь) от `BaseRenderer`
- `GothicEnvironment` кэширует shadow pipelines по `ShadowVertexLayout`, поддерживая тени как от `ModelIOGeometry`, так и от процедурной геометрии без жёстко зашитого vertex stride
- `RainSystem` строит карту глубины вдоль направления падения капель с учётом ветра для столкновений дождя с геометрией, рендерит капли дождя, капли с краёв плаща (`vertex_cloak_drip`), синхронные брызги и передаёт параметры намокания/подтёков модели и поверхности (`SceneRain.h`)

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

Начальная загрузка и выбор модели в интерфейсе используют `switchGeometryAsync(named:)`. Подготовка модели и окружения выполняется вне `MainActor` через `@concurrent`. `PipelineManager.createPipelineAsync` асинхронно компилирует состояние конвейера. Перед заменой геометрии рендерер проверяет отмену, идентификатор запроса и поколение текущей сессии.

### Восстановление после ошибки

[SceneViewModel](Moonforge/Features/Scene/ViewModels/SceneViewModel.swift) хранит ошибки рендерера и геометрии отдельно. Действие кнопки «Повторить» зависит от этапа сбоя.

| Сбой | Поведение приложения |
| --- | --- |
| Настройка рендерера или подготовка окружения | Ошибка остаётся видимой даже после успешного выбора другой модели. «Повторить» заново запускает настройку сцены. |
| Загрузка начальной модели | «Повторить» запускает настройку сцены с начальной геометрией. |
| Переключение модели вручную | Предыдущая геометрия остаётся на экране. «Повторить» загружает выбранную модель ещё раз. |

Если во время переключения модели произошёл сбой окружения, приоритет получает восстановление рендерера.

### HDR, EDR, MetalFX и Bloom

Сцена, её MSAA-буфер и depth-буфер выделяются внутри [BloomPostProcessor](Moonforge/MetalEngine/Rendering/BloomPostProcessor.swift) с масштабом `0.75` (`rgba16Float`, MSAA 4× при поддержке устройства, иначе 1×). После основного прохода и разрешения MSAA, если устройство поддерживает `MTLFXSpatialScaler`, сцена масштабируется в HDR до полного разрешения drawable. Для Bloom яркие участки извлекаются в текстуру с четвертью ширины и высоты сцены; затем три прохода уменьшают разрешение, а три обратных прохода объединяют уровни пирамиды.

Финальный композит смешивает сцену с Bloom и применяет fitted ACES tone mapping:
- На дисплеях с поддержкой **EDR** (`potentialEDRHeadroom > 1.0`, включая OLED-экран **iPhone 12**) [SceneMetalView](Moonforge/Integrations/MetalEngine/UI/SceneMetalView.swift) включает `.rgba16Float`, `wantsExtendedDynamicRangeContent = true` и линейный `extendedLinearSRGB`, а `fragment_bloom_composite` плавно расширяет яркие блики (`luma > 0.85`) вплоть до текущего `currentEDRHeadroom`.
- На устройствах без EDR или в симуляторе вывод идёт в SDR-drawable (`bgra8Unorm_srgb`) с дитерингом.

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

## Проверенная среда и результаты

Последняя локальная проверка — **22 декабря 2026 года**. Использовались Xcode 27.3, симулятор `iPhone 17` с `iOS 27.3` и физическое устройство **iPhone 12** (профилирование в Xcode Metal Debugger):

| Проверка | Результат |
| --- | --- |
| Swift Testing, Debug (`iPhone 17, OS 27.3`) | 171 из 171 тестов в 17 наборах пройдены, без пропусков |
| Swift Testing, Debug с Thread Sanitizer | 171 из 171 тестов в 17 наборах пройдены, без гонок данных |
| SwiftLint, строгий режим без кэша | 94 Swift-файла, 0 нарушений |

Финальный замер GPU-счётчиков на **iPhone 12** после правок Этапов 3–4 (порядок `drawSky`, `FrustumCuller`, lifecycle `MTLCommandBuffer`) остаётся выполнить на устройстве.

## Тестирование

[MoonforgeTests](MoonforgeTests/) использует Swift Testing. [Схема Moonforge](Moonforge.xcodeproj/xcshareddata/xcschemes/Moonforge.xcscheme) запускает тесты в Debug. Принудительная сборка тестов в Release завершается ошибкой, поскольку тесты используют `@testable import Moonforge`, а приложение в Release собирается без `-enable-testing`.

| Набор | Что проверяет |
| --- | --- |
| [SceneViewModelTests](MoonforgeTests/Features/Scene/SceneViewModelTests.swift) | Повторная загрузка, приоритет ошибок, смена геометрии, пауза и восстановление снимка после нулевого размера |
| [SettingsViewModelTests](MoonforgeTests/Features/Settings/SettingsViewModelTests.swift) | Миграция темы, проверка настроек и исключение лишних сохранений |
| [ResourceInvalidationTests](MoonforgeTests/MetalEngine/Resources/ResourceInvalidationTests.swift) | Совместная загрузка модели, отмена отдельного запроса и очистка кэшей во время работы |
| [TextureRepositoryConcurrencyTests](MoonforgeTests/MetalEngine/Resources/TextureRepositoryConcurrencyTests.swift) | Попадание в кэш, отмена, поздняя ошибка загрузки и публикация после очистки |
| [TextureCacheTests](MoonforgeTests/MetalEngine/Resources/TextureCacheTests.swift) | Лимит по количеству и бюджету GPU-памяти в байтах |
| [USDZLoadingTests](MoonforgeTests/MetalEngine/Resources/USDZLoadingTests.swift) | Извлечение и разбор встроенных ресурсов USDZ через `USDZArchiveReader` |
| [LRUCacheTests](MoonforgeTests/MetalEngine/Utilities/LRUCacheTests.swift) | Вытеснение по ёмкости и по суммарной стоимости (`maxTotalCost`) |
| [SnapshotBuilderTests](MoonforgeTests/MetalEngine/Rendering/SnapshotBuilderTests.swift) | Матрицы, соответствие структур Swift и Metal, `ShadowKey`, непрозрачность текстур |
| [BloomAndEnvironmentTests](MoonforgeTests/MetalEngine/Rendering/BloomAndEnvironmentTests.swift) | Bloom-пирамида, MetalFX-совместимость, `FrameRenderer`, дождь и рябь |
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

Исходный код проекта распространяется под лицензией MIT — см. [LICENSE](LICENSE).

Лицензия MIT **не распространяется** на 3D-модели и текстуры в репозитории:
- `Moonforge/App/Resources/Models/Sorceress.usdz` — сторонняя 3D-модель (используется исключительно в демонстрационных целях; для коммерческого или публичного распространения требуется проверка/соблюдение условий правообладателя);
- `Moonforge/App/Resources/Models/icosphere.obj` — базовая тестовая геометрия;
- `Moonforge/App/Resources/GothicPanorama.png`, `Moonforge/App/Resources/GothicStone.png`, `Moonforge/Assets.xcassets/texture.imageset` — сгенерированные/демонстрационные текстуры окружения.
