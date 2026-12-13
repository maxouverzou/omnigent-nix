{
  description = "Nix packages and a NixOS module for Omnigent";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
      inputs.uv2nix.follows = "uv2nix";
    };
  };

  outputs =
    inputs@{ self, nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages.x86_64-linux = rec {
        omnigent = import ./nix/package.nix {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          inherit inputs;
        };
        default = omnigent;
      };
      nixosModules = rec {
        omnigent = { pkgs, lib, ... }: {
          imports = [ ./nix/modules/omnigent.nix ];
          services.omnigent.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.omnigent;
        };
        omnigent-host = { pkgs, lib, ... }: {
          imports = [ ./nix/modules/omnigent-host.nix ];
          services.omnigent-host.package =
            lib.mkDefault
              self.packages.${pkgs.stdenv.hostPlatform.system}.omnigent;
        };
        default = omnigent;
      };
      lib = import ./nix/agent.nix { lib = nixpkgs.lib; };
      checks.x86_64-linux =
        (import ./nix/agent-checks.nix { pkgs = nixpkgs.legacyPackages.x86_64-linux; lib = nixpkgs.lib; })
        // (import ./nix/checks.nix {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          omnigent = self.packages.x86_64-linux.omnigent;
        })
        // (import ./nix/module-checks.nix {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          inherit nixpkgs;
          module = self.nixosModules.omnigent;
        })
        // (import ./nix/host-checks.nix {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          inherit nixpkgs;
          module = self.nixosModules.omnigent-host;
          serverModule = self.nixosModules.omnigent;
        });
      devShells = forAllSystems (system: {
        default = import ./nix/dev-shell.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };
      });
    };
}
