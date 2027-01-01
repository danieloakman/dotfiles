{ config, lib, modulesPath, env, ... }:
let
  bf = config.my.services.telegram-bots.brownFamScripts;
  brownFamUsers = [
    8348310754 # Dan
    8789816198 # Sheridan / Trotty
  ];
  brownFamPayers = [
    {
      name = "Dan";
      telegramId = 8348310754;
      aliases = [ "Dan" "Daniel" ];
    }
    {
      name = "Trotty";
      telegramId = 8789816198;
      aliases = [ "Trotty" "Sheridan" ];
    }
  ];
in
{
  imports = [
    # Include the results of the hardware scan.
    (modulesPath + "/installer/scan/not-detected.nix")
  ];

  my = {
    profiles.dev-workstation.enable = true;
    programs = {
      opencode = {
        enable = true;
        # web.enable = true;
        providers = {
          claude.enable = true;
        };
      };
      t3code.serve.enable = true;
      orca.serve = {
        enable = true;
        # Tailscale MagicDNS — clients (akatosh, phone) dial this, not localhost.
        pairing-address = "mara.dinosaur-crocodile.ts.net";
      };
      # JSON bot status for the phone widget: https://mara.dinosaur-crocodile.ts.net/orca-status.json (tailnet only).
      orca.status-feed = {
        enable = true;
        # Feed links open https bounce pages (/open/<id>/) that redirect to orca://bot/<id>.
        base-url = "https://mara.dinosaur-crocodile.ts.net";
      };
      herdr = {
        enable = false;
        collie = {
          enable = false;
          # Source from Github repo:
          source = {
            user = "AltanS";
            repo = "collie";
            ref = "v1.10.1";
          };
          # Or source from local file path:
          # source = /home/dano/repos/personal/collie;
          # Tailscale login that may drive agents (see Collie README → security).
          trusted-user = "doakman94@gmail.com";
          # Exposed via services.tailscale.serve (not MagiDNS root serve).
          public-hosts = [ "herdr-collie.dinosaur-crocodile.ts.net" ];
          public-url = "https://herdr-collie.dinosaur-crocodile.ts.net";
          web-push.enable = true;
        };
        gui = {
          enable = false;
          public-hosts = [ "herdr-gui.dinosaur-crocodile.ts.net" ];
          public-url = "https://herdr-gui.dinosaur-crocodile.ts.net";
        };
      };
      # Webhook CLI for Orca bots (Pax, Victra, …) to message Grok Bot assistants.
      # Messages go to Darrow (Chief of Staff). Token stays in
      # ~/.config/grokbot/darrow-webhook-secret (pass grokbot/darrow-webhook),
      # or GROKBOT_WEBHOOK_SECRET_FILE.
      grok-bot.msgCli.enable = true;
      mobile-dev.enable = true; # project flake dev shells override ANDROID_* and PATH
      mobile-dev.usb.enable = true; # seatless USB ADB (adbusers)
      # tmux.enable = true;
      # zellij = {
      #   enable = true;
      #   auto-start.enable = true;
      # };
    };
    services = {
      dns-ad-block = {
        enable = true;
        # opt-in: per-device DNS → mara Tailscale IP.
        # tailnet: peers with "Use Tailscale DNS" → AdGuard (set Override + nameserver in admin console).
        mode = "tailnet";
        # This host uses local AdGuard (127.0.0.1); default is already true.
        useLocally = true;
      };
      cockpit = let port = 19090; in {
        enable = false;
        inherit port;
        allowed-origins = [
          "https://mara-cockpit.dinosaur-crocodile.ts.net"
        ];
      };
      docker.enable = true;
      # Dev S3 for grid-preview stress tests. Funnel exposes it publicly at https://mara.dinosaur-crocodile.ts.net:8443; see modules/services/garage.md.
      garage.enable = true;
      garage.funnel.enable = true;
      # glances.enable = true;
      headroom.enable = true;
      homepage = let port = 9092; in {
        inherit port;
        enable = true;
        allowed-hosts = "${config.networking.hostName}:${toString port},localhost:${toString port},homepage.dinosaur-crocodile.ts.net";
        widgets.search.enable = false;
        # integrations.tailscale = {
        #   enable = true;
        #   device-id = "nvPnGBzJke11CNTRL";
        # };
      };
      immich = {
        enable = true;
        immich-go.enable = true;
        media-location = "/run/media/HDD_1/immich";
        gphotos-sync = {
          enable = false;
          albums = [ "Mimsly" ];
          account = config.sops.secrets.personal_email.path;
        };
      };
      # n8n.enable = true;
      paperless = {
        enable = true;
        domain = "paperless.dinosaur-crocodile.ts.net";
        media-dir = "/run/media/HDD_1/paperless";
      };
      postiz = let port = 10322; in {
        enable = false;
        inherit port;
        # public-base-url = "https://postiz.dinosaur-crocodile.ts.net";
        public-base-url = "http://mara:${toString port}";
        jwt-secret-file = config.sops.secrets.postiz_jwt_secret.path;
      };
      # Weekly dev-cache prune and an hourly alert when / is nearly full.
      disk-guard.enable = true;
      # Soft-remediate internet/Tailscale failures; reboot up to 3 times then stay up.
      connectivity-watchdog = {
        enable = true;
        check-interval = "15min";
      };
      # Weekly vulnix scan + optional security-feed poller → Telegram (Dan).
      vuln-monitor = {
        enable = true;
        # Notify via telegram-bots instance agent (chat-ids configured there).
        feeds.enable = true;
        triage.enable = true;
      };
      pia.enable = true;
      playwright-browser = {
        enable = true;
        default-browser = true;
      };
      qbittorrent = {
        enable = true;
        download-dir = "/run/media/HDD_1/Downloads";
        vpn = {
          enable = true;
          external-interface = "eno1";
          # DE Streaming Optimized — AU Sydney blackholed apibay/TPB search.
          # Runtime hops: qbittorrent-vpn-switch / qbittorrent-vpn-test.
          profile = "de-germany-so";
        };
      };
      # speedtest-tracker.enable = true;
      stirling-pdf.enable = true;
      streaming.jellyfin.enable = true;
      syncthing.enable = true;
      tailscale = {
        enable-as-exit-node = true;
        use-routing-features = "server";
      };
      tandoor.enable = false;
      telegram-bots.instances = {
        agent = {
          enable = true;
          token-secret = "agent_telegram_bot_token";
          chat-ids = [ 8348310754 ]; # Dan
          allowed-user-ids = [ 8348310754 ];
        };
        # Family guest bot (expenses / calendar / tasks). Token: fam_telegram_bot_token.
        # Telegram first names are Daniel / Sheridan; sheet columns stay Dan / Trotty.
        brown-fam = {
          enable = true;
          token-secret = "fam_telegram_bot_token";
          guest-mode = true;
          timezone = "Australia/Sydney";
          chat-ids = brownFamUsers ++ [ (-5318760817) ];
          allowed-user-ids = brownFamUsers;
          context = {
            calendarId = "primary";
            tasklist = "@default";
            workspace = "${env.home}/repos/personal/dotfiles";
            payers = brownFamPayers;
          };
          # timeoutSec must exceed ask wait (default 600s) + gws/spreadsheet work.
          commands = {
            expense = {
              description = "e.g. 15 coffee · trotty paid 40 lunch · Kmart Amex";
              package = bf.expense;
              timeoutSec = 660;
            };
            task = {
              description = "e.g. buy milk · buy milk tomorrow";
              package = bf.task;
              timeoutSec = 660;
            };
            cal = {
              description = "e.g. 2026-10-25 15:00 dentist · or free-form";
              aliases = [ "calendar" ];
              package = bf.cal;
              timeoutSec = 660;
            };
          };
          # Free-form messages (allowed users, private chats) go to the Orca bot.
          orca = {
            bot = "BrownFam";
            ack = "typing";
            sendDirs = [ "/home/dano/Sync/imgs" ];
          };
        };
      };
      # uptime-kuma.enable = true;
      # wakeonlan.enable = true; # TODO: try this out
    };
  };

  boot = {
    # Reboot 10s after a panic, and treat an oops as a panic, instead of hanging until a manual reset.
    kernel.sysctl = {
      "kernel.panic" = 10;
      "kernel.panic_on_oops" = 1;
    };
    initrd = {
      availableKernelModules = [ "xhci_pci" "ahci" "nvme" "usbhid" "usb_storage" "sd_mod" ];
      kernelModules = [ ];
    };
    kernelModules = [ "kvm-intel" ];
    extraModulePackages = [ ];
  };

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-uuid/57e37ff0-9c7c-4aa4-9955-cb7ad0d7cca3";
      fsType = "ext4";
    };
    "/boot" = {
      device = "/dev/disk/by-uuid/265B-6120";
      fsType = "vfat";
      options = [ "fmask=0077" "dmask=0077" ];
    };
    "/run/media/HDD_1" = {
      device = "/dev/disk/by-uuid/567A58A4260BD810";
      # Kernel driver; avoids ntfs-3g (heap OOB / LPE fixed only in 2026.11.23, not in nixpkgs yet).
      fsType = "ntfs3";
      # umask matches ntfs-3g permissive perms; services run as other users.
      # nofail + short device timeout so a dirty/missing disk cannot block boot.
      options = [ "umask=000" "nofail" "x-systemd.device-timeout=10s" ];
    };
  };
  systemd.tmpfiles.rules = [
    "d /run/media/HDD_1 0770 root storage -"
  ];

  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 8192; # MB
    }
  ];

  # Default zram priority 5 outranks the swapfile (null priority -> kernel negative).
  zramSwap.enable = true;

  # Enables DHCP on each ethernet and wireless interface. In case of scripted networking
  # (the default) this is the recommended approach. When using systemd-networkd it's
  # still possible to use this option, but it's recommended to use it in conjunction
  # with explicit per-interface declarations with `networking.interfaces.<interface>.useDHCP`.
  networking.useDHCP = lib.mkDefault true;
  # networking.interfaces.eno1.useDHCP = lib.mkDefault true;
  # networking.interfaces.wlp0s20f3.useDHCP = lib.mkDefault true;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  # Bootloader.
  boot.loader = {
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  networking.hostName = "mara";

  # The journal was 1.1G when / filled. 500M still covers a boot and a
  # failed rebuild. `just gc-hard` can vacuum lower by hand.
  # extraConfig was removed in this nixpkgs; Journal.SystemMaxUse is the same key.
  services.journald.settings.Journal.SystemMaxUse = "500M";

  # Configure console keymap
  console.keyMap = "us";

  # Small root NVMe (233G, /nix on the same filesystem) + frequent rebuilds.
  # Tighter generation GC than the shared 14d/3 policy. The timer is
  # programs.nh.clean (weekly). nix.gc.automatic stays off.
  programs.nh.clean.extraArgs = lib.mkForce "--keep-since 5d --keep 3 --keep-one";

  # Prefer akatosh when available; local max-jobs stay auto so solo rebuilds stay fast.
  # min-free / max-free only delete unreachable store paths during a build.
  # They do not drop generations (nh clean does that).
  # 10 GiB floor: start collecting before a rebuild's temps hit ENOSPC.
  # 30 GiB ceiling: stop once there is a working margin (~13% of this disk)
  # instead of walking the whole store on every low-space build.
  nix = {
    settings = {
      min-free = 10 * 1024 * 1024 * 1024;
      max-free = 30 * 1024 * 1024 * 1024;
    };
    distributedBuilds = true;
    buildMachines = [
      {
        hostName = "akatosh";
        sshUser = "dano";
        system = "x86_64-linux";
        maxJobs = 8;
        speedFactor = 4;
        supportedFeatures = [ "nixos-test" "benchmark" "big-parallel" "kvm" ];
        mandatoryFeatures = [ ];
      }
    ];
  };

  system.stateVersion = "25.05";

  specialisation = {
    remote-desktop.configuration = {
      system.nixos.tags = [ "remote-desktop" ];
      my.services.remote-desktop.enable = true;
    };
  };
}
