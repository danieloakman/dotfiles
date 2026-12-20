# Dotfiles

My NixOS & Nix-darwin configuration files and dotfiles.

Shell aliases, functions, and session env live in home-manager modules under `modules/programs/` (especially `shell.nix` and `zsh.nix`). Assets and a few plain files (e.g. SSH config) live under `files/`.

## Directory structure

Single unified flake for NixOS and nix-darwin (no separate `linux/` or `darwin/` trees):

- `flake.nix` — flake entry point; `nixosConfigurations` and `darwinConfigurations` live here.
- `hosts/` — per-machine host modules (`akatosh`, `azura`, `mara`, `boethiah`, …).
- `modules/` — shared Nix modules, auto-imported recursively via `import-tree` (no import lists; just add a file). Platform-specific files or dirs use `.linux` or `.darwin` in the name (the other platform skips them).
- `files/` — assets and plain files managed via home-manager (e.g. `files/home/.ssh/config`, wallpapers under `files/assets/`).
- `secrets/` — sops-encrypted secrets.

## Building

We need to rebuild the OS as a flake with:
```bash
sudo nixos-rebuild switch --flake ./#HOST_NAME
# Or, from this repo (preferred):
just switch
# nh needs an explicit flake path when not using just:
nh os switch .      # Linux
nh darwin switch .  # macOS
```

To deploy another NixOS host over SSH from this machine (for example Azura from Mara):

```bash
just boot-remote azura    # set the boot default; takes effect on next reboot
just switch-remote azura  # switch now
# optional SSH target override:
just boot-remote azura dano@azura
```

The host must exist in this flake's `nixosConfigurations`. The default target is `dano@<host>.dinosaur-crocodile.ts.net`. These pass `nh --use-substitutes` so the target downloads missing store paths from binary caches instead of copying the whole closure over SSH. `nh darwin` has `--build-host` but no `--target-host`, so remote activation of nix-darwin hosts is not supported here.

## Installer ISO

One live USB for every Linux host. The host (`akatosh`, `azura`, or `mara`) is chosen in the install command. The image has flakes, `git`, `neovim`, your SSH keys (console user `nixos`, or SSH as `root` / `nixos`), and a snapshot of this repo at `/etc/dotfiles`. Rebuild the ISO after you change the repo. `just iso` also copies your age key onto a partition labeled `NIXOSDATA`. The live system mounts that partition at `/nixosdata` and prints the next steps when the console shell starts.

1. On a machine that already has Nix, build the image and write it to a USB stick. The script lists disks and asks you to type the device name before it overwrites anything:

```bash
just iso
```

To build without writing, use `nix build .#iso`. The file is `result/iso/*.iso`.

2. Boot the target machine from that stick. The console logs in as `nixos` and prints what to do next.

3. Partition the target disk and mount its root at `/mnt` (EFI at `/mnt/boot` when the host uses it). The layout and UUIDs have to match `hosts/<name>.nix`. Reinstalling an existing machine means mounting the disks already described there.

4. Install the host. This copies the age key from `/nixosdata` and runs `nixos-install`:

```bash
install-host akatosh
# or: install-host azura / install-host mara
```

5. Reboot and remove the USB stick.

## Development or making changes

- When updating pins, i.e. `.tack/pins.lock.json` (`just update`; inputs live in `.tack/pins.toml`, there is no `flake.lock`), always make a new branch for those changes.
- Small changes can be made directly to the `main` branch.
- Otherwise large features should have a new branch.
- Modules live in `./modules`. Files named `*.linux.nix` or `*.darwin.nix` are only imported on that platform; other modules are shared. Files matching `*/_*.nix` and `flake.nix` are skipped.
- Optional modules: `options.my…` → `cfg = config.my…` → `config = lib.mkIf cfg.enable { … }`.
- Always-on / baseline files (no `my.*` options) start with `# Baseline (always on).`
- Profiles (`my.profiles.*`) and other aggregators set child `enable`s with `lib.mkDefault` so a host can override with a plain `enable = false`. Hyprland may bundle companions the same way.

## Secrets

#### See https://www.youtube.com/watch?v=G5f6GC7SnhU for more info if needed.
Secrets file is located at *./secrets/secrets.yaml* and is encrypted.
Also need to have your age secret key present in `~/.config/sops/age/keys.txt`
- To edit: `sops secrets/secrets.yaml` OR `just edit-secrets`. This should open nano with the unencrypted file, which you can make changes to. Save and exit, then commit the file.
- Access to secrets in builds is done like:
```nix
text = ''
  echo ${config.sops.secrets.mySecret.path}
  # or
  echo ${config.sops.secrets."path/to/secret".path}
'';
```


## Notes

* Note the *#HOST_NAME*, this references a key in `nixosConfigurations` or `darwinConfigurations` in `flake.nix` (e.g. `./#akatosh`, `./#boethiah`).
* You can run `man home-configuration.nix` to get a list of useful home-manager settings and configurations.
* When making new nix files, **make sure to commit them first**, otherwise nix will not be able to find them.
* */boot/kernels* may occasionally fill up with unused linux kernels and need to be manually cleaned up, i.e. `sudo rm /boot/kernels/*6.6.33*`
* Nix caches build results, so if no files have changed, running a build again will produce the same output or error. Keep this in mind when trying to fix an error like the */boot* disk space issue.
* Make sure a new derivation is actually made to the boot list. Doing `nh os boot` from within a devenv shell or other container will not make a new derivation.
* `my.services.orca-status-feed.enable` (Mara) publishes a read-only JSON status feed of Orca bots at `https://mara.dinosaur-crocodile.ts.net/orca-status.json` (tailnet only, via `tailscale serve`, never Funnel) for a phone widget; shape: `{"updated", "bots": [{"id", "name", "status", "detail", "link"}]}`.
