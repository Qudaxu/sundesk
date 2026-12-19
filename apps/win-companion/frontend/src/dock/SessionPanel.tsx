import { AlertTriangle, AppWindow, CheckCircle2 } from 'lucide-react';
import { openSettingsWindow, setClipboardPaused, type SundeckState } from '../bridge';
import { ToneBadge, ToneButton, ToneSwitch } from '../components/tone/TonePrimitives';
import { hostEntitlementLabel } from '../hostLicense';
import { formatMacDisplayName, useLanguage } from '../i18n';
import { canUseSession } from './dockHelpers';

export function SessionPanel({ state }: { state: SundeckState }) {
  const { lang, t } = useLanguage();
  const clipboardPreferred = !state.clipboard_paused;
  const clipboardActive =
    clipboardPreferred &&
    canUseSession(state) &&
    state.remote_state?.clipboard_sync_enabled === true &&
    state.remote_state.capabilities.clipboard_text;
  const clipboardStatus = !clipboardPreferred
    ? t('Paused on this PC.', '已在此电脑暂停。')
    : clipboardActive
      ? t('Sync is on for this session.', '当前会话双向同步已开启。')
      : state.remote_state?.remote_data_paused
        ? t('Remote data paused on the Mac.', 'Mac 已暂停远程数据。')
        : state.remote_state?.clipboard_sync_enabled === false
          ? t('Enable clipboard sync in Devices & Security on your Mac.', '请在 Mac 的「设备与安全」开启剪贴板同步。')
          : t('Sync requires a confirmed session and host access.', '确认会话及 Mac 权益后可同步。');

  const connected = state.sync_state === 'connected';
  const expired = connected && state.license.tier === 'expired';
  const badgeTone = !connected || !state.paired || expired || state.license.tier === 'unknown' ? 'warning' : 'success';

  return (
    <section className="space-y-3 text-[13px]" aria-label={t('Session', '会话')}>
      <div className="space-y-1.5">
        <p className="break-words text-[14px] font-semibold text-[var(--tone-ink)]">
          {formatMacDisplayName(state.server_name, lang) || 'Mac'}
        </p>
        <ToneBadge
          tone={badgeTone}
          size="sm"
          icon={
            badgeTone === 'success' ? (
              <CheckCircle2 size={13} strokeWidth={1.5} />
            ) : (
              <AlertTriangle size={13} strokeWidth={1.5} />
            )
          }
        >
          {hostEntitlementLabel(state, t)}
        </ToneBadge>
      </div>

      <div className="border-y border-[var(--tone-border)] py-3">
        <div className="flex items-center justify-between gap-3">
          <span className="font-medium text-[var(--tone-ink)]">
            {t('Bidirectional clipboard on this PC', '此电脑的双向剪贴板')}
          </span>
          <ToneSwitch
            checked={clipboardPreferred}
            onCheckedChange={(checked) => setClipboardPaused(!checked)}
            label={t('Bidirectional clipboard on this PC', '此电脑的双向剪贴板')}
          />
        </div>
        <p role="status" className="mt-1.5 text-[13px] text-[var(--tone-ink-secondary)]">
          {clipboardStatus}
        </p>
      </div>

      <ToneButton variant="secondary" size="sm" onClick={openSettingsWindow} className="w-full">
        <AppWindow aria-hidden="true" size={15} />
        <span>{t('Open dashboard', '打开主控台')}</span>
      </ToneButton>
    </section>
  );
}
