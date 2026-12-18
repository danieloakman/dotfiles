# Freebuff Desktop — Electron desktop app for Freebuff.
# https://freebuff.com/
#
# Linux-only release (AppImage). Not in nixpkgs; pinned from GitHub releases.
# Bump version + both hashes together:
#   nix store prefetch-file "https://github.com/CodebuffAI/codebuff-community/releases/download/freebuff-desktop-vVERSION/Freebuff-VERSION-linux-x86_64.AppImage"
#   nix store prefetch-file "https://github.com/CodebuffAI/codebuff-community/releases/download/freebuff-desktop-vVERSION/Freebuff-VERSION-linux-arm64.AppImage"
{ env
, config
, lib
, pkgs
, ...
}:
let
  cfg = config.my.programs.freebuff-desktop;

  pname = "freebuff-desktop";
  version = "0.0.212";

  src =
    pkgs.fetchurl (
      {
        x86_64-linux = {
          url = "https://github.com/CodebuffAI/codebuff-community/releases/download/freebuff-desktop-v${version}/Freebuff-${version}-linux-x86_64.AppImage";
          hash = "sha256-k4aCY1WOdqOd/kcwoOSRdiTsCxrK977FmpTNGDoom8U=";
        };
        aarch64-linux = {
          url = "https://github.com/CodebuffAI/codebuff-community/releases/download/freebuff-desktop-v${version}/Freebuff-${version}-linux-arm64.AppImage";
          hash = "sha256-y/bRs0iefuYyDhoVp6aqvIA6PHUaQHkbfoWlZ+qFXek=";
        };
      }.${pkgs.stdenv.hostPlatform.system}
        or (throw "freebuff-desktop: unsupported system ${pkgs.stdenv.hostPlatform.system}")
    );

  appimageContents = pkgs.appimageTools.extract { inherit pname version src; };

  freebuffDesktop = pkgs.appimageTools.wrapType2 {
    inherit pname version src;

    extraInstallCommands = ''
      install -Dm444 ${appimageContents}/freebuff.desktop $out/share/applications/freebuff.desktop
      substituteInPlace $out/share/applications/freebuff.desktop \
        --replace-quiet 'Exec=AppRun --no-sandbox %U' 'Exec=${pname} --no-sandbox %U'
      install -Dm444 ${appimageContents}/freebuff.png $out/share/icons/hicolor/512x512/apps/freebuff.png
    '';
  };
in
{
  options.my.programs.freebuff-desktop.enable = lib.mkEnableOption ''
    Freebuff Desktop (Linux AppImage wrapped with appimageTools)
  '';

  config = lib.mkIf cfg.enable (
    env.selectPlatform {
      linux = {
        environment.systemPackages = [ freebuffDesktop ];
      };
    }
  );
}
