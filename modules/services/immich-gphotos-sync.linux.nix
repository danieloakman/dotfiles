{ lib, config, pkgs, env, ... }:
let
  immichCfg = config.my.services.immich;
  cfg = immichCfg.gphotos-sync;
  user = "immich";

  gphotos-uploader-cli = pkgs.callPackage ./_gphotos-uploader-cli/package.nix { };

  # A path-like account is a file holding the email; anything else is the email itself.
  accountIsFile = builtins.isPath cfg.account || lib.hasPrefix "/" (toString cfg.account);
  accountStr = toString cfg.account;

  tokenKeyFile = config.sops.secrets.gphotos_cli_tokenstore_key.path;

  # Shared by the sync service and the one-time `auth` run.
  cli = pkgs.writeShellApplication {
    name = "immich-gphotos-cli";
    runtimeInputs = [ gphotos-uploader-cli ];
    text = ''
      GPHOTOS_CLI_TOKENSTORE_KEY=$(tr -d '\r\n' < ${lib.escapeShellArg tokenKeyFile})
      export GPHOTOS_CLI_TOKENSTORE_KEY
      exec gphotos-uploader-cli --config ${lib.escapeShellArg cfg.config-dir} "$@"
    '';
  };

  sync = pkgs.writeShellApplication {
    name = "immich-gphotos-sync";
    runtimeInputs = with pkgs; [ coreutils curl jq gnugrep findutils cli ];
    text = ''
      umask 077
      server=${lib.escapeShellArg "http://127.0.0.1:${toString immichCfg.port}"}
      api_key=$(tr -d '\r\n' < ${lib.escapeShellArg immichCfg.immich-go.api-key})
      staging=${lib.escapeShellArg cfg.staging-root}
      config_dir=${lib.escapeShellArg cfg.config-dir}
      albums=(${lib.escapeShellArgs cfg.albums})

      ${if accountIsFile then ''
        account=$(tr -d '\r\n' < ${lib.escapeShellArg accountStr})
      '' else ''
        account=${lib.escapeShellArg accountStr}
      ''}

      api() { curl -fsS -H "x-api-key: $api_key" "$server$1" "''${@:2}"; }

      mkdir -p "$staging/.state" "$config_dir"

      # Export: download missing originals; prune assets that left the album.
      # DeleteAfterUpload empties the folder, so exported ids live in .state, not on disk.
      export_album() {
        local album=$1 dir="$staging/$1" state="$staging/.state/$1.ids"
        local id
        id=$(api /api/albums | jq -r --arg n "$album" '[.[] | select(.albumName == $n)][0].id // empty')
        if [[ -z $id ]]; then
          echo "Immich album not found: $album" >&2
          return 1
        fi
        mkdir -p "$dir"
        touch "$state"

        local assets
        assets=$(api "/api/albums/$id" | jq -r '.assets[] | [.id, .originalFileName] | @tsv')
        local current
        current=$(cut -f1 <<<"$assets")

        local aid name ext file
        while IFS=$'\t' read -r aid name; do
          [[ -n $aid ]] || continue
          grep -qxF "$aid" "$state" && continue
          ext=""
          [[ $name == *.* ]] && ext=".''${name##*.}"
          file="$dir/$aid$ext"
          api "/api/assets/$aid/original" -o "$file.part"
          mv "$file.part" "$file"
          echo "$aid" >> "$state"
        done <<<"$assets"

        # Prune staged files and state entries for assets no longer in the album.
        local f base
        while IFS= read -r -d "" f; do
          base=$(basename "$f")
          base=''${base%.part}
          base=''${base%.*}
          grep -qxF "$base" <<<"$current" || rm -f -- "$f"
        done < <(find "$dir" -maxdepth 1 -type f -print0)
        grep -xFf <(printf '%s\n' "$current") "$state" > "$state.tmp" || true
        mv "$state.tmp" "$state"
      }

      for album in "''${albums[@]}"; do
        if [[ $album == */* ]]; then
          echo "Album name must not contain '/': $album" >&2
          exit 1
        fi
        export_album "$album"
      done

      # Regenerate config.hjson (JSON is valid hjson) from the OAuth client file.
      jq -n \
        --arg account "$account" \
        --arg staging "$staging" \
        --rawfile creds ${lib.escapeShellArg cfg.credentials-file} \
        --args '
          ($creds | fromjson | (.installed // .web)) as $c
          | {
              APIAppCredentials: { ClientID: $c.client_id, ClientSecret: $c.client_secret },
              Account: $account,
              SecretsBackendType: "file",
              Jobs: [ $ARGS.positional[] | {
                SourceFolder: ($staging + "/" + .),
                Album: ("name:" + .),
                DeleteAfterUpload: true,
                IncludePatterns: [],
                ExcludePatterns: []
              } ]
            }' "''${albums[@]}" > "$config_dir/config.hjson.tmp"
      mv "$config_dir/config.hjson.tmp" "$config_dir/config.hjson"

      immich-gphotos-cli push
    '';
  };
in
{
  options.my.services.immich.gphotos-sync = {
    enable = lib.mkEnableOption "weekly sync of Immich albums to Google Photos (gphotos-uploader-cli)";
    albums = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "Mimsly" ];
      description = "Immich album names. Each is uploaded to the Google Photos album of the same name.";
    };
    staging-root = lib.mkOption {
      type = lib.types.str;
      default = "/run/media/HDD_1/immich-gphotos";
      description = "Export directory. Each album is staged in `<staging-root>/<Album>/`.";
    };
    config-dir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/immich-gphotos";
      description = "gphotos-uploader-cli config folder (generated config.hjson and token store).";
    };
    account = lib.mkOption {
      type = lib.types.either lib.types.str lib.types.path;
      description = ''
        Google account email. Either the plain email, or an absolute path
        to a file containing it (e.g. a sops secret path).
      '';
      example = lib.literalExpression "config.sops.secrets.personal_email.path";
    };
    credentials-file = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets."gcloud_credentials.json".path;
      defaultText = lib.literalExpression ''config.sops.secrets."gcloud_credentials.json".path'';
      description = "Runtime path of the Google OAuth client JSON (installed or web).";
    };
    interval = lib.mkOption {
      type = lib.types.str;
      default = "Sun *-*-* 03:00:00";
      description = "systemd OnCalendar expression for the sync.";
    };
  };

  config = lib.mkIf (immichCfg.enable && cfg.enable) {
    assertions = [{
      assertion = cfg.albums != [ ];
      message = "my.services.immich.gphotos-sync.albums must not be empty when enabled";
    }];

    # Declared here (not in secrets.linux.nix) so hosts without the feature
    # do not require the keys in secrets.yaml.
    sops.secrets = lib.genAttrs [ "personal_email" "gphotos_cli_tokenstore_key" ] (_: {
      group = "secrets";
      owner = env.user;
      mode = "0440";
    });

    # One-time: sudo -u immich -g secrets immich-gphotos-cli auth
    environment.systemPackages = [ cli ];

    systemd.tmpfiles.rules = [
      "d ${cfg.config-dir} 0700 ${user} ${user} -"
      "d ${cfg.staging-root} 0750 ${user} ${user} -"
    ];

    systemd.services.immich-gphotos-sync = {
      description = "Sync Immich albums to Google Photos";
      after = [ "immich-server.service" "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        User = user;
        Group = user;
        SupplementaryGroups = [ "secrets" "storage" ];
        ExecStart = lib.getExe sync;
        TimeoutStartSec = "12h";
      };
    };

    systemd.timers.immich-gphotos-sync = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.interval;
        Persistent = true;
        RandomizedDelaySec = "15m";
      };
    };
  };
}
