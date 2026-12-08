import { useState } from 'react';
import { AlertTriangle, Lock } from 'lucide-react';
import type { KeymapMode, SundeckState } from '../bridge';
import { openSettingsWindow, sendRemoteControlUpdate } from '../bridge';
import { friendlyTransferError } from './dockHelpers';
import { useLanguage } from '../i18n';

interface KeymapPanelProps {
  state: SundeckState;
}

function MiniSwitch({
  checked,
  label,
  onChange,
}: {
  checked: boolean;
  label: string;
  onChange: (next: boolean) => void;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      aria-label={label}
      onClick={() => onChange(!checked)}
      className="relative h-5 w-9 shrink-0 rounded-full transition-colors duration-100"
      style={{ background: checked ? 'var(--sd-accent)' : 'var(--sd-border-default)' }}
    >
      <span
        className={`absolute top-0.5 left-0.5 size-4 rounded-full bg-white shadow transition-transform duration-100 ${
          checked ? 'translate-x-4' : 'translate-x-0'
        }`}
      />
    </button>
  );
}

export function KeymapPanel({ state }: KeymapPanelProps) {
  const { lang, t } = useLanguage();
  const [localProHint, setLocalProHint] = useState(false);
  const modes: { mode: KeymapMode; title: string; subtitle: string }[] = [
    {
      mode: 'uu_office',
      title: t('Windows Shortcuts (Ctrl ↔ ⌘)', 'Windows 办公快捷键 (Ctrl ↔ ⌘)'),
      subtitle: t('Use Ctrl+C/V to copy & paste and Alt+Tab to switch apps', 'Ctrl+C/V 直接复制粘贴，Alt+Tab 切应用'),
    },
    {
      mode: 'mac_physical',
      title: t('Mac Physical Layout', 'Mac 键盘手感'),
      subtitle: t('Map Alt to Command to match a physical Mac keyboard', 'Alt 作为 Command，贴近 Mac 物理布局'),
    },
    {
      mode: 'bypass',
      title: t('Direct Passthrough', '原始直通'),
      subtitle: t('No key remapping — best for games or troubleshooting', '不做转换，适合游戏或排查按键'),
    },
  ];
  const remote = state.remote_state;
  const currentMode = remote?.keymap_mode ?? 'uu_office';
  const officeAllowed = remote?.capabilities.uu_office_keymap ?? state.license.capabilities.uu_office_keymap;
  const feedback = state.remote_control_feedback;
  const hasKeymapError =
    feedback &&
    !feedback.ok &&
    (feedback.rejected_fields.some((f) =>
      ['keymap_mode', 'keymap_paused', 'cursor_guard_enabled', 'terminal_bypass_enabled'].includes(f),
    ) ||
      feedback.code === 'LICENSE_PRO_REQUIRED');

  const handleSelectMode = (mode: KeymapMode) => {
    const locked = !officeAllowed && mode === 'uu_office';
    setLocalProHint(locked);
    sendRemoteControlUpdate({ keymap_mode: mode });
  };

  return (
    <div className="sd-dock-surface w-full rounded-[12px] p-3.5 text-[12px]">
      {remote && !remote.accessibility_granted && (
        <div
          className="mb-2.5 flex items-center gap-2 rounded-[6px] px-2.5 py-1.5 text-[11px]"
          style={{ background: 'rgba(217, 119, 6, 0.12)', color: 'var(--sd-warning)' }}
        >
          <AlertTriangle size={13} strokeWidth={1.75} className="shrink-0" />
          <span>{t('Accessibility permission not granted on Mac yet — changes apply once enabled.', 'Mac 端尚未开启键盘顺手权限，设置将在授权后生效')}</span>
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
              onClick={() => handleSelectMode(item.mode)}
              className="w-full rounded-[6px] px-2.5 py-2 text-left transition-colors duration-100"
              style={{
                background: active ? 'var(--sd-accent-subtle)' : 'var(--sd-bg-subtle)',
                border: active ? '1px solid var(--sd-accent)' : '1px solid transparent',
              }}
            >
              <div className="flex items-center justify-between gap-2">
                <span
                  className="font-medium"
                  style={{ color: active ? 'var(--sd-accent)' : 'var(--sd-text-primary)' }}
                >
                  {item.title}
                </span>
                {locked && <Lock size={11} strokeWidth={1.75} style={{ color: 'var(--sd-warning)' }} />}
              </div>
              <p className="mt-0.5 text-[11px] leading-[15px]" style={{ color: 'var(--sd-text-secondary)' }}>
                {item.subtitle}
              </p>
            </button>
          );
        })}
      </div>

      <div className="mt-3 space-y-2.5 pt-2.5" style={{ borderTop: '1px solid var(--sd-border-subtle)' }}>
        <div className="flex items-center justify-between gap-3">
          <div>
            <div className="font-medium">{t('Pause Keymap Remapping', '暂停键位转换')}</div>
            <div className="text-[11px]" style={{ color: 'var(--sd-text-tertiary)' }}>{t('Shortcut Ctrl+Alt+P', '快捷键 Ctrl+Alt+P')}</div>
          </div>
          <MiniSwitch
            checked={remote?.keymap_paused ?? false}
            label={t('Pause Keymap Remapping', '暂停键位转换')}
            onChange={(next) => sendRemoteControlUpdate({ keymap_paused: next })}
          />
        </div>

        <div className="flex items-center justify-between gap-3 pt-2" style={{ borderTop: '1px solid var(--sd-border-subtle)' }}>
          <div className="font-medium">{t('Prevent Remote Cursor Hiding', '防止远程鼠标光标消失')}</div>
          <MiniSwitch
            checked={remote?.cursor_guard_enabled ?? true}
            label={t('Prevent Remote Cursor Hiding', '防止远程鼠标光标消失')}
            onChange={(next) => sendRemoteControlUpdate({ cursor_guard_enabled: next })}
          />
        </div>

        <div className="flex items-center justify-between gap-3 pt-2" style={{ borderTop: '1px solid var(--sd-border-subtle)' }}>
          <div className="font-medium">{t('Keep Raw Ctrl in Terminals', '终端应用自动保留原始 Ctrl')}</div>
          <MiniSwitch
            checked={remote?.terminal_bypass_enabled ?? true}
            label={t('Keep Raw Ctrl in Terminals', '终端应用自动保留原始 Ctrl')}
            onChange={(next) => sendRemoteControlUpdate({ terminal_bypass_enabled: next })}
          />
        </div>
      </div>

      {(localProHint || hasKeymapError) && (
        <div
          className="mt-3 flex items-center justify-between gap-2 rounded-[6px] px-2.5 py-1.5 text-[11px]"
          style={{ background: 'rgba(217, 119, 6, 0.12)', color: 'var(--sd-warning)' }}
        >
          <span className="truncate">
            {hasKeymapError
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
