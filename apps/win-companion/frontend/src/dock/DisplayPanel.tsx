import { useState } from 'react';
import { Lock, Monitor } from 'lucide-react';
import type { DisplayScaleMode, SundeckState } from '../bridge';
import { openSettingsWindow, sendRemoteControlUpdate } from '../bridge';
import { friendlyTransferError, scaleModeLabel } from './dockHelpers';

interface DisplayPanelProps {
  state: SundeckState;
}

const DEFAULT_SCALE_MODES: DisplayScaleMode[] = ['auto', 'hidpi_2x', 'hidpi_1_5x', 'native_1x'];

export function DisplayPanel({ state }: DisplayPanelProps) {
  const [localProHint, setLocalProHint] = useState(false);
  const remote = state.remote_state;
  const vd = remote?.virtual_display;
  const currentMode = remote?.display_scale_mode ?? 'auto';
  const modes = vd?.available_scale_modes && vd.available_scale_modes.length > 0
    ? vd.available_scale_modes
    : DEFAULT_SCALE_MODES;
  const dynamicAllowed = remote?.capabilities.dynamic_hidpi ?? state.license.capabilities.dynamic_hidpi;
  const feedback = state.remote_control_feedback;
  const displayFeedback =
    feedback &&
    !feedback.ok &&
    (feedback.rejected_fields.includes('display_scale_mode') ||
      feedback.code === 'CONTROL_DISPLAY_NOT_ACTIVE' ||
      feedback.code === 'CONTROL_APPLY_FAILED' ||
      feedback.code === 'LICENSE_PRO_REQUIRED');

  const summaryText = vd?.active
    ? `虚拟屏 ${vd.logical_width ?? '—'}×${vd.logical_height ?? '—'} · ${scaleModeLabel(currentMode)} · ${vd.refresh_rate ?? 60}Hz`
    : vd?.is_standby
      ? 'Mac 虚拟屏待机中，连接画面后即可调节'
      : '当前使用 Mac 物理屏';

  const handleSelectMode = (mode: DisplayScaleMode) => {
    const locked = !dynamicAllowed && mode !== 'native_1x';
    if (locked) {
      setLocalProHint(true);
    } else {
      setLocalProHint(false);
    }
    sendRemoteControlUpdate({ display_scale_mode: mode });
  };

  return (
    <div className="sd-dock-surface w-[328px] rounded-[12px] p-3.5 text-[12px]">
      <div className="flex items-center gap-2 pb-2.5" style={{ borderBottom: '1px solid var(--sd-border-subtle)' }}>
        <Monitor size={14} strokeWidth={1.75} style={{ color: 'var(--sd-accent)' }} />
        <span className="truncate font-medium">{summaryText}</span>
      </div>

      <div className="pt-3">
        <div className="mb-2 flex items-center justify-between text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
          <span>Mac HiDPI 清晰度缩放（实时生效）</span>
          <span>当前：{scaleModeLabel(currentMode)}</span>
        </div>

        <div className="grid grid-cols-2 gap-1.5">
          {modes.map((mode) => {
            const active = currentMode === mode;
            const locked = !dynamicAllowed && mode !== 'native_1x';
            return (
              <button
                key={mode}
                type="button"
                onClick={() => handleSelectMode(mode)}
                className="flex h-8 items-center justify-between rounded-[6px] px-2.5 text-[12px] font-medium transition-colors duration-100"
                style={{
                  background: active ? 'var(--sd-accent)' : 'var(--sd-bg-subtle)',
                  color: active ? '#FFFFFF' : 'var(--sd-text-primary)',
                  opacity: locked && !active ? 0.78 : 1,
                }}
              >
                <span>{scaleModeLabel(mode)}</span>
                {locked && <Lock size={11} strokeWidth={1.75} style={{ opacity: 0.85 }} />}
              </button>
            );
          })}
        </div>
      </div>

      {(localProHint || displayFeedback) && (
        <div
          className="mt-3 flex items-center justify-between gap-2 rounded-[6px] px-2.5 py-1.5 text-[11px]"
          style={{ background: 'rgba(217, 119, 6, 0.12)', color: 'var(--sd-warning)' }}
        >
          <span className="truncate">
            {displayFeedback
              ? friendlyTransferError(feedback?.code, feedback?.message)
              : '动态超清缩放为 Pro 功能'}
          </span>
          {(localProHint || feedback?.code === 'LICENSE_PRO_REQUIRED') && (
            <button
              type="button"
              onClick={openSettingsWindow}
              className="shrink-0 font-medium underline underline-offset-2"
            >
              去激活
            </button>
          )}
        </div>
      )}
    </div>
  );
}
