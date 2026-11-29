{
    description = "BlueMIPI: MIPI CSI-2 receiver with D-PHY front ends in Bluespec";

    inputs = {
        nixpkgs.url = "github:NixOS/nixpkgs/25.11";
        flake-utils.url = "github:numtide/flake-utils";
    };

    outputs = { self, flake-utils, nixpkgs }:
        flake-utils.lib.eachSystem [ "x86_64-linux" ] (system:
            let
                pkgs = import nixpkgs {
                    inherit system;
                };
            in {
                # bsc and the Bluesim C++ toolchain for make test and make verilog; Vivado for make utilization is not included
                devShells.default = pkgs.mkShell {
                    packages = with pkgs; [
                        gnumake
                        python3
                        bluespec
                        iverilog
                    ];
                };
            }
        );
}
