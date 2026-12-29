# Shared dev-workstation program enables for personal machines.
{ config, lib, env, ... }:
let
  cfg = config.my.profiles.dev-workstation;
in
{
  options.my.profiles.dev-workstation.enable = lib.mkEnableOption "Enable the dev workstation program profile.";

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        my.programs = {
          agents.enable = lib.mkDefault true;
          dev-pkgs.enable = lib.mkDefault true;
          js-package-security.enable = lib.mkDefault true;
          claude-code.enable = lib.mkDefault true;
          pi.enable = lib.mkDefault true;
          cursor.enable = lib.mkDefault true;
          gws.enable = lib.mkDefault true;
          goplaces.enable = lib.mkDefault true;
          sculta.enable = lib.mkDefault true;
          playwright-cli.enable = lib.mkDefault true;
          localsend.enable = lib.mkDefault true;
          obsidian.enable = lib.mkDefault true;
          orca.enable = lib.mkDefault true;
          t3code.enable = lib.mkDefault true;
          nebula.enable = lib.mkDefault true;
          grok-bot.enable = lib.mkDefault (env.deviceType != "server");
          micro = {
            enable = lib.mkDefault true;
            is-default-editor = lib.mkDefault true;
          };
          # Preferred TUI file manager; lf stays opt-in (my.programs.lf).
          superfile.enable = lib.mkDefault true;
        };
      }
      (env.selectPlatform {
        linux = {
          my = {
            programs = {
              # nix-darwin is skipped for Grok Build for now (AGENTS.md).
              grok.enable = lib.mkDefault true;
              # Chromecast CLI; casting is LAN-local (Mara / Akatosh / Azura).
              catt.enable = lib.mkDefault true;
              rtk.enable = lib.mkDefault true;
              artcraft.enable = lib.mkDefault true;
              artcraft.skills = {
                pdfcraft.enable = lib.mkDefault true;
                wordcraft.enable = lib.mkDefault true;
                gridcraft.enable = lib.mkDefault true;
              };
              clipboard.enable = lib.mkDefault true;
              hunk.enable = lib.mkDefault false;
              kitty.enable = lib.mkDefault true;
            };
            programs.bun-scripts.enable = lib.mkDefault true;
            services.open-ports.enable = lib.mkDefault true;
          };
        };
      })
    ]
  );
}
