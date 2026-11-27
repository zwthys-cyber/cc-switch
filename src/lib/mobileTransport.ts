import { connectMobileChat } from "./mobileChat";

type Callback = (payload: unknown) => void;
type Args = Record<string, unknown>;
type HostEvent = { sequence: number; event: string; payload: unknown };
type EventBatch = { sequence: number; events: HostEvent[]; platform: string };
type ChannelMessage = { index: number; message: unknown };
type HostReply = {
  value?: unknown;
  error?: unknown;
  channels?: Record<string, ChannelMessage[]>;
  background?: Record<string, number>;
};

function chooseFile(accept: string): Promise<File | null> {
  return new Promise((resolve) => {
    const input = document.createElement("input");
    input.type = "file";
    input.accept = accept;
    input.hidden = true;
    const finish = () => {
      resolve(input.files?.[0] ?? null);
      input.remove();
    };
    input.addEventListener("change", finish, { once: true });
    input.addEventListener("cancel", finish, { once: true });
    document.body.append(input);
    input.click();
  });
}

function download(file: Blob, fileName: string) {
  const url = URL.createObjectURL(file);
  const link = document.createElement("a");
  link.href = url;
  link.download = fileName;
  document.body.append(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 30000);
}

const request = (token: string, path: string, args?: Args, signal?: AbortSignal) =>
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
    signal,
  });

export async function validateMobileConnection(token: string): Promise<number> {
  if (!/^[!-~]{32,256}$/.test(token)) {
    throw new Error("请输入主机提供的连接令牌。");
  }
  const controller = new AbortController();
  const timer = window.setTimeout(() => controller.abort(), 15000);
  try {
    const response = await request(token, "events", undefined, controller.signal);
    if (response.status === 401) throw new Error("连接令牌不正确。");
    if (!response.ok) throw new Error("主机无法连接，请重试。");
    const settings = (await response.json()) as EventBatch;
    document.documentElement.dataset.mobileHost = settings.platform;
    return settings.sequence;
  } catch (error) {
    if (controller.signal.aborted) throw new Error("连接主机超时，请重试。");
    if (error instanceof TypeError) throw new Error("主机无法连接，请重试。");
    throw error;
  } finally {
    window.clearTimeout(timer);
  }
}

export function installMobileTransport(token: string, initialSequence: number) {
  connectMobileChat(token);
  const callbacks = new Map<number, { handler: Callback; once: boolean }>();
  const listeners = new Map<number, { event: string; callback: number }>();
  let nextCallback = 1;
  let nextListener = 1;
  let sequence = initialSequence;
  const chosenFiles = new Map<string, File>();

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
        if (typeof args.value === "number" && Number.isFinite(args.value)) {
          document.documentElement.style.setProperty("--mobile-zoom", String(args.value));
        }
        return null;
      case "plugin:window|set_decorations":
      case "plugin:log|log":
      case "frontend_log":
      case "tray_app_page_seen":
      case "take_tray_navigation":
        return null;
      case "plugin:process|exit":
        window.location.reload();
        return null;
      case "plugin:dialog|message":
        window.alert(String(args.message ?? ""));
        return null;
      case "copy_text_to_clipboard":
        await navigator.clipboard.writeText(String(args.text ?? ""));
        return null;
      case "pick_directory":
        return window.prompt("输入主机上的目录路径", String(args.defaultPath ?? ""))?.trim() || null;
      case "open_file_dialog":
      case "open_zip_file_dialog": {
        const kind = command === "open_file_dialog" ? "sql" : "zip";
        const file = await chooseFile(kind === "sql" ? ".sql" : ".zip,.skill");
        if (!file) return null;
        if (file.size > 8 * 1024 * 1024) throw new Error("文件超过 8 MB。");
        chosenFiles.set(kind, file);
        return file.name;
      }
      case "import_config_from_file":
      case "install_skills_from_zip": {
        const kind = command === "import_config_from_file" ? "sql" : "zip";
        const file = chosenFiles.get(kind);
        if (!file || file.name !== args.filePath) throw new Error("请重新选择文件。");
        const query = typeof args.currentApp === "string" ? `?app=${encodeURIComponent(args.currentApp)}` : "";
        const response = await fetch(`/mobile-api/files/${kind}${query}`, {
          method: "POST",
          headers: { Authorization: `Bearer ${token}` },
          body: file,
          redirect: "error",
          credentials: "omit",
          cache: "no-store",
        });
        const reply = (await response.json()) as HostReply;
        if (!response.ok) throw reply.error ?? "导入失败。";
        chosenFiles.delete(kind);
        return reply.value;
      }
      case "save_file_dialog":
        return String(args.defaultName ?? "cc-switch.sql");
      case "export_config_to_file": {
        const response = await request(token, "files/config");
        if (!response.ok) throw new Error("主机未能导出配置。");
        const filePath = String(args.filePath ?? "cc-switch.sql");
        download(await response.blob(), filePath);
        return { success: true, filePath };
      }
      case "export_session_markdown": {
        const fileName = String(args.defaultName ?? "session.md");
        download(new Blob([String(args.content ?? "")], { type: "text/markdown" }), fileName);
        return fileName;
      }
      case "open_external": {
        const url = new URL(String(args.url));
        if (!["https:", "http:", "mailto:"].includes(url.protocol)) {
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
