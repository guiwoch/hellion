#!/usr/bin/env node
// Claude's ACP adapter (claude-agent-acp), with what Hellion needs and the
// adapter does not offer yet. Nothing in the installed package is edited: this
// loads its modules, adds to its agent class, then starts it as its own
// `claude-agent-acp` command would. An update of the adapter keeps this
// working; one that renames what is used here is reported on stderr, and the
// extension is then left out (the viewer shows that feature as missing).
//
// Each extension is announced in the initialize response, under
// _meta.hellion.extensions, so the viewer knows which it can use.
//
//   background   Claude's Ctrl+B: send the running tool calls (shell commands,
//                subagents) to the background. Through the adapter's own
//                `_session/async_task/stop` request, with the task id
//                "hellion:background" (all) or "hellion:background:<toolCallId>".
//   pastes       what the user pasted rather than typed, marked for Claude as
//                its own CLI does (<pasted_content>): a prompt or steering
//                request carries _meta.hellion.pastes (each paste's text as it
//                stands in the prompt), given to Claude as the user message's
//                inline_pastes.
//   tokens       each response's exact output tokens, as it ends:
//                _hellion/output_tokens { sessionId, messageId, tokens }.
//   files        for rewind: each Edit or Write's report carries the file as
//                it was before (_meta.hellion.files), from Claude's own tool
//                result.
import { execFileSync } from "node:child_process";
import { realpathSync } from "node:fs";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";

const bin = realpathSync(execFileSync("sh", ["-c", "command -v claude-agent-acp"], { encoding: "utf8" }).trim());
const dist = dirname(bin); // .../claude-agent-acp/dist (the command is dist/index.js)
const mod = (p) => import(pathToFileURL(join(dist, p)).href);

const extensions = [];
const warn = (what) => process.stderr.write(`hellion: claude-agent-acp extension left out: ${what}\n`);

const { ClaudeAcpAgent } = await mod("v1/acp-agent.js");
const proto = ClaudeAcpAgent?.prototype;

// background ------------------------------------------------------------------
if (proto && typeof proto.stopAsyncTask === "function") {
  const stop = proto.stopAsyncTask;
  proto.stopAsyncTask = async function (params) {
    const id = params?.asyncTaskId ?? "";
    if (!id.startsWith("hellion:background")) return stop.call(this, params);
    const query = this.sessions?.[params.sessionId]?.query;
    if (typeof query?.backgroundTasks !== "function") return { stopped: false, backgrounded: false, reason: "noSession" };
    const toolUseId = id.slice("hellion:background:".length) || undefined;
    try {
      return { stopped: false, backgrounded: await query.backgroundTasks(toolUseId) };
    } catch (e) {
      return { stopped: false, backgrounded: false, reason: String(e?.message ?? e) };
    }
  };
  extensions.push("background");
} else warn("background (ClaudeAcpAgent.stopAsyncTask not found)");

// pastes ----------------------------------------------------------------------
// The user message is built inside prompt()/steer() and queued for Claude
// through the session's Pushable: the pastes wait per session for that push.
const { Pushable } = await mod("utils.js");
if (proto && typeof proto.prompt === "function" && typeof proto.steer === "function"
    && typeof Pushable?.prototype?.push === "function") {
  const waiting = new Map(); // sessionId -> pastes of the request under way
  for (const name of ["prompt", "steer"]) {
    const orig = proto[name];
    proto[name] = function (params, ...rest) {
      const pastes = params?._meta?.hellion?.pastes;
      const entry = Array.isArray(pastes) && pastes.length && params.sessionId ? pastes.map(String) : null;
      if (entry) waiting.set(params.sessionId, entry);
      const cleanup = () => { if (entry && waiting.get(params.sessionId) === entry) waiting.delete(params.sessionId); };
      try {
        const ret = orig.call(this, params, ...rest);
        if (ret && typeof ret.finally === "function") return ret.finally(cleanup);
        cleanup();
        return ret;
      } catch (e) {
        cleanup();
        throw e;
      }
    };
  }
  const push = Pushable.prototype.push;
  Pushable.prototype.push = function (item) {
    if (item?.type === "user" && waiting.has(item.session_id)) {
      item.inline_pastes = waiting.get(item.session_id);
      waiting.delete(item.session_id);
    }
    return push.call(this, item);
  };
  extensions.push("pastes");
} else warn("pastes (ClaudeAcpAgent.prompt/steer or Pushable.push not found)");

// steered ---------------------------------------------------------------------
// When Claude takes in a message sent while it works. steer() answers as soon
// as the message is queued for Claude; Claude takes it in later, at a tool
// boundary, and the adapter drops the echo that marks that moment. Here the
// steered message's uuid goes back in the steer response
// (_meta.hellion.steerId), and its echo (the adapter takes the uuid out of
// session.sentUserUuids then) is told to the client as the notification
// _hellion/steer_taken { sessionId, steerId }.
if (proto && typeof proto.steer === "function" && typeof Pushable?.prototype?.push === "function") {
  const steering = new Map(); // sessionId -> { agent, steerId } while steer() runs
  const watched = new Map(); // steerId -> sessionId, until Claude takes it in
  const watch = (agent, set) => {
    if (set.hellionWatched) return;
    set.hellionWatched = true;
    set.delete = function (uuid) {
      const sessionId = watched.get(uuid);
      if (sessionId !== undefined) {
        watched.delete(uuid);
        agent.client?.extNotification?.("_hellion/steer_taken", { sessionId, steerId: uuid })?.catch?.(() => {});
      }
      return Set.prototype.delete.call(this, uuid);
    };
  };
  const steer = proto.steer;
  proto.steer = async function (params, ...rest) {
    const sessionId = params?.sessionId;
    const at = { agent: this, steerId: undefined };
    if (sessionId) steering.set(sessionId, at);
    let res;
    try {
      res = await steer.call(this, params, ...rest);
    } catch (e) {
      if (at.steerId) watched.delete(at.steerId);
      throw e;
    } finally {
      if (steering.get(sessionId) === at) steering.delete(sessionId);
    }
    if (res?.outcome !== "injected" || !at.steerId) {
      if (at.steerId) watched.delete(at.steerId);
      return res;
    }
    const meta = res._meta ?? {};
    return { ...res, _meta: { ...meta, hellion: { ...(meta.hellion ?? {}), steerId: at.steerId } } };
  };
  const push = Pushable.prototype.push;
  Pushable.prototype.push = function (item) {
    const at = item?.type === "user" && item.uuid ? steering.get(item.session_id) : undefined;
    const set = at && at.agent.sessions?.[item.session_id]?.sentUserUuids;
    if (set?.has(item.uuid)) { // (the steered message: steer() put its uuid there)
      at.steerId = item.uuid;
      watched.set(item.uuid, item.session_id);
      watch(at.agent, set);
    }
    return push.call(this, item);
  };
  extensions.push("steered");
} else warn("steered (ClaudeAcpAgent.steer or Pushable.push not found)");

// files -----------------------------------------------------------------------
// For rewind: the file as it was before each Edit or Write, which Claude's
// tool result carries (originalFile, and for Write whether it created the
// file) but the adapter passes on only in an edge case. The PostToolUse
// report of the tool call gets _meta.hellion.files = [{ path, type,
// originalFile }]; originalFile is null when Claude left it out (too large).
const { AcpToolCallRenderer } = await mod("tool-calls/renderer.js");
const hook = AcpToolCallRenderer?.prototype?.hookResult;
if (typeof hook === "function") {
  const EDITS = new Set(["Edit", "Write", "MultiEdit"]);
  AcpToolCallRenderer.prototype.hookResult = async function (toolUse, toolResponse, cwd) {
    let update = await hook.call(this, toolUse, toolResponse, cwd);
    const r = toolResponse;
    if (EDITS.has(toolUse?.name) && r && typeof r === "object" && typeof r.filePath === "string" && "originalFile" in r) {
      const file = {
        path: r.filePath,
        type: r.type === "create" ? "create" : "update",
        originalFile: typeof r.originalFile === "string" ? r.originalFile : null,
      };
      update ??= { toolCallId: toolUse.id, sessionUpdate: "tool_call_update" };
      const meta = update._meta ?? {};
      update._meta = { ...meta, hellion: { ...(meta.hellion ?? {}), files: [file] } };
    }
    return update;
  };
  extensions.push("files");
} else warn("files (AcpToolCallRenderer.hookResult not found)");

// tokens ----------------------------------------------------------------------
// Claude's exact output tokens for each response, which the adapter folds into
// the context size and drops. Its message loop reads session.query.next(); here
// that query (tapped when a prompt starts, once per query) passes each root
// response's final count, from its message_delta, to the client as the
// notification _hellion/output_tokens { sessionId, messageId, tokens }.
if (proto && typeof proto.prompt === "function") {
  const tap = (agent, sessionId) => {
    const q = agent.sessions?.[sessionId]?.query;
    if (!q || q.hellionTokens || typeof q.next !== "function") return;
    q.hellionTokens = true;
    const next = q.next;
    let messageId = null;
    q.next = async function (...args) {
      const res = await next.apply(this, args);
      const m = res?.value;
      if (m?.type === "stream_event" && m.parent_tool_use_id === null) {
        const ev = m.event;
        if (ev?.type === "message_start") messageId = ev.message?.id ?? null;
        else if (ev?.type === "message_delta" && messageId && typeof ev.usage?.output_tokens === "number") {
          agent.client?.extNotification?.("_hellion/output_tokens",
            { sessionId, messageId, tokens: ev.usage.output_tokens })?.catch?.(() => {});
        }
      }
      return res;
    };
  };
  const prompt = proto.prompt;
  proto.prompt = function (params, ...rest) {
    try { tap(this, params?.sessionId); } catch (e) { warn(`tokens (${e?.message})`); }
    const ret = prompt.call(this, params, ...rest);
    // Also check right after prompt() starts in case session.query was created lazily inside prompt()
    try { tap(this, params?.sessionId); } catch (e) { warn(`tokens (${e?.message})`); }
    return ret;
  };
  extensions.push("tokens");
} else warn("tokens (ClaudeAcpAgent.prompt not found)");

// announce what is in ----------------------------------------------------------
if (proto && typeof proto.initialize === "function") {
  const init = proto.initialize;
  proto.initialize = async function (...args) {
    const res = await init.apply(this, args);
    return { ...res, _meta: { ...(res?._meta ?? {}), hellion: { extensions } } };
  };
} else warn("the announcement (ClaudeAcpAgent.initialize not found)");

await mod("index.js"); // starts the adapter, as `claude-agent-acp` does
