import { useEffect, useState } from 'react';
import {
  CheckCircle2, Copy, ExternalLink, Globe, Laptop,
  LoaderCircle, Monitor, RefreshCw, ShieldCheck, Wifi,
} from 'lucide-react';
import type { DiscoveredLanMac, SundeckState } from '../bridge';
import {
  completeOnboarding, launchRemoteStream, openExternalUrl, pairManual, pairWithUri,
  scanMacs, skipOnboardingForNow, startMoonlightInstall, startTailscaleInstall,
} from '../bridge';

interface OnboardingWizardProps {
  state: SundeckState;
}

function isTailscaleUriHost(uri: string): boolean {
  const match = uri.match(/host=([^&]+)/i);
  if (!match) return false;
  const host = decodeURIComponent(match[1]).replace(/^\[|\]$/g, '').toLowerCase();
  if (host.startsWith('fd7a:115c:a1e0:')) return true;
  const parts = host.split('.').map(Number);
  return parts.length === 4 && parts[0] === 100 && parts[1] >= 64 && parts[1] <= 127;
}

export function OnboardingWizard({ state }: OnboardingWizardProps) {
  const setup = state.setup_status;
  const [showLocalSetup, setShowLocalSetup] = useState(
    !(state.moonlight_installed && setup.moonlight_preset_applied),
  );
  const [skipTailscaleInheritance, setSkipTailscaleInheritance] = useState(false);
  const [selectedMac, setSelectedMac] = useState<DiscoveredLanMac | null>(null);
  const [manualHost, setManualHost] = useState('');
  const [pin, setPin] = useState('');
  const [showUriInput, setShowUriInput] = useState(false);
  const [pairUri, setPairUri] = useState('');
  const [uriNeedsTailscaleHint, setUriNeedsTailscaleHint] = useState(false);
  const [copiedMacLink, setCopiedMacLink] = useState(false);

  const step1Ready = state.moonlight_installed && setup.moonlight_preset_applied;
  const pairingBusy = state.sync_state === 'pairing';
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
    if (step !== 1) scanMacs();
    if (step === 2) {
      const timer = window.setInterval(() => scanMacs(), 2500);
      return () => window.clearInterval(timer);
    }
    return undefined;
  }, [step]);

  useEffect(() => {
    if (!selectedMac && setup.discovered_lan_macs.length > 0) {
      setSelectedMac(setup.discovered_lan_macs[0]);
    }
  }, [setup.discovered_lan_macs, selectedMac]);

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

  const handlePairSelected = (host: string, port: number) => {
    if (!host || pin.length !== 6 || pairingBusy) return;
    pairManual(host, port, pin);
    setPin('');
  };

  const handlePairUri = () => {
    const trimmed = pairUri.trim();
    if (!trimmed) return;
    if (
      isTailscaleUriHost(trimmed) &&
      (setup.tailscale_three_state === 'not_installed' || setup.tailscale_three_state === 'needs_login')
    ) {
      setUriNeedsTailscaleHint(true);
      return;
    }
    setUriNeedsTailscaleHint(false);
    pairWithUri(trimmed);
    setPairUri('');
  };

  const tailscaleMac = setup.tailscale_matched_name || 'Mac';
  const tailscaleMessages = {
    not_installed: '安装官方 Tailscale 并登录与 Mac 相同的账号，即可扫描跨网设备。',
    needs_login: '请打开 Tailscale 并登录账号。',
    found_online: `${tailscaleMac} 上的 SunDeck 可通过 Tailscale 连接。`,
    mac_offline: `${tailscaleMac} 已安装 Tailscale，但尚未运行 SunDeck 或暂时无法连接。请在 Mac 上打开 SunDeck。`,
    no_mac: '当前 Tailscale 账号下无 Mac。请确认 Mac 和 Windows 登录同一个 Tailscale 网络。',
  };

  return (
    <div className="mx-auto flex max-w-xl flex-col gap-5 px-6 py-8">
      <div className="flex items-center justify-between">
        <div>
          <h1 className="text-lg font-semibold text-slate-100">欢迎使用 SunDeck</h1>
          <p className="mt-0.5 text-xs text-slate-400">只需 3 步，即可从 Windows 流畅控制你的 Mac</p>
        </div>
        <span className="tabular-nums text-xs text-slate-400">第 {step} / 3 步</span>
      </div>

      <div className="grid grid-cols-3 gap-1.5">
        {[1, 2, 3].map((idx) => (
          <div
            key={idx}
            className={`h-1 rounded-full ${idx <= step ? 'bg-blue-500' : 'bg-slate-700'}`}
          />
        ))}
      </div>

      {state.last_error && (
        <div className="rounded-xl border border-rose-500/30 bg-rose-500/10 px-4 py-3 text-xs text-rose-200">
            {state.last_error}
            {step === 2 && !state.paired && state.last_error_code === 'NETWORK_UNAVAILABLE' && (
              <p className="mt-1">如果启用了 TUN，可将这台 Mac 的地址设为直连后重试。</p>
            )}
        </div>
      )}

      {step === 1 && (
        <section className="space-y-4 rounded-2xl border border-slate-700/60 bg-slate-800/50 p-5">
          <div className="flex items-start gap-3">
            {step1Ready ? (
              <CheckCircle2 className="mt-0.5 shrink-0 text-emerald-400" size={20} />
            ) : (
              <LoaderCircle className="mt-0.5 shrink-0 animate-spin text-blue-400" size={20} />
            )}
            <div>
              <h2 className="text-sm font-semibold text-slate-100">
                {step1Ready ? '本机远程环境已优化就绪' : '正在自动优化远程流畅度与键位…'}
              </h2>
              <p className="mt-1 text-xs leading-relaxed text-slate-400">
                自动装配官方桌面串流组件，并备份原设置后写入低延迟全屏、鼠标直映与高刷适配参数。
              </p>
            </div>
          </div>

          <div className="space-y-2 rounded-xl bg-slate-900/55 p-3.5 text-xs">
            <div className="flex items-center justify-between">
              <span className="text-slate-300">远程画面客户端组件</span>
              <span className={state.moonlight_installed ? 'text-emerald-300' : 'text-amber-300'}>
                {state.moonlight_installed ? '已安装' : setup.moonlight_install_message || '准备中…'}
              </span>
            </div>
            <div className="flex items-center justify-between">
              <span className="text-slate-300">低延迟画面与键盘适配</span>
              <span className={setup.moonlight_preset_applied ? 'text-emerald-300' : 'text-slate-400'}>
                {setup.moonlight_preset_applied
                  ? `已就绪（${state.monitor_refresh_hz >= 120 ? '120Hz 高刷优先' : `${state.monitor_refresh_hz}Hz`}）`
                  : '等待组件就绪'}
              </span>
            </div>
            {setup.moonlight_backup_exists && (
              <p className="text-[11px] text-slate-500">已自动备份原设置，随时可在高级设置中一键还原。</p>
            )}
          </div>

          {!state.moonlight_installed && setup.moonlight_install_status === 'waiting_browser' && (
            <div className="space-y-2 rounded-xl border border-amber-500/30 bg-amber-500/10 p-3.5 text-xs text-amber-100">
              <p>{setup.moonlight_install_message}</p>
              <div className="flex flex-wrap gap-2">
                <button
                  type="button"
                  onClick={() => openExternalUrl('https://github.com/moonlight-stream/moonlight-qt/releases/latest')}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-3 py-1.5 text-xs font-medium text-white hover:bg-blue-500"
                >
                  <ExternalLink size={12} />打开官方下载页
                </button>
                <button
                  type="button"
                  onClick={startMoonlightInstall}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-slate-700 px-3 py-1.5 text-xs text-slate-200 hover:bg-slate-600"
                >
                  <RefreshCw size={12} />重试自动安装
                </button>
              </div>
            </div>
          )}

          <div className="flex items-center justify-between pt-2">
            <button
              type="button"
              onClick={skipOnboardingForNow}
              className="text-xs text-slate-400 hover:text-slate-200"
            >
              跳过向导
            </button>
            <button
              type="button"
              disabled={!step1Ready}
              onClick={() => setShowLocalSetup(false)}
              className="rounded-lg bg-blue-600 px-4 py-2 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50"
            >
              下一步：寻找你的 Mac
            </button>
          </div>
        </section>
      )}

      {step === 2 && (
        <section className="space-y-4 rounded-2xl border border-slate-700/60 bg-slate-800/50 p-5">
          <div>
            <h2 className="text-sm font-semibold text-slate-100">寻找你的 Mac</h2>
            <p className="mt-1 text-xs text-slate-400">
              建议先在 Mac 上打开 SunDeck；若 Mac 暂不在身边，也可以先完成本机准备，稍后再配对。
            </p>
          </div>

          {state.paired && !pairedHostReady && (
            <div className="rounded-xl bg-slate-900/55 p-4 text-xs text-slate-300" role="status">
              {state.sync_state !== 'connected'
                ? '正在等待 Mac 上的 SunDeck 重新连接。'
                : setup.sunshine_reachable === false
                  ? 'Mac 上的 SunDeck 已连接。请启动 Sunshine 以恢复远程画面。'
                  : '正在检查 Mac 上的 Sunshine 是否可用…'}
              <p className="mt-1 text-slate-400">已保存配对，服务恢复后会自动继续。</p>
            </div>
          )}

          {needTailscaleInheritance && (
            <div className="space-y-3 rounded-xl border border-blue-500/30 bg-blue-500/10 p-4 text-xs">
              <div className="flex items-start gap-2.5">
                <Globe className="mt-0.5 shrink-0 text-blue-300" size={16} />
                <div>
                  <p className="font-medium text-slate-100">你的 Mac 已开启外出远程，现在顺手为这台电脑开启跨网通道吗？</p>
                  <p className="mt-1 text-slate-300">开启后无论在家同一 Wi-Fi 还是在公司/外出，都能直接连回这台 Mac。</p>
                </div>
              </div>
              <div className="flex gap-2">
                <button
                  type="button"
                  onClick={startTailscaleInstall}
                  className="rounded-lg bg-blue-600 px-3 py-1.5 font-medium text-white hover:bg-blue-500"
                >
                  一键开启
                </button>
                <button
                  type="button"
                  onClick={() => setSkipTailscaleInheritance(true)}
                  className="rounded-lg bg-slate-700 px-3 py-1.5 text-slate-200 hover:bg-slate-600"
                >
                  稍后在设置中开启
                </button>
              </div>
            </div>
          )}

          {!state.paired && (setup.discovered_lan_macs.length > 0 || setup.tailscale_three_state === 'found_online') && (
            <div className="space-y-3 rounded-xl border border-emerald-500/30 bg-emerald-500/10 p-4">
              <div className="flex items-center gap-2 text-xs font-medium text-emerald-200">
                <Wifi size={14} />已发现 Mac
              </div>

              <div className="space-y-1.5">
                {setup.discovered_lan_macs.map((mac) => {
                  const active = selectedMac?.host === mac.host;
                  return (
                    <button
                      key={`${mac.server_name}-${mac.host}`}
                      type="button"
                      onClick={() => setSelectedMac(mac)}
                      className={`flex w-full items-center justify-between rounded-lg border px-3 py-2 text-left text-xs ${
                        active
                          ? 'border-blue-400 bg-blue-500/15 text-slate-100'
                          : 'border-slate-700 bg-slate-900/60 text-slate-300'
                      }`}
                    >
                      <span className="flex items-center gap-2 font-medium">
                        <Laptop size={14} />{mac.server_name}
                      </span>
                      <span className="text-[11px] text-emerald-300">局域网发现</span>
                    </button>
                  );
                })}
                {setup.tailscale_three_state === 'found_online' && setup.tailscale_matched_host && (
                  <button
                    type="button"
                    onClick={() =>
                      setSelectedMac({
                        server_name: setup.tailscale_matched_name || '我的 Mac',
                        host: setup.tailscale_matched_host,
                        port: 48100,
                        fp_prefix: '',
                      })
                    }
                    className={`flex w-full items-center justify-between rounded-lg border px-3 py-2 text-left text-xs ${
                      selectedMac?.host === setup.tailscale_matched_host
                        ? 'border-blue-400 bg-blue-500/15 text-slate-100'
                        : 'border-slate-700 bg-slate-900/60 text-slate-300'
                    }`}
                  >
                    <span className="flex items-center gap-2 font-medium">
                      <Globe size={14} />{setup.tailscale_matched_name || 'Mac'}
                    </span>
                    <span className="text-[11px] text-blue-300">远程加速通道</span>
                  </button>
                )}
              </div>

              <div className="flex items-center gap-2.5 pt-1">
                <input
                  type="password"
                  inputMode="numeric"
                  maxLength={6}
                  value={pin}
                  onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))}
                  placeholder="输入 Mac 上显示的 6 位配对码"
                  className="flex-1 rounded-lg border border-slate-600 bg-slate-900/80 px-3 py-2 text-center font-mono text-sm tracking-widest text-slate-100 outline-none focus:border-blue-400"
                />
                <button
                  type="button"
                  disabled={pin.length !== 6 || pairingBusy || !selectedMac}
                  onClick={() => {
                    if (selectedMac) handlePairSelected(selectedMac.host, selectedMac.port);
                  }}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-4 py-2 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50"
                >
                  {pairingBusy ? <LoaderCircle size={13} className="animate-spin" /> : <ShieldCheck size={13} />}
                  完成配对
                </button>
              </div>
            </div>
          )}

          {!state.paired && setup.discovered_lan_macs.length === 0 && setup.tailscale_three_state !== 'found_online' && (
            <div className="space-y-3 rounded-xl bg-slate-900/55 p-4 text-xs">
              <div className="flex items-center justify-between gap-2">
                <span className="flex items-center gap-2 text-slate-200">
                  <LoaderCircle size={14} className="animate-spin text-blue-400" />
                  正在搜索同一 Wi-Fi 下的 Mac…
                </span>
                <button
                  type="button"
                  onClick={handleCopyMacDownload}
                  className="inline-flex items-center gap-1 rounded-md bg-slate-800 px-2.5 py-1 text-[11px] text-blue-300 hover:bg-slate-700"
                >
                  <Copy size={11} />{copiedMacLink ? '已复制 Mac 下载链接' : '复制 Mac 下载链接'}
                </button>
              </div>

            </div>
          )}

          {!state.paired && (
              <div className="space-y-2 rounded-xl bg-slate-900/55 p-4 text-xs">
                <button
                  type="button"
                  onClick={() => setShowUriInput((v) => !v)}
                  className="flex w-full items-center justify-between rounded-lg bg-slate-800/80 px-3 py-2 text-left text-slate-200 hover:bg-slate-700/70"
                >
                  <span>用 Mac 地址或一键配对口令连接</span>
                  <span className="text-[11px] text-slate-400">{showUriInput ? '收起' : '展开'}</span>
                </button>

                {showUriInput && (
                  <div className="space-y-2 rounded-lg border border-slate-700 bg-slate-900/70 p-3">
                    <textarea
                      rows={2}
                      value={pairUri}
                      onChange={(e) => setPairUri(e.target.value)}
                      placeholder="粘贴 Mac 上复制的一键配对口令"
                      className="w-full resize-none rounded-lg border border-slate-600 bg-slate-950/70 p-2 font-mono text-[11px] text-slate-200 outline-none focus:border-blue-400"
                    />
                    {uriNeedsTailscaleHint && (
                      <div className="space-y-2 rounded-lg bg-amber-500/10 p-2.5 text-[11px] text-amber-200">
                        <p>检测到这是一个跨网加速口令，本机需要先启用 Tailscale 加密通道才能连上。</p>
                        <button
                          type="button"
                          onClick={startTailscaleInstall}
                          className="rounded bg-blue-600 px-2.5 py-1 font-medium text-white"
                        >
                          一键安装/登录 Tailscale
                        </button>
                      </div>
                    )}
                    <div>
                      <button
                        type="button"
                        disabled={!pairUri.trim() || pairingBusy}
                        onClick={handlePairUri}
                        className="rounded-lg bg-blue-600 px-3 py-1.5 font-medium text-white hover:bg-blue-500 disabled:opacity-50"
                      >
                        配对这台 Mac
                      </button>
                    </div>
                    <form className="space-y-2 border-t border-slate-700 pt-2"
                      onSubmit={(e) => { e.preventDefault(); handlePairSelected(manualHost.trim(), 0); }}>
                      <input
                        value={manualHost}
                        onChange={(e) => setManualHost(e.target.value)}
                        placeholder="Mac IP 地址或主机名"
                        aria-label="Mac 地址"
                        className="w-full rounded-lg border border-slate-600 bg-slate-950/70 px-2.5 py-1.5 text-slate-200"
                      />
                      <div className="flex gap-2">
                        <input
                          type="password"
                          inputMode="numeric"
                          maxLength={6}
                          value={pin}
                          onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))}
                          placeholder="6 位配对码"
                          aria-label="手动连接配对码"
                          className="min-w-0 flex-1 rounded-lg border border-slate-600 bg-slate-950/70 px-2.5 py-1.5 text-slate-200"
                        />
                        <button type="submit" disabled={!manualHost.trim() || pin.length !== 6 || pairingBusy}
                          className="rounded-lg bg-blue-600 px-3 py-1.5 font-medium text-white disabled:opacity-50">
                          按地址配对
                        </button>
                      </div>
                    </form>
                  </div>
                )}
              </div>
          )}

          <div className="flex items-center justify-between pt-2">
            <button
              type="button"
              onClick={() => setShowLocalSetup(true)}
              className="text-xs text-slate-400 hover:text-slate-200"
            >
              上一步
            </button>
            <button
              type="button"
              onClick={skipOnboardingForNow}
              className="rounded-lg border border-slate-600 px-3.5 py-2 text-xs text-slate-200 hover:bg-slate-700/60"
            >
              先完成本机准备，稍后再配对
            </button>
          </div>
        </section>
      )}

      {step === 3 && (
        <section className="space-y-4 rounded-2xl border border-slate-700/60 bg-slate-800/50 p-5">
          <div className="flex items-start gap-3">
            <CheckCircle2 className="mt-0.5 shrink-0 text-emerald-400" size={20} />
            <div>
              <h2 className="text-sm font-semibold text-slate-100">一切准备就绪！</h2>
              <p className="mt-1 text-xs leading-relaxed text-slate-400">
                进入全屏远程桌面后，把鼠标移至屏幕<strong className="text-slate-200">右上角微弱竖条</strong>，即可呼出悬浮控制坞调节清晰度、切换键位、收发文件或一键切回 Windows。
              </p>
              <p className="mt-1 text-xs text-slate-400">
                若 Moonlight 捕获了鼠标，按 Ctrl+Alt+Shift+Z 释放，再操作控制坞。
              </p>
            </div>
          </div>

          <div className="rounded-xl bg-slate-900/55 p-4 text-xs text-slate-300">
            <div className="flex items-center justify-between">
              <span>已配对 Mac</span>
              <span className="font-medium text-slate-100">{state.server_name || 'Mac'}</span>
            </div>
            <div className="mt-2 flex items-center justify-between">
              <span>连接方式</span>
              <span className="text-emerald-300">
                {state.connection_route === 'lan' ? '局域网直连（超低延迟）' : '远程加速通道'}
              </span>
            </div>
          </div>

          <div className="flex items-center justify-between pt-2">
            <button
              type="button"
              onClick={completeOnboarding}
              className="text-xs text-slate-400 hover:text-slate-200"
            >
              进入主控台
            </button>
            <button
              type="button"
              disabled={setup.stream_launching}
              onClick={() => {
                completeOnboarding();
                launchRemoteStream();
              }}
              className="inline-flex items-center gap-2 rounded-lg bg-blue-600 px-5 py-2.5 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50"
            >
              <Monitor size={14} />立即连接我的 Mac
            </button>
          </div>
        </section>
      )}

      {step !== 1 && (
        <section className="space-y-2.5 rounded-2xl border border-slate-700/60 bg-slate-800/50 px-5 py-4 text-xs">
          <div className="flex items-center justify-between gap-3">
            <h2 className="flex items-center gap-2 text-sm font-semibold text-slate-100">
              <Globe size={15} />Tailscale 跨网扫描
            </h2>
            <button
              type="button"
              onClick={scanMacs}
              disabled={setup.tailscale_scan_in_progress}
              className="inline-flex items-center gap-1.5 rounded-lg bg-slate-700 px-3 py-1.5 text-slate-200 hover:bg-slate-600 disabled:opacity-50"
            >
              <RefreshCw size={13} className={setup.tailscale_scan_in_progress ? 'animate-spin' : undefined} />
              重新扫描
            </button>
          </div>
          <p className="text-slate-300" role="status">
            {setup.tailscale_three_state === null
              ? '正在扫描 Tailscale 网络…'
              : tailscaleMessages[setup.tailscale_three_state]}
          </p>
          {(setup.tailscale_three_state === 'not_installed' || setup.tailscale_three_state === 'needs_login') && (
            <button
              type="button"
              onClick={startTailscaleInstall}
              className="rounded-lg bg-blue-600 px-3 py-1.5 font-medium text-white hover:bg-blue-500"
            >
              {setup.tailscale_three_state === 'not_installed' ? '安装 Tailscale' : '打开 Tailscale'}
            </button>
          )}
        </section>
      )}
    </div>
  );
}
