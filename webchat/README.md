# NullClaw WebChat Frontend

A React-based web chat interface for NullClaw AI assistant.

## Features

- **Real-time WebSocket communication** with streaming token output
- **Markdown rendering** with GitHub Flavored Markdown (GFM) support
- **Session persistence** using localStorage
- **Auto-reconnect** on connection drops
- **Responsive design** for mobile and desktop

## Development

### Prerequisites

- Node.js 18+
- npm or yarn

### Setup

```bash
cd webchat
npm install
```

### Run Development Server

```bash
npm run dev
```

The development server runs on `http://localhost:3000` and proxies WebSocket connections to `ws://localhost:8080/ws`.

**Note:** Ensure NullClaw backend is running on port 8080.

### Build for Production

```bash
npm run build
```

The build output goes to `dist/` directory, which can be served by NullClaw's HTTP static file server.

## WebSocket Protocol

See [webchat-protocol.md](../.ralph/agent/webchat-protocol.md) for the full protocol specification.

### Message Types

**Client → Server:**
- `chat` - Send a user message
- `reset` - Clear conversation history
- `config` - Update session configuration
- `tool_result` - Return tool execution result

**Server → Client:**
- `connected` - Connection established with session ID
- `token` - Streaming token output
- `message` - Complete message
- `tool_call` - Tool execution notification
- `error` - Error notification
- `status` - Status updates (typing, processing, idle)

## Project Structure

```
webchat/
├── src/
│   ├── App.tsx          # Main application component
│   ├── ChatView.tsx     # Chat UI component
│   ├── useWebSocket.ts  # WebSocket hook with message handling
│   ├── types.ts         # TypeScript type definitions
│   ├── index.css        # Global styles
│   └── main.tsx         # Entry point
├── public/
│   └── vite.svg         # Favicon
├── index.html           # HTML template
├── package.json
├── tsconfig.json
└── vite.config.ts
```

## Configuration

The WebSocket URL is automatically determined based on environment:

- **Development:** Uses Vite proxy (`/ws` → `ws://localhost:8080/ws`)
- **Production:** Uses current host with appropriate protocol (ws/wss)

## License

MIT
