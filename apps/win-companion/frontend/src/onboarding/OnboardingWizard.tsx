import { useEffect, useState } from 'react';
import {
  CheckCircle2, Copy, ExternalLink, Globe,
  LoaderCircle, Monitor, RefreshCw,
} from 'lucide-react';
import type { SundeckState } from '../bridge';
import { MacPairing } from '../MacPairing';
import {
  completeOnboarding, launchRemoteStream, openExternalUrl,
  refreshStatus, scanMacs, skipOnboardingForNow, startMoonlightInstall, startTailscaleInstall,
} from '../bridge';
import { useLanguage } from '../i18n';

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
  const testRequested = Boolean(state.active_device_id) && testRequestedFor === state.active_device_id;
  const [copiedMacLink, setCopiedMacLink] = useState(false);

  const step1Ready = state.moonlight_installed && setup.moonlight_preset_applied;
  const pairedHostReady = state.paired && state.sync_state === 'connected' &&
    setup.sunshine_reachable === true;
  const needTailscaleInheritance =
    pairedHostReady && !skipTailscaleInheritance &&
    Boolean(state.network_profile?.remote_access_enabled) &&
    setup.tailscale_three_state !== 'found_online' &&
    setup.tailscale_install_status !== 'ready';
  const step = showLocalSetup || !step1Ready ? 1
    : pairedHostReady && !needTailscaleInheritance ? 3 : 2;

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
    <div className="mx-auto max-w-[780px] px-5 py-6">
      <header className="mb-4 border-b border-[var(--sd-border-subtle)] pb-4">
        <h1 className="text-lg font-semibold">{t('First connection', '首次连接')}</h1>
      </header>
      <div className="grid gap-4 sm:grid-cols-[160px_minmax(0,1fr)]">
        <ol aria-label={t('Connection steps', '连接步骤')} className="sd-surface space-y-2 rounded-xl p-3 text-sm sm:self-start">
          {[
            t('Prepare Windows', '准备 Windows'),
            t('Pair the companion', '配对控制伴侣'),
            t('Test the picture', '测试远程画面'),
          ].map((label, index) => (
            <li key={label} aria-current={index + 1 === step ? 'step' : undefined}
              className="flex items-center gap-2 rounded-lg px-2 py-1.5 aria-[current=step]:bg-[var(--sd-bg-subtle)] aria-[current=step]:font-semibold">
              {index + 1 < step ? <CheckCircle2 className="shrink-0" size={15} aria-label={t('Complete', '已完成')} />
                : <span className="tabular-nums" aria-hidden>{index + 1}</span>}
              <span>{label}</span>
            </li>
          ))}
        </ol>
        <div className="min-w-0 space-y-4">
      {state.last_error && (step !== 2 || state.paired) && (
        <div className="rounded-xl border border-rose-500/30 bg-rose-500/10 px-4 py-3 text-xs text-[var(--sd-text-primary)]">
          {state.last_error}
        </div>
      )}

      {step === 1 && (
        <section className="space-y-4 rounded-2xl border border-[var(--sd-border-subtle)] bg-[var(--sd-bg-surface)] p-5">
          <div className="flex items-start gap-3">
            {step1Ready ? (
              <CheckCircle2 className="mt-0.5 shrink-0 text-emerald-400" size={20} />
            ) : (
              <LoaderCircle className="mt-0.5 shrink-0 animate-spin text-blue-400" size={20} />
            )}
            <div>
              <h2 className="text-sm font-semibold text-[var(--sd-text-primary)]">
                {step1Ready ? t('Local streaming environment ready', '本机远程环境已优化就绪') : t('Optimizing streaming & keyboard presets…', '正在自动优化远程流畅度与键位…')}
              </h2>
              <p className="mt-1 text-xs leading-relaxed text-[var(--sd-text-secondary)]">
                {t('Checking official Moonlight, backing up existing settings, and applying low-latency borderless fullscreen, 4:4:4, and high-refresh presets.', '自动装配官方桌面串流组件，并备份原设置后写入低延迟全屏、鼠标直映与高刷适配参数。')}
              </p>
            </div>
          </div>

          <div className="space-y-2 rounded-xl bg-[var(--sd-bg-subtle)]/55 p-3.5 text-xs">
            <div className="flex items-center justify-between">
              <span className="text-[var(--sd-text-secondary)]">{t('Official Moonlight Client', '远程画面客户端组件')}</span>
              <span className={state.moonlight_installed ? 'text-[var(--sd-text-primary)]' : 'text-[var(--sd-text-secondary)]'}>
                {state.moonlight_installed ? t('Installed', '已安装') : setup.moonlight_install_message || t('Preparing…', '准备中…')}
              </span>
            </div>
            <div className="flex items-center justify-between">
              <span className="text-[var(--sd-text-secondary)]">{t('Low-Latency & High-Refresh Preset', '低延迟画面与键盘适配')}</span>
              <span className={setup.moonlight_preset_applied ? 'text-[var(--sd-text-primary)]' : 'text-[var(--sd-text-secondary)]'}>
                {setup.moonlight_preset_applied
                  ? t(
                      `Ready (${state.monitor_refresh_hz >= 120 ? '120Hz High-Refresh' : `${state.monitor_refresh_hz}Hz`})`,
                      `已就绪（${state.monitor_refresh_hz >= 120 ? '120Hz 高刷优先' : `${state.monitor_refresh_hz}Hz`}）`,
                    )
                  : t('Waiting for Moonlight', '等待组件就绪')}
              </span>
            </div>
            {setup.moonlight_backup_exists && (
              <p className="text-[11px] text-[var(--sd-text-tertiary)]">{t('Original settings backed up automatically — restore anytime in Advanced Settings.', '已自动备份原设置，随时可在高级设置中一键还原。')}</p>
            )}
          </div>

          {!state.moonlight_installed && setup.moonlight_install_status === 'waiting_browser' && (
            <div className="space-y-2 rounded-xl border border-amber-500/30 bg-amber-500/10 p-3.5 text-xs text-[var(--sd-text-primary)]">
              <p>{setup.moonlight_install_message}</p>
              <div className="flex flex-wrap gap-2">
                <button
                  type="button"
                  onClick={() => openExternalUrl('https://github.com/moonlight-stream/moonlight-qt/releases/latest')}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-3 py-1.5 text-xs font-medium text-white hover:bg-blue-500"
                >
                  <ExternalLink size={12} />{t('Open Official Download', '打开官方下载页')}
                </button>
                <button
                  type="button"
                  onClick={startMoonlightInstall}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-[var(--sd-bg-hover)] px-3 py-1.5 text-xs text-[var(--sd-text-primary)] hover:bg-[var(--sd-bg-hover)]"
                >
                  <RefreshCw size={12} />{t('Retry Auto Install', '重试自动安装')}
                </button>
              </div>
            </div>
          )}

          <div className="flex items-center justify-between pt-2">
            <button
              type="button"
              onClick={skipOnboardingForNow}
              className="text-xs text-[var(--sd-text-secondary)] hover:text-[var(--sd-text-primary)]"
            >
              {t('Skip Setup', '跳过向导')}
            </button>
            <button
              type="button"
              disabled={!step1Ready}
              onClick={() => setShowLocalSetup(false)}
              className="rounded-lg bg-blue-600 px-4 py-2 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50"
            >
              {t('Next: Find Your Mac', '下一步：寻找你的 Mac')}
            </button>
          </div>
        </section>
      )}

      {step === 2 && (
        <section className="space-y-4 rounded-2xl border border-[var(--sd-border-subtle)] bg-[var(--sd-bg-surface)] p-5">
          <div>
            <h2 className="text-sm font-semibold text-[var(--sd-text-primary)]">{t('Find Your Mac', '寻找你的 Mac')}</h2>
            <p className="mt-1 text-xs text-[var(--sd-text-secondary)]">
              {t('Open SunDeck on your Mac first. If your Mac is not nearby, you can finish local setup now and pair later.', '建议先在 Mac 上打开 SunDeck；若 Mac 暂不在身边，也可以先完成本机准备，稍后再配对。')}
            </p>
          </div>

          {state.paired && !pairedHostReady && (
            <div className="rounded-xl bg-[var(--sd-bg-subtle)]/55 p-4 text-xs text-[var(--sd-text-secondary)]" role="status">
              {state.sync_state !== 'connected'
                ? t('Waiting for SunDeck on your Mac to reconnect.', '正在等待 Mac 上的 SunDeck 重新连接。')
                : setup.sunshine_reachable === false
                  ? t('SunDeck on Mac is connected. Start Sunshine to resume remote display.', 'Mac 上的 SunDeck 已连接。请启动 Sunshine 以恢复远程画面。')
                  : t('Checking Sunshine availability on your Mac…', '正在检查 Mac 上的 Sunshine 是否可用…')}
              <p className="mt-1 text-[var(--sd-text-secondary)]">{t('Pairing is saved and will continue automatically once online.', '已保存配对，服务恢复后会自动继续。')}</p>
              <button type="button" onClick={refreshStatus} className="mt-2 rounded underline">
                {t('Retry connection check', '重新检查连接')}
              </button>
            </div>
          )}

          {needTailscaleInheritance && (
            <div className="space-y-3 rounded-xl border border-blue-500/30 bg-blue-500/10 p-4 text-xs">
              <div className="flex items-start gap-2.5">
                <Globe className="mt-0.5 shrink-0 text-blue-300" size={16} />
                <div>
                  <p className="font-medium text-[var(--sd-text-primary)]">{t('Your Mac has remote access enabled. Set up Tailscale on this PC too?', '你的 Mac 已开启外出远程，现在顺手为这台电脑开启跨网通道吗？')}</p>
                  <p className="mt-1 text-[var(--sd-text-secondary)]">{t('Connect back to your Mac seamlessly whether on home Wi-Fi or away.', '开启后无论在家同一 Wi-Fi 还是在公司/外出，都能直接连回这台 Mac。')}</p>
                </div>
              </div>
              <div className="flex gap-2">
                <button
                  type="button"
                  onClick={startTailscaleInstall}
                  className="rounded-lg bg-blue-600 px-3 py-1.5 font-medium text-white hover:bg-blue-500"
                >
                  {t('Enable Now', '一键开启')}
                </button>
                <button
                  type="button"
                  onClick={() => setSkipTailscaleInheritance(true)}
                  className="rounded-lg bg-[var(--sd-bg-hover)] px-3 py-1.5 text-[var(--sd-text-primary)] hover:bg-[var(--sd-bg-hover)]"
                >
                  {t('Later in Settings', '稍后在设置中开启')}
                </button>
              </div>
            </div>
          )}

          {!state.paired && <MacPairing state={state} />}
          {!state.paired && setup.discovered_lan_macs.length === 0 && setup.tailscale_three_state !== 'found_online' && (
            <button type="button" onClick={handleCopyMacDownload}
              className="inline-flex items-center gap-1 text-xs text-[var(--sd-accent)] hover:underline">
              <Copy size={12} />{copiedMacLink ? t('Copied Mac download link', '已复制 Mac 下载链接') : t('Copy Mac download link', '复制 Mac 下载链接')}
            </button>
          )}

          <div className="flex items-center justify-between pt-2">
            <button
              type="button"
              onClick={() => setShowLocalSetup(true)}
              className="text-xs text-[var(--sd-text-secondary)] hover:text-[var(--sd-text-primary)]"
            >
              {t('Back', '上一步')}
            </button>
            <button
              type="button"
              onClick={skipOnboardingForNow}
              className="rounded-lg border border-[var(--sd-border-default)] px-3.5 py-2 text-xs text-[var(--sd-text-primary)] hover:bg-[var(--sd-bg-hover)]/60"
            >
              {t('Finish Local Setup, Pair Later', '先完成本机准备，稍后再配对')}
            </button>
          </div>
        </section>
      )}

      {step === 3 && (
        <section className="space-y-4 rounded-2xl border border-[var(--sd-border-subtle)] bg-[var(--sd-bg-surface)] p-5">
          <div className="flex items-start gap-3">
            <CheckCircle2 className="mt-0.5 shrink-0 text-emerald-400" size={20} />
            <div>
              <h2 className="text-sm font-semibold text-[var(--sd-text-primary)]">{t('Verify the picture in Moonlight', '在 Moonlight 中验证画面')}</h2>
              <p className="mt-1 text-xs leading-relaxed text-[var(--sd-text-secondary)]">
                {t(
                  'While streaming full-screen, move your cursor to the right-edge handle and click to open the floating dock for HiDPI scaling, keymaps, and switching back to Windows.',
                  '进入全屏远程桌面后，将鼠标移到屏幕右侧的把手，点击出现的按钮打开控制坞。你可以调整清晰度、切换键位或切回 Windows。',
                )}
              </p>
              <p className="mt-1 text-xs text-[var(--sd-text-secondary)]">
                {t('Tip: If Moonlight captures your cursor, press Ctrl+Alt+Shift+Z to release it.', '若 Moonlight 捕获了鼠标，按 Ctrl+Alt+Shift+Z 释放，再操作控制坞。')}
              </p>
            </div>
          </div>

          <div className="rounded-xl bg-[var(--sd-bg-subtle)]/55 p-4 text-xs text-[var(--sd-text-secondary)]">
            <div className="flex items-center justify-between">
              <span>{t('Paired Mac', '已配对 Mac')}</span>
              <span className="font-medium text-[var(--sd-text-primary)]">{state.server_name || 'Mac'}</span>
            </div>
            <div className="mt-2 flex items-center justify-between">
              <span>{t('Connection Route', '连接方式')}</span>
              <span className="text-[var(--sd-text-primary)]">
                {state.connection_route === 'lan' ? t('Local network', '局域网直连')
                  : state.connection_route === 'remote' ? t('Remote data connection', '跨网数据连接')
                  : t('Unknown', '未知')}
              </span>
            </div>
          </div>

          {state.connection_route === 'lan' && <p className="text-sm text-[var(--sd-text-secondary)]">
            {t('Test from a phone hotspot before you rely on access away from home.', '外出使用前，建议切换手机热点试连一次。')}
          </p>}
          {testRequested && <p role="status" className="text-sm text-[var(--sd-text-secondary)]">
            {setup.stream_status_message || t('When you see the remote desktop, return here and confirm the picture.', '看到远程桌面后，请返回这里确认画面。')}
          </p>}
          <div className="flex flex-wrap items-center justify-between gap-2 pt-2">
            <button type="button" onClick={skipOnboardingForNow} className="rounded px-2 py-1.5 text-sm underline">
              {t('Test later', '稍后测试')}
            </button>
            {testRequested && <button type="button" onClick={completeOnboarding}
              disabled={setup.stream_launching || !state.moonlight_streaming}
              className="rounded-lg bg-[var(--sd-bg-subtle)] px-3 py-2 text-sm font-medium disabled:opacity-55">
              {t('Confirm picture works', '确认画面可用')}
            </button>}
            <button type="button" disabled={setup.stream_launching || state.moonlight_streaming}
              onClick={() => {
                setTestRequestedFor(state.active_device_id);
                launchRemoteStream();
              }}
              className="inline-flex items-center gap-2 rounded-lg bg-[var(--sd-accent-action)] px-4 py-2 text-sm font-medium text-white disabled:opacity-55">
              <Monitor size={15} aria-hidden />{testRequested ? t('Retry picture test', '重试画面测试') : t('Test remote picture', '测试远程画面')}
            </button>
          </div>
        </section>
      )}

      {step !== 1 && (
        <section className="space-y-2.5 rounded-2xl border border-[var(--sd-border-subtle)] bg-[var(--sd-bg-surface)] px-5 py-4 text-xs">
          <div className="flex items-center justify-between gap-3">
            <h2 className="flex items-center gap-2 text-sm font-semibold text-[var(--sd-text-primary)]">
              <Globe size={15} />{t('Tailscale Remote Scan', 'Tailscale 跨网扫描')}
            </h2>
            {state.paired && (
              <button
                type="button"
                onClick={scanMacs}
                disabled={setup.tailscale_scan_in_progress}
                className="inline-flex items-center gap-1.5 rounded-lg bg-[var(--sd-bg-hover)] px-3 py-1.5 text-[var(--sd-text-primary)] hover:bg-[var(--sd-bg-hover)] disabled:opacity-50"
              >
                <RefreshCw size={13} className={setup.tailscale_scan_in_progress ? 'animate-spin' : undefined} />
                {t('Rescan', '重新扫描')}
              </button>
            )}
          </div>
          <p className="text-[var(--sd-text-secondary)]" role="status">
            {setup.tailscale_three_state === null
              ? t('Scanning Tailscale network…', '正在扫描 Tailscale 网络…')
              : tailscaleMessages[setup.tailscale_three_state]}
          </p>
          {(setup.tailscale_three_state === 'not_installed' || setup.tailscale_three_state === 'needs_login') && (
            <button
              type="button"
              onClick={startTailscaleInstall}
              className="rounded-lg bg-blue-600 px-3 py-1.5 font-medium text-white hover:bg-blue-500"
            >
              {setup.tailscale_three_state === 'not_installed' ? t('Install Tailscale', '安装 Tailscale') : t('Open Tailscale', '打开 Tailscale')}
            </button>
          )}
        </section>
      )}
        </div>
      </div>
    </div>
  );
}
