/// Наша часть шейдера. Типы и вход одинаковы в библиотеке пользователя и в ядре: по ним Metal их и связывает.
enum ShaderLibrary {
    static let kernelName = "zorkoMain"
    static let entry = "extern float4 zorkoEffect(float2 uv, Frame frame, constant float *values)"

    /// `uv` — доли видимого кадра от левого верхнего угла. Обрезанные края (Kinect 4:3) лежат за пределами 0…1.
    static let types = """
    #include <metal_stdlib>
    using namespace metal;

    struct Frame {
        texture2d<float> colorTexture;
        texture2d<float> maskTexture;
        texture2d<ushort> depthTexture;
        float4 visible;
        float2 size;
        float time;
        uint flags;
        // Аватар вместо человека: насколько появился и расстояние до него, м.
        float2 avatar;

        float2 place(float2 uv) const { return visible.xy + uv * visible.zw; }
        float4 color(float2 uv) const {
            constexpr sampler linear(filter::linear, address::clamp_to_edge);
            return colorTexture.sample(linear, place(uv));
        }
        float mask(float2 uv) const {
            constexpr sampler linear(filter::linear, address::clamp_to_edge);
            return (flags & 1) ? maskTexture.sample(linear, place(uv)).r : 0.0;
        }
        float depth(float2 uv) const {
            if (!(flags & 2)) { return 0.0; }
            float2 count = float2(depthTexture.get_width(), depthTexture.get_height());
            float2 point = clamp(place(uv) * count, float2(0.0), count - 1.0);
            float distance = float(depthTexture.read(uint2(point)).r) * 0.001;
            if (avatar.x <= 0.0) { return distance; }
            // Камера глубины аватара не видит: в его силуэте — расстояние до человека.
            float share = mask(uv) * avatar.x;
            if (distance == 0.0) { return share > 0.5 ? avatar.y : 0.0; }
            return mix(distance, avatar.y, share);
        }
    };

    """

    /// Больше витков у цикла пользователя не бывает.
    static let maximumLoopSteps = 1024

    /// Стоит перед текстом пользователя: каждый его цикл обрывается на `maximumLoopSteps`, поэтому бесконечный цикл
    /// не вешает GPU. Счётчик у каждого цикла свой: общего на точку кадра в Metal завести негде.
    static let loopGuard = """
    #include <simd/simd.h>
    #define for(...) for (int zorkoStep = 0, zorkoOnce = 1; zorkoOnce; zorkoOnce = 0) \\
        for (__VA_ARGS__) if (++zorkoStep > \(maximumLoopSteps)) break; else
    #define while(...) for (; __VA_ARGS__; )

    """

    /// Ядро: единственное, что пишет в кадр. Функция пользователя только возвращает цвет.
    static let kernel = types + """
    \(entry);

    struct Uniforms { float4 visible; float2 size; float time; uint flags; float2 avatar; };

    kernel void \(kernelName)(texture2d<float> color [[texture(0)]], texture2d<float> mask [[texture(1)]],
                          texture2d<ushort> depth [[texture(2)]], texture2d<float, access::write> output [[texture(3)]],
                          constant float *values [[buffer(0)]], constant Uniforms &uniforms [[buffer(1)]],
                          uint2 id [[thread_position_in_grid]]) {
        Frame frame;
        frame.colorTexture = color;
        frame.maskTexture = mask;
        frame.depthTexture = depth;
        frame.visible = uniforms.visible;
        frame.size = uniforms.size;
        frame.time = uniforms.time;
        frame.flags = uniforms.flags;
        frame.avatar = uniforms.avatar;
        float2 place = (float2(id) + 0.5) / float2(output.get_width(), output.get_height());
        float4 result = zorkoEffect((place - uniforms.visible.xy) / uniforms.visible.zw, frame, values);
        output.write(float4(saturate(result.rgb), 1.0), id);
    }

    """
}
