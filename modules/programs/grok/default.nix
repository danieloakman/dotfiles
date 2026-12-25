# Grok Build CLI. Sign in once per host with `grok login` (or set XAI_API_KEY);
# headless consumers use that login from ~/.grok.
# TODO: switch to nixpkgs `grok-build` once it ships 2.x upstream.
{ lib
, pkgs
, config
, env
, ...
}:
let
  cfg = config.my.programs.grok;

  cursorAgentAlias = pkgs.writeShellScriptBin "cursor-agent" ''
    exec ${lib.getExe cfg.package} "$@"
  '';
in
{
  options.my.programs.grok = {
    enable = lib.mkEnableOption ''
      Install the Grok Build CLI (`grok` / `agent`), with `cursor-agent` as an
      alias for it.
    '';

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./_package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./_package.nix { }";
      description = "Grok Build package.";
    };

    requireLogin = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = pkgs.writeShellScript "grok-require-login" (builtins.readFile ./_require-login.sh);
      defaultText = lib.literalMD "script built from `_require-login.sh`";
      description = "Exits 1 with a `grok login` hint when headless grok has no credentials.";
    };
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${env.user} =
      { lib, ... }:
      {
        home.packages = [ cfg.package cursorAgentAlias ];

        # Win over a self-installed `grok` / `agent` / `cursor-agent` in ~/.local/bin.
        home.sessionPath = lib.mkBefore [ "${cfg.package}/bin" "${cursorAgentAlias}/bin" ];

        # grok-sandboxed refuses to start without it (before first `grok login`).
        home.activation.ensureGrokHome = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          $DRY_RUN_CMD ${pkgs.coreutils}/bin/mkdir -p ${env.home}/.grok
        '';

        # The removed cursor-agent module left direct store links in
        # ~/.local/bin that Home Manager does not track. After reloadSystemd so
        # its old pin unit is stopped and cannot restore them.
        home.activation.removeCursorAgentLinks =
          lib.hm.dag.entryAfter [ "linkGeneration" "reloadSystemd" ] ''
            for n in agent cursor-agent; do
              p=${env.home}/.local/bin/$n
              case "$(${pkgs.coreutils}/bin/readlink "$p" 2>/dev/null)" in
                /nix/store/*-cursor-agent-with-key/bin/*) $DRY_RUN_CMD ${pkgs.coreutils}/bin/rm "$p" ;;
              esac
            done
          '';
      };
  };
}
