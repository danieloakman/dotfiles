# Garage (S3-compatible store) on one node for grid-preview dev stress testing.
# Opt-in: `my.services.garage.enable`. Public exposure via Tailscale Funnel is a
# separate opt-in: `my.services.garage.funnel.enable`. See garage.md.
{ config, lib, pkgs, env, ... }:
let
  cfg = config.my.services.garage;
  ts = lib.getExe config.services.tailscale.package;
  s3Addr = "127.0.0.1:${toString cfg.s3-port}";
  adminAddr = "127.0.0.1:${toString cfg.admin-port}";
  publicUrl = "https://${cfg.funnel.hostname}:${toString cfg.funnel.port}";
  passEntry = "api_keys/grid-preview/garage-dev";
  cliDir = "/run/garage-cli";
  toml = pkgs.formats.toml { };
  serverSettings = config.services.garage.settings;
  # Client config for the `garage` CLI: same cluster, but node_key is read from
  # cliDir (the daemon's metadata_dir is DynamicUser-private under /var/lib/private).
  cliConfig = toml.generate "garage-cli.toml" (serverSettings // { metadata_dir = "${cliDir}/meta"; });
  # DynamicUser StateDirectory: /var/lib/<x> is a symlink into /var/lib/private/<x>.
  daemonMeta = "/var/lib/private/" + lib.removePrefix "/var/lib/" serverSettings.metadata_dir;
  cliKeyScript = ''
    src=${daemonMeta}
    for _ in $(seq 30); do
      [ -s "$src/node_key" ] && [ -s "$src/node_key.pub" ] && break
      sleep 1
    done
    [ -s "$src/node_key.pub" ] || { echo "garage node key missing" >&2; exit 1; }
    install -d -m 0750 -g secrets ${cliDir} ${cliDir}/meta
    install -m 0440 -g secrets "$src/node_key" "$src/node_key.pub" ${cliDir}/meta/
  '';

  bootstrap = pkgs.writeShellApplication {
    name = "garage-dev-bootstrap";
    runtimeInputs = [ pkgs.coreutils pkgs.gawk pkgs.gnugrep pkgs.gnused pkgs.jq pkgs.awscli2 ];
    # `garage` (sops env wrapper) and `pass` come from the system PATH.
    text = ''
      export GARAGE_CONFIG_FILE=${cliConfig}
      # Idempotent. Prints no secrets: the S3 key goes straight into pass via stdin.
      bucket=${lib.escapeShellArg cfg.bucket}
      keyname=grid-preview-dev
      region=${lib.escapeShellArg cfg.region}
      entry=${lib.escapeShellArg passEntry}

      command -v garage >/dev/null || { echo "garage CLI not on PATH (enable my.services.garage)" >&2; exit 1; }
      command -v pass >/dev/null || { echo "pass not on PATH" >&2; exit 1; }

      for _ in $(seq 30); do garage status >/dev/null 2>&1 && break; sleep 2; done
      garage status >/dev/null

      # Layout: assign this single node once.
      if garage status | grep -q 'NO ROLE ASSIGNED'; then
        node=$(garage status | awk '$1 ~ /^[0-9a-f]{16}$/ {print $1; exit}')
        [ -n "$node" ] || { echo "no node id found" >&2; exit 1; }
        garage layout assign -z dc1 -c ${lib.escapeShellArg cfg.layout-capacity} "$node" >/dev/null
        ver=$(garage layout show | sed -n 's/.*version: *\([0-9][0-9]*\).*/\1/p' | head -1)
        garage layout apply --version "$(( ''${ver:-0} + 1 ))" >/dev/null
        echo "layout applied"
      else
        echo "layout already assigned"
      fi

      # Bucket + quota (cheap size sanity on a publicly reachable endpoint).
      garage bucket info "$bucket" >/dev/null 2>&1 || garage bucket create "$bucket" >/dev/null
      garage bucket set-quotas "$bucket" --max-size ${lib.escapeShellArg cfg.bucket-max-size} >/dev/null
      echo "bucket $bucket ready"

      # Key: create once; the secret never touches stdout or argv.
      garage key info "$keyname" >/dev/null 2>&1 || garage key create "$keyname" >/dev/null
      garage bucket allow --read --write --owner "$bucket" --key "$keyname" >/dev/null

      store=''${PASSWORD_STORE_DIR:-$HOME/.password-store}
      kid=$(garage key info --key-id "$keyname")
      secret=$(garage key info --secret-key "$keyname")
      [ -n "$kid" ] && [ -n "$secret" ] || { echo "empty key id/secret from garage" >&2; exit 1; }
      # Public endpoint only when Funnel is enabled; else the local one.
      endpoint=${lib.escapeShellArg (if cfg.funnel.enable then publicUrl else "http://${s3Addr}")}
      new=$(mktemp)
      trap 'rm -f "$new"' EXIT
      {
        printf 'S3_ACCESS_KEY_ID=%s\n' "$kid"
        printf 'S3_SECRET_ACCESS_KEY=%s\n' "$secret"
        printf 'S3_ENDPOINT=%s\n' "$endpoint"
        printf 'S3_REGION=%s\n' "$region"
        printf 'S3_BUCKET=%s\n' "$bucket"
        printf 'S3_PATH_STYLE=true\n'
      } > "$new"
      # Rewrite when missing, incomplete or stale (key, endpoint); no secret on stdout/argv.
      if [ -e "$store/$entry.gpg" ] && pass show "$entry" 2>/dev/null | cmp -s - "$new"; then
        echo "pass entry $entry up to date"
      else
        pass insert --multiline --force "$entry" < "$new" >/dev/null
        echo "pass entry $entry written"
      fi
      rm -f "$new"

      # CORS (browser PUT/GET from the web dev build). Creds via env, not argv.
      cors=$(mktemp)
      trap 'rm -f "$cors"' EXIT
      cat > "$cors" <<'JSON'
      ${builtins.toJSON { CORSRules = [{ AllowedOrigins = cfg.cors-origins; AllowedMethods = [ "GET" "PUT" "HEAD" ]; AllowedHeaders = [ "*" ]; ExposeHeaders = [ "ETag" ]; MaxAgeSeconds = 3600; }]; }}
      JSON
      AWS_ACCESS_KEY_ID=$(garage key info --key-id "$keyname") \
      AWS_SECRET_ACCESS_KEY=$(garage key info --secret-key "$keyname") \
      AWS_DEFAULT_REGION="$region" \
        aws --endpoint-url http://${s3Addr} s3api put-bucket-cors \
          --bucket "$bucket" --cors-configuration "file://$cors"
      echo "cors set"
    '';
  };
in
{
  options.my.services.garage = {
    enable = lib.mkEnableOption "Garage S3-compatible store (single node, dev)";
    s3-port = lib.mkOption { type = lib.types.port; default = 3900; };
    admin-port = lib.mkOption { type = lib.types.port; default = 3903; };
    region = lib.mkOption { type = lib.types.str; default = "garage"; };
    bucket = lib.mkOption { type = lib.types.str; default = "grid-preview-images-dev"; };
    bucket-max-size = lib.mkOption {
      type = lib.types.str;
      default = "20GiB";
      description = "Bucket quota applied by garage-dev-bootstrap; protects / (see disk-guard).";
    };
    layout-capacity = lib.mkOption {
      type = lib.types.str;
      default = "100GB";
      description = "Node weight in the layout (not enforced on disk).";
    };
    cors-origins = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "http://localhost:8081" ];
    };
    funnel = {
      enable = lib.mkEnableOption ''
        public HTTPS exposure of the S3 port via Tailscale Funnel (node level).
        Needs the `funnel` nodeAttr for this node in the tailnet policy'';
      port = lib.mkOption {
        type = lib.types.enum [ 8443 10000 ];
        default = 8443;
        description = "Funnel port. 443 is excluded: Funnel there would publish the tailnet-only handlers.";
      };
      hostname = lib.mkOption {
        type = lib.types.str;
        default = "${config.networking.hostName}.dinosaur-crocodile.ts.net";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      sops.secrets.garage_rpc_secret = { };
      sops.secrets.garage_admin_token = { };
      # Readable by the `secrets` group so the `garage` CLI wrapper (which sources
      # this file) works for the login user without sudo.
      sops.templates."garage.env" = {
        owner = env.user;
        group = "secrets";
        mode = "0440";
        content = ''
          GARAGE_RPC_SECRET=${config.sops.placeholder.garage_rpc_secret}
          GARAGE_ADMIN_TOKEN=${config.sops.placeholder.garage_admin_token}
        '';
      };

      services.garage = {
        enable = true;
        package = pkgs.garage_2;
        environmentFile = config.sops.templates."garage.env".path;
        settings = {
          metadata_dir = "/var/lib/garage/meta";
          data_dir = "/var/lib/garage/data";
          db_engine = "lmdb";
          replication_factor = 1;
          rpc_bind_addr = "127.0.0.1:3901";
          rpc_public_addr = "127.0.0.1:3901";
          s3_api = {
            s3_region = cfg.region;
            api_bind_addr = s3Addr;
            # No root_domain: path-style only.
          };
          admin.api_bind_addr = adminAddr;
        };
      };

      systemd.services.garage.after = [ "sops-nix.service" ];

      # The daemon's /var/lib/garage is private to its DynamicUser, so the CLI
      # (which needs node_key{,.pub}) cannot run as the login user. Publish a copy
      # to group `secrets`, which already holds the RPC secret and admin token
      # (same privilege). No sudo needed for `garage` / garage-dev-bootstrap.
      environment.variables.GARAGE_CONFIG_FILE = "${cliConfig}";
      systemd.services.garage-cli-key = {
        description = "Publish Garage node key for the group-readable CLI config";
        after = [ "garage.service" ];
        bindsTo = [ "garage.service" ];
        # multi-user.target too: a switch with garage already running does not
        # start units wanted only by garage.service.
        wantedBy = [ "garage.service" "multi-user.target" ];
        restartTriggers = [ cliKeyScript cliConfig ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "60s";
          RuntimeDirectory = "garage-cli";
          RuntimeDirectoryMode = "0750";
          RuntimeDirectoryPreserve = true;
        };
        script = cliKeyScript;
        path = [ pkgs.coreutils ];
      };

      # Shadow the stock wrapper so the CLI config applies even where the
      # GARAGE_CONFIG_FILE login env is missing (existing shells, sudo, cron).
      environment.systemPackages = [
        bootstrap
        (lib.hiPrio (pkgs.writeShellScriptBin "garage" ''
          export GARAGE_CONFIG_FILE="''${GARAGE_CONFIG_FILE:-${cliConfig}}"
          set -a
          [ -f ${lib.escapeShellArg config.services.garage.environmentFile} ] && . ${lib.escapeShellArg config.services.garage.environmentFile}
          exec ${lib.getExe config.services.garage.package} "$@"
        ''))
      ];

      my.services.appctl.services.garage = {
        description = "Garage S3 (dev)";
        units = [ "garage.service" ];
        memoryHigh = "1G";
        oomScoreAdjust = 300;
      };

      my.services.homepage.services."Garage S3" = {
        description = "S3 dev store (admin API, local)";
        href = "http://${adminAddr}/health";
        group = "Files";
        icon = "mdi-bucket";
      };
    }

    (lib.mkIf cfg.funnel.enable {
      # Node-level Funnel on its own port; the existing :443 tailnet-only serve
      # handlers are untouched. Fails loudly (no restart loop) if tailscaled is
      # down or the `funnel` nodeAttr is missing; fix and `systemctl restart`.
      systemd.services.garage-funnel = {
        description = "Expose Garage S3 via Tailscale Funnel";
        after = [ "tailscaled.service" "tailscale-serve.service" "garage.service" ];
        wants = [ "tailscaled.service" ];
        bindsTo = [ "garage.service" ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ s3Addr (toString cfg.funnel.port) ];
        path = [ pkgs.coreutils pkgs.gnugrep pkgs.jq ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "150s";
          # `off` is scoped to this port (verified: `serve --https=N off` is accepted);
          # `funnel reset` would wipe the :443 handlers. `-` tolerates "handler does not exist".
          ExecStop = "-${ts} funnel --https=${toString cfg.funnel.port} off";
        };
        script = ''
          for _ in $(seq 30); do
            ${ts} status --json 2>/dev/null | grep -q '"BackendState": "Running"' && break
            sleep 2
          done
          ${ts} status --json 2>/dev/null | grep -q '"BackendState": "Running"' \
            || { echo "tailscaled not running" >&2; exit 1; }
          # timeout: without the funnel nodeAttr the CLI can wait for approval.
          timeout 60 ${ts} funnel --bg --yes --https=${toString cfg.funnel.port} http://${s3Addr} </dev/null \
            || { echo "tailscale funnel failed: is the 'funnel' nodeAttr granted to this node in the tailnet policy?" >&2; exit 1; }
          ${ts} serve status --json | jq -e --arg p ":${toString cfg.funnel.port}" \
            '.AllowFunnel // {} | to_entries | any(.value and (.key | endswith($p)))' >/dev/null \
            || { echo "funnel not active on :${toString cfg.funnel.port} (missing 'funnel' nodeAttr?)" >&2; exit 1; }
          echo "Garage S3 public at ${publicUrl}"
        '';
      };
    })
  ]);
}
