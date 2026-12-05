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

  # Short human-facing descriptions (upstream ones are long trigger essays).
  descriptions = {
    anicraft = "Animate-like 2D vector animation studio.";
    cadcraft = "AutoCAD-style 2D CAD.";
    craft-anything = "Reverse-engineer and rebuild websites, apps, or games (ArtCraft).";
    deckcraft = "PowerPoint-like presentation decks.";
    designcraft = "InDesign-style page layout.";
    effectcraft = "Motion graphics, compositing and VFX.";
    figcraft = "Figma-like interface design and prototyping.";
    filmcraft = "Non-linear video editor.";
    gridcraft = "Excel-like spreadsheets.";
    lightcraft = "Lightroom-like photo development.";
    mailcraft = "Outlook-style email client.";
    materialcraft = "Node-based PBR material authoring.";
    pdfcraft = "PDF workbench.";
    photocraft = "Photoshop-like image editing.";
    solidcraft = "Parametric 3D CAD.";
    soundcraft = "Pro Tools-style audio workstation.";
    texturecraft = "3D texture painting.";
    vectorcraft = "Illustrator-like vector graphics.";
    wordcraft = "Word-like documents.";
  };

  # Copy the upstream skill, force user-invoked only, and shorten the description.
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
