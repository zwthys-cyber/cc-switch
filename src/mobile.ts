import { installMobileTransport, validateMobileConnection } from "./lib/mobileTransport";
import "./mobile.css";

const form = document.querySelector<HTMLFormElement>("#mobile-connect-form");
const token = document.querySelector<HTMLInputElement>("#mobile-token");
const error = document.querySelector<HTMLParagraphElement>("#mobile-connect-error");
const host = document.querySelector<HTMLElement>("#mobile-host");
const launch = document.querySelector<HTMLElement>("#mobile-launch");
const launchStatus = document.querySelector<HTMLElement>("#mobile-launch-status");
const launchRecovery = document.querySelector<HTMLElement>("#mobile-launch-recovery");
const launchError = document.querySelector<HTMLElement>("#mobile-launch-error");
const returnButton = document.querySelector<HTMLButtonElement>("#mobile-return");
const native = window as Window & {
  __ccSwitchNativeToken?: string;
  webkit?: { messageHandlers?: { ccSwitchWorkspace?: { postMessage(action: string): void } } };
};
const nativeToken = native.__ccSwitchNativeToken;
delete native.__ccSwitchNativeToken;
const bridge = native.webkit?.messageHandlers?.ccSwitchWorkspace;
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
    await openWorkspace(secret);
    token.value = "";
  } catch (reason) {
    error.textContent =
      reason instanceof Error ? reason.message : "连接失败，请检查主机。";
    error.hidden = false;
    button.disabled = false;
    button.textContent = original;
  }
}

async function openWorkspace(secret: string) {
  const sequence = await validateMobileConnection(secret);
  installMobileTransport(secret, sequence);
  await import("./main");
}

async function openFromApp() {
  try {
    if (!nativeToken) throw new Error("未收到连接令牌，请返回连接设置。");
    await openWorkspace(nativeToken);
  } catch (reason) {
    if (launchStatus) launchStatus.hidden = true;
    if (launchError) launchError.textContent =
      reason instanceof Error ? reason.message : "打开工作台失败，请重试。";
    if (launchRecovery) launchRecovery.hidden = false;
    if (returnButton) returnButton.hidden = !bridge;
  }
}

form?.addEventListener("submit", (event) => {
  event.preventDefault();
  if (token) void connect(token.value.trim());
});
returnButton?.addEventListener("click", () => bridge?.postMessage("manage"));
document.querySelector("#mobile-retry")?.addEventListener("click", () => {
  window.location.reload();
});

if (bridge || nativeToken !== undefined) {
  void openFromApp();
} else {
  if (launch) launch.hidden = true;
  if (form) form.hidden = false;
}
