import { useEffect, useMemo, useState } from 'react';
import {
  ArrowDown, Check, ChevronDown, ChevronRight, Clipboard, FileUp, FolderOpen, KeyRound, Keyboard, Link2,
  ListChecks, LoaderCircle, Moon, Monitor, MonitorCheck, RefreshCw, ShieldCheck, Trash2, Unplug, UploadCloud, X,
} from 'lucide-react';
import {
  browserPreviewState, cancelDownload, chooseFiles, chooseMoonlightPath, clearLicense, importLicense,
  isInsideWebView, launchRemoteStream, onState, openInboxFolder, openReceivedFile, pairManual, pairWithUri,
  reconnectRemoteStream, refreshStatus, reopenOnboarding, requestState, restoreMoonlightBackup,
  returnToRemote, sendDroppedFiles, setAdvancedStreamOptions, setClipboardPaused, setDockEnabled,
  setHotkey, setQualityPreset, unpair, type HotkeyState, type SundeckState,
} from './bridge';
import { hasDroppedDirectory } from './dock/dockHelpers';
import { OnboardingWizard } from './onboarding/OnboardingWizard';

const emptyState: SundeckState = {
  ...browserPreviewState,
  paired: false,
  server_name: '',
  host: '',
  cert_sha256: '',
  client_id: '',
  sync_state: 'disconnected',
  rtt_ms: null,
  moonlight_focused: false,
  moonlight_running: false,
  moonlight_minimized: false,
  moonlight_installed: false,
  moonlight_path: '',
  moonlight_optimized: false,
  last_clipboard: null,
  downloads: [],
  remote_state: null,
  remote_control_feedback: null,
};

function Toggle({ checked, onChange, label }: { checked: boolean; onChange: (value: boolean) => void; label: string }) {
  return (
    <button type="button" role="switch" aria-checked={checked} aria-label={label} onClick={() => onChange(!checked)}
      className={`relative h-7 w-13 shrink-0 rounded-full transition-colors ${checked ? 'bg-blue-500' : 'bg-slate-600'}`}>
      <span className={`absolute top-1 size-5 rounded-full bg-white shadow transition-transform ${checked ? 'translate-x-7' : 'translate-x-1'}`} />
    </button>
  );
}

function Badge({ connected, children }: { connected: boolean; children: React.ReactNode }) {
  return <span className={`inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs ${connected ? 'bg-emerald-500/10 text-emerald-300' : 'bg-slate-700/60 text-slate-400'}`}>
    <span className={`size-1.5 rounded-full ${connected ? 'bg-emerald-400' : 'bg-slate-500'}`} />{children}
  </span>;
}

function Card({ title, icon, right, children }: { title: string; icon: React.ReactNode; right?: React.ReactNode; children: React.ReactNode }) {
  return <section className="rounded-2xl border border-slate-700/60 bg-slate-800/45 p-5 shadow-xl shadow-black/10">
    <div className="mb-4 flex items-center justify-between gap-3">
      <h2 className="flex items-center gap-2 text-sm font-semibold text-slate-200">{icon}{title}</h2>
      {right}
    </div>
    {children}
  </section>;
}

const formatBytes = (bytes: number) => {
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(1)} MiB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
  return `${bytes} B`;
};

const connectionLabels: Record<string, string> = {
  connected: '已安全连接', connecting: '正在连接', reconnecting: '等待重连', pairing: '正在配对', paired: '配对成功',
};
const connectionLabel = (state: string) => connectionLabels[state] ?? '未连接';

function licenseBadgeLabel(state: SundeckState): string {
  const lic = state.license;
  if (lic.status === 'valid' && lic.tier === 'pro') {
    return lic.perpetual ? 'Pro 买断永久' : 'Pro 限时有效';
  }
  if (lic.status === 'expired') return '授权已过期 (Free)';
  if (lic.status === 'invalid_signature') return '签名无效 (Free)';
  return lic.strict_gate_enforced ? 'Free 基础版' : 'Free（预览模式全开）';
}

export default function App() {
  const inWebView = useMemo(isInsideWebView, []);
  const [state, setState] = useState<SundeckState>(inWebView ? emptyState : browserPreviewState);
  const [mode, setMode] = useState<'uri' | 'manual'>('uri');
  const [uri, setUri] = useState('');
  const [hostName, setHostName] = useState('');
  const [port, setPort] = useState(48100);
  const [pin, setPin] = useState('');
  const [licenseInput, setLicenseInput] = useState('');
  const [showAdvancedDiagnostics, setShowAdvancedDiagnostics] = useState(false);
  const [folderDropWarning, setFolderDropWarning] = useState(false);
  const [capturing, setCapturing] = useState(false);
  const [draft, setDraft] = useState<Omit<HotkeyState, 'label'>>({
    enabled: false, ctrl: true, alt: true, shift: false, win: false, key: 'U',
  });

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
  const fingerprint = state.cert_sha256 ? `${state.cert_sha256.slice(0, 12)}…${state.cert_sha256.slice(-8)}` : '—';

  if (!state.onboarding_completed) {
    return (
      <main className="min-h-full bg-[radial-gradient(ellipse_at_top,#142441_0%,#0b1220_48%)] text-slate-100">
        {!inWebView && (
          <div className="mx-auto max-w-xl px-6 pt-4">
            <div className="rounded-xl border border-amber-500/30 bg-amber-500/10 px-4 py-2 text-xs text-amber-200">
              普通浏览器预览模式；请从 SunDeck 托盘打开窗口以控制真实服务。
            </div>
          </div>
        )}
        <OnboardingWizard state={state} />
      </main>
    );
  }

  return <main className="min-h-full bg-[radial-gradient(ellipse_at_top,#142441_0%,#0b1220_48%)] text-slate-100">
    <div className="mx-auto flex max-w-4xl flex-col gap-5 px-7 py-8">
      <header className="mb-2 flex items-start justify-between">
        <div className="flex items-center gap-3">
          <div className="flex size-11 items-center justify-center rounded-2xl bg-gradient-to-b from-blue-500 to-blue-700 shadow-lg shadow-blue-950/40"><Moon size={22} /></div>
          <div>
            <h1 className="text-xl font-bold tracking-tight">SunDeck</h1>
            <p className="mt-0.5 text-xs text-slate-400">
              {state.paired
                ? `${state.server_name} · ${state.connection_route === 'lan' ? '局域网直连' : '远程加速'}${state.rtt_ms ? ` · ${state.rtt_ms}ms` : ''}`
                : 'Windows 同步伴侣 · 等待配对 Mac'}
            </p>
          </div>
        </div>
        <div className="flex flex-col items-end gap-1.5">
          <div className="flex items-center gap-2">
            {state.moonlight_running && !state.moonlight_focused ? (
              <button
                type="button"
                onClick={returnToRemote}
                className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-3 py-1.5 text-xs font-medium text-white hover:bg-blue-500">
                <Monitor size={13} />回到远程画面
              </button>
            ) : state.paired && (
              <button
                type="button"
                disabled={state.setup_status.stream_launching}
                onClick={launchRemoteStream}
                className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-3 py-1.5 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50">
                <Monitor size={13} />{state.setup_status.stream_launching ? '正在连接…' : '连接我的 Mac'}
              </button>
            )}
            <Badge connected={connected}>{connectionLabel(state.sync_state)}</Badge>
          </div>
          <div className="flex items-center gap-1.5">
            <button
              type="button"
              onClick={reopenOnboarding}
              className="rounded-full bg-slate-800/80 px-2.5 py-1 text-[11px] text-slate-300 hover:bg-slate-700">
              重新运行引导
            </button>
            <Badge connected={isPro}>{licenseBadgeLabel(state)}</Badge>
            <Badge connected={state.paired}>{state.paired ? '严格证书 Pinning' : 'TOFU / 指纹预检'}</Badge>
          </div>
        </div>
      </header>

      {!inWebView && <div className="rounded-xl border border-amber-500/30 bg-amber-500/10 px-4 py-3 text-xs text-amber-200">普通浏览器预览模式；请从 SunDeck 托盘打开设置页以控制真实服务。</div>}
      {state.last_error && <div className="rounded-xl border border-rose-500/30 bg-rose-500/10 px-4 py-3 text-xs leading-relaxed text-rose-200"><span className="mr-2 font-mono text-rose-300">{state.last_error_code}</span>{state.last_error}</div>}

      <Card title="连接与画质场景" icon={<ListChecks size={17} className="text-blue-400" />}
        right={
          state.setup_status.reconnect_pending && (
            <button
              type="button"
              disabled={state.setup_status.stream_launching}
              onClick={reconnectRemoteStream}
              className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-2.5 py-1 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50">
              <RefreshCw size={12} />立即重连生效
            </button>
          )
        }>
        <div className="grid gap-3 sm:grid-cols-2">
          <button
            type="button"
            onClick={() => setQualityPreset('office')}
            className={`rounded-xl border p-3.5 text-left transition-colors ${state.quality_preset === 'office' ? 'border-blue-400 bg-blue-500/15' : 'border-slate-700/60 bg-slate-900/45'}`}>
            <div className="text-xs font-semibold text-slate-100">办公 / 写代码（文字超清晰）</div>
            <p className="mt-1 text-[11px] text-slate-400">
              {state.setup_status.yuv444_degraded_to_420
                ? '当前显卡已自动匹配高码率流畅高清模式，确保低延迟跟手。'
                : '优先锐利文字边缘与桌面清晰度，搭配高刷低延迟优化。'}
            </p>
          </button>
          <button
            type="button"
            onClick={() => setQualityPreset('smooth')}
            className={`rounded-xl border p-3.5 text-left transition-colors ${state.quality_preset === 'smooth' ? 'border-blue-400 bg-blue-500/15' : 'border-slate-700/60 bg-slate-900/45'}`}>
            <div className="text-xs font-semibold text-slate-100">影音 / 省流量（更流畅）</div>
            <p className="mt-1 text-[11px] text-slate-400">降低网络带宽占用，外出跨网或弱网环境下更顺滑。</p>
          </button>
        </div>
        <div className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-xl bg-slate-900/50 px-3.5 py-2.5 text-xs text-slate-300">
          <span>
            刷新率策略：{state.refresh_policy === 'auto_high'
              ? `自动对齐高刷（本机 ${state.monitor_refresh_hz >= 120 ? '120Hz' : `${state.monitor_refresh_hz}Hz`}）`
              : '锁定 60Hz'}
          </span>
          <div className="flex items-center gap-2">
            <button
              type="button"
              onClick={() => setAdvancedStreamOptions({
                vsync_override: state.vsync_override,
                frame_pacing_override: state.frame_pacing_override,
                refresh_policy: state.refresh_policy === 'auto_high' ? 'lock_60' : 'auto_high',
              })}
              className="rounded-lg bg-slate-800 px-2.5 py-1 text-[11px] text-slate-200 hover:bg-slate-700">
              切换为{state.refresh_policy === 'auto_high' ? '锁定 60Hz' : '自动高刷'}
            </button>
          </div>
        </div>
      </Card>

      <Card title="跨设备配对与连接" icon={<Link2 size={17} className="text-blue-400" />}>
        {state.paired ? <div className="space-y-4">
          <div className="grid gap-3 rounded-xl bg-slate-900/50 p-4 text-xs sm:grid-cols-2">
            <div><dt className="text-slate-500">服务器</dt><dd className="mt-1 font-medium text-slate-200">{state.server_name}</dd></div>
            <div><dt className="text-slate-500">地址</dt><dd className="mt-1 font-mono text-slate-300">{state.host.includes(':') ? `[${state.host}]` : state.host}:{state.port}</dd></div>
            <div className="sm:col-span-2"><dt className="text-slate-500">DER 证书 SHA-256</dt><dd className="mt-1 font-mono text-slate-300">{fingerprint}</dd></div>
          </div>
          <button type="button" onClick={unpair} className="inline-flex items-center gap-2 rounded-lg border border-rose-500/30 px-3 py-2 text-xs text-rose-300 hover:bg-rose-500/10"><Unplug size={14} />解除配对并撤销本设备</button>
        </div> : <div>
          <div className="mb-4 flex rounded-lg bg-slate-900/60 p-1 text-xs">
            <button type="button" onClick={() => setMode('uri')} className={`flex-1 rounded-md px-3 py-2 ${mode === 'uri' ? 'bg-blue-600 text-white' : 'text-slate-400'}`}>粘贴配对串</button>
            <button type="button" onClick={() => setMode('manual')} className={`flex-1 rounded-md px-3 py-2 ${mode === 'manual' ? 'bg-blue-600 text-white' : 'text-slate-400'}`}>手动 IP + PIN（TOFU）</button>
          </div>
          {mode === 'uri' ? <div className="space-y-3">
            <textarea value={uri} onChange={e => setUri(e.target.value)} rows={3} placeholder="sundeck://pair?host=...&port=48100&pin=......&fp=..." className="w-full resize-none rounded-xl border border-slate-600 bg-slate-900/70 p-3 font-mono text-xs text-slate-200 outline-none focus:border-blue-400" />
            <button type="button" disabled={!uri || pairing} onClick={() => { pairWithUri(uri); setUri(''); }} className="inline-flex items-center gap-2 rounded-lg bg-blue-600 px-4 py-2 text-xs font-medium hover:bg-blue-500 disabled:opacity-50">{pairing ? <LoaderCircle size={14} className="animate-spin" /> : <ChevronRight size={14} />}校验指纹并配对</button>
          </div> : <div className="space-y-3">
            <div className="grid grid-cols-[1fr_110px] gap-3">
              <input value={hostName} onChange={e => setHostName(e.target.value)} placeholder="Tailscale IP 或 [公网 IPv6]" className="rounded-lg border border-slate-600 bg-slate-900/70 px-3 py-2 text-xs outline-none focus:border-blue-400" />
              <input type="number" min={1} max={65535} value={port} onChange={e => setPort(Number(e.target.value))} className="rounded-lg border border-slate-600 bg-slate-900/70 px-3 py-2 text-xs outline-none focus:border-blue-400" />
            </div>
            <div className="flex items-center gap-3">
              <input type="password" inputMode="numeric" maxLength={6} value={pin} onChange={e => setPin(e.target.value.replace(/\D/g, ''))} placeholder="6 位 PIN" className="w-36 rounded-lg border border-slate-600 bg-slate-900/70 px-3 py-2 text-center font-mono tracking-widest outline-none focus:border-blue-400" />
              <button type="button" disabled={!hostName || pin.length !== 6 || pairing} onClick={() => { pairManual(hostName, port, pin); setPin(''); }} className="inline-flex items-center gap-2 rounded-lg bg-blue-600 px-4 py-2 text-xs font-medium hover:bg-blue-500 disabled:opacity-50"><ShieldCheck size={14} />静默 TOFU 并配对</button>
            </div>
          </div>}
          <p className="mt-3 text-[11px] leading-relaxed text-slate-500">配对串在 TLS 握手时强制校验指纹；手动方式仅在首次使用时信任，随后所有 HTTPS/WSS 请求均严格 Pinning。</p>
        </div>}
      </Card>

      <Card
        title="离线授权管理（Ed25519 + DPAPI · Free + Pro 买断）"
        icon={<KeyRound size={17} className="text-blue-400" />}
        right={
          state.paired && <button type="button" onClick={refreshStatus}
            className="inline-flex items-center gap-1.5 rounded-lg bg-slate-900/60 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-700/60">
            <RefreshCw size={12} />从 Mac 同步授权
          </button>
        }>
        <div className="space-y-4">
          <div className="grid gap-3 rounded-xl bg-slate-900/50 p-4 text-xs sm:grid-cols-3">
            <div><dt className="text-slate-500">当前等级</dt><dd className="mt-1 font-medium text-slate-200">{licenseBadgeLabel(state)}</dd></div>
            <div><dt className="text-slate-500">授权来源</dt><dd className="mt-1 text-slate-300">{state.license.source === 'mac_sync' ? 'Mac 端配对同步' : state.license.source === 'manual' ? 'Windows 本地导入' : '未导入'}</dd></div>
            <div><dt className="text-slate-500">License ID</dt><dd className="mt-1 truncate font-mono text-slate-300">{state.license.license_id ?? '—'}</dd></div>
          </div>

          <div className="flex flex-wrap gap-2">
            <Badge connected={state.license.capabilities.dynamic_hidpi}>动态 HiDPI 虚拟屏</Badge>
            <Badge connected={state.license.capabilities.uu_office_keymap}>UU 办公键位模式</Badge>
            <Badge connected={state.license.capabilities.clipboard_image}>图片剪贴板同步</Badge>
            <Badge connected={state.license.capabilities.file_upload}>4 GiB 文件直传</Badge>
            <Badge connected={state.license.capabilities.file_download}>Mac 文件直收</Badge>
          </div>

          <div className="space-y-2.5">
            <input
              value={licenseInput}
              onChange={e => setLicenseInput(e.target.value)}
              placeholder="手动导入 SUNDECK1.<payload_b64>.<sig_b64> 离线授权码"
              className="w-full rounded-xl border border-slate-600 bg-slate-900/70 px-3 py-2 font-mono text-xs text-slate-200 outline-none focus:border-blue-400"
            />
            <div className="flex flex-wrap items-center gap-2.5">
              <button type="button" disabled={!licenseInput.trim()}
                onClick={() => { importLicense(licenseInput); setLicenseInput(''); }}
                className="inline-flex items-center gap-1.5 rounded-lg bg-blue-600 px-3.5 py-2 text-xs font-medium text-white hover:bg-blue-500 disabled:opacity-50">
                <KeyRound size={13} />离线验签并加密缓存
              </button>
              {state.license.source !== 'none' && (
                <button type="button" onClick={clearLicense}
                  className="inline-flex items-center gap-1.5 rounded-lg border border-rose-500/30 px-3 py-2 text-xs text-rose-300 hover:bg-rose-500/10">
                  <Trash2 size={13} />清除本地授权
                </button>
              )}
            </div>
          </div>

          {state.license_feedback && (
            <div className={`rounded-xl border px-3.5 py-2.5 text-xs ${state.license_feedback.ok ? 'border-emerald-500/30 bg-emerald-500/10 text-emerald-200' : 'border-rose-500/30 bg-rose-500/10 text-rose-200'}`}>
              {state.license_feedback.message}
            </div>
          )}
        </div>
      </Card>

      <Card title="双向剪贴板同步" icon={<Clipboard size={17} className="text-blue-400" />}>
        <div className="flex items-center justify-between gap-4">
          <div><p className="text-sm font-medium">{state.clipboard_paused ? '同步已暂停' : '中文文本与截图双向同步'}</p><p className="mt-1 text-xs text-slate-500">图片经加密 Blob 引用传输；密码管理器隐私标记自动跳过。</p></div>
          <Toggle checked={!state.clipboard_paused} onChange={enabled => setClipboardPaused(!enabled)} label="启用双向剪贴板" />
        </div>
        <div className="mt-4 flex items-center gap-2 rounded-xl bg-slate-900/50 px-3 py-2.5 text-xs text-slate-400">
          {state.last_clipboard ? <><Check size={14} className="text-emerald-400" />{state.last_clipboard.direction === 'sent' ? '已发送' : '已接收'} {state.last_clipboard.mime} · {formatBytes(state.last_clipboard.size_bytes)} · {new Date(state.last_clipboard.timestamp * 1000).toLocaleTimeString()}</> : '暂无同步记录；此处不会显示剪贴板正文。'}
        </div>
      </Card>

      <Card title="双向文件传输" icon={<FileUp size={17} className="text-blue-400" />}
        right={
          <button type="button" onClick={openInboxFolder}
            className="inline-flex items-center gap-1.5 rounded-lg bg-slate-900/60 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-700/60">
            <FolderOpen size={12} />打开接收文件夹
          </button>
        }>
        <div className="mb-4 rounded-xl border border-blue-400/20 bg-blue-500/10 px-4 py-3 text-xs leading-relaxed text-blue-100">
          选择或拖入文件后会<strong className="font-semibold">立即发送到 Mac</strong>；Mac 端发来的文件会自动流式保存到本地 <span className="font-mono">SunDeckInbox</span> 并弹出右上角通知。
        </div>

        <div onDragOver={e => { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; }} onDrop={e => {
          e.preventDefault();
          const hasFolder = hasDroppedDirectory(e.dataTransfer);
          setFolderDropWarning(hasFolder);
          if (!hasFolder) sendDroppedFiles(Array.from(e.dataTransfer.files));
        }}
          className="rounded-2xl border border-dashed border-blue-400/40 bg-blue-500/5 px-5 py-6 text-center transition-colors hover:border-blue-300/70 hover:bg-blue-500/10">
          <span className="inline-flex rounded-full bg-blue-500/15 px-2.5 py-1 text-[11px] font-medium text-blue-300">方式 1 · 在主控台拖放或选择</span>
          <UploadCloud className="mx-auto mt-3 text-blue-400" size={28} />
          <p className="mt-3 text-sm font-medium">从文件资源管理器把文件拖进这个虚线框，然后松开鼠标</p>
          <p className="mx-auto mt-2 max-w-lg text-xs leading-relaxed text-slate-400">可同时拖入多个文件。若不方便拖放，点击下面按钮，在系统文件选择框中选择文件后也会立即上传。</p>
          <button type="button" onClick={chooseFiles} className="mt-4 inline-flex items-center gap-2 rounded-lg bg-blue-600 px-4 py-2 text-xs font-medium text-white hover:bg-blue-500"><FolderOpen size={14} />选择文件并立即上传</button>
        </div>
        {folderDropWarning && (
          <div className="mt-2 rounded-lg border border-amber-500/20 bg-amber-500/10 px-3 py-2 text-xs text-amber-200">
            暂不支持直接发送文件夹，请先压缩为 ZIP 后传输
          </div>
        )}

        <div className="mt-4 rounded-xl border border-slate-700/60 bg-slate-900/45 p-4">
          <div className="flex items-start justify-between gap-4">
            <div><span className="text-[11px] font-medium text-blue-300">方式 2 · 右上角悬浮控制坞</span><p className="mt-1 text-sm font-medium">远程会话期间随时调节清晰度、键位、互传文件并一键回 Win</p></div>
            <Toggle checked={state.dock_enabled} onChange={setDockEnabled} label="远程时启用右上角悬浮控制坞" />
          </div>
          <div className="mt-3 space-y-1.5 text-xs leading-relaxed text-slate-400">
            <p>1. Moonlight 进入前台后，屏幕右侧安全高度会自动出现极简触发条（不抢焦点、支持上下拖动记忆位置）。</p>
            <p>2. 悬停 150ms、单击或把文件拖到触发条即可展开控制面板；切回 Windows 桌面后自动隐藏。</p>
          </div>
        </div>

        <div className="mt-4 rounded-xl border border-slate-700/60 bg-slate-900/45 p-4">
          <div className="flex items-start justify-between gap-4">
            <div><span className="text-[11px] font-medium text-blue-300">方式 3 · 文件资源管理器快捷键</span><p className="mt-1 text-sm font-medium">在 Explorer 选中文件后按 {state.hotkey.label}</p></div>
            <Toggle checked={state.hotkey.enabled} onChange={enabled => setHotkey({ ...draft, enabled })} label="启用文件快传热键" />
          </div>
          <div className="mt-3 space-y-1.5 text-xs leading-relaxed text-slate-400">
            <p>1. 先打开右侧开关；它默认关闭，不会安装键盘钩子。</p>
            <p>2. 打开文件资源管理器，选中一个或多个文件，再按 {state.hotkey.label}。</p>
            <p>3. 选中文件会直接上传；若没有可用的选中文件，会弹出系统文件选择框。</p>
          </div>
          <div className="mt-4 flex items-center gap-3 border-t border-slate-700/60 pt-4">
            <Keyboard size={16} className="shrink-0 text-slate-400" />
            <span className="shrink-0 text-xs text-slate-400">修改组合键：</span>
            <button type="button" onKeyDown={e => {
              if (!capturing) return;
              e.preventDefault();
              if (['Control', 'Alt', 'Shift', 'Meta'].includes(e.key)) return;
              let key = e.key.length === 1 ? e.key.toUpperCase() : e.key;
              if (key === ' ') key = 'Space';
              if (!/^[A-Z0-9]$|^F([1-9]|1[0-9]|2[0-4])$|^(Space|Tab|Enter|Delete|Insert|Home|End|PageUp|PageDown)$/.test(key)) return;
              const next = { ...draft, key, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey, win: e.metaKey };
              if (!next.ctrl && !next.alt && !next.shift && !next.win) return;
              setDraft(next); setHotkey(next); setCapturing(false);
            }} onClick={() => setCapturing(true)} onBlur={() => setCapturing(false)} className={`rounded-lg px-3 py-2 font-mono text-xs ${capturing ? 'bg-blue-600 text-white' : 'bg-slate-800 text-slate-300'}`}>{capturing ? '请按下新组合…' : state.hotkey.label}</button>
            <span className="text-[11px] leading-relaxed text-slate-500">点击当前组合，再按下新的组合键；若提示被占用，请换一组。</span>
          </div>
        </div>

        <p className="mt-4 text-[11px] leading-relaxed text-slate-500">仅支持文件，不支持整个文件夹；单文件最大 4 GiB。发往 Mac 保存至 ~/Downloads/SunDeckInbox/，发往 Windows 保存至 {state.inbox_path || '%USERPROFILE%\\Downloads\\SunDeckInbox'}，同名自动编号。</p>
        {state.downloads.length > 0 && (
          <div className="mt-4">
            <h3 className="mb-2 text-xs font-medium text-slate-300">来自 Mac 的文件（最近接收）</h3>
            <div className="space-y-2">
              {[...state.downloads].reverse().slice(0, 6).map(item => {
                const percent = item.state === 'complete'
                  ? 100
                  : item.total_bytes > 0
                    ? Math.min(100, Math.floor((item.received_bytes * 100) / item.total_bytes))
                    : 0;
                return (
                  <div key={item.id} className="rounded-xl bg-slate-900/50 p-3">
                    <div className="flex items-center justify-between gap-3 text-xs">
                      <span className="flex min-w-0 items-center gap-1.5 truncate font-medium text-slate-200">
                        <ArrowDown size={12} className="shrink-0 text-blue-400" />
                        <span className="truncate">{item.saved_name ?? item.name}</span>
                      </span>
                      <div className="flex shrink-0 items-center gap-2">
                        <span className="tabular-nums text-slate-400">
                          {item.state === 'complete'
                            ? formatBytes(item.total_bytes)
                            : item.state === 'error'
                              ? '失败'
                              : item.state === 'cancelled'
                                ? '已取消'
                                : `${percent}%`}
                        </span>
                        {item.state === 'downloading' && (
                          <button
                            type="button"
                            onClick={() => cancelDownload(item.id)}
                            className="rounded p-0.5 text-slate-400 hover:bg-slate-800 hover:text-slate-200"
                            title="取消接收">
                            <X size={13} />
                          </button>
                        )}
                        {item.state === 'complete' && item.saved_path && (
                          <button
                            type="button"
                            onClick={() => openReceivedFile(item.saved_path!)}
                            className="rounded-md bg-slate-800 px-2 py-0.5 text-[11px] text-blue-300 hover:bg-slate-700">
                            打开
                          </button>
                        )}
                      </div>
                    </div>
                    {item.state === 'downloading' && (
                      <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-slate-700">
                        <div className="h-full rounded-full bg-blue-500" style={{ width: `${percent}%` }} />
                      </div>
                    )}
                    {item.error && <p className="mt-1.5 text-[11px] text-rose-300">{item.error}</p>}
                  </div>
                );
              })}
            </div>
          </div>
        )}
        {state.uploads.length > 0 && <div className="mt-4"><h3 className="mb-2 text-xs font-medium text-slate-300">发往 Mac（上传队列）</h3><div className="space-y-2">{[...state.uploads].reverse().slice(0, 6).map(upload => {
          const percent = upload.state === 'complete' ? 100 : upload.total_bytes > 0 ? Math.min(100, Math.floor(upload.sent_bytes * 100 / upload.total_bytes)) : 0;
          return <div key={upload.id} className="rounded-xl bg-slate-900/50 p-3">
            <div className="flex items-center justify-between gap-3 text-xs"><span className="truncate font-medium text-slate-300">{upload.name}</span><span className="shrink-0 text-slate-500">{upload.state === 'complete' ? '已完成' : upload.state === 'error' ? '失败' : `${percent}%`}</span></div>
            <div className="mt-2 h-1.5 overflow-hidden rounded-full bg-slate-700"><div className={`h-full rounded-full ${upload.state === 'error' ? 'bg-rose-500' : 'bg-blue-500'}`} style={{ width: `${percent}%` }} /></div>
            {upload.sha256 && <code className="mt-2 block break-all text-[10px] text-emerald-400/80">SHA-256 {upload.sha256}</code>}
            {upload.error && <p className="mt-2 text-[11px] text-rose-300">{upload.error}</p>}
          </div>;
        })}</div></div>}
      </Card>

      <Card title="高级与诊断" icon={<MonitorCheck size={17} className="text-blue-400" />}
        right={
          <button type="button" onClick={() => setShowAdvancedDiagnostics(v => !v)}
            className="inline-flex items-center gap-1 rounded-lg bg-slate-900/60 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-700/60">
            {showAdvancedDiagnostics ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
            {showAdvancedDiagnostics ? '收起' : '展开'}
          </button>
        }>
        <div className="flex items-center justify-between text-xs"><span className="text-slate-400">Moonlight.exe 前台焦点</span><Badge connected={state.moonlight_focused}>{state.moonlight_focused ? '已聚焦' : '未聚焦'}</Badge></div>
        {showAdvancedDiagnostics && (
          <div className="mt-4 space-y-3 border-t border-slate-700/60 pt-4 text-xs">
            <div className="flex items-center justify-between gap-4">
              <div>
                <p className="font-medium text-slate-200">自定义 Moonlight.exe 路径</p>
                <p className="mt-0.5 font-mono text-[11px] text-slate-400">{state.moonlight_path || '未检测到'}</p>
              </div>
              <button type="button" onClick={chooseMoonlightPath}
                className="inline-flex items-center gap-1.5 rounded-lg bg-slate-800 px-2.5 py-1.5 text-[11px] text-slate-300 hover:bg-slate-700">
                <FolderOpen size={12} />选择路径
              </button>
            </div>
            <div className="flex items-center justify-between gap-4">
              <div>
                <p className="font-medium text-slate-200">垂直同步（V-Sync）</p>
                <p className="mt-0.5 text-[11px] text-slate-400">默认关闭以换取最低鼠标跟手延迟；仅在画面撕裂敏感时开启。</p>
              </div>
              <Toggle
                checked={state.vsync_override}
                onChange={(v) => setAdvancedStreamOptions({
                  vsync_override: v,
                  frame_pacing_override: state.frame_pacing_override,
                  refresh_policy: state.refresh_policy,
                })}
                label="垂直同步 V-Sync"
              />
            </div>
            <div className="flex items-center justify-between gap-4">
              <div>
                <p className="font-medium text-slate-200">帧平滑缓冲（Frame Pacing）</p>
                <p className="mt-0.5 text-[11px] text-slate-400">默认关闭以消除 1–2 帧排队延迟。</p>
              </div>
              <Toggle
                checked={state.frame_pacing_override}
                onChange={(v) => setAdvancedStreamOptions({
                  vsync_override: state.vsync_override,
                  frame_pacing_override: v,
                  refresh_policy: state.refresh_policy,
                })}
                label="帧平滑 Frame Pacing"
              />
            </div>
            <div className="rounded-xl bg-slate-900/50 p-3 text-[11px] leading-relaxed text-slate-400">
              <p className="font-medium text-slate-200">硬件解码与延迟自检</p>
              <p className="mt-1">显卡：{state.gpu_capability.adapter_name || '未知'}（{state.gpu_capability.detail}）</p>
              <p className="mt-1">在远程画面中按 <span className="font-mono text-slate-200">Ctrl + Alt + Shift + S</span> 可查看 Video decoder（硬解）、Decoding time（&lt;3ms）、Network latency 与 Incoming FPS。</p>
            </div>
            <div className="flex items-center justify-between gap-3">
              <span className="text-[11px] text-slate-400">已自动备份原 Moonlight 注册表，可随时还原。</span>
              <button
                type="button"
                disabled={!state.setup_status.moonlight_backup_exists}
                onClick={restoreMoonlightBackup}
                className="rounded-lg border border-slate-600 px-3 py-1.5 text-[11px] text-slate-200 hover:bg-slate-800 disabled:opacity-40">
                还原 Moonlight 原配置
              </button>
            </div>
          </div>
        )}
        <p className="mt-3 text-xs leading-relaxed text-slate-500">Win→Mac 键位改写已由 Mac 端 B2 引擎全权处理。Windows 端不安装键盘钩子、不调用输入注入，也不挂接 Moonlight.exe。</p>
      </Card>

      <footer className="flex items-center justify-center gap-2 pb-4 text-[11px] text-slate-600"><ShieldCheck size={13} />TLS 1.2+ · DPAPI 凭据保护 · libsodium Ed25519 · 异步脱敏日志</footer>
    </div>
  </main>;
}
