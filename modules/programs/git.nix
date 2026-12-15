# Baseline (always on).
{ env, pkgs, lib, ... }:
let
  gh = lib.getExe pkgs.gh;

  # Same script as the reusable PR check (.github/actions/no-ai-attribution).
  hookSrc = ../../.github/actions/no-ai-attribution/ai-attribution.sh;

  # Client hooks git looks up in core.hooksPath. fsmonitor-watchman is omitted:
  # installing a stub makes git treat the watchman protocol as broken.
  hookNames = [
    "applypatch-msg"
    "pre-applypatch"
    "post-applypatch"
    "pre-commit"
    "pre-merge-commit"
    "prepare-commit-msg"
    "commit-msg"
    "post-commit"
    "pre-rebase"
    "post-checkout"
    "post-merge"
    "pre-push"
    "post-rewrite"
    "pre-auto-gc"
    "post-index-change"
    "sendemail-validate"
    "push-to-checkout"
    "reference-transaction"
  ];

  checkedHook = pkgs.runCommand "git-ai-attribution-hook"
    {
      nativeBuildInputs = [ pkgs.shellcheck ];
    } ''
    set -euo pipefail
    shellcheck ${hookSrc}
    install -m 0555 ${hookSrc} "$out"
  '';

  hookTools = lib.makeBinPath [
    pkgs.bash
    pkgs.coreutils
    pkgs.gawk
    pkgs.git
  ];

  # Real files, not symlinks: dirname "$0" is this directory, which the
  # script uses to avoid chaining back into itself.
  wrapper = name: pkgs.writeShellScript "git-hook-${name}" ''
    set -euo pipefail
    export GIT_HOOK_NAME=${lib.escapeShellArg name}
    export PATH=${lib.escapeShellArg hookTools}''${PATH:+:$PATH}
    hooks_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
    export GIT_GLOBAL_HOOKS_DIR=$hooks_dir
    exec ${pkgs.bash}/bin/bash ${checkedHook} "$@"
  '';

  globalHooks = pkgs.runCommand "git-global-hooks" { } (
    ''
      set -euo pipefail
      mkdir -p "$out"
    ''
    + lib.concatMapStrings
      (name: ''
        cp ${wrapper name} "$out/${name}"
        chmod 0555 "$out/${name}"
      '')
      hookNames
  );
in
{
  home-manager.users.${env.user} = {
    home.file = {
      ".gitconfig".text = ''
        [user]
          name = Daniel (Oakman) Brown
          email = 42539848+danieloakman@users.noreply.github.com
          signingkey = 8FB975523F3FEB6113801C04368C0A3C6913D768
        [credential]
          helper = cache --timeout 604800
        [includeIf "gitdir/i:~/repos/fsai/"]
          path = ~/.gitconfig-fsai
        [commit]
          gpgsign = true
        [init]
          defaultBranch = main
        # Global hooks disable .git/hooks. commit-msg strips AI attribution,
        # then every hook execs the repo hook in git-common-dir/hooks (where
        # husky and lefthook shims live) or .husky. A local core.hooksPath
        # still overrides this; CI covers those commits.
        [core]
          hooksPath = ${globalHooks}
        [gpg]
          program = gpg
        [pull]
          ff = true
        [http]
          postBuffer = 524288000
        [gpg "ssh"]
          allowedSignersFile = ~/.config/git/allowed_signers
        [credential "https://github.com"]
          helper = 
          helper = !${gh} auth git-credential
        [credential "https://gist.github.com"]
          helper = 
          helper = !${gh} auth git-credential
        [credential "https://future-secure-ai.ghe.com"]
          helper =
          helper = !${gh} auth git-credential
      '';

      # TODO: move signing key to the main .gitconfig file and just sign everything using the ssh key, not gpg.
      # Also the signing key should just be id_rsa regardless of what machine its on.
      ".gitconfig-fsai".text = ''
        [user]
          # Leaving out the (Oakman) part annoyingly because the new enterprise git server doesn't allow me to edit my name and put it in.
          name = Daniel Brown
          email = daniel.brown@futuresecure.ai
          signingkey = ${if env.platform == "darwin" then "~/.ssh/id_rsa.pub" else "~/.ssh/fsai.pub"}
        [gpg]
          format = ssh
      '';

      ".config/git/allowed_signers".text = ''
        ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCivErxg4ddykeH3M+hk1hK4ZQX4j5kZCuwBP5ZXsb83uybIApwVOnR/+PEwn+0T2HIUXqSTCZH43TCtvKZFJOLeMFUD7ZeCOspFGUtcm7/b9/dHuwrlbFvI6PZt+mrl713YwMrVWy/7QKcjeOHZIWg4DwMM1/XfYy7sArVFV7L+sHa9GRU7dwrzjD8Q8568OhbjE8xv1mmCcGSMZxUxGkTfh4QoCTGrHgdcXuKsx6qxG+Mt17QdSLgGvNv4cAesLCp/t+1k1eeEFPhplqLdZFgYvAdtOeT/anCmLyKRVBkbuF2agdX7QkxCxqHLzaiI76ipjNmdd2cIIodJIl7+cW32AbH01BUJKsApnDemh/9Hd1UFO0JpFMDYu8f0lGdZWO1ubIjrAqgLomXM9yv0ZPAGfTs/fiAYiuTObsnuSs19w0G8sixm5v60MRxe/xIIGXw+TW/SbFJYds5ITJy67Q6mgfNPeyqnAE1AoSNp0chKFEcm/9GuCiC0w7NeIFxlti3SBrwOyAS6QDLXGkRNFMK3dbcawY+E1oLwM7gQPBDmTPuL07bcYZ/oAE+VXKp/HtxPw/Ec0WrU/JFvg7XvIPp1kT5XeBZPfD+jRLtMTs1R7CC3cguhYtO5QwV7veVMcj6qoTgkQw+JAOLkRjWH+QfvpuP66lLTiMlhd4fKycvFQ== daniel.oakman@auxilis.com.au
        ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILEBLbSD9MCQWRVslpMNVI57u2K03AEp1Qvk9UTqo3jv doakman94@gmail.com
        ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIINo8NImIdDm7NxYhJLfp3pYNYmUNEUMqZIi3nIeMUir d.oakman@frogco.live
        ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQC0/Va1s0As1075FsaHO32KXQNNTsFWguqY/e7BXMDskGfHlKDih7hQW7mMkbIF5UfmL6M7ORHUQ5fzxLpok3mCZ5k8qticZbYNDyckAGlll7MN+n0HGR639L/q97nS6SkLejUAt+st0/8kU4WRbistfcbCtioVFNHT1XBr2khI7U3iBex/azd4uex0ws8BhjlgtouvK8D30dPPSmPuOfGwoVnDCo85shweQnudePg0YH2RxR/JZvYrqvc2IWRJXEv0W/yTmOHN6dLM3hRhhqvoIww5ZqP/33qh2MBqL++75HtTf0lCXED1C9hG0dAUYZDjwCOFH7Mr84682dCmP1yO4ypTGOZQ6TGG2NTAOimpBjA5SSQKRrN3jBCA1sCoTbSv70uZP9G79XSgZ6vIPcsBhM3zZ97Y3x8LKYbf0UgE0LPJPWn18tbSKto4BGuI0ltAQLG2IUQbKab9OTztXbKeqb1ZLp22j8hO4XKiLrRsI7H+6HwxBtHj9eXa+7BGHGCOS5aZ1qkeQDFMv+Lcim9q7tlgbchV/9XbkXrTs6h5pCQ723AV12eQEhvlNoatd/uvnWpvy6eDr5hnyT3uftKT11z+Um3fztjXkVn5pHu/GLvXD8D22MrQRM0AigD+uYSezQunyG4MjGhJ+xbFS2lF/KHVKH0gOATVGOlv6BZXbQ== daniel.brown@MY797HJWD7
        ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICsv+O1aOf/u9dD9bJ2piZDKxWKfI/hnZK58h57f7tTo daniel.brown@futuresecure.ai
      '';
    };
  };
}
