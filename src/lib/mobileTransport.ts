type Callback = (payload: unknown) => void;
type Args = Record<string, unknown>;
type HostEvent = { sequence: number; event: string; payload: unknown };
type EventBatch = { sequence: number; events: HostEvent[] };
type ChannelMessage = { index: number; message: unknown };
type HostReply = {
  value?: unknown;
  error?: unknown;
  channels?: Record<string, ChannelMessage[]>;
  background?: Record<string, number>;
};

const request = (token: string, path: string, args?: Args) =>
  fetch(`/mobile-api/${path}`, {
    method: args ? "POST" : "GET",
    headers: {
      Authorization: `Bearer ${token}`,
      ...(args ? { "Content-Type": "application/json" } : {}),
    },
    body: args ? JSON.stringify(args) : undefined,
    redirect: "error",
    credentials: "omit",
    cache: "no-store",
  });

export async function validateMobileConnection(token: string): Promise<number> {
  if (!/^[!-~]{32,256}$/.test(token)) {
    throw new Error("请输入主机提供的连接令牌。");
  }
  const response = await request(token, "events");
  if (response.status === 401) throw new Error("连接令牌不正确。");
  if (!response.ok) throw new Error("主机无法连接，请重试。");
  return ((await response.json()) as EventBatch).sequence;
}

export function installMobileTransport(token: string, initialSequence: number) {
  const callbacks = new Map<number, { handler: Callback; once: boolean }>();
  const listeners = new Map<number, { event: string; callback: number }>();
  let nextCallback = 1;
  let nextListener = 1;
  let sequence = initialSequence;

  const unregisterCallback = (id: number) => callbacks.delete(id);
  const runCallback = (id: number, payload: unknown) => {
    const callback = callbacks.get(id);
    if (!callback) return;
    if (callback.once) callbacks.delete(id);
    callback.handler(payload);
  };
  const unregisterListener = (_event: string, id: number) => {
    const registration = listeners.get(id);
    if (registration) callbacks.delete(registration.callback);
    listeners.delete(id);
  };

  async function pollEvents() {
    if (document.visibilityState !== "hidden") {
      try {
        const response = await request(token, `events?after=${sequence}`);
        if (response.status === 401) {
          window.location.reload();
          return;
        }
        if (response.ok) {
          const batch = (await response.json()) as EventBatch;
          sequence = batch.sequence;
          for (const item of batch.events) {
            for (const [id, listener] of listeners) {
              if (listener.event === item.event) {
                runCallback(listener.callback, {
                  event: item.event,
                  id,
                  payload: item.payload,
                });
              }
            }
          }
        }
      } catch {
        // The phone can briefly lose the private network while suspended.
      }
    }
    window.setTimeout(pollEvents, 1300);
  }

  function playMessages(
    id: number,
    messages: ChannelMessage[],
    end: boolean,
  ) {
    messages.sort((first, second) => first.index - second.index);
    for (const message of messages) runCallback(id, message);
    if (end) {
      const index = (messages.at(-1)?.index ?? -1) + 1;
      runCallback(id, { end: true, index });
    }
  }

  const activeChecks = new Map<string, AbortController>();
  async function pollCheck(
    client: number,
    host: number,
    count: number,
    batch: string,
  ) {
    const controller = new AbortController();
    activeChecks.set(batch, controller);
    let received = 0;
    try {
      while (!controller.signal.aborted && received < count) {
        const response = await request(token, `channels/${host}`);
        if (!response.ok || controller.signal.aborted) break;
        const messages = (await response.json()) as ChannelMessage[];
        playMessages(client, messages, false);
        received += messages.length;
        if (received < count) {
          await new Promise((resolve) => window.setTimeout(resolve, 350));
        }
      }
    } catch {
      // The host connection may be interrupted while a check is in progress.
    } finally {
      unregisterCallback(client);
      activeChecks.delete(batch);
    }
  }

  const invoke = async (command: string, args: Args = {}): Promise<unknown> => {
    switch (command) {
      case "plugin:event|listen": {
        const id = nextListener++;
        listeners.set(id, {
          event: String(args.event),
          callback: Number(args.handler),
        });
        return id;
      }
      case "plugin:event|unlisten":
        unregisterListener(String(args.event), Number(args.eventId));
        return null;
      case "plugin:window|is_visible":
      case "plugin:window|is_focused":
        return document.visibilityState !== "hidden";
      case "plugin:window|scale_factor":
        return window.devicePixelRatio;
      case "plugin:webview|set_webview_zoom":
      case "plugin:window|set_decorations":
      case "plugin:log|log":
      case "frontend_log":
        return null;
      case "plugin:dialog|message":
        window.alert(String(args.message ?? ""));
        return null;
      case "open_external": {
        const url = new URL(String(args.url));
        if (!["https:", "http:"].includes(url.protocol)) {
          throw new Error("此链接需要在主机上打开。");
        }
        window.open(url.href, "_blank", "noopener,noreferrer");
        return null;
      }
      case "cancel_mcp_connectivity_checks":
        activeChecks.get(String(args.batchId))?.abort();
        break;
    }

    const response = await request(token, "invoke", {
      command,
      args: args ?? {},
    });
    if (response.status === 401) throw new Error("连接已失效，请重新登录。");
    const body = (await response.json()) as HostReply;
    if (!response.ok) throw body.error ?? "主机未能完成此操作。";
    for (const [id, messages] of Object.entries(body.channels ?? {})) {
      playMessages(Number(id), messages, true);
    }
    if (typeof body.value === "string") {
      for (const [id, host] of Object.entries(body.background ?? {})) {
        const count = Array.isArray(args.serverIds) ? args.serverIds.length : 0;
        void pollCheck(Number(id), host, count, body.value);
      }
    }
    return body.value;
  };

  Object.defineProperty(window, "__TAURI_INTERNALS__", {
    value: {
      metadata: {
        currentWindow: { label: "main" },
        currentWebview: { label: "main", windowLabel: "main" },
      },
      invoke,
      transformCallback(handler: Callback, once = false) {
        const id = nextCallback++;
        callbacks.set(id, { handler, once });
        return id;
      },
      runCallback,
      unregisterCallback,
    },
  });
  Object.defineProperty(window, "__TAURI_EVENT_PLUGIN_INTERNALS__", {
    value: { unregisterListener },
  });
  void pollEvents();
}
