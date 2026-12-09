import { useEffect, useState } from 'react';

export type LanguagePreference = 'system' | 'en' | 'zh';
export type ResolvedLanguage = 'en' | 'zh';

export const LANGUAGE_STORAGE_KEY = 'sundeck_language_preference';

export function formatMacDisplayName(name: string, lang: ResolvedLanguage): string {
  if (lang !== 'en') return name;

  // macOS can generate computer names from an owner's name and the Mac model.
  return name.replace(
    /^(\S.*?)\s*的\s*((?:Mac (?:mini|Studio|Pro)|MacBook(?: Air| Pro)?|iMac(?: Pro)?)(?: \(\d+\))?)$/i,
    "$1's $2",
  );
}

let testLanguageOverride: ResolvedLanguage | null = null;
const listeners = new Set<() => void>();

export function detectSystemLanguage(
  languages?: readonly string[],
  fallbackLang?: string,
): ResolvedLanguage {
  const candidates: string[] = [];
  if (languages !== undefined) {
    candidates.push(...languages);
  } else if (typeof navigator !== 'undefined') {
    if (Array.isArray(navigator.languages) && navigator.languages.length > 0) {
      candidates.push(...navigator.languages);
    } else if (navigator.language) {
      candidates.push(navigator.language);
    }
  }
  if (fallbackLang) {
    candidates.push(fallbackLang);
  }
  const primary = (candidates[0] ?? '').trim().toLowerCase();
  if (primary === 'zh' || primary.startsWith('zh-') || primary.startsWith('zh_')) {
    return 'zh';
  }
  // English is always first priority and fallback.
  return 'en';
}

export function loadLanguagePreference(): LanguagePreference {
  try {
    if (typeof window !== 'undefined' && window.localStorage) {
      const raw = window.localStorage.getItem(LANGUAGE_STORAGE_KEY);
      if (raw === 'system' || raw === 'en' || raw === 'zh') {
        return raw;
      }
    }
  } catch {
    // Ignore storage access failures in sandboxed contexts.
  }
  return 'system';
}

export function resolveLanguage(pref: LanguagePreference = loadLanguagePreference()): ResolvedLanguage {
  if (testLanguageOverride !== null) {
    return testLanguageOverride;
  }
  if (pref === 'en' || pref === 'zh') {
    return pref;
  }
  return detectSystemLanguage();
}

export function setLanguagePreference(pref: LanguagePreference): void {
  try {
    if (typeof window !== 'undefined' && window.localStorage) {
      window.localStorage.setItem(LANGUAGE_STORAGE_KEY, pref);
    }
  } catch {
    // Ignore storage errors.
  }
  for (const listener of listeners) {
    listener();
  }
}

export function setLanguageOverrideForTests(lang: ResolvedLanguage | null): void {
  testLanguageOverride = lang;
  for (const listener of listeners) {
    listener();
  }
}

export function t(en: string, zh: string, lang?: ResolvedLanguage): string {
  return (lang ?? resolveLanguage()) === 'zh' ? zh : en;
}

export function useLanguage(): {
  preference: LanguagePreference;
  lang: ResolvedLanguage;
  setPreference: (pref: LanguagePreference) => void;
  t: (en: string, zh: string) => string;
} {
  const [preference, setPrefState] = useState<LanguagePreference>(() => loadLanguagePreference());
  const [, setTick] = useState(0);

  useEffect(() => {
    const notify = () => {
      setPrefState(loadLanguagePreference());
      setTick((n) => n + 1);
    };
    listeners.add(notify);
    const onStorage = (event: StorageEvent) => {
      if (event.key === LANGUAGE_STORAGE_KEY) {
        notify();
      }
    };
    if (typeof window !== 'undefined') {
      window.addEventListener('storage', onStorage);
    }
    return () => {
      listeners.delete(notify);
      if (typeof window !== 'undefined') {
        window.removeEventListener('storage', onStorage);
      }
    };
  }, []);

  const lang = resolveLanguage(preference);
  return {
    preference,
    lang,
    setPreference: (next: LanguagePreference) => {
      setLanguagePreference(next);
    },
    t: (en: string, zh: string) => (lang === 'zh' ? zh : en),
  };
}
