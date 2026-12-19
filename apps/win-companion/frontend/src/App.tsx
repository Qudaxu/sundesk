import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  AlertTriangle,
  ArrowLeft,
  BadgeCheck,
  ChevronDown,
  ChevronRight,
  Wrench,
} from 'lucide-react';
import {
  activateHost,
  browserPreviewState,
  chooseMoonlightPath,
  isInsideWebView,
  migrateLegacyLicense,
  onState,
  refreshStatus,
  requestState,
  reopenOnboarding,
  restoreMoonlightBackup,
  setAdvancedStreamOptions,
  setDockEnabled,
  setNativeTheme,
  setQualityPreset,
  type SundeckState,
} from './bridge';
import {
  ToneBadge,
  ToneButton,
  ToneInput,
  ToneSegmented,
  ToneSwitch,
} from './components/tone/TonePrimitives';
import { Dashboard } from './Dashboard';
import { activationReviewId, hostEntitlementLabel } from './hostLicense';
import { formatMacDisplayName, useLanguage, type LanguagePreference } from './i18n';
import { OnboardingWizard } from './onboarding/OnboardingWizard';
import { PairedDevices } from './PairedDevices';
import { applyThemePreference, loadThemePreference, subscribeSystemTheme, type ThemePreference } from './theme';

type ActiveView = 'home' | 'settings' | 'license';

const emptyState: SundeckState = {
  ...browserPreviewState,
  paired: false,
  paired_devices: [],
  active_device_id: '',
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
  remote_state: null,
  remote_control_feedback: null,
};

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
  const [showAdvanced, setShowAdvanced] = useState(false);

  useEffect(() => {
    setLicenseInput('');
    setReviewedTarget(null);
  }, [state.device_generation, state.active_device_id, state.license.connection_generation]);

  useEffect(() => {
    applyThemePreference(theme);
    setNativeTheme(theme);
    return subscribeSystemTheme(theme);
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
      <main className="min-h-full bg-[var(--tone-bg)] text-[var(--tone-ink)]">
        {!inWebView && (
          <div className="mx-auto max-w-[780px] px-5 pt-4">
            <div className="flex items-center gap-2 rounded-[var(--tone-radius-md)] border border-[var(--tone-warning-border)] bg-[var(--tone-warning-soft)] px-3.5 py-2.5 text-[13px] text-[var(--tone-warning-ink)]">
              <AlertTriangle size={15} className="shrink-0" aria-hidden="true" />
              <span>
                {t(
                  'Browser preview mode: open SunDeck from the Windows system tray to control the live service.',
                  '浏览器预览模式：请从 Windows 系统托盘打开 SunDeck 以控制真实服务。',
                )}
              </span>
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
      <main className="flex min-h-full flex-col bg-[var(--tone-bg)] text-[var(--tone-ink)]">
        <header className="sd-titlebar tone-vt-persist-header sticky top-0 z-[var(--tone-z-sticky)]">
          <ToneButton variant="ghost" size="sm" onClick={() => setView('home')}>
            <ArrowLeft size={15} strokeWidth={1.75} aria-hidden="true" />
            <span>{t('Back', '返回')}</span>
          </ToneButton>
          <span className="text-[14px] font-semibold text-[var(--tone-ink)]">{t('Settings', '设置')}</span>
          <div className="w-14" aria-hidden="true" />
        </header>

        <div className="mx-auto flex w-full max-w-[540px] flex-1 flex-col gap-5 px-6 py-6">
          {/* Connection & Stream Quality */}
          <section className="flex flex-col gap-2">
            <h2 className="px-1 text-[13px] font-medium text-[var(--tone-ink-secondary)]">
              {t('Connection & Quality', '连接与画质')}
            </h2>
            <div className="sd-surface divide-y divide-[var(--tone-border)]">
              <div className="p-4">
                <div className="mb-3 flex items-center justify-between gap-2">
                  <span className="text-[13px] font-medium text-[var(--tone-ink)]">
                    {t('Quality Preset', '画质场景')}
                  </span>
                  {state.setup_status.reconnect_pending && (
                    <ToneBadge tone="neutral" size="sm">
                      {t('Applies on next connection', '下次连接时生效')}
                    </ToneBadge>
                  )}
                </div>
                <div className="grid grid-cols-2 gap-2.5">
                  <button
                    type="button"
                    aria-pressed={state.quality_preset === 'office'}
                    onClick={() => setQualityPreset('office')}
                    className="tone-focus sd-choice-card"
                  >
                    <div className="text-[13px] font-medium text-[var(--tone-ink)]">
                      {t('Work & Code', '办公 / 写代码')}
                    </div>
                    <div className="mt-0.5 text-[12px] text-[var(--tone-ink-secondary)]">
                      {state.setup_status.yuv444_degraded_to_420
                        ? t('High-bitrate HD low-latency mode', '高码率高清低延迟模式')
                        : t('4:4:4 crisp text, low-latency tuned', '文字超清晰，低延迟优化')}
                    </div>
                  </button>
                  <button
                    type="button"
                    aria-pressed={state.quality_preset === 'smooth'}
                    onClick={() => setQualityPreset('smooth')}
                    className="tone-focus sd-choice-card"
                  >
                    <div className="text-[13px] font-medium text-[var(--tone-ink)]">
                      {t('Media & Low Bandwidth', '影音 / 省流量')}
                    </div>
                    <div className="mt-0.5 text-[12px] text-[var(--tone-ink-secondary)]">
                      {t('Lower bandwidth, smoother on remote networks', '更省带宽，弱网更流畅')}
                    </div>
                  </button>
                </div>
              </div>

              <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3.5">
                <div>
                  <div className="text-[13px] font-medium text-[var(--tone-ink)]">
                    {t('Refresh Rate Policy', '刷新率策略')}
                  </div>
                  <div className="tone-tabular text-[12px] text-[var(--tone-ink-muted)]">
                    {t(
                      `Current monitor: ${state.monitor_refresh_hz}Hz`,
                      `当前本机显示器 ${state.monitor_refresh_hz}Hz`,
                    )}
                  </div>
                </div>
                <ToneSegmented
                  ariaLabel={t('Refresh Rate Policy', '刷新率策略')}
                  value={state.refresh_policy}
                  onChange={(val) =>
                    setAdvancedStreamOptions({
                      vsync_override: state.vsync_override,
                      frame_pacing_override: state.frame_pacing_override,
                      refresh_policy: val,
                    })
                  }
                  options={[
                    { value: 'auto_high', label: t('Auto High Hz', '自动高刷') },
                    { value: 'lock_60', label: t('Lock 60Hz', '锁定 60Hz') },
                  ]}
                />
              </div>
            </div>
          </section>

          <PairedDevices state={state} />

          {/* Appearance, Language & Floating Dock */}
          <section className="flex flex-col gap-2">
            <h2 className="px-1 text-[13px] font-medium text-[var(--tone-ink-secondary)]">
              {t('Language, Appearance & Dock', '语言、外观与悬浮控制坞')}
            </h2>
            <div className="sd-surface divide-y divide-[var(--tone-border)]">
              <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3">
                <span className="text-[13px] font-medium text-[var(--tone-ink)]">{t('Language', '界面语言')}</span>
                <ToneSegmented
                  ariaLabel={t('Language', '界面语言')}
                  value={langPreference}
                  onChange={(val) => setLangPreference(val as LanguagePreference)}
                  options={[
                    { value: 'system', label: t('System', '跟随系统') },
                    { value: 'en', label: 'English' },
                    { value: 'zh', label: '中文' },
                  ]}
                />
              </div>
              <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3">
                <span className="text-[13px] font-medium text-[var(--tone-ink)]">{t('Appearance', '外观模式')}</span>
                <ToneSegmented
                  ariaLabel={t('Appearance', '外观模式')}
                  value={theme}
                  onChange={setTheme}
                  options={[
                    { value: 'system', label: t('System', '跟随系统') },
                    { value: 'light', label: t('Light', '浅色') },
                    { value: 'dark', label: t('Dark', '深色') },
                  ]}
                />
              </div>
              <div className="flex items-center justify-between gap-3 px-4 py-3.5">
                <div className="min-w-0">
                  <div className="text-[13px] font-medium text-[var(--tone-ink)]">
                    {t('Right-Edge Floating Control Dock', '右上角隐身式悬浮控制坞')}
                  </div>
                  <div className="mt-0.5 text-[12px] text-[var(--tone-ink-secondary)]">
                    {t(
                      'Hover the right edge during fullscreen streams for quick display, keymap & file controls',
                      '全屏远程 Mac 时在右侧边缘悬停呼出快捷控制栏',
                    )}
                  </div>
                </div>
                <ToneSwitch
                  checked={state.dock_enabled}
                  onCheckedChange={setDockEnabled}
                  label={t('Enable floating control dock', '启用右上角悬浮控制坞')}
                />
              </div>
            </div>
          </section>

          {/* License */}
          <section className="flex flex-col gap-2">
            <h2
              ref={licenseHeading}
              tabIndex={-1}
              className="scroll-mt-[64px] px-1 text-[13px] font-medium text-[var(--tone-ink-secondary)]"
            >
              {t('License', '授权')}
            </h2>
            <div className="sd-surface space-y-3.5 p-4">
              <div className="flex items-center justify-between gap-3">
                <div className="flex min-w-0 items-center gap-2.5">
                  <BadgeCheck
                    size={18}
                    className={`shrink-0 ${isPro ? 'text-[var(--tone-success-ink)]' : 'text-[var(--tone-ink-muted)]'}`}
                    aria-hidden="true"
                  />
                  <div className="min-w-0">
                    <div className="text-[14px] font-semibold text-[var(--tone-ink)]">{licenseShortLabel}</div>
                    <div className="[overflow-wrap:anywhere] text-[12px] text-[var(--tone-ink-secondary)]">
                      {state.paired ? activationTarget : t('Select a paired Mac', '请选择已配对的 Mac')}
                    </div>
                  </div>
                </div>
                {state.paired && (
                  <ToneButton variant="secondary" size="sm" onClick={refreshStatus}>
                    {t('Sync Status', '同步状态')}
                  </ToneButton>
                )}
              </div>

              <div className="flex flex-wrap gap-2">
                <ToneInput
                  type="password"
                  autoComplete="off"
                  aria-label={t('Mac activation code', 'Mac 激活码')}
                  maxLength={8192}
                  value={licenseInput}
                  onChange={(e) => {
                    setLicenseInput(e.target.value);
                    setReviewedTarget(null);
                  }}
                  placeholder={t('Paste SUNDECK1... offline license key', '粘贴 SUNDECK1... 离线激活码')}
                  className="min-w-0 flex-[1_1_15rem] font-mono text-[13px]"
                />
                <ToneButton
                  variant="primary"
                  size="md"
                  disabled={!activationIdentity || !licenseInput.trim() || state.license.activating}
                  onClick={() => {
                    if (reviewedTarget !== activationIdentity) {
                      setReviewedTarget(activationIdentity);
                      return;
                    }
                    setReviewedTarget(null);
                    activateHost(
                      licenseInput.trim(),
                      state.active_device_id,
                      state.device_generation,
                      state.license.connection_generation,
                    );
                    setLicenseInput('');
                  }}
                >
                  {activationIdentity && reviewedTarget === activationIdentity
                    ? t('Confirm activation', '确认激活')
                    : t('Review activation', '核对激活目标')}
                </ToneButton>
              </div>

              {state.legacy_licenses.map((record) => {
                const review = activationReviewId(state, record);
                const reviewed = review !== null && review === reviewedTarget;
                const recordLabel =
                  record.slot === 'device'
                    ? t('Saved code for this Mac', '此 Mac 的旧激活码')
                    : t('Saved Windows code', '旧版 Windows 激活码');
                return (
                  <div key={record.slot} className="space-y-2">
                    <ToneButton
                      variant="secondary"
                      size="sm"
                      disabled={!review || state.license.activating}
                      onClick={() => {
                        if (!reviewed) {
                          setLicenseInput('');
                          setReviewedTarget(review);
                          return;
                        }
                        setReviewedTarget(null);
                        migrateLegacyLicense(
                          record,
                          state.active_device_id,
                          state.device_generation,
                          state.license.connection_generation,
                        );
                      }}
                    >
                      {reviewed
                        ? t('Confirm migration', '确认迁移')
                        : t(`Review migration · ${recordLabel}`, `核对迁移目标 · ${recordLabel}`)}
                    </ToneButton>
                    {reviewed && (
                      <p className="text-[13px] text-[var(--tone-ink-secondary)]">
                        {t(
                          'Windows removes this saved copy after the Mac confirms activation.',
                          'Mac 确认激活后，Windows 会移除此旧副本。',
                        )}
                      </p>
                    )}
                  </div>
                );
              })}

              {state.license_feedback && (
                <div
                  role="status"
                  className={`text-[13px] font-medium ${
                    state.license_feedback.ok ? 'text-[var(--tone-success-ink)]' : 'text-[var(--tone-danger-ink)]'
                  }`}
                >
                  {state.license_feedback.message}
                </div>
              )}
            </div>
          </section>

          {/* Advanced & Diagnostics (collapsed by default) */}
          <section className="sd-surface overflow-hidden">
            <button
              type="button"
              aria-expanded={showAdvanced}
              onClick={() => setShowAdvanced((v) => !v)}
              className="sd-plain-trigger sd-advanced-trigger tone-focus w-full hover:bg-[var(--tone-bg-subtle)]"
            >
              <span className="inline-flex items-center gap-2 text-[13px] font-medium text-[var(--tone-ink)]">
                <Wrench size={15} className="text-[var(--tone-ink-muted)]" aria-hidden="true" />
                {t('Advanced & Diagnostics', '高级与诊断')}
              </span>
              {showAdvanced ? (
                <ChevronDown size={15} className="text-[var(--tone-ink-muted)]" aria-hidden="true" />
              ) : (
                <ChevronRight size={15} className="text-[var(--tone-ink-muted)]" aria-hidden="true" />
              )}
            </button>

            <div
              className="grid transition-[grid-template-rows] duration-[160ms] ease-[var(--tone-ease-out)]"
              style={{ gridTemplateRows: showAdvanced ? '1fr' : '0fr' }}
            >
              <div className="overflow-hidden">
                <div className="space-y-3.5 border-t border-[var(--tone-border)] px-4 pb-4 pt-3.5 text-[13px]">
                  <ToneButton variant="secondary" size="xs" onClick={reopenOnboarding}>
                    {state.picture_checked ? t('Review setup', '重新查看连接向导') : t('Continue setup', '继续首次连接')}
                  </ToneButton>
                  <div className="flex items-center justify-between gap-3">
                    <div className="min-w-0">
                      <div className="font-medium text-[var(--tone-ink)]">
                        {t('Moonlight Client Path', '远程画面组件路径 (Moonlight)')}
                      </div>
                      <div className="truncate font-mono text-[12px] text-[var(--tone-ink-secondary)]">
                        {state.moonlight_path || t('Not detected', '未检测到')}
                      </div>
                    </div>
                    <div className="flex shrink-0 gap-1.5">
                      <ToneButton variant="secondary" size="xs" onClick={chooseMoonlightPath}>
                        {t('Browse', '选择路径')}
                      </ToneButton>
                      {state.setup_status.moonlight_backup_exists && (
                        <ToneButton variant="secondary" size="xs" onClick={restoreMoonlightBackup}>
                          {t('Restore Backup', '还原原配置')}
                        </ToneButton>
                      )}
                    </div>
                  </div>

                  <div className="flex items-center justify-between gap-3">
                    <div>
                      <div className="font-medium text-[var(--tone-ink)]">
                        {t('V-Sync', '画面防撕裂缓冲 (V-Sync)')}
                      </div>
                      <div className="text-[12px] text-[var(--tone-ink-secondary)]">
                        {t('Off by default for lower mouse latency', '默认关闭以降低鼠标延迟')}
                      </div>
                    </div>
                    <ToneSwitch
                      checked={state.vsync_override}
                      onCheckedChange={(v) =>
                        setAdvancedStreamOptions({
                          vsync_override: v,
                          frame_pacing_override: state.frame_pacing_override,
                          refresh_policy: state.refresh_policy,
                        })
                      }
                      label={t('Enable V-Sync', '开启 V-Sync')}
                    />
                  </div>

                  <div className="flex items-center justify-between gap-3">
                    <div>
                      <div className="font-medium text-[var(--tone-ink)]">
                        {t('Frame Pacing', '帧平滑缓冲 (Frame Pacing)')}
                      </div>
                      <div className="text-[12px] text-[var(--tone-ink-secondary)]">
                        {t('Off by default for lowest input latency', '默认关闭以获得最低输入延迟')}
                      </div>
                    </div>
                    <ToneSwitch
                      checked={state.frame_pacing_override}
                      onCheckedChange={(v) =>
                        setAdvancedStreamOptions({
                          vsync_override: state.vsync_override,
                          frame_pacing_override: v,
                          refresh_policy: state.refresh_policy,
                        })
                      }
                      label={t('Enable Frame Pacing', '开启 Frame Pacing')}
                    />
                  </div>

                  <div className="space-y-1 [overflow-wrap:anywhere] rounded-[var(--tone-radius-md)] bg-[var(--tone-bg-subtle)] p-3 font-mono text-[12px] text-[var(--tone-ink-secondary)]">
                    <div>
                      {t('Host:', '主机：')}
                      {state.paired ? `${state.host}:${state.port}` : t('Not paired', '未配对')}
                    </div>
                    <div>
                      {t('Cert Fingerprint:', '证书指纹：')}
                      {fingerprint}
                    </div>
                    <div>
                      {t('GPU:', '显卡：')}
                      {state.gpu_capability.adapter_name || t('Default', '默认')}
                    </div>
                    <div className="font-sans">
                      {t(
                        'Latency Overlay: Press Ctrl+Alt+Shift+S during a stream to inspect decode stats',
                        '延迟自检：远程画面中按 Ctrl+Alt+Shift+S 查看硬解与解码耗时',
                      )}
                    </div>
                  </div>
                </div>
              </div>
            </div>
          </section>
        </div>
      </main>
    );
  }

  return (
    <Dashboard
      state={state}
      openSettings={() => setView('settings')}
      openLicense={() => setView('license')}
    />
  );
}
