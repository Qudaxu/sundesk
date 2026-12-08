import { useEffect, useState } from 'react';
import { Laptop, RefreshCw } from 'lucide-react';
import { pairManual, pairWithUri, scanMacs, startTailscaleInstall, type SundeckState } from './bridge';
import { useLanguage } from './i18n';

const input = 'min-w-0 rounded-lg border border-[var(--sd-border-default)] bg-[var(--sd-bg-canvas)] px-3 py-2';
const primary = 'shrink-0 rounded-lg bg-[var(--sd-accent)] px-3 py-2 font-medium text-white disabled:opacity-50';
const secondary = 'rounded-lg bg-[var(--sd-bg-subtle)] px-3 py-2 hover:bg-[var(--sd-bg-hover)] disabled:opacity-50';

function isTailscaleUri(uri: string) {
  try {
    const host = (new URL(uri).searchParams.get('host') ?? '').replace(/^\[|\]$/g, '').toLowerCase();
    return /^(100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+|fd7a:115c:a1e0:.*)$/.test(host);
  } catch {
    return false;
  }
}

export function MacPairing({ state }: { state: SundeckState }) {
  const { t } = useLanguage();
  const setup = state.setup_status;
  const [selection, setSelection] = useState('');
  const [mode, setMode] = useState<'discovered' | 'address' | 'uri'>('discovered');
  const [host, setHost] = useState('');
  const [pin, setPin] = useState('');
  const [uri, setUri] = useState('');
  const [submittedMode, setSubmittedMode] = useState<typeof mode | null>(null);

  const candidates = setup.discovered_lan_macs.map((mac) => ({ ...mac, route: t('LAN', '局域网') }));
  if (setup.tailscale_three_state === 'found_online' && setup.tailscale_matched_host &&
      !candidates.some((mac) => mac.host === setup.tailscale_matched_host)) {
    candidates.push({
      host: setup.tailscale_matched_host,
      port: 48100,
      server_name: setup.tailscale_matched_name || 'Mac',
      fp_prefix: '',
      route: 'Tailscale',
    });
  }
  const candidateKey = (mac: { host: string; port: number }) => JSON.stringify([mac.host, mac.port]);
  const selected = candidates.find((mac) => candidateKey(mac) === selection) ??
    (candidates.length === 1 ? candidates[0] : undefined);
  const pending = state.pairing_result === 'pairing';
  const target = mode === 'address' ? host.trim() : selected?.host;
  const needsTailscale = mode === 'uri' && isTailscaleUri(uri.trim()) &&
    (setup.tailscale_three_state === 'not_installed' || setup.tailscale_three_state === 'needs_login');
  const canSubmit = mode === 'uri' ? Boolean(uri.trim()) && !needsTailscale : Boolean(target) && pin.length === 6;
  const showError = submittedMode === mode && state.last_error &&
    (state.pairing_result === 'failed' || state.last_error_code === 'DEVICE_BUSY');

  useEffect(() => {
    scanMacs();
    const timer = window.setInterval(scanMacs, 2500);
    return () => window.clearInterval(timer);
  }, []);

  return (
    <section aria-label={t('Add Mac', '添加 Mac')} className="space-y-3 text-xs">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p role="status" className="text-[var(--sd-text-secondary)]">
          {candidates.length > 0 ? t('Mac discovered', '已发现 Mac') : t('No Mac found yet. Make sure SunDeck is open on your Mac.', '暂未发现 Mac。请在 Mac 上打开 SunDeck。')}
        </p>
        <button type="button" className={secondary} onClick={scanMacs} disabled={setup.tailscale_scan_in_progress}>
          <RefreshCw size={12} className="mr-1 inline" />{t('Rescan', '重新扫描')}
        </button>
      </div>

      {candidates.map((mac) => (
        <button
          type="button" key={candidateKey(mac)} disabled={pending}
          aria-pressed={mode === 'discovered' && selected === mac}
          onClick={() => { setSelection(candidateKey(mac)); setMode('discovered'); setPin(''); }}
          className="flex w-full items-center justify-between gap-2 rounded-lg border border-[var(--sd-border-default)] px-3 py-2.5 text-left hover:bg-[var(--sd-bg-hover)] aria-pressed:border-[var(--sd-accent)] aria-pressed:bg-[var(--sd-bg-subtle)]"
        >
          <span className="flex min-w-0 items-center gap-2"><Laptop size={15} className="shrink-0" /><span className="truncate">{mac.server_name}</span></span>
          <span className="shrink-0 text-[var(--sd-text-secondary)]">{mac.route}</span>
        </button>
      ))}

      <details className="rounded-lg bg-[var(--sd-bg-subtle)] px-3 py-2">
        <summary className="cursor-pointer font-medium">{t('Other pairing options', '其他配对方式')}</summary>
        <div className="mt-2 flex flex-wrap gap-2">
          <button type="button" className={secondary} disabled={pending} aria-pressed={mode === 'address'}
            onClick={() => { setMode('address'); setPin(''); }}>{t('Enter address manually', '手动输入地址')}</button>
          <button type="button" className={secondary} disabled={pending} aria-pressed={mode === 'uri'}
            onClick={() => setMode('uri')}>{t('Paste one-click pairing link', '粘贴一键配对口令')}</button>
        </div>
      </details>

      {(mode !== 'discovered' || candidates.length > 0) && (
        <form className="space-y-2" onSubmit={(event) => {
          event.preventDefault();
          if (pending || !canSubmit) return;
          setSubmittedMode(mode);
          if (mode === 'uri') {
            pairWithUri(uri.trim());
            setUri('');
          } else if (target) {
            pairManual(target, mode === 'address' ? 0 : selected?.port ?? 0, pin);
            setPin('');
          }
        }}>
          {mode === 'address' && (
            <input className={input + ' w-full'} aria-label={t('Mac address', 'Mac 地址')} placeholder={t('Mac IP or hostname (optional :port)', 'Mac IP 地址或主机名，可附端口')}
              autoComplete="off" value={host} onChange={(event) => setHost(event.target.value)} />
          )}
          <div className="flex items-start gap-2">
            {mode === 'uri' ? (
              <input className={input + ' flex-1'} type="password" aria-label={t('One-click pairing link', 'Mac 一键配对口令')}
                autoComplete="off" placeholder={t('Paste pairing link copied from Mac', '粘贴 Mac 上复制的口令')} value={uri}
                onChange={(event) => setUri(event.target.value)} />
            ) : (
              <input className={input + ' flex-1'} type="password" inputMode="numeric" autoComplete="off"
                aria-label={t('6-digit pairing code', '6 位配对码')} placeholder={t('6-digit code shown on Mac', 'Mac 上显示的 6 位配对码')} value={pin}
                onChange={(event) => setPin(event.target.value.replace(/\D/g, '').slice(0, 6))} />
            )}
            <button type="submit" className={primary} disabled={pending || !canSubmit}>
              {pending ? t('Pairing…', '正在配对…') : t('Pair', '完成配对')}
            </button>
          </div>
          {needsTailscale && (
            <p role="status" className="text-[var(--sd-warning)]">
              {t('This pairing link requires Tailscale.', '此口令需要 Tailscale。')}<button type="button" className="ml-1 underline" onClick={startTailscaleInstall}>{t('Open or install Tailscale', '打开或安装 Tailscale')}</button>
            </p>
          )}
          {showError && (
            <p role="alert" className="text-[var(--sd-danger)]">
              {state.last_error}
              {mode === 'uri' && state.last_error_code === 'NETWORK_UNAVAILABLE' &&
                t(' Please copy the pairing link again on your Mac, or select a discovered Mac with the 6-digit code.', ' 请在 Mac 上重新复制口令，或选择发现的 Mac，使用六位配对码连接。')}
            </p>
          )}
        </form>
      )}
    </section>
  );
}
