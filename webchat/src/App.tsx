import { ChatView } from './ChatView';
import { CanvasView } from './CanvasView';
import { useWebSocket } from './useWebSocket';
import { useState } from 'react';

// Determine WebSocket URL based on environment
function getWebSocketUrl(): string {
  // In development, use Vite proxy (ws://localhost:3000/ws → ws://localhost:8080/ws)
  if (import.meta.env.DEV) {
    const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
    return `${protocol}//${window.location.host}/ws`;
  }
  // In production, construct from current host
  const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
  return `${protocol}//${window.location.host}/ws`;
}

export function App() {
  const wsUrl = getWebSocketUrl();
  const { connection, messages, canvasMessages, status, sendMessage, resetSession, reconnect, clearCanvas } =
    useWebSocket(wsUrl);
  const [viewMode, setViewMode] = useState<'chat' | 'canvas'>('chat');

  // If in canvas mode, show CanvasView
  if (viewMode === 'canvas') {
    return (
      <CanvasView
        messages={canvasMessages}
        onClear={() => {
          clearCanvas();
        }}
        onBack={() => setViewMode('chat')}
      />
    );
  }

  return (
    <div className="app-wrapper">
      <ChatView
        messages={messages}
        status={status}
        connection={connection}
        onSendMessage={sendMessage}
        onResetSession={resetSession}
        onReconnect={reconnect}
      />
      {/* Canvas toggle button */}
      <div className="canvas-toggle">
        <button
          onClick={() => setViewMode('canvas')}
          className="canvas-toggle-btn"
          title="Switch to Canvas view"
        >
          <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
            <rect x="3" y="3" width="18" height="18" rx="2" />
            <line x1="3" y1="9" x2="21" y2="9" />
            <line x1="9" y1="21" x2="9" y2="9" />
          </svg>
          <span>Canvas</span>
        </button>
      </div>
    </div>
  );
}
