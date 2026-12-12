# Enables steam and other game related things.
{ pkgs, lib, config, ... }:
let
  cfg = config.my.programs.games;
in
{
  options.my.programs.games = {
    enable = lib.mkEnableOption "Enable and include Steam, retroarch, and other game related programs and things.";
    windowsCompat.enable = lib.mkOption {
      type = lib.types.bool;
      default = cfg.enable;
      defaultText = lib.literalExpression "config.my.programs.games.enable";
      description = "Lutris, winetricks, Proton-GE and steam protontricks for non-Steam Windows games (e.g. The Sims 4 via the EA app).";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [{
        assertion = !cfg.windowsCompat.enable || cfg.enable;
        message = "my.programs.games.windowsCompat.enable requires my.programs.games.enable.";
      }];
    }

    (lib.mkIf cfg.enable {
      # See https://www.youtube.com/watch?v=qlfm3MEbqYA for more information on some of these settings.

      programs = {
        steam = {
          enable = true;
          remotePlay.openFirewall = true;
          localNetworkGameTransfers.openFirewall = true;
          gamescopeSession.enable = true;
          extraCompatPackages = lib.optionals cfg.windowsCompat.enable [ pkgs.proton-ge-bin ];
          # Wired to extraCompatPackages so it sees GE-Proton.
          protontricks.enable = cfg.windowsCompat.enable;
        };

        # Sets up a set of optimisations for when playing games.
        gamemode.enable = true;
      };

      environment.systemPackages = with pkgs; [
        mangohud # A hud for monitoring fps, gpu usage, etc
        # heroic # Heroic games launcher
        # bottles # Run windows games on linux
        retroarch-free # Emulator manager including many cores already installed
      ] ++ lib.optionals cfg.windowsCompat.enable [
        # Wrapped (not sessionVariables) so desktop launchers get it too.
        # Skips lutris.net's "client no longer supported" banner when nixpkgs lags.
        (symlinkJoin {
          name = "lutris-wrapped";
          paths = [ lutris ];
          nativeBuildInputs = [ makeWrapper ];
          postBuild = "wrapProgram $out/bin/lutris --set LUTRIS_NO_CLIENT_VERSION_CHECK 1";
        })
        winetricks # The EA app script needs it for corefonts/physx/win10
      ];

      # **NOTE**: need to add these launch options to steam games:
      # `gamemoderun %command%`, `mangohud %command%, gamescope %command%`
    })
  ];
}
