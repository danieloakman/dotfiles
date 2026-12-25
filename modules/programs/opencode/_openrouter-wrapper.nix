# opencode that reads OPENROUTER_API_KEY from `keyFile` at runtime, never at build time.
{ lib
, symlinkJoin
, makeWrapper
, opencode
, keyFile
}:
symlinkJoin {
  inherit (opencode) name meta;
  passthru = opencode.passthru or { };
  paths = [ opencode ];
  nativeBuildInputs = [ makeWrapper ];
  # Unreadable or empty secret (e.g. not yet activated) still starts opencode for other providers.
  postBuild = ''
    wrapProgram $out/bin/opencode --run ${lib.escapeShellArg ''
      if [ -r ${lib.escapeShellArg keyFile} ] && [ -s ${lib.escapeShellArg keyFile} ]; then
        OPENROUTER_API_KEY="$(< ${lib.escapeShellArg keyFile})"
        export OPENROUTER_API_KEY
      fi''}
  '';
}
