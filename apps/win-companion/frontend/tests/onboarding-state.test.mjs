import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';

// The WebView receives the object returned by BuildStateJson. Guard its native
// contract here because the Windows-only AppContext cannot run in frontend tests.
test('native WebView state reports the persisted onboarding completion flag', async () => {
  const source = await readFile(new URL('../../src/main.cpp', import.meta.url), 'utf8');
  const buildState = source.match(/nlohmann::json AppContext::BuildStateJson\(\) const \{([\s\S]*?)\r?\n\}\s+bool SaveSettings/);
  assert.ok(buildState, 'native WebView state builder must exist');
  assert.match(buildState[1], /\{\s*"onboarding_completed"\s*,\s*onboardingCompleted\s*\}/);
});
