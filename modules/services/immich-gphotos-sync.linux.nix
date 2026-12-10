{ lib, config, pkgs, env, ... }:
let
  immichCfg = config.my.services.immich;
  cfg = immichCfg.gphotos-sync;
  user = "immich";

  gphotos-uploader-cli = pkgs.callPackage ./_gphotos-uploader-cli/package.nix { };

  # A leading "/" means a runtime file holding the email (e.g. a sops path).
  # Type is str only: a Nix path literal would be copied into the world-readable store.
  accountIsFile = lib.hasPrefix "/" cfg.account;

  includePatterns = builtins.toJSON ([ "_IMAGE_EXTENSIONS_" ] ++ lib.optional cfg.include-videos "_ALL_VIDEO_FILES_");

  tokenKeyFile = config.sops.secrets.gphotos_cli_tokenstore_key.path;

  # Shared album-name check (genConfig and sync): '/' would nest the staging
  # path, a leading '-' would be read as an option.
  albumCheck = ''
    album_valid() {
      [[ -n $1 && $1 != */* && $1 != -* ]]
    }
  '';

  # Writes config.hjson (JSON is valid hjson) with one job per album arg.
  # Secrets are read from files, never passed in argv.
  genConfig = pkgs.writeShellApplication {
    name = "immich-gphotos-gen-config";
    runtimeInputs = with pkgs; [ coreutils jq ];
    text = ''
      umask 077
      config_dir=${lib.escapeShellArg cfg.config-dir}
      staging=${lib.escapeShellArg cfg.staging-root}
      mkdir -p "$config_dir"
      trap 'rm -f "$config_dir/config.hjson.tmp"' EXIT

      ${albumCheck}
      for a in "$@"; do
        album_valid "$a" || { echo "Invalid album name: $a" >&2; exit 1; }
      done

      # The uploader validates job source folders exist, so `auth` and a
      # manual `push` need them before the first sync. Modes match the service.
      install -d -m 0750 "$staging"
      for a in "$@"; do
        install -d -m 0700 "$staging/$a"
      done

      # Via env (not argv, which is world-readable in /proc/<pid>/cmdline).
      ${if accountIsFile then ''
        account=$(tr -d '\r\n' < ${lib.escapeShellArg cfg.account})
      '' else ''
        account=${lib.escapeShellArg cfg.account}
      ''}
      export account

      jq -n \
        --arg staging "$staging" \
        --rawfile creds ${lib.escapeShellArg cfg.credentials-file} \
        --args '
          ($creds | fromjson | (.installed // .web)) as $c
          | (if ($c | type) == "object" and ($c.client_id // "") != "" and ($c.client_secret // "") != ""
             then . else error("credentials file lacks client_id/client_secret") end)
          | {
              APIAppCredentials: { ClientID: $c.client_id, ClientSecret: $c.client_secret },
              Account: $ENV.account,
              SecretsBackendType: "file",
              Jobs: [ $ARGS.positional[] | {
                SourceFolder: ($staging + "/" + .),
                Album: ("name:" + .),
                DeleteAfterUpload: true,
                IncludePatterns: ${includePatterns},
                ExcludePatterns: []
              } ]
            }' -- "$@" > "$config_dir/config.hjson.tmp"
      mv "$config_dir/config.hjson.tmp" "$config_dir/config.hjson"
    '';
  };

  # Shared by the sync service and the one-time `auth` run. Regenerates
  # config.hjson for all albums so `auth` works before the first sync, unless
  # the sync (which writes its own exported subset) sets IMMICH_GPHOTOS_KEEP_CONFIG.
  cli = pkgs.writeShellApplication {
    name = "immich-gphotos-cli";
    runtimeInputs = [ gphotos-uploader-cli genConfig pkgs.coreutils ];
    text = ''
      if [[ -z ''${IMMICH_GPHOTOS_KEEP_CONFIG:-} ]]; then
        immich-gphotos-gen-config ${lib.escapeShellArgs cfg.albums}
      fi
      GPHOTOS_CLI_TOKENSTORE_KEY=$(tr -d '\r\n' < ${lib.escapeShellArg tokenKeyFile})
      export GPHOTOS_CLI_TOKENSTORE_KEY
      exec gphotos-uploader-cli --config ${lib.escapeShellArg cfg.config-dir} "$@"
    '';
  };

  sync = pkgs.writeShellApplication {
    name = "immich-gphotos-sync";
    runtimeInputs = with pkgs; [ coreutils curl jq gnugrep findutils cli genConfig ];
    text = ''
      umask 077
      server=${lib.escapeShellArg "http://127.0.0.1:${toString immichCfg.port}"}
      staging=${lib.escapeShellArg cfg.staging-root}
      config_dir=${lib.escapeShellArg cfg.config-dir}
      albums=(${lib.escapeShellArgs cfg.albums})
      include_videos=${if cfg.include-videos then "1" else "0"}
      failures=0

      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT

      # Secrets go to files so they never appear in argv (/proc/<pid>/cmdline).
      printf 'x-api-key: %s\n' "$(tr -d '\r\n' < ${lib.escapeShellArg immichCfg.immich-go.api-key})" > "$tmp/headers"

      api() {
        curl -fsS --max-time 60 --retry 3 --retry-all-errors -H @"$tmp/headers" "$server$1" "''${@:2}"
      }
      # Returns 0 on success, 44 on HTTP 404 (original missing), 2 on curl
      # transport errors (Immich down: caller aborts the album), 1 otherwise.
      download() {
        local code rc=0
        code=$(curl -sS --max-time 3600 --retry 3 --retry-all-errors -H @"$tmp/headers" \
          -w '%{http_code}' "$server/api/assets/$1/original" -o "$2") || rc=$?
        case $rc in
          0) ;;
          6|7|28) echo "Transport error (curl $rc) downloading $1" >&2; return 2 ;;
          *) echo "curl error $rc downloading $1" >&2; return 1 ;;
        esac
        case $code in
          200) return 0 ;;
          404) return 44 ;;
          *) echo "HTTP $code downloading $1" >&2; return 1 ;;
        esac
      }

      mkdir -p "$staging/.state" "$config_dir"

      # Lists "<assetId>US<type>US<bytes or -1>US<originalFileName>" (US = 0x1f,
      # not whitespace so empty fields keep their column) for one album; $2 caps the page count.
      # Observed on Immich 3.4.1 (mara): the search response has nextCursor null
      # and nextPage "2" for a 1648-asset album, so a cursor loop stops after
      # page 1 (1000 assets). `page`/`albumIds` are marked deprecated in the
      # v3.4.1 OpenAPI spec but are what the server honours; revisit on upgrade.
      # Trashed/archived handling follows Immich search defaults (not verified).
      # Without videos the query filters `type: IMAGE` (flat `type` is deprecated
      # in v3.4.1 but honoured, like `albumIds`).
      list_assets() {
        local id=$1 max_pages=$2 page=1 body resp n next
        while :; do
          body=$(jq -n --arg id "$id" --argjson p "$page" --argjson v "$include_videos" \
            '{albumIds: [$id], size: 1000, page: $p, withExif: true} + (if $v == 1 then {} else {type: "IMAGE"} end)') || return 1
          resp=$(api /api/search/metadata -X POST -H 'Content-Type: application/json' -d @- <<<"$body") || return 1
          jq -e '.assets.items | type == "array"' <<<"$resp" >/dev/null || {
            echo "Unexpected search response for album $id" >&2
            return 1
          }
          n=$(jq -r '.assets.items | length' <<<"$resp") || return 1
          [[ $n -gt 0 ]] || break
          jq -r '.assets.items[] | [.id, .type, ((.exifInfo.fileSizeInByte // -1) | tostring), (.originalFileName // "")] | join("\u001f")' <<<"$resp" || return 1
          next=$(jq -r '.assets.nextPage // empty' <<<"$resp") || return 1
          [[ -n $next ]] || break
          if ! [[ $next =~ ^[0-9]+$ ]] || [[ $next -le $page || $next -gt $max_pages ]]; then
            echo "Unexpected nextPage '$next' (page $page, max $max_pages)" >&2
            return 1
          fi
          page=$next
        done
      }

      # Prints the number of assets Immich says match the same filter as
      # list_assets (POST /api/search/statistics, `total`). Fails if unusable.
      expected_total() {
        local body resp total
        body=$(jq -n --arg id "$1" --argjson v "$include_videos" \
          '{albumIds: [$id]} + (if $v == 1 then {} else {type: "IMAGE"} end)') || return 1
        resp=$(api /api/search/statistics -X POST -H 'Content-Type: application/json' -d @- <<<"$body") || return 1
        total=$(jq -r '.total | if type == "number" then floor else empty end' <<<"$resp") || return 1
        [[ $total =~ ^[0-9]+$ ]] || return 1
        echo "$total"
      }

      # Export: download missing originals, prune assets that left the album.
      # DeleteAfterUpload empties the folder, so exported ids live in .state, not on disk.
      # File names carry an epoch so a removed-then-re-added asset gets a new path
      # (the uploader tracker is keyed by path and would otherwise skip it).
      # Called inside `if`, so errexit is off here: every step is checked explicitly.
      export_album() {
        local album=$1 dir="$staging/$1" state="$staging/.state/$1.ids"
        local id count albums_json assets
        albums_json=$(api /api/albums) || return 1
        id=$(jq -r --arg n "$album" '[.[] | select(.albumName == $n)][0].id // empty' <<<"$albums_json") || return 1
        if [[ -z $id ]]; then
          echo "Immich album not found: $album" >&2
          return 1
        fi
        count=$(jq -r --arg n "$album" '[.[] | select(.albumName == $n)][0].assetCount // 0' <<<"$albums_json") || return 1
        assets=$(list_assets "$id" $(((count + 999) / 1000 + 1))) || return 1
        mkdir -p "$dir" || return 1
        touch "$state" || return 1
        find "$dir" -maxdepth 1 -name '*.part' -delete || return 1

        local current listed downloaded=0 skipped=0 failed=0 rc
        local us=$'\x1f' expected="" prune_ok=1 nonimage=0 noexif=0 label=photos
        [[ $include_videos -eq 0 ]] || label=assets
        current=$(cut -d "$us" -f1 <<<"$assets")
        listed=$(grep -c . <<<"$current" || true)
        echo "[$album] listed $listed $label (album reports $count; videos $([[ $include_videos -eq 1 ]] && echo included || echo excluded))"

        # Prune only when the listing is provably complete: it must match
        # Immich's own total for the same filter.
        if expected=$(expected_total "$id"); then
          if [[ $listed -ne $expected ]]; then
            echo "[$album] WARNING: listed $listed but Immich reports $expected; skipping prune" >&2
            prune_ok=0
            failures=$((failures + 1))
          fi
        else
          echo "[$album] WARNING: could not get expected total; skipping prune" >&2
          prune_ok=0
          # Without a total, an empty listing of a non-empty album is not trusted.
          if [[ $listed -eq 0 && $count -gt 0 ]]; then
            echo "[$album] empty listing but album has $count assets; aborting" >&2
            return 1
          fi
        fi
        if [[ $include_videos -eq 0 && $listed -gt 0 ]]; then
          nonimage=$(cut -d "$us" -f2 <<<"$assets" | grep -vc '^IMAGE$' || true)
          if [[ $nonimage -gt 0 ]]; then
            echo "[$album] WARNING: $nonimage non-image assets in images-only listing (type filter ignored?); not staging them, skipping prune" >&2
            prune_ok=0
          fi
        fi
        if [[ $listed -gt 0 ]]; then
          noexif=$(cut -d "$us" -f3 <<<"$assets" | grep -c '^-1$' || true)
          if [[ $((noexif * 2)) -gt $listed ]]; then
            echo "[$album] WARNING: exifInfo missing on $noexif of $listed assets; size estimate unreliable, skipping prune" >&2
            prune_ok=0
          fi
        fi

        # Upload size preview: assets not yet staged.
        local aid atype name size ext file pending=0 pending_bytes=0
        while IFS=$us read -r aid atype size name; do
          [[ -n $aid ]] || continue
          [[ $include_videos -eq 1 || $atype == IMAGE ]] || continue
          grep -qxF "$aid" "$state" && continue
          pending=$((pending + 1))
          [[ $size =~ ^[0-9]+$ ]] && pending_bytes=$((pending_bytes + size))
        done <<<"$assets"
        echo "$album: $pending $label, ~$(numfmt --to=iec --suffix=B "$pending_bytes") to stage"

        while IFS=$us read -r aid atype size name; do
          [[ -n $aid ]] || continue
          [[ $include_videos -eq 1 || $atype == IMAGE ]] || continue
          grep -qxF "$aid" "$state" && continue
          ext=""
          if [[ $name == *.* ]]; then
            ext=$(tr -cd 'A-Za-z0-9' <<<"''${name##*.}")
            [[ -z $ext ]] || ext=".$ext"
          fi
          file="$dir/''${aid}__$(date +%s)$ext"
          rc=0
          download "$aid" "$file.part" || rc=$?
          case $rc in
            0)
              if mv "$file.part" "$file" && echo "$aid" >> "$state"; then
                downloaded=$((downloaded + 1))
                [[ $((downloaded % 100)) -ne 0 ]] || echo "[$album] downloaded $downloaded so far"
              else
                # Not recorded in state: drop the file so the next run retries it.
                rm -f "$file.part" "$file"
                echo "Staging failed: $album/$aid" >&2
                failed=$((failed + 1))
                failures=$((failures + 1))
              fi
              ;;
            44)
              rm -f "$file.part"
              echo "Warning: original missing (404), skipping: $album/$aid" >&2
              skipped=$((skipped + 1))
              ;;
            2)
              rm -f "$file.part"
              failures=$((failures + 1))
              echo "[$album] aborting: Immich unreachable (downloaded $downloaded, skipped $skipped, failed $failed, listed $listed)" >&2
              return 1
              ;;
            *)
              rm -f "$file.part"
              echo "Download failed: $album/$aid" >&2
              failed=$((failed + 1))
              failures=$((failures + 1))
              ;;
          esac
        done <<<"$assets"
        echo "[$album] downloaded $downloaded, skipped $skipped (404), failed $failed, listed $listed"

        # One-off 404s are warnings; every asset 404ing means something systemic.
        if [[ $listed -gt 0 && $skipped -eq $listed ]]; then
          echo "[$album] every listed asset returned 404; treating as failure" >&2
          failures=$((failures + 1))
          return 1
        fi

        # Prune. Assets that left the album (set difference) only when the
        # listing was verified complete (prune_ok). With videos disabled, staged
        # video files are also removed by extension, which can never hit photos
        # and is safe on a partial listing; their ids are dropped from state.
        local f base fid fext drop prune_failed=0
        : > "$tmp/drop"
        find "$dir" -maxdepth 1 -type f -print0 > "$tmp/staged" || return 1
        while IFS= read -r -d "" f; do
          base=$(basename "$f")
          fid=''${base%%__*}
          drop=0
          if grep -qxF "$fid" <<<"$current"; then
            :
          elif [[ $prune_ok -eq 1 ]]; then
            drop=1
          elif [[ $include_videos -eq 0 && $base == *.* ]]; then
            fext=''${base##*.}
            case ''${fext,,} in
              mp4|m4v|mov|avi|mkv|webm|3gp|3g2|mpg|mpeg|mts|m2ts|wmv|flv|ogv) drop=1 ;;
              *) ;;
            esac
          fi
          if [[ $drop -eq 1 ]]; then
            if rm -f -- "$f"; then
              echo "$fid" >> "$tmp/drop" || return 1
            else
              echo "Prune failed: $f" >&2
              prune_failed=1
            fi
          fi
        done < "$tmp/staged"
        if [[ $prune_ok -eq 1 ]]; then
          { grep -xFf <(printf '%s\n' "$current") "$state" || true; } > "$state.tmp" || return 1
        else
          { grep -vxFf "$tmp/drop" "$state" || true; } > "$state.tmp" || return 1
        fi
        mv "$state.tmp" "$state" || return 1
        if [[ $prune_failed -ne 0 ]]; then
          failures=$((failures + 1))
          return 1
        fi
      }

      ${albumCheck}
      exported=()
      for album in "''${albums[@]}"; do
        if ! album_valid "$album"; then
          echo "Invalid album name (empty, contains '/' or starts with '-'): $album" >&2
          failures=$((failures + 1))
          continue
        fi
        if export_album "$album"; then
          exported+=("$album")
        else
          echo "Export failed: $album" >&2
          failures=$((failures + 1))
        fi
      done

      if [[ ''${#exported[@]} -eq 0 ]]; then
        echo "No album exported; skipping push" >&2
        exit 1
      fi

      immich-gphotos-gen-config "''${exported[@]}"
      export IMMICH_GPHOTOS_KEEP_CONFIG=1

      immich-gphotos-cli push || failures=$((failures + 1))

      if [[ $failures -gt 0 ]]; then
        echo "$failures failure(s)" >&2
        exit 1
      fi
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
      type = lib.types.str;
      description = ''
        Google account email, or an absolute runtime path (string, starting
        with "/") to a file containing it, e.g. a sops secret path.
        Never use a Nix path literal; it would be copied to the Nix store.
      '';
      example = lib.literalExpression "config.sops.secrets.personal_email.path";
    };
    credentials-file = lib.mkOption {
      type = lib.types.str;
      default = config.sops.secrets."gcloud_credentials.json".path;
      defaultText = lib.literalExpression ''config.sops.secrets."gcloud_credentials.json".path'';
      description = "Runtime path of the Google OAuth client JSON (installed or web).";
    };
    include-videos = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Also export and upload videos. Off by default (photos only) to limit
        Google Photos quota use. Disabling it makes the next sync delete
        already-staged videos and drop their ids from the sync state.
      '';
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
    ];

    systemd.services.immich-gphotos-sync = {
      description = "Sync Immich albums to Google Photos";
      after = [ "immich-server.service" "network-online.target" ];
      wants = [ "network-online.target" "immich-server.service" ];
      unitConfig.RequiresMountsFor = [ cfg.staging-root cfg.config-dir ];
      serviceConfig = {
        Type = "oneshot";
        User = user;
        Group = user;
        SupplementaryGroups = [ "secrets" "storage" ];
        # Created at run time (after the mount), not by tmpfiles at boot.
        ExecStartPre = "+${pkgs.coreutils}/bin/install -d -o ${user} -g ${user} -m 0750 ${lib.escapeShellArg cfg.staging-root}";
        ExecStart = lib.getExe sync;
        TimeoutStartSec = "12h";

        # Not PrivateUsers: it maps the storage gid to nogroup.
        ProtectSystem = "strict";
        ReadWritePaths = [ cfg.staging-root cfg.config-dir ];
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        LockPersonality = true;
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
