#version 440
// Обои AMS: ночное небо над слоями холмов. Картинка не меняется, шейдер выполняется один раз на размер экрана.
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 resolution;
};

float hash(vec2 p) {
    p = fract(p * vec2(0.1031, 0.1030));
    p += dot(p, p.yx + 33.33);
    return fract((p.x + p.y) * p.x);
}

float ridge(float x, float seed) {
    return 0.5 * sin(x * 1.7 + seed) + 0.28 * sin(x * 3.9 + seed * 2.3) + 0.12 * sin(x * 9.1 + seed * 4.1)
        + 0.04 * sin(x * 21.0 + seed * 1.7);
}

void main() {
    vec2 uv = qt_TexCoord0;
    float x = uv.x * resolution.x / resolution.y;
    float pixel = 1.5 / resolution.y;

    vec3 color = mix(vec3(0.027, 0.047, 0.102), vec3(0.075, 0.196, 0.322), smoothstep(0.0, 0.62, uv.y));
    float glow = exp(-pow((uv.y - 0.66) / 0.17, 2.0)) * exp(-pow((uv.x - 0.68) / 0.42, 2.0));
    color += glow * vec3(0.62, 0.30, 0.16);

    vec2 cell = floor(uv * resolution / 3.0);
    float star = step(0.9988, hash(cell)) * hash(cell + 7.0) * smoothstep(0.5, 0.05, uv.y);
    color += star * 0.75;

    vec3 far = vec3(0.150, 0.262, 0.372);
    vec3 near = vec3(0.020, 0.040, 0.078);
    for (int i = 0; i < 5; i++) {
        float depth = float(i) / 4.0;
        float top = 0.64 + 0.085 * float(i) + 0.055 * ridge(x * (0.9 + 0.35 * depth), 1.3 + 2.7 * float(i));
        vec3 hill = mix(far, near, pow(depth, 0.75));
        hill += glow * vec3(0.20, 0.09, 0.04) * (1.0 - depth);
        color = mix(color, hill, smoothstep(top - pixel, top + pixel, uv.y));
    }
    // Без шума на плавных переходах видны полосы.
    color += (hash(uv * resolution) - 0.5) / 255.0;
    fragColor = vec4(color, 1.0) * qt_Opacity;
}
