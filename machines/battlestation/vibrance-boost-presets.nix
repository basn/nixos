pkgs:
let
  mkPreset =
    preset: maxGain:
    let
      name = "battlestation-vibrance-${preset}";
      shader = pkgs.writeText "${name}.glsl" ''
        ${builtins.readFile ./vibrance-boost.glsl}
        vec4 screen(vec2 uv) {
            return boost_vibrance(umbriel_sample(uv), ${maxGain});
        }
      '';
    in
    ''
      [effects.preset.${name}]
      kind = "screen"
      shader = "${shader}"
    '';
in
mkPreset "natural" "1.15" + mkPreset "vivid" "1.35" + mkPreset "extreme" "1.6"
