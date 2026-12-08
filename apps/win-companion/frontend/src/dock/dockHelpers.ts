import type { DisplayScaleMode, KeymapMode, RemoteHostState } from '../bridge';
import { t, type ResolvedLanguage } from '../i18n';

export function formatBytes(bytes: number): string {
  if (bytes >= 1073741824) return `${(bytes / 1073741824).toFixed(1)} GB`;
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

export function scaleModeLabel(mode: string, lang?: ResolvedLanguage): string {
  switch (mode as DisplayScaleMode) {
    case 'auto':
      return t('Auto (HiDPI)', '自动推荐', lang);
    case 'hidpi_3x':
      return t('Retina 3x', '超清 3x', lang);
    case 'hidpi_2x':
      return t('Retina 2x', '超清 2x', lang);
    case 'hidpi_1_5x':
      return t('Balanced 1.5x', '适中 1.5x', lang);
    case 'hidpi_1_25x':
      return t('Light 1.25x', '轻度 1.25x', lang);
    case 'native_1x':
      return t('Native 1x', '原生 1x', lang);
    default:
      return mode;
  }
}

export function keymapShortBadge(
  remote: RemoteHostState | null,
  lang?: ResolvedLanguage,
): { text: string; paused: boolean } {
  if (!remote) return { text: t('Keys', '键位', lang), paused: false };
  if (remote.keymap_paused) return { text: t('Paused', '已暂停', lang), paused: true };
  switch (remote.keymap_mode) {
    case 'uu_office':
      return { text: t('Win', '办公', lang), paused: false };
    case 'mac_physical':
      return { text: 'Mac', paused: false };
    case 'bypass':
      return { text: t('Raw', '直通', lang), paused: false };
    default:
      return { text: t('Keys', '键位', lang), paused: false };
  }
}

export function keymapModeTitle(mode: KeymapMode, lang?: ResolvedLanguage): string {
  switch (mode) {
    case 'uu_office':
      return t('Windows Shortcuts (Ctrl ↔ ⌘)', 'Windows 办公快捷键 (Ctrl ↔ ⌘)', lang);
    case 'mac_physical':
      return t('Mac Physical Layout', 'Mac 键盘手感', lang);
    case 'bypass':
      return t('Direct Passthrough', '原始直通', lang);
  }
}

export function friendlyTransferError(
  code?: string,
  fallback?: string,
  lang?: ResolvedLanguage,
): string {
  switch (code) {
    case 'FILE_OFFER_EXPIRED':
      return t('File offer expired. Please resend from Mac.', '文件已过期，请在 Mac 端重发', lang);
    case 'FILE_OFFER_NOT_FOUND':
      return t('Transfer token expired. Please resend from Mac.', '传输令牌已失效，请在 Mac 端重发', lang);
    case 'FILE_OFFER_CANCELLED':
      return t('Transfer cancelled.', '传输已取消', lang);
    case 'FILE_INSUFFICIENT_SPACE':
      return t('Not enough disk space.', '磁盘空间不足', lang);
    case 'FILE_INVALID_FILENAME':
      return t('Folders and invalid filenames are not supported.', '暂不支持整个文件夹或非法文件名', lang);
    case 'FILE_HASH_MISMATCH':
      return t('File integrity check failed. Please retry.', '文件完整性校验失败，请重试', lang);
    case 'LICENSE_PRO_REQUIRED':
      return t('Trial ended — activate your SunDeck lifetime license.', '试用已到期，请激活 SunDeck 永久授权', lang);
    case 'CONTROL_DISPLAY_NOT_ACTIVE':
      return t('Mac virtual display is inactive. Start a stream first.', 'Mac 虚拟屏当前未激活，请先建立桌面会话', lang);
    default:
      return fallback && fallback.length > 0 ? fallback : t('Transfer failed. Please retry.', '传输失败，请重试', lang);
  }
}

export function containsDraggedFiles(dataTransfer: DataTransfer | null): boolean {
  return dataTransfer !== null &&
    (dataTransfer.types.includes('Files') || dataTransfer.files.length > 0);
}

export function hasDroppedDirectory(dataTransfer: DataTransfer): boolean {
  if (!dataTransfer.items) return false;
  for (let i = 0; i < dataTransfer.items.length; i += 1) {
    const item = dataTransfer.items[i] as DataTransferItem & {
      webkitGetAsEntry?: () => { isDirectory?: boolean } | null;
    };
    const entry = item.webkitGetAsEntry?.();
    if (entry?.isDirectory) return true;
  }
  return false;
}
