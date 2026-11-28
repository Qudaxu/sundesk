import { useEffect, useMemo, useState } from 'react';
import {
  Ban,
  Check,
  Circle,
  Command,
  Cpu,
  Keyboard,
  Moon,
  PauseCircle,
  PlayCircle,
  Radio,
  ShieldCheck,
} from 'lucide-react';
import {
  browserPreviewState,
  isInsideWebView,
  onState,
  requestState,
  setPaused,
  setProfile,
  type SundeckProfile,
  type SundeckState,
} from './bridge';

const hotkeyLabel = (tokens: string[]): string =>
  tokens
    .map((t) =>
      t
        .replace('VK_RCONTROL', '右Ctrl')
        .replace('VK_RSHIFT', '右Shift')
        .replace(/^VK_L([A-Z]+)$/, '$1')
        .replace(/^([A-Z])$/, '$1'),
    )
    .join(' + ');

function ProfileCard({
  profile,
  active,
  disabled,
  onSelect,
}: {
  profile: SundeckProfile;
  active: boolean;
  disabled: boolean;
  onSelect: () => void;
}) {
  const icon =
    profile.mode === 'uu_office' ? (
      <Command size={18} />
    ) : profile.mode === 'mac_physical' ? (
      <Keyboard size={18} />
    ) : (
      <Ban size={18} />
    );
  const desc =
    profile.mode === 'uu_office'
      ? 'Ctrl+C/V/Z 重写为 Mac ⌘ 组合键，LWin 透传为 Command，Alt+Tab 切换 Mac 应用'
      : profile.mode === 'mac_physical'
        ? '交换 LAlt 与 LWin，物理位置对齐 Mac 键盘，Ctrl 组合键不重写'
        : '关闭全部拦截与改写，完全交给 Moonlight 原生处理（游戏/排障）';
  return (
    <button
      type="button"
      disabled={disabled}
      onClick={onSelect}
      className={[
        'group relative w-full rounded-2xl border p-4 text-left transition-all',
        active
          ? 'border-blue-400/70 bg-blue-500/10 shadow-[0_0_0_1px_rgba(96,165,250,0.4)]'
          : 'border-slate-700/60 bg-slate-800/40 hover:border-slate-500/70 hover:bg-slate-800/70',
        disabled ? 'cursor-default opacity-60' : 'cursor-pointer',
      ].join(' ')}
    >
      <div className="flex items-center gap-3">
        <div
          className={[
            'flex size-9 items-center justify-center rounded-xl',
            active ? 'bg-blue-500/20 text-blue-300' : 'bg-slate-700/50 text-slate-300',
          ].join(' ')}
        >
          {icon}
        </div>
        <div className="min-w-0 flex-1">
          <div className="flex items-center gap-2">
            <span className="truncate text-[15px] font-semibold text-slate-100">
              {profile.name}
            </span>
            {active && <Radio size={14} className="shrink-0 text-blue-400" />}
          </div>
          <div className="mt-0.5 truncate text-xs text-slate-400">{profile.id}</div>
        </div>
        {active && (
          <span className="flex items-center gap-1 rounded-full bg-blue-500/15 px-2 py-0.5 text-[11px] font-medium text-blue-300">
            <Check size={12} /> 当前
          </span>
        )}
      </div>
      <p className="mt-3 text-xs leading-relaxed text-slate-400">{desc}</p>
    </button>
  );
}

function StatusBadge({
  ok,
  children,
}: {
  ok: boolean;
  children: React.ReactNode;
}) {
  return (
    <span
      className={[
        'inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-medium',
        ok ? 'bg-emerald-500/10 text-emerald-300' : 'bg-slate-600/20 text-slate-400',
      ].join(' ')}
    >
      <Circle size={8} className={ok ? 'fill-emerald-400 text-emerald-400' : 'fill-slate-500 text-slate-500'} />
      {children}
    </span>
  );
}

export default function App() {
  const inWebView = useMemo(isInsideWebView, []);
  const [state, setState] = useState<SundeckState>(
    inWebView ? {
      active_profile_id: '',
      active_profile_name: '',
      paused: false,
      moonlight_focused: false,
      hook_running: false,
      profiles: [],
      switch_hotkey: [],
      pause_hotkey: [],
    } : browserPreviewState,
  );

  useEffect(() => {
    const off = onState(setState);
    if (inWebView) {
      requestState();
    }
    return off;
  }, [inWebView]);

  return (
    <div className="min-h-full bg-[radial-gradient(ellipse_at_top,#13223c_0%,#0b1220_55%)]">
      <div className="mx-auto max-w-3xl px-8 py-10">
        {/* Header */}
        <header className="flex items-start justify-between">
          <div className="flex items-center gap-3">
            <div className="flex size-11 items-center justify-center rounded-2xl bg-gradient-to-b from-blue-500 to-blue-700 shadow-lg shadow-blue-900/40">
              <Moon size={22} className="text-white" />
            </div>
            <div>
              <h1 className="text-xl font-bold tracking-tight text-slate-50">SunDeck</h1>
              <p className="text-xs text-slate-400">Windows 伴侣 · 键位映射引擎 v0.1.0</p>
            </div>
          </div>
          <div className="flex flex-col items-end gap-1.5">
            <StatusBadge ok={state.hook_running}>
              {state.hook_running ? '钩子运行中' : '钩子未运行'}
            </StatusBadge>
            <StatusBadge ok={state.moonlight_focused}>
              {state.moonlight_focused ? 'Moonlight 已聚焦' : 'Moonlight 未聚焦'}
            </StatusBadge>
          </div>
        </header>

        {!inWebView && (
          <div className="mt-6 rounded-xl border border-amber-500/30 bg-amber-500/10 px-4 py-3 text-xs leading-relaxed text-amber-300">
            当前在普通浏览器中预览（演示数据）。请通过 SunDeck 托盘图标打开本页面以控制真实引擎。
          </div>
        )}

        {/* Profiles */}
        <section className="mt-8">
          <h2 className="mb-3 flex items-center gap-2 text-sm font-semibold text-slate-300">
            <Command size={15} className="text-blue-400" />
            键位模式
          </h2>
          <div className="flex flex-col gap-3">
            {state.profiles.map((p) => (
              <ProfileCard
                key={p.id}
                profile={p}
                active={p.id === state.active_profile_id}
                disabled={state.paused || p.id === state.active_profile_id}
                onSelect={() => setProfile(p.id)}
              />
            ))}
          </div>
        </section>

        {/* Pause */}
        <section className="mt-8 rounded-2xl border border-slate-700/60 bg-slate-800/40 p-4">
          <div className="flex items-center justify-between gap-4">
            <div className="flex items-center gap-3">
              {state.paused ? (
                <PauseCircle size={22} className="text-amber-400" />
              ) : (
                <PlayCircle size={22} className="text-emerald-400" />
              )}
              <div>
                <div className="text-sm font-semibold text-slate-100">
                  {state.paused ? '键位引擎已暂停' : '键位引擎运行中'}
                </div>
                <div className="mt-0.5 text-xs text-slate-400">
                  暂停后所有快捷键与改写全部放行，适合在终端中密集使用 Ctrl+C / D / Z
                </div>
              </div>
            </div>
            <button
              type="button"
              onClick={() => setPaused(!state.paused)}
              className={[
                'relative inline-flex h-8 w-16 shrink-0 items-center rounded-full transition-colors',
                state.paused ? 'bg-amber-500/80' : 'bg-emerald-600/80',
              ].join(' ')}
              role="switch"
              aria-checked={state.paused}
            >
              <span
                className={[
                  'inline-block size-6 transform rounded-full bg-white shadow transition-transform',
                  state.paused ? 'translate-x-9' : 'translate-x-1',
                ].join(' ')}
              />
            </button>
          </div>
        </section>

        {/* Hotkeys & info */}
        <section className="mt-8 grid grid-cols-1 gap-3 sm:grid-cols-2">
          <div className="rounded-2xl border border-slate-700/60 bg-slate-800/40 p-4">
            <div className="flex items-center gap-2 text-sm font-semibold text-slate-200">
              <Keyboard size={15} className="text-blue-400" />
              全局热键（Moonlight 聚焦时生效）
            </div>
            <dl className="mt-3 space-y-2 text-xs">
              <div className="flex items-center justify-between gap-3">
                <dt className="text-slate-400">循环切换模式</dt>
                <dd className="rounded-md bg-slate-900/80 px-2 py-1 font-mono text-slate-200">
                  {hotkeyLabel(state.switch_hotkey) || '—'}
                </dd>
              </div>
              <div className="flex items-center justify-between gap-3">
                <dt className="text-slate-400">暂停 / 恢复引擎</dt>
                <dd className="rounded-md bg-slate-900/80 px-2 py-1 font-mono text-slate-200">
                  {hotkeyLabel(state.pause_hotkey) || '—'}
                </dd>
              </div>
            </dl>
          </div>
          <div className="rounded-2xl border border-slate-700/60 bg-slate-800/40 p-4">
            <div className="flex items-center gap-2 text-sm font-semibold text-slate-200">
              <Cpu size={15} className="text-blue-400" />
              引擎状态
            </div>
            <dl className="mt-3 space-y-2 text-xs">
              <div className="flex items-center justify-between gap-3">
                <dt className="text-slate-400">当前模式</dt>
                <dd className="text-slate-200">{state.active_profile_name || '—'}</dd>
              </div>
              <div className="flex items-center justify-between gap-3">
                <dt className="text-slate-400">日志文件</dt>
                <dd className="truncate font-mono text-slate-300">
                  %LOCALAPPDATA%\SunDeck\logs
                </dd>
              </div>
              <div className="flex items-center justify-between gap-3">
                <dt className="text-slate-400">配置文件</dt>
                <dd className="truncate font-mono text-slate-300">
                  %LOCALAPPDATA%\SunDeck\keymap_profiles.json
                </dd>
              </div>
            </dl>
          </div>
        </section>

        <footer className="mt-8 flex items-center justify-center gap-1.5 text-[11px] text-slate-500">
          <ShieldCheck size={12} />
          仅在 Moonlight 聚焦时接管键盘 · 焦点丢失自动批量释放防卡键 · 全量异步脱敏日志
        </footer>
      </div>
    </div>
  );
}
