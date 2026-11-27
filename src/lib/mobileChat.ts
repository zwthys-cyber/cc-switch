export interface ChatMessage {
  role: "user" | "assistant";
  text: string;
}

export type ChatTransport = (
  model: string,
  messages: ChatMessage[],
  onDelta: (text: string) => void,
  signal: AbortSignal,
) => Promise<void>;

export let sendMobileChat: ChatTransport = async () => {
  throw new Error("连接工作台后即可发起对话。");
};

const actionBridge = () =>
  (window as Window & {
    webkit?: { messageHandlers?: { ccSwitchWorkspace?: { postMessage(action: string): void } } };
  }).webkit?.messageHandlers?.ccSwitchWorkspace;

export function mobileFeedback(action: "send" | "complete" | "error") {
  actionBridge()?.postMessage(action);
}

export function manageMobileConnection() {
  const bridge = actionBridge();
  if (bridge) bridge.postMessage("manage");
  else window.location.reload();
}

export function connectMobileChat(token: string) {
  sendMobileChat = async (model, messages, onDelta, signal) => {
    const response = await fetch("/mobile-api/chat", {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ model, messages }),
      redirect: "error",
      credentials: "omit",
      cache: "no-store",
      signal,
    });
    if (!response.ok || !response.body) {
      const details = await response.json().catch(() => null) as { error?: string; upstreamStatus?: number } | null;
      const message = response.status === 401 || response.status === 412
        ? "连接或账号授权已失效，请检查连接设置和授权中心。"
        : response.status === 429 || details?.upstreamStatus === 429
          ? "请求过多或额度已用完，请稍后再试。"
          : details?.upstreamStatus
            ? `Codex 未接受这条请求（${details.upstreamStatus}），请检查账号和模型。`
            : "主机未能发起对话，请重试。";
      throw new Error(message);
    }
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    try {
      while (true) {
        const { value, done } = await reader.read();
        if (done) throw new Error("回复中断，请重试。");
        buffer += decoder.decode(value, { stream: true });
        const events = buffer.split(/\r?\n\r?\n/);
        buffer = events.pop() ?? "";
        for (const event of events) {
          const lines = event.split(/\r?\n/);
          const type = lines.find((line) => line.startsWith("event:"))?.slice(6).trim();
          const data = lines.find((line) => line.startsWith("data:"))?.slice(5).trimStart();
          if (type === "delta" && data) {
            const delta: unknown = JSON.parse(data);
            if (typeof delta === "string") onDelta(delta);
          } else if (type === "done") {
            return;
          } else if (type === "error") {
            throw new Error("Codex 未完成回复，请重试。");
          }
        }
      }
    } finally {
      await reader.cancel().catch(() => {});
      reader.releaseLock();
    }
  };
}
