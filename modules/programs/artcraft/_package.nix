# ArtCraft crafting apps — pinned Linux release tarballs from storytold/*.
# https://getartcraft.com/apps
#
# Prefetch after a version bump (hex digests are also in each release's SHA256SUMS):
#   nix hash convert --hash-algo sha256 --to sri HEX
#   # or: nix store prefetch-file URL
{ lib
, stdenv
, fetchurl
, makeWrapper
, autoPatchelfHook
, autoAddDriverRunpath
, alsa-lib
, libxkbcommon
, wayland
, vulkan-loader
, xorg
,
}:
let
  inherit (stdenv.hostPlatform) system;

  linuxArch =
    {
      x86_64-linux = "x86_64";
      aarch64-linux = "aarch64";
    }.${system} or (throw "artcraft: unsupported system ${system}");

  # Libraries the apps dlopen at runtime (wgpu / winit). Same set as upstream
  # lightcraft's nix/package.nix wrapper.
  runtimeLibs = [
    libxkbcommon
    wayland
    xorg.libX11
    xorg.libxcb
    xorg.libXcursor
    xorg.libXi
    xorg.libXrandr
    vulkan-loader
  ];

  # Bump version + both hashes together when updating an app.
  apps = {
    photocraft = {
      version = "0.23.1";
      description = "Image editor; clean-room Photoshop reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/photocraft";
      hashes = {
        x86_64-linux = "sha256-Q4Ou9noHzDcK0lCm7WABUgXT5sRj+vP/Sw9nuBeMz8g=";
        aarch64-linux = "sha256-/MgcOK5ixy+p9P0ew9GDlkk7omFmJ5LWmVzDWQXOcdI=";
      };
    };
    lightcraft = {
      version = "0.22.0";
      description = "Photo library and raw developer; clean-room Lightroom reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/lightcraft";
      hashes = {
        x86_64-linux = "sha256-EDsxeAR752jSn4hhYwhgSjR0wwVXW9QvkiEDk58VJGw=";
        aarch64-linux = "sha256-Qahx8E8nTrBsIV+RrwHvyTtiRrA89432vVYX1zUlA2g=";
      };
    };
    filmcraft = {
      version = "0.21.0";
      description = "Video editor; clean-room Premiere Pro reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/filmcraft";
      hashes = {
        x86_64-linux = "sha256-QCP4yGTuK/m2YxnNW25xnmbF9JuJJyCueL9iJTr4050=";
        aarch64-linux = "sha256-TsrJXPaRYrzx1uG0dC/5cXVCVaK06td1TqwiKN8g2n4=";
      };
    };
    pdfcraft = {
      version = "0.23.0";
      description = "PDF viewer and editor; clean-room Acrobat reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/pdfcraft";
      hashes = {
        x86_64-linux = "sha256-Tt49vJZct8elE5KoOM7wVR8XN7HYpLkY5tG72IN05Lw=";
        aarch64-linux = "sha256-6LbEj+nSZR21qjF9cykgZ7TwXuxOImF3PoFOLKWTq+Y=";
      };
    };
    vectorcraft = {
      version = "0.25.1";
      description = "Vector graphics; clean-room Illustrator reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/vectorcraft";
      hashes = {
        x86_64-linux = "sha256-y2SHE4Kak7ogUhEGA9npbx9hBBw54hxVXjwYtg7+LfQ=";
        aarch64-linux = "sha256-GPXWUz+hQbwY66abcAWpym41NeFPFEab1CcTF9GBQAA=";
      };
    };
    effectcraft = {
      version = "0.26.0";
      description = "Motion graphics and VFX; clean-room After Effects reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/effectcraft";
      hashes = {
        x86_64-linux = "sha256-0XYDXv1auwqLVeOHUEqpz3HQC0+9Vi0g9o+t9v7HN1c=";
        aarch64-linux = "sha256-SpHPKKs5MXPl/uZdt9g7NcoL96wvqdEpQhdgPRKXP84=";
      };
    };
    designcraft = {
      version = "0.22.0";
      description = "Page layout and publishing; clean-room InDesign reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/designcraft";
      hashes = {
        x86_64-linux = "sha256-zvOVbLvU3xCHvIRSAOWeXEeGZqQLGCnUuWWS4Af9m6Y=";
        aarch64-linux = "sha256-pWDUGX4VPbzMwu1prESNt/VKL2Faox7wrkpbLOmwOgQ=";
      };
    };
    wordcraft = {
      version = "0.19.1";
      description = "Word processor; clean-room Microsoft Word reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/wordcraft";
      hashes = {
        x86_64-linux = "sha256-7I2MwrkgSsA9E4DOyRDe/fLohQ2T6bh9YYTq/vYZaLQ=";
        aarch64-linux = "sha256-Y9iy4CDSQQALVls4bNBbuiLQuXxIS18RwJzGMeUXSco=";
      };
    };
    cadcraft = {
      version = "0.21.0";
      description = "CAD drafting; clean-room AutoCAD-style app in Rust";
      homepage = "https://getartcraft.com/apps/cadcraft";
      hashes = {
        x86_64-linux = "sha256-tjan5+WkF/PzQlFnATuEipgpuWHyE3JgNlSlUjUk3/Q=";
        aarch64-linux = "sha256-ML70FXUAQEg4OqoMQQCarcJBPcNK6BbSiCYtX7OlFfc=";
      };
    };
    gridcraft = {
      version = "0.20.0";
      description = "Spreadsheet; clean-room Excel-style app in Rust";
      homepage = "https://getartcraft.com/apps/gridcraft";
      hashes = {
        x86_64-linux = "sha256-yZC7gRaNUDgqxRlLCcuT20zTeiHM1RfBkPVVf1cjMWU=";
        aarch64-linux = "sha256-NK/ajRFSIYXRPFTiyp1tfSjVS+XB4YlKuQ/ZKMNrz1M=";
      };
    };
    soundcraft = {
      version = "0.21.0";
      description = "Audio workstation; clean-room Pro Tools reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/soundcraft";
      hashes = {
        x86_64-linux = "sha256-hlwAQwX4cE/FVouUoo229s5cKAmgo840oC9iwH/az5g=";
        aarch64-linux = "sha256-gpWczIEt63joQdNiBH8YzWcxilSzmEx662ZQjlK2qeU=";
      };
    };
    deckcraft = {
      version = "0.20.0";
      description = "Presentations; clean-room PowerPoint reimplementation in Rust";
      homepage = "https://getartcraft.com/apps/deckcraft";
      hashes = {
        x86_64-linux = "sha256-O6J2y5lLWYqiDfw9MqqjmgJd7qxZrquixVwSCwfZIMg=";
        aarch64-linux = "sha256-8KZslkkEhNmc3NHCB57jeFUeRRcfEuHlS+s7g4e4/qQ=";
      };
    };
  };

  mkCraftApp =
    pname:
    { version
    , description
    , homepage
    , hashes
    ,
    }:
    let
      archiveStem = "${pname}-${version}-linux-${linuxArch}";
    in
    stdenv.mkDerivation {
      inherit pname version;

      src = fetchurl {
        url = "https://github.com/storytold/${pname}/releases/download/v${version}/${archiveStem}.tar.gz";
        hash =
          hashes.${system} or (throw "artcraft.${pname}: missing hash for ${system} at ${version}");
      };

      sourceRoot = archiveStem;

      nativeBuildInputs = [
        autoPatchelfHook
        autoAddDriverRunpath
        makeWrapper
      ];

      # Release binaries link libgcc_s / libasound; autoPatchelf needs them on
      # the buildInputs path (soundcraft, filmcraft, effectcraft, deckcraft).
      buildInputs = [
        stdenv.cc.cc
        alsa-lib
      ];

      dontStrip = true;

      installPhase = ''
        runHook preInstall
        mkdir -p $out
        cp -a bin share $out/
        runHook postInstall
      '';

      postFixup = ''
        for bin in $out/bin/*; do
          wrapProgram "$bin" --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}"
        done
      '';

      meta = {
        inherit description homepage;
        license = with lib.licenses; [
          mit
          asl20
        ];
        mainProgram = pname;
        platforms = [
          "x86_64-linux"
          "aarch64-linux"
        ];
        sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
      };
    };
in
lib.mapAttrs mkCraftApp apps
