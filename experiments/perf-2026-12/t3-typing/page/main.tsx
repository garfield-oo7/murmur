// Mounts T3 Code's real message box (ComposerPromptEditorTiptap) for typing experiments.
// The parent below reproduces how ChatComposer feeds it: the prompt lives in a zustand store
// (flushed synchronously), the caret in React state (flushed later), and the suggestion trigger
// in T3's own hook. ChatComposer itself is not mounted; `renderCost` stands in for its render time.
import "~/i18n/initializeI18n";
import "~/index.css";
import { GTProvider } from "gt-react";
import { StrictMode, useEffect, useRef, useState, type ReactNode } from "react";
import { createRoot } from "react-dom/client";
import { createMemoryHistory, createRootRoute, createRouter, RouterProvider } from "@tanstack/react-router";
import { create } from "zustand";
import {
  ComposerPromptEditorTiptap,
  type ComposerPromptEditorHandle,
} from "~/components/ComposerPromptEditorTiptap";
import { EMPTY_COMPOSER_CONTEXT_RECORDS } from "~/components/composerContextPresentation";
import { useComposerTriggerState } from "~/components/chat/useComposerTriggerState";
import { useStableCallback } from "~/hooks/useStableCallback";
import {
  clampCollapsedComposerCursor,
  collapseExpandedComposerCursor,
  detectComposerTrigger,
} from "~/composer-logic";

const usePrompt = create<{ prompt: string; set: (prompt: string) => void }>((set) => ({
  prompt: "",
  set: (prompt) => set({ prompt }),
}));

const SKILLS = [{ name: "review", path: "/skills/review/SKILL.md", enabled: true }];
const settings = { rich: true, renderCost: 0, key: 0, tick: 0 };
let refresh = () => {};
const seen = { menus: [] as string[], sends: 0, roots: 0, changes: 0 };

function burn(ms: number) {
  const end = performance.now() + ms;
  while (performance.now() < end);
}

function Composer() {
  const prompt = usePrompt((state) => state.prompt);
  const setStorePrompt = usePrompt((state) => state.set);
  const promptRef = useRef(prompt);
  const editorRef = useRef<ComposerPromptEditorHandle>(null);
  const [cursor, setCursor] = useState(() =>
    collapseExpandedComposerCursor(prompt, prompt.length),
  );
  const reported = useRef({ prompt: "", cursor: -1 });
  const { trigger, setTrigger, followCaret, resetTrigger } = useComposerTriggerState(() =>
    detectComposerTrigger(prompt, prompt.length),
  );
  useEffect(() => {
    if (promptRef.current === "" && prompt !== "") {
      setCursor(collapseExpandedComposerCursor(prompt, prompt.length));
      resetTrigger(detectComposerTrigger(prompt, prompt.length));
    }
    promptRef.current = prompt;
  }, [prompt, resetTrigger]);
  const bounded =
    reported.current.prompt === prompt && reported.current.cursor === cursor
      ? cursor
      : clampCollapsedComposerCursor(prompt, cursor);
  if (bounded !== cursor) setCursor(bounded);
  burn(settings.renderCost);
  if (trigger && seen.menus.at(-1) !== trigger.kind) seen.menus.push(trigger.kind);
  const onChange = useStableCallback(
    (
      value: string,
      nextCursor: number,
      expandedCursor: number,
      besideChip: boolean,
      _ids: string[],
      textChanged: boolean,
    ) => {
      seen.changes++;
      const next = besideChip ? null : detectComposerTrigger(value, expandedCursor);
      promptRef.current = value;
      setStorePrompt(value);
      reported.current = { prompt: value, cursor: nextCursor };
      setCursor(nextCursor);
      (textChanged ? setTrigger : followCaret)(next);
    },
  );
  return (
    <div data-menu={trigger?.kind ?? ""}>
      <ComposerPromptEditorTiptap
        draftKey={`draft-${settings.key}`}
        ariaLabel="Message"
        suggestionListId="suggestions"
        editorRef={editorRef}
        value={prompt}
        cursor={cursor}
        richTextEnabled={settings.rich}
        contextRecords={EMPTY_COMPOSER_CONTEXT_RECORDS}
        skills={SKILLS}
        disabled={false}
        placeholder="Ask anything"
        onChange={onChange}
        onPaste={() => {}}
        onCommandKeyDown={(key) => {
          if (key === "Enter") seen.sends++;
          return key === "Enter";
        }}
      />
    </div>
  );
}

function Page(): ReactNode {
  const [, bump] = useState(0);
  refresh = () => bump((n) => n + 1);
  return (
    <div style={{ width: 640, padding: 12 }}>
      <Composer key={settings.key} />
      <input id="other" aria-label="Other field" />
      <input id="secret" type="password" aria-label="Password" />
    </div>
  );
}

const box = () => document.querySelector<HTMLElement & { editor: any }>(".composer-tiptap")!;
const wait = (ms: number) => new Promise((done) => setTimeout(done, ms));
let streaming = 0;

const api = {
  /** Remounts the message box with `text`, the caret `fromEnd` UTF-16 units before its end. */
  async reset(text: string, options: Partial<typeof settings> & { fromEnd?: number } = {}) {
    const { fromEnd = 0, ...rest } = options;
    Object.assign(settings, { rich: true, renderCost: 0, ...rest });
    settings.key++;
    usePrompt.getState().set(text);
    seen.menus = [];
    seen.sends = 0;
    seen.changes = 0;
    refresh();
    for (let i = 0; i < 200 && !(box() && api.value() === text); i++) await wait(5);
    await wait(20);
    const { editor } = box();
    editor.commands.focus("end");
    if (fromEnd) editor.commands.setTextSelection(editor.state.selection.from - fromEnd);
    await wait(20);
    (box() as any).__first = true;
    return api.read();
  },
  value: () => usePrompt.getState().prompt,
  /** The box's own text and caret, and the value React holds. */
  read() {
    const dom = box();
    const { state } = dom.editor;
    return {
      value: api.value(),
      text: state.doc.textBetween(0, state.doc.content.size, "\n", "\uFFFC"),
      before: state.doc.textBetween(0, state.selection.from, "\n", "\uFFFC"),
      selected: state.selection.to - state.selection.from,
      sameRoot: (dom as any).__first === true,
      focused: document.activeElement === dom,
      menu: document.querySelector<HTMLElement>("[data-menu]")!.dataset.menu,
      menus: [...seen.menus],
      sends: seen.sends,
      changes: seen.changes,
      html: dom.innerHTML,
    };
  },
  undo: () => box().editor.commands.undo(),
  focusOther: (id: string) => document.getElementById(id)!.focus(),
  otherValue: (id: string) => (document.getElementById(id) as HTMLInputElement).value,
  /** Re-renders the whole page every `every` ms, as a streaming answer does. 0 stops. */
  stream(every: number) {
    clearInterval(streaming);
    if (every) streaming = window.setInterval(() => refresh(), every);
  },
  /** Blocks the page's main thread now and again, as a long task does. */
  jank(every: number, ms: number) {
    clearInterval((api as any).janking);
    if (every) (api as any).janking = window.setInterval(() => burn(ms), every);
  },
  log: [] as string[],
  watch() {
    const names = ["keydown", "keypress", "beforeinput", "input", "paste", "compositionstart", "keyup"];
    for (const name of names)
      document.addEventListener(
        name,
        (event: any) => {
          api.log.push(
            `${name} ${event.keyCode ?? ""} ${event.inputType ?? ""} ${(event.data ?? event.key ?? "").length}`,
          );
        },
        true,
      );
  },
};
(window as any).harness = api;

const router = createRouter({
  routeTree: createRootRoute({ component: Page }),
  history: createMemoryHistory({ initialEntries: ["/"] }),
});
createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <GTProvider>
      <RouterProvider router={router as any} />
    </GTProvider>
  </StrictMode>,
);
