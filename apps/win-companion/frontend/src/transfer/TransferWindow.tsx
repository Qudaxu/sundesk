import { useEffect, useMemo, useState } from 'react';
import { ArrowLeftRight, Minus, X } from 'lucide-react';
import { ToneBadge, ToneButton, ToneCheckbox, ToneDialog } from '../components/tone/TonePrimitives';
import { useLanguage } from '../i18n';
import { loadThemePreference, subscribeSystemTheme, THEME_STORAGE_KEY } from '../theme';
import { FileBrowser, type BrowseClient, type BrowseSelection, type RevealTarget } from './FileBrowser';

type JobState = 'queued' | 'preparing' | 'streaming' | 'conflict' | 'completed' | 'skipped' | 'cancelled' | 'failed';

interface ConflictReview {
  number: number;
  sourceModifiedAt: number;
  batchEligible: boolean;
  canOverwrite: boolean;
  targetPath?: string;
  previewPath?: string;
  target?: { size: number; modifiedAt: number; kind: 'file' | 'directory' };
}

interface Job {
  id: string;
  source: string;
  destination: string;
  state: JobState;
  transferred: number;
  size: number;
  code?: string;
  canReveal: boolean;
  conflict?: ConflictReview;
}

interface TransferState {
  mac_id: string;
  mac_name: string;
  remote_ready: boolean;
  scope: string;
  upload_limit: number;
  download_limit: number;
  jobs: Job[];
  notification_job?: string;
}

interface TransferHost {
  postMessage(value: unknown): void;
  addEventListener(name: 'message', listener: (event: MessageEvent) => void): void;
  removeEventListener(name: 'message', listener: (event: MessageEvent) => void): void;
}

const webview = () => (window as Window & { chrome?: { webview?: TransferHost } }).chrome?.webview;

function invoke<T>(type: string, fields: Record<string, unknown> = {}): Promise<T> {
  const host = webview();
  if (!host) return Promise.reject(new Error('NETWORK_UNAVAILABLE'));
  const request_id = crypto.randomUUID();
  return new Promise((resolve, reject) => {
    const dispose = () => {
      window.clearTimeout(timeout);
      host.removeEventListener('message', receive);
    };
    const receive = ({ data }: MessageEvent) => {
      if (data?.type !== 'transfer_reply' || data.request_id !== request_id) return;
      dispose();
      if (data.ok) resolve(data.result as T);
      else reject(new Error(data.code || 'FILE_IO_ERROR'));
    };
    const timeout = window.setTimeout(() => {
      dispose();
      reject(new Error('NETWORK_UNAVAILABLE'));
    }, 20000);
    host.addEventListener('message', receive);
    host.postMessage({ type, request_id, ...fields });
  });
}

function browse(side: 'local' | 'mac', scope: string): BrowseClient {
  return {
    roots: () => invoke('transfer_roots', { side, scope }),
    list: (root, path, show_hidden) => invoke('transfer_list', { side, scope, root, path, show_hidden }),
    mkdir: (root, path, name) => invoke('transfer_mkdir', { side, scope, root, path, name }),
  };
}

const initial: TransferState = {
  mac_id: '',
  mac_name: '',
  remote_ready: false,
  scope: '',
  upload_limit: 0,
  download_limit: 0,
  jobs: [],
};

const statusNames: Record<JobState, [string, string]> = {
  preparing: ['Preparing', '准备中'],
  queued: ['Queued', '排队'],
  streaming: ['Transferring', '传输中'],
  conflict: ['Needs confirmation', '待确认'],
  completed: ['Completed', '已完成'],
  failed: ['Failed', '失败'],
  cancelled: ['Cancelled', '已取消'],
  skipped: ['Skipped', '已跳过'],
};

const hide = () => webview()?.postMessage({ type: 'hide_file_transfers' });

export function TransferWindow() {
  const { lang, t } = useLanguage();
  const [state, setState] = useState(initial);
  const [review, setReview] = useState<{ selection: BrowseSelection; scope: string; macId: string } | null>(null);
  const [reveal, setReveal] = useState<RevealTarget | null>(null);
  const [error, setError] = useState('');
  const [batchReview, setBatchReview] = useState<number | null>(null);
  const [overwrite, setOverwrite] = useState<{ id: string; number: number } | null>(null);

  const local = useMemo(() => browse('local', ''), []);
  const mac = useMemo(
    () => (state.remote_ready && state.mac_id ? browse('mac', state.scope) : null),
    [state.remote_ready, state.mac_id, state.scope],
  );

  useEffect(() => {
    let unsubscribe = subscribeSystemTheme(loadThemePreference());
    const changed = (event: StorageEvent) => {
      if (event.key !== THEME_STORAGE_KEY) return;
      unsubscribe();
      unsubscribe = subscribeSystemTheme(loadThemePreference());
    };
    window.addEventListener('storage', changed);
    return () => {
      unsubscribe();
      window.removeEventListener('storage', changed);
    };
  }, []);

  useEffect(() => {
    const view = webview();
    const receive = ({ data }: MessageEvent) => {
      if (data?.type !== 'transfer_state') return;
      const next = data as TransferState;
      setReview((current) =>
        next.remote_ready && current?.scope === next.scope && current.macId === next.mac_id ? current : null,
      );
      setOverwrite((current) =>
        current &&
        next.jobs.some(
          (job) =>
            job.id === current.id &&
            job.state === 'conflict' &&
            job.conflict?.number === current.number &&
            job.conflict.canOverwrite,
        )
          ? current
          : null,
      );
      setState(next);
    };
    view?.addEventListener('message', receive);
    view?.postMessage({ type: 'get_state' });
    return () => view?.removeEventListener('message', receive);
  }, []);

  useEffect(() => {
    const escape = (event: KeyboardEvent) => {
      if (event.isComposing) return;
      if (event.key !== 'Escape' || event.defaultPrevented) return;
      if (overwrite) setOverwrite(null);
      else if (review) setReview(null);
      else hide();
    };
    window.addEventListener('keydown', escape);
    return () => window.removeEventListener('keydown', escape);
  }, [review, overwrite]);

  useEffect(() => {
    if (state.notification_job) {
      document.getElementById('transfer-job-' + state.notification_job)?.scrollIntoView({ block: 'nearest' });
    }
  }, [state.notification_job]);

  const run = (type: string, fields: Record<string, unknown> = {}) => {
    setError('');
    void invoke(type, fields).catch((failure: Error) => {
      setError(
        failure.message === 'SELECTION_TOO_LARGE'
          ? t('Select up to 128 files at a time.', '一次最多选择 128 个文件，请分批发送。')
          : failure.message === 'FS_PATH_FORBIDDEN'
          ? t('Access changed. Refresh the shared folder.', '共享权限已变更。请刷新共享文件夹。')
          : t('The operation could not be completed.', '操作未能完成。'),
      );
    });
  };

  async function revealFile(id: string) {
    setError('');
    try {
      const target = await invoke<Omit<RevealTarget, 'scope'>>('transfer_reveal', { id, scope: state.scope });
      setReveal({ ...target, scope: state.scope });
      if (target.explorerOpened === false) {
        setError(t('Explorer could not show the file. Check the Windows pane.', '资源管理器无法定位文件，请查看左侧 Windows 文件栏。'));
      }
    } catch (failure) {
      setError(failure instanceof Error && failure.message === 'FS_PATH_FORBIDDEN'
        ? t('Reconnect and check access to the shared folder.', '请重新连接并检查共享文件夹权限。')
        : t('Could not locate the file. Check whether it was moved or deleted.', '无法定位文件，请检查文件是否已移动或删除。'));
    }
  }

  const resolveConflict = (type: 'transfer_keep_both' | 'transfer_skip', job: Job) => {
    if (!job.conflict) return;
    run(type, {
      id: job.id,
      review_number: job.conflict.number,
      apply_to_batch: job.conflict.batchEligible && batchReview === job.conflict.number,
    });
    setBatchReview(null);
  };

  const byteCount = new Intl.NumberFormat(lang, { style: 'unit', unit: 'byte', unitDisplay: 'short' });
  const dateTime = new Intl.DateTimeFormat(lang, { dateStyle: 'medium', timeStyle: 'short' });
  const modified = (seconds: number) => {
    const date = new Date(seconds * 1000);
    return Number.isNaN(date.getTime()) ? t('Unknown time', '修改时间未知') : dateTime.format(date);
  };

  const overwriteJob = overwrite
    ? state.jobs.find((job) => job.id === overwrite.id && job.conflict?.number === overwrite.number)
    : undefined;

  const queue = (
    <div className="sd-transfer-queue tone-scrollbar space-y-2.5">
      <header className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <h2 className="text-[13px] font-semibold text-[var(--tone-ink)]">
            {t('Transfer queue', '传输列表')}
          </h2>
          {state.jobs.length > 0 && (
            <span className="tone-tabular text-[12px] font-medium text-[var(--tone-ink-muted)]">
              · {state.jobs.length}
            </span>
          )}
        </div>
        {state.jobs.length > 0 && (
          <div className="flex flex-wrap gap-2">
            <ToneButton
              variant="secondary"
              size="xs"
              onClick={() => run('transfer_cancel_all')}
            >
              {t('Cancel all', '全部取消')}
            </ToneButton>
            <ToneButton
              variant="secondary"
              size="xs"
              onClick={() => run('transfer_clear')}
            >
              {t('Clear finished', '清理已结束')}
            </ToneButton>
          </div>
        )}
      </header>

      {state.jobs.length === 0 && (
        <p className="text-[13px] text-[var(--tone-ink-muted)]">
          {t('Select files to start. Transfers continue if hidden.', '选中一侧的文件，发送到另一侧。收起窗口后传输继续。')}
        </p>
      )}

      <ul className="space-y-2">
        {state.jobs.map((job) => {
          const pct = job.size > 0 ? Math.min(100, Math.round((job.transferred / job.size) * 100)) : 0;
          const statusTone =
            job.state === 'completed'
              ? 'success'
              : job.state === 'conflict'
                ? 'warning'
                : job.state === 'failed'
                  ? 'destructive'
                  : job.state === 'streaming'
                    ? 'accent'
                    : 'neutral';
          return (
            <li
              key={job.id}
              id={'transfer-job-' + job.id}
              className="space-y-2 rounded-[var(--tone-radius-md)] border border-[var(--tone-border)] bg-[var(--tone-bg-surface)] px-3.5 py-2.5 text-[13px]"
            >
              <div className="flex flex-wrap items-center justify-between gap-2">
                <span className="min-w-0 flex-1 truncate font-medium text-[var(--tone-ink)]" title={`${job.source} → ${job.destination}`}>
                  {job.source} → {job.destination}
                </span>
                <div className="flex shrink-0 items-center gap-2">
                  <ToneBadge tone={statusTone} size="sm">
                    {t(...statusNames[job.state])}
                    {job.state === 'streaming' ? ` ${pct}%` : ''}
                  </ToneBadge>
                  {['queued', 'preparing', 'streaming', 'conflict'].includes(job.state) && (
                    <ToneButton variant="secondary" size="xs" onClick={() => run('transfer_cancel', { id: job.id })}>
                      {t('Cancel', '取消')}
                    </ToneButton>
                  )}
                  {job.state === 'failed' && job.code === 'LICENSE_PRO_REQUIRED' && (
                    <ToneButton variant="secondary" size="xs" onClick={() => run('transfer_recover', { action: 'activation' })}>
                      {t('Activate this Mac', '激活这台 Mac')}
                    </ToneButton>
                  )}
                  {['failed', 'cancelled'].includes(job.state) && job.code !== 'FS_SOURCE_CHANGED' && (
                    <ToneButton variant="secondary" size="xs" onClick={() => run('transfer_retry', { id: job.id })}>
                      {t('Retry from start', '从头重试')}
                    </ToneButton>
                  )}
                  {job.canReveal && (
                    <ToneButton variant="secondary" size="xs" onClick={() => void revealFile(job.id)}>
                      {t('Show file', '定位文件')}
                    </ToneButton>
                  )}
                </div>
              </div>

              {job.state === 'streaming' && (
                <div
                  role="progressbar"
                  aria-label={t('File progress', '文件进度')}
                  aria-valuenow={pct}
                  aria-valuemin={0}
                  aria-valuemax={100}
                  className="tone-progress"
                >
                  <div
                    className="tone-progress-bar"
                    style={{ width: `${pct}%`, backgroundColor: 'var(--tone-primary)' }}
                  />
                </div>
              )}

              {job.code && job.state === 'failed' && (
                <p title={job.code} className="text-[13px] text-[var(--tone-danger-ink)]">
                  {job.code === 'FS_SOURCE_CHANGED'
                    ? t('The source changed. Refresh and select it again.', '源文件已变更。请刷新后重新选择。')
                    : job.code === 'FILE_INSUFFICIENT_SPACE'
                      ? t('Not enough free space.', '磁盘可用空间不足。')
                      : job.code === 'LICENSE_PRO_REQUIRED'
                        ? t('Activate this Mac to start another transfer.', '激活此 Mac 后可开始新传输。')
                        : job.code === 'NETWORK_UNAVAILABLE'
                          ? t('The connection was interrupted. Reconnect and retry from the start.', '连接已中断。请重新连接并从头重试。')
                          : job.code === 'LOCAL_FS_OVERWRITE_UNAVAILABLE'
                            ? t('Safe replacement is unavailable in this folder. Retry and choose Keep both.', '此文件夹不支持安全覆盖。请重试并选择保留两者。')
                            : t('Check access and try again.', '请检查共享权限后重试。')}
                </p>
              )}

              {job.state === 'conflict' && job.conflict && (
                <div className="space-y-2 border-t border-[var(--tone-border)] pt-2">
                  <p className="text-[13px] text-[var(--tone-ink-secondary)]">
                    <span className="font-semibold text-[var(--tone-ink)]">
                      {t('Already exists at destination:', '目标中已有同名项目：')}
                    </span>{' '}
                    <span className="tone-tabular">
                      {t('Incoming', '传入')} {byteCount.format(job.size)} · {modified(job.conflict.sourceModifiedAt)}
                    </span>
                    {' · '}
                    <span className="tone-tabular">
                      {t('Existing', '已有')}{' '}
                      {job.conflict.target
                        ? `${job.conflict.target.kind === 'directory' ? t('Folder', '文件夹') : byteCount.format(job.conflict.target.size)} · ${modified(job.conflict.target.modifiedAt)}`
                        : t('details unavailable', '详情不可用')}
                    </span>
                  </p>
                  {!job.conflict.canOverwrite && job.conflict.target?.kind === 'file' && (
                    <p className="text-[13px]">{t('Safe replacement unavailable. Keep both or skip.', '此处不支持安全覆盖，请保留两者或跳过。')}</p>
                  )}
                  {job.conflict.previewPath && (
                    <p className="break-all font-mono text-[13px] text-[var(--tone-ink-muted)]">
                      {t('Keep Both:', '保留两者：')} {job.conflict.previewPath}
                    </p>
                  )}
                  <div className="flex flex-wrap items-center gap-2">
                    {job.conflict.previewPath && (
                      <ToneButton
                        variant="primary"
                        size="xs"
                        onClick={() => resolveConflict('transfer_keep_both', job)}
                      >
                        {t('Keep both', '保留两者')}
                      </ToneButton>
                    )}
                    <ToneButton variant="secondary" size="xs" onClick={() => resolveConflict('transfer_skip', job)}>
                      {t('Skip', '跳过')}
                    </ToneButton>
                    {job.conflict.canOverwrite && (
                      <ToneButton
                        variant="destructive"
                        size="xs"
                        onClick={() => {
                          setBatchReview(null);
                          setOverwrite({ id: job.id, number: job.conflict!.number });
                        }}
                      >
                        {t('Replace…', '覆盖…')}
                      </ToneButton>
                    )}
                    {job.conflict.batchEligible && (
                      <div className="ml-auto">
                        <ToneCheckbox
                          checked={batchReview === job.conflict.number}
                          onCheckedChange={(checked) =>
                            setBatchReview(checked ? job.conflict?.number ?? null : null)
                          }
                        >
                          <span className="text-[12.5px] text-[var(--tone-ink-secondary)]">
                            {t('Matching conflicts in this batch', '本批同类冲突')}
                          </span>
                        </ToneCheckbox>
                      </div>
                    )}
                  </div>
                </div>
              )}
            </li>
          );
        })}
      </ul>
    </div>
  );

  return (
    <main className="sd-transfer-window">
      <header className="sd-titlebar tone-vt-persist-header">
        <div className="flex min-w-0 items-center gap-3">
          <span className="inline-flex shrink-0 items-center gap-2 whitespace-nowrap text-[14px] font-semibold text-[var(--tone-ink)]">
            <ArrowLeftRight size={16} strokeWidth={1.6} className="text-[var(--tone-ink)]" aria-hidden="true" />
            <span>{t('File transfers', '文件传输')}</span>
          </span>
          <span className="hidden truncate text-[13px] text-[var(--tone-ink-muted)] sm:inline">
            {t('Continues when hidden', '收起后继续传输')}
          </span>
        </div>
        <div className="flex items-center gap-1">
          <ToneButton variant="ghost" size="icon-sm" onClick={hide} aria-label={t('Hide', '收起')} title={t('Hide', '收起')}>
            <Minus size={15} aria-hidden="true" />
          </ToneButton>
          <ToneButton
            variant="ghost"
            size="icon-sm"
            onClick={hide}
            aria-label={t('Close and continue', '关闭并继续')}
            title={t('Close and continue', '关闭并继续')}
          >
            <X size={15} aria-hidden="true" />
          </ToneButton>
        </div>
      </header>

      {error && (
        <p role="alert" className="border-b border-[var(--tone-danger-border)] bg-[var(--tone-danger-soft)] px-4 py-2 text-[13px] text-[var(--tone-danger-ink)]">
          {error}
        </p>
      )}

      <div className="min-h-0 flex-1">
        <FileBrowser
          reveal={reveal?.scope === state.scope ? reveal : null}
          local={local}
          mac={mac}
          macId={state.mac_id}
          macName={state.mac_name}
          macScope={state.scope}
          locale={lang}
          uploadLimit={state.upload_limit}
          downloadLimit={state.download_limit}
          queue={queue}
          onTransfer={(selection) => setReview({ selection, scope: state.scope, macId: state.mac_id })}
          onRecover={(action) => run('transfer_recover', { action })}
        />
      </div>

      {/* Centered Review Transfer Modal */}
      <ToneDialog
        open={Boolean(review)}
        onClose={() => setReview(null)}
        title={t('Review transfer', '核对传输')}
        closeLabel={t('Cancel', '取消')}
        footer={
          <>
            <ToneButton variant="secondary" size="sm" onClick={() => setReview(null)}>
              {t('Cancel', '取消')}
            </ToneButton>
            <ToneButton
              variant="primary"
              size="sm"
              onClick={() => {
                if (!review) return;
                run('transfer_enqueue', { scope: review.scope, selection: review.selection });
                setReview(null);
              }}
            >
              {t('Start transfer', '开始传输')}
            </ToneButton>
          </>
        }
      >
        {review && (
          <div className="space-y-2 text-[13px]">
            <p className="font-medium text-[var(--tone-ink)]">
              {review.selection.direction === 'upload' ? t('Send to Mac', '发到 Mac') : t('Save to Windows', '存到本机')}
              {' · '}
              {t(`${review.selection.entries.length} selected`, `已选 ${review.selection.entries.length} 个文件`)}
            </p>
            <p className="break-words font-mono text-[12.5px] text-[var(--tone-ink-secondary)]">
              {t('Destination:', '目标目录：')}{' '}
              {[review.selection.destination.root.name, review.selection.destination.path].filter(Boolean).join(' / ')}
            </p>
          </div>
        )}
      </ToneDialog>

      {/* Centered Overwrite Confirmation Modal */}
      <ToneDialog
        open={Boolean(overwrite && overwriteJob?.conflict)}
        onClose={() => setOverwrite(null)}
        title={t('Confirm replacement', '确认覆盖')}
        closeLabel={t('Cancel', '取消')}
        footer={
          <>
            <ToneButton variant="secondary" size="sm" onClick={() => setOverwrite(null)}>
              {t('Cancel', '取消')}
            </ToneButton>
            <ToneButton
              variant="destructive"
              size="sm"
              onClick={() => {
                if (!overwrite || !overwriteJob) return;
                run('transfer_overwrite', { id: overwriteJob.id, review_number: overwrite.number });
                setOverwrite(null);
              }}
            >
              {t('Confirm replacement', '确认覆盖')}
            </ToneButton>
          </>
        }
      >
        {overwriteJob?.conflict && (
          <div className="space-y-2 text-[13px]">
            <p className="text-[var(--tone-ink-secondary)]">
              {t(
                'Replace this existing Windows file? This applies only to this file and cannot be undone.',
                '替换目标中已有的文件？此操作仅适用于该文件且无法撤销。',
              )}
            </p>
            <p className="break-all font-mono text-[12.5px] text-[var(--tone-ink)]">
              {overwriteJob.conflict.targetPath}
            </p>
          </div>
        )}
      </ToneDialog>
    </main>
  );
}
