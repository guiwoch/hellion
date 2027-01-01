```text
   ⣠⣤⣴⣶⣶⠇ ⣤⣶⠂         ⣀⣠⡄ ⣀⣠⡄⢀⣠⡄
    ⢉⣿⣿⠏ ⣰⣿⠏  ⣀⣤⣤⣤⣤  ⣸⣿⡏ ⣸⣿⡏ ⣀⣭⠄  ⣀⣤⣦⣀  ⢀⣀⣤⣤⣤⣤⡄
⣀⣠⣤⣶⣾⣿⣿⣿⣿⣿⡟ ⢠⣾⣟⣉⣩⣿⡟ ⢠⣿⡿ ⢠⣿⡿ ⢠⣿⡟ ⢠⣿⡿⠁⢹⣿⡇ ⣼⣿⠋⠉⣽⣿⠃
   ⣰⣿⡿⠁⢀⣾⡿⠁⢀⣾⡿⠛⠛⠛⠛⠁⢀⣾⡿⠁⢀⣾⡿⠁⢀⣾⡿⠁⢀⣾⡿ ⢀⣼⡿ ⣰⣿⠏ ⣰⣿⠏
  ⢰⡿⠋⠁ ⣾⠟⠁ ⢸⣿⣷⣶⣶⠟⠁ ⣾⠟⠁ ⣾⠟⠁ ⣾⠟⠁ ⠘⠻⣿⣶⠿⠋⠁⢰⡿⠋  ⣿⣿⡶⠂
  ⠈    ⠁           ⠁   ⠁   ⠁     ⠈    ⠈    ⠈⠁
```

# Hellion

A standalone Neovim interface for coding agents over the [Agent Client Protocol (ACP)](https://agentclientprotocol.com/), backed by a persistent Rust daemon (`helliond`) and a custom incremental rendering engine.

## Highlights

- **Persistent sessions (`helliond`):** Agents and their conversations stay alive in a single per-user Rust daemon. Close and reopen windows freely, or attach multiple windows to the same live session.
- **Custom rendering engine (`engine/`):** Fenwick-indexed incremental layout, animated reveals and fades, clean folding by turn/tool/thought, and cell-accurate diffs without touching your personal Neovim config.
- **Inline passage replies:** Press `q` on any line or visual selection in the transcript to annotate or reply to specific passages; quotes expand automatically when sent.
- **Rewind with file snapshots:** Press `x` on any message to roll back the conversation and workspace files to before that turn.
- **Inline shell runs (`!command`):** Run shell commands directly from the compose box and see file edits as inline diffs.
- **Multi-provider & multi-account:** Works with Claude, Agy, Codex, and any ACP-compatible agent, with session discovery, pinning, and account switching.

## Requirements

- **Neovim >= 0.12** (tested in CI on `0.12` and latest `stable`)
- **Rust / Cargo** (to build `helliond`)
- **Python 3** (for session discovery)
- One or more ACP agent CLIs (`claude-agent-acp`, `agy`, `codex-acp`, etc.)

## Install

```sh
git clone https://github.com/guiwoch/hellion.git
cd hellion
./scripts/install.sh
```

`scripts/install.sh` builds `helliond` in release mode, stages a self-contained copy into `~/.local/share/hellion/install`, and links `hellion`, `helliond`, and `rec` into `~/.local/bin`.

## Usage

```sh
hellion                   # open the session launcher for the current folder
hellion /path/to/repo     # open the session launcher for another folder
hellion claude            # start a new session directly (claude, agy, codex)
hellion <session-prefix>  # attach directly to an existing session by id prefix
hellion --gallery         # preview every UI state and animation without an agent
hellion --version         # print installed version
```

## Keybindings & Commands

| Key / Command | Action |
| --- | --- |
| `<CR>` / `h` / `l` | Fold/unfold or step out/in across work levels |
| `q` (normal / visual) | Reply to or annotate a transcript passage |
| `gd` / `dd` | Jump between a reply reference and its passage / delete reply |
| `x` | Rewind conversation (and optionally files) to before a message |
| `<leader>al` | Open session launcher / switch sessions |
| `<leader>am` / `<leader>aM` | Pick model & effort / permission mode |
| `<leader>ad` | Open `/settings` (thoughts, animations, stream reveal) |
| `<leader>ai` / `<leader>ab` | Interrupt agent / send running work to background |
| `<leader>ap` | Preview quoted passage or open images on a message |
| `<leader>qq` | Quit Hellion (daemon keeps sessions alive) |
| `!cmd` | Run a shell command in the session workspace |
| `/model`, `/mode`, `/usage`, `/settings`, `/account` | Slash commands in the compose box |

Press `<leader>` (Space) in Hellion at any time to see the live keymap popup.

## Architecture

| Path | Role |
| --- | --- |
| `bin/hellion`, `nvim/`, `lua/hellion/` | Standalone Neovim client and UI |
| [`engine/`](engine/README.md) | Reusable Neovim rendering engine (layout, motion, tinting, input) |
| [`daemon/`](daemon/README.md) | Rust daemon `helliond` (ACP transport, persistence, diffs, rewind) |
| [`rec/`](rec/README.md) | Screen/event recorder and frame-level anomaly rule engine |
| `adapters/`, `sessions.py` | Provider adapters and external session discovery |

## Development

```sh
./scripts/check.sh        # run version sync + daemon + engine + rec + client test suites
./scripts/dev.sh          # run this checkout against an isolated /tmp/hellion-dev-* daemon
./scripts/dev.sh --live   # test Lua-only edits against your running daemon
./scripts/install.sh      # build and atomically install into ~/.local/share/hellion/install
./scripts/release.sh X.Y.Z # run checks, bump versions, update CHANGELOG.md, commit & tag
```

See [AGENTS.md](AGENTS.md) for worktree rules, layer boundaries, and commit conventions.

## License

[MIT](LICENSE)
