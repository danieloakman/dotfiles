{ env, ... }:
let
  cleanArgs = "--keep-since 14d --keep 3 --keep-one";
in
{
  # Clean runs `nh clean all` on NixOS (system generations + store) and
  # `nh clean user` on Darwin via Home Manager until nix-darwin gains
  # programs.nh (https://github.com/nix-darwin/nix-darwin/pull/1744).
  config = env.selectPlatform {
    linux = {
      programs.nh = {
        enable = true;
        clean = {
          enable = true;
          extraArgs = cleanArgs;
          # systemd.time(7). Weekly is also the nixpkgs default; set it here so
          # the schedule is visible. nix.gc.automatic stays off (system.nix).
          dates = "weekly";
        };
      };
    };
    darwin = {
      home-manager.users.${env.user}.programs.nh = {
        enable = true;
        clean = {
          enable = true;
          extraArgs = cleanArgs;
        };
      };
    };
  };
}
