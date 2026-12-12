import type { LegacyLicenseRecord, SundeckState } from './bridge';

export function activationReviewId(state: SundeckState, legacy?: LegacyLicenseRecord): string | null {
  if (!state.paired || !state.active_device_id || state.sync_state !== 'connected') return null;
  return JSON.stringify([
    state.active_device_id, state.device_generation, state.license.connection_generation,
    legacy?.slot ?? 'manual', legacy?.revision ?? '',
  ]);
}

export function fileSendAvailability(state: SundeckState): 'available' | 'expired' | 'unavailable' {
  if (!state.paired || state.sync_state !== 'connected') return 'unavailable';
  if (state.license.tier === 'expired') return 'expired';
  if (state.license.tier !== 'unknown' && state.license.capabilities.file_upload) return 'available';
  return 'unavailable';
}

export function hostEntitlementLabel(
  state: SundeckState, t: (english: string, chinese: string) => string,
): string {
  if (state.sync_state !== 'connected' || !state.paired) return t('Entitlement unknown', '权益未知');
  switch (state.license.tier) {
    case 'pro': return 'Host Pro';
    case 'trial': return t(`Trial · ${state.license.trial_days_remaining} days left`, `试用剩余 ${state.license.trial_days_remaining} 天`);
    case 'expired': return t('Trial ended', '试用已到期');
    default: return t('Entitlement unknown', '权益未知');
  }
}
