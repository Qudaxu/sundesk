import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowDown,
  ArrowLeft,
  ArrowUp,
  BadgeCheck,
  ChevronDown,
  ChevronRight,
  Clipboard,
  FileUp,
  FolderOpen,
  Keyboard,
  Laptop,
  Link2,
  LoaderCircle,
  Lock,
  Monitor,
  RefreshCw,
  Settings,
  Wrench,
  X,
} from 'lucide-react';
import {
  bindLegacyLicense,
  browserPreviewState,
  cancelDownload,
  chooseFiles,
  chooseMoonlightPath,
  clearLicense,
  importLicense,
  isInsideWebView,
  launchRemoteStream,
  onState,
  openInboxFolder,
  openReceivedFile,
  pairManual,
  pairWithUri,
  reconnectRemoteStream,
  refreshStatus,
  reopenOnboarding,
  requestState,
  restoreMoonlightBackup,
  returnToRemote,
  sendDroppedFiles,
  setAdvancedStreamOptions,
  setClipboardPaused,
  setDockEnabled,
  setHotkey,
  setNativeTheme,
  setStrictLicense,
  setQualityPreset,
  type HotkeyState,
  type SundeckState,
} from './bridge';
import { containsDraggedFiles, hasDroppedDirectory } from './dock/dockHelpers';
import { OnboardingWizard } from './onboarding/OnboardingWizard';
import { PairedDevices } from './PairedDevices';

type ThemePreference = 'system' | 'light' | 'dark';
type ActiveView = 'home' | 'settings' | 'license';

const THEME_STORAGE_KEY = 'sundeck_theme_preference';

const emptyState: SundeckState = {
  ...browserPreviewState,
  paired: false,
  paired_devices: [],
  active_device_id: "",
  server_name: '',
  host: '',
  cert_sha256: '',
  client_id: '',
  sync_state: 'disconnected',
  rtt_ms: null,
  moonlight_focused: false,
  moonlight_running: false,
  moonlight_streaming: false,
  moonlight_minimized: false,
  moonlight_installed: false,
  moonlight_path: '',
  moonlight_optimized: false,
  last_clipboard: null,
  downloads: [],
  remote_state: null,
  remote_control_feedback: null,
};

function loadThemePreference(): ThemePreference {
  try {
    const raw = window.localStorage.getItem(THEME_STORAGE_KEY);
    if (raw === 'light' || raw === 'dark' || raw === 'system') return raw;
  } catch {
    // ignore storage errors
  }
  return 'system';
}

function applyThemePreference(pref: ThemePreference) {
  document.documentElement.dataset.theme = pref;
  try {
    window.localStorage.setItem(THEME_STORAGE_KEY, pref);
  } catch {
    // ignore storage errors
  }
}

function formatBytes(bytes: number): string {
  if (bytes >= 1073741824) return `${(bytes / 1073741824).toFixed(1)} GB`;
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

function Switch({
  checked,
  onChange,
  label,
  disabled = false,
}: {
  checked: boolean;
  onChange: (value: boolean) => void;
  label: string;
  disabled?: boolean;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      aria-label={label}
      disabled={disabled}
      onClick={() => onChange(!checked)}
      className="relative h-5 w-9 shrink-0 rounded-full transition-colors duration-120"
      style={{ background: checked ? 'var(--sd-accent)' : 'var(--sd-border-default)' }}
    >
      <span
        className={`absolute left-0.5 top-0.5 size-4 rounded-full bg-white shadow-sm transition-transform duration-120 ${
          checked ? 'translate-x-4' : ''
        }`}
      />
    </button>
  );
}

export default function App() {
  const inWebView = useMemo(isInsideWebView, []);
  const [state, setState] = useState<SundeckState>(inWebView ? emptyState : browserPreviewState);
  const [view, setView] = useState<ActiveView>('home');
  const licenseHeading = useRef<HTMLHeadingElement>(null);
  const lastLicenseRequest = useRef(0);
  const [theme, setTheme] = useState<ThemePreference>(() => loadThemePreference());
  const [showManualPair, setShowManualPair] = useState(false);
  const [pairMode, setPairMode] = useState<'uri' | 'manual'>('uri');
  const [uri, setUri] = useState('');
  const [hostName, setHostName] = useState('');
  const [port, setPort] = useState(48100);
  const [pin, setPin] = useState('');
  const [licenseInput, setLicenseInput] = useState('');
  const [showAdvanced, setShowAdvanced] = useState(false);
  const [dropActive, setDropActive] = useState(false);
  const [folderDropWarning, setFolderDropWarning] = useState(false);
  const [proDropBlocked, setProDropBlocked] = useState(false);
  const [capturing, setCapturing] = useState(false);
  const [draft, setDraft] = useState<Omit<HotkeyState, 'label'>>({
    enabled: false,
    ctrl: true,
    alt: true,
    shift: false,
    win: false,
    key: 'U',
  });

  useEffect(() => {
    applyThemePreference(theme);
    setNativeTheme(theme);
  }, [theme]);

  useLayoutEffect(() => {
    if (view === 'license') {
      licenseHeading.current?.focus();
      licenseHeading.current?.scrollIntoView({ block: 'start' });
    }
  }, [view]);

  useEffect(() => {
    if (state.open_license_request && state.open_license_request !== lastLicenseRequest.current) {
      lastLicenseRequest.current = state.open_license_request;
      setView('license');
    }
  }, [state.open_license_request]);

  useEffect(() => {
    const off = onState(setState);
    if (inWebView) requestState();
    return off;
  }, [inWebView]);

  useEffect(() => {
    if (!capturing) {
      const { enabled, ctrl, alt, shift, win, key } = state.hotkey;
      setDraft({ enabled, ctrl, alt, shift, win, key });
    }
  }, [state.hotkey, capturing]);

  const connected = state.sync_state === 'connected';
  const pairing = state.sync_state === 'pairing';
  const isPro = state.license.status === 'valid' && state.license.tier === 'pro';
  const uploadBlockedByStrictGate =
    state.license.strict_gate_enforced && !state.license.capabilities.file_upload;
  const fingerprint = state.cert_sha256
    ? `${state.cert_sha256.slice(0, 12)}…${state.cert_sha256.slice(-8)}`
    : '—';

  const mergedTransfers = useMemo(() => {
    const items: Array<{
      id: string;
      direction: 'in' | 'out';
      name: string;
      sizeBytes: number;
      progress: number | null;
      state: string;
      savedPath?: string;
      error?: string;
      timestamp: number;
    }> = [];
    for (const dl of state.downloads) {
      const pct =
        dl.total_bytes > 0 ? Math.min(100, Math.round((dl.received_bytes / dl.total_bytes) * 100)) : 0;
      items.push({
        id: `in-${dl.id}`,
        direction: 'in',
        name: dl.saved_name || dl.name,
        sizeBytes: dl.total_bytes,
        progress: dl.state === 'downloading' ? pct : null,
        state: dl.state,
        savedPath: dl.saved_path,
        error: dl.error,
        timestamp: dl.started_at || 0,
      });
    }
    state.uploads.forEach((up, idx) => {
      const pct = up.total_bytes > 0 ? Math.min(100, Math.round((up.sent_bytes / up.total_bytes) * 100)) : 0;
      items.push({
        id: `out-${up.id}`,
        direction: 'out',
        name: up.name,
        sizeBytes: up.total_bytes,
        progress: up.state === 'uploading' || up.state === 'queued' ? pct : null,
        state: up.state,
        error: up.error,
        timestamp: Number(up.id) || (state.uploads.length - idx),
      });
    });
    return items.sort((a, b) => b.timestamp - a.timestamp).slice(0, 4);
  }, [state.downloads, state.uploads]);

  if (!state.onboarding_completed) {
    return (
      <main
        className="min-h-full"
        style={{ background: 'var(--sd-bg-canvas)', color: 'var(--sd-text-primary)' }}
      >
        {!inWebView && (
          <div className="mx-auto max-w-[540px] px-5 pt-4">
            <div
              className="rounded-[8px] px-3 py-2 text-[11px]"
              style={{
                background: 'var(--sd-warning-subtle)',
                color: 'var(--sd-warning)',
              }}
            >
              浏览器预览模式：请从 Windows 系统托盘打开 SunDeck 以控制真实服务。
            </div>
          </div>
        )}
        <OnboardingWizard state={state} />
      </main>
    );
  }

  const statusText = !state.paired
    ? '等待配对'
    : connected
      ? `${state.server_name || 'Mac'} 在线`
      : state.sync_state === 'reconnecting'
        ? '重连中'
        : '离线';

  const statusDotColor = !state.paired
    ? 'var(--sd-text-tertiary)'
    : connected
      ? 'var(--sd-success)'
      : 'var(--sd-warning)';

  const qualitySummary = `${state.quality_preset === 'office' ? '办公超清晰' : '影音流畅'} · ${
    state.refresh_policy === 'auto_high'
      ? `自动 ${state.monitor_refresh_hz >= 120 ? '120Hz' : `${state.monitor_refresh_hz}Hz`}`
      : '锁定 60Hz'
  }`;

  const licenseShortLabel = isPro
    ? state.license.perpetual
      ? 'Pro 永久授权'
      : 'Pro 授权'
    : '免费基础版';

  if (view !== 'home') {
    return (
      <main
        className="flex min-h-full flex-col"
        style={{ background: 'var(--sd-bg-canvas)', color: 'var(--sd-text-primary)' }}
      >
        <header
          className="sticky top-0 z-10 flex h-[52px] shrink-0 items-center justify-between px-5"
          style={{
            background: 'var(--sd-bg-canvas)',
            borderBottom: '1px solid var(--sd-border-subtle)',
          }}
        >
          <button
            type="button"
            onClick={() => setView('home')}
            className="inline-flex items-center gap-1.5 rounded-[6px] px-2 py-1 text-[13px] font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
            style={{ color: 'var(--sd-text-primary)' }}
          >
            <ArrowLeft size={15} strokeWidth={1.75} />
            <span>返回</span>
          </button>
          <span className="text-[14px] font-semibold">设置</span>
          <div className="w-12" />
        </header>

        <div className="mx-auto flex w-full max-w-[540px] flex-1 flex-col gap-5 px-5 py-5">
          {/* 连接与画质 */}
          <section className="space-y-2">
            <h2 className="px-1 text-[12px] font-medium" style={{ color: 'var(--sd-text-secondary)' }}>
              连接与画质
            </h2>
            <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
              <div className="p-3.5">
                <div className="mb-2.5 flex items-center justify-between">
                  <span className="text-[13px] font-medium">画质场景</span>
                  {state.setup_status.reconnect_pending && (
                    <button
                      type="button"
                      disabled={state.setup_status.stream_launching}
                      onClick={reconnectRemoteStream}
                      className="inline-flex items-center gap-1 rounded-[6px] px-2 py-1 text-[11px] font-medium text-white disabled:opacity-50"
                      style={{ background: 'var(--sd-accent)' }}
                    >
                      <RefreshCw size={11} />
                      立即重连生效
                    </button>
                  )}
                </div>
                <div className="grid grid-cols-2 gap-2">
                  <button
                    type="button"
                    onClick={() => setQualityPreset('office')}
                    className="rounded-[8px] border p-2.5 text-left transition-colors"
                    style={{
                      borderColor:
                        state.quality_preset === 'office'
                          ? 'var(--sd-accent)'
                          : 'var(--sd-border-subtle)',
                      background:
                        state.quality_preset === 'office'
                          ? 'var(--sd-accent-subtle)'
                          : 'var(--sd-bg-subtle)',
                    }}
                  >
                    <div className="text-[12.5px] font-medium">办公 / 写代码</div>
                    <div className="mt-0.5 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      {state.setup_status.yuv444_degraded_to_420
                        ? '高码率高清低延迟模式'
                        : '文字超清晰，低延迟优化'}
                    </div>
                  </button>
                  <button
                    type="button"
                    onClick={() => setQualityPreset('smooth')}
                    className="rounded-[8px] border p-2.5 text-left transition-colors"
                    style={{
                      borderColor:
                        state.quality_preset === 'smooth'
                          ? 'var(--sd-accent)'
                          : 'var(--sd-border-subtle)',
                      background:
                        state.quality_preset === 'smooth'
                          ? 'var(--sd-accent-subtle)'
                          : 'var(--sd-bg-subtle)',
                    }}
                  >
                    <div className="text-[12.5px] font-medium">影音 / 省流量</div>
                    <div className="mt-0.5 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      更省带宽，弱网更流畅
                    </div>
                  </button>
                </div>
              </div>

              <div className="flex items-center justify-between px-3.5 py-3">
                <div>
                  <div className="text-[13px] font-medium">刷新率策略</div>
                  <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                    当前本机显示器 {state.monitor_refresh_hz}Hz
                  </div>
                </div>
                <div
                  className="inline-flex rounded-[7px] p-0.5"
                  style={{ background: 'var(--sd-bg-subtle)' }}
                >
                  {(
                    [
                      ['auto_high', '自动高刷'],
                      ['lock_60', '锁定 60Hz'],
                    ] as const
                  ).map(([val, label]) => (
                    <button
                      key={val}
                      type="button"
                      onClick={() =>
                        setAdvancedStreamOptions({
                          vsync_override: state.vsync_override,
                          frame_pacing_override: state.frame_pacing_override,
                          refresh_policy: val,
                        })
                      }
                      className="rounded-[5px] px-2.5 py-1 text-[11.5px] font-medium transition-colors"
                      style={{
                        background:
                          state.refresh_policy === val ? 'var(--sd-bg-surface)' : 'transparent',
                        color:
                          state.refresh_policy === val
                            ? 'var(--sd-text-primary)'
                            : 'var(--sd-text-secondary)',
                      }}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </div>

            </div>
          </section>

          <PairedDevices state={state} />

          {/* 外观与控制坞 */}
          <section className="space-y-2">
            <h2 className="px-1 text-[12px] font-medium" style={{ color: 'var(--sd-text-secondary)' }}>
              外观与悬浮控制坞
            </h2>
            <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
              <div className="flex items-center justify-between px-3.5 py-3">
                <span className="text-[13px] font-medium">外观模式</span>
                <div
                  className="inline-flex rounded-[7px] p-0.5"
                  style={{ background: 'var(--sd-bg-subtle)' }}
                >
                  {(
                    [
                      ['system', '跟随系统'],
                      ['light', '浅色'],
                      ['dark', '深色'],
                    ] as const
                  ).map(([val, label]) => (
                    <button
                      key={val}
                      type="button"
                      onClick={() => setTheme(val)}
                      className="rounded-[5px] px-2.5 py-1 text-[11.5px] font-medium transition-colors"
                      style={{
                        background: theme === val ? 'var(--sd-bg-surface)' : 'transparent',
                        color:
                          theme === val ? 'var(--sd-text-primary)' : 'var(--sd-text-secondary)',
                      }}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </div>
              <div className="flex items-center justify-between px-3.5 py-3">
                <div>
                  <div className="text-[13px] font-medium">右上角隐身式悬浮控制坞</div>
                  <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                    全屏远程 Mac 时在右侧边缘悬停呼出快捷控制栏
                  </div>
                </div>
                <Switch
                  checked={state.dock_enabled}
                  onChange={setDockEnabled}
                  label="启用右上角悬浮控制坞"
                />
              </div>
            </div>
          </section>

          {/* 文件与快捷键 */}
          <section className="space-y-2">
            <h2 className="px-1 text-[12px] font-medium" style={{ color: 'var(--sd-text-secondary)' }}>
              文件与快捷键
            </h2>
            <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
              <div className="flex items-center justify-between gap-3 px-3.5 py-3">
                <div className="min-w-0">
                  <div className="text-[13px] font-medium">SunDeck 接收文件夹</div>
                  <div
                    className="truncate font-mono text-[11px]"
                    style={{ color: 'var(--sd-text-secondary)' }}
                  >
                    {state.inbox_path}
                  </div>
                </div>
                <button
                  type="button"
                  onClick={openInboxFolder}
                  className="inline-flex shrink-0 items-center gap-1 rounded-[6px] px-2.5 py-1 text-[12px] font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
                  style={{ background: 'var(--sd-bg-subtle)' }}
                >
                  <FolderOpen size={13} />
                  打开
                </button>
              </div>

              <div className="space-y-2.5 px-3.5 py-3">
                <div className="flex items-center justify-between">
                  <div>
                    <div className="text-[13px] font-medium">资源管理器发文件快捷键</div>
                    <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      默认关闭；开启后选中文件按 {state.hotkey.label} 直接发给 Mac
                    </div>
                  </div>
                  <Switch
                    checked={draft.enabled}
                    onChange={(enabled) => {
                      const next = { ...draft, enabled };
                      setDraft(next);
                      setHotkey(next);
                    }}
                    label="启用全局发送文件快捷键"
                  />
                </div>
                {draft.enabled && (
                  <div className="flex items-center gap-2">
                    <button
                      type="button"
                      onClick={() => setCapturing(true)}
                      onKeyDown={(e) => {
                        if (!capturing) return;
                        e.preventDefault();
                        const k = e.key.toUpperCase();
                        if (k.length === 1 && /[A-Z0-9]/.test(k) && (e.ctrlKey || e.altKey)) {
                          const next = {
                            enabled: draft.enabled,
                            ctrl: e.ctrlKey,
                            alt: e.altKey,
                            shift: e.shiftKey,
                            win: e.metaKey,
                            key: k,
                          };
                          setDraft(next);
                          setHotkey(next);
                          setCapturing(false);
                        }
                      }}
                      className="inline-flex items-center gap-1.5 rounded-[6px] border px-2.5 py-1 text-[12px]"
                      style={{
                        borderColor: capturing ? 'var(--sd-accent)' : 'var(--sd-border-default)',
                        background: 'var(--sd-bg-subtle)',
                      }}
                    >
                      <Keyboard size={13} />
                      {capturing ? '请按下组合键（如 Ctrl+Alt+U）…' : `修改快捷键 (${state.hotkey.label})`}
                    </button>
                  </div>
                )}
              </div>
            </div>
          </section>

          {/* 授权 */}
          <section className="space-y-2">
            <h2
              ref={licenseHeading}
              tabIndex={-1}
              className="scroll-mt-[64px] px-1 text-[12px] font-medium"
              style={{ color: 'var(--sd-text-secondary)' }}
            >
              授权
            </h2>
            <div className="sd-surface space-y-3 rounded-[10px] p-3.5">
              <div className="flex items-center justify-between">
                <div className="flex items-center gap-2">
                  <BadgeCheck
                    size={18}
                    style={{ color: isPro ? 'var(--sd-success)' : 'var(--sd-text-tertiary)' }}
                  />
                  <div>
                    <div className="text-[13px] font-medium">{licenseShortLabel}</div>
                    <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      {state.license.message ||
                        (isPro ? '已激活全功能离线授权' : '连接 Mac 后自动同步，或粘贴离线激活码')}
                    </div>
                  </div>
                </div>
                {state.paired && (
                  <button
                    type="button"
                    onClick={refreshStatus}
                    className="rounded-[6px] px-2.5 py-1 text-[11.5px] font-medium transition-colors hover:bg-[var(--sd-bg-hover)]"
                    style={{ background: 'var(--sd-bg-subtle)' }}
                  >
                    同步状态
                  </button>
                )}
              </div>

              <div className="flex items-center justify-between gap-3 border-y border-[var(--sd-border-subtle)] py-2.5">
                <div>
                  <div className="text-[13px] font-medium">严格授权门控</div>
                  <div className="mt-0.5 text-[11px] text-[var(--sd-text-secondary)]">
                    {state.strict_license_forced
                      ? '已强制启用，无法在此处关闭。'
                      : state.license.strict_gate_enforced
                        ? '严格模式。Free 会拦截文件互传和剪贴板图片。'
                        : '预览模式。Free 仍可传输文件和剪贴板图片。'}
                  </div>
                </div>
                <Switch checked={state.license.strict_gate_enforced} label="严格授权门控"
                  onChange={setStrictLicense} disabled={state.strict_license_forced} />
              </div>

              <div className="flex gap-2">
                <input
                  value={licenseInput}
                  onChange={(e) => setLicenseInput(e.target.value)}
                  placeholder="粘贴 SUNDECK1... 离线激活码"
                  className="min-w-0 flex-1 rounded-[6px] border px-2.5 py-1.5 font-mono text-[11.5px] outline-none"
                  style={{
                    background: 'var(--sd-bg-canvas)',
                    borderColor: 'var(--sd-border-default)',
                  }}
                />
                <button
                  type="button"
                  disabled={!licenseInput.trim()}
                  onClick={() => {
                    importLicense(licenseInput.trim());
                    setLicenseInput('');
                  }}
                  className="rounded-[6px] px-3 py-1.5 text-[12px] font-medium text-white disabled:opacity-40"
                  style={{ background: 'var(--sd-accent)' }}
                >
                  激活
                </button>
                {state.license.status !== 'unlicensed' && (
                  <button
                    type="button"
                    onClick={clearLicense}
                    className="rounded-[6px] px-2.5 py-1.5 text-[12px]"
                    style={{ color: 'var(--sd-danger)' }}
                  >
                    清除
                  </button>
                )}
              </div>

              {state.active_device_id && state.legacy_license_available && (
                <button type="button" onClick={bindLegacyLicense}
                  className="rounded-[6px] border border-[var(--sd-border-default)] px-2.5 py-1.5 text-[12px]">
                  将旧离线授权绑定到当前 Mac
                </button>
              )}

              {state.license_feedback && (
                <div
                  className="text-[11.5px]"
                  style={{
                    color: state.license_feedback.ok ? 'var(--sd-success)' : 'var(--sd-danger)',
                  }}
                >
                  {state.license_feedback.message}
                </div>
              )}
            </div>
          </section>

          {/* 高级与诊断（默认折叠） */}
          <section className="sd-surface rounded-[10px]">
            <button
              type="button"
              onClick={() => setShowAdvanced((v) => !v)}
              className="flex w-full items-center justify-between px-3.5 py-3 text-left"
            >
              <span className="inline-flex items-center gap-2 text-[13px] font-medium">
                <Wrench size={14} style={{ color: 'var(--sd-text-secondary)' }} />
                高级与诊断
              </span>
              {showAdvanced ? (
                <ChevronDown size={15} style={{ color: 'var(--sd-text-secondary)' }} />
              ) : (
                <ChevronRight size={15} style={{ color: 'var(--sd-text-secondary)' }} />
              )}
            </button>

            {showAdvanced && (
              <div
                className="space-y-3 px-3.5 pb-3.5 pt-2 text-[12px]"
                style={{ borderTop: '1px solid var(--sd-border-subtle)' }}
              >
                <div className="flex items-center justify-between gap-2">
                  <div className="min-w-0">
                    <div className="font-medium">远程画面组件路径 (Moonlight)</div>
                    <div
                      className="truncate font-mono text-[11px]"
                      style={{ color: 'var(--sd-text-secondary)' }}
                    >
                      {state.moonlight_path || '未检测到'}
                    </div>
                  </div>
                  <div className="flex shrink-0 gap-1.5">
                    <button
                      type="button"
                      onClick={chooseMoonlightPath}
                      className="rounded-[6px] px-2 py-1 text-[11.5px]"
                      style={{ background: 'var(--sd-bg-subtle)' }}
                    >
                      选择路径
                    </button>
                    {state.setup_status.moonlight_backup_exists && (
                      <button
                        type="button"
                        onClick={restoreMoonlightBackup}
                        className="rounded-[6px] px-2 py-1 text-[11.5px]"
                        style={{ background: 'var(--sd-bg-subtle)' }}
                      >
                        还原原配置
                      </button>
                    )}
                  </div>
                </div>

                <div className="flex items-center justify-between">
                  <div>
                    <div className="font-medium">画面防撕裂缓冲 (V-Sync)</div>
                    <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      默认关闭以降低鼠标延迟
                    </div>
                  </div>
                  <Switch
                    checked={state.vsync_override}
                    onChange={(v) =>
                      setAdvancedStreamOptions({
                        vsync_override: v,
                        frame_pacing_override: state.frame_pacing_override,
                        refresh_policy: state.refresh_policy,
                      })
                    }
                    label="开启 V-Sync"
                  />
                </div>

                <div className="flex items-center justify-between">
                  <div>
                    <div className="font-medium">帧平滑缓冲 (Frame Pacing)</div>
                    <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      默认关闭以获得最低输入延迟
                    </div>
                  </div>
                  <Switch
                    checked={state.frame_pacing_override}
                    onChange={(v) =>
                      setAdvancedStreamOptions({
                        vsync_override: state.vsync_override,
                        frame_pacing_override: v,
                        refresh_policy: state.refresh_policy,
                      })
                    }
                    label="开启 Frame Pacing"
                  />
                </div>

                <div
                  className="space-y-1 rounded-[8px] p-2.5 font-mono text-[11px]"
                  style={{
                    background: 'var(--sd-bg-subtle)',
                    color: 'var(--sd-text-secondary)',
                  }}
                >
                  <div>
                    主机：{state.paired ? `${state.host}:${state.port}` : '未配对'}
                  </div>
                  <div>证书指纹：{fingerprint}</div>
                  <div>显卡：{state.gpu_capability.adapter_name || '默认'}</div>
                  <div>延迟自检：远程画面中按 Ctrl+Alt+Shift+S 查看硬解与解码耗时</div>
                </div>
              </div>
            )}
          </section>
        </div>
      </main>
    );
  }

  return (
    <main
      className="flex min-h-full flex-col"
      style={{ background: 'var(--sd-bg-canvas)', color: 'var(--sd-text-primary)' }}
    >
      {/* 极简顶栏 */}
      <header
        className="flex h-[52px] shrink-0 items-center justify-between px-5"
        style={{ borderBottom: '1px solid var(--sd-border-subtle)' }}
      >
        <div className="flex items-center gap-2">
          <div
            className="flex size-7 items-center justify-center rounded-[7px] text-white"
            style={{ background: 'var(--sd-accent)' }}
          >
            <Monitor size={15} strokeWidth={2} />
          </div>
          <span className="text-[14px] font-semibold tracking-tight">SunDeck</span>
        </div>

        <div className="flex items-center gap-2.5">
          <div className="inline-flex items-center gap-1.5 text-[12px]">
            <span className="size-[7px] rounded-full" style={{ background: statusDotColor }} />
            <span style={{ color: 'var(--sd-text-secondary)' }}>{statusText}</span>
          </div>
          <button
            type="button"
            title="设置"
            aria-label="打开设置"
            onClick={() => setView('settings')}
            className="flex size-8 items-center justify-center rounded-[7px] transition-colors hover:bg-[var(--sd-bg-hover)]"
            style={{ color: 'var(--sd-text-secondary)' }}
          >
            <Settings size={16} strokeWidth={1.75} />
          </button>
        </div>
      </header>

      {/* 主体内容区 */}
      <div className="mx-auto flex w-full max-w-[540px] flex-1 flex-col px-5">
        {state.last_error && (
          <div
            className="mt-4 rounded-[8px] px-3 py-2 text-[12px]"
            style={{
              background:
                state.last_error_code === 'LICENSE_PRO_REQUIRED'
                  ? 'var(--sd-warning-subtle)'
                  : 'var(--sd-danger-subtle)',
              color:
                state.last_error_code === 'LICENSE_PRO_REQUIRED'
                  ? 'var(--sd-warning)'
                  : 'var(--sd-danger)',
            }}
          >
            {state.last_error}
          </div>
        )}

        {/* Hero 主控区 */}
        <section className="flex flex-col items-center py-8 text-center">
          <div
            className="mb-3 flex size-14 items-center justify-center rounded-[14px]"
            style={{
              background: 'var(--sd-bg-surface)',
              border: '1px solid var(--sd-border-subtle)',
              color: state.paired ? 'var(--sd-text-primary)' : 'var(--sd-text-tertiary)',
            }}
          >
            <Laptop size={26} strokeWidth={1.6} />
          </div>

          {state.paired ? (
            <>
              <h1 className="text-[18px] font-semibold tracking-tight">
                {state.server_name || '我的 Mac'}
              </h1>
              <p
                className="tabular-nums mt-1 text-[12.5px]"
                style={{ color: 'var(--sd-text-secondary)' }}
              >
                {connected
                  ? `${state.connection_route === 'lan' ? '局域网直连' : '远程加速'}${
                      state.rtt_ms !== null ? ` · 延迟 ${state.rtt_ms} ms` : ''
                    }`
                  : '等待 Mac 上线'}
              </p>

              <div className="mt-5 flex items-center gap-2">
                {state.moonlight_streaming && !state.moonlight_focused ? (
                  <button
                    type="button"
                    onClick={returnToRemote}
                    className="inline-flex h-10 min-w-[200px] items-center justify-center gap-2 rounded-[8px] px-5 text-[13.5px] font-medium text-white transition-colors"
                    style={{ background: 'var(--sd-accent)' }}
                  >
                    <Monitor size={15} strokeWidth={1.85} />
                    返回远程桌面
                  </button>
                ) : (
                  <button
                    type="button"
                    disabled={state.setup_status.stream_launching}
                    onClick={launchRemoteStream}
                    className="inline-flex h-10 min-w-[200px] items-center justify-center gap-2 rounded-[8px] px-5 text-[13.5px] font-medium text-white transition-colors disabled:opacity-50"
                    style={{ background: 'var(--sd-accent)' }}
                  >
                    {state.setup_status.stream_launching ? (
                      <LoaderCircle size={15} className="animate-spin" />
                    ) : (
                      <Monitor size={15} strokeWidth={1.85} />
                    )}
                    {state.setup_status.stream_launching ? '正在连接…' : '连接我的 Mac'}
                  </button>
                )}
              </div>

              <div className="mt-2.5 flex items-center gap-2">
                <button
                  type="button"
                  onClick={() => setView('settings')}
                  className="text-[11.5px] transition-colors hover:underline"
                  style={{ color: 'var(--sd-text-tertiary)' }}
                >
                  {qualitySummary}
                </button>
                {state.setup_status.reconnect_pending && (
                  <button
                    type="button"
                    onClick={reconnectRemoteStream}
                    className="text-[11.5px] font-medium hover:underline"
                    style={{ color: 'var(--sd-accent)' }}
                  >
                    立即重连生效
                  </button>
                )}
              </div>
            </>
          ) : (
            <>
              <h1 className="text-[17px] font-semibold tracking-tight">连接你的 Mac</h1>
              <p className="mt-1 text-[12.5px]" style={{ color: 'var(--sd-text-secondary)' }}>
                完成一次配对后，即可一键进入高清无边框远程桌面
              </p>
              <div className="mt-5 flex items-center gap-2.5">
                <button
                  type="button"
                  onClick={reopenOnboarding}
                  className="inline-flex h-10 items-center justify-center gap-2 rounded-[8px] px-5 text-[13px] font-medium text-white"
                  style={{ background: 'var(--sd-accent)' }}
                >
                  开始连接我的 Mac
                </button>
                <button
                  type="button"
                  onClick={() => setShowManualPair((v) => !v)}
                  className="inline-flex h-10 items-center gap-1.5 rounded-[8px] px-3.5 text-[12.5px] font-medium"
                  style={{
                    background: 'var(--sd-bg-subtle)',
                    color: 'var(--sd-text-primary)',
                  }}
                >
                  <Link2 size={14} />
                  配对口令
                </button>
              </div>

              {showManualPair && (
                <div className="sd-surface mt-4 w-full rounded-[10px] p-3.5 text-left">
                  <div
                    className="mb-3 inline-flex w-full rounded-[7px] p-0.5 text-[12px]"
                    style={{ background: 'var(--sd-bg-subtle)' }}
                  >
                    <button
                      type="button"
                      onClick={() => setPairMode('uri')}
                      className="flex-1 rounded-[5px] py-1 font-medium"
                      style={{
                        background: pairMode === 'uri' ? 'var(--sd-bg-surface)' : 'transparent',
                      }}
                    >
                      粘贴一键配对口令
                    </button>
                    <button
                      type="button"
                      onClick={() => setPairMode('manual')}
                      className="flex-1 rounded-[5px] py-1 font-medium"
                      style={{
                        background: pairMode === 'manual' ? 'var(--sd-bg-surface)' : 'transparent',
                      }}
                    >
                      手动地址 + 6 位码
                    </button>
                  </div>
                  {pairMode === 'uri' ? (
                    <div className="space-y-2.5">
                      <input
                        value={uri}
                        onChange={(e) => setUri(e.target.value)}
                        placeholder="粘贴从 Mac 复制的配对口令"
                        className="w-full rounded-[6px] border px-2.5 py-2 font-mono text-[11.5px] outline-none"
                        style={{
                          background: 'var(--sd-bg-canvas)',
                          borderColor: 'var(--sd-border-default)',
                        }}
                      />
                      <button
                        type="button"
                        disabled={!uri.trim() || pairing}
                        onClick={() => {
                          pairWithUri(uri.trim());
                          setUri('');
                        }}
                        className="rounded-[6px] px-3.5 py-1.5 text-[12px] font-medium text-white disabled:opacity-40"
                        style={{ background: 'var(--sd-accent)' }}
                      >
                        {pairing ? '配对中…' : '立即配对'}
                      </button>
                    </div>
                  ) : (
                    <div className="space-y-2.5">
                      <div className="grid grid-cols-3 gap-2">
                        <input
                          value={hostName}
                          onChange={(e) => setHostName(e.target.value)}
                          placeholder="Mac 地址"
                          className="col-span-2 rounded-[6px] border px-2.5 py-1.5 text-[12px] outline-none"
                          style={{
                            background: 'var(--sd-bg-canvas)',
                            borderColor: 'var(--sd-border-default)',
                          }}
                        />
                        <input
                          type="number"
                          value={port}
                          onChange={(e) => setPort(Number(e.target.value) || 48100)}
                          className="rounded-[6px] border px-2.5 py-1.5 font-mono text-[12px] outline-none"
                          style={{
                            background: 'var(--sd-bg-canvas)',
                            borderColor: 'var(--sd-border-default)',
                          }}
                        />
                      </div>
                      <div className="flex gap-2">
                        <input
                          value={pin}
                          maxLength={6}
                          onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))}
                          placeholder="6 位配对码"
                          className="tabular-nums flex-1 rounded-[6px] border px-2.5 py-1.5 font-mono text-[13px] tracking-widest outline-none"
                          style={{
                            background: 'var(--sd-bg-canvas)',
                            borderColor: 'var(--sd-border-default)',
                          }}
                        />
                        <button
                          type="button"
                          disabled={!hostName.trim() || pin.length !== 6 || pairing}
                          onClick={() => {
                            pairManual(hostName.trim(), port, pin);
                            setPin('');
                          }}
                          className="rounded-[6px] px-3.5 py-1.5 text-[12px] font-medium text-white disabled:opacity-40"
                          style={{ background: 'var(--sd-accent)' }}
                        >
                          配对
                        </button>
                      </div>
                    </div>
                  )}
                </div>
              )}
            </>
          )}
        </section>

        {/* 文件互传区 */}
        <section
          className="flex-1 py-4"
          style={{ borderTop: '1px solid var(--sd-border-subtle)' }}
          onDrop={(event) => {
            if (!uploadBlockedByStrictGate || !containsDraggedFiles(event.dataTransfer)) return;
            event.preventDefault();
            setFolderDropWarning(false);
            setProDropBlocked(true);
          }}
        >
          <div className="mb-2.5 flex items-center justify-between">
            <span className="text-[12.5px] font-semibold">文件互传</span>
            <button
              type="button"
              onClick={openInboxFolder}
              className="text-[12px] font-medium hover:underline"
              style={{ color: 'var(--sd-accent)' }}
            >
              打开接收文件夹
            </button>
          </div>

          {uploadBlockedByStrictGate ? (
            <div
              className="flex items-center justify-between rounded-[10px] px-3.5 py-3 text-[12px]"
              style={{
                background: 'var(--sd-warning-subtle)',
                color: 'var(--sd-warning)',
              }}
            >
              <span className="inline-flex items-center gap-1.5">
                <Lock size={13} />
                文件互传需要 SunDeck Pro
              </span>
              <button
                type="button"
                onClick={() => setView('license')}
                className="font-medium underline"
                style={{ color: 'var(--sd-accent)' }}
              >
                去激活
              </button>
            </div>
          ) : (
            <div
              onDragOver={(e) => {
                e.preventDefault();
                setDropActive(true);
              }}
              onDragLeave={() => setDropActive(false)}
              onDrop={(e) => {
                e.preventDefault();
                setDropActive(false);
                if (!connected) return;
                if (hasDroppedDirectory(e.dataTransfer)) {
                  setFolderDropWarning(true);
                  return;
                }
                setFolderDropWarning(false);
                const files = Array.from(e.dataTransfer.files);
                if (files.length > 0) sendDroppedFiles(files);
              }}
              className="flex items-center justify-between rounded-[10px] border border-dashed px-4 py-3.5 transition-colors"
              style={{
                borderColor: dropActive ? 'var(--sd-accent)' : 'var(--sd-border-default)',
                background: dropActive ? 'var(--sd-accent-subtle)' : 'var(--sd-bg-surface)',
              }}
            >
              <div className="flex items-center gap-2 text-[12.5px]">
                <FileUp size={15} style={{ color: 'var(--sd-text-secondary)' }} />
                <span style={{ color: 'var(--sd-text-secondary)' }}>
                  {connected ? '拖入文件发送到 Mac' : '连接 Mac 后即可互传文件'}
                </span>
              </div>
              <button
                type="button"
                disabled={!connected}
                onClick={chooseFiles}
                className="rounded-[6px] px-2.5 py-1 text-[12px] font-medium transition-colors disabled:opacity-40"
                style={{
                  background: 'var(--sd-bg-subtle)',
                  color: 'var(--sd-text-primary)',
                }}
              >
                选择并发送
              </button>
            </div>
          )}

          {uploadBlockedByStrictGate && proDropBlocked && (
            <p role="status" className="mt-1.5 text-[12px] text-[var(--sd-warning)]">
              文件未发送。请激活 SunDeck Pro 后再试。
            </p>
          )}

          {!uploadBlockedByStrictGate && folderDropWarning && (
            <div className="mt-1.5 text-[11px]" style={{ color: 'var(--sd-warning)' }}>
              暂不支持直接发送文件夹，请压缩或选择单个文件。
            </div>
          )}

          {mergedTransfers.length > 0 && (
            <ul className="mt-3 divide-y divide-[var(--sd-border-subtle)]">
              {mergedTransfers.map((item) => (
                <li key={item.id} className="flex items-center justify-between gap-2 py-2 text-[12px]">
                  <div className="flex min-w-0 items-center gap-2">
                    {item.direction === 'in' ? (
                      <ArrowDown size={13} style={{ color: 'var(--sd-accent)' }} />
                    ) : (
                      <ArrowUp size={13} style={{ color: 'var(--sd-text-secondary)' }} />
                    )}
                    <span className="truncate font-medium">{item.name}</span>
                    <span
                      className="tabular-nums shrink-0 text-[11px]"
                      style={{ color: 'var(--sd-text-tertiary)' }}
                    >
                      {formatBytes(item.sizeBytes)}
                    </span>
                  </div>
                  <div className="flex shrink-0 items-center gap-2">
                    {item.progress !== null ? (
                      <>
                        <span
                          className="tabular-nums text-[11px]"
                          style={{ color: 'var(--sd-accent)' }}
                        >
                          {item.progress}%
                        </span>
                        {item.direction === 'in' && (
                          <button
                            type="button"
                            onClick={() => cancelDownload(item.id.replace(/^in-/, ''))}
                            className="rounded p-0.5 hover:bg-[var(--sd-bg-hover)]"
                          >
                            <X size={12} />
                          </button>
                        )}
                      </>
                    ) : item.direction === 'in' && item.savedPath && item.state === 'complete' ? (
                      <button
                        type="button"
                        onClick={() => openReceivedFile(item.savedPath!)}
                        className="text-[11.5px] font-medium hover:underline"
                        style={{ color: 'var(--sd-accent)' }}
                      >
                        定位
                      </button>
                    ) : item.error ? (
                      <span className="text-[11px]" style={{ color: 'var(--sd-danger)' }}>
                        失败
                      </span>
                    ) : (
                      <span className="text-[11px]" style={{ color: 'var(--sd-text-tertiary)' }}>
                        已完成
                      </span>
                    )}
                  </div>
                </li>
              ))}
            </ul>
          )}
        </section>
      </div>

      {/* 极简状态底栏 */}
      <footer
        className="flex h-[44px] shrink-0 items-center justify-between px-5"
        style={{ borderTop: '1px solid var(--sd-border-subtle)' }}
      >
        <div className="flex items-center gap-2 text-[12px]">
          <Clipboard size={13} style={{ color: 'var(--sd-text-secondary)' }} />
          <span style={{ color: 'var(--sd-text-secondary)' }}>双向剪贴板</span>
          <Switch
            checked={!state.clipboard_paused}
            onChange={(enabled) => setClipboardPaused(!enabled)}
            label="双向剪贴板同步"
          />
        </div>

        <button
          type="button"
          onClick={() => setView('license')}
          className="text-[12px] transition-colors hover:underline"
          style={{ color: isPro ? 'var(--sd-success)' : 'var(--sd-text-tertiary)' }}
        >
          {licenseShortLabel}{!isPro && (state.license.strict_gate_enforced ? ' · 严格模式' : ' · 预览模式')}
        </button>
      </footer>
    </main>
  );
}
