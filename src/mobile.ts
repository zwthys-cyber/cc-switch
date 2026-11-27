import { installMobileTransport, validateMobileConnection } from "./lib/mobileTransport";
import "./mobile.css";

const form = document.querySelector<HTMLFormElement>("#mobile-connect-form");
const token = document.querySelector<HTMLInputElement>("#mobile-token");
const error = document.querySelector<HTMLParagraphElement>("#mobile-connect-error");
const host = document.querySelector<HTMLElement>("#mobile-host");
const native = window as Window & { __ccSwitchNativeToken?: string };
const nativeToken = native.__ccSwitchNativeToken;
delete native.__ccSwitchNativeToken;
if (host) host.textContent = window.location.host;

const viewport = window.visualViewport;
if (viewport) {
  const syncHeight = () => {
    if (viewport.scale === 1) {
      document.documentElement.style.setProperty("--mobile-visible-height", `${viewport.height}px`);
    }
  };
  viewport.addEventListener("resize", syncHeight);
  syncHeight();
}

async function connect(secret: string) {
  if (!token || !error || !form) return;
  const button = form.querySelector<HTMLButtonElement>("button[type=submit]");
  if (!button || button.disabled) return;
  button.disabled = true;
  error.hidden = true;
  const original = button.textContent;
  button.textContent = "正在连接…";
  try {
    const sequence = await validateMobileConnection(secret);
    token.value = "";
    installMobileTransport(secret, sequence);
    await import("./main");
  } catch (reason) {
    error.textContent =
      reason instanceof Error ? reason.message : "连接失败，请检查主机。";
    error.hidden = false;
    button.disabled = false;
    button.textContent = original;
  }
}

form?.addEventListener("submit", (event) => {
  event.preventDefault();
  if (token) void connect(token.value.trim());
});
if (nativeToken) void connect(nativeToken);

document.querySelector("#mobile-return")?.addEventListener("click", () => {
  const browser = window as Window & {
    webkit?: { messageHandlers?: { ccSwitchWorkspace?: { postMessage(action: string): void } } };
  };
  browser.webkit?.messageHandlers?.ccSwitchWorkspace?.postMessage("manage");
});
if ("webkit" in window && nativeToken) {
  document.querySelector<HTMLElement>("#mobile-return")?.removeAttribute("hidden");
}
