import { useEffect, useState } from 'react';
import { Laptop, Plus } from 'lucide-react';
import { pairManual, pairWithUri, removeDevice, selectDevice, type SundeckState } from './bridge';

const button = 'rounded-[6px] bg-[var(--sd-bg-subtle)] px-2.5 py-1.5 text-[12px] font-medium hover:bg-[var(--sd-bg-hover)]';
const input = 'w-full rounded-[6px] border border-[var(--sd-border-default)] bg-[var(--sd-bg-canvas)] px-2.5 py-2 text-[12px]';

export function PairedDevices({ state }: { state: SundeckState }) {
  const [adding, setAdding] = useState(false);
  const [manual, setManual] = useState(false);
  const [uri, setUri] = useState('');
  const [host, setHost] = useState('');
  const [pin, setPin] = useState('');
  const [removeId, setRemoveId] = useState('');
  const pending = state.pairing_result === 'pairing';

  useEffect(() => {
    if (state.pairing_result === 'saved') {
      setAdding(false);
      setUri('');
      setHost('');
      setPin('');
    }
  }, [state.pairing_result]);

  return (
    <section aria-labelledby="paired-devices-title" className="space-y-2">
      <div className="flex items-center justify-between">
        <h2 id="paired-devices-title" className="px-1 text-[12px] font-medium text-[var(--sd-text-secondary)]">
          已配对设备
        </h2>
        <button type="button" className={`${button} flex items-center gap-1`} onClick={() => setAdding(!adding)}>
          <Plus size={13} /> 添加 Mac
        </button>
      </div>
      <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
        {state.paired_devices.length === 0 && (
          <p className="px-3.5 py-3 text-[12px] text-[var(--sd-text-secondary)]">尚未配对 Mac</p>
        )}
        {state.paired_devices.map((device) => {
          const current = state.active_device_id === device.id;
          const removing = removeId === device.id;
          return (
            <div key={device.id} className="flex flex-wrap items-center gap-2 px-3.5 py-2.5">
              <Laptop size={16} className="shrink-0" />
              <div className="min-w-0 flex-1">
                <div className="truncate text-[13px] font-medium" title={device.name}>{device.name}</div>
                <div className="text-[11px] text-[var(--sd-text-secondary)]">
                  {current ? (state.sync_state === 'connected' ? '当前设备 · 在线' : '当前设备 · 未连接') : '已配对'}
                </div>
              </div>
              {!current && <button type="button" className={button} onClick={() => selectDevice(device.id)}>设为当前</button>}
              {removing && <button type="button" className={button} onClick={() => setRemoveId('')}>取消</button>}
              <button type="button" className={`${button} text-[var(--sd-danger)]`} onClick={() => {
                if (removing) {
                  removeDevice(device.id);
                  setRemoveId('');
                } else setRemoveId(device.id);
              }}>{removing ? '确认移除' : '移除'}</button>
            </div>
          );
        })}
        {adding && (
          <form className="space-y-2 p-3.5" onSubmit={(event) => {
            event.preventDefault();
            if (pending) return;
            if (manual) pairManual(host.trim(), 0, pin);
            else pairWithUri(uri.trim());
          }}>
            {manual ? (
              <>
                <input className={input} aria-label="Mac 地址" placeholder="Mac 地址，可附端口" value={host}
                  onChange={(event) => setHost(event.target.value)} required />
                <input className={input} aria-label="6 位配对码" placeholder="6 位配对码" value={pin} inputMode="numeric"
                  onChange={(event) => setPin(event.target.value.replace(/\D/g, '').slice(0, 6))}
                  minLength={6} maxLength={6} required />
              </>
            ) : (
              <input className={input} aria-label="Mac 配对口令" placeholder="粘贴 Mac 的配对口令" value={uri}
                onChange={(event) => setUri(event.target.value)} required />
            )}
            <div className="flex flex-wrap gap-2">
              <button type="submit" className={button} disabled={pending}>{pending ? '正在配对…' : '配对'}</button>
              <button type="button" className={button} onClick={() => setManual(!manual)}>
                {manual ? '使用配对口令' : '使用地址和配对码'}
              </button>
              <button type="button" className={button} onClick={() => setAdding(false)}>取消</button>
            </div>
          </form>
        )}
      </div>
      {state.last_error && <p role="status" className="px-1 text-[12px] text-[var(--sd-warning)]">{state.last_error}</p>}
    </section>
  );
}
