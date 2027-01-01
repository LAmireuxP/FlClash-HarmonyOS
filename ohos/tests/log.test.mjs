import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

const hilogStub = `
export const hilog = {
  info() {},
  warn() {},
  error() {},
};
`;

const { errorMessage, logError, logInfo, logWarn } = await loadEts(
  'ohos/entry/src/main/ets/utils/Log.ets',
  { '@kit.PerformanceAnalysisKit': hilogStub },
);

test('errorMessage returns the message of an Error instance', () => {
  assert.equal(errorMessage(new Error('boom')), 'boom');
});

test('errorMessage formats a BusinessError with a numeric code', () => {
  assert.equal(errorMessage({ code: 201, message: 'denied' }), 'code=201 denied');
  assert.equal(errorMessage({ code: 12 }), 'code=12');
  assert.equal(errorMessage({ code: 1300002, message: '' }), 'code=1300002');
});

test('errorMessage falls back to a bare message or the value itself', () => {
  assert.equal(errorMessage({ message: 'only message' }), 'only message');
  assert.equal(errorMessage({ code: '201', message: 'type ignored' }), 'type ignored');
  assert.equal(errorMessage({}), '[object Object]');
  assert.equal(errorMessage('raw'), 'raw');
  assert.equal(errorMessage(null), 'null');
  assert.equal(errorMessage(undefined), 'undefined');
});

test('the log helpers never throw for a string message', () => {
  assert.doesNotThrow(() => logInfo('info'));
  assert.doesNotThrow(() => logWarn('warn'));
  assert.doesNotThrow(() => logError('error', new Error('detail')));
});
