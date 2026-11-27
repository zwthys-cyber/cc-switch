import { useEffect, useRef, useState, type FormEvent } from "react";
import { useQuery } from "@tanstack/react-query";
import { ArrowUp, ChevronDown, History, MessageCircle, Plus, Square } from "lucide-react";
import { fetchCodexOauthModels } from "@/lib/api/model-fetch";
import { mobileFeedback, sendMobileChat, type ChatMessage } from "@/lib/mobileChat";

const HISTORY_KEY = "cc-switch-mobile-chats-v1";
const MAX_THREADS = 12;
const MAX_MESSAGES = 40;
const MESSAGE_BYTES = 16 * 1024;
const CONTEXT_BYTES = 64 * 1024;
const bytes = (text: string) => new TextEncoder().encode(text).byteLength;

interface ChatThread {
  id: string;
  model: string;
  messages: ChatMessage[];
}

function readHistory(): ChatThread[] {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(HISTORY_KEY) ?? "[]");
    if (Array.isArray(value)) return value.slice(0, MAX_THREADS);
  } catch {
    // Private browsing may disable or clear device history.
  }
  return [];
}

function recentContext(messages: ChatMessage[]): ChatMessage[] {
  let start = messages.length - 1;
  let total = bytes(messages[start].text);
  while (start >= 2 && messages.length - start + 2 <= MAX_MESSAGES) {
    const pair = bytes(messages[start - 1].text) + bytes(messages[start - 2].text);
    if (total + pair > CONTEXT_BYTES) break;
    total += pair;
    start -= 2;
  }
  return messages.slice(start);
}

export function ChatPage({ onOpenAccounts }: { onOpenAccounts: () => void }) {
  const [threads, setThreads] = useState(readHistory);
  const [selectedId, setSelectedId] = useState(() => threads[0]?.id ?? "");
  const [choice, setChoice] = useState("");
  const [draft, setDraft] = useState("");
  const [historyOpen, setHistoryOpen] = useState(false);
  const [pending, setPending] = useState<ChatMessage | null>(null);
  const [partial, setPartial] = useState("");
  const [error, setError] = useState("");
  const active = useRef<AbortController | null>(null);
  const scroller = useRef<HTMLDivElement>(null);
  const stickToBottom = useRef(true);
  const { data, error: modelError, isLoading, refetch } = useQuery({
    queryKey: ["mobile-chat-codex-models"],
    queryFn: () => fetchCodexOauthModels(),
    retry: false,
    staleTime: 300_000,
  });
  const models = (data ?? []).map((model) => model.id).filter((id) => /^gpt-[0-9]/.test(id));
  const thread = threads.find((item) => item.id === selectedId);
  const messages = thread?.messages ?? [];
  const preferred = choice || thread?.model || "";
  const model = models.includes(preferred)
    ? preferred
    : models.find((id) => id === "gpt-6.2-sol") ?? models[0] ?? "";

  useEffect(() => {
    try {
      localStorage.setItem(HISTORY_KEY, JSON.stringify(threads));
    } catch {
      // Continue the current conversation when storage is full or disabled.
    }
  }, [threads]);
  useEffect(() => () => active.current?.abort(), []);
  useEffect(() => {
    const node = scroller.current;
    if (node && stickToBottom.current) node.scrollTop = node.scrollHeight;
  }, [messages, partial, pending]);

  function showThread(id: string) {
    stickToBottom.current = true;
    setSelectedId(id);
    setChoice("");
    setHistoryOpen(false);
    setDraft("");
    setPartial("");
    setError("");
  }

  async function send(event: FormEvent) {
    event.preventDefault();
    const text = draft.trim();
    if (!text || !model || active.current) return;
    if (bytes(text) > MESSAGE_BYTES) {
      setError("这条消息太长，请缩短后再试。");
      return;
    }
    const controller = new AbortController();
    active.current = controller;
    stickToBottom.current = true;
    const id = selectedId || crypto.randomUUID();
    const user: ChatMessage = { role: "user", text };
    setPending(user);
    setPartial("");
    setError("");
    setDraft("");
    mobileFeedback("send");
    let answer = "";
    try {
      await sendMobileChat(model, recentContext([...messages, user]), (delta) => {
        answer += delta;
        if (bytes(answer) > MESSAGE_BYTES) {
          controller.abort();
          throw new Error("回复超过长度上限，请让模型简短回答。");
        }
        setPartial(answer);
      }, controller.signal);
      if (!answer.trim()) throw new Error("Codex 未返回正文，请重试。");
      const assistant: ChatMessage = { role: "assistant", text: answer };
      setThreads((old) => [
        { id, model, messages: [...messages, user, assistant].slice(-MAX_MESSAGES) },
        ...old.filter((item) => item.id !== id),
      ].slice(0, MAX_THREADS));
      setSelectedId(id);
      mobileFeedback("complete");
    } catch (reason) {
      setDraft(text);
      if (!controller.signal.aborted || reason instanceof Error && reason.name !== "AbortError") {
        setError(reason instanceof Error ? reason.message : "发送失败，请重试。");
        mobileFeedback("error");
      }
    } finally {
      active.current = null;
      setPending(null);
      setPartial("");
    }
  }

  return (
    <section className="mobile-chat" id="main-content" aria-label="Codex 对话">
      <header className="mobile-chat-header">
        <div className="mobile-chat-title">
          <MessageCircle size={21} aria-hidden="true" />
          <h1>Codex 对话</h1>
        </div>
        <label className="mobile-chat-model">
          <select aria-label="对话模型" value={model} disabled={!model || Boolean(pending)} onChange={(event) => setChoice(event.target.value)}>
            {model ? models.map((id) => <option key={id} value={id}>{id}</option>) : <option value="">等待模型</option>}
          </select>
          <ChevronDown size={14} aria-hidden="true" />
        </label>
        <div className="mobile-chat-tools">
          <button type="button" disabled={Boolean(pending)} onClick={() => showThread("")}>
            <Plus size={16} aria-hidden="true" /> 新对话
          </button>
          <button type="button" disabled={!threads.length || Boolean(pending)} aria-expanded={historyOpen} onClick={() => setHistoryOpen(!historyOpen)}>
            <History size={16} aria-hidden="true" /> 历史
          </button>
        </div>
      </header>
      {historyOpen && (
        <ul className="mobile-chat-history" aria-label="对话历史">
          {threads.map((item) => (
            <li key={item.id}>
              <button type="button" onClick={() => showThread(item.id)} aria-current={item.id === selectedId ? "true" : undefined}>
                <span>{item.messages[0]?.text || "空对话"}</span>
                <small>{item.model}</small>
              </button>
            </li>
          ))}
        </ul>
      )}
      <div className="mobile-chat-scroll" ref={scroller} onScroll={(event) => {
        const node = event.currentTarget;
        stickToBottom.current = node.scrollHeight - node.scrollTop - node.clientHeight < 64;
      }}>
        {!messages.length && !pending && (
          <div className="mobile-chat-empty">
            <MessageCircle size={28} aria-hidden="true" />
            <strong>{isLoading ? "正在获取模型…" : model ? "开始一段对话" : "尚无可用模型"}</strong>
            <p>{model ? "使用授权中心的默认 ChatGPT 账号，历史保存在这台设备。" : "请在授权中心连接 ChatGPT 账号，然后重新获取模型。"}</p>
            {modelError && <div><button onClick={onOpenAccounts}>打开授权中心</button><button onClick={() => void refetch()}>重试</button></div>}
          </div>
        )}
        {[...messages, ...(pending ? [pending] : [])].map((message, index) => (
          <article key={index} data-role={message.role} className="mobile-chat-message">
            <span>{message.role === "user" ? "你" : "Codex"}</span>
            <p>{message.text}</p>
          </article>
        ))}
        {pending && (
          <article data-role="assistant" className="mobile-chat-message" aria-busy="true">
            <span>Codex</span>
            <p>{partial || "正在回复…"}</p>
          </article>
        )}
      </div>
      <form className="mobile-chat-compose" onSubmit={send}>
        {error && <p className="mobile-chat-error" role="alert">{error}</p>}
        <div>
          <textarea aria-label="输入消息" placeholder="输入消息…" rows={2} value={draft} onChange={(event) => setDraft(event.target.value)} />
          {pending
            ? <button type="button" aria-label="停止回复" onClick={() => active.current?.abort()}><Square size={19} aria-hidden="true" /></button>
            : <button type="submit" aria-label="发送消息" disabled={!draft.trim() || !model}><ArrowUp size={21} aria-hidden="true" /></button>}
        </div>
      </form>
    </section>
  );
}
