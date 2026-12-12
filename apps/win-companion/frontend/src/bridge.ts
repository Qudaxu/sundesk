export interface HotkeyState {
  enabled: boolean;
  ctrl: boolean;
  alt: boolean;
  shift: boolean;
  win: boolean;
  key: string;
  label: string;
}

export interface UploadItem {
  id: string;
  name: string;
  saved_name?: string;
  state: 'queued' | 'uploading' | 'complete' | 'error';
  sent_bytes: number;
  total_bytes: number;
  sha256?: string | null;
  code?: string;
  error?: string;
}

export interface DownloadItem {
  id: string;
  name: string;
  saved_name?: string;
  saved_path?: string;
  state: 'downloading' | 'complete' | 'error' | 'cancelled';
  received_bytes: number;
  total_bytes: number;
  started_at?: number;
  sha256?: string;
  code?: string;
  error?: string;
}

export interface ClipboardSummary {
  direction: 'sent' | 'received';
  mime: string;
  size_bytes: number;
  timestamp: number;
}

export interface LicenseCapabilities {
  dynamic_hidpi: boolean;
  uu_office_keymap: boolean;
  clipboard_image: boolean;
  file_upload: boolean;
  file_download: boolean;
}

export interface LicenseState {
  status: 'unknown' | 'trial' | 'valid' | 'expired';
  activating?: boolean;
  trial_days_remaining?: number;
  tier: 'unknown' | 'trial' | 'expired' | 'pro';
  perpetual: boolean;
  expires_at: number | null;
  connection_generation: number;
  capabilities: LicenseCapabilities;
}

export interface LegacyLicenseRecord {
  slot: 'global' | 'device';
  revision: string;
}

export interface LicenseFeedback {
  ok: boolean;
  message: string;
}

export type KeymapMode = 'uu_office' | 'mac_physical' | 'bypass';
export type DisplayScaleMode =
  | 'auto'
  | 'hidpi_3x'
  | 'hidpi_2x'
  | 'hidpi_1_5x'
  | 'hidpi_1_25x'
  | 'native_1x';

export interface VirtualDisplaySummary {
  active: boolean;
  is_standby: boolean;
  display_id: number | null;
  logical_width: number | null;
  logical_height: number | null;
  physical_width: number | null;
  physical_height: number | null;
  hidpi: boolean;
  refresh_rate: number | null;
  available_scale_modes: DisplayScaleMode[];
  app_name?: string | null;
}

export interface RemoteCapabilities {
  clipboard_text: boolean;
  clipboard_image: boolean;
  file_upload: boolean;
  file_download: boolean;
  remote_control: boolean;
  dynamic_hidpi: boolean;
  uu_office_keymap: boolean;
  max_clipboard_image_bytes: number;
  max_upload_file_bytes: number;
  max_download_file_bytes: number;
}

export interface RemoteHostState {
  keymap_mode: KeymapMode;
  keymap_paused: boolean;
  cursor_guard_enabled: boolean;
  terminal_bypass_enabled: boolean;
  input_engine_ready: boolean;
  accessibility_granted: boolean;
  prevent_sleep_enabled: boolean;
  session_power_assertion_active: boolean;
  clipboard_sync_enabled: boolean;
  display_scale_mode: DisplayScaleMode;
  virtual_display: VirtualDisplaySummary;
  license_tier: 'unknown' | 'trial' | 'expired' | 'pro';
  strict_gate_enforced: boolean;
  capabilities: RemoteCapabilities;
}

export interface RemoteControlChanges {
  keymap_mode?: KeymapMode;
  keymap_paused?: boolean;
  display_scale_mode?: DisplayScaleMode;
}

export interface RemoteControlFeedback {
  ok: boolean;
  code: string;
  message: string;
  rejected_fields: string[];
}

export type QualityPreset = 'office' | 'smooth';
export type RefreshPolicy = 'auto_high' | 'lock_60';
export type ConnectionRoute = 'lan' | 'remote' | 'unknown';
export type RouteTier = 'lan' | 'direct_p2p' | 'derp_relay' | 'unknown';
export type TailscaleThreeState =
  | 'not_installed'
  | 'needs_login'
  | 'found_online'
  | 'mac_offline'
  | 'no_mac';

export interface NetworkProfile {
  remote_access_enabled: boolean;
  tailscale_host?: string | null;
  lan_hosts?: string[];
  public_ipv6_hosts?: string[];
}

export interface GpuCapabilitySummary {
  hevc_hw_decode: boolean;
  hevc_444_hw_decode: boolean;
  adapter_name: string;
  detail: string;
}

export interface DiscoveredLanMac {
  server_name: string;
  host: string;
  port: number;
  fp_prefix: string;
}

export interface SetupStatusSummary {
  sunshine_reachable: boolean | null;
  moonlight_backup_exists: boolean;
  moonlight_preset_applied: boolean;
  yuv444_degraded_to_420: boolean;
  reconnect_pending: boolean;
  moonlight_install_status: 'idle' | 'installing' | 'waiting_browser' | 'ready' | 'error';
  moonlight_install_message: string;
  tailscale_install_status: 'idle' | 'installing' | 'ready' | 'error';
  tailscale_three_state: TailscaleThreeState | null;
  tailscale_scan_in_progress: boolean;
  tailscale_matched_host: string;
  tailscale_matched_name: string;
  tailscale_install_message: string;
  stream_launching: boolean;
  stream_status_message: string;
  companion_session_status?: string;
  lan_return_available?: boolean;
  picture_previously_confirmed?: boolean;
  stream_target_hz?: number;
  active_stream_target_hz?: number;
  active_stream_route_tier?: RouteTier;
  active_stream_route?: 'lan' | 'remote' | '';
  packetsize?: number;
  discovered_lan_macs: DiscoveredLanMac[];
}

export type DockModeName = 'hidden' | 'collapsed' | 'toast' | 'expanded' | 'panel';

export interface SundeckState {
  paired_devices: { id: string; name: string }[];
  active_device_id: string;
  device_generation: number;
  device_changing?: boolean;
  file_transfers_ready?: boolean;
  file_transfer_task_count?: number;
  shared_folder_name?: string | null;
  pairing_result?: 'pairing' | 'saved' | 'failed' | '';
  legacy_licenses: LegacyLicenseRecord[];
  moonlight_streaming?: boolean;
  dock_monitor_width?: number;
  dock_monitor_height?: number;
  open_license_request?: number;
  open_dashboard_request?: number;
  theme_preference?: 'system' | 'light' | 'dark' | null;
  paired: boolean;
  server_name: string;
  host: string;
  port: number;
  cert_sha256: string;
  client_id: string;
  sync_state: string;
  rtt_ms: number | null;
  last_error: string;
  last_error_code: string;
  moonlight_focused: boolean;
  moonlight_running: boolean;
  moonlight_minimized: boolean;
  moonlight_installed: boolean;
  moonlight_path: string;
  moonlight_optimized: boolean;
  clipboard_paused: boolean;
  last_clipboard: ClipboardSummary | null;
  uploads: UploadItem[];
  downloads: DownloadItem[];
  inbox_path: string;
  dock_enabled: boolean;
  dock_visible?: boolean;
  dock_top_offset: number;
  remote_state: RemoteHostState | null;
  remote_control_feedback: RemoteControlFeedback | null;
  hotkey: HotkeyState;
  license: LicenseState;
  license_feedback: LicenseFeedback | null;
  onboarding_completed: boolean;
  quality_preset: QualityPreset;
  refresh_policy: RefreshPolicy;
  vsync_override: boolean;
  frame_pacing_override: boolean;
  connection_route: ConnectionRoute;
  route_tier?: RouteTier;
  tailscale_relay?: string;
  network_profile: NetworkProfile | null;
  monitor_refresh_hz: number;
  gpu_capability: GpuCapabilitySummary;
  setup_status: SetupStatusSummary;
}

interface WebView2Host {
  postMessage(message: unknown): void;
  postMessageWithAdditionalObjects?(message: unknown, objects: object[]): void;
  addEventListener(event: 'message', handler: (e: { data: unknown }) => void): void;
  removeEventListener(event: 'message', handler: (e: { data: unknown }) => void): void;
}

function host(): WebView2Host | undefined {
  return (window as { chrome?: { webview?: WebView2Host } }).chrome?.webview;
}

function post(message: unknown): void {
  host()?.postMessage(message);
}

export const isInsideWebView = (): boolean => host() !== undefined;
export const requestState = (): void => post({ type: 'get_state' });
export const setNativeTheme = (theme: 'system' | 'light' | 'dark'): void =>
  post({ type: 'set_native_theme', theme });
export const pairWithUri = (uri: string): void => post({ type: 'pair_uri', uri });
export const pairManual = (hostName: string, port: number, pin: string): void =>
  post({ type: 'pair_manual', host: hostName, port, pin });
export const selectDevice = (id: string): void => post({ type: 'select_device', id });
export const removeDevice = (id: string): void => post({ type: 'remove_device', id });
export const setClipboardPaused = (paused: boolean): void =>
  post({ type: 'set_clipboard_paused', paused });
export const openFileTransfers = (): void => post({ type: 'open_file_transfers' });
export const openMoonlight = (): void => post({ type: 'open_moonlight' });
export const chooseFiles = (): void => post({ type: 'choose_files' });
export const setDockEnabled = (enabled: boolean): void =>
  post({ type: 'set_dock_enabled', enabled });
export const sendRemoteControlUpdate = (changes: RemoteControlChanges): void =>
  post({ type: 'remote_control_update', changes });
export const refreshRemoteControlState = (): void =>
  post({ type: 'remote_control_refresh' });
export const focusDock = (): void => post({ type: 'focus_dock' });
export const switchToWindows = (): void => post({ type: 'switch_to_windows' });
export const returnToRemote = (): void => post({ type: 'return_to_remote' });
export const disconnectRemote = (): void => post({ type: 'disconnect_remote' });
export const openSettingsWindow = (): void => post({ type: 'open_settings' });
export const cancelDownload = (id: string): void =>
  post({ type: 'cancel_download', id });
export const openReceivedFile = (path: string): void =>
  post({ type: 'open_received_file', path });
export const openInboxFolder = (): void => post({ type: 'open_inbox_folder' });
export const dockResize = (mode: DockModeName, width: number, height: number,
  areas: { right: number; top: number; width: number; height: number }[]): void =>
  post({ type: 'dock_resize', mode, width: Math.ceil(width), height: Math.ceil(height), areas });
export const dockSetTopOffset = (offset: { top_offset?: number; delta_y?: number; persist?: boolean }): void =>
  post({ type: 'dock_set_top_offset', ...offset });
export const setHotkey = (hotkey: Omit<HotkeyState, 'label'>): void =>
  post({ type: 'set_hotkey', ...hotkey });
export const chooseMoonlightPath = (): void => post({ type: 'choose_moonlight' });
export const setMoonlightOptimized = (confirmed: boolean): void =>
  post({ type: 'set_moonlight_optimized', confirmed });
export const activateHost = (key: string, server_id: string, device_generation: number,
  connection_generation: number): void =>
  post({ type: 'activate_host', key, server_id, device_generation, connection_generation });
export const migrateLegacyLicense = ({ slot, revision }: LegacyLicenseRecord, server_id: string,
  device_generation: number, connection_generation: number): void =>
  post({ type: 'migrate_legacy_license', slot, revision, server_id, device_generation, connection_generation });
export const refreshStatus = (): void => post({ type: 'refresh_status' });
export const startMoonlightInstall = (): void => post({ type: 'start_moonlight_install' });
export const applyMoonlightPreset = (): void => post({ type: 'apply_moonlight_preset' });
export const restoreMoonlightBackup = (): void => post({ type: 'restore_moonlight_backup' });
export const scanMacs = (): void => post({ type: 'scan_macs' });
export const startTailscaleInstall = (): void => post({ type: 'start_tailscale_install' });
export const launchRemoteStream = (): void => post({ type: 'launch_remote_stream' });
export const reconnectRemoteStream = (): void => post({ type: 'reconnect_remote_stream' });
export const setQualityPreset = (preset: QualityPreset, refreshPolicy?: RefreshPolicy): void =>
  post({ type: 'set_quality_preset', preset, ...(refreshPolicy ? { refresh_policy: refreshPolicy } : {}) });
export const setAdvancedStreamOptions = (options: {
  vsync_override: boolean;
  frame_pacing_override: boolean;
  refresh_policy: RefreshPolicy;
}): void => post({ type: 'set_advanced_stream_options', ...options });
export const completeOnboarding = (): void => post({ type: 'complete_onboarding' });
export const skipOnboardingForNow = (): void => post({ type: 'skip_onboarding_for_now' });
export const reopenOnboarding = (): void => post({ type: 'reopen_onboarding' });
export const openExternalUrl = (url: string): void => post({ type: 'open_external_url', url });

export function sendDroppedFiles(files: File[]): boolean {
  const current = host();
  if (!current?.postMessageWithAdditionalObjects || files.length === 0) return false;
  current.postMessageWithAdditionalObjects({ type: 'upload_files' }, files);
  return true;
}

export function onState(callback: (state: SundeckState) => void): () => void {
  const handler = (event: { data: unknown }) => {
    const envelope = event.data as { type?: string; payload?: SundeckState };
    if (envelope?.type === 'state' && envelope.payload) callback(envelope.payload);
  };
  const current = host();
  current?.addEventListener('message', handler);
  return () => current?.removeEventListener('message', handler);
}

export function onDockFileToast(callback: (item: DownloadItem) => void): () => void {
  const handler = (event: { data: unknown }) => {
    const envelope = event.data as { type?: string; item?: DownloadItem };
    if (envelope?.type === 'dock_file_toast' && envelope.item) {
      callback(envelope.item);
    }
  };
  const current = host();
  current?.addEventListener('message', handler);
  return () => current?.removeEventListener('message', handler);
}

export const browserPreviewState: SundeckState = {
  paired: true,
  paired_devices: [{ id: 'preview-mac', name: 'Mac mini' }],
  active_device_id: 'preview-mac',
  file_transfers_ready: true,
  file_transfer_task_count: 1,
  shared_folder_name: 'Projects',
  device_generation: 0,
  server_name: 'Mac mini',
  host: '100.100.1.2',
  port: 48100,
  cert_sha256: 'a'.repeat(64),
  client_id: '550e8400-e29b-41d4-a716-446655440000',
  sync_state: 'connected',
  rtt_ms: 4,
  last_error: '',
  last_error_code: '',
  moonlight_focused: true,
  moonlight_running: true,
  moonlight_minimized: false,
  moonlight_installed: true,
  moonlight_path: 'C:\\Program Files\\Moonlight Game Streaming Project\\Moonlight.exe',
  moonlight_optimized: true,
  clipboard_paused: false,
  last_clipboard: { direction: 'received', mime: 'image/png', size_bytes: 420150, timestamp: 1732500005 },
  uploads: [],
  downloads: [
    {
      id: '550e8400-e29b-41d4-a716-446655440010',
      name: 'Design Spec v2.pdf',
      saved_name: 'Design Spec v2.pdf',
      saved_path: 'C:\\Users\\Demo\\Downloads\\SunDeckInbox\\Design Spec v2.pdf',
      state: 'complete',
      received_bytes: 5242880,
      total_bytes: 5242880,
      started_at: 1732500010,
      sha256: 'b'.repeat(64),
    },
  ],
  inbox_path: 'C:\\Users\\Demo\\Downloads\\SunDeckInbox',
  dock_enabled: true,
  dock_top_offset: 44,
  remote_state: {
    keymap_mode: 'uu_office',
    keymap_paused: false,
    cursor_guard_enabled: true,
    terminal_bypass_enabled: true,
    input_engine_ready: true,
    accessibility_granted: true,
    prevent_sleep_enabled: true,
    session_power_assertion_active: true,
    clipboard_sync_enabled: true,
    display_scale_mode: 'hidpi_2x',
    virtual_display: {
      active: true,
      is_standby: false,
      display_id: 42,
      logical_width: 1280,
      logical_height: 800,
      physical_width: 2560,
      physical_height: 1600,
      hidpi: true,
      refresh_rate: 120,
      available_scale_modes: ['auto', 'hidpi_2x', 'hidpi_1_5x', 'native_1x'],
      app_name: 'Desktop',
    },
    license_tier: 'pro',
    strict_gate_enforced: false,
    capabilities: {
      clipboard_text: true,
      clipboard_image: true,
      file_upload: true,
      file_download: true,
      remote_control: true,
      dynamic_hidpi: true,
      uu_office_keymap: true,
      max_clipboard_image_bytes: 10485760,
      max_upload_file_bytes: 4294967296,
      max_download_file_bytes: 4294967296,
    },
  },
  remote_control_feedback: null,
  hotkey: { enabled: false, ctrl: true, alt: true, shift: false, win: false, key: 'U', label: 'Ctrl+Alt+U' },
  license: {
    status: 'unknown',
    tier: 'unknown',
    perpetual: false,
    expires_at: null,
    connection_generation: 0,
    capabilities: {
      dynamic_hidpi: true,
      uu_office_keymap: true,
      clipboard_image: true,
      file_upload: true,
      file_download: true,
    },
  },
  license_feedback: null,
  legacy_licenses: [],
  onboarding_completed: true,
  quality_preset: 'office',
  refresh_policy: 'auto_high',
  vsync_override: false,
  frame_pacing_override: false,
  connection_route: 'lan',
  route_tier: 'lan',
  tailscale_relay: '',
  network_profile: {
    remote_access_enabled: false,
    tailscale_host: null,
    lan_hosts: ['192.168.1.50'],
    public_ipv6_hosts: [],
  },
  monitor_refresh_hz: 120,
  gpu_capability: {
    hevc_hw_decode: true,
    hevc_444_hw_decode: true,
    adapter_name: 'Preview GPU',
    detail: 'HEVC 4:4:4 hardware decode supported',
  },
  setup_status: {
    sunshine_reachable: null,
    moonlight_backup_exists: true,
    moonlight_preset_applied: true,
    yuv444_degraded_to_420: false,
    reconnect_pending: false,
    moonlight_install_status: 'ready',
    moonlight_install_message: 'Moonlight ready with low-latency preset applied',
    tailscale_install_status: 'idle',
    tailscale_three_state: 'not_installed',
    tailscale_scan_in_progress: false,
    tailscale_matched_host: '',
    tailscale_matched_name: '',
    tailscale_install_message: '',
    stream_launching: false,
    stream_status_message: '',
    lan_return_available: false,
    active_stream_route: '',
    packetsize: 0,
    discovered_lan_macs: [],
  },
};
