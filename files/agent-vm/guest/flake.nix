{
  description = "Tower workshop guest";
  inputs.nixpkgs.url = "nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }: {
    nixosConfigurations.workshop = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./machine.nix
        ./services.nix
      ];
    };
  };
}
