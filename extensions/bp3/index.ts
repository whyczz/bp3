// First-party Backpack 3 (bp3) Pi extension shell.
// Thin I/O adapter over pure fsm.ts / statusline.ts + ask.ts + hooks.ts.
import { execFileSync } from "node:child_process";
import * as fs from "node:fs";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext, ExtensionCommandContext } from "@earendil-works/pi-coding-agent";
import { CanvasReview, canvasIds, ReviewBindingError, ReviewReplies, ReviewSession, type Binding, type ReviewMember } from "./review.ts";
import {
  checkToolCallGuard,
  formatFsmHeader,
  formatRetryNudge,
  isBlueprintPath,
  isNodeFinOutput,
  parseStatuslineSnapshot,
  updateRetryTracker,
  type FsmSnapshot,
  type RetryTracker,
} from "./fsm.ts";
import { formatBp3Report, renderStatusline } from "./statusline.ts";
import { emitHookEvent } from "./hooks.ts";
import { runAskQuestion, type AskQuestionParams } from "./ask.ts";
import {
  pruneCodemodeStore,
  registerCodemodeBridge,
  type Bp3ExecFn,
  type Bp3InvocationReport,
} from "./codemode.ts";

const EXPECTED_FS_ERRNOS = new Set(["ENOENT", "ENOTDIR", "EACCES", "EPERM", "ELOOP", "EISDIR"]);
const VALID_SESSION_ID_RE = /^[A-Za-z0-9._-]{1,128}$/;

// Mirrors OCaml Hooks.sanitize_session_id so PI_SESSION_ID is safe for both
// per-tool-call shell export and bp3 ledger binding without global process.env mutation.
export function sanitizeSessionId(raw: unknown): string | undefined {
  if (typeof raw !== "string") return undefined;
  const trimmed = raw.trim();
  if (
    trimmed.length === 0 ||
    trimmed.length > 128 ||
    trimmed.startsWith(".") ||
    trimmed.includes("..") ||
    !VALID_SESSION_ID_RE.test(trimmed)
  ) {
    return undefined;
  }
  return trimmed;
}

export function injectSessionIdCommand(command: string, sessionId: unknown): string {
  const sid = sanitizeSessionId(sessionId);
  if (!sid) return command;
  const prefix = `export PI_SESSION_ID='${sid}'`;
  if (command === prefix || command.startsWith(prefix + "\n")) return command;
  return `${prefix}\n${command}`;
}

function fsErrnoCode(err: unknown): string | undefined {
  if (err instanceof Error && "code" in err && typeof (err as NodeJS.ErrnoException).code === "string") {
    return (err as NodeJS.ErrnoException).code;
  }
  return undefined;
}

export function canonicalizePath(rawPath: string, cwd: string): string {
  const abs = path.resolve(cwd, rawPath);
  const missingTail: string[] = [];
  let cursor = abs;
  while (true) {
    try {
      const real = fs.realpathSync(cursor);
      return missingTail.length === 0 ? real : path.join(real, ...missingTail.reverse());
    } catch (err) {
      const code = fsErrnoCode(err);
      if (code === "ENOENT" || code === "ENOTDIR") {
        const parent = path.dirname(cursor);
        if (parent === cursor) return abs;
        missingTail.push(path.basename(cursor));
        cursor = parent;
        continue;
      }
      if (code && EXPECTED_FS_ERRNOS.has(code)) {
        return abs;
      }
      throw err;
    }
  }
}

export function applyFsmSection(
  snap: FsmSnapshot,
  sections: Record<string, string> | undefined,
  retryTracker: RetryTracker | null = null,
): void {
  if (!sections || typeof sections !== "object" || Array.isArray(sections)) return;
  const hdr = formatFsmHeader(snap);
  const nudge = formatRetryNudge(retryTracker);
  const combined = [hdr, nudge].filter((x): x is string => Boolean(x)).join("\n");
  if (combined) {
    sections["bp3-fsm"] = combined;
  } else {
    delete sections["bp3-fsm"];
  }
}

export function computeNextBlueprintContent(
  toolName: string,
  input: Record<string, unknown>,
  prevContent: string,
): string | undefined {
  if (toolName === "write") {
    return typeof input.content === "string" ? input.content : undefined;
  }
  if (toolName === "edit") {
    if (Array.isArray(input.edits)) {
      let next = prevContent;
      for (const item of input.edits) {
        if (
          item !== null &&
          typeof item === "object" &&
          typeof (item as Record<string, unknown>).oldText === "string" &&
          typeof (item as Record<string, unknown>).newText === "string"
        ) {
          const oldText = (item as Record<string, unknown>).oldText as string;
          const newText = (item as Record<string, unknown>).newText as string;
          if (next.includes(oldText)) {
            next = next.replace(oldText, () => newText);
          }
        }
      }
      return next;
    }
    if (typeof input.oldText === "string" && typeof input.newText === "string") {
      return prevContent.includes(input.oldText)
        ? prevContent.replace(input.oldText, () => input.newText as string)
        : prevContent;
    }
  }
  return undefined;
}

function runBp3Json(args: string[], cwd: string): unknown {
  let out: string;
  try {
    out = execFileSync("bp3", args, {
      cwd,
      encoding: "utf8",
      timeout: 3000,
      stdio: ["ignore", "pipe", "ignore"],
    });
  } catch (err) {
    if (err instanceof Error) return null;
    throw err;
  }
  try {
    return JSON.parse(out);
  } catch (err) {
    if (err instanceof SyntaxError) return null;
    throw err;
  }
}

function refreshFsmFromCli(cwd: string): { repoRoot: string | null; repoName?: string; snap: FsmSnapshot } {
  const raw = runBp3Json(["harness", "statusline", "--format", "json"], cwd);
  const canonicalCwd = canonicalizePath(cwd, cwd);
  return parseStatuslineSnapshot(raw, canonicalCwd);
}

const AskQuestionSchema = {
  type: "object",
  properties: {
    prompt: { type: "string", description: "Question to ask the owner" },
    options: {
      type: "array",
      description: "Optional choices to pick from",
      items: {
        type: "object",
        properties: {
          label: { type: "string", description: "Short option label" },
          description: { type: "string", description: "Optional explanation shown beside the label" },
        },
        required: ["label"],
      },
    },
    allow_freeform: { type: "boolean", description: "Allow typing a custom answer (default true)" },
  },
  required: ["prompt"],
} as const;

function parseMembers(input: string): ReviewMember[] | undefined {
  if (input.length > 65536) return;
  const lines = input.replace(/\n$/, "").split("\n", 65);
  if (lines.length > 64) return;
  const members: ReviewMember[] = [];
  for (const line of lines) {
    const match = /^([1-9]\d*)\s+(\/[^\x00-\x1f\x7f]+)$/.exec(line);
    if (!match || !Number.isSafeInteger(Number(match[1]))) return;
    members.push({ buffer: Number(match[1]), file: match[2] });
  }
  return members;
}

function privateTurn(file: string) {
  if (!path.isAbsolute(file) || !file.endsWith(".excalidraw") || /[\x00-\x1f\x7f]/.test(file)) return;
  try {
    const stat = fs.lstatSync(file);
    if (stat.isFile() && stat.uid === process.getuid?.()) return fs.realpathSync(file);
  } catch (err) {
    if (!EXPECTED_FS_ERRNOS.has(fsErrnoCode(err) ?? "")) throw err;
  }
}

// A command can outlive its session while a dialog is open. Each controller
// owns exactly one generation; never fetch a new controller after an await.
function reviewController(ctx: ExtensionContext, pi: ExtensionAPI) {
  const replies = new ReviewReplies(pi, ctx);
  let active = true;
  let busy = false;
  let attached: Binding | undefined;
  let turn: string | undefined;
  let canvas: CanvasReview | undefined;
  let saves = 0;
  function flush() {
    if (active && attached?.current() && saves && ctx.hasUI) {
      ctx.ui.notify(saves === 1 ? "Review saved" : `Review saves: ${saves === 255 ? "255+" : saves}`, "info");
    }
    saves = 0;
  }
  const peer = new ReviewSession(binding => {
    if (!active || !binding.current() || !ctx.hasUI) return;
    saves = Math.min(255, saves + 1);
    if (ctx.isIdle?.() !== false) flush();
  });

  async function attach(command: ExtensionCommandContext) {
    const socket = await ctx.ui.input("Trusted Neovim socket (see :echo v:servername)");
    if (!socket || !active) return;
    const input = await ctx.ui.editor("Selected reviews: one buffer number and absolute path per line (see :ls)");
    if (!input || !active) return;
    const members = parseMembers(input);
    if (!members || !path.isAbsolute(socket) || /[\x00-\x1f\x7f]/.test(socket)) {
      ctx.ui.notify("Use an absolute socket and lines like 3 /path/to/review.md", "warning");
      return;
    }
    const files = members.map(m => `${m.buffer} ${m.file}`).join("\n");
    if (!await ctx.ui.confirm("Attach to this Pi session?",
      `${socket}\n${files}\nSaves only notify. Explicit handoffs share this set with the model and may remain in chat history.`) || !active) return;
    try {
      saves = 0;
      attached = await peer.bind({ socket, members });
      const submit = replies.bind(attached.current, () => command.waitForIdle());
      await peer.shortcuts(attached, submit, message => {
        if (active && ctx.hasUI) ctx.ui.notify(message, "info");
      });
    } catch (err) {
      if (!(err instanceof ReviewBindingError) && !EXPECTED_FS_ERRNOS.has(fsErrnoCode(err) ?? "")) throw err;
      replies.detach();
      await peer.detach();
      if (active) ctx.ui.notify("Cannot attach these reviews. Check the editor, selected files and <leader>mh conflicts.", "warning");
      return;
    }
    if (active && attached.current()) ctx.ui.notify("Review attached to this session; <leader>mh hands back the saved set", "info");
  }

  async function selectTurn() {
    const file = await ctx.ui.input("Absolute path to a private Excalidraw turn copy");
    if (!active || !file) return;
    const selected = privateTurn(file);
    if (!selected) {
      ctx.ui.notify("Choose an existing private .excalidraw copy", "warning");
      return;
    }
    if (!await ctx.ui.confirm("Select for this Pi session?",
      `${selected}\nExplicit Send shares this turn with the model and can remain in chat history.`) || !active) return;
    turn = selected;
    ctx.ui.notify("Private turn selected; not launched", "info");
  }

  async function canvasAction(command: ExtensionCommandContext, recover: boolean) {
    if (canvas || attached?.current() || (!recover && !turn)) {
      ctx.ui.notify("Select a private turn first; detach a previous review before changing it.", "warning");
      return;
    }
    const socket = await ctx.ui.input("Trusted existing Margin Neovim socket");
    if (!socket || !active) return;
    const input = await ctx.ui.input("Pickup IDs: review agent-handoff human-handoff previous-revision-or-new");
    if (!input || !active) return;
    const ids = canvasIds(input);
    if (!ids || !path.isAbsolute(socket) || /[\x00-\x1f\x7f]/.test(socket)) {
      ctx.ui.notify("Invalid socket or pickup IDs. Keep the private copy.", "warning");
      return;
    }
    const prompt = recover ? "Check exact receipts only. No launch and no model request." :
      "Confirm a fresh private copy and recorded pickup IDs. Archive both versions; Send shares both with this model and can remain in session history.";
    if (!await ctx.ui.confirm(recover ? "Recover canvas?" : "Launch one canvas?",
      `${socket}\n${input}\n${recover ? "" : turn}\n${prompt}`) || !active) return;
    try {
      const task: CanvasReview = new CanvasReview(socket, ids, message => {
        if (active && canvas === task && ctx.hasUI) ctx.ui.notify(message, "info");
      });
      canvas = task;
      if (recover) {
        try { await task.run(); } finally { canvas = undefined; }
      } else {
        const request = replies.bind(task.current, () => command.waitForIdle());
        void task.run(turn, request);
      }
    } catch (err) {
      if (!(err instanceof ReviewBindingError) && !EXPECTED_FS_ERRNOS.has(fsErrnoCode(err) ?? "")) throw err;
      if (active) ctx.ui.notify("Cannot reach this Margin host; keep the private copy.", "warning");
    }
  }

  async function menu(command: ExtensionCommandContext) {
    if (!active || !ctx.hasUI || busy) return;
    busy = true;
    try {
      const choice = await ctx.ui.select("Review in this Pi session", ["Attach", "Select private turn", "Launch canvas", "Recover canvas", "Hand back status", "Detach"]);
      if (!choice || !active) return;
      if (choice === "Detach") {
        replies.detach();
        canvas?.close();
        canvas = undefined;
        attached = undefined;
        turn = undefined;
        await peer.detach();
        if (active) ctx.ui.notify("Review detached", "info");
      } else if (choice === "Hand back status") {
        const files = attached?.current() ? attached.members.map(m => m.file).join("\n") : turn;
        ctx.ui.notify(files ? `Selected for this session:\n${files}` : "No attached review", "info");
      } else if (choice === "Launch canvas" || choice === "Recover canvas") {
        await canvasAction(command, choice === "Recover canvas");
      } else if (attached?.current() || turn) {
        ctx.ui.notify("Detach the current review before changing the selection", "warning");
      } else if (choice === "Attach") {
        await attach(command);
      } else if (choice === "Select private turn") {
        await selectTurn();
      }
    } finally {
      busy = false;
    }
  }

  return {
    menu,
    flush,
    replies,
    close() {
      active = false;
      replies.close();
      canvas?.close();
      canvas = undefined;
      attached = undefined;
      turn = undefined;
      return peer.close();
    },
  };
}

export default function bp3Extension(pi: ExtensionAPI): void {
  installBp3(pi);
}

// The returned accessor lets isolated SDK callers exercise this same wiring.
export function installBp3(pi: ExtensionAPI, opts?: { readonly execBp3?: Bp3ExecFn }) {
  let review: ReturnType<typeof reviewController> | undefined;
  let state: { repoRoot: string | null; repoName?: string; snap: FsmSnapshot } = { repoRoot: null, snap: {} };
  let retryTracker: RetryTracker | null = null;
  let busy = false;
  let awaitingInput = false;
  let inCodemode = 0;
  let pendingNodeFinCompact = false;
  const pendingInputs = new Map<string, Record<string, unknown>>();

  const currentMaxWidth = (): number | undefined => {
    const cols = process.stdout.columns;
    return typeof cols === "number" && Number.isFinite(cols) && cols > 0 ? cols : undefined;
  };

  type UiCtx = { hasUI?: boolean; ui?: { setStatus?: (k: string, v: string | undefined) => void } } | undefined;

  const syncUi = (ctx: UiCtx) => {
    if (ctx?.hasUI && typeof ctx.ui?.setStatus === "function") {
      ctx.ui.setStatus(
        "bp3",
        renderStatusline(state.snap, state.repoName, {
          busy,
          awaitingInput,
          maxWidth: currentMaxWidth(),
        }),
      );
    }
  };

  const triggerCompact = (ctx: unknown) => {
    const compactFn = (ctx as { compact?: (opts: { customInstructions: string }) => void } | undefined)?.compact;
    if (typeof compactFn === "function") {
      compactFn({
        customInstructions: "Preserve active quest/map state and scratchpad; drop finished node diffs.",
      });
    }
  };

  const handleBp3Invocation = async (
    ctx: ExtensionContext,
    report: Bp3InvocationReport,
    emitHook: boolean,
  ) => {
    if (emitHook) {
      await emitHookEvent({
        harness: "pi",
        event: "tool_execution_end",
        session_id: ctx?.sessionManager?.getSessionId?.() ?? "",
        cwd: report.cwd,
        tool_name: "bash",
        tool_input: { command: report.command },
        tool_error: report.isError,
      });
    }
    retryTracker = updateRetryTracker(retryTracker, report.command, report.isError);
    // Keep refreshFsmFromCli anchored to ctx.cwd so cross-repo bp3__run calls
    // never clobber state.repoRoot or checkToolCallGuard.
    state = refreshFsmFromCli(ctx.cwd);
    syncUi(ctx);
    if (!report.isError && isNodeFinOutput(report.resultText)) {
      if (inCodemode > 0) {
        pendingNodeFinCompact = true;
      } else {
        triggerCompact(ctx);
      }
    }
  };

  pi.on("session_start", (_event, ctx) => {
    void review?.close();
    review = reviewController(ctx, pi);
    busy = false;
    awaitingInput = false;
    inCodemode = 0;
    pendingNodeFinCompact = false;
    state = refreshFsmFromCli(ctx.cwd);
    syncUi(ctx);
  });

  pi.on("session_shutdown", () => {
    busy = false;
    awaitingInput = false;
    inCodemode = 0;
    pendingNodeFinCompact = false;
    const old = review;
    review = undefined;
    return old?.close();
  });

  pi.on("before_agent_start", (event, ctx) => {
    busy = true;
    review?.replies.beforeStart(event);
    applyFsmSection(
      state.snap,
      event.systemPromptOptions?.sections as Record<string, string> | undefined,
      retryTracker,
    );
    syncUi(ctx);
  });

  pi.on("message_end", event => { review?.replies.messageEnd(event.message); });
  pi.on("agent_settled", (event, ctx) => {
    busy = false;
    awaitingInput = false;
    inCodemode = 0;
    pendingNodeFinCompact = false;
    review?.replies.settled(event.aborted);
    review?.flush();
    syncUi(ctx);
  });

  pi.on("tool_execution_start", (event) => {
    if (event.toolName === "codemode") {
      inCodemode += 1;
    }
  });

  pi.on("tool_call", (event, ctx) => {
    // This gate also covers tools not visible in the model's loadout.
    if (review?.replies.reviewing()) return { block: true, reason: "Review only: answer without tools." };
    const input = (event.input ?? {}) as Record<string, unknown>;
    if (event.toolCallId) {
      pendingInputs.set(event.toolCallId, { ...input });
    }
    if (event.toolName === "bash" && typeof input.command === "string") {
      // Pass active PI_SESSION_ID per-tool-call (direct bash + codemode tools.bash)
      // without mutating global process.env across concurrent installBp3 instances (#110).
      const sid = sanitizeSessionId(ctx.sessionManager?.getSessionId?.());
      if (sid) {
        input.command = injectSessionIdCommand(input.command, sid);
      }
      return;
    }
    if (event.toolName !== "edit" && event.toolName !== "write") return;
    const rawPath = typeof input.path === "string" ? input.path : undefined;
    if (!rawPath || !state.repoRoot) return;

    const canonicalTarget = canonicalizePath(rawPath, ctx.cwd);
    let prevContent: string | undefined;
    let nextContent: string | undefined;
    if (isBlueprintPath(canonicalTarget) && fs.existsSync(canonicalTarget)) {
      try {
        prevContent = fs.readFileSync(canonicalTarget, "utf8");
      } catch (err) {
        const code = fsErrnoCode(err);
        if (code && EXPECTED_FS_ERRNOS.has(code)) {
          prevContent = undefined;
        } else {
          throw err;
        }
      }
      if (prevContent !== undefined) {
        nextContent = computeNextBlueprintContent(event.toolName, input, prevContent);
      }
    }

    const block = checkToolCallGuard(state.snap, {
      toolName: event.toolName,
      canonicalTarget,
      canonicalRepoRoot: state.repoRoot,
      prevContent,
      nextContent,
    });
    if (block) return block;
  });

  pi.on("tool_execution_end", async (event, ctx) => {
    const input = (event.toolCallId ? pendingInputs.get(event.toolCallId) : undefined) ?? {};
    if (event.toolCallId) pendingInputs.delete(event.toolCallId);

    if (event.toolName === "bash" || event.toolName === "edit" || event.toolName === "write") {
      await emitHookEvent({
        harness: "pi",
        event: "tool_execution_end",
        session_id: ctx.sessionManager.getSessionId?.() ?? "",
        cwd: ctx.cwd,
        tool_name: event.toolName,
        tool_input: input,
        tool_error: Boolean(event.isError),
      });
    }

    if (event.toolName === "bash") {
      const cmd = typeof input.command === "string" ? input.command : "";
      if (cmd.includes("bp3")) {
        const resultText = typeof (event as { resultText?: unknown }).resultText === "string"
          ? ((event as { resultText: string }).resultText)
          : JSON.stringify((event as { result?: unknown }).result ?? "");
        await handleBp3Invocation(ctx, {
          command: cmd,
          cwd: ctx.cwd,
          isError: Boolean(event.isError),
          resultText,
        }, false);
      } else {
        retryTracker = updateRetryTracker(retryTracker, cmd, Boolean(event.isError));
      }
    }

    if (event.toolName === "codemode") {
      inCodemode = Math.max(0, inCodemode - 1);
      pruneCodemodeStore(pi, ctx);
      if (inCodemode === 0 && pendingNodeFinCompact) {
        pendingNodeFinCompact = false;
        triggerCompact(ctx);
      }
    }
  });

  pi.registerCommand("bp3", {
    description: "Display live Backpack 3 status, or /bp3 review to manage the current session's review",
    handler: async (args, ctx) => {
      if (args.trim() === "review") {
        await review?.menu(ctx);
        return;
      }
      state = refreshFsmFromCli(ctx.cwd);
      syncUi(ctx);
      const report = formatBp3Report(state.snap);
      if (ctx.hasUI) {
        ctx.ui.notify(report, "info");
      }
    },
  });

  pi.registerTool({
    name: "ask_question",
    label: "Ask Question",
    description: "Ask the owner a structured question with selectable options or freeform input in Pi TUI.",
    parameters: AskQuestionSchema as unknown as Parameters<ExtensionAPI["registerTool"]>[0]["parameters"],
    async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
      awaitingInput = true;
      syncUi(ctx);
      try {
        const res = await runAskQuestion(params as AskQuestionParams, ctx.ui, ctx.hasUI);
        return {
          content: [{ type: "text", text: JSON.stringify(res) }],
          details: res,
        };
      } finally {
        awaitingInput = false;
        syncUi(ctx);
      }
    },
  });
  registerCodemodeBridge(pi, {
    sanitizeSessionId,
    execBp3: opts?.execBp3,
    onBp3Result: (ctx, report) => handleBp3Invocation(ctx, report, true),
  });

  return () => review?.replies;
}
