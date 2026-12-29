import type { IncomingMessage } from "node:http";
import WebSocket from "ws";
import { toWebSocketUrl } from "../settings.js";
import type { WebSocketChannel, WebSocketCommand, WebSocketEvent } from "./types.js";

export type WSConnectionStatus = "disconnected" | "connecting" | "connected" | "unauthorized" | "error";

export interface AcidScopeWebSocketClientOptions {
  hostUrl: string;
  token: string;
  channels?: WebSocketChannel[];
  pingIntervalMs?: number;
  pongTimeoutMs?: number;
  initialReconnectDelayMs?: number;
  maxReconnectDelayMs?: number;
  jitterRatio?: number;
  onStatusChange?: (status: WSConnectionStatus, detail?: string) => void;
  onEvent?: (event: WebSocketEvent) => void;
}

export class AcidScopeWebSocketClient {
  private hostUrl: string;
  private token: string;
  private readonly channels: WebSocketChannel[];
  private readonly pingIntervalMs: number;
  private readonly pongTimeoutMs: number;
  private readonly initialReconnectDelayMs: number;
  private readonly maxReconnectDelayMs: number;
  private readonly jitterRatio: number;
  private readonly onStatusChange?: (status: WSConnectionStatus, detail?: string) => void;
  private readonly onEvent?: (event: WebSocketEvent) => void;

  private socket: WebSocket | null = null;
  private stopped = true;
  private unauthorizedHalted = false;
  private reconnectAttempts = 0;
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  private pingTimer: ReturnType<typeof setInterval> | null = null;
  private pongTimer: ReturnType<typeof setTimeout> | null = null;
  private currentStatus: WSConnectionStatus = "disconnected";

  constructor(options: AcidScopeWebSocketClientOptions) {
    this.hostUrl = options.hostUrl;
    this.token = options.token;
    this.channels = options.channels ?? ["state", "metrics"];
    this.pingIntervalMs = options.pingIntervalMs ?? 15_000;
    this.pongTimeoutMs = options.pongTimeoutMs ?? 10_000;
    this.initialReconnectDelayMs = options.initialReconnectDelayMs ?? 500;
    this.maxReconnectDelayMs = options.maxReconnectDelayMs ?? 15_000;
    this.jitterRatio = options.jitterRatio ?? 0.2;
    this.onStatusChange = options.onStatusChange;
    this.onEvent = options.onEvent;
  }

  get status(): WSConnectionStatus {
    return this.currentStatus;
  }

  connect(): void {
    this.stopped = false;
    this.unauthorizedHalted = false;
    this.reconnectAttempts = 0;
    this.clearTimers();
    this.openSocket();
  }

  reconnect(): void {
    this.disconnect();
    this.connect();
  }

  updateConfig(hostUrl: string, token: string): void {
    this.hostUrl = hostUrl;
    this.token = token;
    this.reconnect();
  }

  disconnect(): void {
    this.stopped = true;
    this.unauthorizedHalted = false;
    this.clearTimers();
    const ws = this.socket;
    this.socket = null;
    if (ws) {
      this.disposeSocket(ws, "close");
    }
    this.emitStatus("disconnected");
  }

  sendCommand(command: WebSocketCommand): boolean {
    if (!this.socket || this.socket.readyState !== WebSocket.OPEN) {
      return false;
    }
    this.socket.send(JSON.stringify(command));
    return true;
  }

  private openSocket(): void {
    if (this.stopped || this.unauthorizedHalted) {
      return;
    }

    // Tear down any lingering socket first.
    if (this.socket) {
      const old = this.socket;
      this.socket = null;
      this.disposeSocket(old, "terminate");
    }

    let wsUrl: string;
    try {
      wsUrl = toWebSocketUrl(this.hostUrl);
    } catch (error) {
      this.emitStatus("error", error instanceof Error ? error.message : "Invalid host URL");
      return;
    }

    this.emitStatus("connecting");

    const ws = new WebSocket(wsUrl, {
      headers: {
        Authorization: `Bearer ${this.token}`,
      },
      handshakeTimeout: 5000,
    });
    this.socket = ws;

    let sawUnexpectedAuthError = false;
    let lastErrorDetail: string | undefined;

    ws.on("open", () => {
      if (this.socket !== ws || this.stopped) {
        return;
      }
      this.reconnectAttempts = 0;
      this.emitStatus("connected");
      this.sendCommand({ type: "subscribe", channels: this.channels });
      this.startHeartbeat();
    });

    ws.on("message", (data: WebSocket.RawData) => {
      if (this.socket !== ws) {
        return;
      }
      const text = typeof data === "string" ? data : data.toString("utf8");
      try {
        const event = JSON.parse(text) as WebSocketEvent;
        if (event.type === "pong") {
          this.clearPongTimer();
        }
        this.onEvent?.(event);
      } catch {
        // Ignore malformed frames.
      }
    });

    ws.on("unexpected-response", (_req, res: IncomingMessage) => {
      if (this.socket !== ws) {
        return;
      }
      const status = res.statusCode ?? 0;
      res.resume();
      this.stopHeartbeat();
      this.socket = null;
      this.disposeSocket(ws, "terminate");

      if (status === 401 || status === 403) {
        sawUnexpectedAuthError = true;
        this.unauthorizedHalted = true;
        this.emitStatus("unauthorized", `HTTP ${status}`);
      } else {
        lastErrorDetail = `HTTP ${status}`;
        this.emitStatus("error", lastErrorDetail);
        this.scheduleReconnect();
      }
    });

    ws.on("error", (err: Error) => {
      if (this.socket !== ws) {
        return;
      }
      lastErrorDetail = err.message;
    });

    ws.on("close", (code: number, reason: Buffer) => {
      if (this.socket !== ws) {
        return;
      }
      this.stopHeartbeat();
      this.socket = null;
      ws.removeAllListeners();

      if (this.stopped || sawUnexpectedAuthError || this.unauthorizedHalted) {
        return;
      }
      const detail = reason.length > 0 ? reason.toString("utf8") : lastErrorDetail ?? `Closed (${code})`;
      this.emitStatus("error", detail);
      this.scheduleReconnect();
    });
  }

  private startHeartbeat(): void {
    this.stopHeartbeat();
    if (this.pingIntervalMs <= 0) {
      return;
    }
    this.pingTimer = setInterval(() => {
      if (!this.socket || this.socket.readyState !== WebSocket.OPEN) {
        return;
      }
      this.sendCommand({ type: "ping", ts: Date.now() });
      if (this.pongTimeoutMs > 0 && !this.pongTimer) {
        this.pongTimer = setTimeout(() => {
          this.pongTimer = null;
          if (this.socket) {
            this.socket.terminate();
          }
        }, this.pongTimeoutMs);
      }
    }, this.pingIntervalMs);
  }

  private stopHeartbeat(): void {
    if (this.pingTimer) {
      clearInterval(this.pingTimer);
      this.pingTimer = null;
    }
    this.clearPongTimer();
  }

  private clearPongTimer(): void {
    if (this.pongTimer) {
      clearTimeout(this.pongTimer);
      this.pongTimer = null;
    }
  }

  private scheduleReconnect(): void {
    if (this.stopped || this.unauthorizedHalted || this.reconnectTimer) {
      return;
    }
    const base = Math.min(
      this.initialReconnectDelayMs * Math.pow(2, this.reconnectAttempts),
      this.maxReconnectDelayMs,
    );
    this.reconnectAttempts += 1;
    const jitterMultiplier = this.jitterRatio > 0
      ? 1 + (Math.random() * 2 - 1) * this.jitterRatio
      : 1;
    const delayMs = Math.max(20, Math.round(base * jitterMultiplier));

    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this.openSocket();
    }, delayMs);
  }

  private clearTimers(): void {
    this.stopHeartbeat();
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
  }

  private disposeSocket(ws: WebSocket, mode: "close" | "terminate"): void {
    ws.removeAllListeners();
    // `ws` emits 'error' on nextTick via abortHandshake() when closing/terminating a CONNECTING socket.
    ws.on("error", () => {});
    try {
      if (mode === "terminate") {
        ws.terminate();
      } else if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) {
        ws.close(1000, "Client disconnecting");
      }
    } catch {
      // Ignore close/terminate races on torn-down sockets.
    }
  }

  private emitStatus(status: WSConnectionStatus, detail?: string): void {
    if (this.currentStatus === status && detail === undefined) {
      return;
    }
    this.currentStatus = status;
    this.onStatusChange?.(status, detail);
  }
}
