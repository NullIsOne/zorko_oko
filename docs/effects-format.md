# Свои эффекты: форматы файлов

Что можно добавить в «Эффекты» → «Свои эффекты» и как устроены файлы.

| Файл | Формат | id в `effect.json` |
|---|---|---|
| `.cube` | LUT: 3D 17–65 точек, 1D 2–65536 | `lut.cube` |
| `.png`, `.jpg`, `.heic` | Наложение | `image.overlay` |
| `.png`, `.jpg`, `.heic` | Трафарет | `image.stencil` |
| `.png`, `.jpg`, `.heic` | Фон-текстура | `image.texture` |
| `.json` | Набор Core Image | `coreimage.chain` |
| `.metal` | Шейдер Metal | `metal.shader` |
| `.zorkoeffect` | Готовый эффект целиком | — |

## Картинки
Одна картинка годится трём форматам; какой нужен, выбирается при добавлении.

- **Наложение** — поверх кадра: рамка, логотип, «скоро вернусь».
- **Трафарет** — кадр виден сквозь рисунок. Рисунок — непрозрачное, а у картинки без прозрачности — светлое.
  Вокруг — чёрное, белое или размытый кадр; можно наоборот.
- **Фон-текстура** — вместо фона, на весь кадр или плиткой.

Размер файла — до 50 МБ, картинка — до 100 мегапикселей. Сторона больше 4096 точек уменьшается, об этом сказано
при добавлении. Место считается от того кадра, который видят собеседники, а не от кадра камеры.

## Набор Core Image
JSON с фильтрами, которые применяются по порядку. Своего кода в наборе нет: только фильтры и параметры из таблицы
ниже. Незнакомое имя, лишнее поле или значение вне диапазона — отказ с причиной.

```json
{
  "version": 1,
  "filters": [
    { "filter": "CISepiaTone", "parameters": { "intensity": 0.7 } },
    { "filter": "CIPixellate", "parameters": { "scale": 18, "center": [0.5, 0.5] } }
  ]
}
```

- `version` — необязательно, сейчас `1`.
- `filters` — от 1 до 12 фильтров; файл — до 64 КБ.
- `parameters` — необязательно. Имена как у Apple, без приставки `input`: `inputRadius` → `radius`. Чего нет в файле,
  берётся по умолчанию.

| Вид параметра | Как писать |
|---|---|
| Число | `0.5` |
| Длина («т.» в таблице) | в точках кадра высотой 1080: на любой камере вид одинаковый |
| Угол | в градусах |
| Точка | `[x, y]`, доли видимого кадра от левого нижнего угла; по умолчанию центр |
| Цвет | `[r, g, b]`, каждое от 0 до 1 |

### Разрешённые фильтры

| Фильтр | Параметры |
|---|---|
| `CIColorControls` | `saturation` 0…2; `brightness` −1…1; `contrast` 0.25…4 |
| `CIExposureAdjust` | `EV` −5…5 |
| `CIGammaAdjust` | `power` 0.25…4 |
| `CIHueAdjust` | `angle` −180…180° |
| `CIVibrance` | `amount` −1…1 |
| `CISepiaTone` | `intensity` 0…1 |
| `CIColorMonochrome` | `color` цвет; `intensity` 0…1 |
| `CIFalseColor` | `color0` цвет; `color1` цвет |
| `CIColorInvert` | — |
| `CIColorPosterize` | `levels` 2…30 |
| `CIPhotoEffectChrome` | — |
| `CIPhotoEffectFade` | — |
| `CIPhotoEffectInstant` | — |
| `CIPhotoEffectMono` | — |
| `CIPhotoEffectNoir` | — |
| `CIPhotoEffectProcess` | — |
| `CIPhotoEffectTonal` | — |
| `CIPhotoEffectTransfer` | — |
| `CIThermal` | — |
| `CIXRay` | — |
| `CIDither` | `intensity` 0…1 |
| `CIVignette` | `intensity` −1…1; `radius` 0…2 |
| `CIVignetteEffect` | `center` точка; `radius` 0…2000 т., обычно 700; `intensity` −1…1; `falloff` 0…1 |
| `CIHighlightShadowAdjust` | `highlightAmount` 0…1; `shadowAmount` −1…1; `radius` 0…20 т., обычно 0 |
| `CIGaussianBlur` | `radius` 0…100 т., обычно 10 |
| `CIBoxBlur` | `radius` 1…100 т., обычно 10 |
| `CIMotionBlur` | `radius` 0…100 т., обычно 20; `angle` −180…180° |
| `CIZoomBlur` | `center` точка; `amount` −100…100 т., обычно 20 |
| `CIBloom` | `radius` 0…100 т., обычно 10; `intensity` 0…1 |
| `CIGloom` | `radius` 0…100 т., обычно 10; `intensity` 0…1 |
| `CISharpenLuminance` | `sharpness` 0…2; `radius` 0…20 т., обычно 2 |
| `CIUnsharpMask` | `radius` 0…100 т., обычно 3; `intensity` 0…1 |
| `CINoiseReduction` | `noiseLevel` 0…0.1; `sharpness` 0…2 |
| `CIMedianFilter` | — |
| `CIPixellate` | `center` точка; `scale` 2…200 т., обычно 16 |
| `CIHexagonalPixellate` | `center` точка; `scale` 2…200 т., обычно 16 |
| `CICrystallize` | `center` точка; `radius` 2…100 т., обычно 20 |
| `CIPointillize` | `center` точка; `radius` 2…100 т., обычно 20 |
| `CIEdges` | `intensity` 0…10 |
| `CIComicEffect` | — |
| `CIDotScreen` | `center` точка; `angle` −180…180°; `width` 2…100 т., обычно 12; `sharpness` 0…1 |
| `CILineScreen` | `center` точка; `angle` −180…180°; `width` 2…100 т., обычно 12; `sharpness` 0…1 |
| `CICMYKHalftone` | `center` точка; `angle` −180…180°; `width` 2…100 т., обычно 12; `sharpness` 0…1; `GCR` 0…1; `UCR` 0…1 |
| `CIBumpDistortion` | `center` точка; `radius` 0…1000 т., обычно 300; `scale` −1…1 |
| `CIPinchDistortion` | `center` точка; `radius` 0…1000 т., обычно 300; `scale` 0…1 |
| `CITwirlDistortion` | `center` точка; `radius` 0…1000 т., обычно 300; `angle` −720…720° |

## Шейдер Metal
Файл `.metal` с одной обязательной функцией: она получает точку кадра и возвращает её цвет.

```metal
// @slider amount "Сила" 0 1 0.5
float4 effect(float2 uv, Frame frame, Parameters p) {
    float4 color = frame.color(uv);
    return mix(color, float4(1.0 - color.rgb, 1.0), p.amount * frame.mask(uv));
}
```

| Что доступно | Значение |
|---|---|
| `uv` | место точки: доли видимого кадра от левого верхнего угла |
| `frame.color(uv)` | цвет кадра в любой точке |
| `frame.mask(uv)` | 1 — человек, 0 — фон |
| `frame.depth(uv)` | расстояние в метрах, 0 — нет данных. Только Kinect: с вебкой такой эффект недоступен, если в файле нет `// @optional depth` |
| `frame.size` | размер видимого кадра в точках |
| `frame.time` | время в секундах, для анимации |
| `p.имя` | ползунок из строки `// @slider имя "Название" от до по_умолчанию`, до 16 штук |

- Строка `// @optional depth` — глубина не обязательна: с вебкой эффект работает, а `frame.depth(uv)` везде даёт 0.
- Встроенные примеры — «Неоновый контур» (маска), «Туман» (глубина) и «Новогодний» (маска, глубина по возможности):
  их удобно экспортировать и взять за основу.
- Свои функции, `#define`, `constant float3 name = …` и `<metal_stdlib>` — можно. Ядра, `device` и `threadgroup`,
  указатели `constant`, атомарные операции, атрибуты `[[…]]` и имена с `__` — нельзя. Файл — до 256 КБ.
- Текст компилирует отдельный процесс в песочнице, на это есть 5 секунд. Ошибка показывается с номером строки.
- Циклы — `for` и `while`; `do` и рекурсии нет. Каждый цикл обрывается на 1024 витках: бесконечный цикл подвесил бы GPU.
  Функция не вызывает другую с тем же именем, и объявлять её заранее нельзя.
- При добавлении и при каждом запуске приложения шейдер проходит пробу: от кадра 16×9 до 1280×720, с ползунками и на
  краях. Не уложился, завис или сломался — эффект не включается, причина в окне. Кадр крупнее — ещё одна проба.
- На кадр у шейдера 8 мс GPU. Дольше 30 кадров подряд (или секунду в сумме) — эффект выключается с причиной;
  включить его можно снова.

## `.zorkoeffect`
Zip: `effect.json` и файлы эффекта. Проще всего получить его через «Экспорт…». Проверяются версия, размер (до 50 МБ),
пути и типы файлов.
