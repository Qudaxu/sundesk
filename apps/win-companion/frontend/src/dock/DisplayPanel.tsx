import { useState } from 'react';
import { motion } from 'motion/react';
import { Check, Lock } from 'lucide-react';
import type { DisplayScaleMode, QualityPreset, SundeckState } from '../bridge';
import { openSettingsWindow, sendRemoteControlUpdate, setQualityPreset } from '../bridge';
import { ToneButton, ToneSegmented } from '../components/tone/TonePrimitives';
import { useLanguage } from '../i18n';
import { canUseSession, friendlyTransferError, scaleModeLabel } from './dockHelpers';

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
  const modes =
    vd?.available_scale_modes && vd.available_scale_modes.length > 0
      ? vd.available_scale_modes
      : DEFAULT_SCALE_MODES;
  const dynamicAllowed = remote?.capabilities.dynamic_hidpi ?? state.license.capabilities.dynamic_hidpi;
  const available = canUseSession(state) && remote?.capabilities.remote_control === true;
  const feedback = state.remote_control_feedback;
  const displayFeedback =
    feedback &&
    !feedback.ok &&
    (feedback.rejected_fields.includes('display_scale_mode') ||
      feedback.code === 'CONTROL_DISPLAY_NOT_ACTIVE' ||
      feedback.code === 'CONTROL_APPLY_FAILED' ||
      feedback.code === 'LICENSE_PRO_REQUIRED');

  const handleSelectMode = (mode: DisplayScaleMode) => {
    const locked = !dynamicAllowed && mode !== 'native_1x';
    setLocalProHint(locked);
    if (available && !locked && vd?.active) sendRemoteControlUpdate({ display_scale_mode: mode });
  };

  const handleQualityPreset = (preset: QualityPreset) => {
    if (state.quality_preset === preset) return;
    setQualityPreset(preset);
  };

  if (section === 'display') {
    return (
      <div className="space-y-2.5 text-[13px]">
        {!available && (
          <p role="status" className="text-[13px] text-[var(--tone-ink-secondary)]">
            {t('Display scaling requires a confirmed session and host access.', '会话与权益确认后可调整缩放。')}
          </p>
        )}

        <div className="space-y-1">
          {modes.map((mode) => {
            const active = currentMode === mode;
            const locked = !dynamicAllowed && mode !== 'native_1x';
            return (
              <button
                key={mode}
                type="button"
                disabled={!available || !vd?.active}
                aria-pressed={available && active}
                data-motion-pill="true"
                onClick={() => handleSelectMode(mode)}
                className="sd-dock-menu-item tone-focus relative z-10 justify-between disabled:opacity-50"
              >
                {available && active && (
                  <motion.span
                    layoutId="dock-display-scale"
                    transition={{ type: 'spring', stiffness: 500, damping: 36 }}
                    aria-hidden="true"
                    className="sd-dock-active-pill pointer-events-none absolute inset-0 -z-10"
                  />
                )}
                <span>{scaleModeLabel(mode, lang)}</span>
                {locked ? (
                  <Lock size={13} strokeWidth={1.75} className="shrink-0 text-[var(--tone-warning-ink)]" aria-hidden="true" />
                ) : available && active ? (
                  <motion.span
                    initial={{ scale: 0.6, opacity: 0 }}
                    animate={{ scale: 1, opacity: 1 }}
                    transition={{ duration: 0.14 }}
                    className="inline-flex shrink-0"
                    aria-hidden="true"
                  >
                    <Check size={14} strokeWidth={2} className="text-[var(--tone-ink)]" />
                  </motion.span>
                ) : null}
              </button>
            );
          })}
        </div>

        <p className="text-[13px] text-[var(--tone-ink-muted)]">
          {vd?.active
            ? t('Applies immediately', '即时生效')
            : vd?.is_standby
              ? t('Virtual display active when streaming', '连接画面后即可调节')
              : t('Using physical Mac display', '当前使用 Mac 物理屏')}
        </p>

        {(localProHint || displayFeedback) && (
          <div className="flex items-center justify-between gap-2 rounded-[var(--tone-radius-md)] border border-[var(--tone-warning-border)] bg-[var(--tone-warning-soft)] px-2.5 py-2 text-[12px] text-[var(--tone-warning-ink)]">
            <span className="min-w-0 truncate">
              {displayFeedback
                ? friendlyTransferError(feedback?.code, feedback?.message, lang)
                : t('The selected Mac does not allow this scale.', '所选 Mac 暂无此缩放能力。')}
            </span>
            {state.license.tier === 'expired' && feedback?.code === 'LICENSE_PRO_REQUIRED' && (
              <ToneButton variant="link" size="xs" onClick={openSettingsWindow}>
                {t('Activate', '去激活')}
              </ToneButton>
            )}
          </div>
        )}
      </div>
    );
  }

  return (
    <div className="space-y-3 text-[13px]">
      <div className="space-y-1">
        {(
          [
            { id: 'office', label: t('Crisp Text', '办公清晰') },
            { id: 'smooth', label: t('Smooth Media', '影音流畅') },
          ] as const
        ).map((item) => {
          const active = state.quality_preset === item.id;
          return (
            <button
              key={item.id}
              type="button"
              aria-pressed={active}
              data-motion-pill="true"
              onClick={() => handleQualityPreset(item.id)}
              className="sd-dock-menu-item tone-focus relative z-10 justify-between"
            >
              {active && (
                <motion.span
                  layoutId="dock-quality-preset"
                  transition={{ type: 'spring', stiffness: 500, damping: 36 }}
                  aria-hidden="true"
                  className="sd-dock-active-pill pointer-events-none absolute inset-0 -z-10"
                />
              )}
              <span>{item.label}</span>
              {active && (
                <motion.span
                  initial={{ scale: 0.6, opacity: 0 }}
                  animate={{ scale: 1, opacity: 1 }}
                  transition={{ duration: 0.14 }}
                  className="inline-flex shrink-0"
                  aria-hidden="true"
                >
                  <Check size={14} strokeWidth={2} className="text-[var(--tone-ink)]" />
                </motion.span>
              )}
            </button>
          );
        })}
      </div>

      <div className="border-t border-[var(--tone-border)] pt-2.5">
        <ToneSegmented
          fullWidth
          ariaLabel={t('Refresh Rate Policy', '刷新率策略')}
          value={state.refresh_policy}
          onChange={(val) => setQualityPreset(state.quality_preset, val)}
          options={[
            { value: 'auto_high', label: t('Auto High Hz', '自动高刷') },
            { value: 'lock_60', label: t('Lock 60 Hz', '锁定 60 Hz') },
          ]}
        />
      </div>

      {state.quality_preset === 'office' && state.setup_status.yuv444_degraded_to_420 && (
        <p className="text-[13px] text-[var(--tone-ink-muted)]">
          {t('Your GPU automatically uses low-latency HD mode.', '当前显卡自动采用流畅高清模式。')}
        </p>
      )}

      <p role="status" className="text-[13px] leading-relaxed text-[var(--tone-ink-muted)]">
        {state.setup_status.reconnect_pending
          ? t('Saved. End the picture in Moonlight, then connect again to apply.', '已保存，重新连接后生效。')
          : t('Changes apply on next connection', '切换需重新连接')}
      </p>
    </div>
  );
}
