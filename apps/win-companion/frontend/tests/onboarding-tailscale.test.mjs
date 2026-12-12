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
const { LanReturnBanner } = await vite.ssrLoadModule('/src/LanReturnBanner.tsx');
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
  assert.match(enHtml, /All Set!/);
  assert.match(enHtml, /Rescan/);
  assert.equal(CJK_RE.test(enHtml), false, 'English UI must not leak Chinese characters');

  const zhHtml = renderWizard('no_mac', {}, 'zh');
  assert.match(zhHtml, /当前 Tailscale 账号下无 Mac/);
  assert.match(zhHtml, /一切准备就绪/);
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
    assert.match(html, /Other pairing options.*Enter address manually.*Paste one-click pairing link/);
    assert.equal(CJK_RE.test(html), false, 'English UI must not leak Chinese characters');
  }

  const discoveredZh = { server_name: '验收 Mac', host: '192.168.3.72', port: 48100, fp_prefix: '' };
  for (const hosts of [[], [discoveredZh]]) {
    const html = renderWizard('no_mac', { paired: false, setup_status: { discovered_lan_macs: hosts } }, 'zh');
    assert.match(html, /其他配对方式.*手动输入地址.*粘贴一键配对口令/);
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

test('LAN-return banner and dock SessionPanel render bilingual Direct HD switch prompt cleanly', () => {
  const lanReturnState = {
    ...browserPreviewState,
    connection_route: 'lan',
    route_tier: 'lan',
    setup_status: {
      ...browserPreviewState.setup_status,
      lan_return_available: true,
      active_stream_route: 'remote',
    },
  };

  setLanguageOverrideForTests('en');
  let enBannerHtml = '';
  let enSessionHtml = '';
  try {
    enBannerHtml = renderToStaticMarkup(createElement(LanReturnBanner, { compact: true }));
    enSessionHtml = renderToStaticMarkup(createElement(SessionPanel, { state: lanReturnState }));
  } finally {
    setLanguageOverrideForTests(null);
  }
  assert.match(enBannerHtml, /Back on local network · Switch to Direct HD/);
  assert.match(enSessionHtml, /Back on local network · Switch to Direct HD/);
  assert.equal(CJK_RE.test(enBannerHtml), false, 'English LanReturnBanner must not leak Chinese');
  assert.equal(CJK_RE.test(enSessionHtml), false, 'English SessionPanel must not leak Chinese');
  assert.equal(/\bUU\b/i.test(enSessionHtml), false, 'UI must not contain UU branding');

  setLanguageOverrideForTests('zh');
  let zhBannerHtml = '';
  let zhSessionHtml = '';
  try {
    zhBannerHtml = renderToStaticMarkup(createElement(LanReturnBanner, { compact: true }));
    zhSessionHtml = renderToStaticMarkup(createElement(SessionPanel, { state: lanReturnState }));
  } finally {
    setLanguageOverrideForTests(null);
  }
  assert.match(zhBannerHtml, /已回到局域网 · 切换局域网直连高清/);
  assert.match(zhSessionHtml, /已回到局域网 · 切换局域网直连高清/);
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

test('dock distinguishes unknown file entitlement from expired trial', async () => {
  const { FilesPanel } = await vite.ssrLoadModule('/src/dock/FilesPanel.tsx');
  const state = {
    ...browserPreviewState,
    paired: true,
    sync_state: 'connected',
    license: { ...browserPreviewState.license, tier: 'unknown' },
  };
  setLanguageOverrideForTests('en');
  try {
    const unknown = renderToStaticMarkup(createElement(FilesPanel, { state }));
    assert.match(unknown, /Check Mac status/);
    assert.doesNotMatch(unknown, /Trial ended|Activate|>Browse</);
    const expired = renderToStaticMarkup(createElement(FilesPanel, {
      state: { ...state, license: { ...state.license, tier: 'expired' } },
    }));
    assert.match(expired, /Trial ended/);
    assert.match(expired, />Activate</);
  } finally {
    setLanguageOverrideForTests(null);
  }
});
