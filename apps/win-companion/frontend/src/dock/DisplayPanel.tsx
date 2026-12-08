import { useState } from 'react';
import { Lock, Monitor, RefreshCw } from 'lucide-react';
import type { DisplayScaleMode, QualityPreset, SundeckState } from '../bridge';
import {
  openSettingsWindow, reconnectRemoteStream, sendRemoteControlUpdate, setQualityPreset,
} from '../bridge';
import { friendlyTransferError, scaleModeLabel } from './dockHelpers';
import { useLanguage } from '../i18n';

interface DisplayPanelProps {
  state: SundeckState;
  section: 'display' | 'quality';
}

const DEFAULT_SCALE_MODES: DisplayScaleMode[] = ['auto', 'hidpi_2x', 'hidpi_1_5x', 'native_1x'];

export function DisplayPanel({ state, section }: DisplayPanelProps) {
  const { lang, t } = useLanguage();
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
    ? t(
        `Virtual Display ${vd.logical_width ?? '—'}×${vd.logical_height ?? '—'} · ${scaleModeLabel(currentMode, lang)} · ${vd.refresh_rate ?? 60}Hz`,
        `虚拟屏 ${vd.logical_width ?? '—'}×${vd.logical_height ?? '—'} · ${scaleModeLabel(currentMode, lang)} · ${vd.refresh_rate ?? 60}Hz`,
      )
    : vd?.is_standby
      ? t('Mac virtual display in standby — active when streaming', 'Mac 虚拟屏待机中，连接画面后即可调节')
      : t('Using physical Mac display', '当前使用 Mac 物理屏');

  const handleSelectMode = (mode: DisplayScaleMode) => {
    const locked = !dynamicAllowed && mode !== 'native_1x';
    if (locked) {
      setLocalProHint(true);
    } else {
      setLocalProHint(false);
    }
    if (!locked && vd?.active) sendRemoteControlUpdate({ display_scale_mode: mode });
  };

  const handleQualityPreset = (preset: QualityPreset) => {
    if (state.quality_preset === preset) return;
    setQualityPreset(preset);
  };

  return (
    <div className="sd-dock-surface w-full rounded-[12px] p-3.5 text-[12px]">
      {section === 'display' && <><div className="flex items-center gap-2 pb-2.5" style={{ borderBottom: '1px solid var(--sd-border-subtle)' }}>
        <Monitor size={14} strokeWidth={1.75} style={{ color: 'var(--sd-accent)' }} />
        <span className="truncate font-medium">{summaryText}</span>
      </div>

      <div className="pt-3">
        <div className="mb-2 flex items-center justify-between text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
          <span>{t('Mac HiDPI Scaling (Live)', 'Mac HiDPI 清晰度缩放（实时生效）')}</span>
          <span>{t('Current:', '当前：')}{scaleModeLabel(currentMode, lang)}</span>
        </div>

        <div className="grid grid-cols-2 gap-1.5">
          {modes.map((mode) => {
            const active = currentMode === mode;
            const locked = !dynamicAllowed && mode !== 'native_1x';
            return (
              <button
                key={mode}
                type="button"
                disabled={!vd?.active}
                onClick={() => handleSelectMode(mode)}
                className="flex h-8 items-center justify-between rounded-[6px] px-2.5 text-[12px] font-medium transition-colors duration-100"
                style={{
                  background: active ? 'var(--sd-accent)' : 'var(--sd-bg-subtle)',
                  color: active ? '#FFFFFF' : 'var(--sd-text-primary)',
                  opacity: locked && !active ? 0.78 : 1,
                }}
              >
                <span>{scaleModeLabel(mode, lang)}</span>
                {locked && <Lock size={11} strokeWidth={1.75} style={{ opacity: 0.85 }} />}
              </button>
            );
          })}
        </div>
      </div></>}

      {section === 'quality' && <div>
        <div className="mb-2 flex items-center justify-between text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
          <span>{t('Stream Quality Preset', '画质场景预设')}</span>
          <span>{state.quality_preset === 'office' ? t('Crisp Text', '办公清晰') : t('Smooth Media', '影音流畅')}</span>
        </div>
        <div className="mt-2 flex gap-1.5">
          <button type="button" className="sd-dock-menu-item" aria-pressed={state.refresh_policy === 'auto_high'}
            onClick={() => setQualityPreset(state.quality_preset, 'auto_high')}>{t('Auto High Hz', '自动高刷')}</button>
          <button type="button" className="sd-dock-menu-item" aria-pressed={state.refresh_policy === 'lock_60'}
            onClick={() => setQualityPreset(state.quality_preset, 'lock_60')}>{t('Lock 60 Hz', '锁定 60 Hz')}</button>
        </div>

        <div className="grid grid-cols-2 gap-1.5">
          {([
            { id: 'office', label: t('Crisp Text', '办公清晰'), desc: t('4:4:4 sharp text', '文字锐利') },
            { id: 'smooth', label: t('Smooth Media', '影音流畅'), desc: t('Lower bandwidth', '更省流量') },
          ] as const).map((item) => {
            const active = state.quality_preset === item.id;
            return (
              <button
                key={item.id}
                type="button"
                onClick={() => handleQualityPreset(item.id)}
                className="flex flex-col items-start rounded-[6px] px-2.5 py-1.5 text-left transition-colors duration-100"
                style={{
                  background: active ? 'var(--sd-accent)' : 'var(--sd-bg-subtle)',
                  color: active ? '#FFFFFF' : 'var(--sd-text-primary)',
                }}
              >
                <span className="text-[12px] font-medium">{item.label}</span>
                <span className="text-[10px]" style={{ opacity: active ? 0.88 : 0.72 }}>{item.desc}</span>
              </button>
            );
          })}
        </div>

        {state.quality_preset === 'office' && state.setup_status.yuv444_degraded_to_420 && (
          <p className="mt-2 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
            {t('Your GPU automatically uses low-latency HD mode for smooth decoding.', '当前显卡自动采用流畅高清模式以保证低延迟。')}
          </p>
        )}

        {state.setup_status.reconnect_pending && (
          <div
            className="mt-2.5 flex items-center justify-between gap-2 rounded-[6px] px-2.5 py-1.5 text-[11px]"
            style={{ background: 'var(--sd-bg-subtle)', color: 'var(--sd-text-primary)' }}
          >
            <span className="truncate">{t('Saved — reconnect stream to apply', '已保存，重新连接画面后生效')}</span>
            <button
              type="button"
              disabled={state.setup_status.stream_launching}
              onClick={reconnectRemoteStream}
              className="inline-flex shrink-0 items-center gap-1 rounded px-2 py-0.5 font-medium text-white disabled:opacity-50"
              style={{ background: 'var(--sd-accent)' }}
            >
              <RefreshCw size={10} />{t('Reconnect', '立即重连')}
            </button>
          </div>
        )}
      </div>}

      {section === 'display' && (localProHint || displayFeedback) && (
        <div
          className="mt-3 flex items-center justify-between gap-2 rounded-[6px] px-2.5 py-1.5 text-[11px]"
          style={{ background: 'rgba(217, 119, 6, 0.12)', color: 'var(--sd-warning)' }}
        >
          <span className="truncate">
            {displayFeedback
              ? friendlyTransferError(feedback?.code, feedback?.message, lang)
              : t('Trial ended — activate your SunDeck lifetime license.', '试用已到期，请激活 SunDeck 永久授权')}
          </span>
          {(localProHint || feedback?.code === 'LICENSE_PRO_REQUIRED') && (
            <button
              type="button"
              onClick={openSettingsWindow}
              className="shrink-0 font-medium underline underline-offset-2"
            >
              {t('Activate', '去激活')}
            </button>
          )}
        </div>
      )}
    </div>
  );
}
