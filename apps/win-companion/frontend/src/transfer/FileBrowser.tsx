import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent, type ReactNode } from 'react';
import {
  ArrowLeft,
  ArrowRight,
  ArrowUp,
  ChevronRight,
  FileImage,
  FileText,
  Film,
  Folder,
  FolderPlus,
  HardDrive,
  Laptop,
  LockKeyhole,
  RefreshCw,
} from 'lucide-react';
import { ToneButton, ToneCheckbox, ToneInput } from '../components/tone/TonePrimitives';
import './fileBrowser.css';

export interface BrowseRoot {
  id: string;
  name: string;
}
export interface BrowseEntry {
  path: string;
  kind: 'file' | 'directory';
  sizeBytes: number;
  modifiedAt: number;
  revision?: string;
}
export interface BrowseDirectory {
  root: BrowseRoot;
  path: string;
}
export interface BrowseClient {
  roots(): Promise<BrowseRoot[]>;
  list(root: string, path: string, showHidden: boolean): Promise<BrowseEntry[]>;
  mkdir(root: string, parent: string, name: string): Promise<void>;
}
export interface BrowseSelection {
  direction: 'upload' | 'download';
  source: BrowseDirectory;
  destination: BrowseDirectory;
  entries: BrowseEntry[];
}
export interface RevealTarget {
  side: 'local' | 'remote';
  rootId: string;
  path: string;
  scope: string;
  explorerOpened?: boolean;
}

interface Props {
  reveal?: RevealTarget | null;
  local: BrowseClient;
  mac: BrowseClient | null;
  macId: string;
  macName: string;
  /** Advances when the authenticated device, access generation or connection changes. */
  macScope: string;
  locale: 'zh' | 'en';
  uploadLimit: number;
  downloadLimit: number;
  queue?: ReactNode;
  onTransfer?: (selection: BrowseSelection) => void;
  onRecover?: (action: 'connection' | 'permissions' | 'activation') => void;
}

const text = {
  en: {
    local: 'This Windows PC',
    remote: 'Mac',
    upload: 'Send to Mac',
    download: 'Save to Windows',
    location: 'Location',
    up: 'Up one level',
    refresh: 'Refresh',
    mkdir: 'New folder',
    hidden: 'Show hidden items',
    sort: 'Sort by',
    name: 'Name',
    size: 'Size',
    modified: 'Date modified',
    folderName: 'Folder name',
    create: 'Create',
    cancel: 'Cancel',
    empty: 'This folder is empty.',
    loading: 'Loading folders…',
    localEmpty: 'No local folders are available.',
    roots: 'Choose a location to browse your files.',
    macEmpty: 'No folder is shared with this device.',
    overLimit: 'Above limit',
    selected: 'Selected',
    max: 'Maximum per file',
    retry: 'Check connection',
    repair: 'Recheck access',
    grant: 'On this Mac, open SunDeck → Devices & Security → Shared folder and allow this PC.',
    batchLimit: 'Select up to 128 files at a time.',
    locations: 'Choose another location',
    activate: 'Activate this Mac',
    localDisconnected: 'Open File Transfers from the Windows desktop app to browse local folders.',
    disconnected: 'Connect to this Mac to browse its shared folder.',
    forbidden: 'This folder is unavailable.',
    returnRoot: 'Return to shared root',
    permission: 'SunDeck needs access to the shared folder on this Mac.',
    localPermission: 'Windows denied access to this folder.',
    expired: 'The Mac license or trial has expired.',
    conflict: 'An item with this name already exists.',
    full: 'There is not enough space on this drive.',
    invalidName: 'Enter a single folder name.',
    unknownError: 'The folder could not be opened. Try refreshing.',
  },
  zh: {
    local: '本机 Windows',
    remote: 'Mac',
    upload: '发到 Mac',
    download: '存到本机',
    location: '位置',
    up: '返回上级',
    refresh: '刷新',
    mkdir: '新建文件夹',
    hidden: '显示隐藏项',
    sort: '排序',
    name: '名称',
    size: '大小',
    modified: '修改时间',
    folderName: '文件夹名称',
    create: '新建',
    cancel: '取消',
    empty: '此目录为空。',
    loading: '正在加载目录…',
    localEmpty: '没有可用的本机目录。',
    roots: '选择一个位置来浏览文件。',
    macEmpty: '需要在 Mac 上授权共享目录。',
    overLimit: '超出上限',
    selected: '已选',
    max: '单个文件最大',
    retry: '检查连接',
    repair: '重新检查权限',
    grant: '请在目标 Mac 打开 SunDeck → 设备与安全 → 共享文件夹，选择目录并允许此电脑访问。',
    batchLimit: '一次最多选择 128 个文件，请分批发送。',
    locations: '重新选择位置',
    activate: '激活这台 Mac',
    localDisconnected: '请在 Windows 桌面端打开以浏览本机文件夹。',
    disconnected: '连接这台 Mac 后可浏览共享目录。',
    forbidden: '此目录不可访问。',
    returnRoot: '返回共享根',
    permission: 'SunDeck 需要获得 Mac 共享目录的访问权限。',
    localPermission: 'Windows 拒绝访问此目录。',
    expired: '试用或授权已到期，激活后可继续访问。',
    conflict: '已有同名项目。',
    full: '此磁盘空间不足。',
    invalidName: '请输入一个文件夹名称。',
    unknownError: '无法打开目录，请刷新重试。',
  },
} as const;

type Strings = (typeof text)[keyof typeof text];
type Sort = 'name' | 'size' | 'modified';
type PaneData = { directory: BrowseDirectory | null; selection: BrowseEntry[] };
type SavedLocation = { rootId: string; path: string };
const emptyPane: PaneData = { directory: null, selection: [] };
const maxBytes = 4 * 1024 ** 3;
const entryName = (path: string) => path.slice(path.lastIndexOf('/') + 1);
const locationName = ({ root, path }: BrowseDirectory) => (path ? `${root.name} / ${path}` : root.name);

function bytesLabel(bytes: number, locale: string): string {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  let unit = 0;
  while (bytes >= 1024 && unit < units.length - 1) {
    unit++;
    bytes /= 1024;
  }
  return `${new Intl.NumberFormat(locale, { maximumFractionDigits: 1 }).format(bytes)} ${units[unit]}`;
}

function fileIcon(name: string) {
  const ext = name.split('.').pop()?.toLowerCase() ?? '';
  if (['png', 'jpg', 'jpeg', 'webp', 'gif', 'svg', 'heic'].includes(ext)) {
    return <FileImage size={16} strokeWidth={1.6} className="shrink-0 text-[var(--tone-ink-secondary)]" aria-hidden="true" />;
  }
  if (['mov', 'mp4', 'mkv', 'avi', 'webm'].includes(ext)) {
    return <Film size={16} strokeWidth={1.6} className="shrink-0 text-[var(--tone-ink-secondary)]" aria-hidden="true" />;
  }
  return <FileText size={16} strokeWidth={1.6} className="shrink-0 text-[var(--tone-ink-secondary)]" aria-hidden="true" />;
}

function errorCode(error: unknown): string {
  return typeof error === 'object' && error !== null && 'code' in error && typeof error.code === 'string'
    ? error.code
    : error instanceof Error
      ? error.message
      : 'UNKNOWN';
}

function errorText(code: string, side: 'local' | 'remote', t: Strings): string {
  switch (code) {
    case 'FS_PATH_FORBIDDEN':
      return t.forbidden;
    case 'FS_TCC_PERMISSION_REQUIRED':
      return t.permission;
    case 'LOCAL_FS_PERMISSION_REQUIRED':
      return t.localPermission;
    case 'LICENSE_PRO_REQUIRED':
      return t.expired;
    case 'FS_CONFLICT':
      return t.conflict;
    case 'FS_INSUFFICIENT_SPACE':
      return t.full;
    case 'NETWORK_UNAVAILABLE':
    case 'FS_TARGET_CHANGED':
    case 'SYNC_UNAUTHORIZED':
    case 'AUTH_UNAUTHORIZED':
      return side === 'local' ? t.localDisconnected : t.disconnected;
    default:
      return t.unknownError;
  }
}

interface PaneProps {
  reveal: Props['reveal'];
  side: 'local' | 'remote';
  client: BrowseClient;
  heading: string;
  locale: Props['locale'];
  limit: number;
  other: PaneData;
  savedLocation?: SavedLocation;
  onRoots?: (roots: BrowseRoot[]) => void;
  onChange: (pane: PaneData) => void;
  onTransfer: Props['onTransfer'];
  onRecover: Props['onRecover'];
}

function Pane({
  reveal,
  side,
  client,
  heading,
  locale,
  limit,
  other,
  savedLocation,
  onRoots,
  onChange,
  onTransfer,
  onRecover,
}: PaneProps) {
  const t = text[locale];
  const remote = side === 'remote';
  const [roots, setRoots] = useState<BrowseRoot[]>([]);
  const [rootId, setRootId] = useState(savedLocation?.rootId ?? '');
  const [path, setPath] = useState(savedLocation?.path ?? '');
  const [listing, setListing] = useState<BrowseEntry[] | null>(null);
  const [selection, setSelection] = useState<ReadonlySet<string>>(new Set());
  const [showHidden, setShowHidden] = useState(false);
  const [sort, setSort] = useState<Sort>('name');
  const [browseError, setBrowseError] = useState('');
  const [folderError, setFolderError] = useState('');
  const [folderName, setFolderName] = useState<string | null>(null);
  const [busy, setBusy] = useState(true);
  const [saving, setSaving] = useState(false);
  const [located, setLocated] = useState('');
  const locatedRow = useRef<HTMLLabelElement>(null);
  const [refresh, setRefresh] = useState(0);

  const root = roots.find((item) => item.id === rootId);
  const directory = useMemo(() => (root && listing !== null ? { root, path } : null), [root, path, listing]);
  const selected = useMemo(
    () => (listing ?? []).filter((item) => selection.has(item.path) && item.kind === 'file' && item.sizeBytes <= limit),
    [listing, limit, selection],
  );

  useEffect(() => onChange({ directory, selection: selected }), [directory, selected, onChange]);

  useEffect(() => {
    let current = true;
    setBrowseError('');
    setBusy(true);
    client
      .roots()
      .then((freshRoots) => {
        if (!current) return;
        setRoots(freshRoots);
        onRoots?.(freshRoots);
        const previousRoot = freshRoots.find((item) => item.id === rootId);
        const nextRoot = previousRoot ?? (remote ? freshRoots[0] : undefined);
        if (nextRoot?.id !== rootId) {
          setRootId(nextRoot?.id ?? '');
          setPath('');
        }
        if (!nextRoot) setBusy(false);
        else if (previousRoot) {
          return client.list(nextRoot.id, path, showHidden).then((entries) => {
            if (!current) return;
            setListing(entries);
            setBusy(false);
          });
        }
      })
      .catch((error) => {
        if (!current) return;
        setBrowseError(errorCode(error));
        setBusy(false);
      });
    return () => {
      current = false;
    };
  }, [client, onRoots, path, refresh, remote, rootId, showHidden]);

  const sorted = useMemo(() => {
    const collator = new Intl.Collator(locale, { numeric: true, sensitivity: 'base' });
    return [...(listing ?? [])].sort((left, right) => {
      if (left.kind !== right.kind) return left.kind === 'directory' ? -1 : 1;
      if (sort === 'size' && left.sizeBytes !== right.sizeBytes) return right.sizeBytes - left.sizeBytes;
      if (sort === 'modified' && left.modifiedAt !== right.modifiedAt) return right.modifiedAt - left.modifiedAt;
      return collator.compare(entryName(left.path), entryName(right.path));
    });
  }, [listing, locale, sort]);

  useEffect(() => {
    if (!reveal || reveal.side !== side) {
      setLocated('');
      return;
    }
    const parent = reveal.path.slice(0, Math.max(0, reveal.path.lastIndexOf('/')));
    if (rootId !== reveal.rootId || path !== parent) clearEntries();
    setBusy(true);
    setRootId(reveal.rootId);
    setPath(parent);
    if (entryName(reveal.path).startsWith('.')) setShowHidden(true);
    setLocated(reveal.path);
    setRefresh((revision) => revision + 1);
  }, [reveal, side]);

  useEffect(() => {
    if (busy || !located || !locatedRow.current) return;
    locatedRow.current.focus({ preventScroll: true });
    locatedRow.current.scrollIntoView({ block: 'center' });
  }, [busy, located, refresh]);

  function clearEntries() {
    setLocated('');
    setFolderName(null);
    setFolderError('');
    setListing(null);
    setSelection(new Set());
    setBrowseError('');
    onChange(emptyPane);
  }

  function navigate(nextRoot: string, nextPath: string) {
    clearEntries();
    setRootId(nextRoot);
    setPath(nextPath);
    setRefresh((revision) => revision + 1);
  }

  async function create(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!directory || folderName === null || saving) return;
    if (!folderName.trim() || folderName === '.' || folderName === '..' || /[/\\\u0000-\u001f]/u.test(folderName)) {
      setFolderError('INVALID_NAME');
      return;
    }
    setSaving(true);
    setFolderError('');
    try {
      await client.mkdir(directory.root.id, directory.path, folderName);
      navigate(directory.root.id, directory.path);
    } catch (error) {
      const code = errorCode(error);
      if (code === 'FS_CONFLICT' || code === 'FS_INSUFFICIENT_SPACE' || code === 'LOCAL_FS_PERMISSION_REQUIRED') {
        setFolderError(code);
      } else {
        clearEntries();
        setBrowseError(code);
      }
    } finally {
      setSaving(false);
    }
  }

  const recover =
    browseError === 'LICENSE_PRO_REQUIRED'
      ? 'activation'
      : browseError === 'FS_TCC_PERMISSION_REQUIRED' || (!browseError && roots.length === 0)
        ? 'permissions'
        : 'connection';

  const blockedState = !busy && (Boolean(browseError) || (remote && !root));

  return (
    <section className="sd-file-pane" aria-label={heading} aria-busy={busy}>
      <header className="sd-file-between">
        <h2>
          {remote ? (
            <HardDrive size={16} strokeWidth={1.6} className="text-[var(--tone-ink)]" aria-hidden="true" />
          ) : (
            <Laptop size={16} strokeWidth={1.6} className="text-[var(--tone-ink)]" aria-hidden="true" />
          )}
          <span>{heading}</span>
        </h2>
        <ToneButton
          variant="primary"
          size="sm"
          disabled={!onTransfer || !directory || !other.directory || selected.length === 0 || selected.length > 128 || saving}
          onClick={() => {
            if (directory && other.directory && selected.length) {
              onTransfer?.({
                direction: remote ? 'download' : 'upload',
                source: directory,
                destination: other.directory,
                entries: selected,
              });
            }
          }}
        >
          {remote && <ArrowLeft size={14} aria-hidden="true" />}
          <span>{remote ? t.download : t.upload}</span>
          {!remote && <ArrowRight size={14} aria-hidden="true" />}
        </ToneButton>
      </header>

      {blockedState ? (
        <div className="flex flex-1 flex-col items-center justify-center gap-2.5 p-6 text-center">
          <div className="inline-flex size-12 items-center justify-center rounded-[var(--tone-radius-lg)] bg-[var(--tone-bg-subtle)] text-[var(--tone-ink-muted)]">
            <LockKeyhole size={22} strokeWidth={1.75} aria-hidden="true" />
          </div>
          <h3 className="text-[14px] font-semibold text-[var(--tone-ink)]">
            {browseError ? errorText(browseError, side, t) : t.macEmpty}
          </h3>
          <div className="mt-1 flex flex-wrap justify-center gap-2">
            {!remote && (
              <>
                <ToneButton variant="secondary" size="sm" onClick={() => navigate('', '')}>{t.locations}</ToneButton>
                {path && <ToneButton variant="secondary" size="sm" onClick={() => navigate(rootId, path.split('/').slice(0, -1).join('/'))}>{t.up}</ToneButton>}
                <ToneButton variant="secondary" size="sm" onClick={() => navigate(rootId, path)}>{t.refresh}</ToneButton>
              </>
            )}
            {remote && recover === 'permissions' && <p className="basis-full text-center">{t.grant}</p>}
            {remote && path && browseError === 'FS_PATH_FORBIDDEN' && (
              <ToneButton variant="secondary" size="sm" onClick={() => navigate(rootId, '')}>
                {t.returnRoot}
              </ToneButton>
            )}
            {remote && onRecover && (
              <ToneButton variant="secondary" size="sm" onClick={() => {
                onRecover(recover);
                if (recover !== 'activation') navigate(rootId, path);
              }}>
                {recover === 'activation' ? t.activate : recover === 'permissions' ? t.repair : t.retry}
              </ToneButton>
            )}
          </div>
        </div>
      ) : (
        <>
          <div className="sd-file-location">
            <ToneButton
              variant="ghost"
              size="icon-sm"
              aria-label={t.up}
              title={t.up}
              disabled={saving || !root || (remote && !path)}
              onClick={() =>
                path ? navigate(rootId, path.slice(0, Math.max(0, path.lastIndexOf('/')))) : navigate('', '')
              }
            >
              <ArrowUp size={15} aria-hidden="true" />
            </ToneButton>

            {!remote && (
              <select
                aria-label={t.location}
                disabled={saving}
                value={rootId}
                onChange={(event) => navigate(event.target.value, '')}
                className="tone-focus"
              >
                <option value="">{t.location}</option>
                {roots.map((item) => (
                  <option key={item.id} value={item.id}>
                    {localRootName(item.name, locale)}
                  </option>
                ))}
              </select>
            )}

            <span className="sd-file-crumb" title={root ? locationName({ root, path }) : undefined}>
              {remote ? root && locationName({ root, path }) : path || (root ? localRootName(root.name, locale) : '')}
            </span>

            <ToneButton
              variant="ghost"
              size="icon-sm"
              aria-label={t.refresh}
              title={t.refresh}
              disabled={saving || busy}
              onClick={() => navigate(rootId, path)}
            >
              <RefreshCw size={15} aria-hidden="true" />
            </ToneButton>

            <ToneButton
              variant="ghost"
              size="icon-sm"
              aria-label={t.mkdir}
              title={t.mkdir}
              disabled={!directory || saving || folderName !== null}
              onClick={() => setFolderName('')}
            >
              <FolderPlus size={15} aria-hidden="true" />
            </ToneButton>
          </div>

          <div className="sd-file-between sd-file-options">
            <ToneCheckbox
              checked={showHidden}
              disabled={saving}
              onCheckedChange={(checked) => {
                clearEntries();
                setShowHidden(checked);
              }}
            >
              <span>{t.hidden}</span>
            </ToneCheckbox>
            <label className="inline-flex items-center gap-1.5">
              <span>{t.sort}</span>
              <select
                value={sort}
                onChange={(event) => setSort(event.target.value as Sort)}
                className="tone-focus"
              >
                <option value="name">{t.name}</option>
                <option value="size">{t.size}</option>
                <option value="modified">{t.modified}</option>
              </select>
            </label>
          </div>

          {folderName !== null && (
            <form
              className="sd-file-edit"
              onSubmit={create}
              onKeyDown={(event) => {
                if (event.nativeEvent.isComposing) return;
                if (event.key === 'Escape' && !saving) {
                  event.stopPropagation();
                  setFolderName(null);
                  setFolderError('');
                }
              }}
            >
              <label className="flex min-w-0 flex-1 items-center gap-2 text-[13px] font-medium text-[var(--tone-ink-secondary)]">
                <span className="shrink-0">{t.folderName}</span>
                <ToneInput
                  autoFocus
                  value={folderName}
                  onChange={(event) => setFolderName(event.target.value)}
                  disabled={saving}
                  className="h-8 min-w-0 flex-1"
                />
              </label>
              <ToneButton type="submit" variant="primary" size="sm" disabled={saving}>
                {t.create}
              </ToneButton>
              <ToneButton
                variant="secondary"
                size="sm"
                disabled={saving}
                onClick={() => {
                  setFolderName(null);
                  setFolderError('');
                }}
              >
                {t.cancel}
              </ToneButton>
              {folderError && (
                <p role="alert" className="w-full text-[13px] text-[var(--tone-danger-ink)]">
                  {folderError === 'INVALID_NAME' ? t.invalidName : errorText(folderError, side, t)}
                </p>
              )}
            </form>
          )}

          <div className="sd-file-list tone-scrollbar">
            {!busy && located && !listing?.some(item => item.kind === 'file' && item.path === located) && (
              <p role="status" className="p-2 text-[13px] text-[var(--tone-ink-muted)]">
                {locale === 'zh' ? '未找到目标文件，请检查文件是否已移动或删除。' : 'File not found. It may have been moved or deleted.'}
              </p>
            )}
            {busy ? (
              <p role="status" className="p-2 text-[13px] text-[var(--tone-ink-muted)]">
                {t.loading}
              </p>
            ) : !root ? (
              <p className="p-2 text-[13px] text-[var(--tone-ink-muted)]">
                {roots.length ? t.roots : t.localEmpty}
              </p>
            ) : sorted.length === 0 ? (
              <p className="p-2 text-[13px] text-[var(--tone-ink-muted)]">{t.empty}</p>
            ) : (
              <ul aria-label={root ? locationName({ root, path }) : heading}>
                {sorted.map((item) =>
                  item.kind === 'directory' ? (
                    <li key={item.path}>
                      <button
                        className="sd-file-entry sd-plain-trigger tone-focus"
                        type="button"
                        disabled={saving}
                        onClick={() => navigate(rootId, item.path)}
                      >
                        <Folder
                          size={16}
                          strokeWidth={1.75}
                          className="shrink-0 text-[var(--tone-warning)]"
                          style={{ fill: 'var(--tone-warning-soft)' }}
                          aria-hidden="true"
                        />
                        <span>{entryName(item.path)}</span>
                        <ChevronRight size={15} className="shrink-0 text-[var(--tone-ink-muted)]" aria-hidden="true" />
                      </button>
                    </li>
                  ) : (
                    <li key={item.path}>
                      <label
                        ref={located === item.path ? locatedRow : undefined}
                        tabIndex={located === item.path ? -1 : undefined}
                        className="sd-file-entry"
                        data-selected={selection.has(item.path) ? 'true' : undefined}
                      >
                        <input
                          type="checkbox"
                          checked={selection.has(item.path)}
                          disabled={item.sizeBytes > limit || saving}
                          onChange={(event) => {
                            const checked = event.target.checked;
                            setSelection((old) => {
                              const next = new Set(old);
                              if (checked) next.add(item.path);
                              else next.delete(item.path);
                              return next;
                            });
                          }}
                          className="sr-only"
                        />
                        <span
                          aria-hidden="true"
                          data-checked={selection.has(item.path) ? 'true' : 'false'}
                          className="tone-checkbox-box"
                        >
                          <svg
                            viewBox="0 0 12 12"
                            width="11"
                            height="11"
                            fill="none"
                            stroke="currentColor"
                            strokeWidth="2"
                            strokeLinecap="round"
                            strokeLinejoin="round"
                          >
                            <path
                              d="M2.5 6.2 5 8.7 9.5 3.4"
                              pathLength={1}
                              className="tone-checkbox-path"
                              data-checked={selection.has(item.path) ? 'true' : 'false'}
                            />
                          </svg>
                        </span>
                        {fileIcon(item.path)}
                        <span>{entryName(item.path)}</span>
                        <small>
                          {bytesLabel(item.sizeBytes, locale)}
                          {item.sizeBytes > limit && <> · {t.overLimit}</>}
                        </small>
                      </label>
                    </li>
                  ),
                )}
              </ul>
            )}
          </div>

          <p className="sd-file-summary tone-tabular" aria-live="polite">
            {selected.length > 0 ? (
              <>
                {t.selected} {selected.length}
                    {selected.length > 128 && <span role="alert"> · {t.batchLimit}</span>}
                {other.directory && (
                  <>
                    {' '}
                    {remote ? '←' : '→'} {locationName(other.directory)}
                  </>
                )}
              </>
            ) : (
              <>
                {t.max} {bytesLabel(limit, locale)}
              </>
            )}
          </p>
        </>
      )}
    </section>
  );
}

function localRootName(name: string, locale: Props['locale']): string {
  if (locale === 'en') return name;
  switch (name) {
    case 'Desktop':
      return '桌面';
    case 'Documents':
      return '文档';
    case 'Downloads':
      return '下载';
    default:
      return name;
  }
}

function ActivePanes(props: Props) {
  const [local, setLocal] = useState<PaneData>(emptyPane);
  const [remote, setRemote] = useState<{ client: BrowseClient | null; pane: PaneData } | null>(null);
  const [macLocations, setMacLocations] = useState<ReadonlyMap<string, SavedLocation>>(() => new Map());
  const { mac, macId, macScope } = props;

  const changeMacPane = useCallback(
    (pane: PaneData) => {
      setRemote({ client: mac, pane });
      if (!macId || !pane.directory) return;
      const { root, path } = pane.directory;
      setMacLocations((previous) => {
        const saved = previous.get(macId);
        if (saved?.rootId === root.id && saved.path === path) return previous;
        return new Map(previous).set(macId, { rootId: root.id, path });
      });
    },
    [mac, macId],
  );

  const changeMacRoots = useCallback(
    (roots: BrowseRoot[]) => {
      setMacLocations((previous) => {
        const saved = previous.get(macId);
        if (!saved || roots.some((root) => root.id === saved.rootId)) return previous;
        const current = new Map(previous);
        current.delete(macId);
        return current;
      });
    },
    [macId],
  );

  const t = text[props.locale];
  return (
    <div className="sd-file-panes">
      <Pane
        reveal={props.reveal}
        side="local"
        client={props.local}
        heading={t.local}
        locale={props.locale}
        limit={Math.min(maxBytes, props.uploadLimit)}
        other={remote && remote.client === mac ? remote.pane : emptyPane}
        onChange={setLocal}
        onTransfer={props.onTransfer}
        onRecover={props.onRecover}
      />
      {mac ? (
        <Pane
          key={JSON.stringify([macId, macScope])}
          reveal={props.reveal}
          side="remote"
          client={mac}
          heading={props.macName || t.remote}
          locale={props.locale}
          limit={Math.min(maxBytes, props.downloadLimit)}
          other={local}
          savedLocation={macLocations.get(macId)}
          onRoots={changeMacRoots}
          onChange={changeMacPane}
          onTransfer={props.onTransfer}
          onRecover={props.onRecover}
        />
      ) : (
        <section className="sd-file-pane" aria-label={props.macName || t.remote}>
          <header className="sd-file-between">
            <h2>
              <HardDrive size={16} strokeWidth={1.6} className="text-[var(--tone-ink)]" aria-hidden="true" />
              <span>{props.macName || t.remote}</span>
            </h2>
            <ToneButton variant="primary" size="sm" disabled>
              <ArrowLeft size={14} aria-hidden="true" />
              <span>{t.download}</span>
            </ToneButton>
          </header>
          <div className="flex flex-1 flex-col items-center justify-center gap-2.5 p-6 text-center">
            <div className="inline-flex size-12 items-center justify-center rounded-[var(--tone-radius-lg)] bg-[var(--tone-bg-subtle)] text-[var(--tone-ink-muted)]">
              <LockKeyhole size={22} strokeWidth={1.75} aria-hidden="true" />
            </div>
            <h3 role="status" className="text-[14px] font-semibold text-[var(--tone-ink)]">
              {t.disconnected}
            </h3>
            {props.onRecover && (
              <ToneButton variant="secondary" size="sm" onClick={() => props.onRecover?.('connection')}>
                {t.retry}
              </ToneButton>
            )}
          </div>
        </section>
      )}
    </div>
  );
}

export function FileBrowser(props: Props) {
  return (
    <div className="sd-file-browser">
      <ActivePanes {...props} />
      {props.queue && <div className="sd-file-queue">{props.queue}</div>}
    </div>
  );
}
