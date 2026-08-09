# aseprite-compiler

Automated build script for [Aseprite](https://github.com/aseprite/aseprite). Installs OS packages, fetches submodules, downloads Skia, configures cmake, and builds with ninja.

## Layout

```
Programs/
├── aseprite/
└── aseprite-compiler/
```

It looks for `../aseprite` next to itself. If nothing is found, it offers to clone the repo. If found, it checks whether the tracked branch is behind its remote and offers to pull. Use `--repo <path>` to point at a specific checkout.

Build output, downloaded Skia, and logs stay inside `aseprite-compiler/`. The source repo only gets its submodules populated.

## Usage

```
./compile.sh
./compile.sh --debug
./compile.sh --run
./compile.sh --health
./compile.sh --help
```

Binary: `build/release/bin/aseprite` (or `build/debug/bin/aseprite`).

## Flags

Run `./compile.sh --help` for the full list. Highlights:

| Flag | Effect |
|---|---|
| `--repo <path>` | Use this checkout instead of auto-detecting |
| `--auto-clone` / `--no-clone` | Control the clone-if-missing prompt |
| `--auto-pull` / `--no-pull` | Control the pull-if-outdated prompt |
| `--debug` | Build `Debug` instead of `RelWithDebInfo` |
| `--jobs <N>` | Parallel build jobs |
| `--clean` | Wipe the build directory first |
| `--run` | Launch Aseprite after building |
| `--install-bin` / `--no-install-bin` | Control the install-if-outdated prompt |
| `--desktop-entry` / `--no-desktop-entry` | Control the app menu entry prompt |
| `--keep-repo` / `--delete-repo` | Control the delete-repo prompt |
| `--dry-run` | Print what would happen, do nothing |
| `--health` | Check dependency and build status |

After a build:
1. Installs if the binary is missing or outdated (copies to `~/.local/share/aseprite`, symlinks into `~/.local/bin`).
2. Adds an app menu entry with icon, if none exists yet.
3. Offers to delete the source checkout.

Clone, pull, and install default to yes. Delete defaults to no. Each prompt has a flag pair to skip it and force an answer.

## Platforms

Linux and macOS. On Windows, use the Aseprite repo's own `build.cmd` or `build.ps1`.
