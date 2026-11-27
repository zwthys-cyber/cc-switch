import { useState, type ComponentProps } from "react";
import * as Dialog from "@radix-ui/react-dialog";
import { ChartColumn, Ellipsis, History, Layers, MessageCircle, X } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Sidebar } from "./Sidebar";
import { APP_DISPLAY_NAME } from "./AppGlyph";
import { isAppPage } from "@/lib/navigation";
import { manageMobileConnection } from "@/lib/mobileChat";

type Props = ComponentProps<typeof Sidebar>;

export function MobileNavigation(props: Props) {
  const [open, setOpen] = useState(false);
  const { t } = useTranslation();
  const providerPage = isAppPage(props.view);

  return (
    <Dialog.Root open={open} onOpenChange={setOpen}>
      <nav className="mobile-workspace-nav grid shrink-0 grid-cols-5 border-t border-border bg-sidebar" aria-label={t("nav.mainLabel")}>
        <Dialog.Trigger asChild>
          <button type="button" className="mobile-tab" aria-current={providerPage ? "page" : undefined}>
            <Layers size={20} aria-hidden="true" />
            <span>{APP_DISPLAY_NAME[props.activeApp]}</span>
          </button>
        </Dialog.Trigger>
        <button type="button" className="mobile-tab" onClick={() => props.onSelectPage("mobileChat")} aria-current={props.view === "mobileChat" ? "page" : undefined}>
          <MessageCircle size={20} aria-hidden="true" />
          <span>{t("nav.mobileChat", { defaultValue: "Chat" })}</span>
        </button>
        <button type="button" className="mobile-tab" onClick={() => props.onSelectPage("usage")} aria-current={props.view === "usage" ? "page" : undefined}>
          <ChartColumn size={20} aria-hidden="true" />
          <span>{t("nav.usage")}</span>
        </button>
        <button type="button" className="mobile-tab" onClick={() => props.onSelectPage("sessions")} aria-current={props.view === "sessions" ? "page" : undefined}>
          <History size={20} aria-hidden="true" />
          <span>{t("nav.sessions")}</span>
        </button>
        <Dialog.Trigger asChild>
          <button type="button" className="mobile-tab" aria-current={!providerPage && !["usage", "sessions", "mobileChat"].includes(props.view) ? "page" : undefined}>
            <Ellipsis size={20} aria-hidden="true" />
            <span>{t("common.more", { defaultValue: "More" })}</span>
          </button>
        </Dialog.Trigger>
      </nav>
      <Dialog.Portal>
        <Dialog.Overlay className="fixed inset-0 z-[80] bg-overlay" />
        <Dialog.Content className="mobile-navigation-sheet fixed inset-x-0 bottom-0 z-[81] mx-auto flex flex-col overflow-hidden rounded-t-[20px] border border-border bg-sidebar text-fg-1 shadow-v7-lg" aria-describedby={undefined}>
          <header className="flex items-center justify-between border-b border-border px-4">
            <Dialog.Title className="text-title">{t("nav.mainLabel")}</Dialog.Title>
            <Dialog.Close className="grid h-11 w-11 place-content-center" aria-label={t("common.close", { defaultValue: "Close" })}>
              <X size={20} aria-hidden="true" />
            </Dialog.Close>
          </header>
          <div className="min-h-0 flex-1 overflow-hidden">
            <Sidebar
              {...props}
              mobile
              onSelectApp={(app) => {
                setOpen(false);
                props.onSelectApp(app);
              }}
              onSelectPage={(page) => {
                props.onSelectPage(page);
                if (page !== "settings") setOpen(false);
              }}
              onSelectSettingsSection={(section) => {
                setOpen(false);
                props.onSelectSettingsSection(section);
              }}
            />
          </div>
          <button type="button" className="min-h-11 border-t border-border text-sm text-fg-2" onClick={manageMobileConnection}>
            {t("nav.mobileConnection", { defaultValue: "Connection settings" })}
          </button>
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
}
