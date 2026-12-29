/// Встроенные примеры шейдеров: по маске, по глубине и по маске с необязательной глубиной.
enum ShaderSample: String, CaseIterable {
    case neon
    case fog
    case newYear

    var title: String {
        switch self {
        case .neon: "Неоновый контур"
        case .fog: "Туман"
        case .newYear: "Новогодний"
        }
    }

    var source: String {
        switch self {
        case .neon:
            """
            // Цветное свечение вокруг человека. Нужна только маска — работает с любой камерой.
            // @slider width "Толщина" 2 40 14
            // @slider speed "Скорость" 0 2 0.3

            float4 effect(float2 uv, Frame frame, Parameters p) {
                // Толщина задана для кадра высотой 1080.
                float2 radius = p.width * frame.size.y / 1080.0 / frame.size;
                float outside = 0.0;
                for (int i = 0; i < 12; ++i) {
                    float angle = float(i) * M_PI_F / 6.0;
                    outside = max(outside, frame.mask(uv + float2(cos(angle), sin(angle)) * radius));
                }
                float edge = saturate(outside - frame.mask(uv));
                float3 glow = 0.5 + 0.5 * cos(2.0 * M_PI_F * (uv.x + frame.time * p.speed + float3(0.0, 0.33, 0.67)));
                return float4(frame.color(uv).rgb + glow * edge * 1.5, 1.0);
            }

            """
        case .fog:
            """
            // Туман сгущается с расстоянием. Нужна глубина — только Kinect.
            // @slider start "Начало, м" 0.5 4 1.2
            // @slider density "Густота" 0 2 0.8

            float4 effect(float2 uv, Frame frame, Parameters p) {
                float distance = frame.depth(uv);
                // 0 — Kinect не видит глубину (далеко или тень): считаем, что далеко.
                if (distance == 0.0) {
                    distance = 6.0;
                }
                float fog = 1.0 - exp(-max(distance - p.start, 0.0) * p.density);
                return float4(mix(frame.color(uv).rgb, float3(0.78, 0.82, 0.86), fog), 1.0);
            }

            """
        case .newYear:
            """
            // Снег за человеком, шапка снега на голове и плечах и гирлянда по контуру. Нужна маска — работает с любой камерой.
            // С Kinect снег идёт и перед человеком: ближние снежинки пролетают между ним и камерой.
            // @optional depth
            // @slider density "Густота снега" 0 1 0.5
            // @slider fall "Скорость снега" 0 3 1
            // @slider blink "Скорость мигания" 0 2 0.5
            // @slider glow "Яркость гирлянды" 0 2 1

            // Все длины — в точках кадра высотой 1080.
            constant float spacing = 64.0;
            constant float3 bulbs[5] = {
                float3(1.0, 0.16, 0.12), float3(1.0, 0.72, 0.15), float3(0.2, 0.95, 0.3), float3(0.2, 0.5, 1.0), float3(1.0, 0.3, 0.85)
            };

            // Три случайных числа 0…1 для клетки: у одной клетки они всегда одинаковые.
            float3 chance(float2 cell, float seed) {
                uint3 v = uint3(int3(int2(cell), int(seed))) * 1664525u + 1013904223u;
                v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
                v ^= v >> 16;
                v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
                return float3(v & 0xFFFFu) / 65535.0;
            }

            // Снег: шесть слоёв от ближнего к дальнему, в каждой клетке слоя не больше одной снежинки.
            float snow(float2 uv, float2 point, Frame frame, Parameters p) {
                const float person = frame.mask(uv);
                const float distance = frame.depth(uv);
                float amount = 0.0;
                for (int i = 0; i < 6; ++i) {
                    float away = 0.6 + 0.55 * float(i);
                    float cell = 210.0 / (0.6 + 0.4 * away);
                    float2 place = point / cell;
                    place.y -= frame.time * p.fall * (0.9 + 0.1 * float(i % 3));
                    place.x += 0.37 * float(i) + 0.12 * sin(frame.time * 0.6 + float(i) * 2.0);
                    float3 random = chance(floor(place), float(i));
                    float2 center = 0.25 + 0.5 * random.xy;
                    center.x += 0.1 * sin(frame.time * (0.8 + random.z) + random.x * 6.28);
                    float size = (0.025 + 0.03 * random.y) * (0.8 + 0.2 * away);
                    float flake = 1.0 - smoothstep(size * 0.35, size, length(fract(place) - center));
                    // Без глубины (или где Kinect её не видит) весь снег — за человеком.
                    float seen = distance > 0.0 ? smoothstep(away - 0.05, away + 0.05, distance) : 1.0 - person;
                    amount = max(amount, flake * seen * step(random.z, p.density) * (1.0 - 0.09 * float(i)));
                }
                return amount;
            }

            // Снежная шапка: полоса у верхнего края маски, неровная по толщине. Возвращает плотность и тень снизу.
            float2 cap(float2 uv, float2 point, Frame frame, Parameters p) {
                float wave = 0.5 + 0.22 * sin(point.x * 0.045) + 0.16 * sin(point.x * 0.11 + 1.3) + 0.12 * sin(point.x * 0.023 + 4.0);
                float thick = (10.0 + 20.0 * wave) * smoothstep(0.0, 0.4, p.density) / 1080.0;
                // Снег чуть выступает над краем.
                float inside = frame.mask(uv + float2(0.0, thick * 0.45));
                float above = frame.mask(uv - float2(0.0, thick));
                float shade = frame.mask(uv - float2(0.0, thick * 0.5));
                return float2(smoothstep(0.3, 0.7, inside - above), shade);
            }

            // Гирлянда: клетка, через которую идёт контур, получает лампочку на самом контуре.
            float3 garland(float3 color, float2 point, Frame frame, Parameters p) {
                const float2 scale = frame.size.y / 1080.0 / frame.size;
                // Далеко от контура лампочек нет: вокруг точки только человек или только фон.
                float least = frame.mask(point * scale), most = least;
                for (int i = 0; i < 8; ++i) {
                    float angle = float(i) * M_PI_F / 4.0;
                    float around = frame.mask((point + float2(cos(angle), sin(angle)) * 32.0) * scale);
                    least = min(least, around);
                    most = max(most, around);
                }
                if (least > 0.5 || most < 0.5) {
                    return color;
                }
                float3 light = 0.0;
                float cover = 0.0;
                // Свет лампочки короче половины клетки, поэтому хватает четырёх ближайших клеток.
                float2 corner = floor(point / spacing - 0.5);
                for (int y = 0; y < 2; ++y) {
                    for (int x = 0; x < 2; ++x) {
                        float2 cell = corner + float2(x, y);
                        float2 start = (cell + 0.5) * spacing;
                        // Куда от середины клетки человек, а куда фон.
                        float2 inward = 0.0;
                        for (int i = 0; i < 8; ++i) {
                            float angle = float(i) * M_PI_F / 4.0;
                            float2 way = float2(cos(angle), sin(angle));
                            inward += way * frame.mask((start + way * spacing * 0.5) * scale);
                        }
                        if (length(inward) < 0.3) {
                            continue;
                        }
                        inward = normalize(inward);
                        // Делением пополам — точка, где маска переходит через половину.
                        float low = -0.6 * spacing, high = 0.6 * spacing;
                        if (frame.mask((start + inward * low) * scale) > 0.5 || frame.mask((start + inward * high) * scale) < 0.5) {
                            continue;
                        }
                        for (int i = 0; i < 6; ++i) {
                            float middle = (low + high) * 0.5;
                            if (frame.mask((start + inward * middle) * scale) < 0.5) { low = middle; } else { high = middle; }
                        }
                        float2 bulb = start + inward * low;
                        // У края клетки лампочка гаснет: соседняя клетка зажжёт свою, без скачка.
                        float2 off = abs(bulb - start) / spacing;
                        float own = 1.0 - smoothstep(0.36, 0.5, max(off.x, off.y));
                        float3 random = chance(cell, 9.0);
                        float wink = 0.18 + 0.82 * smoothstep(-0.35, 0.45, sin(2.0 * M_PI_F * (frame.time * p.blink + random.x)));
                        float gap = length(point - bulb);
                        float3 tint = bulbs[int(random.y * 4.99)];
                        float core = 1.0 - smoothstep(6.0, 9.0, gap);
                        float halo = exp(-gap * gap / 320.0) * 0.8 * (1.0 - smoothstep(18.0, 32.0, gap));
                        light += (tint * (core + halo) + 0.35 * core * core) * own * wink;
                        // Под лампочкой кадр темнее, иначе на снегу её цвет не виден.
                        cover = max(cover, max(core, halo * 0.9) * own * wink);
                    }
                }
                return color * (1.0 - cover * min(p.glow, 1.0)) + light * p.glow;
            }

            float4 effect(float2 uv, Frame frame, Parameters p) {
                float2 point = uv * frame.size * 1080.0 / frame.size.y;
                float3 color = frame.color(uv).rgb;
                color = mix(color, float3(0.97, 0.98, 1.0), snow(uv, point, frame, p) * 0.92);
                float2 drift = cap(uv, point, frame, p);
                color = mix(color, mix(float3(0.98, 0.99, 1.0), float3(0.74, 0.82, 0.93), drift.y), drift.x * 0.95);
                return float4(garland(color, point, frame, p), 1.0);
            }

            """
        }
    }
}
