vec4 boost_vibrance(vec4 color, float max_gain) {
    float low = min(color.r, min(color.g, color.b));
    float high = max(color.r, max(color.g, color.b));
    // The alpha factor cancels in relative saturation, so keep RGB premultiplied.
    float saturation = (high - low) / max(high, 0.00001);
    float muted = smoothstep(0.01, 0.06, saturation)
                * (1.0 - smoothstep(0.25, 0.85, saturation));
    float luma = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));
    vec3 chroma = color.rgb - vec3(luma);
    // Scale all channels' chroma together to stay in gamut without channel clipping.
    float headroom = min((color.a - high) / max(high - luma, 0.00001),
                         low / max(luma - low, 0.00001));
    float extra_gain = min((max_gain - 1.0) * muted, max(headroom, 0.0));
    return vec4(color.rgb + extra_gain * chroma, color.a);
}
