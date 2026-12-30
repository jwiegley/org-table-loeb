{
  description = "Löb-based lazy evaluation engine for Org table formulas";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";

    # Org mode source tree -- needed for org-test.el when running the test suite.
    # If savannah is slow, you can switch to a GitHub mirror:
    #   url = "github:emacs-straight/org-mode";
    org-mode = {
      url = "git+https://git.savannah.gnu.org/git/emacs/org-mode.git?ref=main";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, flake-utils, org-mode }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        emacs = pkgs.emacs;

        # Emacs with extra packages for linting and coverage
        emacsCI = (pkgs.emacsPackagesFor emacs).emacsWithPackages (epkgs: [
          epkgs.package-lint
          epkgs.relint
          epkgs.undercover
        ]);

        orgTest = "${org-mode}/testing";

        # Build org-loaddefs.el so that (require 'org) can autoload
        # org-element and other modules that org-mode needs at runtime.
        orgLisp = pkgs.runCommand "org-lisp-with-loaddefs" {
          nativeBuildInputs = [ emacs ];
        } ''
          cp -r ${org-mode}/lisp $out
          chmod -R u+w $out
          emacs -Q --batch \
            --eval "(loaddefs-generate \"$out\" \"$out/org-loaddefs.el\")"
        '';

        # Filter out build artifacts and development files from source
        src = pkgs.lib.cleanSourceWith {
          src = self;
          filter = path: type:
            let baseName = builtins.baseNameOf path;
            in !(pkgs.lib.hasSuffix ".elc" baseName)
               && baseName != ".taskmaster"
               && baseName != ".claude"
               && baseName != "edit_calc.py"
               && baseName != "org-table-issues.txt"
               && baseName != "CLAUDE.md";
        };

        # Helper: run an Emacs batch command as a nix check derivation
        mkEmacsCheck = name: script: pkgs.runCommand "check-${name}" {
          nativeBuildInputs = [ emacsCI ];
        } (script + "\ntouch $out\n");

      in {
        # -- Default package: byte-compiled .el + .elc --
        packages.default = pkgs.stdenv.mkDerivation {
          pname = "org-table-loeb";
          version = "0.1.0";
          inherit src;
          nativeBuildInputs = [ emacs ];
          buildPhase = ''
            emacs -Q --batch \
              --eval '(setq byte-compile-error-on-warn t)' \
              -L . -L ${orgLisp} \
              -f batch-byte-compile org-table-loeb.el
          '';
          installPhase = ''
            mkdir -p $out/share/emacs/site-lisp
            cp org-table-loeb.el org-table-loeb.elc $out/share/emacs/site-lisp/
          '';
        };

        # -- Checks (all run by `nix flake check`) --
        checks = {

          # Byte-compile with every warning promoted to an error
          byte-compile = mkEmacsCheck "byte-compile" ''
            cp ${src}/org-table-loeb.el .
            emacs -Q --batch \
              --eval '(setq byte-compile-error-on-warn t)' \
              -L . -L ${orgLisp} \
              -f batch-byte-compile org-table-loeb.el
          '';

          # Documentation style (checkdoc)
          checkdoc = mkEmacsCheck "checkdoc" ''
            emacs -Q --batch \
              -L ${orgLisp} \
              --eval '
            (progn
              (require (quote checkdoc))
              (with-current-buffer (find-file-noselect "${src}/org-table-loeb.el")
                (let ((checkdoc-autofix-flag (quote never))
                      (checkdoc-diagnostic-buffer "*checkdoc*"))
                  (checkdoc-current-buffer t)
                  (with-current-buffer (get-buffer-create "*checkdoc*")
                    (goto-char (point-min))
                    ;; Skip header lines (*** file: ...) and blank lines
                    (while (and (not (eobp))
                                (looking-at "^\\(\\*\\*\\*\\|[[:space:]]*$\\)"))
                      (forward-line 1))
                    (unless (eobp)
                      (princ (buffer-string) (function external-debugging-output))
                      (kill-emacs 1))))))'
          '';

          # Indentation / formatting consistency
          indent = mkEmacsCheck "indent" ''
            for f in ${src}/org-table-loeb.el ${src}/test-org-table-loeb.el ${src}/test-org-table-loeb-parity.el; do
              emacs -Q --batch \
                --eval "
            (progn
              (require 'cl-lib)
              (with-temp-buffer
                (insert-file-contents \"$f\")
                (let ((before (buffer-string)))
                  (emacs-lisp-mode)
                  (setq indent-tabs-mode nil)
                  (indent-region (point-min) (point-max))
                  (unless (string= before (buffer-string))
                    (message \"Non-standard indentation in %s\" \"$f\")
                    (kill-emacs 1)))))"
            done
          '';

          # Regexp lint (relint)
          relint = mkEmacsCheck "relint" ''
            emacs -Q --batch \
              -L ${src} -L ${orgLisp} \
              -f package-initialize \
              --eval '(require (quote relint))' \
              -f relint-batch \
              ${src}/org-table-loeb.el
          '';

          # Full ERT test suite
          tests = mkEmacsCheck "tests" ''
            emacs -Q --batch \
              -L ${src} -L ${orgLisp} -L ${orgTest} \
              -l org-table-loeb \
              -l org-test \
              -l ${src}/test-org-table-loeb.el \
              -f ert-run-tests-batch-and-exit
          '';

          # Parity with the classic engine, including remote references
          # across files and constants.el
          parity = mkEmacsCheck "parity" ''
            export HOME=$TMPDIR
            emacs -Q --batch \
              -L ${src} -L ${orgLisp} -L ${orgTest} \
              -l org-table-loeb \
              -l org-test \
              -l ${src}/test-org-table-loeb-parity.el \
              --eval '(ert-run-tests-batch-and-exit "test-org-table-loeb-parity/")'
          '';

          # Fuzz / property-based tests
          fuzz = mkEmacsCheck "fuzz" ''
            emacs -Q --batch \
              -L ${src} -L ${orgLisp} -L ${orgTest} \
              -l org-table-loeb \
              -l org-test \
              -l ${src}/test-org-table-loeb-fuzz.el \
              -f ert-run-tests-batch-and-exit
          '';

          # Ensure the package builds cleanly (same as packages.default)
          build = self.packages.${system}.default;
        };

        # -- Development shell --
        devShells.default = pkgs.mkShell {
          buildInputs = [
            emacsCI
            pkgs.lefthook
          ];

          ORG_MODE_SRC = "${org-mode}";

          shellHook = ''
            echo "org-table-loeb development shell"
            echo ""
            echo "  nix build          byte-compile with warnings-as-errors"
            echo "  nix flake check    compile, lint, format, tests"
            echo "  lefthook install   install pre-commit hooks"
            echo ""
            echo "  scripts/format.sh           reformat all .el files"
            echo "  scripts/check-perf.sh       benchmark regression check"
            echo "  scripts/check-coverage.sh   coverage threshold check"
          '';
        };
      }
    );
}
