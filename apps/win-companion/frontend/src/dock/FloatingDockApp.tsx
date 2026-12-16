import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { AppWindow, ArrowLeftRight, Film, Keyboard, Monitor, Power, Settings, X } from 'lucide-react';
import {
  browserPreviewState, disconnectMoonlight, dockResize, focusDock, isInsideWebView, onState, openFileTransfers,
  refreshRemoteControlState, requestState, switchToWindows,
} from '../bridge';
import { CollapsedStrip } from './CollapsedStrip';
import { DisplayPanel } from './DisplayPanel';
import { KeymapPanel } from './KeymapPanel';
import { SessionPanel } from './SessionPanel';
import { useLanguage } from '../i18n';

const items = [
  { id: 'display', en: 'Display Scaling', zh: '显示缩放', icon: Monitor },
  { id: 'quality', en: 'Quality', zh: '画质', icon: Film },
  { id: 'keymap', en: 'Keymap', zh: '键位', icon: Keyboard },
  { id: 'files', en: 'File Transfers', zh: '文件传输', icon: ArrowLeftRight },
  { id: 'session', en: 'Session', zh: '会话', icon: Settings },
  { id: 'windows', en: 'Switch to Windows', zh: '切回 Windows', icon: AppWindow },
  { id: 'end', en: 'End Stream', zh: '结束串流', icon: Power },
] as const;
type Item = (typeof items)[number]['id'];
type Panel = Exclude<Item, 'files' | 'windows'>;

export default function FloatingDockApp() {
  const { t } = useLanguage();
  const native = isInsideWebView();
  const [state, setState] = useState(native ? null : browserPreviewState);
  const [revealed, setRevealed] = useState(!native);
  const [open, setOpen] = useState(!native);
  const [panel, setPanel] = useState<Panel | null>(null);
  const root = useRef<HTMLDivElement>(null);
  const panelContent = useRef<HTMLDivElement>(null);
  const dragging = useRef(false);
  const hideTimer = useRef<number | undefined>(undefined);
  const visibleSession = !native || Boolean(state?.dock_visible);

  function close() {
    window.clearTimeout(hideTimer.current);
    setPanel(null);
    setOpen(false);
    setRevealed(false);
  }

  function closePanel() {
    if (panel) root.current?.querySelector<HTMLButtonElement>(`[data-dock-item="${panel}"]`)?.focus();
    setPanel(null);
  }

  useEffect(() => {
    const unsubscribe = onState(setState);
    requestState();
    return () => {
      unsubscribe();
      window.clearTimeout(hideTimer.current);
    };
  }, []);

  useEffect(() => {
    let preference = state?.theme_preference;
    try {
      const stored = localStorage.getItem('sundeck_theme_preference');
      if (stored === 'light' || stored === 'dark' || stored === 'system') preference ??= stored;
    } catch {
      // Follow system if WebView storage is unavailable.
    }
    document.documentElement.dataset.theme = preference ?? 'system';
  }, [state?.theme_preference]);

  useEffect(() => {
    if (!visibleSession) close();
  }, [visibleSession, state?.active_device_id]);

  const usableHeight = Math.max(130, (state?.dock_monitor_height ?? 720) - 56);
  const menuWidth = 162;
  const submenuWidth = Math.max(128, Math.min(328, (state?.dock_monitor_width ?? 720) - menuWidth - 52));
  useLayoutEffect(() => {
    const element = root.current;
    if (!element || !visibleSession) return;
    const elements = element.querySelectorAll('[data-dock-hit]');
    const measure = () => {
      const outer = element.getBoundingClientRect();
      const areas = Array.from(elements, (item) => {
        const rect = item.getBoundingClientRect();
        return { right: outer.right - rect.right, top: rect.top - outer.top, width: rect.width, height: rect.height };
      });
      dockResize(open ? (panel ? 'panel' : 'expanded') : 'collapsed', outer.width, outer.height, areas);
    };
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    elements.forEach((item) => observer.observe(item));
    measure();
    return () => observer.disconnect();
  }, [open, panel, revealed, visibleSession, submenuWidth, usableHeight]);

  useLayoutEffect(() => {
    if (panel && root.current?.matches(':focus-within')) {
      panelContent.current?.querySelector('button')?.focus();
    }
  }, [panel]);

  if (!state || !visibleSession) return null;
  const tasks = state.file_transfer_task_count ?? 0;
  const panelItem = items.find((item) => item.id === panel);

  function chooseItem(item: Item) {
    if (item === 'files') {
      openFileTransfers();
      close();
    } else if (item === 'windows') {
      switchToWindows();
      close();
    } else {
      setPanel(panel === item ? null : item);
      if ((item === 'display' || item === 'keymap') && state?.paired && !state.remote_state) refreshRemoteControlState();
    }
  }

  return (
    <div ref={root} className="absolute right-0 top-0 flex w-max items-start"
      onPointerEnter={() => window.clearTimeout(hideTimer.current)}
      onPointerLeave={() => {
        if (!dragging.current && !root.current?.matches(':focus-within')) {
          hideTimer.current = window.setTimeout(close, 650);
        }
      }}
      onKeyDown={(event) => {
        if (event.key === 'Escape') {
          event.stopPropagation();
          if (panel) closePanel();
          else {
            close();
            root.current?.querySelector<HTMLButtonElement>('[aria-expanded="true"]:last-child')?.focus();
          }
        }
      }}>
      {open && panelItem && (
        <div ref={panelContent} data-dock-hit id="dock-panel" className="mr-1 overflow-auto rounded-xl"
          style={{ width: submenuWidth, maxHeight: usableHeight }}>
          <header className="sd-dock-surface flex items-center justify-between gap-2 rounded-t-xl px-3 py-1.5 text-sm">
            <h2 className="font-semibold">{t(panelItem.en, panelItem.zh)}</h2>
            <button type="button" onClick={closePanel} aria-label={t('Close panel', '关闭面板')} className="rounded p-1.5">
              <X size={15} aria-hidden />
            </button>
          </header>
          {(panel === 'display' || panel === 'quality') && <DisplayPanel state={state} section={panel} />}
          {panel === 'keymap' && <KeymapPanel state={state} />}
          {panel === 'session' && <SessionPanel state={state} />}
          {panel === 'end' && <div className="sd-dock-surface space-y-3 rounded-b-xl p-3 text-sm">
            <p className="text-[var(--sd-text-secondary)]">
              {t('Close the local Moonlight stream window on this PC? Apps running on your Mac will stay open and the Mac will not lock.',
                '关闭本机 Moonlight 串流窗口并结束观看？Mac 上正在运行的应用不会被关闭，也不会锁屏。')}
            </p>
            <div className="flex items-center gap-2">
              <button type="button" onClick={() => { disconnectMoonlight(); close(); }}
                className="flex-1 rounded-lg bg-red-600 px-3 py-1.5 text-xs font-medium text-white hover:bg-red-700">
                {t('Confirm End Stream', '确认结束串流')}
              </button>
              <button type="button" onClick={closePanel}
                className="rounded-lg bg-[var(--sd-bg-subtle)] px-3 py-1.5 text-xs font-medium hover:bg-[var(--sd-bg-hover)]">
                {t('Cancel', '取消')}
              </button>
            </div>
          </div>}
        </div>
      )}
      {open && (
        <nav data-dock-hit aria-label={t('SunDeck Control Dock', 'SunDeck 控制坞')}
          className="sd-dock-surface shrink-0 space-y-0.5 overflow-y-auto rounded-xl p-1.5 text-[13px]"
          style={{ width: menuWidth, maxHeight: usableHeight }}>
          {items.map(({ id, en, zh, icon: Icon }) => {
            const expands = id !== 'files' && id !== 'windows';
            return (
              <button type="button" key={id} data-dock-item={id}
                disabled={id === 'files' && !state.file_transfers_ready}
                aria-expanded={expands ? panel === id : undefined}
                aria-controls={panel === id ? 'dock-panel' : undefined}
                className="sd-dock-menu-item text-left disabled:opacity-55" onClick={() => chooseItem(id)}>
                <Icon size={16} aria-hidden className="shrink-0" />
                <span className="whitespace-normal">{t(en, zh)}</span>
                {id === 'files' && tasks > 0 && <span className="ml-auto rounded-full bg-[var(--sd-bg-subtle)] px-1.5">{tasks}</span>}
              </button>
            );
          })}
        </nav>
      )}
      <CollapsedStrip visible={revealed || open} expanded={open} unread={tasks > 0}
        onReveal={() => setRevealed(true)} onToggle={() => {
          if (open) close();
          else {
            focusDock();
            setOpen(true);
          }
        }}
        onDragState={(active) => { dragging.current = active; window.clearTimeout(hideTimer.current); }} />
    </div>
  );
}
