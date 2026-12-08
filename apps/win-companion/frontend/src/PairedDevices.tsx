import { useEffect, useState } from 'react';
import { Laptop, Plus } from 'lucide-react';
import { removeDevice, selectDevice, type SundeckState } from './bridge';
import { MacPairing } from './MacPairing';
import { useLanguage } from './i18n';

const button = 'rounded-[6px] bg-[var(--sd-bg-subtle)] px-2.5 py-1.5 text-[12px] font-medium hover:bg-[var(--sd-bg-hover)]';

export function PairedDevices({ state }: { state: SundeckState }) {
  const { t } = useLanguage();
  const [adding, setAdding] = useState(false);
  const [removeId, setRemoveId] = useState('');
  const pending = state.pairing_result === 'pairing';

  useEffect(() => {
    if (state.pairing_result === 'saved') {
      setAdding(false);
    }
  }, [state.pairing_result]);

  return (
    <section aria-labelledby="paired-devices-title" className="space-y-2">
      <div className="flex items-center justify-between">
        <h2 id="paired-devices-title" className="px-1 text-[12px] font-medium text-[var(--sd-text-secondary)]">
          {t('Paired Macs', '已配对设备')}
        </h2>
        <button type="button" className={`${button} flex items-center gap-1`} aria-expanded={adding} disabled={pending}
          onClick={() => setAdding(!adding)}>
          {adding ? t('Cancel', '取消') : <><Plus size={13} /> {t('Add Mac', '添加 Mac')}</>}
        </button>
      </div>
      <div className="sd-surface divide-y divide-[var(--sd-border-subtle)] rounded-[10px]">
        {state.paired_devices.length === 0 && (
          <p className="px-3.5 py-3 text-[12px] text-[var(--sd-text-secondary)]">{t('No Mac paired yet', '尚未配对 Mac')}</p>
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
                  {current
                    ? (state.sync_state === 'connected' ? t('Active · Online', '当前设备 · 在线') : t('Active · Offline', '当前设备 · 未连接'))
                    : t('Paired', '已配对')}
                </div>
              </div>
              {!current && <button type="button" className={button} onClick={() => selectDevice(device.id)}>{t('Set Active', '设为当前')}</button>}
              {removing && <button type="button" className={button} onClick={() => setRemoveId('')}>{t('Cancel', '取消')}</button>}
              <button type="button" className={`${button} text-[var(--sd-danger)]`} onClick={() => {
                if (removing) {
                  removeDevice(device.id);
                  setRemoveId('');
                } else setRemoveId(device.id);
              }}>{removing ? t('Confirm Remove', '确认移除') : t('Remove', '移除')}</button>
            </div>
          );
        })}
        {adding && (
          <div className="p-3.5"><MacPairing state={state} /></div>
        )}
      </div>
      {!adding && state.last_error && <p role="status" className="px-1 text-[12px] text-[var(--sd-warning)]">{state.last_error}</p>}
    </section>
  );
}
