// Fail-open Pi -> bp3 q hooks bridge. Never blocks a tool, never throws.
import { spawn } from "node:child_process";

export interface PiHookPayload {
  readonly harness: "pi";
  readonly event: "tool_execution_end";
  readonly session_id: string;
  readonly cwd: string;
  readonly tool_name: string;
  readonly tool_input: Record<string, unknown>;
  readonly tool_error: boolean;
}

export type HookExecFn = (jsonInput: string, cwd: string) => Promise<void>;

export function defaultHookExec(jsonInput: string, cwd: string, timeoutMs = 2000): Promise<void> {
  return new Promise((resolve) => {
    let settled = false;
    const done = () => {
      if (!settled) {
        settled = true;
        resolve();
      }
    };
    try {
      const child = spawn("bp3", ["q", "hooks"], {
        cwd,
        stdio: ["pipe", "ignore", "ignore"],
      });
      const timer = setTimeout(() => {
        try { child.kill("SIGKILL"); } catch { /* ignore */ }
        done();
      }, timeoutMs);
      child.on("error", () => { clearTimeout(timer); done(); });
      child.on("close", () => { clearTimeout(timer); done(); });
      child.stdin.on("error", () => { /* ignore EPIPE */ });
      child.stdin.end(jsonInput);
    } catch {
      done();
    }
  });
}

export async function emitHookEvent(
  payload: PiHookPayload,
  execFn: HookExecFn = defaultHookExec,
): Promise<void> {
  try {
    const body = JSON.stringify(payload) + "\n";
    await execFn(body, payload.cwd);
  } catch {
    // Strictly fail-open: hook telemetry must never disrupt tool execution.
  }
}
