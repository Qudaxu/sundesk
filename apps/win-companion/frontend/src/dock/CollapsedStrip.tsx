import { useEffect, useRef, type DragEvent } from 'react';
import { SlidersHorizontal } from 'lucide-react';
import { dockSetTopOffset } from '../bridge';
import { useLanguage } from '../i18n';

interface Props {
  visible: boolean;
  expanded: boolean;
  unread: boolean;
  onReveal: () => void;
  onToggle: () => void;
  onDragState: (dragging: boolean) => void;
  onFileDrag: (event: DragEvent, dropped: boolean) => void;
}

export function CollapsedStrip({ visible, expanded, unread, onReveal, onToggle, onDragState, onFileDrag }: Props) {
  const { t } = useLanguage();
  const press = useRef<{
    element: HTMLButtonElement;
    start: number;
    applied: number;
    moved: boolean;
    pointer: number;
  } | null>(null);

  useEffect(() => {
    const move = (event: PointerEvent) => {
      const current = press.current;
      if (!current || current.pointer !== event.pointerId) return;
      const delta = Math.round(event.screenY - current.start);
      if (!current.moved && Math.abs(delta) <= 4) return;
      // WebView reports screenY in logical pixels. The native host scales the
      // resulting offset against the monitor displaying the stream.
      current.moved = true;
      if (delta !== current.applied) {
        dockSetTopOffset({ delta_y: delta - current.applied, persist: false });
        current.applied = delta;
      }
    };

    const finish = (event: PointerEvent) => {
      const current = press.current;
      if (!current || current.pointer !== event.pointerId) return;
      press.current = null;
      if (current.element.hasPointerCapture(event.pointerId)) {
        current.element.releasePointerCapture(event.pointerId);
      }
      if (current.moved) dockSetTopOffset({ delta_y: 0, persist: true });
      else if (event.type === 'pointerup') onToggle();
      onDragState(false);
    };

    window.addEventListener('pointermove', move, true);
    window.addEventListener('pointerup', finish, true);
    window.addEventListener('pointercancel', finish, true);
    window.addEventListener('lostpointercapture', finish, true);
    return () => {
      window.removeEventListener('pointermove', move, true);
      window.removeEventListener('pointerup', finish, true);
      window.removeEventListener('pointercancel', finish, true);
      window.removeEventListener('lostpointercapture', finish, true);
    };
  }, [onToggle, onDragState]);

  return (
    <button
      type="button"
      aria-label={t('SunDeck floating dock — drag vertically to reposition', 'SunDeck 控制坞，可上下拖动')}
      aria-expanded={expanded}
      data-dock-hit
      className={visible
        ? 'sd-dock-surface relative flex h-10 w-10 shrink-0 touch-none items-center justify-center rounded-[9px]'
        : 'relative flex h-[52px] w-[8px] shrink-0 touch-none items-center justify-center'}
      onPointerEnter={onReveal}
      onFocus={onReveal}
      onClick={(event) => { if (event.detail === 0) onToggle(); }}
      onPointerDown={(event) => {
        if (event.button !== 0 || press.current) return;
        event.currentTarget.setPointerCapture(event.pointerId);
        press.current = {
          element: event.currentTarget, start: event.screenY, applied: 0,
          moved: false, pointer: event.pointerId,
        };
        onDragState(true);
      }}
      onDragOver={(event) => onFileDrag(event, false)}
      onDrop={(event) => onFileDrag(event, true)}
    >
      {visible ? <SlidersHorizontal size={17} /> : (
        <span
          aria-hidden="true"
          data-dock-grip
          className="h-9 w-1.5 rounded-full border border-[var(--sd-bg-surface)] bg-[var(--sd-text-secondary)]"
        />
      )}
      {unread && (
        <span className={`absolute top-1 rounded-full bg-[var(--sd-accent)] ${
          visible ? 'right-1 size-1.5' : 'right-0.5 size-1'
        }`} />
      )}
    </button>
  );
}
