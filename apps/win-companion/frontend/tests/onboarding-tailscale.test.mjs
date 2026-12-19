import assert from 'node:assert/strict';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { createServer } from 'vite';

const vite = await createServer({
  root: fileURLToPath(new URL('..', import.meta.url)),
  server: { middlewareMode: true, hmr: false },
  optimizeDeps: { noDiscovery: true, include: [] },
  appType: 'custom',
});
after(() => vite.close());

const { default: App } = await vite.ssrLoadModule('/src/App.tsx');
const { OnboardingWizard } = await vite.ssrLoadModule('/src/onboarding/OnboardingWizard.tsx');
const { KeymapPanel } = await vite.ssrLoadModule('/src/dock/KeymapPanel.tsx');
const { SessionPanel } = await vite.ssrLoadModule('/src/dock/SessionPanel.tsx');
const { keymapModeTitle } = await vite.ssrLoadModule('/src/dock/dockHelpers.ts');
const { browserPreviewState } = await vite.ssrLoadModule('/src/bridge.ts');
const { setLanguageOverrideForTests, detectSystemLanguage } = await vite.ssrLoadModule('/src/i18n.ts');

const CJK_RE = /[\u4e00-\u9fff]/;

function renderWizard(tailscaleState, patch = {}, lang = 'en') {
  setLanguageOverrideForTests(lang);
  try {
    const state = {
      ...browserPreviewState,
      paired: true,
      sync_state: 'connected',
      connection_route: 'lan',
      ...patch,
      setup_status: {
        ...browserPreviewState.setup_status,
        sunshine_reachable: true,
        tailscale_install_status: 'ready',
        tailscale_three_state: tailscaleState,
        tailscale_matched_name: lang === 'zh' ? '验收 Mac' : 'Studio Mac',
        tailscale_matched_host: '100.64.0.2',
        ...patch.setup_status,
      },
    };
    return renderToStaticMarkup(createElement(OnboardingWizard, { state }));
  } finally {
    setLanguageOverrideForTests(null);
  }
}

test('already-paired Mac with SunDeck offline shows the Tailscale result and preserves the fallback (EN & ZH)', () => {
  const enHtml = renderWizard('mac_offline', { sync_state: 'reconnecting' }, 'en');
  assert.match(enHtml, /Studio Mac is on Tailscale, but SunDeck isn&#x27;t running or reachable yet/);
  assert.match(enHtml, /Pairing is saved/);
  assert.match(enHtml, /Rescan/);
  assert.equal(CJK_RE.test(enHtml), false, 'English UI must not leak Chinese characters');

  const zhHtml = renderWizard('mac_offline', { sync_state: 'reconnecting' }, 'zh');
  assert.match(zhHtml, /验收 Mac 已安装 Tailscale，但尚未运行 SunDeck/);
  assert.match(zhHtml, /已保存配对/);
  assert.match(zhHtml, /重新扫描/);
});

test('a LAN-ready Mac does not hide the empty Tailscale account result (EN & ZH)', () => {
  const enHtml = renderWizard('no_mac', {}, 'en');
  assert.match(enHtml, /No Mac found on this Tailscale account/);
  assert.match(enHtml, /Verify the picture in Moonlight/);
  assert.match(enHtml, /Rescan/);
  assert.equal(CJK_RE.test(enHtml), false, 'English UI must not leak Chinese characters');

  const zhHtml = renderWizard('no_mac', {}, 'zh');
  assert.match(zhHtml, /当前 Tailscale 账号下无 Mac/);
  assert.match(zhHtml, /在 Moonlight 中验证画面/);
  assert.match(zhHtml, /重新扫描/);
});

test('an online Tailscale Mac remains selectable for first-time pairing (EN & ZH)', () => {
  const enHtml = renderWizard('found_online', { paired: false }, 'en');
  assert.match(enHtml, /SunDeck on Studio Mac is reachable over Tailscale/);
  assert.match(enHtml, /Pair/);
  assert.equal(CJK_RE.test(enHtml), false, 'English UI must not leak Chinese characters');

  const zhHtml = renderWizard('found_online', { paired: false }, 'zh');
  assert.match(zhHtml, /验收 Mac 上的 SunDeck 可通过 Tailscale 连接/);
  assert.match(zhHtml, /完成配对/);
});

test('address pairing stays available with a discovered Mac and with no discovery result (EN & ZH)', () => {
  const discoveredEn = { server_name: 'Studio Mac', host: '192.168.3.72', port: 48100, fp_prefix: '' };
  for (const hosts of [[], [discoveredEn]]) {
    const html = renderWizard('no_mac', { paired: false, setup_status: { discovered_lan_macs: hosts } }, 'en');
    assert.match(html, /Paste one-click pairing link.*Enter address manually/);
    assert.equal(CJK_RE.test(html), false, 'English UI must not leak Chinese characters');
  }

  const discoveredZh = { server_name: '验收 Mac', host: '192.168.3.72', port: 48100, fp_prefix: '' };
  for (const hosts of [[], [discoveredZh]]) {
    const html = renderWizard('no_mac', { paired: false, setup_status: { discovered_lan_macs: hosts } }, 'zh');
    assert.match(html, /粘贴一键配对口令.*手动输入地址/);
  }
});

test('language detection defaults to English and KeymapPanel uses Windows Shortcuts without UU branding', () => {
  assert.equal(detectSystemLanguage(['en-US']), 'en');
  assert.equal(detectSystemLanguage(['ja-JP']), 'en');
  assert.equal(detectSystemLanguage([]), 'en');
  assert.equal(detectSystemLanguage([], 'zh-TW'), 'zh');
  assert.equal(detectSystemLanguage(['zh-CN']), 'zh');
  assert.equal(detectSystemLanguage(['zh-TW']), 'zh');

  assert.equal(keymapModeTitle('uu_office', 'en'), 'Windows Shortcuts (Ctrl ↔ ⌘)');
  assert.equal(keymapModeTitle('uu_office', 'zh'), 'Windows 办公快捷键 (Ctrl ↔ ⌘)');

  setLanguageOverrideForTests('en');
  const enKeymapHtml = renderToStaticMarkup(createElement(KeymapPanel, { state: browserPreviewState }));
  setLanguageOverrideForTests(null);
  assert.match(enKeymapHtml, /Windows Shortcuts \(Ctrl ↔ ⌘\)/);
  assert.equal(CJK_RE.test(enKeymapHtml), false, 'English KeymapPanel must not leak Chinese');
  assert.equal(/\bUU\b/i.test(enKeymapHtml), false, 'UI must not contain UU branding');
});

test('the dashboard and dock localize Chinese possessives in Mac model names', () => {
  const originalName = browserPreviewState.server_name;
  const originalWindow = globalThis.window;
  try {
    globalThis.window = {};
    browserPreviewState.server_name = 'Alex的Mac mini';
    setLanguageOverrideForTests('en');
    const dashboard = renderToStaticMarkup(createElement(App));
    assert.match(dashboard, /<h1[^>]*>Alex&#x27;s Mac mini<\/h1>/);
    assert.doesNotMatch(dashboard, /Alex的Mac mini/);
    assert.match(
      renderToStaticMarkup(createElement(SessionPanel, { state: browserPreviewState })),
      /Alex&#x27;s Mac mini/,
    );

    browserPreviewState.server_name = 'Alex的工作站';
    assert.match(renderToStaticMarkup(createElement(App)), /<h1[^>]*>Alex的工作站<\/h1>/);

    browserPreviewState.server_name = 'Alex的Mac mini';
    setLanguageOverrideForTests('zh');
    assert.match(renderToStaticMarkup(createElement(App)), /<h1[^>]*>Alex的Mac mini<\/h1>/);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
    browserPreviewState.server_name = originalName;
    setLanguageOverrideForTests(null);
  }
});

test('session panel shares the local clipboard switch and hides legacy controls', () => {
  const state = {
    ...browserPreviewState,
    clipboard_paused: true,
    setup_status: { ...browserPreviewState.setup_status, companion_session_status: 'unknown', lan_return_available: true },
  };
  setLanguageOverrideForTests('en');
  try {
    const html = renderToStaticMarkup(createElement(SessionPanel, { state }));
    assert.match(html, /Bidirectional clipboard on this PC/);
    assert.match(html, /Paused on this PC/);
    assert.match(html, /Entitlement unknown/);
    assert.doesNotMatch(html, /Back on local network|End Stream|Sleep/);
    assert.equal(CJK_RE.test(html), false);
  } finally {
    setLanguageOverrideForTests(null);
  }

  setLanguageOverrideForTests('zh');
  try {
    const html = renderToStaticMarkup(createElement(SessionPanel, { state }));
    assert.match(html, /此电脑的双向剪贴板/);
    assert.match(html, /已在此电脑暂停/);
  } finally {
    setLanguageOverrideForTests(null);
  }
});

test('activation review is specific to the connection, target Mac and encrypted copy', async () => {
  const { activationReviewId } = await vite.ssrLoadModule('/src/hostLicense.ts');
  const state = {
    ...browserPreviewState,
    paired: true,
    active_device_id: 'mac-a',
    device_generation: 4,
    sync_state: 'connected',
    license: { ...browserPreviewState.license, connection_generation: 2 },
  };
  const record = { slot: 'global', revision: 'first-encrypted-revision' };
  const reviewed = activationReviewId(state, record);
  assert.ok(reviewed);
  assert.notEqual(reviewed, activationReviewId(state));
  assert.equal(activationReviewId({ ...state, sync_state: 'reconnecting' }, record), null);
  assert.notEqual(reviewed, activationReviewId({ ...state, active_device_id: 'mac-b' }, record));
  assert.notEqual(reviewed, activationReviewId({
    ...state, license: { ...state.license, connection_generation: 4 },
  }, record));
  assert.notEqual(reviewed, activationReviewId(state, { ...record, revision: 'replacement' }));
});

test('the WebView bridge exposes the shared transfer window and retires blind file commands', async () => {
  const bridge = await vite.ssrLoadModule('/src/bridge.ts');
  assert.equal(typeof bridge.openFileTransfers, 'function');
  for (const retired of ['chooseFiles', 'sendDroppedFiles', 'cancelDownload', 'openReceivedFile',
    'openInboxFolder', 'onDockFileToast', 'setHotkey']) {
    assert.equal(bridge[retired], undefined, retired);
  }
});

test('dashboard keeps the picture first through data loss and hides stale entitlement', () => {
  const originalWindow = globalThis.window;
  const oldState = { ...browserPreviewState };
  try {
    globalThis.window = {};
    setLanguageOverrideForTests('en');
    Object.assign(browserPreviewState, {
      sync_state: 'reconnecting',
      moonlight_streaming: true,
      license: { ...oldState.license, status: 'expired', tier: 'expired' },
      setup_status: { ...oldState.setup_status, companion_session_status: 'confirmed',
        active_stream_route: 'lan', active_stream_target_hz: 120 },
    });
    const dashboard = renderToStaticMarkup(createElement(App));
    assert.match(dashboard, /Return to Mac Stream/);
    assert.match(dashboard, /Local network · Target 120 Hz/);
    assert.match(dashboard, /Entitlement unknown/);
    assert.doesNotMatch(dashboard, /Activate this Mac|Drop files|Open Inbox/);
  } finally {
    Object.assign(browserPreviewState, oldState);
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
    setLanguageOverrideForTests(null);
  }
});

test('dashboard reports reclaimed data while keeping picture and companion routes distinct', () => {
  const originalWindow = globalThis.window;
  const oldState = { ...browserPreviewState };
  try {
    globalThis.window = {};
    setLanguageOverrideForTests('en');
    Object.assign(browserPreviewState, {
      sync_state: 'connected',
      connection_route: 'lan',
      remote_state: { ...oldState.remote_state, remote_data_paused: true },
      setup_status: { ...oldState.setup_status, companion_session_status: 'unknown',
        active_stream_route: 'remote', active_stream_route_tier: 'derp_relay' },
    });
    const dashboard = renderToStaticMarkup(createElement(App));
    assert.match(dashboard, /Data access stopped\. Check the picture in Moonlight/);
    assert.match(dashboard, /Companion route · Local network/);
    assert.match(dashboard, /Picture route to verify · Tailscale relay/);
    assert.doesNotMatch(dashboard, /Connect again|Return to Mac Stream/);
  } finally {
    Object.assign(browserPreviewState, oldState);
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
    setLanguageOverrideForTests(null);
  }
});

test('the dock exposes the seven approved actions in order', async () => {
  const { default: Dock } = await vite.ssrLoadModule('/src/dock/FloatingDockApp.tsx');
  const originalWindow = globalThis.window;
  try {
    globalThis.window = {};
    setLanguageOverrideForTests('en');
    const html = renderToStaticMarkup(createElement(Dock));
    assert.deepEqual(Array.from(html.matchAll(/data-dock-item="([^"]+)"/g), (match) => match[1]),
      ['display', 'quality', 'keymap', 'files', 'session', 'windows', 'end']);
    assert.match(html, /File Transfers/);
    assert.doesNotMatch(html, /Files &amp; Clipboard|Switch to Direct HD/);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
    setLanguageOverrideForTests(null);
  }
});

test('the WebView bridge keeps transfer, clipboard, and picture actions distinct', async () => {
  const bridge = await vite.ssrLoadModule('/src/bridge.ts');
  const originalWindow = globalThis.window;
  const messages = [];
  try {
    globalThis.window = { chrome: { webview: { postMessage: (message) => messages.push(message) } } };
    bridge.openFileTransfers();
    bridge.setClipboardPaused(true);
    bridge.switchToWindows();
    bridge.returnToRemote();
    assert.deepEqual(messages, [
      { type: 'open_file_transfers' },
      { type: 'set_clipboard_paused', paused: true },
      { type: 'switch_to_windows' },
      { type: 'return_to_remote' },
    ]);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
  }
});

test('reclaim overrides stale confirmation and reopening data does not restore the old picture', async () => {
  const { Dashboard } = await vite.ssrLoadModule('/src/Dashboard.tsx');
  const state = {
    ...browserPreviewState, sync_state: 'connected', moonlight_streaming: true, clipboard_paused: false,
    license: { ...browserPreviewState.license, tier: 'pro' },
    setup_status: { ...browserPreviewState.setup_status, companion_session_status: 'confirmed',
      picture_previously_confirmed: true, active_stream_route: 'lan' },
    remote_state: { ...browserPreviewState.remote_state, remote_data_paused: true,
      clipboard_sync_enabled: true, capabilities: { clipboard_text: true, remote_control: true } },
  };
  const render = component => renderToStaticMarkup(createElement(component, { state }));
  setLanguageOverrideForTests('en');
  try {
    assert.match(render(Dashboard), /Picture route to verify/);
    assert.doesNotMatch(render(SessionPanel), /Sync is on for this session/);
    state.setup_status.companion_session_status = 'unknown';
    state.remote_state.remote_data_paused = false;
    assert.match(render(Dashboard), /Check the current picture/);
    assert.doesNotMatch(render(Dashboard), /Return to Mac Stream/);
    state.setup_status.companion_session_status = 'confirmed';
    assert.match(render(SessionPanel), /Sync is on for this session/);
    assert.match(render(Dashboard), /Return to Mac Stream/);
  } finally {
    setLanguageOverrideForTests(null);
  }
});

test('dashboard allows connecting again when session status is unknown and Moonlight is not streaming', async () => {
  const { Dashboard } = await vite.ssrLoadModule('/src/Dashboard.tsx');
  const state = {
    ...browserPreviewState, sync_state: 'connected', moonlight_installed: true, moonlight_streaming: false,
    license: { ...browserPreviewState.license, tier: 'pro' },
    setup_status: { ...browserPreviewState.setup_status, companion_session_status: 'unknown',
      picture_previously_confirmed: false, active_stream_route: 'lan', stream_launching: false },
    remote_state: { ...browserPreviewState.remote_state, remote_data_paused: false },
  };
  const render = () => renderToStaticMarkup(createElement(Dashboard, { state }));
  setLanguageOverrideForTests('en');
  try {
    assert.match(render(), /Check the current picture/);
    assert.match(render(), /Connect again/);
    state.moonlight_streaming = true;
    assert.match(render(), /Check the current picture/);
    assert.doesNotMatch(render(), /Connect again/);
  } finally {
    setLanguageOverrideForTests(null);
  }
});

test('native state exposes quality preset fields and switch_to_windows minimizes Moonlight instead of opening Dashboard', async () => {
  const { readFileSync } = await import('node:fs');
  const mainCpp = readFileSync(new URL('../../src/main.cpp', import.meta.url), 'utf8');
  const buildStateStart = mainCpp.indexOf('nlohmann::json AppContext::BuildStateJson()');
  const buildStateEnd = mainCpp.indexOf('bool SaveSettings(', buildStateStart);
  const buildStateBody = mainCpp.slice(buildStateStart, buildStateEnd);
  assert.match(buildStateBody, /"quality_preset"/);
  assert.match(buildStateBody, /"refresh_policy"/);
  assert.match(buildStateBody, /"vsync_override"/);
  assert.match(buildStateBody, /"frame_pacing_override"/);
  assert.match(mainCpp, /else if \(type == "switch_to_windows"\)\s*\{[^}]*SwitchToWindowsDesktop\(\)/);
  assert.match(mainCpp, /else if \(type == "return_to_remote"\)\s*\{[^}]*ReturnToMoonlight\(ctx\.MatchedStream\(true\)\)/);
  assert.match(mainCpp, /else if \(type == "disconnect_moonlight"\)\s*\{[^}]*const auto stream = ctx\.MatchedStream\(\);\s*if \(stream && ::PostMessageW\(stream, WM_CLOSE, 0, 0\)/);
  assert.match(mainCpp, /wasPaused && ctx\.moonlightStreaming && !ctx\.activeStreamRoute\.empty\(\) && ctx\.sync[\s\S]*BeginStreamIntent\(\)/);
  const trayCpp = readFileSync(new URL('../../src/ui/TrayController.cpp', import.meta.url), 'utf8');
  assert.match(trayCpp, /返回远程画面\(&R\)/);
});
