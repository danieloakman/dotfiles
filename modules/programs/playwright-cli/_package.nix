# Playwright CLI for coding agents, built from nixpkgs `playwright-driver`.
# playwright-core ships the CLI (lib/tools/cli-client) and its agent skill, so the CLI,
# the skill and the browsers all come from one nixpkgs attr and cannot drift apart.

{ lib
, runCommand
, makeBinaryWrapper
, nodejs
, jq
, playwright-driver
, cdpEndpoint ? null # attach to an existing browser over CDP instead of launching one
}:

let
  driver = playwright-driver;
  inherit (driver) browsers;
in
runCommand "playwright-cli-${driver.version}"
{
  nativeBuildInputs = [ makeBinaryWrapper jq ];

  passthru.skill = "${driver}/lib/tools/skills/playwright-cli";

  meta = {
    description = "Playwright CLI for coding-agent browser automation (from nixpkgs playwright-driver)";
    homepage = "https://playwright.dev";
    license = lib.licenses.asl20;
    mainProgram = "playwright-cli";
    platforms = playwright-driver.meta.platforms;
  };
} ''
  # Fail the build if the browsers drift from the playwright that drives them.
  rev=$(jq -r '.browsers[] | select(.name == "chromium") | .revision' ${driver}/browsers.json)
  chrome=$(echo ${browsers}/chromium-"$rev"/chrome-linux*/chrome)
  if [ ! -x "$chrome" ]; then
    echo "playwright-driver ${driver.version} wants chromium-$rev but ${browsers} lacks it" >&2
    exit 1
  fi
  [ -f ${driver}/lib/tools/cli-client/cli.js ] || { echo "playwright-core has no cli-client" >&2; exit 1; }

  mkdir -p $out/bin
  makeWrapper ${nodejs}/bin/node $out/bin/playwright-cli \
    --add-flags ${driver}/lib/tools/cli-client/cli.js \
    --set PLAYWRIGHT_BROWSERS_PATH ${browsers} \
    --set PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS true \
    --set-default PLAYWRIGHT_MCP_BROWSER chromium \
    --set-default PLAYWRIGHT_MCP_EXECUTABLE_PATH "$chrome"${lib.optionalString (cdpEndpoint != null) " \\\n    --set-default PLAYWRIGHT_MCP_CDP_ENDPOINT ${lib.escapeShellArg cdpEndpoint}"}
''
