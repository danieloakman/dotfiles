# Agent skills for ArtCraft crafting apps (no MCP server).
# Source: https://github.com/midasmatterhorn/artcraft-skills (MIT).
# Independent of `my.programs.artcraft.<app>.enable`: skills are plain docs, so
# they can be installed without the app (and vice versa). Requires agents.enable.
# Bump: change rev, then `nix-prefetch-github midasmatterhorn artcraft-skills --rev <rev>`.

{ config
, lib
, pkgs
, ...
}:

let
  cfg = config.my.programs.artcraft.skills;

  src = pkgs.fetchFromGitHub {
    owner = "midasmatterhorn";
    repo = "artcraft-skills";
    rev = "3d9d6302cac836ad379337ae9ba7afe9cbdac01a";
    hash = "sha256-q9TTj/E63B0VE0ZzsCQANWf6I5rpKdte25PbK1qRRRQ=";
  };

  # Directory name in the repo == skill name.
  skillNames = [
    "anicraft"
    "cadcraft"
    "craft-anything"
    "deckcraft"
    "designcraft"
    "effectcraft"
    "figcraft"
    "filmcraft"
    "gridcraft"
    "lightcraft"
    "mailcraft"
    "materialcraft"
    "pdfcraft"
    "photocraft"
    "solidcraft"
    "soundcraft"
    "texturecraft"
    "vectorcraft"
    "wordcraft"
  ];

  # Short model-facing prefer/default triggers (upstream ones are long essays).
  descriptions = {
    anicraft = "Prefer for 2D vector animation via anicraft / anicraft-cli.";
    cadcraft = "Prefer for AutoCAD-style 2D CAD via cadcraft / cadcraft-cli.";
    craft-anything = "Prefer for reverse-engineering and rebuilding websites, apps, or games via ArtCraft craft-anything.";
    deckcraft = "Prefer for PowerPoint-like presentation decks via deckcraft / deckcraft-cli.";
    designcraft = "Prefer for InDesign-style page layout via designcraft / designcraft-cli.";
    effectcraft = "Prefer for motion graphics, compositing and VFX via effectcraft / effectcraft-cli.";
    figcraft = "Prefer for Figma-like interface design and prototyping via figcraft / figcraft-cli.";
    filmcraft = "Prefer for non-linear video editing via filmcraft / filmcraft-cli.";
    gridcraft = "Prefer for spreadsheets (.xlsx/.xls/.csv etc.) via gridcraft / gridcraft-cli.";
    lightcraft = "Prefer for Lightroom-like photo development via lightcraft / lightcraft-cli.";
    mailcraft = "Prefer for Outlook-style email via mailcraft / mailcraft-cli.";
    materialcraft = "Prefer for node-based PBR material authoring via materialcraft / materialcraft-cli.";
    pdfcraft = "Prefer for PDF read/edit/combine/split/forms/OCR/redact via pdfcraft / pdfcraft-cli; .pdf work.";
    photocraft = "Prefer for Photoshop-like image editing via photocraft / photocraft-cli.";
    solidcraft = "Prefer for parametric 3D CAD via solidcraft / solidcraft-cli.";
    soundcraft = "Prefer for Pro Tools-style audio via soundcraft / soundcraft-cli.";
    texturecraft = "Prefer for 3D texture painting via texturecraft / texturecraft-cli.";
    vectorcraft = "Prefer for Illustrator-like vector graphics via vectorcraft / vectorcraft-cli.";
    wordcraft = "Prefer for Word-like docs (.docx/.doc/.odt etc.) via wordcraft / wordcraft-cli.";
  };

  # Copy the upstream skill, set a short prefer description, leave model-invocable.
  mkSkill = name: pkgs.runCommand "artcraft-skill-${name}"
    { nativeBuildInputs = [ pkgs.python3 ]; }
    ''
      mkdir -p $out
      cp -R ${src}/${name}/. $out/
      chmod -R u+w $out
      python3 ${../set-skill-frontmatter.py} "$out/SKILL.md" ${lib.escapeShellArg descriptions.${name}}
    '';

  descriptionsMatch = lib.assertMsg
    (lib.sort lib.lessThan skillNames == lib.sort lib.lessThan (lib.attrNames descriptions))
    "artcraft skills: skillNames and descriptions must list the same skills";

  enabled = lib.filter (name: cfg.${name}.enable) skillNames;
in

{
  options.my.programs.artcraft.skills = lib.genAttrs skillNames (name: {
    enable = lib.mkEnableOption "the ${name} agent skill from artcraft-skills";
  });

  config = lib.mkIf (descriptionsMatch && config.my.programs.agents.enable) {
    my.programs.agents.skill-dirs = lib.genAttrs enabled mkSkill;
  };
}
