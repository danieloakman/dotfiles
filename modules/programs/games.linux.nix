# Enables steam and other game related things.
{ pkgs, lib, config, ... }:
let
  cfg = config.my.programs.games;
in
{
  options.my.programs.games = {
    enable = lib.mkEnableOption "Enable and include Steam, retroarch, and other game related programs and things.";
    sims4.enable = lib.mkEnableOption "Lutris, winetricks, Proton-GE and protontricks for running The Sims 4 via the EA app.";
  };

  config = lib.mkMerge [
    {
      assertions = [{
        assertion = !cfg.sims4.enable || cfg.enable;
        message = "my.programs.games.sims4.enable requires my.programs.games.enable.";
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
          extraCompatPackages = lib.optionals cfg.sims4.enable [ pkgs.proton-ge-bin ];
          # Wired to extraCompatPackages so it sees GE-Proton.
          protontricks.enable = cfg.sims4.enable;
        };

        # Sets up a set of optimisations for when playing games.
        gamemode.enable = true;
      };

      environment.systemPackages = with pkgs; [
        mangohud # A hud for monitoring fps, gpu usage, etc
        # heroic # Heroic games launcher
        # bottles # Run windows games on linux
        retroarch-free # Emulator manager including many cores already installed
      ] ++ lib.optionals cfg.sims4.enable [
        lutris # EA app installer script (ea-app-standard) for The Sims 4
        winetricks # The EA app script needs it for corefonts/physx/win10
      ];

      # **NOTE**: need to add these launch options to steam games:
      # `gamemoderun %command%`, `mangohud %command%, gamescope %command%`
    })
  ];
}
