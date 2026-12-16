import { useEffect, useMemo, useState } from 'react';
import { useLanguage } from '../i18n';
import { FileBrowser, type BrowseClient, type BrowseSelection } from './FileBrowser';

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
    const timeout = window.setTimeout(() => { dispose(); reject(new Error('NETWORK_UNAVAILABLE')); }, 20000);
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
  mac_id: '', mac_name: '', remote_ready: false, scope: '', upload_limit: 0, download_limit: 0, jobs: [],
};
const statusNames: Record<JobState, [string, string]> = {
  preparing: ['Preparing', '准备中'], queued: ['Queued', '排队'], streaming: ['Transferring', '传输中'],
  conflict: ['Needs confirmation', '待确认'], completed: ['Completed', '已完成'],
  failed: ['Failed', '失败'], cancelled: ['Cancelled', '已取消'], skipped: ['Skipped', '已跳过'],
};
const hide = () => webview()?.postMessage({ type: 'hide_file_transfers' });

export function TransferWindow() {
  const { lang, t } = useLanguage();
  const [state, setState] = useState(initial);
  const [review, setReview] = useState<{ selection: BrowseSelection; scope: string; macId: string } | null>(null);
  const [error, setError] = useState('');
  const [batchReview, setBatchReview] = useState<number | null>(null);
  const [overwrite, setOverwrite] = useState<{ id: string; number: number } | null>(null);
  const local = useMemo(() => browse('local', ''), []);
  const mac = useMemo(() => state.remote_ready && state.mac_id ? browse('mac', state.scope) : null,
    [state.remote_ready, state.mac_id, state.scope]);

  useEffect(() => {
    const view = webview();
    const receive = ({ data }: MessageEvent) => {
      if (data?.type !== 'transfer_state') return;
      const next = data as TransferState;
      setReview(current => next.remote_ready && current?.scope === next.scope && current.macId === next.mac_id
        ? current : null);
      setOverwrite(current => current && next.jobs.some(job => job.id === current.id && job.state === 'conflict' && job.conflict?.number === current.number && job.conflict.canOverwrite) ? current : null);
      setState(next);
    };
    view?.addEventListener('message', receive);
    view?.postMessage({ type: 'get_state' });
    return () => view?.removeEventListener('message', receive);
  }, []);
  useEffect(() => {
    const escape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.defaultPrevented) return;
      if (overwrite) setOverwrite(null);
      else if (review) setReview(null);
      else hide();
    };
    window.addEventListener('keydown', escape);
    return () => window.removeEventListener('keydown', escape);
  }, [review, overwrite]);
  useEffect(() => {
    if (state.notification_job) document.getElementById('transfer-job-' + state.notification_job)?.scrollIntoView({ block: 'nearest' });
  }, [state.notification_job]);

  const run = (type: string, fields: Record<string, unknown> = {}) => {
    setError('');
    void invoke(type, fields).catch((failure: Error) => {
      setError(failure.message === 'FS_PATH_FORBIDDEN'
        ? t('Access changed. Refresh the shared folder.', '共享权限已变更。请刷新共享文件夹。')
        : t('The operation could not be completed.', '操作未能完成。'));
    });
  };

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

  const queue = <div className="sd-transfer-queue">
    <header className="flex flex-wrap items-center justify-between gap-2 pb-2">
      <strong>{t('Transfer queue', '传输队列')}</strong>
      <div className="flex flex-wrap gap-2">
        <button type="button" onClick={() => run('transfer_cancel_all')}>{t('Cancel all', '全部取消')}</button>
        <button type="button" onClick={() => run('transfer_clear')}>{t('Clear finished', '清理已结束')}</button>
      </div>
    </header>
    {state.jobs.length === 0 && <p>{t('Select files to start.', '请选择要传输的文件。')}</p>}
    <ul className="space-y-1">{state.jobs.map(job => (
      <li id={'transfer-job-' + job.id} className="grid gap-1 rounded-md border border-[var(--sd-border-subtle)] p-2" key={job.id}>
        <span className="break-all">{job.source} → {job.destination}</span>
        <div className="flex flex-wrap items-center gap-2">
          <span>{t(...statusNames[job.state])}</span>
          {job.state === 'streaming' && <progress aria-label={t('File progress', '文件进度')} max={Math.max(job.size, 1)} value={job.transferred} />}
          {['queued', 'preparing', 'streaming', 'conflict'].includes(job.state) && (
            <button type="button" onClick={() => run('transfer_cancel', { id: job.id })}>{t('Cancel', '取消')}</button>
          )}
          {['failed', 'cancelled'].includes(job.state) && (
            <button type="button" onClick={() => run('transfer_retry', { id: job.id })}>{t('Retry from start', '从头重试')}</button>
          )}
          {job.state === 'conflict' && <>
            {job.conflict?.previewPath && <button type="button" className="font-semibold"
              onClick={() => resolveConflict('transfer_keep_both', job)}>
              {t('Keep both', '保留两者')}
            </button>}
            {job.conflict?.canOverwrite && <button type="button" onClick={() => { setBatchReview(null); setOverwrite({ id: job.id, number: job.conflict!.number }); }}>
              {t('Replace…', '覆盖…')}
            </button>}
            <button type="button" onClick={() => resolveConflict('transfer_skip', job)}>
              {t('Skip', '跳过')}
            </button>
          </>}
          {job.canReveal && <button type="button" onClick={() => run('transfer_reveal', { id: job.id })}>{t('Show file', '定位文件')}</button>}
          {job.code && job.state === 'failed' && (
            <span title={job.code}>{job.code === 'FS_SOURCE_CHANGED'
              ? t('The source changed. Refresh and select it again.', '源文件已变更。请刷新后重新选择。')
              : job.code === 'FILE_INSUFFICIENT_SPACE'
                ? t('Not enough free space.', '磁盘可用空间不足。')
                : job.code === 'LICENSE_PRO_REQUIRED'
                  ? t('Activate this Mac to start another transfer.', '激活此 Mac 后可开始新传输。')
                  : job.code === 'NETWORK_UNAVAILABLE'
                    ? t('The connection was interrupted. Reconnect and retry from the start.', '连接已中断。请重新连接并从头重试。')
                  : job.code === 'LOCAL_FS_OVERWRITE_UNAVAILABLE'
                    ? t('Safe replacement is unavailable in this folder. Retry and choose Keep both.', '此文件夹不支持安全覆盖。请重试并选择保留两者。')
                  : t('Check access and try again.', '请检查共享权限后重试。')}</span>
          )}
        </div>
        {overwrite?.id === job.id && overwrite.number === job.conflict?.number && <section role="dialog" aria-label={t('Confirm replacement', '确认覆盖')} className="rounded border border-[var(--sd-border-default)] p-2">
          <p>{t('Replace this existing Windows file? This applies only to this file.', '覆盖此 Windows 文件？此操作仅适用于该文件。')}</p>
          <p className="break-all">{job.conflict.targetPath}</p>
          <button type="button" onClick={() => { run('transfer_overwrite', { id: job.id, review_number: overwrite.number }); setOverwrite(null); }}>{t('Confirm replacement', '确认覆盖')}</button>
          <button type="button" onClick={() => setOverwrite(null)}>{t('Cancel', '取消')}</button>
        </section>}
        {job.state === 'conflict' && job.conflict?.batchEligible && (
          <label className="flex items-start gap-2 text-sm">
            <input type="checkbox" checked={batchReview === job.conflict.number}
              onChange={event => setBatchReview(event.target.checked ? job.conflict?.number ?? null : null)} />
            {t('Apply this choice to matching conflicts in this selection', '对此次所选文件中的同类冲突应用此操作')}
          </label>
        )}
        {job.state === 'conflict' && job.conflict && <dl className="grid gap-2 text-sm">
          <div>
            <dt className="font-medium">{t('Selected file', '所选文件')}</dt>
            <dd className="break-all">{job.source}</dd>
            <dd>{byteCount.format(job.size)} · {modified(job.conflict.sourceModifiedAt)}</dd>
          </div>
          <div>
            <dt className="font-medium">{t('Existing destination', '已有目标')}</dt>
            <dd className="break-all">{job.conflict.targetPath ?? job.destination}</dd>
            <dd>{job.conflict.target
              ? `${job.conflict.target.kind === 'directory' ? t('Folder', '文件夹') : byteCount.format(job.conflict.target.size)} · ${modified(job.conflict.target.modifiedAt)}`
              : t('Destination details are unavailable.', '无法读取目标详情。')}</dd>
          </div>
          <div>
            <dt className="font-medium">{t('Keep Both destination', '保留两者时的目标')}</dt>
            <dd className="break-all">{job.conflict.previewPath ??
              t('No numbered name is available to review.', '暂无可供核对的编号名称。')}</dd>
            {job.conflict.previewPath && <dd>{t('A new conflict will ask for confirmation again.', '如果此名称被占用，会再次请求确认。')}</dd>}
          </div>
        </dl>}
      </li>
    ))}</ul>
  </div>;

  return <main className="sd-transfer-window">
    <header className="flex flex-wrap items-center justify-between gap-2 px-3 py-2">
      <h1 className="font-semibold">{t('File transfers', '文件传输')}</h1>
      <button type="button" onClick={hide}>{t('Hide', '收起')}</button>
    </header>
    {error && <p role="alert" className="px-3 pb-2">{error}</p>}
    {review && <section role="dialog" aria-label={t('Review transfer', '核对传输')} className="m-2 rounded border border-[var(--sd-border-default)] p-2">
      <p>{review.selection.direction === 'upload' ? t('Send to Mac', '发到 Mac') : t('Save to Windows', '存到本机')}</p>
      <p className="break-words">{t('Destination', '目标目录')} {[review.selection.destination.root.name, review.selection.destination.path].filter(Boolean).join(' / ')}</p>
      <p>{t(`${review.selection.entries.length} selected`, `已选 ${review.selection.entries.length} 个文件`)}</p>
      <button type="button" onClick={() => {
        run('transfer_enqueue', { scope: review.scope, selection: review.selection });
        setReview(null);
      }}>{t('Start transfer', '开始传输')}</button>
      <button type="button" onClick={() => setReview(null)}>{t('Cancel', '取消')}</button>
    </section>}
    <FileBrowser local={local} mac={mac} macId={state.mac_id} macName={state.mac_name} macScope={state.scope} locale={lang}
      uploadLimit={state.upload_limit} downloadLimit={state.download_limit} queue={queue}
      onTransfer={selection => setReview({ selection, scope: state.scope, macId: state.mac_id })}
      onRecover={action => run('transfer_recover', { action })} />
  </main>;
}
