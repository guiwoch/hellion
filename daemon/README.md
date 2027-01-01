# helliond

Keeps coding agents and their conversations alive. One small program per user;
any number of clients. Close a window, and the agent works on; open two, and
both show the same.

It runs agents over ACP, writes down all that happens, and tells it on. It
doesn't decide what a text means or how anything looks.

    cargo build --release
    helliond                                         # run it; a second one just ends
    helliond do session.new provider=claude folder=.
    helliond watch                                   # the list, as it changes
    helliond watch SESSION                           # all that happens in one
    helliond schema                                  # what exists, what can be asked

## Talking to it

One JSON message a line over a socket (`helliond where`) only the user can open.

    -> { "id": 1, "do": "join", "session": "19b…" }
    <- { "re": 1, "ok": { "n": 57, "things": [ { "thing": "entry", "id": "e3", "set": { … } }, … ] } }
    <- { "n": 58, "session": "19b…", "thing": "entry", "id": "e4", "grow": "text", "at": 12, "text": "more " }
    -> { "id": 2, "do": "message.send", "session": "19b…", "parts": [ { "text": "Hello" } ] }

- Everything is a thing with an id and fields. News sets fields (null takes one
  away), lets a text grow, or removes. A new id comes after all others.
- News is numbered. After a gap, join with `from` and the last number you have.
  `at` says how much text was there before, so nothing is added twice. News with
  a number you have is no news.
- Every request is answered: `ok`, or `no` and why. The answer comes after the
  news of what it did. No agent can keep you waiting more than 15 seconds.
- `join` without a session follows the list of sessions.

`schema.json` is the whole vocabulary. What isn't in it is refused.

## Inside

| | |
|---|---|
| store | the things of a session, numbered news, the log they come back from |
| acp | what an agent says -> changes. The only place that knows the protocol |
| prompt | a message as written -> as an agent takes it |
| session | one session: turns, what waits, questions. No process, no socket |
| hub | all sessions, all clients, in one thread: nothing to lock |
| agent, client | a process, a socket: lines in, lines out |

Kept in `$HELLION_HOME`, or `~/.local/state/hellion`: a log per session that only
grows. It ends by itself when no client and no agent is left.

Other agents: a JSON file `{ "name": { "command": ["…"] } }`, in `$HELLION_PROVIDERS`.

    cargo test                       # about a second
