# Provider-agnostic AI agent sandboxes via agent-sandbox.nix (bubblewrap / macOS seatbelt).
# https://github.com/archie-judd/agent-sandbox.nix
{ config
, lib
, pkgs
, env
, inputs
, ...
}:
let
  agentsCfg = config.my.programs.agents;
  cfg = config.my.programs.agents.sandbox;

  sbx = inputs.agent-sandbox.lib.${pkgs.stdenv.hostPlatform.system};

  githubDomains = {
    "github.com" = [
      "GET"
      "HEAD"
      "POST"
      "PUT"
      "PATCH"
      "DELETE"
    ];
    "api.github.com" = [
      "GET"
      "HEAD"
      "POST"
      "PUT"
      "PATCH"
      "DELETE"
    ];
    "raw.githubusercontent.com" = [
      "GET"
      "HEAD"
    ];
    "objects.githubusercontent.com" = [
      "GET"
      "HEAD"
    ];
  };

  claudeDomains = {
    "anthropic.com" = "*";
    "claude.com" = "*";
  };

  grokDomains = {
    "x.ai" = "*";
    "grok.com" = "*";
    # Grok Build 2.x talks to Cursor's backend.
    "cursor.sh" = "*";
  };

  # HM installs ~/.claude/skills/* as symlinks into the nix store. agent-sandbox
  # only walks top-level symlinks inside each rwDir/roDir, so nested skill links
  # would dangle unless each skill dir is declared as roDir (resolving SKILL.md
  # and any sibling files to their store targets).
  # `agent-skills install -g` links ~/.claude/skills/<n> -> ~/.agents/skills/<n>
  # -> HM farm -> store; both hops must be bound (farm entries land in the store).
  agentSkillRoDirs =
    lib.map
      (name: "$HOME/.claude/skills/${name}")
      agentsCfg.global-skills
    ++ [
      "$HOME/.agents/skills"
      "$HOME/.local/share/agent-skills/store"
    ];

  # agent-sandbox masks $HOME; bind HM-managed git identity read-only at runtime.
  sharedRoFiles = [
    "$HOME/.gitconfig"
    "$HOME/.gitconfig-fsai"
    "$HOME/.config/git/allowed_signers"
  ];

  mkAgentSandbox =
    { pkg
    , binName
    , outName
    , allowedPackages ? [ ]
    , rwDirs ? [ ]
    , rwFiles ? [ ]
    , roDirs ? [ ]
    , roFiles ? [ ]
    , env ? { }
    , allowedDomains ? { }
    , allowUnixSockets ? false
    ,
    }:
    sbx.mkSandbox {
      inherit
        pkg
        binName
        outName
        rwDirs
        rwFiles
        roDirs
        env
        allowUnixSockets
        ;
      allowedPackages = sbx.commonTools ++ cfg.extra-allowed-packages ++ allowedPackages;
      roFiles = sharedRoFiles ++ roFiles;
      allowedDomains = githubDomains // allowedDomains // cfg.extra-allowed-domains;
    };

  claudeSandboxed =
    mkAgentSandbox {
      pkg = pkgs.claude-code;
      binName = "claude";
      outName = "claude-sandboxed";
      rwDirs = [ "$HOME/.claude" ] ++ cfg.extra-rw-dirs;
      roDirs = agentSkillRoDirs;
      env = {
        CLAUDE_CODE_OAUTH_TOKEN = "$CLAUDE_CODE_OAUTH_TOKEN";
        CLAUDE_CONFIG_DIR = "$HOME/.claude";
        GITHUB_TOKEN = "$GITHUB_TOKEN";
      };
      allowedDomains = claudeDomains;
    };

  ldName = baseNameOf pkgs.stdenv.cc.bintools.dynamicLinker;
  fhsLibDir = if pkgs.stdenv.hostPlatform.isx86_64 then "/lib64" else "/lib";

  # grok downloads an FHS-linked node and runs a supervisor that uses
  # `command -p cat|rm|sleep` (ignores PATH; searches /usr/bin etc). The sandbox
  # root is a tmpfs, so provide both there before starting grok.
  grokInSandbox = pkgs.writeShellScriptBin "grok" (
    lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      ${pkgs.coreutils}/bin/ln -sf -t /usr/bin ${pkgs.coreutils}/bin/{cat,rm,sleep}
      ${pkgs.coreutils}/bin/mkdir -p ${fhsLibDir}
      ${pkgs.coreutils}/bin/ln -sf ${pkgs.nix-ld}/libexec/nix-ld ${fhsLibDir}/${ldName}
      export NIX_LD=${pkgs.stdenv.cc.libc}/lib/${ldName}
      export NIX_LD_LIBRARY_PATH=${lib.getLib pkgs.stdenv.cc.cc}/lib
    '' + ''
      exec ${lib.getExe config.my.programs.grok.package} "$@"
    ''
  );

  grokSandboxed =
    mkAgentSandbox {
      pkg = grokInSandbox;
      binName = "grok";
      outName = "grok-sandboxed";
      rwDirs = [ "$HOME/.grok" ] ++ cfg.extra-rw-dirs;
      roDirs = agentSkillRoDirs;
      env = {
        GROK_DISABLE_AUTOUPDATER = "1";
      };
      allowedDomains = grokDomains;
      # grok's agent-host daemon listens on a socket under ~/.grok.
      allowUnixSockets = true;
    };
in
{
  options.my.programs.agents.sandbox = {
    enable = lib.mkEnableOption ''
      Wrap enabled AI agent CLIs with agent-sandbox.nix.

      Sandboxed binaries are installed as `*-sandboxed` so the unsandboxed
      originals stay on PATH. Run from a project directory; only that tree (plus
      declared agent config dirs) is writable. Use YOLO flags only against the
      sandboxed entrypoints.
    '';

    agents = {
      claude = {
        enable = lib.mkEnableOption "Install a sandboxed `claude-sandboxed` binary.";
      };
      grok = {
        enable = lib.mkEnableOption "Install a sandboxed `grok-sandboxed` binary.";
      };
    };

    extra-allowed-packages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [
        pkgs.nodejs_26
        pkgs.gh
        pkgs.python3
        pkgs.uv
      ];
      description = "Extra packages exposed on the sandbox PATH for all wrapped agents.";
    };

    extra-allowed-domains = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = ''
        Additional `allowedDomains` entries merged into every sandbox
        (agent-sandbox.nix format: domain → "*" or HTTP methods list).
      '';
    };

    extra-rw-dirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Extra directories bound read-write into every agent sandbox
        (in addition to the project tree and agent config dirs).
      '';
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.enable || agentsCfg.enable;
          message = "my.programs.agents.sandbox.enable requires my.programs.agents.enable.";
        }
        {
          assertion = !cfg.agents.grok.enable || config.my.programs.grok.enable;
          message = "my.programs.agents.sandbox.agents.grok.enable requires my.programs.grok.enable.";
        }
      ];
    }
    {
      my.programs.agents.sandbox.enable = lib.mkDefault agentsCfg.enable;
      my.programs.agents.sandbox.agents.claude.enable = lib.mkDefault config.my.programs.claude-code.enable;
      my.programs.agents.sandbox.agents.grok.enable = lib.mkDefault config.my.programs.grok.enable;
    }
    (lib.mkIf (agentsCfg.enable && cfg.enable) {
      home-manager.users.${env.user} = {
        home.packages = lib.optional cfg.agents.claude.enable claudeSandboxed
          ++ lib.optional cfg.agents.grok.enable grokSandboxed;
      };
    })
  ];
}
