# Grok Build CLI 2.x from x.ai's "unified" feed (https://x.ai/cli/unified/install.sh),
# modelled on nixpkgs grok-build (still 1.x). Bump: read
# https://x.ai/cli/unified/latest, then hashes from
# agent-host-<version>-<platform>.sha256.
{ lib
, stdenvNoCC
, fetchurl
, installShellFiles
, autoPatchelfHook
, makeBinaryWrapper
, versionCheckHook
,
}:
let
  version = "2.0.25";

  sources = {
    x86_64-linux = {
      platform = "linux-x86_64";
      hash = "sha256-vqtVh02ADQwSlG80nyUI6Dxkz0dzwD83dhHa/PMOb28=";
    };
    aarch64-linux = {
      platform = "linux-aarch64";
      hash = "sha256-xECD5TAruerparbSqLZQnSbocd7DVoMt0+YMTL9/Tw4=";
    };
    aarch64-darwin = {
      platform = "macos-aarch64";
      hash = "sha256-VqYdHSoGNu9YH6GH+eHq8T1wdXYDXIv7BkU8ZzdCitY=";
    };
  };

  source = sources.${stdenvNoCC.hostPlatform.system}
    or (throw "grok-build: unsupported system ${stdenvNoCC.hostPlatform.system}");
in
stdenvNoCC.mkDerivation {
  pname = "grok-build";
  inherit version;

  src = fetchurl {
    url = "https://x.ai/cli/unified/agent-host-${version}-${source.platform}";
    inherit (source) hash;
  };

  dontUnpack = true;
  dontBuild = true;
  dontStrip = true;

  nativeBuildInputs = [
    installShellFiles
    makeBinaryWrapper
  ] ++ lib.optionals stdenvNoCC.hostPlatform.isElf [ autoPatchelfHook ];

  # The binary dispatches on its basename, so it must be called `grok`.
  installPhase = ''
    runHook preInstall

    install -Dm755 "$src" "$out/libexec/grok-build/grok"
    makeBinaryWrapper "$out/libexec/grok-build/grok" "$out/bin/grok" \
      --argv0 grok \
      --set GROK_DISABLE_AUTOUPDATER 1
    ln -s grok "$out/bin/agent"

    runHook postInstall
  '';

  # After fixup, so the binary is already patched when it runs.
  postFixup = lib.optionalString (stdenvNoCC.buildPlatform.canExecute stdenvNoCC.hostPlatform) ''
    export HOME="$TMPDIR"
    installShellCompletion --cmd grok \
      --bash <("$out/bin/grok" completions bash) \
      --fish <("$out/bin/grok" completions fish) \
      --zsh <("$out/bin/grok" completions zsh)
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];
  versionCheckProgramArg = "--version";

  meta = {
    description = "Command-line coding agent by xAI";
    homepage = "https://docs.x.ai/build/overview";
    license = lib.licenses.unfreeRedistributable;
    platforms = lib.attrNames sources;
    mainProgram = "grok";
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
