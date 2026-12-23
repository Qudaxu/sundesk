import { useEffect, useLayoutEffect, useRef, useState, type ElementType } from 'react';
import { AnimatePresence, motion } from 'motion/react';
import { AppWindow, ArrowLeftRight, ChevronLeft, Film, Keyboard, Monitor, Power, Settings, X } from 'lucide-react';
import {
  browserPreviewState,
  disconnectMoonlight,
  dockResize,
  focusDock,
  isInsideWebView,
  onDockDismiss,
  onState,
  openFileTransfers,
  refreshRemoteControlState,
  requestState,
  switchToWindows,
} from '../bridge';
import { ToneButton } from '../components/tone/TonePrimitives';
import { useLanguage } from '../i18n';
import { loadThemePreference, subscribeSystemTheme } from '../theme';
import { canAnimateDom } from './dockHelpers';
import { CollapsedStrip } from './CollapsedStrip';
import { DisplayPanel } from './DisplayPanel';
import { KeymapPanel } from './KeymapPanel';
import { SessionPanel } from './SessionPanel';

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
  const { lang, t } = useLanguage();
  const native = isInsideWebView();
  const [state, setState] = useState(native ? null : browserPreviewState);
  const [revealed, setRevealed] = useState(!native);
  const [open, setOpen] = useState(!native);
  const [panel, setPanel] = useState<Panel | null>(null);
  const root = useRef<HTMLDivElement>(null);
  const panelContent = useRef<HTMLDivElement>(null);
  const dragging = useRef(false);
  const hideTimer = useRef<number | undefined>(undefined);
  const lastResizeKeyRef = useRef('');
  const measureRef = useRef<(() => void) | null>(null);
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
    if (!open) return;
    const dismiss = () => {
      if (!dragging.current) close();
    };
    // Transparent padding and gaps can still belong to the WebView window.
    const onPress = (event: PointerEvent) => {
      if (!(event.target instanceof Element && event.target.closest('[data-dock-hit]'))) dismiss();
    };
    const unsubscribe = onDockDismiss(dismiss);
    window.addEventListener('pointerdown', onPress, true);
    return () => {
      unsubscribe();
      window.removeEventListener('pointerdown', onPress, true);
    };
  }, [open]);

  useEffect(() => {
    const pref = state?.theme_preference ?? loadThemePreference();
    return subscribeSystemTheme(pref);
  }, [state?.theme_preference]);

  useEffect(() => {
    if (!visibleSession) {
      lastResizeKeyRef.current = '';
      close();
    }
  }, [visibleSession, state?.active_device_id]);

  const usableHeight = Math.max(130, (state?.dock_monitor_height ?? 720) - 56);
  const menuWidth = lang === 'en' ? 206 : 176;
  const submenuWidth = Math.max(160, Math.min(262, (state?.dock_monitor_width ?? 720) - menuWidth - 52));
  const stagePadding = open || revealed ? 10 : 0;

  useLayoutEffect(() => {
    const element = root.current;
    if (!element || !visibleSession) {
      measureRef.current = null;
      return;
    }
    const measure = () => {
      const outer = element.getBoundingClientRect();
      const elements = element.querySelectorAll('[data-dock-hit]');
      const areas = Array.from(elements, (item) => {
        const rect = item.getBoundingClientRect();
        return {
          right: outer.right - rect.right,
          top: rect.top - outer.top,
          width: rect.width,
          height: rect.height,
        };
      });
      const stageWidth = open
        ? Math.max(outer.width, submenuWidth + 10 + menuWidth + 10 + 40 + stagePadding * 2)
        : outer.width;
      const stageHeight = open ? Math.min(usableHeight, Math.max(outer.height, 420)) : outer.height;
      const mode = open ? (panel ? 'panel' : 'expanded') : 'collapsed';
      const resizeKey = `${mode}|${Math.ceil(stageWidth)}|${Math.ceil(stageHeight)}|${areas
        .map((a) => `${Math.round(a.right)},${Math.round(a.top)},${Math.round(a.width)},${Math.round(a.height)}`)
        .join(';')}`;
      if (resizeKey === lastResizeKeyRef.current) return;
      lastResizeKeyRef.current = resizeKey;
      dockResize(mode, stageWidth, stageHeight, areas);
    };
    measureRef.current = measure;
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    element.querySelectorAll('[data-dock-hit]').forEach((item) => observer.observe(item));
    measure();
    return () => {
      observer.disconnect();
      if (measureRef.current === measure) measureRef.current = null;
    };
  }, [open, panel, revealed, visibleSession, menuWidth, submenuWidth, usableHeight, stagePadding]);

  useLayoutEffect(() => {
    if (panel && root.current?.matches(':focus-within')) {
      panelContent.current?.querySelector('button')?.focus();
    }
  }, [panel]);

  if (!state || !visibleSession) return null;
  const tasks = state.file_transfer_task_count ?? 0;
  const panelItem = items.find((item) => item.id === panel);
  const showCursorHint = Boolean(state.local_cursor?.show_hotkey_hint);

  function chooseItem(item: Item) {
    if (item === 'files') {
      openFileTransfers();
      close();
    } else if (item === 'windows') {
      switchToWindows();
      close();
    } else {
      setPanel(panel === item ? null : item);
      if ((item === 'display' || item === 'keymap') && state?.paired && !state.remote_state) {
        refreshRemoteControlState();
      }
    }
  }

  return (
    <div
      ref={root}
      className={`absolute right-0 top-0 flex w-max items-start gap-2.5 ${open || revealed ? 'p-2.5' : 'p-0'}`}
      onPointerEnter={() => window.clearTimeout(hideTimer.current)}
      onPointerLeave={() => {
        if (!dragging.current && !root.current?.matches(':focus-within')) {
          hideTimer.current = window.setTimeout(close, 650);
        }
      }}
      onKeyDown={(event) => {
        if (event.nativeEvent.isComposing) return;
        if (event.key === 'Escape') {
          event.stopPropagation();
          if (panel) closePanel();
          else {
            close();
            root.current?.querySelector<HTMLButtonElement>('[aria-expanded="true"]:last-child')?.focus();
          }
        }
      }}
    >
      <AnimatePresence onExitComplete={() => measureRef.current?.()}>
        {open && panelItem && (
          <div
            key="dock-panel-shell"
            ref={panelContent}
            data-dock-hit
            id="dock-panel"
            className="shrink-0"
            style={{ width: submenuWidth, maxHeight: usableHeight }}
          >
            <motion.div
              initial={{ opacity: 0, x: 12, scale: 0.97 }}
              animate={{ opacity: 1, x: 0, scale: 1 }}
              exit={{ opacity: 0, x: 8, scale: 0.97 }}
              transition={{ type: 'spring', stiffness: 480, damping: 34 }}
              className="sd-dock-surface overflow-auto p-4"
              style={{ maxHeight: usableHeight }}
            >
              <motion.div
                key={panelItem.id}
                initial={{ opacity: 0, y: 4 }}
                animate={{ opacity: 1, y: 0 }}
                transition={{ duration: 0.16, ease: [0.23, 1, 0.32, 1] }}
              >
                <header className="mb-3 flex items-center justify-between gap-2">
                  <h2 className="text-[14px] font-semibold text-[var(--tone-ink)]">{t(panelItem.en, panelItem.zh)}</h2>
                  <button
                    type="button"
                    onClick={closePanel}
                    aria-label={t('Close panel', '关闭面板')}
                    className="tone-overlay-close tone-focus"
                  >
                    <X size={15} aria-hidden="true" />
                  </button>
                </header>

                {(panel === 'display' || panel === 'quality') && <DisplayPanel state={state} section={panel} />}
                {panel === 'keymap' && <KeymapPanel state={state} />}
                {panel === 'session' && <SessionPanel state={state} />}
                {panel === 'end' && (
                  <div className="space-y-3 text-[13px]">
                    {!state.can_end_stream || state.setup_status.companion_session_status !== 'confirmed' ? (
                      <p role="status">{t('Cannot verify the stream window. Use Alt+Tab to find the correct Moonlight session and disconnect there.', '无法确认对应的串流窗口。请用 Alt+Tab 找到目标 Moonlight 画面并手动断开。')}</p>
                    ) : (
                      <>
                        <p className="leading-relaxed text-[var(--tone-ink-secondary)]">
                          {t(
                            'Close the local Moonlight stream window on this PC? Apps running on your Mac will stay open.',
                            '关闭本机 Moonlight 串流窗口并结束观看？Mac 上正在运行的应用不会被关闭。',
                          )}
                        </p>
                        <div className="flex items-center gap-2">
                          <ToneButton
                            variant="destructive"
                            size="sm"
                            className="flex-1"
                            onClick={() => {
                              disconnectMoonlight();
                              close();
                            }}
                          >
                            {t('Confirm End Stream', '确认结束串流')}
                          </ToneButton>
                          <ToneButton variant="secondary" size="sm" onClick={closePanel}>
                            {t('Cancel', '取消')}
                          </ToneButton>
                        </div>
                      </>
                    )}
                  </div>
                )}
              </motion.div>
            </motion.div>
          </div>
        )}
      </AnimatePresence>

      {open && (
        <nav
          data-dock-hit
          aria-label={t('SunDeck Control Dock', 'SunDeck 控制坞')}
          className="shrink-0"
          style={{ width: menuWidth }}
        >
          {(() => {
            const animateDom = canAnimateDom();
            const NavSurface: ElementType = animateDom ? motion.div : 'div';
            const surfaceMotion = animateDom
              ? {
                  initial: { opacity: 0, x: 10, scale: 0.96 },
                  animate: { opacity: 1, x: 0, scale: 1 },
                  transition: { type: 'spring', stiffness: 480, damping: 34 },
                }
              : {};
            return (
              <NavSurface
                {...surfaceMotion}
                className="sd-dock-surface space-y-0.5 overflow-y-auto p-1.5"
                style={{ maxHeight: usableHeight }}
              >
                {items.map(({ id, en, zh, icon: Icon }) => {
                  const expands = id !== 'files' && id !== 'windows';
                  const isEnd = id === 'end';
                  const active = panel === id;
                  return (
                    <div
                      key={id}
                      className={isEnd ? 'mt-1 border-t border-[var(--tone-border)] pt-1' : undefined}
                    >
                      <button
                        type="button"
                        data-dock-item={id}
                        data-danger={isEnd ? 'true' : undefined}
                        data-motion-pill="true"
                        disabled={id === 'files' && !state.file_transfers_ready}
                        aria-expanded={expands ? active : undefined}
                        aria-controls={active ? 'dock-panel' : undefined}
                        className="sd-dock-menu-item tone-focus relative z-10 disabled:opacity-50"
                        onClick={() => chooseItem(id)}
                      >
                        {active && animateDom && (
                          <motion.span
                            layoutId="dock-nav-active"
                            transition={{ type: 'spring', stiffness: 500, damping: 36 }}
                            aria-hidden="true"
                            className="sd-dock-active-pill pointer-events-none absolute inset-0 -z-10"
                          />
                        )}
                        <Icon size={16} strokeWidth={1.6} aria-hidden="true" className="shrink-0" />
                        <span className="whitespace-nowrap">{t(en, zh)}</span>
                        {id === 'files' && tasks > 0 && (
                          <span className="tone-tabular ml-auto inline-flex min-w-5 items-center justify-center rounded-[var(--tone-radius-pill)] bg-[var(--tone-primary)] px-1.5 py-0.5 text-[12px] font-medium text-[var(--tone-ink-on-primary)]">
                            {tasks}
                          </span>
                        )}
                        {expands && !isEnd && (
                          <ChevronLeft
                            size={13}
                            strokeWidth={1.75}
                            aria-hidden="true"
                            className={`ml-auto shrink-0 transition-opacity duration-150 ${
                              active ? 'opacity-90' : 'opacity-35'
                            }`}
                          />
                        )}
                      </button>
                    </div>
                  );
                })}
              </NavSurface>
            );
          })()}
        </nav>
      )}

      {showCursorHint && (
        <div
          data-dock-hit
          role="status"
          className="sd-dock-surface shrink-0 self-center px-3 py-1.5 text-[12px] font-medium whitespace-nowrap text-[var(--tone-ink)]"
        >
          {t('Press Ctrl+Alt+Shift+C for 0ms cursor', '按 Ctrl+Alt+Shift+C 开启 0ms 原生光标')}
        </div>
      )}

      <CollapsedStrip
        visible={revealed || open}
        expanded={open}
        unread={tasks > 0}
        onReveal={() => setRevealed(true)}
        onToggle={() => {
          if (open) close();
          else {
            focusDock();
            setOpen(true);
          }
        }}
        onDragState={(active) => {
          dragging.current = active;
          window.clearTimeout(hideTimer.current);
        }}
      />
    </div>
  );
}
