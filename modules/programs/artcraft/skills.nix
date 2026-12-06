# Agent skills for ArtCraft crafting apps (no MCP server).
# Inspired by https://github.com/midasmatterhorn/artcraft-skills (MIT), but installed
# SKILL.md bodies are lean prefer + common-task CLI examples (upstream essays not shipped).
# Independent of `my.programs.artcraft.<app>.enable`: skills are plain docs, so
# they can be installed without the app (and vice versa). Requires agents.enable.

{ config
, lib
, pkgs
, ...
}:

let
  cfg = config.my.programs.artcraft.skills;

  # Directory name == skill name (matches artcraft-skills layout / app names).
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

  # One-line media / job hint used in the lean body.
  mediaHints = {
    anicraft = "2D vector animation";
    cadcraft = "AutoCAD-style 2D CAD";
    craft-anything = "reverse-engineering and rebuilding websites, apps, or games";
    deckcraft = "PowerPoint-like presentation decks (.deckcraft/.pptx)";
    designcraft = "InDesign-style page layout";
    effectcraft = "motion graphics, compositing and VFX";
    figcraft = "Figma-like interface design and prototyping";
    filmcraft = "non-linear video editing";
    gridcraft = "spreadsheets (.xlsx/.xls/.csv and related)";
    lightcraft = "Lightroom-like photo development";
    mailcraft = "Outlook-style email";
    materialcraft = "node-based PBR material authoring";
    pdfcraft = "PDF work (.pdf): read, edit, combine, split, forms, OCR, redact";
    photocraft = "Photoshop-like image editing";
    solidcraft = "parametric 3D CAD";
    soundcraft = "Pro Tools-style audio";
    texturecraft = "3D texture painting";
    vectorcraft = "Illustrator-like vector graphics";
    wordcraft = "Word-like documents (.docx/.doc/.odt and related)";
  };

  # Common-task CLI examples (keep short). Others get a generic *-cli discovery block.
  entryCommands = {
    pdfcraft = ''
      ```bash
      # Extract text / combine / split
      pdfcraft-cli text in.pdf
      pdfcraft-cli combine a.pdf b.pdf --out combined.pdf
      pdfcraft-cli split in.pdf --every 1 --out-dir parts/

      # Add text on page 1, then save (doc id from doc_open is usually 0 in a fresh run)
      pdfcraft-cli run --script steps.json
      # steps.json:
      # [{"tool":"doc_open","args":{"path":"in.pdf"}},
      #  {"tool":"page_add_text","args":{"doc":0,"page":1,"text":"Hello","at":[72,72],"size":14}},
      #  {"tool":"doc_save","args":{"doc":0,"path":"out.pdf"}}]

      # Image signature (Fill & Sign). Paths in tool JSON are literal — HOME/~ are not expanded.
      # [{"tool":"doc_open","args":{"path":"in.pdf"}},
      #  {"tool":"fill_sign_add","args":{"doc":0,"page":1,"type":"signature","path":"/path/to/signature.png","at":[72,400]}},
      #  {"tool":"doc_save","args":{"doc":0,"path":"signed.pdf","flatten_fill_sign":true}}]

      # Fill AcroForm fields
      # [{"tool":"doc_open","args":{"path":"form.pdf"}},
      #  {"tool":"form_fill","args":{"doc":0,"values":{"Name":"Ada","Date":"2026-12-06"}}},
      #  {"tool":"doc_save","args":{"doc":0,"path":"filled.pdf"}}]
      ```
    '';
    wordcraft = ''
      ```bash
      # Read / convert
      wordcraft-cli text in.docx
      wordcraft-cli convert in.docx out.pdf

      # New doc with text, save as docx
      wordcraft-cli run --cmd 'file.new={}' \
        --cmd 'text.insert={"text":"Hello from wordcraft"}' \
        --save out.docx

      # Edit an existing file and save docx + pdf (only the script save list supports multiple outputs;
      # a second --save flag is ignored — the CLI keeps the first only)
      wordcraft-cli run --script - <<'SCRIPT'
      {"file":"in.docx","commands":[{"command":"text.insert","params":{"text":"\nAppendix"}}],"save":["out.docx","out.pdf"]}
      SCRIPT
      ```
    '';
    gridcraft = ''
      ```bash
      # Inspect / convert
      gridcraft-cli info book.xlsx
      gridcraft-cli cat book.xlsx --range A1:D20
      gridcraft-cli convert book.xlsx out.csv

      # Set cells and save
      gridcraft-cli run --in book.xlsx \
        --cmd 'range.setValues={"range":"A1","values":[["Item","Qty"],["Widgets",3]]}' \
        --out out.xlsx

      # New workbook from scratch
      gridcraft-cli run --cmd 'file.new={}' \
        --cmd 'range.setValues={"range":"A1","values":[["Hello","World"]]}' \
        --out hello.xlsx
      ```
    '';
  };

  discoveryHint = name: cli:
    if name == "pdfcraft" then
      "`${cli} tools` / `${cli} --help`"
    else
      "`${cli} commands` / `${cli} --help` (pdfcraft uses `tools` instead of `commands`)";

  leanBody = name:
    let
      cli = if name == "craft-anything" then null else "${name}-cli";
      genericEntries =
        if cli != null then ''
          ```bash
          ${cli} --help
          ${cli} commands 2>/dev/null || ${cli} tools 2>/dev/null || true
          ```
        ''
        else ''
          Use the ArtCraft **craft-anything** app workflow; there is no dedicated `*-cli` on PATH for this skill.
        '';
      entries = entryCommands.${name} or genericEntries;
      more =
        if cli != null then discoveryHint name cli
        else "in-app help";
    in
    ''
      ---
      name: ${name}
      ---

      # ${name}

      Prefer **${name}**${lib.optionalString (cli != null) " / `${cli}`"} for ${mediaHints.${name}}.

      ## Entry commands
      ${entries}
      ## Progressive disclosure
      - Need schemas or the full command/tool list: run ${more} — do not paste large catalogs into context.
      - Deeper docs: only Read further material when a specific API detail is required; prefer CLI discovery first.
    '';

  # Lean model-invocable skill: prefer description + short body (no upstream essay).
  mkSkill = name:
    let
      bodyFile = pkgs.writeText "artcraft-${name}-SKILL.md" (leanBody name);
    in
    pkgs.runCommand "artcraft-skill-${name}"
      { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        mkdir -p $out
        cp ${bodyFile} $out/SKILL.md
        chmod u+w $out/SKILL.md
        python3 ${../set-skill-frontmatter.py} "$out/SKILL.md" ${lib.escapeShellArg descriptions.${name}}
      '';

  descriptionsMatch = lib.assertMsg
    (
      lib.sort lib.lessThan skillNames
      == lib.sort lib.lessThan (lib.attrNames descriptions)
      && lib.sort lib.lessThan skillNames
      == lib.sort lib.lessThan (lib.attrNames mediaHints)
    )
    "artcraft skills: skillNames, descriptions, and mediaHints must list the same skills";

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
