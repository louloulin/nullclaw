// WebSocket Protocol Types (based on webchat-protocol.md)

// ============================================
// Client → Server Messages
// ============================================

export interface BaseMessage {
  type: string;
  session_id?: string;
  timestamp?: number;
}

export interface ChatMessage extends BaseMessage {
  type: 'chat';
  content: string;
}

export interface ResetMessage extends BaseMessage {
  type: 'reset';
}

export interface ConfigMessage extends BaseMessage {
  type: 'config';
  config: ConfigUpdate;
}

export interface ConfigUpdate {
  model?: string;
  provider?: string;
  temperature?: number;
  max_tokens?: number;
  system_prompt?: string;
}

export interface ToolResultMessage extends BaseMessage {
  type: 'tool_result';
  tool_call_id: string;
  result: string;
  is_error?: boolean;
}

export type ClientMessage = ChatMessage | ResetMessage | ConfigMessage | ToolResultMessage;

// ============================================
// Server → Client Messages
// ============================================

export interface ConnectedMessage extends BaseMessage {
  type: 'connected';
  session_id: string;
  server_version: string;
  features?: string[];
}

export interface TokenMessage extends BaseMessage {
  type: 'token';
  session_id: string;
  token: string;
  message_id: string;
}

export interface MessageMessage extends BaseMessage {
  type: 'message';
  session_id: string;
  message_id: string;
  content: string;
  role: 'assistant';
  tool_calls?: ToolCall[];
}

export interface ToolCall {
  id: string;
  name: string;
  input: string; // JSON string
}

export interface ToolCallMessage extends BaseMessage {
  type: 'tool_call';
  session_id: string;
  message_id: string;
  tool_call_id: string;
  tool_name: string;
  tool_input: string;
}

export interface ErrorMessage extends BaseMessage {
  type: 'error';
  code: string;
  message: string;
  details?: Record<string, unknown>;
}

export type StatusType = 'typing' | 'processing' | 'idle' | 'error';

export interface StatusMessage extends BaseMessage {
  type: 'status';
  session_id: string;
  status: StatusType;
  details?: string;
}

export type ServerMessage =
  | ConnectedMessage
  | TokenMessage
  | MessageMessage
  | ToolCallMessage
  | ErrorMessage
  | StatusMessage;

// ============================================
// UI State Types
// ============================================

export interface DisplayMessage {
  id: string;
  role: 'user' | 'assistant';
  content: string;
  timestamp: number;
  isStreaming?: boolean;
  toolCalls?: ToolCall[];
}

export interface ConnectionState {
  status: 'disconnected' | 'connecting' | 'connected' | 'error';
  sessionId: string | null;
  serverVersion: string | null;
  error: string | null;
}

// ============================================
// Error Codes
// ============================================

export const ErrorCodes = {
  INVALID_MESSAGE: 'invalid_message',
  SESSION_EXPIRED: 'session_expired',
  RATE_LIMITED: 'rate_limited',
  PROVIDER_ERROR: 'provider_error',
  INTERNAL_ERROR: 'internal_error',
} as const;

export type ErrorCode = (typeof ErrorCodes)[keyof typeof ErrorCodes];

// ============================================
// A2UI Canvas Types
// ============================================

export interface CanvasStyle {
  fill?: string;
  stroke?: string;
  strokeWidth?: number;
  strokeDasharray?: string;
  opacity?: number;
  fontSize?: number;
  fontFamily?: string;
  fontWeight?: string;
  color?: string;
  textAlign?: 'left' | 'center' | 'right';
  borderRadius?: number;
}

export interface CanvasElement {
  id: string;
  type: 'text' | 'rectangle' | 'code' | 'line' | 'image' | 'group';
  x: number;
  y: number;
  width?: number;
  height?: number;
  content?: string;
  style?: CanvasStyle;
  // Type-specific properties
  language?: string; // for code elements
  src?: string; // for image elements
  children?: CanvasElement[]; // for group elements
  x1?: number; // for line elements
  y1?: number;
  x2?: number;
  y2?: number;
}

export interface CanvasInitMessage extends BaseMessage {
  type: 'canvas_init';
  width?: number;
  height?: number;
  background?: string;
}

export interface CanvasPushMessage extends BaseMessage {
  type: 'canvas_push';
  elements: CanvasElement[];
}

export interface CanvasClearMessage extends BaseMessage {
  type: 'canvas_clear';
  element_ids?: string[];
}

export interface CanvasRemoveMessage extends BaseMessage {
  type: 'canvas_remove';
  ids: string[];
}

export interface CanvasErrorMessage extends BaseMessage {
  type: 'canvas_error';
  code: string;
  message: string;
  element_id?: string;
}

export type CanvasMessage =
  | CanvasInitMessage
  | CanvasPushMessage
  | CanvasClearMessage
  | CanvasRemoveMessage
  | CanvasErrorMessage;

// Update ServerMessage to include canvas messages
export type ServerMessageWithCanvas = ServerMessage | CanvasMessage;
