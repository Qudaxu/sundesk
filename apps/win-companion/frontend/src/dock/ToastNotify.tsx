import { ArrowDown, AlertCircle, CheckCircle2, FolderOpen, X } from 'lucide-react';
import type { DownloadItem } from '../bridge';
import { cancelDownload, openInboxFolder, openReceivedFile } from '../bridge';
import { formatBytes, friendlyTransferError } from './dockHelpers';
import { useLanguage } from '../i18n';

interface ToastNotifyProps {
  item: DownloadItem;
  onMouseEnter: () => void;
  onMouseLeave: () => void;
  onOpenFilesPanel: () => void;
  onDismiss: () => void;
}

export function ToastNotify({
  item,
  onMouseEnter,
  onMouseLeave,
  onOpenFilesPanel,
  onDismiss,
}: ToastNotifyProps) {
  const { lang, t } = useLanguage();
  const isDownloading = item.state === 'downloading';
  const isComplete = item.state === 'complete';
  const isError = item.state === 'error';
  const percent = isComplete
    ? 100
    : item.total_bytes > 0
      ? Math.min(100, Math.floor((item.received_bytes * 100) / item.total_bytes))
      : 0;
  const displayName = item.saved_name ?? item.name;

  return (
    <div
      className="sd-dock-surface flex h-[58px] w-[288px] cursor-pointer items-center gap-2.5 rounded-[10px] px-3"
      onMouseEnter={onMouseEnter}
      onMouseLeave={onMouseLeave}
      onClick={onOpenFilesPanel}
    >
      <div
        className="flex size-7 shrink-0 items-center justify-center rounded-md"
        style={{
          background: isError
            ? 'rgba(220, 38, 38, 0.12)'
            : isComplete
              ? 'rgba(22, 163, 74, 0.12)'
              : 'var(--sd-accent-subtle)',
          color: isError ? 'var(--sd-danger)' : isComplete ? 'var(--sd-success)' : 'var(--sd-accent)',
        }}
      >
        {isError ? (
          <AlertCircle size={15} strokeWidth={1.75} />
        ) : isComplete ? (
          <CheckCircle2 size={15} strokeWidth={1.75} />
        ) : (
          <ArrowDown size={15} strokeWidth={1.75} />
        )}
      </div>

      <div className="min-w-0 flex-1">
        <div className="flex items-center justify-between gap-2 text-[12px] font-medium leading-[16px]">
          <span className="truncate">
            {isComplete
              ? t(`Received "${displayName}"`, `已收到「${displayName}」`)
              : isError
                ? displayName
                : t(`Receiving "${displayName}"`, `正在接收「${displayName}」`)}
          </span>
          {isDownloading && (
            <span className="tabular-nums shrink-0 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
              {percent}%
            </span>
          )}
        </div>

        {isDownloading ? (
          <div
            className="mt-1.5 h-1 overflow-hidden rounded-full"
            style={{ background: 'var(--sd-border-subtle)' }}
          >
            <div
              className="h-full rounded-full transition-[width] duration-150"
              style={{ width: `${percent}%`, background: 'var(--sd-accent)' }}
            />
          </div>
        ) : (
          <p className="mt-0.5 truncate text-[11px] leading-[15px]" style={{ color: 'var(--sd-text-secondary)' }}>
            {isError
              ? friendlyTransferError(item.code, item.error, lang)
              : t(`${formatBytes(item.total_bytes)} · Saved to SunDeckInbox`, `${formatBytes(item.total_bytes)} · 已存至 SunDeckInbox`)}
          </p>
        )}
      </div>

      <div className="flex shrink-0 items-center gap-1" onClick={(e) => e.stopPropagation()}>
        {isComplete && (
          <button
            type="button"
            onClick={() => (item.saved_path ? openReceivedFile(item.saved_path) : openInboxFolder())}
            className="inline-flex h-7 items-center gap-1 rounded-[6px] px-2 text-[11px] font-medium transition-colors"
            style={{
              background: 'var(--sd-accent)',
              color: '#FFFFFF',
            }}
          >
            <FolderOpen size={12} strokeWidth={1.75} />
            {t('Open Folder', '打开文件夹')}
          </button>
        )}
        {isDownloading ? (
          <button
            type="button"
            title={t('Cancel Download', '取消接收')}
            onClick={() => cancelDownload(item.id)}
            className="flex size-6 items-center justify-center rounded-[6px] transition-colors hover:opacity-80"
            style={{ color: 'var(--sd-text-secondary)' }}
          >
            <X size={13} strokeWidth={1.75} />
          </button>
        ) : (
          <button
            type="button"
            title={t('Dismiss', '关闭通知')}
            onClick={onDismiss}
            className="flex size-6 items-center justify-center rounded-[6px] transition-colors hover:opacity-80"
            style={{ color: 'var(--sd-text-tertiary)' }}
          >
            <X size={13} strokeWidth={1.75} />
          </button>
        )}
      </div>
    </div>
  );
}
