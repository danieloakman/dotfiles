{ env, config, pkgs, ... }:
{
  config = env.selectPlatform {
    any = {
      programs.zsh = {
        enable = true;
      };

      home-manager.users.${env.user} = {
        programs = {
          zsh = {
            enable = true;
            autosuggestion.enable = true;
            enableCompletion = true;
            syntaxHighlighting.enable = true;
            initContent = ''
              # This enables included pass extensions in the password store itself (/.extension dir). For some reason this has to go here since putting it in the `sessionVariables` env var doesn't work.
              export PASSWORD_STORE_ENABLE_EXTENSIONS="true"
              export PASSWORD_STORE_DIR="$HOME/repos/personal/pwd-store"
              ${env.selectPlatform {
                darwin = ''
                  if [ -z "$GH_TOKEN" ]; then
                    export GH_TOKEN="$(pass api_keys/personal/github/admin)"
                  fi
                '';
                linux = ''
                  if [ -z "$GH_TOKEN" ]; then
                    export GH_TOKEN="$(cat ${config.sops.secrets.main_gh_token.path})"
                  fi
                '';
              }}
            '';
            oh-my-zsh = {
              enable = true;
              plugins = [
                "git"
                "sudo"
                "git-auto-fetch"
              ];
              theme = "robbyrussell";
            };
          };

          # Replaces Oh My Zsh `z`. Interactive `cd` is frecency-aware;
          # `z` is aliased to `cd` in shell.nix. Use `\cd` / `builtin cd`
          # for the real builtin. Optional one-time history import:
          # `zoxide import --from z ~/.z`
          zoxide = {
            enable = true;
            enableZshIntegration = true;
            options = [ "--cmd" "cd" ];
          };

          starship = {
            enable = true;
            enableZshIntegration = true;
          };

          direnv = {
            enable = true;
            enableZshIntegration = true;
            nix-direnv.enable = true;
            # Orca worktrees: auto-trust so the first shell prompt doesn't race
            # the setup script's `direnv allow` and print ".envrc is blocked".
            config.whitelist.prefix = [
              "${config.home-manager.users.${env.user}.home.homeDirectory}/orca/workspaces"
            ];
          };
        };
      };
    };

    linux = {
      environment = {
        shells = with pkgs; [ zsh ];
      };
    };
  };
}
