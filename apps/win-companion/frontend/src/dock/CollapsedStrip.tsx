import { useEffect, useRef, useState } from 'react';
import { dockSetTopOffset } from '../bridge';
import { hasDroppedDirectory } from './dockHelpers';

interface CollapsedStripProps {
  onExpand: () => void;
  onExpandFilesWithDrop: (files: File[], hasFolder: boolean) => void;
}

export function CollapsedStrip({ onExpand, onExpandFilesWithDrop }: CollapsedStripProps) {
  const [hovered, setHovered] = useState(false);
  const [draggingVertically, setDraggingVertically] = useState(false);
  const hoverTimerRef = useRef<number | null>(null);
  const pointerRef = useRef<{ startScreenY: number; lastScreenY: number; moved: boolean } | null>(null);

  useEffect(() => {
    return () => {
      if (hoverTimerRef.current !== null) {
        window.clearTimeout(hoverTimerRef.current);
      }
    };
  }, []);

  const clearHoverTimer = () => {
    if (hoverTimerRef.current !== null) {
      window.clearTimeout(hoverTimerRef.current);
      hoverTimerRef.current = null;
    }
  };

  return (
    <div
      className="flex h-[52px] w-[10px] items-center justify-end"
      style={{ cursor: draggingVertically ? 'ns-resize' : 'pointer' }}
      title="悬停或点击展开 SunDeck 控制坞；按住可上下拖动位置；拖入文件直接发往 Mac"
      onMouseEnter={() => {
        setHovered(true);
        clearHoverTimer();
        hoverTimerRef.current = window.setTimeout(() => {
          onExpand();
        }, 150);
      }}
      onMouseLeave={() => {
        setHovered(false);
        clearHoverTimer();
      }}
      onPointerDown={(e) => {
        clearHoverTimer();
        e.currentTarget.setPointerCapture(e.pointerId);
        pointerRef.current = { startScreenY: e.screenY, lastScreenY: e.screenY, moved: false };
      }}
      onPointerMove={(e) => {
        if (!pointerRef.current) return;
        const totalDelta = Math.abs(e.screenY - pointerRef.current.startScreenY);
        if (totalDelta > 4) {
          pointerRef.current.moved = true;
          setDraggingVertically(true);
          const stepDelta = Math.round(e.screenY - pointerRef.current.lastScreenY);
          if (stepDelta !== 0) {
            pointerRef.current.lastScreenY = e.screenY;
            dockSetTopOffset({ delta_y: stepDelta });
          }
        }
      }}
      onPointerUp={(e) => {
        if (e.currentTarget.hasPointerCapture(e.pointerId)) {
          e.currentTarget.releasePointerCapture(e.pointerId);
        }
        const wasMoved = pointerRef.current?.moved ?? false;
        pointerRef.current = null;
        setDraggingVertically(false);
        if (!wasMoved) {
          onExpand();
        }
      }}
      onDragEnter={(e) => {
        e.preventDefault();
        clearHoverTimer();
        onExpandFilesWithDrop([], false);
      }}
      onDragOver={(e) => {
        e.preventDefault();
        e.dataTransfer.dropEffect = 'copy';
      }}
      onDrop={(e) => {
        e.preventDefault();
        onExpandFilesWithDrop(Array.from(e.dataTransfer.files), hasDroppedDirectory(e.dataTransfer));
      }}
    >
      <div
        className="h-[44px] w-[5px] rounded-l-[3px] transition-opacity duration-150"
        style={{
          opacity: hovered || draggingVertically ? 0.9 : 0.3,
          background: 'rgba(248, 250, 252, 0.92)',
          borderTop: '1px solid rgba(15, 23, 42, 0.45)',
          borderBottom: '1px solid rgba(15, 23, 42, 0.45)',
          borderLeft: '1px solid rgba(15, 23, 42, 0.45)',
          boxShadow: '0 1px 4px rgba(0, 0, 0, 0.25)',
        }}
      />
    </div>
  );
}
