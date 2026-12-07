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

const { OnboardingWizard } = await vite.ssrLoadModule('/src/onboarding/OnboardingWizard.tsx');
const { browserPreviewState } = await vite.ssrLoadModule('/src/bridge.ts');

function renderWizard(tailscaleState, patch = {}) {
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
      tailscale_matched_name: '验收 Mac',
      tailscale_matched_host: '100.64.0.2',
      ...patch.setup_status,
    },
  };
  return renderToStaticMarkup(createElement(OnboardingWizard, { state }));
}

test('already-paired Mac with SunDeck offline shows the Tailscale result and preserves the fallback', () => {
  const html = renderWizard('mac_offline', { sync_state: 'reconnecting' });
  assert.match(html, /验收 Mac 已安装 Tailscale，但尚未运行 SunDeck/);
  assert.match(html, /已保存配对/);
  assert.match(html, /重新扫描/);
});

test('a LAN-ready Mac does not hide the empty Tailscale account result', () => {
  const html = renderWizard('no_mac');
  assert.match(html, /当前 Tailscale 账号下无 Mac/);
  assert.match(html, /一切准备就绪/);
  assert.match(html, /重新扫描/);
});

test('an online Tailscale Mac remains selectable for first-time pairing', () => {
  const html = renderWizard('found_online', { paired: false });
  assert.match(html, /验收 Mac 上的 SunDeck 可通过 Tailscale 连接/);
  assert.match(html, /完成配对/);
});

test('address pairing stays available with a discovered Mac and with no discovery result', () => {
  const discovered = { server_name: '验收 Mac', host: '192.168.3.72', port: 48100, fp_prefix: '' };
  for (const hosts of [[], [discovered]]) {
    const html = renderWizard('no_mac', { paired: false, setup_status: { discovered_lan_macs: hosts } });
    assert.match(html, /其他配对方式.*手动输入地址.*粘贴一键配对口令/);
  }
});
