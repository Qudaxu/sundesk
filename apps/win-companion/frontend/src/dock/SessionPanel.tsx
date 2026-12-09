import { AppWindow, Power, Settings } from 'lucide-react';
import type { SundeckState } from '../bridge';
import {
  disconnectRemote,
  openSettingsWindow,
  sendRemoteControlUpdate,
  setClipboardPaused,
  switchToWindows,
} from '../bridge';
import { formatMacDisplayName, useLanguage } from '../i18n';
import { LanReturnBanner } from '../LanReturnBanner';

interface SessionPanelProps {
  state: SundeckState;
  showSessionActions?: boolean;
}

function SessionSwitch({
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

export function SessionPanel({ state, showSessionActions = true }: SessionPanelProps) {
  const { lang, t } = useLanguage();
  const connected = state.sync_state === 'connected';
  const remote = state.remote_state;
  const preventSleep = remote?.prevent_sleep_enabled ?? false;
  const clipboardEnabled = !state.clipboard_paused && (remote?.clipboard_sync_enabled ?? true);

  const toggleClipboard = (enabled: boolean) => {
    setClipboardPaused(!enabled);
    if (connected) {
      sendRemoteControlUpdate({ clipboard_sync_enabled: enabled });
    }
  };

  return (
    <div className="sd-dock-surface w-full rounded-[12px] p-3.5 text-[12px]">
      <div className="pb-2.5" style={{ borderBottom: '1px solid var(--sd-border-subtle)' }}>
        <div className="font-medium">{formatMacDisplayName(state.server_name, lang) || t('Mac Host', 'Mac 主机')}</div>
        <div className="tabular-nums mt-0.5 flex items-center gap-1.5 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
          <span
            className="size-1.5 rounded-full"
            style={{ background: connected ? 'var(--sd-success)' : 'var(--sd-warning)' }}
          />
          <span>
            {connected
              ? t(
                  `Connected securely${state.rtt_ms !== null ? ` · ${state.rtt_ms} ms` : ''}`,
                  `已安全连接${state.rtt_ms !== null ? ` · 延迟 ${state.rtt_ms} ms` : ''}`,
                )
              : t('Reconnecting…', '正在尝试重连')}
          </span>
        </div>
      </div>

      <div className="space-y-2.5 py-2.5">
        <div className="flex items-center justify-between gap-3">
          <span className="font-medium">{t('Keep Mac Awake', '保持 Mac 不休眠')}</span>
          <SessionSwitch
            checked={preventSleep}
            label={t('Keep Mac Awake', '保持 Mac 不休眠')}
            onChange={(next) => sendRemoteControlUpdate({ prevent_sleep_enabled: next })}
          />
        </div>

        <div className="flex items-center justify-between gap-3 pt-2" style={{ borderTop: '1px solid var(--sd-border-subtle)' }}>
          <span className="font-medium">{t('Bidirectional Clipboard Sync', '双向剪贴板同步')}</span>
          <SessionSwitch
            checked={clipboardEnabled}
            label={t('Bidirectional Clipboard Sync', '双向剪贴板同步')}
            onChange={toggleClipboard}
          />
        </div>
      </div>

      <div className="space-y-1.5 pt-2.5" style={{ borderTop: '1px solid var(--sd-border-subtle)' }}>
        {state.setup_status.lan_return_available && (
          <div className="pb-1">
            <LanReturnBanner launching={state.setup_status.stream_launching} />
          </div>
        )}
        {showSessionActions && <button
          type="button"
          onClick={switchToWindows}
          className="flex h-8 w-full items-center gap-2 rounded-[6px] px-2.5 font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
          style={{ background: 'var(--sd-bg-subtle)' }}
        >
          <AppWindow size={14} strokeWidth={1.75} />
          <span>{t('Return to Windows', '返回控制端')}</span>
        </button>}

        <button
          type="button"
          onClick={openSettingsWindow}
          className="flex h-8 w-full items-center gap-2 rounded-[6px] px-2.5 font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
          style={{ background: 'var(--sd-bg-subtle)' }}
        >
          <Settings size={14} strokeWidth={1.75} />
          <span>{t('Open SunDeck Dashboard', '打开 SunDeck 主控台')}</span>
        </button>

        {showSessionActions && <button
          type="button"
          onClick={disconnectRemote}
          className="flex h-8 w-full items-center gap-2 rounded-[6px] px-2.5 font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
          style={{ color: 'var(--sd-danger)' }}
        >
          <Power size={14} strokeWidth={1.75} />
          <span>{t('End Stream', '断开远程连接')}</span>
        </button>}
      </div>
    </div>
  );
}
