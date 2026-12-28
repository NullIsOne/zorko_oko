/// Встроенные примеры шейдеров: один по маске, другой по глубине.
enum ShaderSample: String, CaseIterable {
    case neon
    case fog

    var title: String {
        switch self {
        case .neon: "Неоновый контур"
        case .fog: "Туман"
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
        }
    }
}
