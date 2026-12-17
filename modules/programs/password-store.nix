{ env, pkgs, lib, config, ... }:
let
  passwordStorePath = "${env.home}/repos/personal/pwd-store";
  passWithExts = passPkg: passPkg.withExtensions (ext: with ext; [
    pass-otp
    pass-update
    pass-checkup
    pass-audit
  ]);
  # `pass` on PATH defaults to the right store/extensions so agents need not guess.
  # --set-default keeps a caller-set PASSWORD_STORE_DIR (`${VAR:-default}`) winning.
  passDefaults = passPkg: pkgs.symlinkJoin {
    name = "pass-with-defaults";
    paths = [ (passWithExts passPkg) ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/pass \
        --set-default PASSWORD_STORE_DIR ${lib.escapeShellArg passwordStorePath} \
        --set-default PASSWORD_STORE_ENABLE_EXTENSIONS true
    '';
    inherit (passPkg) meta;
  };
in
{
  config = env.selectPlatform {
    linux = {
      environment.systemPackages = with pkgs; [
        (passDefaults (if env.isOnWayland then pass-wayland else pass))
      ];

      # Enables the `browserpass` extension for chromium, firefox, google-chrome, vivaldi browsers.
      programs.browserpass.enable = true;

      home-manager.users.${env.user} = {
        services.git-sync = {
          enable = true;
          repositories = {
            "password-store" = {
              interval = 60;
              path = passwordStorePath;
              uri = config.sops.secrets.password_store_git_url.path;
            };
          };
        };

        home.sessionVariables = {
          # TODO: Maybe move system level pass to home-manager, and we wouldn't need to do this
          PASSWORD_STORE_DIR = passwordStorePath;
        };
      };
    };
    darwin = {
      environment.systemPackages = with pkgs; [
        (passWithExts pass)
        pass
        pinentry_mac
      ];
    };
  };
}
