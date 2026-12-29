import { openSession, send as coreSend, closeSession } from 'core';
import { bytesOf, textOf } from '../utils/Rpc';
import { errorMessage, logInfo, logWarn } from '../utils/Log';

const INITIAL_CREDIT = 4;
const PROTOCOL_VERSION = 1;
const DEFAULT_TIMEOUT_MILLIS = 30_000;
const ASYNC_TIMEOUT_MILLIS = 180_000;

export class CoreCallError extends Error {
  kind: string | null;
  state: string | null;

  constructor(kind: string | null, message: string, state: string | null = null) {
    super(message);
    this.kind = kind;
    this.state = state;
  }

  get nothingSaved(): boolean {
    return this.kind === 'conflict' && (this.state === 'accepted_absent' || this.state === 'accepted_damaged');
  }

  static notRunning(): CoreCallError {
    return new CoreCallError('not_running', 'the core is not running');
  }
}

class PendingEntry {
  resolve: (value: Object | null) => void;
  reject: (error: CoreCallError) => void;
  timer: number = -1;
  onResult: ((live: CoreSession, id: number, result: Record<string, Object>) => void) | null;

  constructor(
    resolve: (value: Object | null) => void,
    reject: (error: CoreCallError) => void,
    onResult: ((live: CoreSession, id: number, result: Record<string, Object>) => void) | null = null,
  ) {
    this.resolve = resolve;
    this.reject = reject;
    this.onResult = onResult;
  }
}

class WatchEntry {
  callId: number;
  onBatch: (batch: Object) => void;

  constructor(callId: number, onBatch: (batch: Object) => void) {
    this.callId = callId;
    this.onBatch = onBatch;
  }
}

export class CoreSession {
  handle: number = 0;
  maxMessage: number = 67108864;
  ended: boolean = false;
  pending: Map<number, PendingEntry> = new Map<number, PendingEntry>();
  watches: Map<number, WatchEntry> = new Map<number, WatchEntry>();
  endings: Map<number, () => void> = new Map<number, () => void>();
}

class CoreCall {
  id: number;
  session: CoreSession | null;
  promise: Promise<Object | null>;

  constructor(id: number, session: CoreSession | null, promise: Promise<Object | null>) {
    this.id = id;
    this.session = session;
    this.promise = promise;
  }
}

export interface WatchCallbacks {
  onLost?: () => void;
  onSnapshot?: (snapshot: Object) => void;
  onEvent: (event: Object) => void;
}

export class WatchHandle {
  private close_: () => void;

  constructor(close_: () => void) {
    this.close_ = close_;
  }

  close(): void {
    this.close_();
  }
}

export class CoreClient {
  private session: CoreSession | null = null;
  private opening: Promise<CoreSession> | null = null;
  private nextId: number = 0;
  private clientName: string;
  private timeoutMillis: number;

  constructor(clientName: string = 'flclash-service', timeoutMillis: number = DEFAULT_TIMEOUT_MILLIS) {
    this.clientName = clientName;
    this.timeoutMillis = timeoutMillis;
  }

  call(method: string, params: Object | null = null, timeoutMillis: number = this.timeoutMillis): Promise<Object | null> {
    return this.await_(this.begin(method, params), method, timeoutMillis);
  }

  callAsync(method: string, params: Object | null = null): Promise<Object | null> {
    const call = this.begin(method, params);
    this.expire(call, method, ASYNC_TIMEOUT_MILLIS);
    return call.promise;
  }

  async callIfRunning(method: string): Promise<void> {
    try {
      await this.call(method);
    } catch (error) {
      if (error instanceof CoreCallError && error.kind === 'not_running') {
        return;
      }
      throw error as Error;
    }
  }

  async snapshot(method: string, params: Record<string, Object>): Promise<Record<string, Object> | null> {
    const withCredit: Record<string, Object> = {};
    const keys = Object.keys(params);
    for (let i = 0; i < keys.length; i++) {
      withCredit[keys[i]] = params[keys[i]];
    }
    withCredit['credit'] = 0;
    const call = this.begin(method, withCredit);
    try {
      const answer = await this.await_(call, method, this.timeoutMillis);
      return answer instanceof Object ? answer as Record<string, Object> : null;
    } finally {
      this.cancel(call);
    }
  }

  send(method: string, params: Object | null = null): boolean {
    const call = this.begin(method, params);
    call.promise.catch((error: Error): void => {
      logWarn(`${method} failed: ${errorMessage(error)}`);
    });
    return call.session !== null;
  }

  watch(method: string, params: Record<string, Object>, callbacks: WatchCallbacks): WatchHandle {
    const withCredit: Record<string, Object> = {};
    const keys = Object.keys(params);
    for (let i = 0; i < keys.length; i++) {
      withCredit[keys[i]] = params[keys[i]];
    }
    withCredit['credit'] = INITIAL_CREDIT;
    let sub = -1;
    let closed = false;
    let lostCalled = false;
    const lose = (): void => {
      if (!closed && !lostCalled) {
        lostCalled = true;
        if (callbacks.onLost !== undefined) {
          callbacks.onLost();
        }
      }
    };
    const call = this.begin(method, withCredit, lose, (live: CoreSession, callId: number, opened: Record<string, Object>): void => {
      const id = opened['sub'] as number;
      if (closed) {
        live.endings.delete(callId);
        this.cancelId(live, callId);
        return;
      }
      const snapshot = opened['snapshot'];
      if (snapshot !== undefined && snapshot !== null && callbacks.onSnapshot !== undefined) {
        callbacks.onSnapshot(snapshot);
      }
      live.watches.set(id, new WatchEntry(callId, (batch: Object): void => {
        if (batch instanceof Array) {
          const elements = batch as Object[];
          for (let i = 0; i < elements.length; i++) {
            callbacks.onEvent(elements[i]);
          }
        } else {
          callbacks.onEvent(batch);
        }
        const credit: Record<string, Object> = { 'sub': id, 'n': 1 };
        this.notify(live, '$/credit', credit);
      }));
      sub = id;
      if (closed) {
        live.watches.delete(id);
        live.endings.delete(callId);
        this.cancelId(live, callId);
      }
    }, (): boolean => closed);
    call.promise.catch((error: Error): void => {
      logWarn(`${method} failed: ${errorMessage(error)}`);
      lose();
      if (call.session !== null) {
        call.session.endings.delete(call.id);
        call.session.watches.delete(sub);
      }
    });
    this.expire(call, method, ASYNC_TIMEOUT_MILLIS);
    return new WatchHandle((): void => {
      if (closed) {
        return;
      }
      closed = true;
      const live = call.session;
      if (live !== null) {
        live.endings.delete(call.id);
        live.watches.delete(sub);
      }
      this.cancel(call);
    });
  }

  close(): void {
    const live = this.session;
    this.session = null;
    if (live !== null) {
      this.end(live, new CoreCallError('unavailable', 'the session was closed'));
    }
  }

  private await_(call: CoreCall, method: string, timeoutMillis: number): Promise<Object | null> {
    return new Promise<Object | null>((resolve: (value: Object | null) => void, reject: (error: CoreCallError) => void): void => {
      const timer = setTimeout((): void => {
        if (call.session !== null) {
          call.session.pending.delete(call.id);
        }
        this.cancel(call);
        reject(new CoreCallError('timeout', `${method} did not answer in ${timeoutMillis} ms`));
      }, timeoutMillis);
      call.promise.then((value: Object | null): void => {
        clearTimeout(timer);
        resolve(value);
      }).catch((error: CoreCallError): void => {
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  private expire(call: CoreCall, method: string, millis: number): void {
    const timer = setTimeout((): void => {
      const live = call.session;
      if (live !== null) {
        const entry = live.pending.get(call.id);
        if (entry !== undefined) {
          live.pending.delete(call.id);
          entry.reject(new CoreCallError('timeout', `${method} did not answer in ${millis} ms`));
        }
      }
      this.cancel(call);
    }, millis);
    call.promise.then((): void => {
      clearTimeout(timer);
    }).catch((): void => {
      clearTimeout(timer);
    });
  }

  private cancel(call: CoreCall): void {
    const live = call.session;
    if (live === null || live.ended) {
      return;
    }
    this.cancelId(live, call.id);
  }

  private cancelId(live: CoreSession, id: number): void {
    if (live.ended) {
      return;
    }
    const cancelParams: Record<string, Object> = { 'id': id };
    this.notify(live, '$/cancel', cancelParams);
  }

  private begin(
    method: string,
    params: Object | null,
    onLost: (() => void) | null = null,
    onResult: ((live: CoreSession, id: number, result: Record<string, Object>) => void) | null = null,
    cancelled: (() => boolean) | null = null,
  ): CoreCall {
    const id = ++this.nextId;
    let resolve_: (value: Object | null) => void = (_value: Object | null): void => {};
    let reject_: (error: CoreCallError) => void = (_error: CoreCallError): void => {};
    const promise = new Promise<Object | null>((resolve: (value: Object | null) => void, reject: (error: CoreCallError) => void): void => {
      resolve_ = resolve;
      reject_ = reject;
    });
    const live = this.session;
    const call = new CoreCall(id, live, promise);
    if (live === null) {
      this.ensureReady().then((ready: CoreSession): void => {
        if (cancelled !== null && cancelled()) {
          reject_(new CoreCallError('cancelled', `${method} was cancelled`));
          return;
        }
        call.session = ready;
        this.dispatch(ready, id, method, params, promise, resolve_, reject_, onLost, onResult, cancelled);
      }).catch((error: CoreCallError): void => {
        reject_(error);
      });
      return call;
    }
    this.dispatch(live, id, method, params, promise, resolve_, reject_, onLost, onResult, cancelled);
    return call;
  }

  private dispatch(
    live: CoreSession,
    id: number,
    method: string,
    params: Object | null,
    promise: Promise<Object | null>,
    resolve_: (value: Object | null) => void,
    reject_: (error: CoreCallError) => void,
    onLost: (() => void) | null,
    onResult: ((live: CoreSession, id: number, result: Record<string, Object>) => void) | null,
    cancelled: (() => boolean) | null = null,
  ): void {
    if (cancelled !== null && cancelled()) {
      reject_(new CoreCallError('cancelled', `${method} was cancelled`));
      return;
    }
    if (live.ended) {
      reject_(new CoreCallError('unavailable', 'the session was lost'));
      return;
    }
    const frame = this.envelope(id, method, params);
    if (frame.length > live.maxMessage) {
      reject_(new CoreCallError('payload_too_large', `${method} is ${frame.length} bytes, more than the ${live.maxMessage} the core takes`));
      return;
    }
    const entry = new PendingEntry(resolve_, reject_, onResult);
    live.pending.set(id, entry);
    if (onLost !== null) {
      live.endings.set(id, onLost);
    }
    promise.then((): void => {
      live.pending.delete(id);
    }).catch((): void => {
      live.pending.delete(id);
    });
    if (live.ended || !coreSend(live.handle, frame)) {
      this.lost(live);
    }
  }

  private notify(live: CoreSession, method: string, params: Object | null): void {
    if (live.ended) {
      return;
    }
    const emptyParams: Record<string, Object> = {};
    const message: Record<string, Object> = {
      'jsonrpc': '2.0',
      'method': method,
      'params': params === null ? emptyParams : params,
    };
    if (!coreSend(live.handle, bytesOf(JSON.stringify(message)))) {
      this.lost(live);
    }
  }

  private envelope(id: number, method: string, params: Object | null): Uint8Array {
    const message: Record<string, Object> = {
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
    };
    if (params !== null) {
      message['params'] = params;
    }
    return bytesOf(JSON.stringify(message));
  }

  private ensureReady(): Promise<CoreSession> {
    if (this.session !== null) {
      return Promise.resolve(this.session);
    }
    if (this.opening !== null) {
      return this.opening;
    }
    const pending = new Promise<CoreSession>((resolve: (session: CoreSession) => void, reject: (error: CoreCallError) => void): void => {
      const opening = new CoreSession();
      const handle = openSession((data: Uint8Array): void => {
        if (opening.ended) {
          return;
        }
        this.onFrame(opening, data);
      }, (): void => {
        if (!opening.ended) {
          opening.ended = true;
          this.lost(opening);
        }
      });
      if (handle === 0) {
        reject(CoreCallError.notRunning());
        return;
      }
      opening.handle = handle;
      const helloId = ++this.nextId;
      let resolveHello: (value: Object | null) => void = (_value: Object | null): void => {};
      let rejectHello: (error: CoreCallError) => void = (_error: CoreCallError): void => {};
      const helloPromise = new Promise<Object | null>((resolve: (value: Object | null) => void, reject: (error: CoreCallError) => void): void => {
        resolveHello = resolve;
        rejectHello = reject;
      });
      opening.pending.set(helloId, new PendingEntry(resolveHello, rejectHello));
      const protocol: Record<string, Object> = { 'min': PROTOCOL_VERSION, 'max': PROTOCOL_VERSION };
      const clientInfo: Record<string, Object> = { 'name': this.clientName, 'version': '' };
      const greeting: Record<string, Object> = {
        'protocol': protocol,
        'client': clientInfo,
      };
      if (opening.ended || !coreSend(opening.handle, this.envelope(helloId, 'core.hello', greeting))) {
        this.end(opening, new CoreCallError('unavailable', 'the core refused the session'));
        reject(new CoreCallError('unavailable', 'the core refused the session'));
        return;
      }
      const timer = setTimeout((): void => {
        this.end(opening, new CoreCallError('unavailable', 'the core did not greet'));
      }, this.timeoutMillis);
      helloPromise.then((answer: Object | null): void => {
        clearTimeout(timer);
        try {
          const greeted = answer as Record<string, Object>;
          const limits = greeted['limits'] as Record<string, Object>;
          const limit = limits['maxMessage'] as number;
          if (typeof limit !== 'number' || limit <= 0) {
            throw new Error('the hello names no message limit');
          }
          opening.maxMessage = limit;
          this.session = opening;
          logInfo(`core session ${handle} ready`);
          resolve(opening);
        } catch (error) {
          const failure = new CoreCallError('unavailable', `the core did not greet: ${errorMessage(error as Error)}`);
          this.end(opening, failure);
          reject(failure);
        }
      }).catch((error: Error): void => {
        clearTimeout(timer);
        const failure = new CoreCallError('unavailable', `the core did not greet: ${errorMessage(error)}`);
        this.end(opening, failure);
        reject(failure);
      });
    });
    this.opening = pending;
    pending.then((): void => {
      if (this.opening === pending) {
        this.opening = null;
      }
    }).catch((): void => {
      if (this.opening === pending) {
        this.opening = null;
      }
    });
    return pending;
  }

  private lost(live: CoreSession): void {
    if (this.session === live) {
      this.session = null;
    }
    this.end(live, new CoreCallError('unavailable', 'the session was lost'));
  }

  private end(live: CoreSession, error: CoreCallError): void {
    if (!live.ended) {
      live.ended = true;
      closeSession(live.handle);
    }
    live.pending.forEach((entry: PendingEntry): void => {
      entry.reject(error);
    });
    live.pending.clear();
    live.watches.clear();
    const endings: (() => void)[] = [];
    live.endings.forEach((callback: () => void): void => {
      endings.push(callback);
    });
    live.endings.clear();
    for (let i = 0; i < endings.length; i++) {
      endings[i]();
    }
  }

  private onFrame(live: CoreSession, bytes: Uint8Array): void {
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(textOf(bytes)) as Object;
    } catch (error) {
      logWarn(`an unreadable message from the core: ${errorMessage(error as Error)}`);
      return;
    }
    if (!(parsed instanceof Object)) {
      return;
    }
    const message = parsed as Record<string, Object>;
    const id = message['id'];
    if (typeof id === 'number') {
      this.answer(live, id as number, message);
    } else if (message['method'] === '$/event') {
      const params = message['params'];
      if (params instanceof Object) {
        this.event(live, params as Record<string, Object>);
      }
    }
  }

  private answer(live: CoreSession, id: number, message: Record<string, Object>): void {
    const entry = live.pending.get(id);
    if (entry === undefined) {
      return;
    }
    const error = message['error'];
    if (error instanceof Object) {
      entry.reject(this.failure(error as Record<string, Object>));
      return;
    }
    const result = message['result'];
    try {
      if (result instanceof Object && entry.onResult !== null) {
        entry.onResult(live, id, result as Record<string, Object>);
      }
      entry.resolve(result === undefined ? null : result);
    } catch (error) {
      entry.reject(new CoreCallError(null, errorMessage(error as Error)));
    }
  }

  private event(live: CoreSession, params: Record<string, Object>): void {
    const sub = params['sub'] as number;
    if (params['resync'] === true) {
      const watch = live.watches.get(sub);
      if (watch !== undefined) {
        live.watches.delete(sub);
        const ending = live.endings.get(watch.callId);
        if (ending !== undefined) {
          live.endings.delete(watch.callId);
          ending();
        }
      }
      return;
    }
    const data = params['data'];
    if (!(data instanceof Object)) {
      return;
    }
    const watch = live.watches.get(sub);
    if (watch !== undefined) {
      watch.onBatch(data);
    }
  }

  private failure(error: Record<string, Object>): CoreCallError {
    const data = error['data'];
    let kind: string | null = null;
    let state: string | null = null;
    let issue: string | null = null;
    if (data instanceof Object) {
      const record = data as Record<string, Object>;
      if (typeof record['kind'] === 'string') {
        kind = record['kind'] as string;
      }
      if (typeof record['state'] === 'string') {
        state = record['state'] as string;
      }
      const issues = record['issues'];
      if (issues instanceof Array && (issues as Object[]).length > 0) {
        const first = (issues as Object[])[0];
        if (first instanceof Object) {
          const message = (first as Record<string, Object>)['message'];
          if (typeof message === 'string') {
            issue = message as string;
          }
        }
      }
    }
    const message = error['message'];
    return new CoreCallError(kind, issue !== null ? issue : (typeof message === 'string' ? message as string : ''), state);
  }
}
