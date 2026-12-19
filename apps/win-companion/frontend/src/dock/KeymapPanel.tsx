import { useState } from 'react';
import { motion } from 'motion/react';
import { AlertTriangle, Check, Lock } from 'lucide-react';
import type { KeymapMode, SundeckState } from '../bridge';
import { openSettingsWindow, sendRemoteControlUpdate } from '../bridge';
import { ToneButton, ToneSwitch } from '../components/tone/TonePrimitives';
import { useLanguage } from '../i18n';
import { canUseSession, friendlyTransferError } from './dockHelpers';

interface KeymapPanelProps {
  state: SundeckState;
}

export function KeymapPanel({ state }: KeymapPanelProps) {
  const { lang, t } = useLanguage();
  const [localProHint, setLocalProHint] = useState(false);

  const modes: { mode: KeymapMode; title: string }[] = [
    {
      mode: 'uu_office',
      title: t('Windows Shortcuts (Ctrl ↔ ⌘)', 'Windows 办公快捷键 (Ctrl ↔ ⌘)'),
    },
    {
      mode: 'mac_physical',
      title: t('Mac Physical Layout', 'Mac 键位'),
    },
    {
      mode: 'bypass',
      title: t('Direct Passthrough', '原样输入'),
    },
  ];

  const remote = state.remote_state;
  const available = canUseSession(state) && remote?.capabilities.remote_control === true;
  const currentMode = remote?.keymap_mode ?? 'uu_office';
  const officeAllowed = remote?.capabilities.uu_office_keymap ?? state.license.capabilities.uu_office_keymap;
  const feedback = state.remote_control_feedback;
  const hasKeymapError =
    feedback &&
    !feedback.ok &&
    (feedback.rejected_fields.some((f) => ['keymap_mode', 'keymap_paused'].includes(f)) ||
      feedback.code === 'LICENSE_PRO_REQUIRED');

  const handleSelectMode = (mode: KeymapMode) => {
    const locked = !officeAllowed && mode === 'uu_office';
    setLocalProHint(locked);
    if (!locked) sendRemoteControlUpdate({ keymap_mode: mode });
  };

  return (
    <div className="space-y-3 text-[13px]">
      {!available && (
        <p role="status" className="text-[13px] text-[var(--tone-ink-secondary)]">
          {t('Keymap controls require a confirmed session and host access.', '会话与权益确认后可调整键位。')}
        </p>
      )}

      {remote && !remote.accessibility_granted && (
        <div className="flex items-center gap-2 rounded-[var(--tone-radius-md)] border border-[var(--tone-warning-border)] bg-[var(--tone-warning-soft)] px-2.5 py-2 text-[12px] text-[var(--tone-warning-ink)]">
          <AlertTriangle size={14} strokeWidth={1.75} className="shrink-0" aria-hidden="true" />
          <span>{t('Accessibility permission not granted on Mac yet.', 'Mac 端尚未开启辅助功能权限，授权后生效。')}</span>
        </div>
      )}

      <div className="space-y-1">
        {modes.map((item) => {
          const active = currentMode === item.mode;
          const locked = !officeAllowed && item.mode === 'uu_office';
          return (
            <button
              key={item.mode}
              type="button"
              disabled={!available}
              aria-pressed={available && active}
              data-motion-pill="true"
              onClick={() => handleSelectMode(item.mode)}
              className="sd-dock-menu-item tone-focus relative z-10 justify-between disabled:opacity-50"
            >
              {available && active && (
                <motion.span
                  layoutId="dock-keymap-mode"
                  transition={{ type: 'spring', stiffness: 500, damping: 36 }}
                  aria-hidden="true"
                  className="sd-dock-active-pill pointer-events-none absolute inset-0 -z-10"
                />
              )}
              <span className="min-w-0 truncate">{item.title}</span>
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

      <div className="flex items-center justify-between gap-3 border-t border-[var(--tone-border)] pt-3">
        <div>
          <div className="font-medium text-[var(--tone-ink)]">{t('Pause Keymap Remapping', '暂停转换')}</div>
          <div className="font-mono text-[12px] text-[var(--tone-ink-muted)]">Ctrl+Alt+P</div>
        </div>
        <ToneSwitch
          disabled={!available}
          checked={remote?.keymap_paused ?? false}
          label={t('Pause Keymap Remapping', '暂停转换')}
          onCheckedChange={(next) => sendRemoteControlUpdate({ keymap_paused: next })}
        />
      </div>

      {(localProHint || hasKeymapError) && (
        <div className="flex items-center justify-between gap-2 rounded-[var(--tone-radius-md)] border border-[var(--tone-warning-border)] bg-[var(--tone-warning-soft)] px-2.5 py-2 text-[12px] text-[var(--tone-warning-ink)]">
          <span className="min-w-0 truncate">
            {hasKeymapError
              ? friendlyTransferError(feedback?.code, feedback?.message, lang)
              : t('The selected Mac does not allow Windows shortcuts.', '所选 Mac 暂未提供 Windows 办公快捷键。')}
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
