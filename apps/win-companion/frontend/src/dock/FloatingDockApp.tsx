import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  browserPreviewState,
  dockResize,
  isInsideWebView,
  onDockFileToast,
  onState,
  refreshRemoteControlState,
  requestState,
  sendDroppedFiles,
  type DockModeName,
  type DownloadItem,
  type SundeckState,
} from '../bridge';
import { CollapsedStrip } from './CollapsedStrip';
import { DisplayPanel } from './DisplayPanel';
import { ExpandedBar, type DockPanelTab } from './ExpandedBar';
import { FilesPanel } from './FilesPanel';
import { KeymapPanel } from './KeymapPanel';
import { SessionPanel } from './SessionPanel';
import { ToastNotify } from './ToastNotify';

type DockViewMode = 'collapsed' | 'toast' | 'expanded' | 'panel';

const LARGE_DOWNLOAD_TOAST_DELAY_MS = 800;
const COMPLETE_TOAST_DISMISS_MS = 5000;
const AUTO_COLLAPSE_DELAY_MS = 800;

export default function FloatingDockApp() {
  const inWebView = useMemo(isInsideWebView, []);
  const [state, setState] = useState<SundeckState>(browserPreviewState);
  const [viewMode, setViewMode] = useState<DockViewMode>('collapsed');
  const [activePanel, setActivePanel] = useState<DockPanelTab | null>(null);
  const [toastItem, setToastItem] = useState<DownloadItem | null>(null);
  const [toastHovered, setToastHovered] = useState(false);
  const [unreadDownloadIds, setUnreadDownloadIds] = useState<string[]>([]);
  const [seenDownloadIds, setSeenDownloadIds] = useState<string[]>([]);
  const [externalFolderNotice, setExternalFolderNotice] = useState(false);

  const containerRef = useRef<HTMLDivElement | null>(null);
  const collapseTimerRef = useRef<number | null>(null);
  const toastDismissTimerRef = useRef<number | null>(null);
  const activeDownloadToastTimersRef = useRef<Map<string, number>>(new Map());
  const viewModeRef = useRef<DockViewMode>('collapsed');
  viewModeRef.current = viewMode;

  const clearCollapseTimer = () => {
    if (collapseTimerRef.current !== null) {
      window.clearTimeout(collapseTimerRef.current);
      collapseTimerRef.current = null;
    }
  };

  const clearToastDismissTimer = () => {
    if (toastDismissTimerRef.current !== null) {
      window.clearTimeout(toastDismissTimerRef.current);
      toastDismissTimerRef.current = null;
    }
  };

  useEffect(() => {
    const offState = onState((nextState) => {
      setState(nextState);
    });
    const offToast = onDockFileToast((item) => {
      if (item.state === 'complete') {
        setUnreadDownloadIds((prev) =>
          prev.includes(item.id) || seenDownloadIds.includes(item.id) ? prev : [...prev, item.id],
        );
      }
      if (viewModeRef.current === 'collapsed' || viewModeRef.current === 'toast') {
        setToastItem(item);
        setViewMode('toast');
      }
    });
    if (inWebView) {
      requestState();
    }
    return () => {
      offState();
      offToast();
      clearCollapseTimer();
      clearToastDismissTimer();
      activeDownloadToastTimersRef.current.forEach((timerId) => window.clearTimeout(timerId));
      activeDownloadToastTimersRef.current.clear();
    };
  }, [inWebView, seenDownloadIds]);

  // Show toast for long (>800ms) active downloads when collapsed, and update live toast item.
  useEffect(() => {
    const activeIds = new Set<string>();
    for (const dl of state.downloads) {
      if (dl.state === 'downloading') {
        activeIds.add(dl.id);
        if (!activeDownloadToastTimersRef.current.has(dl.id)) {
          const timerId = window.setTimeout(() => {
            if (viewModeRef.current === 'collapsed' || viewModeRef.current === 'toast') {
              setToastItem(dl);
              setViewMode('toast');
            }
          }, LARGE_DOWNLOAD_TOAST_DELAY_MS);
          activeDownloadToastTimersRef.current.set(dl.id, timerId);
        }
      }
      if (toastItem && toastItem.id === dl.id) {
        setToastItem(dl);
      }
    }

    activeDownloadToastTimersRef.current.forEach((timerId, id) => {
      if (!activeIds.has(id)) {
        window.clearTimeout(timerId);
        activeDownloadToastTimersRef.current.delete(id);
      }
    });

    if (!state.moonlight_running || !state.moonlight_focused || state.moonlight_minimized || !state.dock_enabled) {
      if (viewModeRef.current !== 'collapsed') {
        clearCollapseTimer();
        setActivePanel(null);
        setViewMode('collapsed');
      }
    }
  }, [state, toastItem]);

  // Auto-dismiss completed/error/cancelled toast after 5s unless hovered.
  useEffect(() => {
    clearToastDismissTimer();
    if (viewMode !== 'toast' || !toastItem) return;
    if (toastItem.state === 'downloading' || toastHovered) return;
    toastDismissTimerRef.current = window.setTimeout(() => {
      setToastItem(null);
      setViewMode('collapsed');
    }, COMPLETE_TOAST_DISMISS_MS);
    return clearToastDismissTimer;
  }, [viewMode, toastItem, toastHovered]);

  // Escape collapses active panel/bar back to edge strip.
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && viewModeRef.current !== 'collapsed') {
        clearCollapseTimer();
        setActivePanel(null);
        setToastItem(null);
        setViewMode('collapsed');
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  // Measure active DOM size and resize the native transparent Win32 dock window tightly around it.
  useLayoutEffect(() => {
    const sendSize = () => {
      const modeMap: Record<DockViewMode, DockModeName> = {
        collapsed: 'collapsed',
        toast: 'toast',
        expanded: 'expanded',
        panel: 'panel',
      };
      if (viewMode === 'collapsed') {
        dockResize('collapsed', 14, 56);
        return;
      }
      const el = containerRef.current;
      if (!el) return;
      const rect = el.getBoundingClientRect();
      const width = Math.max(268, Math.ceil(rect.width) + 8);
      const height = Math.max(40, Math.ceil(rect.height) + 8);
      dockResize(modeMap[viewMode], width, Math.min(460, height));
    };

    sendSize();
    if (viewMode === 'collapsed' || !containerRef.current || typeof ResizeObserver === 'undefined') {
      return;
    }
    const observer = new ResizeObserver(sendSize);
    observer.observe(containerRef.current);
    return () => observer.disconnect();
  }, [viewMode, activePanel, toastItem, state]);

  const openPanel = (panel: DockPanelTab) => {
    clearCollapseTimer();
    clearToastDismissTimer();
    setToastItem(null);
    if (panel === 'files') {
      const completed = state.downloads.filter((d) => d.state === 'complete').map((d) => d.id);
      setSeenDownloadIds((prev) => Array.from(new Set([...prev, ...completed])));
      setUnreadDownloadIds([]);
    }
    if ((panel === 'display' || panel === 'keymap' || panel === 'session') && state.paired && !state.remote_state) {
      refreshRemoteControlState();
    }
    setActivePanel(panel);
    setViewMode('panel');
  };

  const handleTogglePanel = (panel: DockPanelTab) => {
    if (viewMode === 'panel' && activePanel === panel) {
      setActivePanel(null);
      setViewMode('expanded');
      return;
    }
    openPanel(panel);
  };

  const handleExpandFilesWithDrop = (files: File[], hasFolder: boolean) => {
    setExternalFolderNotice(hasFolder);
    openPanel('files');
    if (files.length > 0 && !hasFolder) {
      sendDroppedFiles(files);
    }
  };

  if (viewMode === 'collapsed') {
    return (
      <div className="flex h-full w-full items-start justify-end">
        <CollapsedStrip
          connected={state.sync_state === 'connected'}
          hasUnreadFiles={unreadDownloadIds.length > 0}
          onExpand={() => {
            clearCollapseTimer();
            setActivePanel(null);
            setViewMode('expanded');
          }}
          onExpandFilesWithDrop={handleExpandFilesWithDrop}
        />
      </div>
    );
  }

  return (
    <div
      className="flex h-full w-full items-start justify-end p-1 pr-4"
      onMouseEnter={() => {
        clearCollapseTimer();
      }}
      onMouseLeave={() => {
        if (viewMode === 'expanded') {
          clearCollapseTimer();
          collapseTimerRef.current = window.setTimeout(() => {
            setActivePanel(null);
            setViewMode('collapsed');
          }, AUTO_COLLAPSE_DELAY_MS);
        }
      }}
    >
      <div ref={containerRef} className="flex flex-col items-end gap-1.5">
        {viewMode === 'toast' && toastItem ? (
          <ToastNotify
            item={toastItem}
            onMouseEnter={() => setToastHovered(true)}
            onMouseLeave={() => setToastHovered(false)}
            onOpenFilesPanel={() => openPanel('files')}
            onDismiss={() => {
              setToastItem(null);
              setViewMode('collapsed');
            }}
          />
        ) : (
          <>
            <ExpandedBar
              state={state}
              activePanel={activePanel}
              hasUnreadFiles={unreadDownloadIds.length > 0}
              onTogglePanel={handleTogglePanel}
              onCollapse={() => {
                clearCollapseTimer();
                setActivePanel(null);
                setViewMode('collapsed');
              }}
              onExpandFilesWithDrop={handleExpandFilesWithDrop}
            />
            {viewMode === 'panel' && activePanel === 'display' && (
              <div className="sd-animate-panel"><DisplayPanel state={state} /></div>
            )}
            {viewMode === 'panel' && activePanel === 'keymap' && (
              <div className="sd-animate-panel"><KeymapPanel state={state} /></div>
            )}
            {viewMode === 'panel' && activePanel === 'files' && (
              <div className="sd-animate-panel">
                <FilesPanel state={state} externalFolderNotice={externalFolderNotice} />
              </div>
            )}
            {viewMode === 'panel' && activePanel === 'session' && (
              <div className="sd-animate-panel"><SessionPanel state={state} /></div>
            )}
          </>
        )}
      </div>
    </div>
  );
}
