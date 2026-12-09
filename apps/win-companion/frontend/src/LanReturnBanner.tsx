import { LoaderCircle, Wifi, X } from 'lucide-react';
import { reconnectRemoteStream } from './bridge';
import { useLanguage } from './i18n';

interface LanReturnBannerProps {
  launching?: boolean;
  compact?: boolean;
  onDismiss?: () => void;
}

export function LanReturnBanner({
  launching = false,
  compact = false,
  onDismiss,
}: LanReturnBannerProps) {
  const { t } = useLanguage();
  const label = t(
    'Back on local network · Switch to Direct HD',
    '已回到局域网 · 切换局域网直连高清',
  );

  return (
    <div
      className={
        compact
          ? 'sd-dock-surface inline-flex items-center gap-1.5 rounded-[8px] px-2.5 py-1.5 text-[11.5px] font-medium shadow-sm'
          : 'inline-flex items-center gap-1.5 rounded-[8px] px-3 py-1.5 text-[12px] font-medium'
      }
      style={{
        background: 'var(--sd-accent-subtle)',
        color: 'var(--sd-accent)',
        border: '1px solid var(--sd-accent)',
      }}
    >
      <button
        type="button"
        disabled={launching}
        onClick={reconnectRemoteStream}
        className="inline-flex items-center gap-1.5 text-left transition-opacity disabled:opacity-50"
      >
        {launching ? (
          <LoaderCircle size={13} className="shrink-0 animate-spin" />
        ) : (
          <Wifi size={13} className="shrink-0" />
        )}
        <span className="whitespace-nowrap">{label}</span>
      </button>
      {onDismiss && (
        <button
          type="button"
          aria-label={t('Dismiss local network notice', '关闭局域网提示')}
          onClick={onDismiss}
          className="ml-0.5 rounded p-0.5 opacity-75 transition-opacity hover:opacity-100"
        >
          <X size={12} />
        </button>
      )}
    </div>
  );
}
