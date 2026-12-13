import { useCallback, useEffect, useMemo, useState, type FormEvent, type ReactNode } from 'react';
import { ArrowLeft, ArrowRight, ArrowUp, ChevronRight, FileText, Folder, FolderPlus, HardDrive, Laptop, RefreshCw } from 'lucide-react';
import './fileBrowser.css';

export interface BrowseRoot { id: string; name: string }
export interface BrowseEntry {
  path: string;
  kind: 'file' | 'directory';
  sizeBytes: number;
  modifiedAt: number;
  revision?: string;
}
export interface BrowseDirectory { root: BrowseRoot; path: string }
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
interface Props {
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
    local: 'This Windows PC', remote: 'Mac', upload: 'Send to Mac', download: 'Save to Windows',
    location: 'Location', up: 'Up one level', refresh: 'Refresh', mkdir: 'New folder',
    hidden: 'Show hidden items', sort: 'Sort by', name: 'Name', size: 'Size', modified: 'Date modified',
    folderName: 'Folder name', create: 'Create', cancel: 'Cancel', empty: 'This folder is empty.',
    loading: 'Loading folders…', localEmpty: 'No local folders are available.',
    roots: 'Choose a location to browse your files.', macEmpty: 'No folder is shared with this device.',
    overLimit: 'Above the transfer limit', selected: 'Selected', max: 'Maximum per file',
    retry: 'Check connection', repair: 'Review Mac sharing permissions', activate: 'Activate this Mac',
    disconnected: 'Connect to this Mac to browse its shared folder.',
    forbidden: 'This folder is unavailable.', returnRoot: 'Return to shared root',
    permission: 'SunDeck needs access to the shared folder on this Mac.',
    localPermission: 'Windows denied access to this folder.', expired: 'The Mac license or trial has expired.',
    conflict: 'An item with this name already exists.', full: 'There is not enough space on this drive.',
    invalidName: 'Enter a single folder name.', unknownError: 'The folder could not be opened. Try refreshing.',
  },
  zh: {
    local: '本机 Windows', remote: 'Mac', upload: '发到 Mac', download: '存到本机',
    location: '位置', up: '返回上级', refresh: '刷新', mkdir: '新建文件夹',
    hidden: '显示隐藏项', sort: '排序方式', name: '名称', size: '大小', modified: '修改时间',
    folderName: '文件夹名称', create: '新建', cancel: '取消', empty: '此目录为空。',
    loading: '正在加载目录…', localEmpty: '没有可用的本机目录。',
    roots: '选择一个位置来浏览文件。', macEmpty: '此设备尚未获得共享目录授权。',
    overLimit: '超出传输上限', selected: '已选', max: '单个文件最大',
    retry: '检查连接', repair: '查看 Mac 共享权限', activate: '激活这台 Mac',
    disconnected: '连接这台 Mac 后可浏览共享目录。',
    forbidden: '此目录不可访问。', returnRoot: '返回共享根',
    permission: 'SunDeck 需要获得 Mac 共享目录的访问权限。',
    localPermission: 'Windows 拒绝访问此目录。', expired: 'Mac 试用或授权已到期。',
    conflict: '已有同名项目。', full: '此磁盘空间不足。',
    invalidName: '请输入一个文件夹名称。', unknownError: '无法打开目录，请刷新重试。',
  },
} as const;

type Strings = typeof text[keyof typeof text];
type Sort = 'name' | 'size' | 'modified';
type PaneData = { directory: BrowseDirectory | null; selection: BrowseEntry[] };
type SavedLocation = { rootId: string; path: string };
const emptyPane: PaneData = { directory: null, selection: [] };
const maxBytes = 4 * 1024 ** 3;
const entryName = (path: string) => path.slice(path.lastIndexOf('/') + 1);
const locationName = ({ root, path }: BrowseDirectory) => path ? `${root.name} / ${path}` : root.name;

function bytesLabel(bytes: number, locale: string): string {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  let unit = 0;
  while (bytes >= 1024 && unit < units.length - 1) {
    unit++;
    bytes /= 1024;
  }
  return `${new Intl.NumberFormat(locale, { maximumFractionDigits: 1 }).format(bytes)} ${units[unit]}`;
}

function errorCode(error: unknown): string {
  return typeof error === 'object' && error !== null && 'code' in error && typeof error.code === 'string'
    ? error.code : error instanceof Error ? error.message : 'UNKNOWN';
}

function errorText(code: string, t: Strings): string {
  switch (code) {
    case 'FS_PATH_FORBIDDEN': return t.forbidden;
    case 'FS_TCC_PERMISSION_REQUIRED': return t.permission;
    case 'LOCAL_FS_PERMISSION_REQUIRED': return t.localPermission;
    case 'LICENSE_PRO_REQUIRED': return t.expired;
    case 'FS_CONFLICT': return t.conflict;
    case 'FS_INSUFFICIENT_SPACE': return t.full;
    case 'NETWORK_UNAVAILABLE':
    case 'FS_TARGET_CHANGED':
    case 'SYNC_UNAUTHORIZED':
    case 'AUTH_UNAUTHORIZED': return t.disconnected;
    default: return t.unknownError;
  }
}

interface PaneProps {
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
  side, client, heading, locale, limit, other, savedLocation, onRoots, onChange, onTransfer, onRecover,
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
  const [refresh, setRefresh] = useState(0);
  const root = roots.find(item => item.id === rootId);
  const directory = useMemo(() => root && listing !== null ? { root, path } : null, [root, path, listing]);
  const selected = useMemo(() => (listing ?? []).filter(item =>
    selection.has(item.path) && item.kind === 'file' && item.sizeBytes <= limit), [listing, limit, selection]);

  useEffect(() => onChange({ directory, selection: selected }), [directory, selected, onChange]);

  useEffect(() => {
    let current = true;
    setBrowseError('');
    setBusy(true);
    client.roots().then(freshRoots => {
      if (!current) return;
      setRoots(freshRoots);
      onRoots?.(freshRoots);
      const previousRoot = freshRoots.find(item => item.id === rootId);
      const nextRoot = previousRoot ?? (remote ? freshRoots[0] : undefined);
      if (nextRoot?.id !== rootId) {
        setRootId(nextRoot?.id ?? '');
        setPath('');
      }
      if (!nextRoot) setBusy(false);
      else if (previousRoot) return client.list(nextRoot.id, path, showHidden).then(entries => {
        if (!current) return;
        setListing(entries);
        setBusy(false);
      });
    }).catch(error => {
      if (!current) return;
      setBrowseError(errorCode(error));
      setBusy(false);
    });
    return () => { current = false; };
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

  function clearEntries() {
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
    setRefresh(revision => revision + 1);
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

  const recover = browseError === 'LICENSE_PRO_REQUIRED' ? 'activation'
    : browseError === 'FS_TCC_PERMISSION_REQUIRED' || (!browseError && roots.length === 0) ? 'permissions'
      : 'connection';

  return <section className="sd-file-pane" aria-label={heading} aria-busy={busy}>
    <header className="sd-file-between">
      <h2>{remote ? <HardDrive aria-hidden="true" /> : <Laptop aria-hidden="true" />}{heading}</h2>
      <button className="sd-file-direction" type="button" disabled={!onTransfer || !directory ||
        !other.directory || selected.length === 0 || saving}
        onClick={() => {
          if (directory && other.directory && selected.length) onTransfer?.({
            direction: remote ? 'download' : 'upload', source: directory,
            destination: other.directory, entries: selected,
          });
        }}>
        {remote && <ArrowLeft aria-hidden="true" />}{remote ? t.download : t.upload}{!remote && <ArrowRight aria-hidden="true" />}
      </button>
    </header>

    <div className="sd-file-location">
      <button type="button" aria-label={t.up} title={t.up} disabled={saving || !root || (remote && !path)}
        onClick={() => path ? navigate(rootId, path.slice(0, Math.max(0, path.lastIndexOf('/')))) : navigate('', '')}>
        <ArrowUp aria-hidden="true" />
      </button>
      {!remote && <select aria-label={t.location} disabled={saving} value={rootId}
        onChange={event => navigate(event.target.value, '')}>
        <option value="">{t.location}</option>
        {roots.map(item => <option key={item.id} value={item.id}>{localRootName(item.name, locale)}</option>)}
      </select>}
      <span className="sd-file-crumb" title={root ? locationName({ root, path }) : undefined}>
        {remote ? (root && locationName({ root, path })) : path}
      </span>
      <button type="button" aria-label={t.refresh} title={t.refresh} disabled={saving || busy}
        onClick={() => navigate(rootId, path)}><RefreshCw aria-hidden="true" /></button>
      <button type="button" aria-label={t.mkdir} title={t.mkdir} disabled={!directory || saving || folderName !== null}
        onClick={() => setFolderName('')}><FolderPlus aria-hidden="true" /></button>
    </div>

    <div className="sd-file-between sd-file-options">
      <label><input type="checkbox" checked={showHidden} disabled={saving}
        onChange={event => { clearEntries(); setShowHidden(event.target.checked); }} /> {t.hidden}</label>
      <label>{t.sort} <select value={sort} onChange={event => setSort(event.target.value as Sort)}>
        <option value="name">{t.name}</option><option value="size">{t.size}</option><option value="modified">{t.modified}</option>
      </select></label>
    </div>

    {folderName !== null && <form className="sd-file-edit" onSubmit={create} onKeyDown={event => {
      if (event.key === 'Escape' && !saving) { event.stopPropagation(); setFolderName(null); setFolderError(''); }
    }}>
      <label>{t.folderName}<input autoFocus value={folderName} onChange={event => setFolderName(event.target.value)} disabled={saving} /></label>
      <button type="submit" disabled={saving}>{t.create}</button>
      <button type="button" disabled={saving} onClick={() => { setFolderName(null); setFolderError(''); }}>{t.cancel}</button>
      {folderError && <p role="alert">{folderError === 'INVALID_NAME' ? t.invalidName : errorText(folderError, t)}</p>}
    </form>}

    <div className="sd-file-list">
      {busy ? <p role="status">{t.loading}</p> : browseError || (remote && !root) ? <div>
        <p role="status">{browseError ? errorText(browseError, t) : t.macEmpty}</p>
        {remote && path && browseError === 'FS_PATH_FORBIDDEN' &&
          <button type="button" onClick={() => navigate(rootId, '')}>{t.returnRoot}</button>}
        {remote && onRecover && <button type="button" onClick={() => onRecover(recover)}>
          {recover === 'activation' ? t.activate : recover === 'permissions' ? t.repair : t.retry}
        </button>}
      </div> : !root ? <p>{roots.length ? t.roots : t.localEmpty}</p> : sorted.length === 0 ? <p>{t.empty}</p>
        : <ul aria-label={root ? locationName({ root, path }) : heading}>
          {sorted.map(item => item.kind === 'directory' ?
            <li key={item.path}><button className="sd-file-entry" type="button" disabled={saving}
              onClick={() => navigate(rootId, item.path)}><Folder aria-hidden="true" />
              <span>{entryName(item.path)}</span><ChevronRight aria-hidden="true" /></button></li>
            : <li key={item.path}><label className="sd-file-entry">
              <input type="checkbox" checked={selection.has(item.path)} disabled={item.sizeBytes > limit || saving}
                onChange={event => {
                  const checked = event.target.checked;
                  setSelection(old => {
                    const next = new Set(old);
                    if (checked) next.add(item.path);
                    else next.delete(item.path);
                    return next;
                  });
                }} />
              <FileText aria-hidden="true" /><span>{entryName(item.path)}</span>
              <small>{bytesLabel(item.sizeBytes, locale)}{item.sizeBytes > limit && <> · {t.overLimit}</>}</small>
            </label></li>)}
        </ul>}
    </div>
    <p className="sd-file-summary" aria-live="polite">
      {selected.length > 0
        ? <>{t.selected} {selected.length}{other.directory && <> {remote ? '←' : '→'} {locationName(other.directory)}</>}</>
        : <>{t.max} {bytesLabel(limit, locale)}</>}
    </p>
  </section>;
}

function localRootName(name: string, locale: Props['locale']): string {
  if (locale === 'en') return name;
  switch (name) {
    case 'Desktop': return '桌面';
    case 'Documents': return '文档';
    case 'Downloads': return '下载';
    default: return name;
  }
}

function ActivePanes(props: Props) {
  const [local, setLocal] = useState<PaneData>(emptyPane);
  const [remote, setRemote] = useState<{ client: BrowseClient | null; pane: PaneData } | null>(null);
  const [macLocations, setMacLocations] = useState<ReadonlyMap<string, SavedLocation>>(() => new Map());
  const { mac, macId, macScope } = props;
  const changeMacPane = useCallback((pane: PaneData) => {
    setRemote({ client: mac, pane });
    if (!macId || !pane.directory) return;
    const { root, path } = pane.directory;
    setMacLocations(previous => {
      const saved = previous.get(macId);
      if (saved?.rootId === root.id && saved.path === path) return previous;
      return new Map(previous).set(macId, { rootId: root.id, path });
    });
  }, [mac, macId]);
  const changeMacRoots = useCallback((roots: BrowseRoot[]) => {
    setMacLocations(previous => {
      const saved = previous.get(macId);
      if (!saved || roots.some(root => root.id === saved.rootId)) return previous;
      const current = new Map(previous);
      current.delete(macId);
      return current;
    });
  }, [macId]);
  const t = text[props.locale];
  return <div className="sd-file-panes">
    <Pane side="local" client={props.local} heading={t.local} locale={props.locale}
      limit={Math.min(maxBytes, props.uploadLimit)}
      other={remote && remote.client === mac ? remote.pane : emptyPane} onChange={setLocal}
      onTransfer={props.onTransfer} onRecover={props.onRecover} />
    {mac ? <Pane key={JSON.stringify([macId, macScope])} side="remote" client={mac}
      heading={props.macName || t.remote} locale={props.locale}
      limit={Math.min(maxBytes, props.downloadLimit)} other={local} savedLocation={macLocations.get(macId)}
      onRoots={changeMacRoots} onChange={changeMacPane}
      onTransfer={props.onTransfer} onRecover={props.onRecover} /> :
      <section className="sd-file-pane" aria-label={props.macName || t.remote}>
        <header className="sd-file-between">
          <h2><HardDrive aria-hidden="true" />{props.macName || t.remote}</h2>
          <button className="sd-file-direction" type="button" disabled><ArrowLeft aria-hidden="true" />{t.download}</button>
        </header>
        <p role="status">{t.disconnected}</p>
        {props.onRecover && <button type="button" onClick={() => props.onRecover?.('connection')}>{t.retry}</button>}
      </section>}
  </div>;
}

export function FileBrowser(props: Props) {
  return <div className="sd-file-browser">
    <ActivePanes {...props} />
    {props.queue && <div className="sd-file-queue">{props.queue}</div>}
  </div>;
}
