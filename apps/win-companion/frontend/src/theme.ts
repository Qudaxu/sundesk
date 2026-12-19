export type ThemePreference = 'system' | 'light' | 'dark';

export const THEME_STORAGE_KEY = 'sundeck_theme_preference';

export function loadThemePreference(): ThemePreference {
  try {
    if (typeof window !== 'undefined' && window.localStorage) {
      const raw = window.localStorage.getItem(THEME_STORAGE_KEY);
      if (raw === 'light' || raw === 'dark' || raw === 'system') return raw;
    }
  } catch {
    // ignore storage errors
  }
  return 'system';
}

export function resolveTheme(pref: ThemePreference): 'light' | 'dark' {
  if (pref === 'light' || pref === 'dark') return pref;
  if (typeof window !== 'undefined' && typeof window.matchMedia === 'function') {
    return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }
  return 'light';
}

export function applyThemePreference(pref: ThemePreference, persist = true): 'light' | 'dark' {
  const resolved = resolveTheme(pref);
  if (typeof document !== 'undefined') {
    document.documentElement.dataset.theme = resolved;
    document.documentElement.classList.toggle('dark', resolved === 'dark');
  }
  if (persist) {
    try {
      if (typeof window !== 'undefined' && window.localStorage) {
        window.localStorage.setItem(THEME_STORAGE_KEY, pref);
      }
    } catch {
      // ignore storage errors
    }
  }
  return resolved;
}

export function subscribeSystemTheme(
  pref: ThemePreference,
  onResolve?: (resolved: 'light' | 'dark') => void,
): () => void {
  const resolved = applyThemePreference(pref, false);
  onResolve?.(resolved);
  if (pref !== 'system' || typeof window === 'undefined' || typeof window.matchMedia !== 'function') {
    return () => {};
  }
  const mql = window.matchMedia('(prefers-color-scheme: dark)');
  const onChange = () => {
    const next = applyThemePreference('system', false);
    onResolve?.(next);
  };
  mql.addEventListener('change', onChange);
  return () => mql.removeEventListener('change', onChange);
}
