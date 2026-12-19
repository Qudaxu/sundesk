import {
  useEffect,
  useRef,
  type ElementType,
  type MouseEvent as ReactMouseEvent,
  type PointerEvent as ReactPointerEvent,
} from 'react';
import { motion } from 'motion/react';
import { SlidersHorizontal } from 'lucide-react';
import { dockSetTopOffset } from '../bridge';
import { useLanguage } from '../i18n';
import { canAnimateDom } from './dockHelpers';

interface Props {
  visible: boolean;
  expanded: boolean;
  unread: boolean;
  onReveal: () => void;
  onToggle: () => void;
  onDragState: (dragging: boolean) => void;
}

export function CollapsedStrip({ visible, expanded, unread, onReveal, onToggle, onDragState }: Props) {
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

  const animateDom = canAnimateDom();
  const TriggerButton: ElementType = animateDom ? motion.button : 'button';
  const motionProps = animateDom
    ? {
        whileHover: visible ? { scale: 1.03 } : undefined,
        whileTap: visible ? { scale: 0.94 } : undefined,
        transition: { type: 'spring', stiffness: 520, damping: 32 },
      }
    : {};

  return (
    <div data-dock-hit className="shrink-0">
      <TriggerButton
        type="button"
        aria-label={t('SunDeck floating dock — drag vertically to reposition', 'SunDeck 控制坞，可上下拖动')}
        aria-expanded={expanded}
        data-expanded={expanded ? 'true' : 'false'}
        {...motionProps}
        className={
          visible
            ? 'sd-dock-toggle tone-focus relative touch-none transition-colors duration-150'
            : 'sd-dock-grip-btn tone-focus relative touch-none'
        }
        onPointerEnter={onReveal}
        onFocus={onReveal}
        onClick={(event: ReactMouseEvent<HTMLButtonElement>) => {
          if (event.detail === 0) onToggle();
        }}
        onPointerDown={(event: ReactPointerEvent<HTMLButtonElement>) => {
          if (event.button !== 0 || press.current) return;
          event.currentTarget.setPointerCapture(event.pointerId);
          press.current = {
            element: event.currentTarget,
            start: event.screenY,
            applied: 0,
            moved: false,
            pointer: event.pointerId,
          };
          onDragState(true);
        }}
      >
        {visible ? (
          <SlidersHorizontal size={17} strokeWidth={1.75} aria-hidden="true" />
        ) : (
          <span
            aria-hidden="true"
            data-dock-grip
            className="h-9 w-1.5 rounded-[var(--tone-radius-pill)] border border-[var(--tone-bg-surface)] bg-[var(--tone-ink-muted)]"
          />
        )}
        {unread && (
          <span
            className={`absolute rounded-[var(--tone-radius-pill)] ${
              visible
                ? expanded
                  ? 'right-1.5 top-1.5 size-1.5 bg-[var(--tone-ink-on-primary)]'
                  : 'right-1.5 top-1.5 size-1.5 bg-[var(--tone-primary)]'
                : 'right-0.5 top-1 size-1 bg-[var(--tone-primary)]'
            }`}
            aria-hidden="true"
          />
        )}
      </TriggerButton>
    </div>
  );
}
