import { EventEmitter } from "node:events";

const DEFAULT_TIMEOUT_MS = 15_000;
const DEFAULT_MAX_FRAME_BYTES = 32 * 1024 * 1024;
const TARGET_ID_PATTERN = /^[A-Za-z0-9._-]{1,200}$/;

export class CdpProtocolError extends Error {
  constructor(message, { code, method } = {}) {
    super(message);
    this.name = "CdpProtocolError";
    this.code = code;
    this.method = method;
  }
}

function finitePositiveInteger(value, fallback, label) {
  const parsed = Number(value ?? fallback);
  if (!Number.isSafeInteger(parsed) || parsed < 1) {
    throw new TypeError(`${label} must be a positive integer`);
  }
  return parsed;
}

function protocolFailure(message, details = {}) {
  return new CdpProtocolError(message, details);
}

function isObject(value) {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

export function normalizePageTarget(target) {
  if (!isObject(target)) return null;
  const id = typeof target.targetId === "string" ? target.targetId : target.id;
  const type = typeof target.type === "string" ? target.type : "";
  const url = typeof target.url === "string" ? target.url : "";
  if (!id || !TARGET_ID_PATTERN.test(id) || type !== "page" || !url.startsWith("app://")) return null;
  // URL and title are used only for this in-memory allow decision. They are
  // deliberately discarded so callers cannot log or persist renderer data.
  return { id, type };
}

export class CdpPipeSession extends EventEmitter {
  constructor(connection, sessionId, target) {
    super();
    this.connection = connection;
    this.sessionId = sessionId;
    this.target = target;
    this.closed = false;
  }

  send(method, params = {}, options = {}) {
    if (this.closed) {
      return Promise.reject(protocolFailure("CDP session is closed", { method }));
    }
    return this.connection.send(method, params, {
      ...options,
      sessionId: this.sessionId,
    });
  }

  async evaluate(expression, options = {}) {
    const response = await this.send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
      ...(options.params || {}),
    }, options);
    if (response?.exceptionDetails) {
      throw protocolFailure("CDP renderer evaluation failed", { method: "Runtime.evaluate" });
    }
    return response?.result?.value;
  }

  async close() {
    if (this.closed) return;
    this.closed = true;
    this.connection._removeSession(this.sessionId);
    if (!this.connection.closed) {
      await this.connection.send("Target.detachFromTarget", {
        sessionId: this.sessionId,
      }).catch(() => {});
    }
    this.removeAllListeners();
  }

  _dispatch(method, params) {
    if (this.closed) return;
    this.emit(method, params);
    this.emit("event", { method, params });
  }

  _connectionClosed(error) {
    if (this.closed) return;
    this.closed = true;
    this.emit("close", error);
    this.removeAllListeners();
  }
}

export class CdpPipeConnection extends EventEmitter {
  constructor({
    commandStream,
    responseStream,
    timeoutMs = DEFAULT_TIMEOUT_MS,
    maxFrameBytes = DEFAULT_MAX_FRAME_BYTES,
  } = {}) {
    super();
    if (!commandStream || typeof commandStream.write !== "function") {
      throw new TypeError("commandStream must be writable");
    }
    if (!responseStream || typeof responseStream.on !== "function") {
      throw new TypeError("responseStream must be readable");
    }
    this.commandStream = commandStream;
    this.responseStream = responseStream;
    this.timeoutMs = finitePositiveInteger(timeoutMs, DEFAULT_TIMEOUT_MS, "timeoutMs");
    this.maxFrameBytes = finitePositiveInteger(
      maxFrameBytes,
      DEFAULT_MAX_FRAME_BYTES,
      "maxFrameBytes",
    );
    this.nextId = 1;
    this.buffer = Buffer.alloc(0);
    this.pending = new Map();
    this.sessions = new Map();
    this.approvedTargets = new Set();
    this.closed = false;

    this._onData = (chunk) => this._consume(chunk);
    this._onResponseEnd = () => this._shutdown(protocolFailure("CDP response pipe closed"));
    this._onResponseError = (error) => this._shutdown(protocolFailure(
      "CDP response pipe failed",
    ));
    this._onCommandError = (error) => this._shutdown(protocolFailure(
      "CDP command pipe failed",
    ));
    responseStream.on("data", this._onData);
    responseStream.once("end", this._onResponseEnd);
    responseStream.once("close", this._onResponseEnd);
    responseStream.once("error", this._onResponseError);
    commandStream.once("error", this._onCommandError);
  }

  send(method, params = {}, { sessionId, timeoutMs } = {}) {
    if (this.closed) return Promise.reject(protocolFailure("CDP pipe is closed", { method }));
    if (typeof method !== "string" || method.length === 0) {
      return Promise.reject(new TypeError("CDP method must be a non-empty string"));
    }
    if (!isObject(params)) return Promise.reject(new TypeError("CDP params must be an object"));

    const id = this.nextId++;
    const message = { id, method, params };
    if (sessionId !== undefined) {
      if (typeof sessionId !== "string" || !sessionId) {
        return Promise.reject(new TypeError("sessionId must be a non-empty string"));
      }
      message.sessionId = sessionId;
    }
    const frame = Buffer.from(`${JSON.stringify(message)}\0`, "utf8");
    if (frame.length - 1 > this.maxFrameBytes) {
      return Promise.reject(protocolFailure("CDP command exceeds the frame size limit", { method }));
    }

    const deadline = finitePositiveInteger(timeoutMs, this.timeoutMs, "timeoutMs");
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(protocolFailure(`CDP command timed out: ${method}`, { method }));
      }, deadline);
      timer.unref?.();
      this.pending.set(id, { resolve, reject, timer, method });
      try {
        this.commandStream.write(frame, (error) => {
          if (!error) return;
          const pending = this.pending.get(id);
          if (!pending) return;
          this.pending.delete(id);
          clearTimeout(pending.timer);
          pending.reject(protocolFailure("CDP command write failed", { method }));
        });
      } catch (error) {
        const pending = this.pending.get(id);
        if (!pending) return;
        this.pending.delete(id);
        clearTimeout(pending.timer);
        pending.reject(protocolFailure("CDP command write failed", { method }));
      }
    });
  }

  async getPageTargets() {
    const response = await this.send("Target.getTargets");
    const targetInfos = Array.isArray(response?.targetInfos) ? response.targetInfos : [];
    const targets = targetInfos.map(normalizePageTarget).filter(Boolean);
    this.approvedTargets = new Set(targets.map((target) => target.id));
    return targets;
  }

  async attach(target) {
    const id = typeof target?.id === "string" ? target.id : "";
    if (target?.type !== "page" || !TARGET_ID_PATTERN.test(id) || !this.approvedTargets.has(id)) {
      throw protocolFailure("Refused to attach to an untrusted CDP target");
    }
    const result = await this.send("Target.attachToTarget", {
      targetId: id,
      flatten: true,
    });
    if (typeof result?.sessionId !== "string" || !result.sessionId) {
      throw protocolFailure("CDP did not return a session identifier", {
        method: "Target.attachToTarget",
      });
    }
    const session = new CdpPipeSession(this, result.sessionId, { id, type: "page" });
    this.sessions.set(result.sessionId, session);
    return session;
  }

  async close() {
    this._shutdown(protocolFailure("CDP pipe closed by controller"));
  }

  _consume(chunk) {
    if (this.closed) return;
    const incoming = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    let offset = 0;
    while (offset < incoming.length) {
      const delimiter = incoming.indexOf(0, offset);
      if (delimiter < 0) {
        const tail = incoming.subarray(offset);
        if (this.buffer.length + tail.length > this.maxFrameBytes) {
          this._shutdown(protocolFailure("CDP response exceeds the frame size limit"));
          return;
        }
        if (this.buffer.length) {
          this.buffer = Buffer.concat([this.buffer, tail]);
        } else {
          const detachedTail = Buffer.allocUnsafeSlow(tail.length);
          tail.copy(detachedTail);
          this.buffer = detachedTail;
        }
        return;
      }
      const segment = incoming.subarray(offset, delimiter);
      if (this.buffer.length + segment.length > this.maxFrameBytes) {
        this._shutdown(protocolFailure("CDP response exceeds the frame size limit"));
        return;
      }
      const frame = this.buffer.length ? Buffer.concat([this.buffer, segment]) : segment;
      this.buffer = Buffer.alloc(0);
      offset = delimiter + 1;
      if (frame.length === 0) continue;
      let message;
      try {
        message = JSON.parse(frame.toString("utf8"));
      } catch {
        this._shutdown(protocolFailure("Received malformed JSON from the CDP response pipe"));
        return;
      }
      if (!isObject(message)) {
        this._shutdown(protocolFailure("Received a malformed CDP response object"));
        return;
      }
      this._dispatch(message);
      if (this.closed) return;
    }
  }

  _dispatch(message) {
    if (Number.isSafeInteger(message.id)) {
      const pending = this.pending.get(message.id);
      if (!pending) return;
      this.pending.delete(message.id);
      clearTimeout(pending.timer);
      if (isObject(message.error)) {
        pending.reject(protocolFailure(`CDP command failed: ${pending.method}`, {
          code: Number.isSafeInteger(message.error.code) ? message.error.code : undefined,
          method: pending.method,
        }));
      } else {
        pending.resolve(isObject(message.result) ? message.result : {});
      }
      return;
    }

    if (typeof message.method !== "string" || !message.method) {
      this._shutdown(protocolFailure("Received an invalid CDP event"));
      return;
    }
    const params = isObject(message.params) ? message.params : {};
    if (typeof message.sessionId === "string" && message.sessionId) {
      this.sessions.get(message.sessionId)?._dispatch(message.method, params);
      return;
    }
    this.emit(message.method, params);
    this.emit("event", { method: message.method, params });
  }

  _removeSession(sessionId) {
    this.sessions.delete(sessionId);
  }

  _shutdown(error) {
    if (this.closed) return;
    this.closed = true;
    this.responseStream.off("data", this._onData);
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(error);
    }
    this.pending.clear();
    for (const session of this.sessions.values()) session._connectionClosed(error);
    this.sessions.clear();
    this.commandStream.destroy?.();
    this.responseStream.destroy?.();
    this.emit("close", error);
  }
}
