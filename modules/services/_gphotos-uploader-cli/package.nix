{ lib, buildGoModule, fetchFromGitHub }:
buildGoModule (finalAttrs: {
  pname = "gphotos-uploader-cli";
  version = "6.0.0";

  src = fetchFromGitHub {
    owner = "gphotosuploader";
    repo = "gphotos-uploader-cli";
    rev = "v${finalAttrs.version}";
    hash = "sha256-7JeJN5Szy7jdEM7I/f78ANrhrgbJXFGuzVRr27TjSW8=";
  };

  vendorHash = "sha256-bt7031KMTEDmkV4Kabo1G7kvXieoKVMeQbwP5COZACo=";

  ldflags = [
    "-s"
    "-w"
    "-X github.com/gphotosuploader/gphotos-uploader-cli/version.versionString=${finalAttrs.version}"
  ];

  # Tests need network / keyrings.
  doCheck = false;

  meta = {
    description = "Upload pictures and videos to Google Photos from the command line";
    homepage = "https://github.com/gphotosuploader/gphotos-uploader-cli";
    license = lib.licenses.mit;
    mainProgram = "gphotos-uploader-cli";
  };
})
