import { useState, useCallback, useEffect, useRef, useMemo } from 'react';
import { Stage, Layer, Rect, Text, Line, Group } from 'react-konva';
import type { CanvasElement, CanvasMessage, CanvasStyle } from './types';
import Konva from 'konva';

interface CanvasViewProps {
  messages: CanvasMessage[];
  onClear: () => void;
  onBack?: () => void;
}

interface CanvasState {
  width: number;
  height: number;
  background: string;
  elements: Map<string, CanvasElement>;
  scale: number;
  position: { x: number; y: number };
}

const DEFAULT_STATE: CanvasState = {
  width: 800,
  height: 600,
  background: '#1a1a2e',
  elements: new Map(),
  scale: 1,
  position: { x: 0, y: 0 },
};

export function CanvasView({ messages, onClear, onBack }: CanvasViewProps) {
  const [state, setState] = useState<CanvasState>(DEFAULT_STATE);
  const [containerSize, setContainerSize] = useState({ width: 800, height: 600 });
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const containerRef = useRef<HTMLDivElement>(null);
  const stageRef = useRef<Konva.Stage>(null);

  // Update container size on mount and resize
  useEffect(() => {
    const updateSize = () => {
      if (containerRef.current) {
        const rect = containerRef.current.getBoundingClientRect();
        setContainerSize({
          width: rect.width - 40,
          height: rect.height - 40,
        });
      }
    };

    updateSize();
    window.addEventListener('resize', updateSize);
    return () => window.removeEventListener('resize', updateSize);
  }, []);

  // Process incoming canvas messages
  useEffect(() => {
    for (const msg of messages) {
      switch (msg.type) {
        case 'canvas_init':
          setState((prev) => ({
            ...prev,
            width: msg.width ?? prev.width,
            height: msg.height ?? prev.height,
            background: msg.background ?? prev.background,
          }));
          break;

        case 'canvas_push':
          setState((prev) => {
            const newElements = new Map(prev.elements);
            for (const el of msg.elements) {
              newElements.set(el.id, el);
            }
            return { ...prev, elements: newElements };
          });
          break;

        case 'canvas_clear':
          setState((prev) => {
            if (!msg.element_ids || msg.element_ids.length === 0) {
              return { ...prev, elements: new Map() };
            }
            const newElements = new Map(prev.elements);
            for (const id of msg.element_ids) {
              newElements.delete(id);
            }
            return { ...prev, elements: newElements };
          });
          break;

        case 'canvas_remove':
          setState((prev) => {
            const newElements = new Map(prev.elements);
            for (const id of msg.ids) {
              newElements.delete(id);
            }
            return { ...prev, elements: newElements };
          });
          break;

        case 'canvas_error':
          console.error('Canvas error:', msg.code, msg.message);
          break;
      }
    }
  }, [messages]);

  const handleClearCanvas = useCallback(() => {
    setState((prev) => ({ ...prev, elements: new Map() }));
    onClear();
  }, [onClear]);

  const handleWheel = useCallback((e: Konva.KonvaEventObject<WheelEvent>) => {
    e.evt.preventDefault();
    const stage = stageRef.current;
    if (!stage) return;

    const oldScale = state.scale;
    const pointer = stage.getPointerPosition();
    if (!pointer) return;

    const mousePointTo = {
      x: (pointer.x - stage.x()) / oldScale,
      y: (pointer.y - stage.y()) / oldScale,
    };

    const direction = e.evt.deltaY > 0 ? -1 : 1;
    const newScale = direction > 0 ? oldScale * 1.1 : oldScale / 1.1;
    const clampedScale = Math.max(0.1, Math.min(5, newScale));

    setState((prev) => ({
      ...prev,
      scale: clampedScale,
      position: {
        x: pointer.x - mousePointTo.x * clampedScale,
        y: pointer.y - mousePointTo.y * clampedScale,
      },
    }));
  }, [state.scale]);

  const handleDragEnd = useCallback((e: Konva.KonvaEventObject<DragEvent>) => {
    setState((prev) => ({
      ...prev,
      position: {
        x: e.target.x(),
        y: e.target.y(),
      },
    }));
  }, []);

  const handleZoomIn = useCallback(() => {
    setState((prev) => ({
      ...prev,
      scale: Math.min(5, prev.scale * 1.2),
    }));
  }, []);

  const handleZoomOut = useCallback(() => {
    setState((prev) => ({
      ...prev,
      scale: Math.max(0.1, prev.scale / 1.2),
    }));
  }, []);

  const handleResetView = useCallback(() => {
    setState((prev) => ({
      ...prev,
      scale: 1,
      position: { x: 0, y: 0 },
    }));
  }, []);

  // Render individual elements
  const renderElement = useCallback(
    (el: CanvasElement): React.ReactNode => {
      const style: CanvasStyle = el.style ?? {};
      const isSelected = selectedId === el.id;

      const commonProps = {
        key: el.id,
        onClick: () => setSelectedId(el.id),
        onTap: () => setSelectedId(el.id),
      };

      switch (el.type) {
        case 'text':
          return (
            <Text
              {...commonProps}
              x={el.x}
              y={el.y}
              text={el.content ?? ''}
              fill={style.color ?? '#ffffff'}
              fontSize={style.fontSize ?? 16}
              fontFamily={style.fontFamily ?? 'system-ui, sans-serif'}
              fontStyle={style.fontWeight === 'bold' ? 'bold' : 'normal'}
              align={style.textAlign ?? 'left'}
              opacity={style.opacity ?? 1}
            />
          );

        case 'rectangle': {
          const rectWidth = el.width ?? 100;
          const rectHeight = el.height ?? 50;
          return (
            <Group key={el.id}>
              <Rect
                x={el.x}
                y={el.y}
                width={rectWidth}
                height={rectHeight}
                fill={style.fill ?? '#4A90D9'}
                stroke={isSelected ? '#e94560' : style.stroke}
                strokeWidth={isSelected ? 3 : (style.strokeWidth ?? 0)}
                cornerRadius={style.borderRadius ?? 0}
                opacity={style.opacity ?? 1}
                onClick={() => setSelectedId(el.id)}
                onTap={() => setSelectedId(el.id)}
              />
              {isSelected && (
                <Rect
                  x={el.x - 2}
                  y={el.y - 2}
                  width={rectWidth + 4}
                  height={rectHeight + 4}
                  stroke="#e94560"
                  strokeWidth={2}
                  dash={[4, 4]}
                  listening={false}
                />
              )}
            </Group>
          );
        }

        case 'line':
          return (
            <Line
              {...commonProps}
              x={0}
              y={0}
              points={[el.x1 ?? el.x, el.y1 ?? el.y, el.x2 ?? (el.x + 100), el.y2 ?? el.y]}
              stroke={style.stroke ?? '#ffffff'}
              strokeWidth={style.strokeWidth ?? 2}
              dash={style.strokeDasharray?.split(',').map(Number) ?? undefined}
              opacity={style.opacity ?? 1}
            />
          );

        case 'code': {
          const codeWidth = el.width ?? 400;
          const lines = (el.content ?? '').split('\n');
          const lineHeight = (style.fontSize ?? 14) * 1.5;
          const padding = 16;
          const codeHeight = Math.max(50, lines.length * lineHeight + padding * 2);

          return (
            <Group key={el.id} x={el.x} y={el.y}>
              {/* Background rect */}
              <Rect
                width={codeWidth}
                height={codeHeight}
                fill="#0d1117"
                cornerRadius={8}
                stroke={isSelected ? '#e94560' : '#30363d'}
                strokeWidth={isSelected ? 2 : 1}
                onClick={() => setSelectedId(el.id)}
                onTap={() => setSelectedId(el.id)}
              />
              {/* Language badge */}
              {el.language && (
                <Text
                  x={codeWidth - 70}
                  y={8}
                  text={el.language}
                  fill="#8b949e"
                  fontSize={11}
                  fontFamily="monospace"
                />
              )}
              {/* Code content */}
              <Text
                x={padding}
                y={padding}
                text={el.content ?? ''}
                fill="#c9d1d9"
                fontSize={style.fontSize ?? 14}
                fontFamily="ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace"
                width={codeWidth - padding * 2}
                lineHeight={lineHeight}
              />
            </Group>
          );
        }

        case 'image':
          // Note: Konva Image requires actual Image object, for now show placeholder
          return (
            <Group key={el.id} x={el.x} y={el.y}>
              <Rect
                width={el.width ?? 200}
                height={el.height ?? 150}
                fill="#2d2d44"
                stroke="#3a3a5c"
                strokeWidth={1}
                cornerRadius={4}
                onClick={() => setSelectedId(el.id)}
                onTap={() => setSelectedId(el.id)}
              />
              <Text
                x={10}
                y={(el.height ?? 150) / 2 - 10}
                text={`[Image: ${el.src ?? 'loading...'}]`}
                fill="#a0a0a0"
                fontSize={12}
                width={(el.width ?? 200) - 20}
                align="center"
              />
            </Group>
          );

        case 'group':
          return (
            <Group
              key={el.id}
              x={el.x}
              y={el.y}
              onClick={() => setSelectedId(el.id)}
              onTap={() => setSelectedId(el.id)}
            >
              {el.children?.map((child) =>
                renderElement({ ...child, id: `${el.id}_${child.id}` })
              )}
            </Group>
          );

        default:
          return null;
      }
    },
    [selectedId]
  );

  // Memoize rendered elements for performance
  const renderedElements = useMemo(() => {
    return Array.from(state.elements.values()).map(renderElement);
  }, [state.elements, renderElement]);

  return (
    <div className="canvas-container">
      {/* Header */}
      <div className="canvas-header">
        <div className="canvas-header-left">
          {onBack && (
            <button onClick={onBack} className="back-btn">
              <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
                <path d="M19 12H5M12 19l-7-7 7-7" />
              </svg>
              Back to Chat
            </button>
          )}
          <h3>Canvas</h3>
        </div>
        <div className="canvas-header-right">
          <span className="canvas-badge">{state.elements.size} elements</span>
          <button onClick={handleClearCanvas} className="clear-btn">
            Clear
          </button>
        </div>
      </div>

      {/* Toolbar */}
      <div className="canvas-toolbar">
        <div className="toolbar-group">
          <button onClick={handleZoomOut} className="toolbar-btn" title="Zoom Out">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
              <circle cx="11" cy="11" r="8" />
              <line x1="21" y1="21" x2="16.65" y2="16.65" />
              <line x1="8" y1="11" x2="14" y2="11" />
            </svg>
          </button>
          <span className="zoom-level">{Math.round(state.scale * 100)}%</span>
          <button onClick={handleZoomIn} className="toolbar-btn" title="Zoom In">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
              <circle cx="11" cy="11" r="8" />
              <line x1="21" y1="21" x2="16.65" y2="16.65" />
              <line x1="11" y1="8" x2="11" y2="14" />
              <line x1="8" y1="11" x2="14" y2="11" />
            </svg>
          </button>
        </div>
        <button onClick={handleResetView} className="toolbar-btn" title="Reset View">
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
            <path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8" />
            <path d="M3 3v5h5" />
          </svg>
          Reset
        </button>
      </div>

      {/* Canvas Viewport */}
      <div className="canvas-viewport" ref={containerRef}>
        <Stage
          ref={stageRef}
          width={containerSize.width}
          height={containerSize.height}
          scaleX={state.scale}
          scaleY={state.scale}
          x={state.position.x}
          y={state.position.y}
          draggable
          onWheel={handleWheel}
          onDragEnd={handleDragEnd}
          onClick={(e) => {
            // Deselect when clicking on empty area
            const clickedOnEmpty = e.target === e.target.getStage();
            if (clickedOnEmpty) {
              setSelectedId(null);
            }
          }}
        >
          <Layer>
            {/* Canvas background */}
            <Rect
              x={0}
              y={0}
              width={state.width}
              height={state.height}
              fill={state.background}
              shadowColor="black"
              shadowBlur={20}
              shadowOpacity={0.3}
              shadowOffsetX={0}
              shadowOffsetY={4}
              cornerRadius={4}
            />
            {/* Grid pattern */}
            <GridPattern width={state.width} height={state.height} />
            {/* Elements */}
            {renderedElements}
          </Layer>
        </Stage>
      </div>

      {/* Footer */}
      <div className="canvas-info">
        <span>
          {state.width} × {state.height}
        </span>
        <span>
          {selectedId ? `Selected: ${selectedId}` : 'Click element to select'}
        </span>
      </div>
    </div>
  );
}

// Grid pattern component
function GridPattern({ width, height }: { width: number; height: number }) {
  const gridSize = 20;
  const lines: React.ReactNode[] = [];

  // Vertical lines
  for (let x = 0; x <= width; x += gridSize) {
    lines.push(
      <Line
        key={`v-${x}`}
        points={[x, 0, x, height]}
        stroke="#2a2a4a"
        strokeWidth={x % (gridSize * 5) === 0 ? 1 : 0.5}
        listening={false}
      />
    );
  }

  // Horizontal lines
  for (let y = 0; y <= height; y += gridSize) {
    lines.push(
      <Line
        key={`h-${y}`}
        points={[0, y, width, y]}
        stroke="#2a2a4a"
        strokeWidth={y % (gridSize * 5) === 0 ? 1 : 0.5}
        listening={false}
      />
    );
  }

  return <Group>{lines}</Group>;
}
