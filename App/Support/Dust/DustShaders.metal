#include <metal_stdlib>
using namespace metal;

// 登录页的粒子（DustSimulation.swift）。三个结构和 Swift 那边逐个字段对应，都只用 float4，不会差对齐。

struct Grain {
    float4 home;    // 在图形里的位置（边长的比例，中心为 0）x、y、z；w：0 气泡，1 光束，2 飘散的尘，3 星星
    float4 look;    // 直径、亮度、色阶、在光束上的位置
    float4 seed;    // 两个 0–1 的随机数
    float4 motion;  // 位置、速度（星星存的是被推开多远）
    float4 shown;   // 这一帧画在哪、多大、多亮
};

// 一颗粒子在现在这个图形里的位置和样子，每个图形一份，只读。
struct Spot {
    float4 home;
    float4 look;
};

struct Stage {
    float4 page;    // 宽、高、每点几个像素、时间
    float4 figure;  // 标志中心、边长、这一帧多长
    float4 turn;    // 左右转、上下转、聚拢了多久、光走到光束哪儿
    float4 hand;    // 手指上一帧、这一帧
    float4 grip;    // 手指有多算数、手指速度、整体亮度
    float4 name;    // 字后面不放星星：名字和一句话
    float4 legal;   // 条款
    float4 flags;   // 静止、散开的力度、倾斜横向、总数
    float4 wave[3]; // 中心、上一帧半径、这一帧半径
    float4 force[3];// 力度、过了多久、倾斜纵向（只有第一个用）
    float4 deep;
    float4 mid;
    float4 ray;
};

static float2 pushed(constant Stage &stage, float2 at, float2 speed, float soft, float reach, float hold, thread float &light) {
    float dt = stage.figure.w;
    float pull = stage.grip.x;
    if (pull > 0.02) {
        float2 path = stage.hand.zw - stage.hand.xy;
        float length2 = dot(path, path);
        float t = length2 > 0.0001 ? clamp(dot(at - stage.hand.xy, path) / length2, 0.0, 1.0) : 0.0;
        float2 away = at - stage.hand.xy - path * t;
        float d2 = dot(away, away);
        if (d2 < reach * reach) {
            float near = 1.0 - d2 / (reach * reach);
            float f = near * near * pull;
            if (length2 > 0.09) {
                speed += (stage.grip.yz * hold - speed) * f * (1.0 - exp(-15.0 * dt)) * (0.45 + 0.75 * soft);
            }
            speed += away / max(sqrt(d2), 1.0) * 900.0 * hold * f * dt;
            light *= 1.0 + 0.8 * f;
        }
    }
    for (int i = 0; i < 3; i++) {
        if (stage.force[i].x <= 0.0) { continue; }
        float2 away = at - stage.wave[i].xy;
        float d = max(length(away), 1.0);
        if (d >= stage.wave[i].z && d < stage.wave[i].w) {
            speed += away / d * stage.force[i].x * hold * exp(-d / 165.0) * (0.5 + 0.9 * soft);
        }
        float ring = (d - stage.wave[i].w) / 34.0;
        light *= 1.0 + 1.8 * exp(-ring * ring - stage.force[i].y * 1.8);
    }
    return speed;
}

static float outside(float4 box, float2 p) {
    float2 gap = max(max(box.xy - p, p - box.zw), 0.0);
    return smoothstep(2.0, 26.0, max(gap.x, gap.y));
}

kernel void dustMove(device Grain *grains [[buffer(0)]],
                     constant Stage &stage [[buffer(1)]],
                     const device Spot *spots [[buffer(2)]],
                     uint index [[thread_position_in_grid]]) {
    // 按整组派发（模拟器不支持零头），多出来的不算。
    if (index >= uint(stage.flags.w)) { return; }
    Grain g = grains[index];
    g.home = spots[index].home;
    g.look = spots[index].look;
    float time = stage.page.w, dt = stage.figure.w;
    float a = g.seed.x, b = g.seed.y, phase = a * 6.2832;
    bool still = stage.flags.x > 0.5;
    float light = g.look.y;

    if (g.home.w > 2.5) {
        float near = g.home.z;
        float2 room = stage.page.xy + 40.0;
        float2 drift = float2(-4.0 * time, 1.5 * time) - float2(26.0 * stage.flags.z, 18.0 * stage.force[0].z);
        float2 base = g.home.xy * room + drift * near;
        base = base - floor(base / room) * room - 20.0;
        float2 at = base + g.motion.xy;
        if (still) {
            g.motion = float4(0.0);
            at = base;
        } else {
            float2 speed = pushed(stage, at, g.motion.zw, b, 95.0, 0.5, light);
            speed = (speed - g.motion.xy * 5.0 * dt) * exp(-2.2 * dt);
            g.motion.xy += speed * dt;
            g.motion.zw = speed;
        }
        light *= 0.75 + 0.25 * sin(time * (0.5 + near) + phase);
        light *= outside(stage.name, at) * outside(stage.legal, at) * min(1.0, stage.turn.z + 0.4);
        g.shown = float4(at, g.look.x, light * stage.grip.w);
        grains[index] = g;
        return;
    }

    float3 h = g.home.xyz;
    if (g.home.w > 1.5) {
        // 边上总有一点尘飘走、变淡、再从头来。
        float life = fract(time * (0.07 + 0.06 * b) + a);
        h.xy = h.xy * (1.0 + life * (0.35 + 0.8 * b)) + float2(0.03 * sin(life * 5.0 + phase), -0.042 * life);
        light *= 2.4 * sin(life * 3.1416);
    }
    float cy = cos(stage.turn.x), sy = sin(stage.turn.x), cp = cos(stage.turn.y), sp = sin(stage.turn.y);
    float3 r = float3(h.x * cy + h.z * sy, h.y, h.z * cy - h.x * sy);
    r = float3(r.x, r.y * cp - r.z * sp, r.z * cp + r.y * sp);
    float close = 2.4 / (2.4 - r.z);
    float side = stage.figure.z;
    float2 target = stage.figure.xy + r.xy * side * close;

    if (still) {
        g.motion = float4(target, 0.0, 0.0);
    } else {
        target += 0.6 * float2(sin(time * 0.9 + phase), cos(time * 0.8 + b * 6.2832));
        // 每颗出发早晚不同，软硬也不同，聚起来、弹回来才像一团尘。
        float wake = clamp((stage.turn.z - b * 0.5) / 0.8, 0.0, 1.0);
        float stiff = 4.6 + 3.2 * a;
        float damp = (1.1 + 6.2 * wake) * (0.72 + 0.3 * b);
        float2 speed = g.motion.zw;
        speed += ((target - g.motion.xy) * stiff * stiff * wake - speed * damp) * dt;
        speed += float2(cos(phase), sin(phase)) * (0.25 + 0.75 * b) * stage.flags.y;
        speed = pushed(stage, g.motion.xy, speed, b, 62.0, 1.0, light);
        g.motion.xy += speed * dt;
        g.motion.zw = speed;

        float run = (g.look.w - stage.turn.w) * 7.0;
        light *= 1.0 + 1.6 * exp(-run * run);
        light *= 0.86 + 0.14 * sin(time * 2.2 + a * 31.0);
        light *= 1.0 + min(0.6, (abs(speed.x) + abs(speed.y)) * 0.0012);
    }
    // 标志小的时候颗粒挤在一起，小一点、暗一点。
    float small = min(1.0, side / 288.0);
    g.shown = float4(g.motion.xy, g.look.x * close * (0.62 + 0.38 * small), light * (0.3 + 0.7 * small) * stage.grip.w);
    grains[index] = g;
}

struct DustPoint {
    float4 position [[position]];
    float size [[point_size]];
    float4 tint;
};

vertex DustPoint dustVertex(const device Grain *grains [[buffer(0)]],
                            constant Stage &stage [[buffer(1)]],
                            uint index [[vertex_id]]) {
    Grain g = grains[index];
    DustPoint out;
    out.position = float4(g.shown.x / stage.page.x * 2.0 - 1.0, 1.0 - g.shown.y / stage.page.y * 2.0, 0.0, 1.0);
    float dots = g.shown.z * stage.page.z;
    out.size = max(dots, 1.5) + 1.0;
    float s = g.look.z;
    float3 color = s < 0.6 ? mix(stage.deep.rgb, stage.mid.rgb, s / 0.6) : mix(stage.mid.rgb, stage.ray.rgb, (s - 0.6) / 0.4);
    out.tint = float4(color, g.shown.w * min(1.0, dots * dots / 2.25));
    return out;
}

fragment float4 dustFragment(DustPoint in [[stage_in]], float2 at [[point_coord]]) {
    float alpha = in.tint.a * (1.0 - smoothstep(0.3, 1.0, length(at - 0.5) * 2.0));
    return float4(in.tint.rgb, saturate(alpha));
}
