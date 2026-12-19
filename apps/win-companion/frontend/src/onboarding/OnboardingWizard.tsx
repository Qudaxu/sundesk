import { useEffect, useState } from 'react';
import {
  CheckCircle2,
  Copy,
  ExternalLink,
  Globe,
  LoaderCircle,
  Monitor,
  RefreshCw,
} from 'lucide-react';
import type { SundeckState } from '../bridge';
import {
  completeOnboarding,
  launchRemoteStream,
  openExternalUrl,
  refreshStatus,
  scanMacs,
  skipOnboardingForNow,
  startMoonlightInstall,
  startTailscaleInstall,
} from '../bridge';
import { ToneButton } from '../components/tone/TonePrimitives';
import { useLanguage } from '../i18n';
import { MacPairing } from '../MacPairing';

interface OnboardingWizardProps {
  state: SundeckState;
}

export function OnboardingWizard({ state }: OnboardingWizardProps) {
  const { t } = useLanguage();
  const setup = state.setup_status;
  const [showLocalSetup, setShowLocalSetup] = useState(
    !(state.moonlight_installed && setup.moonlight_preset_applied),
  );
  const [skipTailscaleInheritance, setSkipTailscaleInheritance] = useState(false);
  const [testRequestedFor, setTestRequestedFor] = useState('');
  const confirmedStream = Boolean(state.moonlight_streaming && setup.active_stream_route &&
    setup.companion_session_status === 'confirmed' && !state.remote_state?.remote_data_paused);
  const testRequested = confirmedStream || (Boolean(state.active_device_id) && testRequestedFor === state.active_device_id);
  const [copiedMacLink, setCopiedMacLink] = useState(false);

  const step1Ready = state.moonlight_installed && setup.moonlight_preset_applied;
  const pairedHostReady =
    state.paired && state.sync_state === 'connected' && setup.sunshine_reachable === true;
  const needTailscaleInheritance =
    pairedHostReady &&
    !skipTailscaleInheritance &&
    Boolean(state.network_profile?.remote_access_enabled) &&
    setup.tailscale_three_state !== 'found_online' &&
    setup.tailscale_install_status !== 'ready';
  const step = showLocalSetup || !step1Ready ? 1 : pairedHostReady && !needTailscaleInheritance ? 3 : 2;

  useEffect(() => {
    if (step === 1 && !step1Ready && setup.moonlight_install_status === 'idle') {
      startMoonlightInstall();
    }
  }, [step, step1Ready, setup.moonlight_install_status]);

  useEffect(() => {
    if (step === 1 || (step === 2 && !state.paired)) return;
    scanMacs();
    if (step === 2) {
      const timer = window.setInterval(scanMacs, 2500);
      return () => window.clearInterval(timer);
    }
  }, [state.paired, step]);

  const handleCopyMacDownload = async () => {
    const url = 'https://sundeck.app/download-mac';
    try {
      await navigator.clipboard.writeText(url);
      setCopiedMacLink(true);
      window.setTimeout(() => setCopiedMacLink(false), 2500);
    } catch {
      setCopiedMacLink(false);
    }
  };

  const tailscaleMac = setup.tailscale_matched_name || 'Mac';
  const tailscaleMessages = {
    not_installed: t(
      'Install official Tailscale and sign in to the same account as your Mac to scan remote devices.',
      '安装官方 Tailscale 并登录与 Mac 相同的账号，即可扫描跨网设备。',
    ),
    needs_login: t('Open Tailscale and sign in to your account.', '请打开 Tailscale 并登录账号。'),
    found_online: t(
      `SunDeck on ${tailscaleMac} is reachable over Tailscale.`,
      `${tailscaleMac} 上的 SunDeck 可通过 Tailscale 连接。`,
    ),
    mac_offline: t(
      `${tailscaleMac} is on Tailscale, but SunDeck isn't running or reachable yet. Open SunDeck on your Mac.`,
      `${tailscaleMac} 已安装 Tailscale，但尚未运行 SunDeck 或暂时无法连接。请在 Mac 上打开 SunDeck。`,
    ),
    no_mac: t(
      'No Mac found on this Tailscale account. Confirm both your Mac and Windows PC are signed in to the same tailnet.',
      '当前 Tailscale 账号下无 Mac。请确认 Mac 和 Windows 登录同一个 Tailscale 网络。',
    ),
  };

  return (
    <div className="mx-auto max-w-[780px] px-6 py-6">
      <header className="mb-5 border-b border-[var(--tone-border)] pb-4">
        <h1 className="text-[20px] font-semibold tracking-[-0.02em] text-[var(--tone-ink)]">
          {t('First connection', '首次连接')}
        </h1>
      </header>

      {/* Prototype A Native Split: Step rail on left, active detail pane on right */}
      <div className="grid gap-5 sm:grid-cols-[180px_minmax(0,1fr)]">
        <ol
          aria-label={t('Connection steps', '连接步骤')}
          className="sd-surface space-y-1.5 p-3 text-[13px] sm:self-start"
        >
          {[
            t('Prepare Windows', '准备 Windows'),
            t('Pair the companion', '配对控制伴侣'),
            t('Test the picture', '测试远程画面'),
          ].map((label, index) => {
            const isCurrent = index + 1 === step;
            const isDone = index + 1 < step;
            return (
              <li
                key={label}
                aria-current={isCurrent ? 'step' : undefined}
                className={`flex items-center gap-2.5 rounded-[var(--tone-radius-md)] px-2.5 py-2 ${
                  isCurrent
                    ? 'bg-[var(--tone-bg-selected)] font-semibold text-[var(--tone-ink)]'
                    : isDone
                      ? 'font-medium text-[var(--tone-ink)]'
                      : 'text-[var(--tone-ink-secondary)]'
                }`}
              >
                {isDone ? (
                  <CheckCircle2
                    className="shrink-0 text-[var(--tone-success-ink)]"
                    size={15}
                    aria-label={t('Complete', '已完成')}
                  />
                ) : (
                  <span className="tone-tabular w-4 text-center text-[12px]" aria-hidden="true">
                    {index + 1}
                  </span>
                )}
                <span>{label}</span>
              </li>
            );
          })}
        </ol>

        <div className="min-w-0 space-y-4">
          {state.last_error && (step !== 2 || state.paired) && (
            <div
              role="alert"
              className="rounded-[var(--tone-radius-md)] border border-[var(--tone-danger-border)] bg-[var(--tone-danger-soft)] px-4 py-3 text-[13px] text-[var(--tone-danger-ink)]"
            >
              {state.last_error}
            </div>
          )}

          {step === 1 && (
            <section className="sd-surface space-y-4 p-5">
              <div className="flex items-start gap-3">
                {step1Ready ? (
                  <CheckCircle2 className="mt-0.5 shrink-0 text-[var(--tone-success-ink)]" size={20} aria-hidden="true" />
                ) : (
                  <LoaderCircle
                    className="mt-0.5 shrink-0 animate-spin text-[var(--tone-ink)]"
                    size={20}
                    aria-hidden="true"
                  />
                )}
                <div>
                  <h2 className="text-[16px] font-semibold text-[var(--tone-ink)]">
                    {step1Ready
                      ? t('Local streaming environment ready', '本机远程环境已优化就绪')
                      : t('Optimizing streaming & keyboard presets…', '正在自动优化远程流畅度与键位…')}
                  </h2>
                  <p className="mt-1 text-[13px] leading-relaxed text-[var(--tone-ink-secondary)]">
                    {t(
                      'Checking official Moonlight, backing up existing settings, and applying low-latency borderless fullscreen, 4:4:4, and high-refresh presets.',
                      '自动装配官方桌面串流组件，并备份原设置后写入低延迟全屏、鼠标直映与高刷适配参数。',
                    )}
                  </p>
                </div>
              </div>

              <div className="space-y-2.5 rounded-[var(--tone-radius-md)] bg-[var(--tone-bg-subtle)] p-4 text-[13px]">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[var(--tone-ink-secondary)]">
                    {t('Official Moonlight Client', '远程画面客户端组件')}
                  </span>
                  <span className={state.moonlight_installed ? 'font-medium text-[var(--tone-ink)]' : 'text-[var(--tone-ink-muted)]'}>
                    {state.moonlight_installed
                      ? t('Installed', '已安装')
                      : setup.moonlight_install_message || t('Preparing…', '准备中…')}
                  </span>
                </div>
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[var(--tone-ink-secondary)]">
                    {t('Low-Latency & High-Refresh Preset', '低延迟画面与键盘适配')}
                  </span>
                  <span className={`tone-tabular ${setup.moonlight_preset_applied ? 'font-medium text-[var(--tone-ink)]' : 'text-[var(--tone-ink-muted)]'}`}>
                    {setup.moonlight_preset_applied
                      ? t(
                          `Ready (${state.monitor_refresh_hz >= 120 ? '120Hz High-Refresh' : `${state.monitor_refresh_hz}Hz`})`,
                          `已就绪（${state.monitor_refresh_hz >= 120 ? '120Hz 高刷优先' : `${state.monitor_refresh_hz}Hz`}）`,
                        )
                      : t('Waiting for Moonlight', '等待组件就绪')}
                  </span>
                </div>
                {setup.moonlight_backup_exists && (
                  <p className="text-[13px] text-[var(--tone-ink-muted)]">
                    {t(
                      'Original settings backed up automatically — restore anytime in Advanced Settings.',
                      '已自动备份原设置，随时可在高级设置中一键还原。',
                    )}
                  </p>
                )}
              </div>

              {!state.moonlight_installed && setup.moonlight_install_status === 'waiting_browser' && (
                <div className="space-y-3 rounded-[var(--tone-radius-md)] border border-[var(--tone-warning-border)] bg-[var(--tone-warning-soft)] p-4 text-[13px] text-[var(--tone-warning-ink)]">
                  <p>{setup.moonlight_install_message}</p>
                  <div className="flex flex-wrap gap-2">
                    <ToneButton
                      variant="primary"
                      size="sm"
                      onClick={() => openExternalUrl('https://github.com/moonlight-stream/moonlight-qt/releases/latest')}
                    >
                      <ExternalLink size={13} aria-hidden="true" />
                      <span>{t('Open Official Download', '打开官方下载页')}</span>
                    </ToneButton>
                    <ToneButton variant="secondary" size="sm" onClick={startMoonlightInstall}>
                      <RefreshCw size={13} aria-hidden="true" />
                      <span>{t('Retry Auto Install', '重试自动安装')}</span>
                    </ToneButton>
                  </div>
                </div>
              )}

              <div className="flex items-center justify-between pt-2">
                <ToneButton variant="link" size="sm" onClick={skipOnboardingForNow}>
                  {t('Skip Setup', '跳过向导')}
                </ToneButton>
                <ToneButton variant="primary" size="md" disabled={!step1Ready} onClick={() => setShowLocalSetup(false)}>
                  {t('Next: Find Your Mac', '下一步：寻找你的 Mac')}
                </ToneButton>
              </div>
            </section>
          )}

          {step === 2 && (
            <section className="sd-surface space-y-4 p-5">
              <div>
                <h2 className="text-[16px] font-semibold text-[var(--tone-ink)]">
                  {t('Find Your Mac', '寻找你的 Mac')}
                </h2>
                <p className="mt-1 text-[13px] text-[var(--tone-ink-secondary)]">
                  {t(
                    'Open SunDeck on your Mac first. If your Mac is not nearby, you can finish local setup now and pair later.',
                    '建议先在 Mac 上打开 SunDeck；若 Mac 暂不在身边，也可以先完成本机准备，稍后再配对。',
                  )}
                </p>
              </div>

              {state.paired && !pairedHostReady && (
                <div
                  className="space-y-1.5 rounded-[var(--tone-radius-md)] bg-[var(--tone-bg-subtle)] p-4 text-[13px] text-[var(--tone-ink-secondary)]"
                  role="status"
                >
                  <p>
                    {state.sync_state !== 'connected'
                      ? t('Waiting for SunDeck on your Mac to reconnect.', '正在等待 Mac 上的 SunDeck 重新连接。')
                      : setup.sunshine_reachable === false
                        ? t('SunDeck on Mac is connected. Start Sunshine to resume remote display.', 'Mac 上的 SunDeck 已连接。请启动 Sunshine 以恢复远程画面。')
                        : t('Checking Sunshine availability on your Mac…', '正在检查 Mac 上的 Sunshine 是否可用…')}
                  </p>
                  <p className="text-[13px] text-[var(--tone-ink-muted)]">
                    {t('Pairing is saved and will continue automatically once online.', '已保存配对，服务恢复后会自动继续。')}
                  </p>
                  <ToneButton variant="link" size="xs" onClick={refreshStatus}>
                    {t('Retry connection check', '重新检查连接')}
                  </ToneButton>
                </div>
              )}

              {needTailscaleInheritance && (
                <div className="space-y-3 rounded-[var(--tone-radius-md)] border border-[var(--tone-border-strong)] bg-[var(--tone-bg-subtle)] p-4 text-[13px]">
                  <div className="flex items-start gap-2.5">
                    <Globe className="mt-0.5 shrink-0 text-[var(--tone-ink)]" size={16} aria-hidden="true" />
                    <div>
                      <p className="font-medium text-[var(--tone-ink)]">
                        {t('Your Mac has remote access enabled. Set up Tailscale on this PC too?', '你的 Mac 已开启外出远程，现在顺手为这台电脑开启跨网通道吗？')}
                      </p>
                      <p className="mt-1 text-[13px] text-[var(--tone-ink-secondary)]">
                        {t('Connect back to your Mac seamlessly whether on home Wi-Fi or away.', '开启后无论在家同一 Wi-Fi 还是在公司/外出，都能直接连回这台 Mac。')}
                      </p>
                    </div>
                  </div>
                  <div className="flex gap-2">
                    <ToneButton variant="primary" size="sm" onClick={startTailscaleInstall}>
                      {t('Enable Now', '一键开启')}
                    </ToneButton>
                    <ToneButton variant="secondary" size="sm" onClick={() => setSkipTailscaleInheritance(true)}>
                      {t('Later in Settings', '稍后在设置中开启')}
                    </ToneButton>
                  </div>
                </div>
              )}

              {!state.paired && <MacPairing state={state} />}

              {!state.paired &&
                setup.discovered_lan_macs.length === 0 &&
                setup.tailscale_three_state !== 'found_online' && (
                  <ToneButton variant="link" size="xs" onClick={handleCopyMacDownload}>
                    <Copy size={13} aria-hidden="true" />
                    <span>{copiedMacLink ? t('Copied Mac download link', '已复制 Mac 下载链接') : t('Copy Mac download link', '复制 Mac 下载链接')}</span>
                  </ToneButton>
                )}

              <div className="flex items-center justify-between gap-2 pt-2">
                <ToneButton variant="ghost" size="sm" onClick={() => setShowLocalSetup(true)}>
                  {t('Back', '上一步')}
                </ToneButton>
                <ToneButton variant="secondary" size="sm" onClick={skipOnboardingForNow}>
                  {t('Finish Local Setup, Pair Later', '先完成本机准备，稍后再配对')}
                </ToneButton>
              </div>
            </section>
          )}

          {step === 3 && (
            <section className="sd-surface space-y-4 p-5">
              <div className="flex items-start gap-3">
                <CheckCircle2 className="mt-0.5 shrink-0 text-[var(--tone-success-ink)]" size={20} aria-hidden="true" />
                <div>
                  <h2 className="text-[16px] font-semibold text-[var(--tone-ink)]">
                    {t('Verify the picture in Moonlight', '在 Moonlight 中验证画面')}
                  </h2>
                  <p className="mt-1 text-[13px] leading-relaxed text-[var(--tone-ink-secondary)]">
                    {t(
                      'While streaming full-screen, move your cursor to the right-edge handle and click to open the floating dock for HiDPI scaling, keymaps, and switching back to Windows.',
                      '进入全屏远程桌面后，将鼠标移到屏幕右侧的把手，点击出现的按钮打开控制坞。你可以调整清晰度、切换键位或切回 Windows。',
                    )}
                  </p>
                  <p className="mt-1 text-[13px] text-[var(--tone-ink-muted)]">
                    {t('Tip: If Moonlight captures your cursor, press Ctrl+Alt+Shift+Z to release it.', '若 Moonlight 捕获了鼠标，按 Ctrl+Alt+Shift+Z 释放，再操作控制坞。')}
                  </p>
                </div>
              </div>

              <div className="space-y-2 rounded-[var(--tone-radius-md)] bg-[var(--tone-bg-subtle)] p-4 text-[13px] text-[var(--tone-ink-secondary)]">
                <div className="flex items-center justify-between gap-2">
                  <span>{t('Paired Mac', '已配对 Mac')}</span>
                  <span className="font-medium text-[var(--tone-ink)]">{state.server_name || 'Mac'}</span>
                </div>
                <div className="flex items-center justify-between gap-2">
                  <span>{t('Connection Route', '连接方式')}</span>
                  <span className="text-[var(--tone-ink)]">
                    {state.connection_route === 'lan'
                      ? t('Local network', '局域网直连')
                      : state.connection_route === 'remote'
                        ? t('Remote data connection', '跨网数据连接')
                        : t('Unknown', '未知')}
                  </span>
                </div>
              </div>

              {state.connection_route === 'lan' && (
                <p className="text-[13px] text-[var(--tone-ink-secondary)]">
                  {t('Test from a phone hotspot before you rely on access away from home.', '外出使用前，建议切换手机热点试连一次。')}
                </p>
              )}

              {state.moonlight_streaming && !testRequested && (
                <p role="status">{t('Check the existing stream in Moonlight before testing again.', '请先在 Moonlight 核对现有串流，结束后再测试。')}</p>
              )}
              {testRequested && (
                <p role="status" className="text-[13px] text-[var(--tone-ink-secondary)]">
                  {setup.stream_status_message ||
                    t('When you see the remote desktop, return here and confirm the picture.', '看到远程桌面后，请返回这里确认画面。')}
                </p>
              )}

              <div className="flex flex-wrap items-center justify-between gap-2 pt-2">
                <ToneButton variant="link" size="sm" onClick={skipOnboardingForNow}>
                  {t('Test later', '稍后测试')}
                </ToneButton>
                <div className="flex flex-wrap items-center gap-2">
                  {testRequested && (
                    <ToneButton
                      variant="secondary"
                      size="md"
                      disabled={setup.stream_launching || !state.moonlight_streaming}
                      onClick={completeOnboarding}
                    >
                      {t('Confirm picture works', '确认画面可用')}
                    </ToneButton>
                  )}
                  <ToneButton
                    variant="primary"
                    size="md"
                    disabled={setup.stream_launching || state.moonlight_streaming}
                    onClick={() => {
                      setTestRequestedFor(state.active_device_id);
                      launchRemoteStream();
                    }}
                  >
                    <Monitor size={15} aria-hidden="true" />
                    <span>{testRequested ? t('Retry picture test', '重试画面测试') : t('Test remote picture', '测试远程画面')}</span>
                  </ToneButton>
                </div>
              </div>
            </section>
          )}

          {step !== 1 && (
            <section className="sd-surface space-y-2.5 px-5 py-4 text-[13px]">
              <div className="flex items-center justify-between gap-3">
                <h2 className="flex items-center gap-2 text-[14px] font-semibold text-[var(--tone-ink)]">
                  <Globe size={15} aria-hidden="true" />
                  <span>{t('Tailscale Remote Scan', 'Tailscale 跨网扫描')}</span>
                </h2>
                {state.paired && (
                  <ToneButton
                    variant="secondary"
                    size="xs"
                    onClick={scanMacs}
                    disabled={setup.tailscale_scan_in_progress}
                  >
                    <RefreshCw
                      size={13}
                      className={setup.tailscale_scan_in_progress ? 'animate-spin' : undefined}
                      aria-hidden="true"
                    />
                    <span>{t('Rescan', '重新扫描')}</span>
                  </ToneButton>
                )}
              </div>
              <p className="text-[13px] text-[var(--tone-ink-secondary)]" role="status">
                {setup.tailscale_three_state === null
                  ? t('Scanning Tailscale network…', '正在扫描 Tailscale 网络…')
                  : tailscaleMessages[setup.tailscale_three_state]}
              </p>
              {(setup.tailscale_three_state === 'not_installed' || setup.tailscale_three_state === 'needs_login') && (
                <ToneButton variant="primary" size="sm" onClick={startTailscaleInstall}>
                  {setup.tailscale_three_state === 'not_installed'
                    ? t('Install Tailscale', '安装 Tailscale')
                    : t('Open Tailscale', '打开 Tailscale')}
                </ToneButton>
              )}
            </section>
          )}
        </div>
      </div>
    </div>
  );
}
