// Structured ask_question tool over Pi ctx.ui (select/input) with headless safety.

export interface AskOption {
  readonly label: string;
  readonly description?: string;
}

export interface AskQuestionParams {
  readonly prompt: string;
  readonly options?: readonly AskOption[];
  readonly allow_freeform?: boolean;
}

export type AskQuestionResult =
  | { readonly answered: true; readonly selection: string; readonly freeform?: string }
  | { readonly answered: false; readonly reason: "canceled" | "headless" };

export interface AskUi {
  select(title: string, options: string[]): Promise<string | undefined>;
  input(title: string, placeholder?: string): Promise<string | undefined>;
}

const OTHER_OPTION = "Other (type freeform)...";

export async function runAskQuestion(
  params: AskQuestionParams,
  ui: AskUi,
  hasUI: boolean,
): Promise<AskQuestionResult> {
  if (!hasUI) {
    return { answered: false, reason: "headless" };
  }

  const options = params.options ?? [];
  if (options.length === 0) {
    const text = await ui.input(params.prompt);
    const trimmed = typeof text === "string" ? text.trim() : "";
    if (!trimmed) return { answered: false, reason: "canceled" };
    return { answered: true, selection: trimmed, freeform: trimmed };
  }

  const allowFreeform = params.allow_freeform !== false;
  const displayToLabel = new Map<string, string>();
  const displayChoices: string[] = [];
  for (const opt of options) {
    const display = opt.description ? `${opt.label} — ${opt.description}` : opt.label;
    displayToLabel.set(display, opt.label);
    displayChoices.push(display);
  }
  if (allowFreeform) {
    displayChoices.push(OTHER_OPTION);
  }

  const picked = await ui.select(params.prompt, displayChoices);
  if (picked === undefined) {
    return { answered: false, reason: "canceled" };
  }
  if (allowFreeform && picked === OTHER_OPTION) {
    const text = await ui.input(params.prompt);
    const trimmed = typeof text === "string" ? text.trim() : "";
    if (!trimmed) return { answered: false, reason: "canceled" };
    return { answered: true, selection: trimmed, freeform: trimmed };
  }

  const label = displayToLabel.get(picked) ?? picked;
  return { answered: true, selection: label };
}
