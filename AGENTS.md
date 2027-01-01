# Working on Hellion

This repository is a monorepo containing all four layers of Hellion:

- `lua/hellion/`, `nvim/`, `bin/hellion`: Neovim client and standalone entrypoint
- `engine/`: Reusable Neovim rendering engine (`engine/lua/engine/`, `engine/tests/`)
- `daemon/`: Rust daemon `helliond` (`daemon/src/`, `daemon/schema.json`, `daemon/tests/`)
- `rec/`: Screen/event recorder and anomaly rule engine (`rec/lua/rec/`, `rec/bin/rec`, `rec/tests/`)
- `adapters/`, `sessions.py`: Provider adapters and session discovery

## Hard rules (important when developing Hellion inside Hellion)

1. **Never stop or signal the default live daemon (`~/.local/state/hellion`).** Active agent sessions (including your own) may be running inside it. Always test daemon changes in an isolated `HELLION_HOME` (for example via `./scripts/dev.sh` or `mktemp -d`).
2. **Use git worktrees for tasks and parallel agents.** Keep the main checkout clean on `master` and work in sibling worktrees (for example `../hellion-wt/<name>`):
   ```sh
   git worktree add ../hellion-wt/<name> -b feat/<name> master
   ```
   Each worktree keeps its own `daemon/target` so concurrent Cargo builds never contend on locks.
3. **Respect layer boundaries (enforced by tests):**
   - `engine/` and `rec/` must never import from `hellion`.
   - Every file in `engine/lua/engine/` must stay under 320 non-comment lines and follow `engine/tests/structure.lua`.
   - `lua/hellion/reading.lua`, `picks.lua`, `rewind.lua`, `daemon/things.lua`, and pure `lua/hellion/ui/*.lua` modules must not call `vim.api`/`vim.cmd`/`vim.fn` directly (enforced by `tests/ui.sh`).

## Workflow

- **Branching:** Short-lived scoped branches (`feat/<topic>`, `fix/<topic>`, `refactor/<topic>`, `chore/<topic>`).
- **Commits:** Small, logical Conventional Commits (`type(scope): imperative summary`), with scopes `client`, `engine`, `daemon`, `rec`, `version`, `ci`, `release`.
- **PRs:** Keep PRs focused on one feature or bugfix. Default to **Rebase & Merge** when commits are clean and atomic; use **Squash & Merge** only to clean up noisy WIP commits.
- **Verification gate:** Run `./scripts/check.sh` before opening a PR. It verifies version sync, `daemon` (`cargo test` + release build), `engine`, `rec`, and `client` (`tests/ui.sh`).
- **Interactive testing:**
  - `./scripts/dev.sh` runs this worktree against an isolated `/tmp/hellion-dev-<name>` daemon (auto-rebuilding `daemon/` when stale).
  - `./scripts/dev.sh --live` connects a Lua-only worktree directly to your live daemon without rebuilding or restarting it.
- **Local install & releases:**
  - `./scripts/install.sh` atomically installs into `~/.local/share/hellion/install` and symlinks `~/.local/bin/{hellion,helliond,rec}`.
  - `./scripts/release.sh X.Y.Z` checks tests, bumps `VERSION` + `lua/hellion/version.lua` + `daemon/Cargo.toml`, updates `CHANGELOG.md`, commits, and tags `vX.Y.Z`.
