# dots

Minimal, local-first **NixOS 26.05 + Niri + DMS** workstation configuration.

## Layout

```text
dots/
├── flake.nix                   # NixOS, Home Manager, DMS, devShells
├── private-example/flake.nix   # Public stub input for evaluation
├── hosts/thinkpad/             # Host profile & label-based hardware config
├── modules/
│   ├── nixos/                  # base, network, desktop, proxy
│   ├── home/                   # Home Manager, fish, starship, sandbox-browser
│   └── pkgs/                   # Out-of-tree packages
├── dotfiles/
│   ├── niri/                   # Compositor config & keymap
│   ├── dms/                    # DMS settings & custom bar plugin
│   ├── kitty/                  # Terminal config & theme
│   ├── local-bin/              # Window toggle helper
│   ├── applications/           # Portable .desktop launchers
│   ├── pi/                     # Pi coding agent config (sanitized)
│   ├── agy/                    # Agy CLI config & statusline (sanitized)
│   └── ...                     # fish, tmux, bat, btop, lazygit, fcitx5
└── scripts/
    ├── bootstrap.sh            # GPT + LUKS2 + Btrfs installer
    └── sync-from-host.sh       # Sanitized sync from live host
```

## Usage

```bash
# Evaluate with public stub
nix eval .#nixosConfigurations.thinkpad.config.system.build.toplevel.drvPath

# Rebuild on host with local private input
sudo nixos-rebuild switch --flake "$HOME/dots#thinkpad" --override-input private path:/etc/nixos-private

# Opt-in language devShells (node, python, go, rust, c)
nix develop "$HOME/dots#rust"
```

## Public / Private Separation

- **`private-example/flake.nix`**: Public placeholder input so flake evaluation passes with zero host data.
- **`/etc/nixos-private/flake.nix`**: Local-only host data outside Git (`user.name`, SSH keys, mount targets, peer allowlists).
- **Runtime credentials**: Tokens, OAuth files, and proxy configs remain local (`0600`) and never enter Git or `/nix/store`.
- **Mirror note**: `flake.nix` uses USTC mirrors by default; switch `inputs.nixpkgs.url` to `github:NixOS/nixpkgs/nixos-26.05` if outside China.
