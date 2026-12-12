import { fileSendAvailability } from '../hostLicense';
import { useEffect, useState } from 'react';
import { ArrowDown, ArrowUp, FolderOpen, Lock, UploadCloud, X } from 'lucide-react';
import type { DownloadItem, SundeckState, UploadItem } from '../bridge';
import {
  cancelDownload,
  chooseFiles,
  openInboxFolder,
  openReceivedFile,
  openSettingsWindow,
  sendDroppedFiles,
} from '../bridge';
import { formatBytes, friendlyTransferError, hasDroppedDirectory } from './dockHelpers';
import { useLanguage } from '../i18n';

interface FilesPanelProps {
  state: SundeckState;
  externalFolderNotice?: boolean;
  externalProNotice?: boolean;
}

type MergedTransfer =
  | { kind: 'download'; sortOrder: number; item: DownloadItem }
  | { kind: 'upload'; sortOrder: number; item: UploadItem };

export function FilesPanel({ state, externalFolderNotice = false, externalProNotice = false }: FilesPanelProps) {
  const { lang, t } = useLanguage();
  const [dragOver, setDragOver] = useState(false);
  const [folderWarning, setFolderWarning] = useState(externalFolderNotice);
  const [proDropBlocked, setProDropBlocked] = useState(false);
  useEffect(() => {
    if (externalFolderNotice) setFolderWarning(true);
  }, [externalFolderNotice]);
  const fileSend = fileSendAvailability(state);
  const uploadBlocked = fileSend !== 'available';
  const trialEnded = fileSend === 'expired';

  const recentTransfers: MergedTransfer[] = [
    ...state.downloads.map((item, idx) => ({
      kind: 'download' as const,
      sortOrder: (item.started_at ?? 0) * 1000 + idx,
      item,
    })),
    ...state.uploads.map((item, idx) => ({
      kind: 'upload' as const,
      sortOrder: 1000 + idx,
      item,
    })),
  ]
    .reverse()
    .slice(0, 5);

  return (
    <div className="sd-dock-surface w-full rounded-[12px] p-3.5 text-[12px]">
      {state.last_error && (
        <p role="status" className="mb-2 text-[var(--sd-warning)]">{state.last_error}</p>
      )}
      <div
        onDragOver={(e) => {
          e.preventDefault();
          e.dataTransfer.dropEffect = 'copy';
          setDragOver(true);
        }}
        onDragLeave={() => setDragOver(false)}
        onDrop={(e) => {
          e.preventDefault();
          setDragOver(false);
          if (uploadBlocked) {
            setFolderWarning(false);
            setProDropBlocked(true);
            return;
          }
          if (hasDroppedDirectory(e.dataTransfer)) {
            setFolderWarning(true);
            return;
          }
          setFolderWarning(false);
          const dropped = Array.from(e.dataTransfer.files);
          if (dropped.length > 0) {
            sendDroppedFiles(dropped);
          }
        }}
        className="flex h-[68px] flex-col items-center justify-center rounded-[10px] border border-dashed px-3 text-center transition-colors duration-100"
        style={{
          borderColor: dragOver ? 'var(--sd-accent)' : 'var(--sd-border-default)',
          background: dragOver ? 'var(--sd-accent-subtle)' : 'var(--sd-bg-subtle)',
        }}
      >
        <div className="flex items-center gap-1.5 text-[12px]">
          <UploadCloud size={14} strokeWidth={1.75} style={{ color: 'var(--sd-accent)' }} />
          <span>{trialEnded ? t('Trial ended — activate license', '试用已到期，请激活 SunDeck 永久授权')
            : uploadBlocked ? t('File sending unavailable. Check Mac status.', '暂时无法发送文件，请检查 Mac 状态。')
              : t('Drop files to send to Mac, or', '拖文件到此处发往 Mac，或')}</span>
          {!uploadBlocked && (
          <button
            type="button"
            onClick={chooseFiles}
            className="font-medium underline-offset-2 hover:underline"
            style={{ color: 'var(--sd-accent)' }}
          >
            {t('Browse', '选择并发送')}
          </button>
          )}
        </div>
        {uploadBlocked ? (
          <div className="mt-1 flex items-center gap-1 text-[11px]" style={{ color: 'var(--sd-warning)' }}>
            <Lock size={11} strokeWidth={1.75} />
            {(externalProNotice || proDropBlocked) && <span role="status">{t('File not sent', '文件未发送')}</span>}
            <button type="button" onClick={openSettingsWindow} className="underline">
              {trialEnded ? t('Activate', '去激活') : t('Check status', '检查状态')}
            </button>
          </div>
        ) : (
          <span className="mt-1 text-[11px]" style={{ color: 'var(--sd-text-tertiary)' }}>
            {t('Up to 4 GiB per file · Zip folders first', '单文件最大 4 GiB · 暂不支持整个文件夹')}
          </span>
        )}
      </div>

      {folderWarning && (
        <div
          className="mt-2 rounded-[6px] px-2.5 py-1.5 text-[11px]"
          style={{ background: 'rgba(217, 119, 6, 0.12)', color: 'var(--sd-warning)' }}
        >
          {t('Folders cannot be sent directly — please zip the folder first.', '暂不支持直接发送文件夹，请先压缩为 ZIP 后传输')}
        </div>
      )}

      <div className="mt-3">
        <div className="mb-1.5 flex items-center justify-between text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
          <span>{t('Recent Transfers', '最近互传')}</span>
          <span className="tabular-nums">{t(`${recentTransfers.length}`, `${recentTransfers.length} 条`)}</span>
        </div>

        {recentTransfers.length === 0 ? (
          <div className="py-4 text-center text-[11px]" style={{ color: 'var(--sd-text-tertiary)' }}>
            {t('No recent transfers', '暂无收发记录')}
          </div>
        ) : (
          <div className="divide-y" style={{ borderColor: 'var(--sd-border-subtle)' }}>
            {recentTransfers.map((entry) => {
              if (entry.kind === 'download') {
                const item = entry.item;
                const pct =
                  item.state === 'complete'
                    ? 100
                    : item.total_bytes > 0
                      ? Math.min(100, Math.floor((item.received_bytes * 100) / item.total_bytes))
                      : 0;
                return (
                  <div key={`dl-${item.id}`} className="py-2 first:pt-1 last:pb-1">
                    <div className="flex items-center justify-between gap-2">
                      <div className="flex min-w-0 items-center gap-1.5">
                        <ArrowDown size={13} strokeWidth={1.75} style={{ color: 'var(--sd-accent)' }} className="shrink-0" />
                        <span className="truncate font-medium">{item.saved_name ?? item.name}</span>
                      </div>
                      <div className="flex shrink-0 items-center gap-1.5">
                        {item.state === 'downloading' && (
                          <>
                            <span className="tabular-nums text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                              {pct}%
                            </span>
                            <button
                              type="button"
                              title={t('Cancel Download', '取消接收')}
                              onClick={() => cancelDownload(item.id)}
                              className="flex size-5 items-center justify-center rounded hover:bg-[var(--sd-bg-hover)]"
                              style={{ color: 'var(--sd-text-secondary)' }}
                            >
                              <X size={12} strokeWidth={1.75} />
                            </button>
                          </>
                        )}
                        {item.state === 'complete' && (
                          <>
                            <span className="tabular-nums text-[11px]" style={{ color: 'var(--sd-text-tertiary)' }}>
                              {formatBytes(item.total_bytes)}
                            </span>
                            <button
                              type="button"
                              onClick={() => (item.saved_path ? openReceivedFile(item.saved_path) : openInboxFolder())}
                              className="rounded-[6px] px-2 py-0.5 text-[11px] font-medium"
                              style={{ background: 'var(--sd-bg-subtle)', color: 'var(--sd-accent)' }}
                            >
                              {t('Open', '打开')}
                            </button>
                          </>
                        )}
                        {item.state === 'cancelled' && (
                          <span className="text-[11px]" style={{ color: 'var(--sd-text-tertiary)' }}>{t('Cancelled', '已取消')}</span>
                        )}
                        {item.state === 'error' && (
                          <span className="text-[11px]" style={{ color: 'var(--sd-danger)' }}>{t('Failed', '失败')}</span>
                        )}
                      </div>
                    </div>
                    {item.state === 'downloading' && (
                      <div className="mt-1.5 h-0.5 overflow-hidden rounded-full" style={{ background: 'var(--sd-border-subtle)' }}>
                        <div className="h-full rounded-full" style={{ width: `${pct}%`, background: 'var(--sd-accent)' }} />
                      </div>
                    )}
                    {item.state === 'error' && (
                      <p className="mt-1 truncate text-[11px]" style={{ color: 'var(--sd-danger)' }}>
                        {friendlyTransferError(item.code, item.error, lang)}
                      </p>
                    )}
                  </div>
                );
              }

              const up = entry.item;
              const pct =
                up.state === 'complete'
                  ? 100
                  : up.total_bytes > 0
                    ? Math.min(100, Math.floor((up.sent_bytes * 100) / up.total_bytes))
                    : 0;
              return (
                <div key={`ul-${up.id}`} className="py-2 first:pt-1 last:pb-1">
                  <div className="flex items-center justify-between gap-2">
                    <div className="flex min-w-0 items-center gap-1.5">
                      <ArrowUp size={13} strokeWidth={1.75} style={{ color: 'var(--sd-text-secondary)' }} className="shrink-0" />
                      <span className="truncate font-medium">{up.saved_name ?? up.name}</span>
                    </div>
                    <span className="tabular-nums shrink-0 text-[11px]" style={{ color: up.state === 'error' ? 'var(--sd-danger)' : 'var(--sd-text-tertiary)' }}>
                      {up.state === 'complete'
                        ? t(`${formatBytes(up.total_bytes)} · Sent`, `${formatBytes(up.total_bytes)} · 已发送`)
                        : up.state === 'error'
                          ? t('Failed', '失败')
                          : `${pct}%`}
                    </span>
                  </div>
                  {(up.state === 'queued' || up.state === 'uploading') && (
                    <div className="mt-1.5 h-0.5 overflow-hidden rounded-full" style={{ background: 'var(--sd-border-subtle)' }}>
                      <div className="h-full rounded-full" style={{ width: `${pct}%`, background: 'var(--sd-accent)' }} />
                    </div>
                  )}
                  {up.state === 'error' && (
                    <p className="mt-1 truncate text-[11px]" style={{ color: 'var(--sd-danger)' }}>
                      {friendlyTransferError(up.code, up.error, lang)}
                    </p>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </div>

      <div
        className="mt-3 flex items-center justify-between pt-2.5 text-[11px]"
        style={{ borderTop: '1px solid var(--sd-border-subtle)', color: 'var(--sd-text-secondary)' }}
      >
        <span className="truncate">{t('Inbox: SunDeckInbox', '收件目录：SunDeckInbox')}</span>
        <button
          type="button"
          onClick={openInboxFolder}
          className="inline-flex shrink-0 items-center gap-1 rounded-[6px] px-2 py-1 font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
          style={{ color: 'var(--sd-text-primary)' }}
        >
          <FolderOpen size={12} strokeWidth={1.75} />
          {t('Open Inbox', '打开接收文件夹')}
        </button>
      </div>
    </div>
  );
}
