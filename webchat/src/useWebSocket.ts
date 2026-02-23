import { useCallback, useEffect, useRef, useState } from 'react';
import type {
  ClientMessage,
  ConnectionState,
  DisplayMessage,
  ServerMessage,
  CanvasMessage,
} from './types';

const STORAGE_KEY = 'nullclaw_session_id';

interface UseWebSocketReturn {
  connection: ConnectionState;
  messages: DisplayMessage[];
  canvasMessages: CanvasMessage[];
  status: 'typing' | 'processing' | 'idle' | 'error';
  sendMessage: (content: string) => void;
  resetSession: () => void;
  reconnect: () => void;
  clearCanvas: () => void;
}

export function useWebSocket(wsUrl: string): UseWebSocketReturn {
  const [connection, setConnection] = useState<ConnectionState>({
    status: 'disconnected',
    sessionId: null,
    serverVersion: null,
    error: null,
  });

  const [messages, setMessages] = useState<DisplayMessage[]>([]);
  const [canvasMessages, setCanvasMessages] = useState<CanvasMessage[]>([]);
  const [status, setStatus] = useState<'typing' | 'processing' | 'idle' | 'error'>('idle');

  const wsRef = useRef<WebSocket | null>(null);
  const reconnectTimeoutRef = useRef<number | null>(null);

  // Generate unique ID
  const generateId = useCallback(() => {
    return `msg_${Date.now()}_${Math.random().toString(36).substr(2, 9)}`;
  }, []);

  // Store session ID
  const storeSessionId = useCallback((sessionId: string) => {
    try {
      localStorage.setItem(STORAGE_KEY, sessionId);
    } catch {
      // Ignore storage errors
    }
  }, []);

  // Clear stored session ID
  const clearStoredSessionId = useCallback(() => {
    try {
      localStorage.removeItem(STORAGE_KEY);
    } catch {
      // Ignore storage errors
    }
  }, []);

  // Handle incoming server messages
  const handleServerMessage = useCallback((data: string) => {
    let msg: ServerMessage | CanvasMessage;
    try {
      msg = JSON.parse(data) as ServerMessage | CanvasMessage;
    } catch {
      console.error('Failed to parse server message:', data);
      return;
    }

    // Handle canvas messages
    if (msg.type.startsWith('canvas_')) {
      setCanvasMessages((prev) => [...prev, msg as CanvasMessage]);
      return;
    }

    switch (msg.type) {
      case 'connected': {
        setConnection((prev) => ({
          ...prev,
          status: 'connected',
          sessionId: msg.session_id,
          serverVersion: msg.server_version,
          error: null,
        }));
        storeSessionId(msg.session_id);
        break;
      }

      case 'token': {
        // Streaming token - append to current message
        const messageId = msg.message_id;
        setMessages((prev) => {
          const existing = prev.find((m) => m.id === messageId);
          if (existing) {
            return prev.map((m) =>
              m.id === messageId
                ? { ...m, content: m.content + msg.token }
                : m
            );
          } else {
            // New streaming message
            return [
              ...prev,
              {
                id: messageId,
                role: 'assistant' as const,
                content: msg.token,
                timestamp: Date.now(),
                isStreaming: true,
              },
            ];
          }
        });
        break;
      }

      case 'message': {
        // Complete message - replace streaming version or add new
        setMessages((prev) => {
          const existing = prev.find((m) => m.id === msg.message_id);
          if (existing) {
            return prev.map((m) =>
              m.id === msg.message_id
                ? {
                    ...m,
                    content: msg.content,
                    isStreaming: false,
                    toolCalls: msg.tool_calls,
                  }
                : m
            );
          } else {
            return [
              ...prev,
              {
                id: msg.message_id,
                role: 'assistant' as const,
                content: msg.content,
                timestamp: Date.now(),
                toolCalls: msg.tool_calls,
              },
            ];
          }
        });
        setStatus('idle');
        break;
      }

      case 'tool_call': {
        // Tool execution notification (for UI feedback)
        console.log('Tool call:', msg.tool_name, msg.tool_input);
        break;
      }

      case 'status': {
        setStatus(msg.status);
        break;
      }

      case 'error': {
        setConnection((prev) => ({
          ...prev,
          error: msg.message,
        }));

        // Handle session expiry
        if (msg.code === 'session_expired') {
          clearStoredSessionId();
          setConnection((prev) => ({
            ...prev,
            sessionId: null,
          }));
        }

        // Add error message to chat
        setMessages((prev) => [
          ...prev,
          {
            id: generateId(),
            role: 'assistant',
            content: `Error: ${msg.message}`,
            timestamp: Date.now(),
          },
        ]);
        setStatus('error');
        break;
      }

      default:
        console.warn('Unknown message type:', msg);
    }
  }, [generateId, storeSessionId, clearStoredSessionId]);

  // Connect to WebSocket
  const connect = useCallback(() => {
    if (wsRef.current?.readyState === WebSocket.OPEN) {
      return;
    }

    setConnection((prev) => ({ ...prev, status: 'connecting', error: null }));

    const ws = new WebSocket(wsUrl);
    wsRef.current = ws;

    ws.onopen = () => {
      console.log('WebSocket connected');
    };

    ws.onmessage = (event) => {
      handleServerMessage(event.data);
    };

    ws.onerror = (event) => {
      console.error('WebSocket error:', event);
      setConnection((prev) => ({
        ...prev,
        status: 'error',
        error: 'WebSocket connection error',
      }));
    };

    ws.onclose = (event) => {
      console.log('WebSocket closed:', event.code, event.reason);
      setConnection((prev) => ({
        ...prev,
        status: 'disconnected',
      }));

      // Auto-reconnect after 3 seconds if not normal closure
      if (event.code !== 1000) {
        reconnectTimeoutRef.current = window.setTimeout(() => {
          connect();
        }, 3000);
      }
    };
  }, [wsUrl, handleServerMessage]);

  // Disconnect
  const disconnect = useCallback(() => {
    if (reconnectTimeoutRef.current) {
      clearTimeout(reconnectTimeoutRef.current);
      reconnectTimeoutRef.current = null;
    }
    if (wsRef.current) {
      wsRef.current.close(1000, 'Client disconnect');
      wsRef.current = null;
    }
  }, []);

  // Send message
  const sendMessage = useCallback(
    (content: string) => {
      const ws = wsRef.current;
      if (!ws || ws.readyState !== WebSocket.OPEN) {
        console.error('WebSocket not connected');
        return;
      }

      const userMessage: DisplayMessage = {
        id: generateId(),
        role: 'user',
        content,
        timestamp: Date.now(),
      };

      setMessages((prev) => [...prev, userMessage]);

      // Use stored session ID if connection doesn't have one yet
      let sessionId = connection.sessionId;
      if (!sessionId) {
        try {
          sessionId = localStorage.getItem(STORAGE_KEY);
        } catch {
          // Ignore storage errors
        }
      }

      const chatMsg: ClientMessage = {
        type: 'chat',
        content,
        session_id: sessionId || undefined,
      };

      ws.send(JSON.stringify(chatMsg));
      setStatus('processing');
    },
    [connection.sessionId, generateId]
  );

  // Reset session
  const resetSession = useCallback(() => {
    const ws = wsRef.current;
    if (!ws || ws.readyState !== WebSocket.OPEN) {
      // Just clear local state
      setMessages([]);
      clearStoredSessionId();
      setConnection((prev) => ({ ...prev, sessionId: null }));
      return;
    }

    const resetMsg: ClientMessage = {
      type: 'reset',
      session_id: connection.sessionId || undefined,
    };

    ws.send(JSON.stringify(resetMsg));
    setMessages([]);
    clearStoredSessionId();
  }, [connection.sessionId, clearStoredSessionId]);

  // Reconnect
  const reconnect = useCallback(() => {
    disconnect();
    connect();
  }, [disconnect, connect]);

  // Clear canvas messages
  const clearCanvas = useCallback(() => {
    setCanvasMessages([]);
  }, []);

  // Connect on mount, disconnect on unmount
  useEffect(() => {
    connect();
    return () => {
      disconnect();
    };
  }, [connect, disconnect]);

  return {
    connection,
    messages,
    canvasMessages,
    status,
    sendMessage,
    resetSession,
    reconnect,
    clearCanvas,
  };
}
