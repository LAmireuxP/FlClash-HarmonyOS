import { rpc } from '@kit.IPCKit';
import { util } from '@kit.ArkTS';

const CHUNK_SIZE = 65536;
const MAX_PENDING_SESSIONS = 64;
const SESSION_TIMEOUT_MS = 60_000;
const ENCODER: util.TextEncoder = util.TextEncoder.create();
const DECODER: util.TextDecoder = util.TextDecoder.create();
const DECODE_OPTIONS: util.DecodeToStringOptions = { stream: false };

class PartialSession {
  parts: Uint8Array[];
  updatedAt: number;

  constructor(parts: Uint8Array[], updatedAt: number) {
    this.parts = parts;
    this.updatedAt = updatedAt;
  }
}

export function bytesOf(text: string): Uint8Array {
  return ENCODER.encodeInto(text);
}

export function textOf(bytes: Uint8Array): string {
  return DECODER.decodeToString(bytes, DECODE_OPTIONS);
}

export class ChunkedSender {
  private nextSessionId: number = 0;

  async sendBytes(
    remote: rpc.RemoteObject,
    code: number,
    bytes: Uint8Array,
    writeExtra: ((send: rpc.MessageSequence) => void) | null,
  ): Promise<rpc.RequestResult | null> {
    const sessionId = this.nextSessionId;
    this.nextSessionId = this.nextSessionId + 1;
    const chunkCount = bytes.length === 0 ? 1 : Math.ceil(bytes.length / CHUNK_SIZE);
    let result: rpc.RequestResult | null = null;
    for (let i = 0; i < chunkCount; i++) {
      const start = i * CHUNK_SIZE;
      const end = Math.min(start + CHUNK_SIZE, bytes.length);
      const chunk = bytes.subarray(start, end);
      const isLast = i === chunkCount - 1;
      const options = new rpc.MessageOption();
      options.setAsync(false);
      const send = rpc.MessageSequence.create();
      const reply = rpc.MessageSequence.create();
      send.writeInt(sessionId);
      send.writeBoolean(isLast);
      send.writeInt(chunk.length);
      if (chunk.length > 0) {
        let payload = chunk.buffer as ArrayBuffer;
        if (chunk.byteOffset !== 0 || chunk.byteLength !== chunk.buffer.byteLength) {
          const copy = new Uint8Array(chunk.length);
          copy.set(chunk);
          payload = copy.buffer as ArrayBuffer;
        }
        send.writeArrayBuffer(payload, rpc.TypeCode.UINT8_ARRAY);
      }
      if (isLast && writeExtra !== null) {
        writeExtra(send);
      }
      try {
        result = await remote.sendMessageRequest(code, send, reply, options);
      } finally {
        send.reclaim();
        reply.reclaim();
      }
    }
    return result;
  }

  async sendText(
    remote: rpc.RemoteObject,
    code: number,
    text: string,
    writeExtra: ((send: rpc.MessageSequence) => void) | null,
  ): Promise<rpc.RequestResult | null> {
    return await this.sendBytes(remote, code, bytesOf(text), writeExtra);
  }
}

export class ChunkedReader {
  private buffers: Map<number, PartialSession> = new Map<number, PartialSession>();

  clear(): void {
    this.buffers.clear();
  }

  private evict(now: number): void {
    const keys: number[] = [];
    this.buffers.forEach((pending: PartialSession, sessionId: number): void => {
      if (now - pending.updatedAt > SESSION_TIMEOUT_MS) {
        keys.push(sessionId);
      }
    });
    for (let i = 0; i < keys.length; i++) {
      this.buffers.delete(keys[i]);
    }
    if (this.buffers.size <= MAX_PENDING_SESSIONS) {
      return;
    }
    const ordered: number[] = [];
    this.buffers.forEach((_pending: PartialSession, sessionId: number): void => {
      ordered.push(sessionId);
    });
    for (let i = 0; i < ordered.length && this.buffers.size > MAX_PENDING_SESSIONS; i++) {
      this.buffers.delete(ordered[i]);
    }
  }

  read(sequence: rpc.MessageSequence): Uint8Array | null {
    const sessionId = sequence.readInt();
    const isLast = sequence.readBoolean();
    const length = sequence.readInt();
    const chunk: Uint8Array = length > 0
      ? new Uint8Array(sequence.readArrayBuffer(rpc.TypeCode.UINT8_ARRAY))
      : new Uint8Array(0);
    const now = Date.now();
    const existing = this.buffers.get(sessionId);
    const parts = existing === undefined ? [] : existing.parts;
    parts.push(chunk);
    if (!isLast) {
      this.buffers.delete(sessionId);
      this.buffers.set(sessionId, new PartialSession(parts, now));
      this.evict(now);
      return null;
    }
    this.buffers.delete(sessionId);
    let totalLength = 0;
    for (let i = 0; i < parts.length; i++) {
      totalLength = totalLength + parts[i].length;
    }
    const allBytes = new Uint8Array(totalLength);
    let offset = 0;
    for (let i = 0; i < parts.length; i++) {
      allBytes.set(parts[i], offset);
      offset = offset + parts[i].length;
    }
    return allBytes;
  }
}
