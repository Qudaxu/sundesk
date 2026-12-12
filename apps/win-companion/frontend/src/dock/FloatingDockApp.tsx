import { fileSendAvailability } from '../hostLicense';
import { useEffect, useLayoutEffect, useRef, useState, type DragEvent } from 'react';
import { AppWindow, ChevronLeft, Clipboard, Keyboard, Monitor, Power, Settings, SlidersHorizontal } from 'lucide-react';
import {
  browserPreviewState, disconnectRemote, dockResize, isInsideWebView, onDockFileToast,
  onState, refreshRemoteControlState, requestState, sendDroppedFiles, switchToWindows,
  type DownloadItem,
} from '../bridge';
import { CollapsedStrip } from './CollapsedStrip';
import { DisplayPanel } from './DisplayPanel';
import { FilesPanel } from './FilesPanel';
import { KeymapPanel } from './KeymapPanel';
import { SessionPanel } from './SessionPanel';
import { ToastNotify } from './ToastNotify';
import { hasDroppedDirectory } from './dockHelpers';
import { LanReturnBanner } from '../LanReturnBanner';
import { useLanguage } from '../i18n';

const itemDefs = [
  { id: 'display', en: 'Display', zh: '显示屏幕', icon: Monitor },
  { id: 'quality', en: 'Quality', zh: '画质', icon: SlidersHorizontal },
  { id: 'keymap', en: 'Keymap', zh: '键位', icon: Keyboard },
  { id: 'files', en: 'Files & Clipboard', zh: '文件与剪贴板', icon: Clipboard },
  { id: 'session', en: 'Session', zh: '会话', icon: Settings },
] as const;
type Panel = (typeof itemDefs)[number]['id'];

export default function FloatingDockApp() {
  const { t } = useLanguage();
  const [state, setState] = useState(browserPreviewState);
  const [revealed, setRevealed] = useState(false);
  const [open, setOpen] = useState(false);
  const [panel, setPanel] = useState<Panel | null>(null);
  const [toast, setToast] = useState<DownloadItem | null>(null);
  const [toastHovered, setToastHovered] = useState(false);
  const [unread, setUnread] = useState(false);
  const [folderNotice, setFolderNotice] = useState(false);
  const [proDropNotice, setProDropNotice] = useState(false);
  const [lanBannerDismissed, setLanBannerDismissed] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const dragging = useRef(false);
  const hideTimer = useRef<number | undefined>(undefined);
  const hoverTimer = useRef<number | undefined>(undefined);
  const visibleSession = !isInsideWebView() ||
    (state.dock_enabled && state.moonlight_streaming && state.moonlight_focused && !state.moonlight_minimized);

  const close = () => {
    window.clearTimeout(hideTimer.current);
    window.clearTimeout(hoverTimer.current);
    setPanel(null);
    setOpen(false);
    setRevealed(false);
  };

  useEffect(() => {
    const unsubscribe = onState(setState);
    const unsubscribeToast = onDockFileToast((item) => {
      if (item.state === 'complete') setUnread(true);
      setToast(item);
    });
    requestState();
    return () => {
      unsubscribe();
      unsubscribeToast();
      window.clearTimeout(hideTimer.current);
      window.clearTimeout(hoverTimer.current);
    };
  }, []);

  useEffect(() => {
    let preference = state.theme_preference;
    try {
      const stored = localStorage.getItem('sundeck_theme_preference');
      if (stored === 'light' || stored === 'dark' || stored === 'system') preference ??= stored;
    } catch {
      // Follow system if WebView storage is unavailable.
    }
    document.documentElement.dataset.theme = preference ?? 'system';
  }, [state.theme_preference]);

  useEffect(() => {
    if (visibleSession) return;
    close();
    setToast(null);
  }, [visibleSession]);

  useEffect(() => {
    if (!toast) return;
    const latest = state.downloads.find((item) => item.id === toast.id);
    if (latest && latest !== toast) setToast(latest);
  }, [state.downloads, toast]);

  useEffect(() => {
    if (!toast || toast.state === 'downloading' || toastHovered) return;
    const timer = window.setTimeout(() => setToast(null), 5000);
    return () => window.clearTimeout(timer);
  }, [toast, toastHovered]);

  // Long-running downloads may arrive before a terminal toast.
  useEffect(() => {
    if (open || revealed || toast || !visibleSession) return;
    const pending = state.downloads.find((item) => item.state === 'downloading');
    if (!pending) return;
    const timer = window.setTimeout(() => setToast(pending), 800);
    return () => window.clearTimeout(timer);
  }, [open, revealed, state.downloads, toast, visibleSession]);

  useEffect(() => {
    if (!state.setup_status.lan_return_available) {
      setLanBannerDismissed(false);
    }
  }, [state.setup_status.lan_return_available]);

  const showToast = visibleSession && !open && !revealed && toast !== null;
  const showLanBanner =
    visibleSession &&
    !open &&
    !revealed &&
    !showToast &&
    Boolean(state.setup_status.lan_return_available) &&
    !lanBannerDismissed;
  // Different submenus share a single window footprint so resizing their
  // visible content cannot move the primary menu on shorter monitors.
  const submenuWidth = Math.max(120, Math.min(328, (state.dock_monitor_width ?? window.screen.width) - 232));
  const submenuHeight = Math.max(100, Math.min(320, (state.dock_monitor_height ?? window.screen.height) - 56));

  useLayoutEffect(() => {
    const element = root.current;
    if (!element) return;
    const hitElements = element.querySelectorAll('[data-dock-hit]');
    const measure = () => {
      const outer = element.getBoundingClientRect();
      const areas = Array.from(hitElements, (child) => {
        const rect = child.getBoundingClientRect();
        return { right: outer.right - rect.right, top: rect.top - outer.top,
          width: rect.width, height: rect.height };
      });
      dockResize(open ? (panel ? 'panel' : 'expanded') : (showToast || showLanBanner) ? 'toast' : 'collapsed',
        outer.width, outer.height, areas);
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    hitElements.forEach((child) => observer.observe(child));
    return () => observer.disconnect();
  }, [open, panel, revealed, showToast, showLanBanner, visibleSession, submenuWidth, submenuHeight]);

  const openPanel = (next: Panel) => {
    window.clearTimeout(hoverTimer.current);
    setPanel(next);
    if (next === 'files') setUnread(false);
    if (state.paired && !state.remote_state) refreshRemoteControlState();
  };

  const handleFileDrag = (event: DragEvent, dropped: boolean) => {
    event.preventDefault();
    event.dataTransfer.dropEffect = 'copy';
    window.clearTimeout(hideTimer.current);
    setRevealed(true);
    setOpen(true);
    openPanel('files');
    if (!dropped) return;
    const blocked = fileSendAvailability(state) !== 'available';
    setProDropNotice(blocked);
    if (blocked) {
      setFolderNotice(false);
      return;
    }
    const folder = hasDroppedDirectory(event.dataTransfer);
    setFolderNotice(folder);
    if (!folder) sendDroppedFiles(Array.from(event.dataTransfer.files));
  };

  const display = state.remote_state?.virtual_display;
  const resolution = display?.active && display.logical_width && display.logical_height
    ? `${display.logical_width}×${display.logical_height}`
    : null;

  return (
    <div
      ref={root}
      className="absolute right-0 top-0 flex w-max items-start"
      onPointerEnter={() => window.clearTimeout(hideTimer.current)}
      onPointerLeave={() => {
        if (!dragging.current) {
          window.clearTimeout(hoverTimer.current);
          hideTimer.current = window.setTimeout(close, 650);
        }
      }}
      onKeyDown={(event) => { if (event.key === 'Escape') close(); }}
    >
      {open && (
        <div className="shrink-0" style={{ width: submenuWidth, height: submenuHeight }}>
          {panel && (
            <div
              data-dock-hit
              className="max-h-full overflow-auto rounded-[10px]"
              onPointerEnter={() => window.clearTimeout(hoverTimer.current)}
            >
              {(panel === 'display' || panel === 'quality') && <DisplayPanel state={state} section={panel} />}
              {panel === 'keymap' && <KeymapPanel state={state} />}
              {panel === 'files' && <FilesPanel state={state} externalFolderNotice={folderNotice}
                externalProNotice={proDropNotice} />}
              {panel === 'session' && <SessionPanel state={state} showSessionActions={false} />}
            </div>
          )}
        </div>
      )}
      {open && (
        <div data-dock-hit aria-label={t('SunDeck Dock Menu', 'SunDeck 控制坞菜单')} className="sd-dock-surface w-[184px] shrink-0 space-y-0.5 rounded-[10px] p-1.5 text-[12px]">
          {itemDefs.map(({ id, en, zh, icon: Icon }) => (
            <button
              key={id}
              type="button"
              aria-expanded={panel === id}
              onPointerEnter={() => {
                window.clearTimeout(hoverTimer.current);
                hoverTimer.current = window.setTimeout(() => openPanel(id), 130);
              }}
              onClick={() => openPanel(id)}
              className="sd-dock-menu-item"
            >
              <ChevronLeft size={12} className="shrink-0 text-[var(--sd-text-secondary)]" />
              <Icon size={15} className="shrink-0" />
              <span className="flex-1 truncate text-left">{t(en, zh)}</span>
              {id === 'display' && resolution && <span className="text-[10px] tabular-nums">{resolution}</span>}
            </button>
          ))}
          <div className="my-1 border-t border-[var(--sd-border-subtle)]" />
          <button type="button" className="sd-dock-menu-item" onPointerEnter={() => window.clearTimeout(hoverTimer.current)} onClick={() => { close(); switchToWindows(); }}>
            <AppWindow size={15} /> {t('Return to Windows', '返回控制端')}
          </button>
          <button type="button" className="sd-dock-menu-item text-[var(--sd-danger)]" onPointerEnter={() => window.clearTimeout(hoverTimer.current)} onClick={() => { close(); disconnectRemote(); }}>
            <Power size={15} /> {t('End Stream', '结束串流')}
          </button>
        </div>
      )}
      {showToast && toast && (
        <div data-dock-hit>
          <ToastNotify item={toast} onMouseEnter={() => setToastHovered(true)}
            onMouseLeave={() => setToastHovered(false)}
            onOpenFilesPanel={() => { setToast(null); setRevealed(true); setOpen(true); openPanel('files'); }}
            onDismiss={() => setToast(null)} />
        </div>
      )}
      {showLanBanner && (
        <div data-dock-hit className="mr-1.5">
          <LanReturnBanner
            compact
            launching={state.setup_status.stream_launching}
            onDismiss={() => setLanBannerDismissed(true)}
          />
        </div>
      )}
      <CollapsedStrip
        visible={revealed || open}
        expanded={open}
        unread={unread}
        onReveal={() => setRevealed(true)}
        onToggle={() => { if (open) close(); else { setToast(null); setRevealed(true); setOpen(true); } }}
        onDragState={(active) => {
          dragging.current = active;
          window.clearTimeout(hideTimer.current);
          if (!active && !root.current?.matches(':hover')) hideTimer.current = window.setTimeout(close, 650);
        }}
        onFileDrag={handleFileDrag}
      />
    </div>
  );
}
