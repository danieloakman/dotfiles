# Playwright CLI for coding agents + shared agent skill.
# https://playwright.dev
{ lib
, pkgs
, config
, env
, ...
}:
let
  cfg = config.my.programs.playwright-cli;
  playwrightCli = pkgs.callPackage ./_package.nix { inherit (cfg) cdpEndpoint; };

  # Insert a NixOS note before "## Quick start" so agents do not try to install browsers.
  # Column-0 body: writeText would otherwise preserve Nix indentation as Python indent.
  patchSkillPy = pkgs.writeText "patch-playwright-cli-skill.py" ''
    from pathlib import Path
    import sys

    path = Path(sys.argv[1])
    text = path.read_text()
    marker = "## Quick start\n"
    idx = text.find(marker)
    if idx == -1:
        raise SystemExit("playwright-cli skill: Quick start section not found")
    note = """## Environment (NixOS)

    `playwright-cli` is already on PATH (Nix module `my.programs.playwright-cli`) and uses a
    Nix-managed Chromium that matches its Playwright version via
    `PLAYWRIGHT_MCP_EXECUTABLE_PATH`; no browser install is needed. Do **not** run
    `npm install -g`, `npx playwright`, or `playwright-cli install-browser` (downloads land
    outside Nix and are not found on NixOS). If a browser is missing, report it instead of
    installing one.

    """
    path.write_text(text[:idx] + note + text[idx:])
  '';

  playwrightCliSkill = pkgs.runCommand "playwright-cli-skill"
    {
      nativeBuildInputs = [ pkgs.python3 ];
    } ''
    mkdir -p $out
    cp -R ${playwrightCli.skill}/. $out/
    chmod -R u+w $out
    python3 ${patchSkillPy} "$out/SKILL.md"
    python3 ${../set-skill-frontmatter.py} "$out/SKILL.md" --dmi
  '';
in
{
  options.my.programs.playwright-cli = {
    enable = lib.mkEnableOption ''
      Install Playwright CLI (`playwright-cli`) with nixpkgs browsers and an agent skill
    '';

    cdpEndpoint = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "If set, wrap playwright-cli with PLAYWRIGHT_MCP_CDP_ENDPOINT so every caller (any shell, systemd, agents) attaches to that browser.";
    };

    enable-agent-skill = lib.mkEnableOption ''
      Install the playwright-cli skill for AI agents (via my.programs.agents)
    '' // {
      default = true;
    };
  };

  config = lib.mkIf cfg.enable {
    my.programs.agents.skill-dirs.playwright-cli = lib.mkIf
      (
        cfg.enable-agent-skill && config.my.programs.agents.enable
      )
      playwrightCliSkill;

    my.programs.agents.sandbox.extra-allowed-packages = lib.mkIf
      (
        cfg.enable-agent-skill && config.my.programs.agents.enable
      )
      (lib.mkAfter [ playwrightCli ]);

    home-manager.users.${env.user}.home.packages = [ playwrightCli ];
  };
}
