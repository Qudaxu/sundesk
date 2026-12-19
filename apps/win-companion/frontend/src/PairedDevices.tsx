import { useEffect, useState } from 'react';
import { Laptop, Plus } from 'lucide-react';
import { deviceSwitchBlocked, removeDevice, selectDevice, type SundeckState } from './bridge';
import { ToneButton } from './components/tone/TonePrimitives';
import { useLanguage } from './i18n';
import { MacPairing } from './MacPairing';

export function PairedDevices({ state }: { state: SundeckState }) {
  const { t } = useLanguage();
  const [adding, setAdding] = useState(false);
  const [removeId, setRemoveId] = useState('');
  const blocked = deviceSwitchBlocked(state);
  const pending = state.pairing_result === 'pairing';

  useEffect(() => {
    if (state.pairing_result === 'saved') {
      setAdding(false);
    }
  }, [state.pairing_result]);

  return (
    <section aria-labelledby="paired-devices-title" className="space-y-2">
      <div className="flex items-center justify-between">
        <h2 id="paired-devices-title" className="px-1 text-[13px] font-medium text-[var(--tone-ink-secondary)]">
          {t('Paired Macs', '已配对设备')}
        </h2>
        <ToneButton
          variant="secondary"
          size="sm"
          aria-expanded={adding}
          disabled={pending || (!adding && blocked)}
          onClick={() => setAdding(!adding)}
        >
          {adding ? (
            t('Cancel', '取消')
          ) : (
            <>
              <Plus size={14} aria-hidden="true" />
              <span>{t('Add Mac', '添加 Mac')}</span>
            </>
          )}
        </ToneButton>
      </div>

      <div className="sd-surface divide-y divide-[var(--tone-border)]">
        {blocked && (
          <p role="status" className="px-4 py-2 text-[12px] text-[var(--tone-ink-muted)]">
            {t('Finish active streams or transfers before switching Macs.', '有活动串流或传输时，请先结束再切换。')}
          </p>
        )}
        {state.paired_devices.length === 0 && (
          <p className="px-4 py-3.5 text-[13px] text-[var(--tone-ink-secondary)]">
            {t('No Mac paired yet', '尚未配对 Mac')}
          </p>
        )}

        {state.paired_devices.map((device) => {
          const current = state.active_device_id === device.id;
          const removing = removeId === device.id;
          return (
            <div key={device.id} className="flex flex-wrap items-center gap-3 px-4 py-3">
              <Laptop size={16} className="shrink-0 text-[var(--tone-ink-muted)]" aria-hidden="true" />
              <div className="min-w-0 flex-1">
                <div className="truncate text-[13px] font-medium text-[var(--tone-ink)]" title={device.name}>
                  {device.name}
                </div>
                <div className="text-[12px] text-[var(--tone-ink-secondary)]">
                  <span className="font-mono">{device.id.slice(-8)} · </span>
                  {current
                    ? state.sync_state === 'connected'
                      ? t('Active · Online', '当前设备 · 在线')
                      : t('Active · Offline', '当前设备 · 未连接')
                    : t('Paired', '已配对')}
                </div>
              </div>
              {!current && (
                <ToneButton variant="secondary" size="xs" disabled={blocked} onClick={() => selectDevice(device.id)}>
                  {t('Set Active', '设为当前')}
                </ToneButton>
              )}
              {removing && (
                <ToneButton variant="secondary" size="xs" onClick={() => setRemoveId('')}>
                  {t('Cancel', '取消')}
                </ToneButton>
              )}
              <ToneButton
                disabled={state.device_changing || (current && blocked)}
                variant={removing ? 'destructive' : 'ghost'}
                size="xs"
                onClick={() => {
                  if (removing) {
                    removeDevice(device.id);
                    setRemoveId('');
                  } else setRemoveId(device.id);
                }}
              >
                {removing ? t('Confirm Remove', '确认移除') : t('Remove', '移除')}
              </ToneButton>
            </div>
          );
        })}

        {adding && (
          <div className="p-4">
            <MacPairing state={state} />
          </div>
        )}
      </div>

      {!adding && state.last_error && (
        <p role="status" className="px-1 text-[13px] text-[var(--tone-warning-ink)]">
          {state.last_error}
        </p>
      )}
    </section>
  );
}
