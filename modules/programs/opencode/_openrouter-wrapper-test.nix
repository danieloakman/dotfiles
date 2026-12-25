# Runs the wrapper around a stub opencode with a fake key.
{ callPackage
, runCommand
, writeShellScriptBin
, writeText
}:
let
  stub = writeShellScriptBin "opencode" ''printf '%s' "''${OPENROUTER_API_KEY-unset}"'';
  wrap = keyFile: callPackage ./_openrouter-wrapper.nix { opencode = stub; inherit keyFile; };
  present = wrap "${writeText "fake-key" "fake-key\n"}";
  missing = wrap "/nonexistent";
  empty = wrap "${writeText "empty-key" ""}";
in
runCommand "opencode-openrouter-wrapper-test" { } ''
  [ "$(${present}/bin/opencode)" = fake-key ]
  [ "$(env -u OPENROUTER_API_KEY ${missing}/bin/opencode)" = unset ]
  [ "$(env -u OPENROUTER_API_KEY ${empty}/bin/opencode)" = unset ]
  touch $out
''
