# Adds the co-located bun-scripts package to systemPackages.
{ pkgs, lib, config, bun2nix, ... }:
let
  bunScriptsPackage = pkgs.callPackage ./_package.nix { inherit bun2nix; };
  gmailApiSkill = ./skills/gmail-api;
  gtasksApiSkill = ./skills/gtasks-api;
  gcalApiSkill = ./skills/gcal-api;
  weatherSkill = ./skills/weather;
  zohoCrmSkill = ./skills/zoho-crm;
  zohoEmailSkill = ./skills/zoho-email;
in
{
  options.my.programs.bun-scripts = {
    enable = lib.mkEnableOption "Enable the bun-scripts package";

    enable-agent-skill = lib.mkEnableOption ''
      Install the gmail-api, gtasks-api, gcal-api, weather, zoho-crm and zoho-email skills for AI agents (via my.programs.agents)
    '' // {
      default = true;
    };
  };

  config = lib.mkIf config.my.programs.bun-scripts.enable {
    environment.systemPackages = [ bunScriptsPackage ];

    # Keep fetched npm deps + bun2nix toolchain out of `nh clean`, so the next
    # bun-scripts change rebuilds warm instead of re-fetching ~550 MiB.
    system.extraDependencies = bunScriptsPackage.buildInputsToKeep;

    my.programs.agents.skill-dirs.gmail-api = lib.mkIf
      (
        config.my.programs.bun-scripts.enable-agent-skill
        && config.my.programs.agents.enable
      )
      gmailApiSkill;

    my.programs.agents.skill-dirs.gtasks-api = lib.mkIf
      (
        config.my.programs.bun-scripts.enable-agent-skill
        && config.my.programs.agents.enable
      )
      gtasksApiSkill;

    my.programs.agents.skill-dirs.gcal-api = lib.mkIf
      (
        config.my.programs.bun-scripts.enable-agent-skill
        && config.my.programs.agents.enable
      )
      gcalApiSkill;

    my.programs.agents.skill-dirs.weather = lib.mkIf
      (
        config.my.programs.bun-scripts.enable-agent-skill
        && config.my.programs.agents.enable
      )
      weatherSkill;

    my.programs.agents.skill-dirs.zoho-crm = lib.mkIf
      (
        config.my.programs.bun-scripts.enable-agent-skill
        && config.my.programs.agents.enable
      )
      zohoCrmSkill;

    my.programs.agents.skill-dirs.zoho-email = lib.mkIf
      (
        config.my.programs.bun-scripts.enable-agent-skill
        && config.my.programs.agents.enable
      )
      zohoEmailSkill;
  };
}
