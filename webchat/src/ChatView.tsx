import { useState, useRef, useEffect } from 'react';
import ReactMarkdown from 'react-markdown';
import remarkGfm from 'remark-gfm';
import type { DisplayMessage, ConnectionState, StatusType } from './types';

interface ChatViewProps {
  messages: DisplayMessage[];
  status: StatusType;
  connection: ConnectionState;
  onSendMessage: (content: string) => void;
  onResetSession: () => void;
  onReconnect: () => void;
}

export function ChatView({
  messages,
  status,
  connection,
  onSendMessage,
  onResetSession,
  onReconnect,
}: ChatViewProps) {
  const [input, setInput] = useState('');
  const messagesEndRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLTextAreaElement>(null);

  // Auto-scroll to bottom when new messages arrive
  useEffect(() => {
    messagesEndRef.current?.scrollIntoView({ behavior: 'smooth' });
  }, [messages]);

  // Focus input on mount
  useEffect(() => {
    inputRef.current?.focus();
  }, []);

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    const trimmed = input.trim();
    if (!trimmed || connection.status !== 'connected') return;

    onSendMessage(trimmed);
    setInput('');
  };

  const handleKeyDown = (e: React.KeyboardEvent<HTMLTextAreaElement>) => {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault();
      handleSubmit(e);
    }
  };

  const getConnectionStatus = () => {
    switch (connection.status) {
      case 'connecting':
        return <span className="status connecting">Connecting...</span>;
      case 'connected':
        return <span className="status connected">Connected (v{connection.serverVersion})</span>;
      case 'disconnected':
        return (
          <span className="status disconnected">
            Disconnected{' '}
            <button onClick={onReconnect} className="reconnect-btn">
              Reconnect
            </button>
          </span>
        );
      case 'error':
        return (
          <span className="status error">
            Error: {connection.error}{' '}
            <button onClick={onReconnect} className="reconnect-btn">
              Retry
            </button>
          </span>
        );
    }
  };

  const getStatusIndicator = () => {
    if (status === 'typing') {
      return <span className="status-indicator typing">AI is typing...</span>;
    }
    if (status === 'processing') {
      return <span className="status-indicator processing">Processing...</span>;
    }
    return null;
  };

  return (
    <div className="chat-container">
      {/* Header */}
      <header className="chat-header">
        <h1>NullClaw WebChat</h1>
        <div className="header-info">
          {getConnectionStatus()}
          <button
            onClick={onResetSession}
            className="reset-btn"
            title="Clear conversation and start fresh"
          >
            Reset
          </button>
        </div>
      </header>

      {/* Messages */}
      <div className="messages-container">
        {messages.length === 0 && connection.status === 'connected' && (
          <div className="empty-state">
            <p>Start a conversation with NullClaw!</p>
          </div>
        )}

        {messages.map((msg) => (
          <div key={msg.id} className={`message ${msg.role}`}>
            <div className="message-header">
              <span className="role">{msg.role === 'user' ? 'You' : 'Assistant'}</span>
              <span className="timestamp">{new Date(msg.timestamp).toLocaleTimeString()}</span>
            </div>
            <div className="message-content">
              <ReactMarkdown remarkPlugins={[remarkGfm]}>
                {msg.content}
              </ReactMarkdown>
              {msg.isStreaming && <span className="cursor">|</span>}
            </div>
            {msg.toolCalls && msg.toolCalls.length > 0 && (
              <div className="tool-calls">
                <strong>Tool calls:</strong>
                <ul>
                  {msg.toolCalls.map((tc) => (
                    <li key={tc.id}>
                      <code>{tc.name}</code>
                    </li>
                  ))}
                </ul>
              </div>
            )}
          </div>
        ))}

        {getStatusIndicator()}
        <div ref={messagesEndRef} />
      </div>

      {/* Input */}
      <form onSubmit={handleSubmit} className="input-form">
        <textarea
          ref={inputRef}
          value={input}
          onChange={(e) => setInput(e.target.value)}
          onKeyDown={handleKeyDown}
          placeholder="Type your message... (Enter to send, Shift+Enter for new line)"
          disabled={connection.status !== 'connected'}
          rows={3}
        />
        <button
          type="submit"
          disabled={!input.trim() || connection.status !== 'connected'}
        >
          Send
        </button>
      </form>
    </div>
  );
}
