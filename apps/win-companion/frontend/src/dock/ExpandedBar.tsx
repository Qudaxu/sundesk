import {
  AppWindow,
  ArrowLeftRight,
  ChevronRight,
  Keyboard,
  Monitor,
  SlidersHorizontal,
} from 'lucide-react';
import type { SundeckState } from '../bridge';
import { switchToWindows } from '../bridge';
import { hasDroppedDirectory, keymapShortBadge } from './dockHelpers';

export type DockPanelTab = 'display' | 'keymap' | 'files' | 'session';

interface ExpandedBarProps {
  state: SundeckState;
  activePanel: DockPanelTab | null;
  hasUnreadFiles: boolean;
  onTogglePanel: (panel: DockPanelTab) => void;
  onCollapse: () => void;
  onExpandFilesWithDrop: (files: File[], hasFolder: boolean) => void;
}

export function ExpandedBar({
  state,
  activePanel,
  hasUnreadFiles,
  onTogglePanel,
  onCollapse,
  onExpandFilesWithDrop,
}: ExpandedBarProps) {
  const connected = state.sync_state === 'connected';
  const badge = keymapShortBadge(state.remote_state);
  const rttText = connected
    ? state.rtt_ms !== null
      ? `${state.rtt_ms}ms`
      : '在线'
    : '重连';
  const rttTooltip = connected
    ? `${state.server_name || 'Mac'} · ${state.connection_route === 'lan' ? '局域网直连' : '远程加速'}${state.rtt_ms !== null ? ` · ${state.rtt_ms} ms` : ''}`
    : '正在重连 Mac 同步服务';

  const moduleBtnStyle = (active: boolean) => ({
    background: active ? 'var(--sd-accent-subtle)' : 'transparent',
    color: active ? 'var(--sd-accent)' : 'var(--sd-text-primary)',
  });

  return (
    <div
      className="sd-dock-surface sd-animate-dock flex h-[44px] items-center gap-1 rounded-[14px] px-2"
      onDragOver={(e) => {
        e.preventDefault();
        e.dataTransfer.dropEffect = 'copy';
        onExpandFilesWithDrop([], false);
      }}
      onDrop={(e) => {
        e.preventDefault();
        onExpandFilesWithDrop(Array.from(e.dataTransfer.files), hasDroppedDirectory(e.dataTransfer));
      }}
    >
      <div
        className="flex h-7 items-center gap-1.5 rounded-[8px] px-2"
        style={{ background: 'var(--sd-bg-subtle)' }}
        title={rttTooltip}
      >
        <span
          className="size-[6px] shrink-0 rounded-full"
          style={{ background: connected ? 'var(--sd-success)' : 'var(--sd-warning)' }}
        />
        <span
          className="tabular-nums text-[11px] font-medium"
          style={{ color: connected ? 'var(--sd-text-secondary)' : 'var(--sd-warning)' }}
        >
          {rttText}
        </span>
      </div>

      <div className="flex items-center gap-0.5">
        <button
          type="button"
          title="显示与画质"
          onClick={() => onTogglePanel('display')}
          style={moduleBtnStyle(activePanel === 'display')}
          className="inline-flex h-8 items-center gap-1 rounded-[8px] px-2 text-[12px] font-medium transition-colors duration-120 hover:bg-[var(--sd-bg-hover)]"
        >
          <Monitor size={14} strokeWidth={1.75} />
          <span>显示</span>
        </button>

        <button
          type="button"
          title="键位与输入"
          onClick={() => onTogglePanel('keymap')}
          style={moduleBtnStyle(activePanel === 'keymap')}
          className="inline-flex h-8 items-center gap-1 rounded-[8px] px-2 text-[12px] font-medium transition-colors duration-120 hover:bg-[var(--sd-bg-hover)]"
        >
          <Keyboard size={14} strokeWidth={1.75} />
          <span style={{ color: badge.paused ? 'var(--sd-warning)' : undefined }}>{badge.text}</span>
        </button>

        <button
          type="button"
          title="双向文件互传"
          onClick={() => onTogglePanel('files')}
          style={moduleBtnStyle(activePanel === 'files')}
          className="relative inline-flex h-8 items-center gap-1 rounded-[8px] px-2 text-[12px] font-medium transition-colors duration-120 hover:bg-[var(--sd-bg-hover)]"
        >
          <ArrowLeftRight size={14} strokeWidth={1.75} />
          <span>文件</span>
          {hasUnreadFiles && (
            <span
              className="absolute top-1.5 right-1 size-[6px] rounded-full"
              style={{ background: 'var(--sd-accent)' }}
            />
          )}
        </button>

        <button
          type="button"
          title="会话与系统控制"
          onClick={() => onTogglePanel('session')}
          style={moduleBtnStyle(activePanel === 'session')}
          className="flex size-8 items-center justify-center rounded-[8px] transition-colors duration-120 hover:bg-[var(--sd-bg-hover)]"
        >
          <SlidersHorizontal size={14} strokeWidth={1.75} />
        </button>
      </div>

      <div className="mx-0.5 h-4 w-px shrink-0" style={{ background: 'var(--sd-border-subtle)' }} />

      <button
        type="button"
        title="一键切回 Windows 桌面"
        onClick={switchToWindows}
        className="inline-flex h-8 items-center gap-1 rounded-[8px] px-2.5 text-[12px] font-medium transition-colors duration-120"
        style={{
          background: 'var(--sd-accent-subtle)',
          color: 'var(--sd-accent)',
        }}
      >
        <AppWindow size={14} strokeWidth={1.75} />
        <span>回Win</span>
      </button>

      <button
        type="button"
        title="收起到屏幕边缘"
        onClick={onCollapse}
        className="flex size-7 items-center justify-center rounded-[7px] transition-colors duration-120 hover:bg-[var(--sd-bg-hover)]"
        style={{ color: 'var(--sd-text-tertiary)' }}
      >
        <ChevronRight size={14} strokeWidth={1.75} />
      </button>
    </div>
  );
}
