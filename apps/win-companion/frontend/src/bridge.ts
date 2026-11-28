// bridge.ts — typed PostMessage bridge to the C++ WebView2 host.
//
// Protocol (JSON, both directions):
//   JS -> C++ : {"type":"get_state"}
//              {"type":"set_profile","profile_id":string}
//              {"type":"set_paused","paused":boolean}
//   C++ -> JS : {"type":"state","payload":SundeckState}

export interface SundeckProfile {
  id: string;
  name: string;
  mode: string;
}

export interface SundeckState {
  active_profile_id: string;
  active_profile_name: string;
  paused: boolean;
  moonlight_focused: boolean;
  hook_running: boolean;
  profiles: SundeckProfile[];
  switch_hotkey: string[];
  pause_hotkey: string[];
}

type BridgeMessage = { type: 'get_state' } | { type: 'set_profile'; profile_id: string } | { type: 'set_paused'; paused: boolean };

interface WebView2Host {
  postMessage(message: unknown): void;
  addEventListener(event: 'message', handler: (e: { data: unknown }) => void): void;
  removeEventListener(event: 'message', handler: (e: { data: unknown }) => void): void;
}

function host(): WebView2Host | undefined {
  const chrome = (window as { chrome?: { webview?: WebView2Host } }).chrome;
  return chrome?.webview;
}

/** True when running inside the real WebView2 host (vs. a plain browser). */
export function isInsideWebView(): boolean {
  return host() !== undefined;
}

function post(message: BridgeMessage): void {
  const h = host();
  if (h) {
    h.postMessage(message);
  }
}

export function requestState(): void {
  post({ type: 'get_state' });
}

export function setProfile(profileId: string): void {
  post({ type: 'set_profile', profile_id: profileId });
}

export function setPaused(paused: boolean): void {
  post({ type: 'set_paused', paused });
}

/** Subscribes to state pushes; returns an unsubscribe function. */
export function onState(callback: (state: SundeckState) => void): () => void {
  const handler = (e: { data: unknown }) => {
    if (typeof e.data !== 'object' || e.data === null) return;
    const envelope = e.data as { type?: string; payload?: SundeckState };
    if (envelope.type === 'state') {
      callback(envelope.payload as SundeckState);
    }
  };
  const h = host();
  if (h) {
    h.addEventListener('message', handler);
    return () => h.removeEventListener('message', handler);
  }
  return () => undefined;
}

/** Demo state for previewing the page in a normal browser. */
export const browserPreviewState: SundeckState = {
  active_profile_id: 'uu_office',
  active_profile_name: 'UU 办公习惯模式',
  paused: false,
  moonlight_focused: false,
  hook_running: true,
  profiles: [
    { id: 'uu_office', name: 'UU 办公习惯模式', mode: 'uu_office' },
    { id: 'mac_physical', name: 'Mac 物理键位对齐', mode: 'mac_physical' },
    { id: 'bypass', name: '直通模式', mode: 'bypass' },
  ],
  switch_hotkey: ['VK_RCONTROL', 'VK_RSHIFT', 'M'],
  pause_hotkey: ['VK_RCONTROL', 'VK_RSHIFT', 'P'],
};
