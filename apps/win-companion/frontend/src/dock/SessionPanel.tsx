import { AlertTriangle, AppWindow, CheckCircle2 } from 'lucide-react';
import { openSettingsWindow, setClipboardPaused, setLocalCursorEnabled, type SundeckState } from '../bridge';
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
  const localCursor = state.local_cursor;
  const cursorEnabled = localCursor?.enabled === true;
  const cursorReason = localCursor?.last_reason ?? '';
  const cursorStatus = !cursorEnabled
    ? t('Off by default. Requires Mac host toggle as well.', '默认关闭，需同时在 Mac 端开启实验开关。')
    : !localCursor?.host_supported
      ? t('This Mac version does not support 0ms cursor sync.', '当前 Mac 版本不支持 0ms 光标同步。')
      : localCursor.phase === 'active'
        ? t('Active. Brief dual cursor may appear at the Mac Dock edge.', '已启用；鼠标停留在 Mac 底部 Dock 区域时可能短暂出现双光标。')
        : localCursor.phase === 'preparing' || localCursor.phase === 'connecting'
          ? t('Connecting to Mac cursor channel…', '正在连接 Mac 光标通道…')
          : cursorReason === 'feature_disabled'
            ? t('Enable the 0ms cursor beta toggle on your Mac.', '请在 Mac 端同步开启「0ms 原生光标（实验）」。')
            : cursorReason === 'animated_cursor_scheme'
              ? t('Animated Windows cursor schemes are not supported.', '当前 Windows 使用动画光标主题，暂不支持替换。')
              : cursorReason === 'helper_unavailable'
                ? t('Cursor helper process is unavailable.', '光标辅助进程不可用，请尝试重启伴侣。')
                : cursorReason === 'helper_not_ready'
                  ? t('Cursor helper is not ready yet.', '光标辅助进程尚未就绪。')
                  : cursorReason === 'unauthorized'
                    ? t('Cursor channel authorization failed. Check pairing.', '光标通道鉴权失败，请检查配对状态。')
                    : cursorReason === 'not_owner'
                      ? t('Waiting for confirmed control of the current stream.', '等待确认当前串流控制权。')
                      : cursorReason === 'physical_input'
                        ? t('Paused briefly after physical mouse/keyboard input on Mac.', 'Mac 本机发生物理输入，已短暂恢复原生光标。')
                        : cursorReason === 'host_reclaim' || cursorReason === 'license_expired' || cursorReason === 'revoked'
                          ? t('Cursor lease was revoked by the Mac host.', '光标租约已被 Mac 端收回。')
                          : t('Waiting for Moonlight foreground and arrow cursor.', '等待 Moonlight 前台且处于默认箭头状态。');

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

      <div className="border-b border-[var(--tone-border)] pb-3">
        <div className="flex items-center justify-between gap-3">
          <span className="font-medium text-[var(--tone-ink)]">
            {t('0ms native cursor (Beta)', '0ms 原生光标（实验）')}
          </span>
          <ToneSwitch
            checked={cursorEnabled}
            onCheckedChange={(checked) => setLocalCursorEnabled(checked)}
            label={t('0ms native cursor (Beta)', '0ms 原生光标（实验）')}
          />
        </div>
        <p role="status" className="mt-1.5 text-[12px] leading-relaxed text-[var(--tone-ink-secondary)]">
          {cursorStatus}
        </p>
      </div>

      <ToneButton variant="secondary" size="sm" onClick={openSettingsWindow} className="w-full">
        <AppWindow aria-hidden="true" size={15} />
        <span>{t('Open dashboard', '打开主控台')}</span>
      </ToneButton>
    </section>
  );
}
