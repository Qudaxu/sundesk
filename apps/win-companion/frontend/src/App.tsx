import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowLeft,
  BadgeCheck,
  ChevronDown,
  ChevronRight,
  Wrench,
} from 'lucide-react';
import {
  migrateLegacyLicense,
  browserPreviewState,
  chooseMoonlightPath,
  activateHost,
  isInsideWebView,
  onState,
  refreshStatus,
  requestState,
  restoreMoonlightBackup,
  setAdvancedStreamOptions,
  setDockEnabled,
  setNativeTheme,
  setQualityPreset,
  type SundeckState,
} from './bridge';
import { activationReviewId, hostEntitlementLabel } from './hostLicense';
import { OnboardingWizard } from './onboarding/OnboardingWizard';
import { PairedDevices } from './PairedDevices';
import { Dashboard } from './Dashboard';
import { formatMacDisplayName, useLanguage, type LanguagePreference } from './i18n';

type ThemePreference = 'system' | 'light' | 'dark';
type ActiveView = 'home' | 'settings' | 'license';

const THEME_STORAGE_KEY = 'sundeck_theme_preference';

const emptyState: SundeckState = {
  ...browserPreviewState,
  paired: false,
  paired_devices: [],
  active_device_id: "",
  file_transfers_ready: false,
  file_transfer_task_count: 0,
  shared_folder_name: null,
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
  const { lang, preference: langPreference, setPreference: setLangPreference, t } = useLanguage();
  const inWebView = useMemo(isInsideWebView, []);
  const [state, setState] = useState<SundeckState>(inWebView ? emptyState : browserPreviewState);
  const [view, setView] = useState<ActiveView>('home');
  const licenseHeading = useRef<HTMLHeadingElement>(null);
  const lastLicenseRequest = useRef(0);
  const lastDashboardRequest = useRef(0);
  const [theme, setTheme] = useState<ThemePreference>(() => loadThemePreference());
  const [licenseInput, setLicenseInput] = useState('');
  const [reviewedTarget, setReviewedTarget] = useState<string | null>(null);
  useEffect(() => {
    setLicenseInput('');
    setReviewedTarget(null);
  }, [state.device_generation, state.active_device_id, state.license.connection_generation]);
  const [showAdvanced, setShowAdvanced] = useState(false);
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
    if (state.open_dashboard_request && state.open_dashboard_request !== lastDashboardRequest.current) {
      lastDashboardRequest.current = state.open_dashboard_request;
      setView('home');
    }
  }, [state.open_dashboard_request]);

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

  const fingerprint = state.cert_sha256
    ? `${state.cert_sha256.slice(0, 12)}…${state.cert_sha256.slice(-8)}`
    : '—';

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
              {t(
                'Browser preview mode: open SunDeck from the Windows system tray to control the live service.',
                '浏览器预览模式：请从 Windows 系统托盘打开 SunDeck 以控制真实服务。',
              )}
            </div>
          </div>
        )}
        <OnboardingWizard state={state} />
      </main>
    );
  }

  const macDisplayName = formatMacDisplayName(state.server_name, lang);
  const isPro = state.sync_state === 'connected' && state.license.tier === 'pro';
  const licenseShortLabel = hostEntitlementLabel(state, t);
  const activationIdentity = activationReviewId(state);
  const activationTarget = `${macDisplayName} · ${state.active_device_id.slice(-8)}`;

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
            <span>{t('Back', '返回')}</span>
          </button>
          <span className="text-[14px] font-semibold">{t('Settings', '设置')}</span>
          <div className="w-12" />
        </header>

        <div className="mx-auto flex w-full max-w-[540px] flex-1 flex-col gap-5 px-5 py-5">
          {/* Connection & Stream Quality */}
          <section className="space-y-2">
            <h2 className="px-1 text-[12px] font-medium" style={{ color: 'var(--sd-text-secondary)' }}>
              {t('Connection & Quality', '连接与画质')}
            </h2>
            <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
              <div className="p-3.5">
                <div className="mb-2.5 flex items-center justify-between">
                  <span className="text-[13px] font-medium">{t('Quality Preset', '画质场景')}</span>
                  {state.setup_status.reconnect_pending && (
                    <span role="status" className="text-xs text-[var(--sd-text-secondary)]">
                      {t('Applies on next connection', '下次连接时生效')}
                    </span>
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
                    <div className="text-[12.5px] font-medium">{t('Work & Code', '办公 / 写代码')}</div>
                    <div className="mt-0.5 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      {state.setup_status.yuv444_degraded_to_420
                        ? t('High-bitrate HD low-latency mode', '高码率高清低延迟模式')
                        : t('4:4:4 crisp text, low-latency tuned', '文字超清晰，低延迟优化')}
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
                    <div className="text-[12.5px] font-medium">{t('Media & Low Bandwidth', '影音 / 省流量')}</div>
                    <div className="mt-0.5 text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      {t('Lower bandwidth, smoother on remote networks', '更省带宽，弱网更流畅')}
                    </div>
                  </button>
                </div>
              </div>

              <div className="flex items-center justify-between px-3.5 py-3">
                <div>
                  <div className="text-[13px] font-medium">{t('Refresh Rate Policy', '刷新率策略')}</div>
                  <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                    {t(`Current monitor: ${state.monitor_refresh_hz}Hz`, `当前本机显示器 ${state.monitor_refresh_hz}Hz`)}
                  </div>
                </div>
                <div
                  className="inline-flex rounded-[7px] p-0.5"
                  style={{ background: 'var(--sd-bg-subtle)' }}
                >
                  {(
                    [
                      ['auto_high', t('Auto High Hz', '自动高刷')],
                      ['lock_60', t('Lock 60Hz', '锁定 60Hz')],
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

          {/* Appearance, Language & Floating Dock */}
          <section className="space-y-2">
            <h2 className="px-1 text-[12px] font-medium" style={{ color: 'var(--sd-text-secondary)' }}>
              {t('Language, Appearance & Dock', '语言、外观与悬浮控制坞')}
            </h2>
            <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
              <div className="flex items-center justify-between px-3.5 py-3">
                <span className="text-[13px] font-medium">{t('Language', '界面语言')}</span>
                <div
                  className="inline-flex rounded-[7px] p-0.5"
                  style={{ background: 'var(--sd-bg-subtle)' }}
                >
                  {(
                    [
                      ['system', t('System', '跟随系统')],
                      ['en', 'English'],
                      ['zh', '中文'],
                    ] as const
                  ).map(([val, label]) => (
                    <button
                      key={val}
                      type="button"
                      onClick={() => setLangPreference(val as LanguagePreference)}
                      className="rounded-[5px] px-2.5 py-1 text-[11.5px] font-medium transition-colors"
                      style={{
                        background: langPreference === val ? 'var(--sd-bg-surface)' : 'transparent',
                        color:
                          langPreference === val ? 'var(--sd-text-primary)' : 'var(--sd-text-secondary)',
                      }}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </div>
              <div className="flex items-center justify-between px-3.5 py-3">
                <span className="text-[13px] font-medium">{t('Appearance', '外观模式')}</span>
                <div
                  className="inline-flex rounded-[7px] p-0.5"
                  style={{ background: 'var(--sd-bg-subtle)' }}
                >
                  {(
                    [
                      ['system', t('System', '跟随系统')],
                      ['light', t('Light', '浅色')],
                      ['dark', t('Dark', '深色')],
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
                  <div className="text-[13px] font-medium">{t('Right-Edge Floating Control Dock', '右上角隐身式悬浮控制坞')}</div>
                  <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                    {t('Hover the right edge during fullscreen streams for quick display, keymap & file controls', '全屏远程 Mac 时在右侧边缘悬停呼出快捷控制栏')}
                  </div>
                </div>
                <Switch
                  checked={state.dock_enabled}
                  onChange={setDockEnabled}
                  label={t('Enable floating control dock', '启用右上角悬浮控制坞')}
                />
              </div>
            </div>
          </section>


          {/* License */}
          <section className="space-y-2">
            <h2
              ref={licenseHeading}
              tabIndex={-1}
              className="scroll-mt-[64px] px-1 text-[12px] font-medium"
              style={{ color: 'var(--sd-text-secondary)' }}
            >
              {t('License', '授权')}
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
                      {state.paired ? activationTarget : t('Select a paired Mac', '请选择已配对的 Mac')}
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
                    {t('Sync Status', '同步状态')}
                  </button>
                )}
              </div>

              <div className="flex gap-2">
                <input
                  type="password"
                  autoComplete="off"
                  aria-label={t('Mac activation code', 'Mac 激活码')}
                  maxLength={8192}
                  value={licenseInput}
                  onChange={(e) => { setLicenseInput(e.target.value); setReviewedTarget(null); }}
                  placeholder={t('Paste SUNDECK1... offline license key', '粘贴 SUNDECK1... 离线激活码')}
                  className="min-w-0 flex-1 rounded-[6px] border px-2.5 py-1.5 font-mono text-[11.5px] outline-none"
                  style={{
                    background: 'var(--sd-bg-canvas)',
                    borderColor: 'var(--sd-border-default)',
                  }}
                />
                <button
                  type="button"
                  disabled={!activationIdentity || !licenseInput.trim() || state.license.activating}
                  onClick={() => {
                    if (reviewedTarget !== activationIdentity) {
                      setReviewedTarget(activationIdentity);
                      return;
                    }
                    setReviewedTarget(null);
                    activateHost(licenseInput.trim(), state.active_device_id, state.device_generation,
                      state.license.connection_generation);
                    setLicenseInput('');
                  }}
                  className="rounded-[6px] px-3 py-1.5 text-[12px] font-medium text-white disabled:opacity-40"
                  style={{ background: 'var(--sd-accent)' }}
                >
                  {activationIdentity && reviewedTarget === activationIdentity
                    ? t(`Confirm ${activationTarget}`, `确认激活 ${activationTarget}`)
                    : t('Review activation', '核对激活目标')}
                </button>

              </div>

              {state.legacy_licenses.map((record) => {
                const review = activationReviewId(state, record);
                const reviewed = review !== null && review === reviewedTarget;
                const recordLabel = record.slot === 'device'
                  ? t('Saved code for this Mac', '此 Mac 的旧激活码')
                  : t('Saved Windows code', '旧版 Windows 激活码');
                return (
                  <div key={record.slot} className="space-y-2">
                    <button type="button" disabled={!review || state.license.activating}
                      onClick={() => {
                        if (!reviewed) {
                          setLicenseInput('');
                          setReviewedTarget(review);
                          return;
                        }
                        setReviewedTarget(null);
                        migrateLegacyLicense(record, state.active_device_id, state.device_generation,
                          state.license.connection_generation);
                      }}
                      className="rounded-[6px] border border-[var(--sd-border-default)] px-2.5 py-1.5 text-[12px] disabled:opacity-40">
                      {reviewed
                        ? t(`Move saved code to ${activationTarget}`, `将旧激活码迁移到 ${activationTarget}`)
                        : t(`Review migration · ${recordLabel}`, `核对迁移目标 · ${recordLabel}`)}
                    </button>
                    {reviewed && (
                      <p className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                        {t('Windows removes this saved copy after the Mac confirms activation.',
                          'Mac 确认激活后，Windows 会移除此旧副本。')}
                      </p>
                    )}
                  </div>
                );
              })}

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

          {/* Advanced & Diagnostics (collapsed by default) */}
          <section className="sd-surface rounded-[10px]">
            <button
              type="button"
              onClick={() => setShowAdvanced((v) => !v)}
              className="flex w-full items-center justify-between px-3.5 py-3 text-left"
            >
              <span className="inline-flex items-center gap-2 text-[13px] font-medium">
                <Wrench size={14} style={{ color: 'var(--sd-text-secondary)' }} />
                {t('Advanced & Diagnostics', '高级与诊断')}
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
                    <div className="font-medium">{t('Moonlight Client Path', '远程画面组件路径 (Moonlight)')}</div>
                    <div
                      className="truncate font-mono text-[11px]"
                      style={{ color: 'var(--sd-text-secondary)' }}
                    >
                      {state.moonlight_path || t('Not detected', '未检测到')}
                    </div>
                  </div>
                  <div className="flex shrink-0 gap-1.5">
                    <button
                      type="button"
                      onClick={chooseMoonlightPath}
                      className="rounded-[6px] px-2 py-1 text-[11.5px]"
                      style={{ background: 'var(--sd-bg-subtle)' }}
                    >
                      {t('Browse', '选择路径')}
                    </button>
                    {state.setup_status.moonlight_backup_exists && (
                      <button
                        type="button"
                        onClick={restoreMoonlightBackup}
                        className="rounded-[6px] px-2 py-1 text-[11.5px]"
                        style={{ background: 'var(--sd-bg-subtle)' }}
                      >
                        {t('Restore Backup', '还原原配置')}
                      </button>
                    )}
                  </div>
                </div>

                <div className="flex items-center justify-between">
                  <div>
                    <div className="font-medium">{t('V-Sync', '画面防撕裂缓冲 (V-Sync)')}</div>
                    <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      {t('Off by default for lower mouse latency', '默认关闭以降低鼠标延迟')}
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
                    label={t('Enable V-Sync', '开启 V-Sync')}
                  />
                </div>

                <div className="flex items-center justify-between">
                  <div>
                    <div className="font-medium">{t('Frame Pacing', '帧平滑缓冲 (Frame Pacing)')}</div>
                    <div className="text-[11px]" style={{ color: 'var(--sd-text-secondary)' }}>
                      {t('Off by default for lowest input latency', '默认关闭以获得最低输入延迟')}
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
                    label={t('Enable Frame Pacing', '开启 Frame Pacing')}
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
                    {t('Host:', '主机：')}{state.paired ? `${state.host}:${state.port}` : t('Not paired', '未配对')}
                  </div>
                  <div>{t('Cert Fingerprint:', '证书指纹：')}{fingerprint}</div>
                  <div>{t('GPU:', '显卡：')}{state.gpu_capability.adapter_name || t('Default', '默认')}</div>
                  <div>{t('Latency Overlay: Press Ctrl+Alt+Shift+S during a stream to inspect decode stats', '延迟自检：远程画面中按 Ctrl+Alt+Shift+S 查看硬解与解码耗时')}</div>
                </div>
              </div>
            )}
          </section>
        </div>
      </main>
    );
  }

  return <Dashboard state={state} openSettings={() => setView('settings')} openLicense={() => setView('license')} />;
}
