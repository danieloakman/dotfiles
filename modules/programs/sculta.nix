# Sculta — headless 3D modelling CLI (`sculta`) and MCP server (`sculta-mcp`).
# https://github.com/wrong-nebula/sculta
#
# The npm tarball ships the prebuilt WASM and has no runtime dependencies.
{ lib
, pkgs
, config
, env
, ...
}:
let
  cfg = config.my.programs.sculta;
  version = "0.6.0";

  sculta = pkgs.stdenvNoCC.mkDerivation {
    pname = "sculta";
    inherit version;

    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/sculta-3d/-/sculta-3d-${version}.tgz";
      hash = "sha512-PJIgDyjYaMhuuAn9WW5cUXvZ83RAOTLLk0c9W88zGkMyB+ipQj9sEEqhN/FPD2b3C9EBwFRl1BRCloy11ES+yw==";
    };

    nativeBuildInputs = [ pkgs.makeWrapper ];

    installPhase = ''
      runHook preInstall
      mkdir -p $out/lib/sculta $out/bin
      cp -R . $out/lib/sculta
      for bin in sculta sculta-mcp; do
        makeWrapper ${lib.getExe pkgs.nodejs} $out/bin/$bin \
          --add-flags $out/lib/sculta/bin/$bin.mjs
      done
      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      echo 'b = box(1, 1, 1)' |
        $out/bin/sculta eval --strict --scene --out check.glb --render check.png --size 128
      [ "$(head -c 4 check.glb)" = glTF ]
      [ "$(head -c 4 check.png | tail -c 3)" = PNG ]
      echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"check","version":"0"}}}' |
        $out/bin/sculta-mcp --root . | grep -q serverInfo
      runHook postInstallCheck
    '';

    meta = {
      description = "Headless 3D polyhedral modelling engine (CLI and MCP server)";
      homepage = "https://github.com/wrong-nebula/sculta";
      license = lib.licenses.mit;
      mainProgram = "sculta";
      sourceProvenance = with lib.sourceTypes; [ binaryBytecode ];
    };
  };

  # Inserted before the first section of the upstream skill.
  skillNote = ''
    ## Environment (Nix)

    `sculta` and `sculta-mcp` ${version} are on PATH (module `my.programs.sculta`). Bundled docs:
    `${sculta}/lib/sculta/docs`. Ignore any
    `npx`, `npm` or `curl` install steps in them; use the PATH binaries.

    MCP is optional; the CLI is enough unless the user asks to add a project MCP server.
    `.blend` export also needs `blender` on PATH.

  '';

  # Upstream skill, with its unpinned `npx` route replaced by the Nix binaries.
  skill = pkgs.runCommand "sculta-skill" { } ''
    mkdir -p $out
    cp ${sculta}/lib/sculta/skills/sculta/SKILL.md $out/SKILL.md
    chmod u+w $out/SKILL.md
    substituteInPlace $out/SKILL.md \
      --replace-fail '**MCP (preferred):**' '**MCP (optional):**' \
      --replace-fail ' or `npx -y -p sculta-3d sculta-mcp --root <project-dir>`' "" \
      --replace-fail '## 1. Interface & On-Demand Reference' \
        ${lib.escapeShellArg "${skillNote}## 1. Interface & On-Demand Reference"}
  '';

in
{
  options.my.programs.sculta = {
    enable = lib.mkEnableOption "Install the Sculta 3D modelling CLI and MCP server";

    enable-agent-skill = lib.mkEnableOption ''
      Add the upstream sculta skill to the agent-skills store
    '' // {
      default = true;
    };
  };

  config = lib.mkIf cfg.enable {
    my.programs.agents.store.sculta = lib.mkIf
      (cfg.enable-agent-skill && config.my.programs.agents.enable)
      {
        src = skill;
        description = "Headless 3D modelling with the Sculta CLI/MCP: create, edit, inspect and render watertight meshes and CAD parts; export .glb, .step, .stl, .3mf, .png previews and .svg drawings.";
      };

    home-manager.users.${env.user}.home.packages = [ sculta ];
  };
}
