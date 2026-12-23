import { useEffect, useState } from 'react';
import {
  AlertTriangle,
  ArrowLeftRight,
  Check,
  CheckCircle2,
  ChevronDown,
  ChevronRight,
  LockKeyhole,
  Monitor,
  Settings2,
} from 'lucide-react';
import {
  deviceSwitchBlocked,
  launchRemoteStream,
  openFileTransfers,
  openMoonlight,
  refreshStatus,
  reopenOnboarding,
  returnToRemote,
  selectDevice,
  type SundeckState,
} from './bridge';
import { ToneBadge, ToneButton, ToneDialog } from './components/tone/TonePrimitives';
import { hostEntitlementLabel } from './hostLicense';
import { formatMacDisplayName, useLanguage } from './i18n';

export function Dashboard({
  state,
  openSettings,
  openLicense,
}: {
  state: SundeckState;
  openSettings: () => void;
  openLicense: () => void;
}) {
  const { lang, t } = useLanguage();
  const [showDevices, setShowDevices] = useState(false);
  const [showDetails, setShowDetails] = useState(false);

  const setup = state.setup_status;
  const connected = state.sync_state === 'connected';
  const dataPaused = state.remote_state?.remote_data_paused === true;
  const reclaimed = dataPaused || setup.companion_session_status === 'host_reclaim';
  // Keep the picture accessible through a data outage. A fresh unknown result
  // from a connected Mac supersedes historical confirmation.
  const confirmedPicture =
    !reclaimed &&
    Boolean(setup.active_stream_route) &&
    state.moonlight_streaming &&
    (setup.companion_session_status === 'confirmed' ||
      (!connected && setup.companion_session_status === 'unknown' && setup.picture_previously_confirmed));
  const uncertainPicture =
    state.moonlight_streaming ||
    ['pending', 'unknown', 'confirmed'].includes(setup.companion_session_status ?? '');
  const expired = connected && state.license.tier === 'expired';
  const expiry =
    connected && state.license.expires_at !== null && state.license.tier !== 'unknown'
      ? new Intl.DateTimeFormat(lang, { dateStyle: 'medium' }).format(state.license.expires_at * 1000)
      : null;
  const mismatch = state.last_error_code === 'PROTO_UNSUPPORTED_VERSION';
  const name = formatMacDisplayName(state.server_name, lang) || t('Choose a Mac', '选择 Mac');
  const tasks = state.file_transfer_task_count ?? 0;
  const sunshineUnavailable = setup.sunshine_reachable === false;
  const currentHz = state.display_current_refresh_hz ?? state.monitor_refresh_hz;
  const maxHz = state.display_max_refresh_hz ?? currentHz;
  const showRefreshHint = maxHz >= 120 && currentHz < 120;

  const routeLabel = (route?: string, tier?: string) =>
    route === 'lan'
      ? t('Local network', '局域网直连')
      : route !== 'remote'
        ? t('Route unknown', '连接路径未知')
        : tier === 'derp_relay'
          ? t('Tailscale relay', 'Tailscale 中继')
          : tier === 'direct_p2p'
            ? t('Direct peer-to-peer', '跨网点对点直连')
            : t('Remote connection', '跨网连接');

  const safeManualAction = () => returnToRemote();
  const task = reclaimed
    ? {
        title: t('Remote data stopped on the Mac', 'Mac 已停止远程数据访问'),
        action: t('Check current connection', '检查当前连接'),
        run: refreshStatus,
      }
    : confirmedPicture
      ? {
          title: t('Continue working on your Mac', '继续在 Mac 上工作'),
          action: t('Return to Mac Stream', '返回远程桌面'),
          run: safeManualAction,
        }
      : uncertainPicture
        ? {
            title: t('Check the current picture', '核对当前画面'),
            action: t('Check current connection', '检查当前连接'),
            run: safeManualAction,
          }
        : !state.paired
          ? {
              title: t('Set up your first connection', '开始首次连接'),
              action: t('Pair this Mac', '配对这台 Mac'),
              run: reopenOnboarding,
            }
          : mismatch || !connected
            ? {
                title: mismatch
                  ? t('Update SunDeck on this Mac', '更新这台 Mac 上的 SunDeck')
                  : t('Check the companion connection', '检查伴侣连接'),
                action: t('Check connection', '检查连接'),
                run: refreshStatus,
              }
            : expired
              ? {
                  title: t('Restore enhancements on this Mac', '恢复这台 Mac 的增强能力'),
                  action: t('Activate this Mac', '激活这台 Mac'),
                  run: openLicense,
                }
              : !state.moonlight_installed
                ? {
                    title: t('Finish setting up Moonlight', '完成 Moonlight 设置'),
                    action: t('Open first connection setup', '打开首次连接向导'),
                    run: reopenOnboarding,
                  }
                : {
                    title: sunshineUnavailable
                      ? t('Check Sunshine on your Mac', '检查 Mac 上的 Sunshine')
                      : t('Ready to work on your Mac', '准备开始远程工作'),
                    action: sunshineUnavailable
                      ? t('Retry picture connection', '重试画面连接')
                      : t('Connect to this Mac', '连接这台 Mac'),
                    run: launchRemoteStream,
                  };

  const dataStatus = !state.paired
    ? t('Companion pairing required', '等待伴侣配对')
    : !connected
      ? t('Companion reconnecting', '伴侣正在重连')
      : !confirmedPicture && !dataPaused
        ? t('Companion data connected', '伴侣数据已连接')
        : '';

  const entitlementTone = expired
    ? 'warning'
    : !connected || !state.paired || state.license.tier === 'unknown'
      ? 'warning'
      : 'success';

  const switchBlocked = deviceSwitchBlocked(state);
  useEffect(() => setShowDevices(false), [state.active_device_id]);

  return (
    <main className="sd-dashboard relative flex min-h-full flex-col bg-[var(--tone-bg)] text-[var(--tone-ink)]">
      <header className="sd-titlebar tone-vt-persist-header">
        <span className="inline-flex items-center gap-2 text-[14px] font-semibold tracking-[-0.01em] text-[var(--tone-ink)]">
          <Monitor size={16} strokeWidth={1.6} className="text-[var(--tone-ink)]" aria-hidden="true" />
          <span>SunDeck</span>
        </span>
        <ToneButton
          variant="ghost"
          size="icon-sm"
          onClick={openSettings}
          aria-label={t('Open Settings', '打开设置')}
          title={t('Settings', '设置')}
        >
          <Settings2 size={16} strokeWidth={1.6} aria-hidden="true" />
        </ToneButton>
      </header>

      <div className="mx-auto flex w-full max-w-[540px] flex-1 flex-col gap-3.5 px-7 py-6">
        {/* Prototype B: My devices + direct clickable host name opening Switch Mac dialog */}
        <div>
          <span className="block text-[12px] font-medium text-[var(--tone-ink-muted)]">
            {t('My devices', '我的设备')}
          </span>
          {state.paired_devices.length > 0 ? (
            <button
              type="button"
              onClick={() => setShowDevices(true)}
              aria-haspopup="dialog"
              aria-expanded={showDevices}
              className="sd-plain-trigger tone-focus sd-pressable mt-1 max-w-full gap-1.5 rounded-[var(--tone-radius-md)] py-0.5 pr-1.5 hover:opacity-80"
            >
              <h1 className="break-words text-[22px] leading-[1.28] font-semibold tracking-[-0.024em] text-[var(--tone-ink)]">
                {name}
              </h1>
              <ChevronRight size={18} strokeWidth={1.75} className="shrink-0 text-[var(--tone-ink-muted)]" aria-hidden="true" />
            </button>
          ) : (
            <h1 className="mt-1 break-words text-[22px] leading-[1.28] font-semibold tracking-[-0.024em] text-[var(--tone-ink)]">
              {name}
            </h1>
          )}
        </div>

        {/* Prototype B Hero Task Card — Tone Pure Ink × Radix Sand */}
        <section aria-labelledby="dashboard-task" className="sd-surface p-6">
          <div className="mb-4 inline-flex size-9 items-center justify-center rounded-[var(--tone-radius-md)] border border-[var(--tone-border)] bg-[var(--tone-bg-subtle)] text-[var(--tone-ink)]">
            {expired ? (
              <LockKeyhole size={18} strokeWidth={1.6} aria-hidden="true" />
            ) : (
              <Monitor size={18} strokeWidth={1.6} aria-hidden="true" />
            )}
          </div>

          <h2
            id="dashboard-task"
            className="text-[20px] leading-[1.3] font-semibold tracking-[-0.02em] text-[var(--tone-ink)]"
          >
            {task.title}
          </h2>

          <p className="tone-tabular mt-1.5 text-[13px] leading-relaxed text-[var(--tone-ink-secondary)]">
            {confirmedPicture ? (
              <>
                {routeLabel(setup.active_stream_route, setup.active_stream_route_tier)}
                {setup.active_stream_target_hz
                  ? t(` · Target ${setup.active_stream_target_hz} Hz`, ` · 目标 ${setup.active_stream_target_hz} Hz`)
                  : ''}
              </>
            ) : (
              <>
                {t('Companion route', '伴侣连接路径')} ·{' '}
                {routeLabel(connected ? state.connection_route : 'unknown', state.route_tier)}
              </>
            )}
          </p>

          {!confirmedPicture && setup.active_stream_route && (
            <p className="tone-tabular mt-1 text-[13px] text-[var(--tone-ink-secondary)]">
              {t('Picture route to verify', '待核对的画面路径')} ·{' '}
              {routeLabel(setup.active_stream_route, setup.active_stream_route_tier)}
              {setup.active_stream_target_hz
                ? t(` · Target ${setup.active_stream_target_hz} Hz`, ` · 目标 ${setup.active_stream_target_hz} Hz`)
                : ''}
            </p>
          )}

          {dataStatus && (
            <p role="status" className="mt-1 text-[13px] text-[var(--tone-ink-muted)]">
              {dataStatus}
            </p>
          )}

          {reclaimed && (
            <p className="mt-1.5 text-[13px] leading-relaxed text-[var(--tone-warning-ink)]">
              {t(
                'Data access stopped. Check the picture in Moonlight. Use Alt+Tab to find the matching window and disconnect there if needed.',
                '数据已停止。请按 Alt+Tab 核对对应的 Moonlight 窗口，必要时在该窗口手动断开。',
              )}
            </p>
          )}

          {expired && confirmedPicture && (
            <p className="mt-1.5 text-[13px] text-[var(--tone-ink-secondary)]">
              {t('Trial ended. Your current picture can continue.', '试用已结束，当前画面可以继续。')}
            </p>
          )}

          <div className="mt-5 flex flex-wrap items-center gap-2">
            <ToneButton
              variant="primary"
              disabled={setup.stream_launching || state.device_changing}
              onClick={task.run}
            >
              {expired ? (
                <LockKeyhole size={15} aria-hidden="true" />
              ) : (
                <Monitor size={15} aria-hidden="true" />
              )}
              <span>{setup.stream_launching ? t('Connecting…', '正在连接…') : task.action}</span>
            </ToneButton>

            {(reclaimed || (uncertainPicture && !confirmedPicture)) &&
              connected &&
              !mismatch &&
              !setup.stream_launching &&
              !state.moonlight_streaming &&
              ((expired && (!dataPaused || reclaimed)) || (!dataPaused && state.moonlight_installed)) && (
                <ToneButton variant="secondary" onClick={expired ? openLicense : launchRemoteStream}>
                  {expired ? t('Activate this Mac', '激活这台 Mac') : t('Connect again', '再次连接')}
                </ToneButton>
              )}
          </div>

          {state.last_error && (
            <p className="mt-3 text-[13px] text-[var(--tone-danger-ink)]" role="status">
              {state.last_error}
            </p>
          )}

          {showRefreshHint && (
            <p
              role="status"
              className="mt-3 rounded-[var(--tone-radius-md)] border border-[var(--tone-border)] bg-[var(--tone-bg-subtle)] px-3 py-2 text-[12px] leading-relaxed text-[var(--tone-ink-secondary)]"
            >
              {t(
                `Your display supports ${maxHz} Hz but is currently running at ${currentHz} Hz. Switching to ${maxHz} Hz in Windows Display Settings reduces perceived cursor latency.`,
                `当前屏幕支持 ${maxHz} Hz，但当前运行在 ${currentHz} Hz。在 Windows 显示设置中切换至 ${maxHz} Hz 可进一步降低光标体感延迟。`,
              )}
            </p>
          )}

          {state.paired && (
            <div className="mt-5 border-t border-[var(--tone-border)] pt-3.5">
              <button
                type="button"
                aria-expanded={showDetails}
                onClick={() => setShowDetails((prev) => !prev)}
                className="sd-plain-trigger tone-focus gap-1.5 rounded-[var(--tone-radius-sm)] text-[13px] font-medium text-[var(--tone-ink-secondary)] hover:text-[var(--tone-ink)]"
              >
                <span>{t('Connection details', '连接详情')}</span>
                <ChevronDown
                  size={14}
                  aria-hidden="true"
                  className={`transition-transform duration-[160ms] ${showDetails ? 'rotate-180' : ''}`}
                />
              </button>
              <div
                className="grid transition-[grid-template-rows] duration-[160ms] ease-[var(--tone-ease-out)]"
                style={{ gridTemplateRows: showDetails ? '1fr' : '0fr' }}
              >
                <div className="overflow-hidden">
                  <p className="pt-2 text-[13px] text-[var(--tone-ink-secondary)]">
                    {t('Companion round-trip time', '伴侣往返延迟')} ·{' '}
                    <span className="tone-tabular whitespace-nowrap">
                      {connected && state.rtt_ms !== null ? `${state.rtt_ms} ms` : t('Unknown', '未知')}
                    </span>
                  </p>
                </div>
              </div>
            </div>
          )}
        </section>

        {/* Prototype B: Single Shared Files row */}
        <section
          aria-labelledby="dashboard-files"
          className="sd-surface flex items-center justify-between gap-3 px-4 py-3.5"
        >
          <div className="min-w-0">
            <h2 id="dashboard-files" className="text-[14px] font-semibold text-[var(--tone-ink)]">
              {t('Shared files', '共享文件')}
            </h2>
            <p className="mt-0.5 break-words text-[13px] text-[var(--tone-ink-secondary)]">
              {connected
                ? state.shared_folder_name ?? t('Shared folder unavailable', '共享目录暂不可用')
                : t('Check the companion connection', '检查伴侣连接')}
            </p>
          </div>
          <ToneButton
            variant="secondary"
            size="sm"
            disabled={!state.file_transfers_ready}
            onClick={openFileTransfers}
          >
            <ArrowLeftRight size={15} aria-hidden="true" />
            <span>{t('File transfers', '文件传输')}</span>
            {tasks > 0 && (
              <span className="tone-tabular inline-flex min-w-5 items-center justify-center rounded-[var(--tone-radius-pill)] bg-[var(--tone-primary)] px-1.5 py-0.5 text-[12px] font-medium text-[var(--tone-ink-on-primary)]">
                {tasks}
              </span>
            )}
          </ToneButton>
        </section>

        {/* Entitlement Badge Row */}
        <div className="flex flex-wrap items-center gap-2.5 pt-0.5">
          <ToneBadge
            tone={entitlementTone}
            size="md"
            icon={
              entitlementTone === 'success' ? (
                <CheckCircle2 size={14} strokeWidth={1.5} />
              ) : (
                <AlertTriangle size={14} strokeWidth={1.5} />
              )
            }
          >
            {hostEntitlementLabel(state, t)}
          </ToneBadge>
          {expired && confirmedPicture && (
            <ToneButton variant="secondary" size="sm" onClick={openLicense}>
              {t('Activate this Mac', '激活这台 Mac')}
            </ToneButton>
          )}
          {expiry && (
            <span className="tone-tabular whitespace-nowrap text-[13px] text-[var(--tone-ink-muted)]">
              {expired ? t(`Ended ${expiry}`, `已于 ${expiry} 到期`) : t(`Expires ${expiry}`, `到期日 ${expiry}`)}
            </span>
          )}
        </div>

        {expired && !uncertainPicture && !reclaimed && (
          <div className="mt-auto pt-4 text-center">
            <ToneButton
              variant="link"
              size="sm"
              onClick={openMoonlight}
              disabled={!state.moonlight_installed}
            >
              {t('Connect directly in Moonlight', '使用 Moonlight 原有连接')}
            </ToneButton>
          </div>
        )}
      </div>

      {/* Prototype B: Switch Mac Modal Dialog */}
      <ToneDialog
        open={showDevices}
        onClose={() => setShowDevices(false)}
        title={t('Switch Mac', '切换 Mac')}
        closeLabel={t('Close', '关闭')}
        maxWidth="24rem"
      >
        <div className="space-y-1.5">
          {state.paired_devices.map((device) => {
            const current = device.id === state.active_device_id;
            return (
              <ToneButton
                key={device.id}
                variant={current ? 'secondary' : 'ghost'}
                disabled={current || state.device_changing || switchBlocked}
                onClick={() => selectDevice(device.id)}
                className="w-full justify-between"
              >
                <span className="min-w-0 flex-1 truncate">
                  {formatMacDisplayName(device.name, lang)}
                </span>
                <span className="shrink-0 font-mono text-[12px] text-[var(--tone-ink-muted)]">
                  · {device.id.slice(-8)}
                </span>
                {current && <Check size={16} className="shrink-0 text-[var(--tone-ink)]" aria-hidden="true" />}
              </ToneButton>
            );
          })}
        </div>
        {state.last_error && <p role="status">{state.last_error}</p>}
        {switchBlocked && !state.last_error && (
          <p className="text-[13px] text-[var(--tone-ink-muted)]">
            {t(
              'Finish active streams or file transfers before switching.',
              '有活动串流或传输时，请先结束再切换。',
            )}
          </p>
        )}
      </ToneDialog>
    </main>
  );
}
