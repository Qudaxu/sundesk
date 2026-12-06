import type { DisplayScaleMode, KeymapMode, RemoteHostState } from '../bridge';

export function formatBytes(bytes: number): string {
  if (bytes >= 1073741824) return `${(bytes / 1073741824).toFixed(1)} GB`;
  if (bytes >= 1048576) return `${(bytes / 1048576).toFixed(1)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

const SCALE_LABELS: Record<DisplayScaleMode, string> = {
  auto: '自动推荐',
  hidpi_3x: '超清 3x',
  hidpi_2x: '超清 2x',
  hidpi_1_5x: '适中 1.5x',
  hidpi_1_25x: '轻度 1.25x',
  native_1x: '原生 1x',
};

export function scaleModeLabel(mode: string): string {
  return SCALE_LABELS[mode as DisplayScaleMode] ?? mode;
}

export function keymapShortBadge(remote: RemoteHostState | null): { text: string; paused: boolean } {
  if (!remote) return { text: '键位', paused: false };
  if (remote.keymap_paused) return { text: '已暂停', paused: true };
  switch (remote.keymap_mode) {
    case 'uu_office':
      return { text: '办公', paused: false };
    case 'mac_physical':
      return { text: 'Mac', paused: false };
    case 'bypass':
      return { text: '直通', paused: false };
    default:
      return { text: '键位', paused: false };
  }
}

export function keymapModeTitle(mode: KeymapMode): string {
  switch (mode) {
    case 'uu_office':
      return 'Windows 办公';
    case 'mac_physical':
      return 'Mac 键盘手感';
    case 'bypass':
      return '原始直通';
  }
}

export function friendlyTransferError(code?: string, fallback?: string): string {
  switch (code) {
    case 'FILE_OFFER_EXPIRED':
      return '文件已过期，请在 Mac 端重发';
    case 'FILE_OFFER_NOT_FOUND':
      return '传输令牌已失效，请在 Mac 端重发';
    case 'FILE_OFFER_CANCELLED':
      return '传输已取消';
    case 'FILE_INSUFFICIENT_SPACE':
      return '磁盘空间不足';
    case 'FILE_INVALID_FILENAME':
      return '暂不支持整个文件夹或非法文件名';
    case 'FILE_HASH_MISMATCH':
      return '文件完整性校验失败，请重试';
    case 'LICENSE_PRO_REQUIRED':
      return '试用已到期，请激活 SunDeck 永久授权';
    case 'CONTROL_DISPLAY_NOT_ACTIVE':
      return 'Mac 虚拟屏当前未激活，请先建立桌面会话';
    default:
      return fallback && fallback.length > 0 ? fallback : '传输失败，请重试';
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
