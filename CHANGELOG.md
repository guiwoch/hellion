# Changelog

All notable changes to Hellion are documented here.

## [Unreleased]

### Added
- **repo:** Consolidated `hellion`, `engine`, `daemon` (`helliond`), and `rec` into a single monorepo with unified scripts (`scripts/check.sh`, `scripts/dev.sh`, `scripts/install.sh`, `scripts/release.sh`) and GitHub Actions CI/release workflows.
- **engine:** New Neovim rendering engine (`engine/`) with Fenwick-indexed incremental flow layout, animated reveal/tinting, structural purity rules, and visual-mode input hooks.
- **daemon:** New Rust daemon (`daemon/`, `helliond`) keeping ACP coding agents, session transcripts, shell commands, and rewind snapshots alive across multiple clients.
- **client:** Rebuilt standalone Neovim client with feature-module architecture (`picks`, `rewind`, `beside`, `reply`), `/settings` toggles, status-row fade bloom, inline passage replies (`q`, `dd`, `gd`, `<leader>ap`), `[Image #N]` opening, Herdr OSC 7501 status/title integration, and daemon version handshake.
- **rec:** Screen/event recorder (`rec/`) with automated rendering anomaly rules.

## [v0.2.0] - 2026-12-31

Baseline release prior to the unified engine + daemon rebuild.
