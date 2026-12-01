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

  enabled = lib.filter (name: cfg.${name}.enable) skillNames;
in

{
  options.my.programs.artcraft.skills = lib.genAttrs skillNames (name: {
    enable = lib.mkEnableOption "the ${name} agent skill from artcraft-skills";
  });

  config = lib.mkIf config.my.programs.agents.enable {
    my.programs.agents.skill-dirs = lib.genAttrs enabled (name: "${src}/${name}");
  };
}
