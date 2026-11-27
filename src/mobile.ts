import { installMobileTransport, validateMobileConnection } from "./lib/mobileTransport";
import "./mobile.css";

const form = document.querySelector<HTMLFormElement>("#mobile-connect-form");
const token = document.querySelector<HTMLInputElement>("#mobile-token");
const error = document.querySelector<HTMLParagraphElement>("#mobile-connect-error");

form?.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (!token || !error || !form) return;
  const button = form.querySelector<HTMLButtonElement>("button");
  if (!button) return;
  button.disabled = true;
  error.hidden = true;
  try {
    const secret = token.value.trim();
    const sequence = await validateMobileConnection(secret);
    token.value = "";
    installMobileTransport(secret, sequence);
    await import("./main");
  } catch (reason) {
    error.textContent =
      reason instanceof Error ? reason.message : "连接失败，请检查主机。";
    error.hidden = false;
    button.disabled = false;
  }
});
