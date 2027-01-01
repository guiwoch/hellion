<p align="left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="assets/logo-light.svg" />
    <img alt="Hellion" src="assets/logo-dark.svg" width="460" />
  </picture>
</p>

A standalone Neovim interface for coding agents over the [Agent Client Protocol (ACP)](https://agentclientprotocol.com/).

Hellion treats a coding-agent conversation like a real Neovim document instead of a scrolling terminal log. You read, fold, navigate, annotate, and compose with Neovim's native ergonomics, running on its own clean setup so your personal Neovim config never gets in the way.

A lightweight background daemon keeps agents and sessions alive independently of your windows, so you can close and reopen views freely or attach multiple windows to the same live session.

## Quick start

Requires **Neovim >= 0.12**, **Rust/Cargo**, **Python 3**, and an ACP-compatible agent CLI (such as Claude, Codex, or Agy).

```sh
git clone https://github.com/guiwoch/hellion.git
cd hellion
./scripts/install.sh
```

Start Hellion from any project directory:

```sh
hellion            # open the session launcher for the current folder
hellion claude     # start a new session with a specific agent (claude, codex, agy)
hellion <session>  # attach to an existing session by id or prefix
hellion --gallery  # preview the UI without an agent
```

## License

[MIT](LICENSE)
