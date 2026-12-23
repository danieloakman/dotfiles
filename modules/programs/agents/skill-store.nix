# Skill store: every declared skill (skill-dirs / skills / store / skill-defs) is
# resolvable by name through the `agent-skills` CLI, but only `global-skills`
# are linked into ~/.claude/skills (see default.nix).
{ pkgs, lib, config, env, bun2nix ? null, ... }:
let
  cfg = config.my.programs.agents;

  # skill-dirs: a dir with SKILL.md is one skill; otherwise each subdir is one.
  dirEntries = lib.concatMapAttrs
    (name: dir:
      if builtins.pathExists "${dir}/SKILL.md" then
        { ${name} = dir; }
      else
        lib.mapAttrs (skillName: _: "${dir}/${skillName}")
          (lib.filterAttrs (_: type: type == "directory") (builtins.readDir dir)))
    cfg.skill-dirs;

  # skills: SKILL.md contents (string) or a SKILL.md file path.
  # Nested store-path *strings* (fetch + "/…/SKILL.md") fail lib.isStorePath
  # (only top-level /nix/store/<hash>-name matches). Without this, writeTextDir
  # treats the path string as the markdown body → no YAML frontmatter.
  fileEntries = lib.mapAttrs
    (name: v:
      let
        asFilePath =
          (builtins.isPath v || lib.isStorePath v)
          || (builtins.isString v
          && lib.hasPrefix builtins.storeDir v
          && builtins.pathExists v
          && !builtins.pathExists "${v}/.");
      in
      if asFilePath then
        pkgs.runCommand "skill-${name}" { } ''
          mkdir -p $out
          cp ${v} $out/SKILL.md
        ''
      else
        pkgs.writeTextDir "SKILL.md" v)
    cfg.skills;

  yamlScalar = builtins.toJSON; # JSON scalars/lists are valid YAML

  mkDef = name: def:
    let
      fm = [
        "name: ${yamlScalar name}"
        "description: ${yamlScalar def.description}"
      ]
      ++ lib.optional (def.previous-names != [ ]) "previous-names: ${yamlScalar def.previous-names}"
      ++ lib.mapAttrsToList (k: v: "${k}: ${yamlScalar v}") def.frontmatter;
    in
    pkgs.writeTextDir "SKILL.md" ''
      ---
      ${lib.concatStringsSep "\n" fm}
      ---

      ${def.body}
    '';

  defEntries = lib.mapAttrs mkDef cfg.skill-defs;

  # store.<name>: src (path or fetched tree) + optional metadata overlays.
  mkStore = name: ent:
    if ent.description == null then
      ent.src
    else
      pkgs.runCommand "skill-${name}" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        cp -r --no-preserve=mode ${ent.src} $out
        python3 ${../set-skill-frontmatter.py} $out/SKILL.md ${lib.escapeShellArg ent.description}
      '';

  storeEntries = lib.mapAttrs mkStore cfg.store;

  registry = dirEntries // fileEntries // defEntries // storeEntries;

  previousNames = lib.zipAttrsWith (_: lib.concatLists) [
    (lib.mapAttrs (_: d: d.previous-names) cfg.skill-defs)
    (lib.mapAttrs (_: e: e.previous-names) cfg.store)
    cfg.skill-previous-names
  ];

  manifest = pkgs.writeText "agent-skills-manifest.json" (builtins.toJSON {
    globalSkills = cfg.global-skills;
    skills = lib.mapAttrs
      (name: path: {
        path = "${path}";
        previous-names = previousNames.${name} or [ ];
      })
      registry;
  });

  # CLI source lives in bun-scripts, which is linux-only: Darwin gets no
  # `agent-skills` CLI (store + global links still work). The raw binary is
  # kept off PATH (libexec); only this manifest-wrapped one is exposed.
  bunScripts =
    if env.platform == "linux" && bun2nix != null then
      pkgs.callPackage ../bun-scripts.linux/_package.nix { inherit bun2nix; }
    else
      null;

  agentSkills =
    if bunScripts == null then
      null
    else
      pkgs.runCommand "agent-skills" { nativeBuildInputs = [ pkgs.makeWrapper ]; } ''
        makeWrapper ${bunScripts}/libexec/agent-skills $out/bin/agent-skills \
          --set-default AGENT_SKILLS_MANIFEST ${manifest} \
          --prefix PATH : ${lib.makeBinPath [ pkgs.git ]}
      '';

  sourceNames = lib.concatMap lib.attrNames [ dirEntries fileEntries defEntries storeEntries ];
  allPrevious = lib.concatMap lib.unique (lib.attrValues previousNames);
  dupsOf = xs: lib.unique (lib.filter (x: lib.count (y: y == x) xs > 1) xs);
  hasDups = xs: dupsOf xs != [ ];

  botInstalls = lib.filterAttrs (_: l: l != [ ])
    (lib.mapAttrs (_: lib.filter (n: registry ? ${n})) cfg.bot-skills);
in
{
  options.my.programs.agents = {
    global-skills = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "retro" "grilling" "writing-for-agents" "handoff" "agent-skills" ];
      description = ''
        Skills linked into ~/.claude/skills for every agent. All other declared
        skills stay in the store and are installed per project / bot with
        `agent-skills install`.
      '';
    };

    store = lib.mkOption {
      default = { };
      description = ''
        Store-only skills with metadata overlays (attr name = skill name). `src`
        may be a local path or a fetched tree (fetchFromGitHub etc.). DMI comes
        from the SKILL.md frontmatter (install default; `--dmi` / `--no-dmi`
        override for copies). The older `skill-dirs` / `skills` options
        are equally valid store inputs; this form adds optional overrides.
      '';
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          src = lib.mkOption {
            type = lib.types.path;
            description = "Skill dir containing SKILL.md.";
          };
          description = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Override SKILL.md `description`; null keeps the one in src.";
          };
          previous-names = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Old names; merged with SKILL.md frontmatter `previous-names`.";
          };
        };
      });
    };

    skill-defs = lib.mkOption {
      default = { };
      description = ''
        Inline skill declarations (attr name = skill name). Rendered to
        SKILL.md. `frontmatter.disable-model-invocation` is the install default
        (`agent-skills install --dmi` / `--no-dmi` override it for copies).
      '';
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          description = lib.mkOption { type = lib.types.str; };
          frontmatter = lib.mkOption {
            type = lib.types.attrsOf (lib.types.oneOf [ lib.types.str lib.types.bool lib.types.int (lib.types.listOf lib.types.str) ]);
            default = { };
            description = "Extra frontmatter keys (not name/description/previous-names).";
          };
          previous-names = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Old names of this skill; also written to SKILL.md frontmatter.";
          };
          body = lib.mkOption { type = lib.types.lines; };
        };
      });
    };

    skill-previous-names = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      description = ''
        Rename aliases for skills not declared via `skill-defs` (name -> old
        names). Fed to the agent-skills manifest. RENAMING A SKILL: keep the old
        name here (and in SKILL.md `previous-names:` frontmatter if you own the
        file) forever-ish, otherwise `agent-skills update/diff` can no longer
        match existing installs to the renamed store skill and they are left
        stale. Never reuse an old name for a different skill.
      '';
    };

    skill-registry = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      readOnly = true;
      default = registry;
      description = "All declared skills: name -> skill dir (the agent-skills store).";
    };

    bot-skills = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = {
        pax = [ "orca-cli" "orchestration" "orca-computer-use" "pass" ];
      };
      description = ''
        Orca bot (dir name under ~/.orca/bots) -> skills copied into
        `<bot>/skills` on HM activation when missing. Existing copies are never
        overwritten (use `agent-skills update -o`). Bots that do not exist on
        the host and skills not in the store are skipped.
      '';
    };

    agent-skills-package = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      readOnly = true;
      default = agentSkills;
      description = "The `agent-skills` CLI (bun-scripts) wrapped with the store manifest; null on Darwin (bun-scripts is linux-only, so no CLI there).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (n: registry ? ${n}) cfg.global-skills;
        message = "my.programs.agents.global-skills: not in the skill store: ${lib.concatStringsSep ", " (lib.filter (n: !(registry ? ${n})) cfg.global-skills)}";
      }
      {
        assertion = !(hasDups sourceNames);
        message = "my.programs.agents: skill names declared in more than one of skill-dirs / skills / skill-defs / store: ${lib.concatStringsSep ", " (dupsOf sourceNames)}";
      }
      {
        assertion = lib.all (n: registry ? ${n}) (lib.attrNames cfg.skill-previous-names);
        message = "my.programs.agents.skill-previous-names: keys not in the skill store: ${lib.concatStringsSep ", " (lib.filter (n: !(registry ? ${n})) (lib.attrNames cfg.skill-previous-names))}";
      }
      {
        assertion = !(hasDups allPrevious);
        message = "my.programs.agents: previous-names must be unique across skills; duplicated: ${lib.concatStringsSep ", " (dupsOf allPrevious)}";
      }
      {
        assertion = lib.all (n: registry ? ${n}) (lib.concatLists (lib.attrValues cfg.bot-skills));
        message = "my.programs.agents.bot-skills: skills not in the skill store.";
      }
      {
        assertion = lib.all (old: !(registry ? ${old})) (lib.concatLists (lib.attrValues previousNames));
        message = "my.programs.agents: a previous-name collides with a current store skill name.";
      }
    ];

    home-manager.users.${env.user} = { lib, ... }: {
      home.packages = lib.optional (agentSkills != null) agentSkills;

      # Stable per-skill paths for `agent-skills install -g` links: they survive
      # store GC and follow each switch (path is hardcoded in agent-skills.ts).
      home.file = lib.mapAttrs'
        (name: path: lib.nameValuePair ".local/share/agent-skills/store/${name}" { source = path; })
        registry
      # The sandbox binds ~/.agents/skills, so it must exist before any -g install.
      // { ".agents/skills/.keep".text = ""; };

      home.activation.agentSkillsBots = lib.mkIf (agentSkills != null && botInstalls != { }) (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        bots="$HOME/.orca/bots"
        ${lib.concatStrings (lib.mapAttrsToList (bot: names: ''
            if [ -d "$bots/${bot}" ]; then
              for n in ${lib.escapeShellArgs names}; do
                $DRY_RUN_CMD ${agentSkills}/bin/agent-skills install --missing "$n" -o "$bots/${bot}/skills"
              done
            fi
          '') botInstalls)}
      '');
    };
  };
}

