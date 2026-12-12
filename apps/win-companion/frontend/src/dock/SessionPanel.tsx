import { AppWindow } from 'lucide-react';
import { openSettingsWindow, setClipboardPaused, type SundeckState } from '../bridge';
import { hostEntitlementLabel } from '../hostLicense';
import { formatMacDisplayName, useLanguage } from '../i18n';

export function SessionPanel({ state }: { state: SundeckState }) {
  const { lang, t } = useLanguage();
  const clipboardPreferred = !state.clipboard_paused;
  const clipboardActive = clipboardPreferred && state.sync_state === 'connected' &&
    state.setup_status.companion_session_status === 'confirmed' &&
    state.remote_state?.clipboard_sync_enabled === true &&
    state.remote_state.capabilities.clipboard_text &&
    ['pro', 'trial'].includes(state.license.tier);
  const clipboardStatus = !clipboardPreferred ? t('Paused on this PC.', '已在此电脑暂停。')
    : clipboardActive ? t('Sync is on for this session.', '当前会话双向同步已开启。')
    : t('Sync is unavailable in the current session.', '当前会话暂不可同步。');

  return (
    <section className="sd-dock-surface space-y-3 rounded-xl p-3.5 text-sm" aria-label={t('Session', '会话')}>
      <div>
        <p className="break-words font-semibold">{formatMacDisplayName(state.server_name, lang) || 'Mac'}</p>
        <p className="mt-1 text-[var(--sd-text-secondary)]">{hostEntitlementLabel(state, t)}</p>
      </div>
      <div className="border-y border-[var(--sd-border-subtle)] py-3">
        <label className="flex items-center justify-between gap-3 font-medium">
          {t('Bidirectional clipboard on this PC', '此电脑的双向剪贴板')}
          <input type="checkbox" role="switch" checked={clipboardPreferred}
            onChange={(event) => setClipboardPaused(!event.target.checked)} />
        </label>
        <p role="status" className="mt-1 text-xs text-[var(--sd-text-secondary)]">{clipboardStatus}</p>
      </div>
      <button type="button" onClick={openSettingsWindow} className="sd-dock-menu-item">
        <AppWindow aria-hidden size={15} /> {t('Open dashboard', '打开主控台')}
      </button>
    </section>
  );
}
