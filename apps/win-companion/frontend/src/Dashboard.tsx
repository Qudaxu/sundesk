import { useState } from 'react';
import { ArrowLeftRight, ChevronDown, FolderOpen, Monitor, Settings } from 'lucide-react';
import {
  launchRemoteStream, openMoonlight, openFileTransfers, refreshStatus, reopenOnboarding,
  returnToRemote, selectDevice, type SundeckState,
} from './bridge';
import { formatMacDisplayName, useLanguage } from './i18n';
import { hostEntitlementLabel } from './hostLicense';

export function Dashboard({ state, openSettings, openLicense }: {
  state: SundeckState;
  openSettings: () => void;
  openLicense: () => void;
}) {
  const { lang, t } = useLanguage();
  const [showDevices, setShowDevices] = useState(false);
  const setup = state.setup_status;
  const connected = state.sync_state === 'connected';
  const dataPaused = state.remote_state?.remote_data_paused === true;
  const reclaimed = dataPaused || setup.companion_session_status === 'host_reclaim';
  // Keep the picture accessible through a data outage. A fresh unknown result
  // from a connected Mac supersedes historical confirmation.
  const confirmedPicture = !reclaimed && Boolean(setup.active_stream_route) && state.moonlight_streaming &&
    (setup.companion_session_status === 'confirmed' ||
      (!connected && setup.companion_session_status === 'unknown' && setup.picture_previously_confirmed));
  const uncertainPicture = state.moonlight_streaming || ['pending', 'unknown', 'confirmed']
    .includes(setup.companion_session_status ?? '');
  const expired = connected && state.license.tier === 'expired';
  const expiry = connected && state.license.expires_at !== null && state.license.tier !== 'unknown'
    ? new Intl.DateTimeFormat(lang, { dateStyle: 'medium' }).format(state.license.expires_at * 1000)
    : null;
  const mismatch = state.last_error_code === 'PROTO_UNSUPPORTED_VERSION';
  const name = formatMacDisplayName(state.server_name, lang) || t('Choose a Mac', '选择 Mac');
  const tasks = state.file_transfer_task_count ?? 0;
  const sunshineUnavailable = setup.sunshine_reachable === false;
  const routeLabel = (route?: string, tier?: string) => route === 'lan' ? t('Local network', '局域网直连')
    : route !== 'remote' ? t('Route unknown', '连接路径未知')
    : tier === 'derp_relay' ? t('Tailscale relay', 'Tailscale 中继')
    : tier === 'direct_p2p' ? t('Direct peer-to-peer', '跨网点对点直连')
    : t('Remote connection', '跨网连接');
  const safeManualAction = () => returnToRemote();
  const task = reclaimed ? {
    title: t('Remote data stopped on the Mac', 'Mac 已停止远程数据访问'),
    action: t('Check current connection', '检查当前连接'),
    run: refreshStatus,
  } : confirmedPicture ? {
    title: t('Continue working on your Mac', '继续在 Mac 上工作'),
    action: t('Return to Mac Stream', '返回远程桌面'),
    run: safeManualAction,
  } : uncertainPicture ? {
    title: t('Check the current picture', '核对当前画面'),
    action: t('Check current connection', '检查当前连接'),
    run: safeManualAction,
  } : !state.paired ? {
    title: t('Set up your first connection', '开始首次连接'),
    action: t('Pair this Mac', '配对这台 Mac'),
    run: reopenOnboarding,
  } : mismatch || !connected ? {
    title: mismatch ? t('Update SunDeck on this Mac', '更新这台 Mac 上的 SunDeck')
      : t('Check the companion connection', '检查伴侣连接'),
    action: t('Check connection', '检查连接'),
    run: refreshStatus,
  } : expired ? {
    title: t('Restore enhancements on this Mac', '恢复这台 Mac 的增强能力'),
    action: t('Activate this Mac', '激活这台 Mac'),
    run: openLicense,
  } : !state.moonlight_installed ? {
    title: t('Finish setting up Moonlight', '完成 Moonlight 设置'),
    action: t('Open first connection setup', '打开首次连接向导'),
    run: reopenOnboarding,
  } : {
    title: sunshineUnavailable ? t('Check Sunshine on your Mac', '检查 Mac 上的 Sunshine')
      : t('Ready to work on your Mac', '准备开始远程工作'),
    action: sunshineUnavailable ? t('Retry picture connection', '重试画面连接') : t('Connect to this Mac', '连接这台 Mac'),
    run: launchRemoteStream,
  };
  const dataStatus = !state.paired ? t('Companion pairing required', '等待伴侣配对')
    : !connected ? t('Companion reconnecting', '伴侣正在重连')
    : !confirmedPicture && !dataPaused ? t('Companion data connected', '伴侣数据已连接') : '';
  const button = 'inline-flex min-h-9 items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-medium';
  const secondary = button + ' bg-[var(--sd-bg-subtle)] hover:bg-[var(--sd-bg-hover)] disabled:opacity-55';

  return (
    <main className="min-h-full">
      <header className="flex h-[52px] items-center justify-between border-b border-[var(--sd-border-subtle)] px-5">
        <span className="flex items-center gap-2 font-semibold"><Monitor size={18} aria-hidden /> SunDeck</span>
        <button type="button" onClick={openSettings} className={secondary}
          aria-label={t('Open Settings', '打开设置')}><Settings size={16} aria-hidden /></button>
      </header>
      <div className="mx-auto flex max-w-[600px] flex-col gap-4 px-5 py-6">
        <div>
          <p className="text-sm text-[var(--sd-text-secondary)]">{t('My devices', '我的设备')}</p>
          <h1 className="mt-1 break-words text-xl font-semibold">{name}</h1>
          {state.paired_devices.length > 0 && (
            <button type="button" className="mt-2 inline-flex items-center gap-1 rounded text-sm text-[var(--sd-text-secondary)]"
              aria-expanded={showDevices} aria-controls="dashboard-devices" onClick={() => setShowDevices(!showDevices)}>
              {t('Switch Mac', '切换 Mac')} <ChevronDown size={15} aria-hidden />
            </button>
          )}
          {showDevices && (
            <ul id="dashboard-devices" className="sd-surface mt-2 divide-y divide-[var(--sd-border-subtle)] rounded-lg">
              {state.paired_devices.map((device) => (
                <li key={device.id}>
                  <button type="button" disabled={device.id === state.active_device_id || state.device_changing}
                    className="w-full break-words px-3 py-2 text-left text-sm enabled:hover:bg-[var(--sd-bg-hover)]"
                    onClick={() => { selectDevice(device.id); setShowDevices(false); }}>
                    {formatMacDisplayName(device.name, lang)} · {device.id.slice(-8)}
                    {device.id === state.active_device_id && t(' · Current', ' · 当前')}
                  </button>
                </li>
              ))}
            </ul>
          )}
        </div>
        <section className="sd-surface rounded-xl p-5" aria-labelledby="dashboard-task">
          <Monitor aria-hidden size={24} className="mb-3 text-[var(--sd-text-secondary)]" />
          <h2 id="dashboard-task" className="text-lg font-semibold">{task.title}</h2>
          <p className="mt-1 text-sm text-[var(--sd-text-secondary)]">
            {confirmedPicture ? <>
              {routeLabel(setup.active_stream_route, setup.active_stream_route_tier)}
              {setup.active_stream_target_hz ? t(` · Target ${setup.active_stream_target_hz} Hz`, ` · 目标 ${setup.active_stream_target_hz} Hz`) : ''}
            </> : <>{t('Companion route', '伴侣连接路径')} · {routeLabel(connected ? state.connection_route : 'unknown', state.route_tier)}</>}
          </p>
          {!confirmedPicture && setup.active_stream_route && <p className="mt-1 text-sm text-[var(--sd-text-secondary)]">
            {t('Picture route to verify', '待核对的画面路径')} · {routeLabel(setup.active_stream_route, setup.active_stream_route_tier)}
            {setup.active_stream_target_hz ? t(` · Target ${setup.active_stream_target_hz} Hz`, ` · 目标 ${setup.active_stream_target_hz} Hz`) : ''}
          </p>}
          {dataStatus && <p role="status" className="mt-1 text-sm text-[var(--sd-text-secondary)]">{dataStatus}</p>}
          {reclaimed && <p className="mt-1 text-sm text-[var(--sd-text-secondary)]">
            {t('Data access stopped. Check the picture in Moonlight. Use Alt+Tab to find the matching window and disconnect there if needed.', '数据已停止。请按 Alt+Tab 核对对应的 Moonlight 窗口，必要时在该窗口手动断开。')}
          </p>}
          {expired && confirmedPicture && <p className="mt-1 text-sm text-[var(--sd-text-secondary)]">
            {t('Trial ended. Your current picture can continue.', '试用已结束，当前画面可以继续。')}
          </p>}
          <button type="button" className={`${button} mt-4 bg-[var(--sd-accent-action)] text-white hover:bg-[var(--sd-accent-hover-action)] disabled:opacity-55`}
            disabled={setup.stream_launching || state.device_changing} onClick={task.run}>
            {setup.stream_launching ? t('Connecting…', '正在连接…') : task.action}
          </button>
          {(reclaimed || (uncertainPicture && !confirmedPicture)) && connected && !mismatch && !setup.stream_launching && !state.moonlight_streaming &&
            ((expired && (!dataPaused || reclaimed)) || (!dataPaused && state.moonlight_installed)) &&
            <button type="button" className={`${secondary} ml-2 mt-2`} onClick={expired ? openLicense : launchRemoteStream}>
              {expired ? t('Activate this Mac', '激活这台 Mac') : t('Connect again', '再次连接')}
            </button>}
          {state.last_error && <p className="mt-3 text-sm text-[var(--sd-text-primary)]" role="status">{state.last_error}</p>}
          {state.paired && (
            <details className="mt-4 text-sm text-[var(--sd-text-secondary)]">
              <summary className="cursor-pointer">{t('Connection details', '连接详情')}</summary>
              <p className="mt-2">
                {t('Companion round-trip time', '伴侣往返延迟')} · {connected && state.rtt_ms !== null ? `${state.rtt_ms} ms` : t('Unknown', '未知')}
              </p>
            </details>
          )}
        </section>
        <section className="sd-surface flex flex-wrap items-center justify-between gap-3 rounded-xl p-4"
          aria-labelledby="dashboard-files">
          <div className="flex min-w-0 items-center gap-3">
            <FolderOpen size={19} aria-hidden className="shrink-0" />
            <div>
              <h2 id="dashboard-files" className="text-sm font-semibold">{t('Shared files', '共享文件')}</h2>
              <p className="break-words text-sm text-[var(--sd-text-secondary)]">
                {connected ? state.shared_folder_name ?? t('Shared folder unavailable', '共享目录暂不可用')
                  : t('Check the companion connection', '检查伴侣连接')}
              </p>
            </div>
          </div>
          <button type="button" className={secondary} disabled={!state.file_transfers_ready}
            onClick={openFileTransfers}>
            <ArrowLeftRight size={15} aria-hidden /> {t('File transfers', '文件传输')}{tasks > 0 && ` · ${tasks}`}
          </button>
        </section>
        <div className="flex flex-wrap items-center gap-3">
          <span className="rounded-full border border-[var(--sd-border-default)] px-3 py-1.5 text-sm">
            {hostEntitlementLabel(state, t)}
          </span>
          {expired && confirmedPicture && <button type="button" className={secondary} onClick={openLicense}>{t('Activate this Mac', '激活这台 Mac')}</button>}
          {expiry && <span className="text-sm text-[var(--sd-text-secondary)]">
            {expired ? t(`Ended ${expiry}`, `已于 ${expiry} 到期`) : t(`Expires ${expiry}`, `到期日 ${expiry}`)}
          </span>}
          {expired && !uncertainPicture && !reclaimed && (
            <button type="button" className="rounded text-left text-sm underline"
              onClick={openMoonlight} disabled={!state.moonlight_installed}>
              {t('Connect directly in Moonlight', '使用 Moonlight 原有连接')}
            </button>
          )}
        </div>
      </div>
    </main>
  );
}
