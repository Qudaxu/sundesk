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
}

export interface LicenseState {
  status: 'unlicensed' | 'valid' | 'expired' | 'invalid_signature' | 'malformed';
  tier: 'free' | 'pro';
  perpetual: boolean;
  expires_at: number | null;
  license_id: string | null;
  source: 'none' | 'mac_sync' | 'manual';
  strict_gate_enforced: boolean;
  message: string;
  capabilities: LicenseCapabilities;
}

export interface LicenseFeedback {
  ok: boolean;
  message: string;
}

export interface SundeckState {
  paired: boolean;
  server_name: string;
  host: string;
  port: number;
  cert_sha256: string;
  client_id: string;
  sync_state: string;
  last_error: string;
  last_error_code: string;
  moonlight_focused: boolean;
  moonlight_installed: boolean;
  moonlight_path: string;
  moonlight_optimized: boolean;
  clipboard_paused: boolean;
  last_clipboard: ClipboardSummary | null;
  uploads: UploadItem[];
  drop_pill_visible: boolean;
  hotkey: HotkeyState;
  license: LicenseState;
  license_feedback: LicenseFeedback | null;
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
export const pairWithUri = (uri: string): void => post({ type: 'pair_uri', uri });
export const pairManual = (hostName: string, port: number, pin: string): void =>
  post({ type: 'pair_manual', host: hostName, port, pin });
export const unpair = (): void => post({ type: 'unpair' });
export const setClipboardPaused = (paused: boolean): void =>
  post({ type: 'set_clipboard_paused', paused });
export const chooseFiles = (): void => post({ type: 'choose_files' });
export const setDropPill = (visible: boolean): void =>
  post({ type: 'set_drop_pill', visible });
export const setHotkey = (hotkey: Omit<HotkeyState, 'label'>): void =>
  post({ type: 'set_hotkey', ...hotkey });
export const chooseMoonlightPath = (): void => post({ type: 'choose_moonlight' });
export const setMoonlightOptimized = (confirmed: boolean): void =>
  post({ type: 'set_moonlight_optimized', confirmed });
export const importLicense = (key: string): void => post({ type: 'import_license', key });
export const clearLicense = (): void => post({ type: 'clear_license' });
export const refreshStatus = (): void => post({ type: 'refresh_status' });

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

export const browserPreviewState: SundeckState = {
  paired: true,
  server_name: 'Mac mini',
  host: '100.100.1.2',
  port: 48100,
  cert_sha256: 'a'.repeat(64),
  client_id: '550e8400-e29b-41d4-a716-446655440000',
  sync_state: 'connected',
  last_error: '',
  last_error_code: '',
  moonlight_focused: true,
  moonlight_installed: true,
  moonlight_path: 'C:\\Program Files\\Moonlight Game Streaming Project\\Moonlight.exe',
  moonlight_optimized: true,
  clipboard_paused: false,
  last_clipboard: { direction: 'received', mime: 'image/png', size_bytes: 420150, timestamp: 1732500005 },
  uploads: [],
  drop_pill_visible: false,
  hotkey: { enabled: false, ctrl: true, alt: true, shift: false, win: false, key: 'U', label: 'Ctrl+Alt+U' },
  license: {
    status: 'unlicensed',
    tier: 'free',
    perpetual: false,
    expires_at: null,
    license_id: null,
    source: 'none',
    strict_gate_enforced: false,
    message: '',
    capabilities: { dynamic_hidpi: true, uu_office_keymap: true, clipboard_image: true, file_upload: true },
  },
  license_feedback: null,
};
