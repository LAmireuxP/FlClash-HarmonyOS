import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

function resetState(overrides = {}) {
  globalThis.__pastePluginState = {
    hasData: true,
    text: '',
    readError: null,
    hasListener: true,
    order: [],
    resolve: null,
    ...overrides,
  };
}

resetState();

const flutterStub = `
export class PlatformChannel {}
export class MethodResult {}
export class Any {}
`;

const platformPluginStub = `
export class PlatformPluginCallback {}
export class PlatformPluginDelegate {}
export default class PlatformPlugin {
  constructor(platformChannel, context, delegate) {
    this.platformChannel = platformChannel;
    this.context = context;
    this.platformPluginDelegate = delegate;
    this.callback = null;
  }
}
`;

const commonStub = 'export default {};\n';

const basicServicesStub = `
export class BusinessError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}
`;

const logStub = `
export function logWarn() {}
export function errorMessage(error) {
  return String(error);
}
`;

const coordinatorStub = `
export const pasteCoordinator = {
  hasListener() {
    return globalThis.__pastePluginState.hasListener;
  },
  request() {
    const state = globalThis.__pastePluginState;
    state.order.push('request');
    return new Promise((resolve) => {
      state.resolve = resolve;
    });
  },
};
`;

const pasteTextStub = `
export function hasClipboardData() {
  return globalThis.__pastePluginState.hasData;
}

export async function readClipboardText() {
  const state = globalThis.__pastePluginState;
  if (state.readError !== null) {
    throw state.readError;
  }
  return state.text;
}
`;

const { default: PastePlugin } = await loadEts(
  'ohos/entry/src/main/ets/plugins/PastePlugin.ets',
  {
    '@ohos/flutter_ohos': flutterStub,
    '@ohos/flutter_ohos/src/main/ets/plugin/PlatformPlugin': platformPluginStub,
    '@ohos.app.ability.common': commonStub,
    '@kit.BasicServicesKit': basicServicesStub,
    '../utils/Log': logStub,
    '../utils/PasteCoordinator': coordinatorStub,
    '../utils/PasteText': pasteTextStub,
  },
);

const tick = () => new Promise((resolve) => setImmediate(resolve));

function mount(beforePrompt) {
  const channel = {
    handler: null,
    setPlatformMessageHandler(handler) {
      this.handler = handler;
    },
  };
  const context = { getApplicationContext() { return {}; } };
  new PastePlugin(channel, context, {}, beforePrompt);
  return channel.handler;
}

function resultRecorder() {
  return {
    called: false,
    value: 'unset',
    success(value) {
      this.called = true;
      this.value = value;
    },
  };
}

test('an empty clipboard answers null without reading or prompting', () => {
  resetState({ hasData: false });
  const handler = mount(null);
  const result = resultRecorder();
  handler.getClipboardData(result);
  assert.equal(result.called, true);
  assert.equal(result.value, null);
  assert.deepEqual(globalThis.__pastePluginState.order, []);
});

test('a permitted read returns the text without a prompt', async () => {
  resetState({ text: 'hello' });
  const handler = mount(null);
  const result = resultRecorder();
  handler.getClipboardData(result);
  await tick();
  assert.equal(result.value instanceof Map, true);
  assert.equal(result.value.get('text'), 'hello');
  assert.deepEqual(globalThis.__pastePluginState.order, []);
});

test('an empty permitted read answers null without a prompt', async () => {
  resetState({ text: '' });
  const handler = mount(null);
  const result = resultRecorder();
  handler.getClipboardData(result);
  await tick();
  assert.equal(result.called, true);
  assert.equal(result.value, null);
  assert.deepEqual(globalThis.__pastePluginState.order, []);
});

test('a denied read refreshes the prompt inset, asks, and replies with the pasted text', async () => {
  resetState({ readError: { code: 201, message: 'denied' } });
  const handler = mount(() => {
    globalThis.__pastePluginState.order.push('beforePrompt');
  });
  const result = resultRecorder();
  handler.getClipboardData(result);
  await tick();
  assert.deepEqual(globalThis.__pastePluginState.order, ['beforePrompt', 'request']);
  assert.equal(result.called, false);
  globalThis.__pastePluginState.resolve('granted');
  await tick();
  assert.equal(result.value.get('text'), 'granted');
});

test('a cancelled prompt answers null', async () => {
  resetState({ readError: { code: 201, message: 'denied' } });
  const handler = mount(null);
  const result = resultRecorder();
  handler.getClipboardData(result);
  await tick();
  globalThis.__pastePluginState.resolve(null);
  await tick();
  assert.equal(result.called, true);
  assert.equal(result.value, null);
});

test('an empty pasted text answers null', async () => {
  resetState({ readError: { code: 201, message: 'denied' } });
  const handler = mount(null);
  const result = resultRecorder();
  handler.getClipboardData(result);
  await tick();
  globalThis.__pastePluginState.resolve('');
  await tick();
  assert.equal(result.called, true);
  assert.equal(result.value, null);
});

test('no mounted prompt listener answers null without requesting', async () => {
  resetState({ readError: { code: 201, message: 'denied' }, hasListener: false });
  const handler = mount(null);
  const result = resultRecorder();
  handler.getClipboardData(result);
  await tick();
  assert.equal(result.called, true);
  assert.equal(result.value, null);
  assert.deepEqual(globalThis.__pastePluginState.order, []);
});
