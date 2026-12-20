# Bun scripts package (formerly a nested flake). Consumed via pkgs.callPackage.
{ lib
, stdenv
, bun
, makeWrapper
, poppler-utils
, fzf
, playwright-driver
, bun2nix
, ...
}:
let
  system = stdenv.hostPlatform.system;
  fetchBunDeps = bun2nix.packages.${system}.default.fetchBunDeps;
  hook = bun2nix.packages.${system}.default.hook;
  # Drop prebuilt esbuild binaries for platforms other than linux-x64 (the flake
  # is x86_64-linux only): optional deps bun never installs here, but each
  # costs a fetch + derivation.
  linuxOnlyBunNix = lib.setFunctionArgs
    (args:
      lib.filterAttrs
        (name: _: !(lib.hasPrefix "@esbuild/" name) || lib.hasPrefix "@esbuild/linux-x64@" name)
        (import ./_bun.nix args))
    (lib.functionArgs (import ./_bun.nix));
  bunDeps = fetchBunDeps { bunNix = linuxOnlyBunNix; };
  otherPackages = [
    poppler-utils # Provides `pdftotext`
    fzf
  ];
in
stdenv.mkDerivation {
  pname = "bun-scripts";
  version = "0.1.0";
  # Only files the build reads, so docs/skills/tests edits do not rebuild.
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./bun.lock
      ./tsconfig.json
      ./drizzle.config.ts
      ./src
    ];
  };

  nativeBuildInputs = [ hook bun makeWrapper ] ++ otherPackages;

  inherit bunDeps;

  # Skips fixup (~35s over node_modules), incl. patchShebangs and rpath fixes
  # on native addons (e.g. better-sqlite3 .node); they run fine unpatched.
  dontFixup = true;

  buildPhase = ''
    bun run build
    # Bun's --minify once corrupted a bundled semver regex; fail the build, not activation.
    smoke=$(HOME=$TMPDIR bun dist/agent-skills.js --help 2>&1 || true)
    [[ $smoke == *Usage* ]] || { echo "agent-skills smoke test failed: $smoke" >&2; exit 1; }
  '';

  installPhase = ''
    mkdir -p $out/dist $out/bin $out/src/db $out/src/utils
    cp -R ./dist/* $out/dist/
    cp -rL ./node_modules $out/node_modules
    cp package.json drizzle.config.ts $out/
    cp src/db/schema.ts $out/src/db/
    cp src/utils/env.ts $out/src/utils/
    # Match both flat (dist/foo.js) and nested (dist/src/foo.js) bun build layouts.
    mapfile -t js_files < <(find "$out/dist" -type f -name '*.js' | sort)
    if [ ''${#js_files[@]} -eq 0 ]; then
      echo "error: no JS entrypoints found under $out/dist" >&2
      find "$out/dist" -type f >&2 || true
      exit 1
    fi
    for f in "''${js_files[@]}"; do
      name=$(basename "$f" .js)
      # agent-skills needs the nix store manifest: only the wrapper built in
      # modules/programs/agents/skill-store.nix goes on PATH.
      dest=$out/bin/$name
      if [ "$name" = agent-skills ]; then
        mkdir -p $out/libexec
        dest=$out/libexec/$name
      fi
      makeWrapper ${lib.getExe bun} "$dest" \
        --add-flags "run" --add-flags "$f" \
        --prefix PATH : ${lib.makeBinPath otherPackages} \
        --set NODE_PATH "$out" \
        --set BUN_SCRIPTS_ROOT "$out" \
        --set PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS true \
        --set PLAYWRIGHT_BROWSERS_PATH ${playwright-driver.browsers} \
        --argv0 "$name"
    done
  '';

  # Build inputs kept alive in the system closure (see default.nix).
  passthru.buildInputsToKeep = [ bunDeps hook bun ];

  meta = with lib; {
    description = "Personal bun scripts package";
    platforms = platforms.linux;
  };
}
