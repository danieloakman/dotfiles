# OpenCode TUI/web agent: Claude plus local llama/mlx providers.
{ config
, lib
, pkgs
, env
, ...
}:
let
  cfg = config.my.programs.opencode;
  llamaCppCfg = config.my.services.llama-cpp or {
    enable = false;
    port = 11343;
    models = { };
  };
  mlxLmCfg = config.my.services.mlx-lm or {
    enable = false;
    port = 11345;
    models = { };
  };

  llamaSwapUrl = "http://127.0.0.1:${toString (llamaCppCfg.port + 1)}/v1";
  mlxUrl = "http://127.0.0.1:${toString mlxLmCfg.port}/v1";

  llamaMaxOutputTokens = context: lib.min 8192 (lib.div context 2);

  modelDisplayName = name: model:
    if (model.display-name or "") != "" then model.display-name
    else
      lib.last (
        lib.splitString "/" (
          if model.path != null then toString model.path
          else if model.repo != null then model.repo
          else name
        )
      );

  # mlx_lm.server expects a local directory or Hugging Face id in the request body.
  mlxServerModelId = name: model:
    if model.path != null then toString model.path
    else if model.repo != null then model.repo
    else name;

  llamaModelsFromService = lib.mapAttrs
    (
      name: model:
        {
          inherit name;
          limit = {
            context = model.context-size;
            output = llamaMaxOutputTokens model.context-size;
          };
        }
        // lib.optionalAttrs (lib.hasInfix "VL" name) {
          modalities = {
            input = [
              "image"
              "text"
            ];
            output = [ "text" ];
          };
        }
    )
    llamaCppCfg.models;

  mlxModelsFromService = lib.mapAttrs
    (
      name: model:
        let
          repo = model.repo or null;
          path = model.path or null;
          vlHaystack = lib.concatStringsSep " " (
            [ name ]
            ++ lib.optional (repo != null) repo
            ++ lib.optional (path != null) path
          );
        in
        {
          name = modelDisplayName name model;
          # Short OpenCode key stays `name`; `id` is what mlx_lm.server loads.
          id = mlxServerModelId name model;
          limit = {
            context = model.context-size;
            output = llamaMaxOutputTokens model.context-size;
          };
        }
        // lib.optionalAttrs (lib.hasInfix "VL" vlHaystack) {
          modalities = {
            input = [
              "image"
              "text"
            ];
            output = [ "text" ];
          };
        }
    )
    mlxLmCfg.models;

  mlxDefaultModelId =
    let
      marked = lib.attrNames (lib.filterAttrs (_: model: model.default or false) mlxLmCfg.models);
      ids = lib.attrNames mlxLmCfg.models;
    in
    if marked != [ ] then lib.head marked
    else if builtins.length ids == 1 then lib.head ids
    else null;

  # Darwin has no sops secrets, so opencode stays unwrapped there.
  hasOpenrouterKey =
    env.platform == "linux" && builtins.hasAttr "openrouter_api_key" (config.sops.secrets or { });

  mlxDiscoverModels = cfg.providers.mlx.discover-models;
  mlxModelsDiscoveryPluginDir =
    "${env.home}/.config/opencode/plugins/mlx-models-discovery";

  webHostname = "127.0.0.1";
  webTailscaleService = "opencode";

  webExtraArgs = [
    "--hostname"
    webHostname
    "--port"
    (toString cfg.web.port)
  ];

  webServiceBinPath = lib.makeBinPath (
    [
      pkgs.coreutils
      pkgs.nodejs_26
    ]
    ++ lib.optionals cfg.providers.claude.enable [
      pkgs.claude-code
    ]
  );

  webServiceEnv = lib.optionals cfg.providers.claude.enable [
    "PATH=${webServiceBinPath}:/run/current-system/sw/bin"
  ];

  opencodePlugins =
    lib.optionals cfg.providers.claude.enable [ "opencode-claude-auth@latest" ]
    ++ lib.optionals (cfg.providers.mlx.enable && mlxLmCfg.enable && mlxDiscoverModels) [
      "${mlxModelsDiscoveryPluginDir}/mlx-models-discovery.mjs"
    ];

  opencodeSettings = lib.mkMerge [
    (lib.mkIf (opencodePlugins != [ ]) {
      plugin = opencodePlugins;
    })
    (lib.mkIf
      (
        cfg.providers.mlx.enable
        && mlxLmCfg.enable
        && mlxDefaultModelId != null
      )
      {
        model = "mlx/${mlxDefaultModelId}";
        small_model = "mlx/${mlxDefaultModelId}";
      })
    {
      provider = lib.mkMerge [
        (lib.mkIf (cfg.providers.llama-cpp.enable && llamaCppCfg.enable) {
          "llama.cpp" = {
            npm = "@ai-sdk/openai-compatible";
            name = "llama-swap (local)";
            options = {
              baseURL = llamaSwapUrl;
              includeUsage = true;
            };
            models = llamaModelsFromService;
          };
        })
        (lib.mkIf (cfg.providers.mlx.enable && mlxLmCfg.enable) {
          # Declared models are optional overlays (short ids / context). With
          # providers.mlx.discover-models the local plugin merges
          # mlx_lm.server /v1/models at OpenCode startup. Omit `models` when
          # empty so the provider is not a zero-model stub before the hook.
          mlx =
            {
              npm = "@ai-sdk/openai-compatible";
              name = "MLX (local)";
              options = {
                baseURL = mlxUrl;
                apiKey = "none";
                includeUsage = true;
              };
            }
            // lib.optionalAttrs (mlxModelsFromService != { }) {
              models = mlxModelsFromService;
            };
        })
      ];
    }
  ];

in
{
  options.my.programs.opencode = {
    enable = lib.mkEnableOption "Enable OpenCode (TUI, web, Claude/llama/mlx providers)";

    providers = {
      claude.enable = lib.mkEnableOption ''
        Load `opencode-claude-auth` so Anthropic models use your Claude Code
        subscription OAuth credentials (`~/.claude/.credentials.json` on Linux).
        Run `claude login` once per host. Do not set `ANTHROPIC_API_KEY` if you
        want subscription billing. Switch models in OpenCode to use Anthropic.
      '';

      llama-cpp.enable = lib.mkEnableOption ''
        Expose the local llama-swap OpenAI API in OpenCode.

        Reads `my.services.llama-cpp.port` and `my.services.llama-cpp.models`
        automatically; requires `my.services.llama-cpp.enable = true` on this host.
      '';

      mlx = {
        enable = lib.mkEnableOption ''
          Expose the local mlx-lm OpenAI API in OpenCode.

          Reads `my.services.mlx-lm.port` and `my.services.mlx-lm.models`
          automatically; requires `my.services.mlx-lm.enable = true` on this host.
          Each model may set `path` (local MLX dir), `repo` (Hugging Face id), or
          use the attribute name as the Hugging Face id.
        '';

        discover-models = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            At OpenCode startup, list models from `mlx_lm.server`'s `/v1/models`
            (Hugging Face cache) via a local plugin. Newly downloaded MLX weights
            then show up without editing Nix.

            Declared `my.services.mlx-lm.models` entries remain optional overlays
            (short ids, display names, context limits, default).
          '';
        };
      };
    };

    web = {
      enable = lib.mkEnableOption ''
        Run OpenCode as a background user service (systemd on Linux, launchd on macOS).

        Binds to 127.0.0.1 on `web.port` (default 15732),
        and declares `services.tailscale.serve.services.opencode` on Linux.
        Expose via Tailscale only (no HTTP basic auth). Same HTTP server and web
        UI as `opencode web`, without opening a browser.
      '';

      port = lib.mkOption {
        type = lib.types.port;
        default = 15732;
        description = "TCP port for `opencode serve` (loopback; expose via Tailscale Serve).";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.providers.llama-cpp.enable || llamaCppCfg.enable;
          message = "my.programs.opencode.providers.llama-cpp.enable requires my.services.llama-cpp.enable on this host.";
        }
        {
          assertion = !cfg.providers.llama-cpp.enable || llamaCppCfg.models != { };
          message = "my.programs.opencode.providers.llama-cpp.enable requires at least one model in my.services.llama-cpp.models.";
        }
        {
          assertion =
            !cfg.providers.llama-cpp.enable
            || builtins.all (model: model ? context-size && model.context-size > 0) (
              builtins.attrValues llamaCppCfg.models
            );
          message = "my.programs.opencode.providers.llama-cpp.enable requires context-size on every my.services.llama-cpp.models entry.";
        }
        {
          assertion = !cfg.providers.mlx.enable || mlxLmCfg.enable;
          message = "my.programs.opencode.providers.mlx.enable requires my.services.mlx-lm.enable on this host.";
        }
        {
          assertion =
            !cfg.providers.mlx.enable
            || mlxDiscoverModels
            || mlxLmCfg.models != { };
          message = "my.programs.opencode.providers.mlx.enable requires my.services.mlx-lm.models or providers.mlx.discover-models.";
        }
        {
          assertion =
            !cfg.providers.mlx.enable
            || builtins.all (model: model ? context-size && model.context-size > 0) (
              builtins.attrValues mlxLmCfg.models
            );
          message = "my.programs.opencode.providers.mlx.enable requires context-size on every my.services.mlx-lm.models entry.";
        }
      ];
    }
    (lib.mkIf cfg.enable {
      home-manager.users.${env.user} = {
        home.file.".config/opencode/plugins/mlx-models-discovery" = lib.mkIf
          (
            cfg.providers.mlx.enable && mlxLmCfg.enable && mlxDiscoverModels
          )
          {
            source = ./mlx-models-discovery;
          };

        programs.opencode = {
          enable = true;
          enableMcpIntegration = true;
          # Also what `opencode-web` runs.
          package = lib.mkIf hasOpenrouterKey (pkgs.callPackage ./_openrouter-wrapper.nix {
            keyFile = config.sops.secrets.openrouter_api_key.path;
          });
          settings = opencodeSettings;
          web = lib.mkIf cfg.web.enable {
            enable = true;
            extraArgs = webExtraArgs;
          };
        };

        # HM does not set PATH on the web unit; extend its service.
        systemd.user.services.opencode-web = lib.mkIf (cfg.web.enable && env.platform == "linux") {
          Service.Environment = webServiceEnv;
        };
      };
    })
    (lib.optionalAttrs (env.platform == "linux") (lib.mkIf (cfg.enable && cfg.web.enable) {
      # Test out if this is needed.
      # users.users.${env.user}.linger = true;
      services.tailscale.serve.services.${webTailscaleService} = {
        endpoints."tcp:443" = "http://127.0.0.1:${toString cfg.web.port}";
      };
      my.services.homepage.services."OpenCode" = {
        description = "AI agent web UI (skills, local models)";
        href = "https://opencode.dinosaur-crocodile.ts.net";
        group = "AI";
        icon = "mdi-code-braces";
      };
      my.services.appctl.services.opencode-web = {
        description = "OpenCode web UI";
        scope = "user";
        inherit (env) user;
        units = [ "opencode-web.service" ];
        memoryHigh = "1G";
        oomScoreAdjust = 300;
      };
    }))
  ];
}
