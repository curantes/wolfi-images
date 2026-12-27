{
  description = "wolfi-images: dev shell and checks";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # What the checks run, in the dev shell too.
      linters = pkgs: [
        pkgs.actionlint
        pkgs.renovate
        pkgs.shellcheck
        pkgs.zizmor
      ];
    in
    {
      # The tools the scripts and workflows use; docker comes from the
      # host. CI pins its own versions. No shellHook: direnv would run it
      # on the host.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = linters pkgs ++ [
            pkgs.apko
            pkgs.cosign
            pkgs.grype
            pkgs.jq
            pkgs.kyverno
            pkgs.regctl
            pkgs.syft
            (pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
          ];
        };
      });

      checks = forAllSystems (pkgs: {
        lint = pkgs.runCommand "lint" { nativeBuildInputs = linters pkgs ++ [ pkgs.python3 ]; } ''
          cp -r ${self} src
          chmod -R u+w src
          cd src
          # actionlint reads its config and checks local actions and
          # reusable workflows only where it finds a .git.
          mkdir .git
          actionlint
          # Leaves out the audits that ask GitHub: no network.
          zizmor --offline --no-progress --strict-collection .github/workflows .github/actions
          # Doesn't check that the presets in `extends` exist: no network.
          HOME=$TMPDIR renovate-config-validator --strict --no-global .github/renovate.json5
          find policy scripts tests -type f -name '*.sh' -exec shellcheck -s bash -x -P SCRIPTDIR {} +
          PYTHONPYCACHEPREFIX=$TMPDIR python3 -m py_compile scripts/*.py
          touch $out
        '';
      });
    };
}
