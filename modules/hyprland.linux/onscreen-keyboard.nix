{ pkgs, env, lib, config, ... }:
let
  # nixpkgs' hyprgrass fails to build against its wf-touch, so pin both to what
  # upstream uses. Move `rev` with Hyprland bumps (see upstream hyprpm.toml).
  wf-touch = pkgs.wf-touch.overrideAttrs {
    src = pkgs.fetchFromGitHub {
      owner = "WayfireWM";
      repo = "wf-touch";
      rev = "8974eb0f6a65464b63dd03b842795cb441fb6403";
      hash = "sha256-MjsYeKWL16vMKETtKM5xWXszlYUOEk3ghwYI85Lv4SE=";
    };
  };
  hyprgrass = (pkgs.hyprlandPlugins.hyprgrass.override { inherit wf-touch; }).overrideAttrs {
    version = "0.8.2-hyprland-0.57.2";
    src = pkgs.fetchFromGitHub {
      owner = "horriblename";
      repo = "hyprgrass";
      rev = "50e166017adc294c0c780c123022deebe99a4b05"; # Hyprland 0.57.2
      hash = "sha256-RcoDB1XNsGengdoZ3KCsbVGzex6oE7t9ZKkSao/1ctU=";
    };
  };

  # A real command: Hyprland's exec cannot see shell aliases.
  toggle = pkgs.writeShellScriptBin "onscreen-keyboard-toggle" ''
    exec ${lib.getExe' pkgs.procps "pkill"} -RTMIN -x wvkbd-mobintl
  '';
in
{
  options.my.desktop.hyprland.onscreen-keyboard.enable = lib.mkEnableOption "Enable the wvkbd-mobintl Wayland on-screen keyboard";

  config = lib.mkIf config.my.desktop.hyprland.onscreen-keyboard.enable {
    assertions = [
      {
        assertion = config.my.desktop.hyprland.enable;
        message = "wvkbd-mobintl requires Hyprland to be enabled";
      }
    ];

    environment.systemPackages = [
      pkgs.wvkbd # Wayland on-screen keyboard
      toggle
    ];

    home-manager.users.${env.user} = { lib, ... }:
      let
        hl = import ./_lua-lib.nix { inherit lib; };
      in
      {
        wayland.windowManager.hyprland = {
          plugins = [ hyprgrass ];

          settings = {
            on = [
              (hl.onStart [ "wvkbd-mobintl --hidden" ])
            ];

            bind = [
              (hl.bind (hl.keyShift "S") (hl.exec "onscreen-keyboard-toggle"))
            ];
          };

          # Swipe up from the bottom edge. Guarded: the plugin's functions only
          # exist once it has loaded, after which it reloads the config.
          extraConfig = ''
            if hl.plugin.hyprgrass then
              hl.plugin.hyprgrass.bind({
                pattern = { kind = "edge", origin = "down", direction = "up" },
                action = hl.dsp.exec_cmd("onscreen-keyboard-toggle"),
              })
            end
          '';
        };
      };
  };
}
