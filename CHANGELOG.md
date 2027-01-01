# Changelog

## [v0.3.0] - 2027-01-01

### Added
- **version:** unify 0.3.0 versioning across client and daemon with handshake (7eaa074)
- **client:** add feature registry, settings, status bloom, image open, inline replies, and fixes (dcc6ac9)

### Fixed
- **rec:** retry socket connect in live test until nvim listens (41cfa4e)
- **rec:** handle arrows in play, 0600 recordings, cursor moves, and closed pipes (a0cee03)
- **daemon:** harden disk safety, catch_up history, usage polling, and schema validation (d3bd784)
- **engine:** harden layout, scroll, painter dedup, and add client hooks (c28cbe9)

### Other
- **ci:** add check/dev/install/release scripts, workflows, changelog, and AGENTS.md (d9764d9)
- **repo:** add bin/hellion entrypoint and resolve engine and daemon in-repo (87bf1a1)
- The images of a message open in the system's viewer (fb5a055)
- The tests' agent runs agents and shells with output (354bbc3)
- What runs beside a conversation: the list, an agent's own conversation, a shell's output; the sign that turns meanwhile (d611c2f)
- x goes back to before a message, its files too; every command in the menu; accounts; commands of one's own; edits made by commands (49f8b95)
- The cursor to a row by what it is (1890916)
- Go back to before a message, with the files as they were; changes made by commands; commands of one's own (ae835fe)
- The list of sessions to start from: new ones, past ones of every agent, accounts, pins (ec8af66)
- A piece of a row may have no colour (6a2acd0)
- Go on with a session begun elsewhere; what an agent is started with is kept (7cc547c)
- A gallery: every state and movement played without an agent (4c36c84)
- The cursor to a row of a node, and what is under it (72152e9)
- Another model keeps the effort that was chosen (a712db5)
- Lists to pick from: model and effort, mode, settings, usage, sessions; the commands for them; from session to session in one window (50318f5)
- Rows fit again when the numbers get wider; rows kept between the cursor and the edge; what keys do is said (5e166de)
- Hellion's own nvim: options, keys, four plugins, parsers, and hellion-next to start it (38b30e1)
- A node's keys can be taken away (ece4ab0)
- Sessions come from the daemon: the link, what its facts mean on screen, a session in a window (9b0c99f)
- A notice says whether it came during a turn (01f3cc1)
- Agents and their conversations, kept alive for any number of clients (149570c)
- Rows that are not text; nothing is drawn while nothing moves (188273e)
- The message box, the line of facts, what the agent is at (1958199)
- Keys of a conversation: folding, moving by item and level, choosing, copying (ddabd82)
- Copying joins wrapped rows; levels, steps, marks (9d00187)
- Plain wrapped text; what follows waits its turn (2515295)
- Moves, paces and beats as today's; questions and approvals (a9a59cc)
- Rows come and go over time: a gate between the rows as they are and those in the window; shades, flashes, beats (2fdeed1)
- The ui's own header; signs and wrapping of code come from its style; compare at any width (d537e3b)
- Signs come with the style; one place for bands, right edges and cutting colours (24cd94d)
- Your messages' bar and code's indent are margin; compare each row's text and the cursor's place too (5a2aa2e)
- Margins are no part of a row: no cursor gets in, nothing of them is copied; taken to another place, the cursor starts afresh (065c8b2)
- The conversation described as data for the engine, held to today's look cell by cell (ca878b3)
- Keep part of the window free below the end (2adc965)
- Long code lines go on in the next row; control characters have their drawn width; vim.NIL takes a field away (b014ab3)
- Count tabs as drawn; a paragraph starts at its first word (988ab6a)
- Keep the last line of code when a text ends at its closing mark (b040fea)
- Markdown in full, with its look handed in; lines of parts; bands and labels that aren't copied (4bdee04)
- Each part one job: painter gets plain data, tinting, input and scheduler apart, looks come from outside; a test that holds it (2e9f7bc)
- Leave numbers, signs and the cursor's line to whoever opens the window (f144414)
- Rendering engine: content, flow, view and painter, with tests and speed limits (ffa7335)
- flicker: a row must come back where it belongs (40b7f41)
- Record a running nvim's screen and answer questions about it (dbe0925)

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
