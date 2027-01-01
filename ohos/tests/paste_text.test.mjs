import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

globalThis.__pasteboardState = null;

class StyledString {
  #text;

  constructor(text) {
    this.#text = text;
  }

  getString() {
    return this.#text;
  }

  static async fromHtml(html) {
    return new StyledString(html.replace(/<[^>]+>/g, ''));
  }
}

globalThis.StyledString = StyledString;

const pasteboardStub = `
function state() {
  if (globalThis.__pasteboardState === null) {
    globalThis.__pasteboardState = {
      data: null,
      hasDataError: null,
      getDataError: null,
      getDataSyncError: null,
    };
  }
  return globalThis.__pasteboardState;
}

function systemPasteboard() {
  return {
    hasDataSync() {
      const current = state();
      if (current.hasDataError !== null) {
        throw current.hasDataError;
      }
      return current.data !== null;
    },
    async getData() {
      const current = state();
      if (current.getDataError !== null) {
        throw current.getDataError;
      }
      return current.data;
    },
    getDataSync() {
      const current = state();
      if (current.getDataSyncError !== null) {
        throw current.getDataSyncError;
      }
      return current.data;
    },
  };
}

export const pasteboard = {
  MIMETYPE_TEXT_PLAIN: 'text/plain',
  MIMETYPE_TEXT_HTML: 'text/html',
  getSystemPasteboard() {
    return systemPasteboard();
  },
};
`;

const PasteText = await loadEts(
  'ohos/entry/src/main/ets/utils/PasteText.ets',
  { '@kit.BasicServicesKit': pasteboardStub },
);

const {
  hasClipboardData,
  readClipboardText,
  readClipboardTextSyncStart,
  extractPasteDataText,
} = PasteText;

function resetState(overrides = {}) {
  globalThis.__pasteboardState = {
    data: null,
    hasDataError: null,
    getDataError: null,
    getDataSyncError: null,
    ...overrides,
  };
}

function pasteData(records) {
  return {
    getRecordCount() {
      return records.length;
    },
    getRecord(index) {
      return records[index];
    },
  };
}

function makeRecord({ mimeType, plainText, htmlText, validTypes = [], entries = {} }) {
  const calls = { getValidTypes: 0, getData: [] };
  return {
    mimeType,
    plainText,
    htmlText,
    calls,
    getValidTypes(types) {
      calls.getValidTypes += 1;
      if (validTypes instanceof Error) {
        throw validTypes;
      }
      return validTypes.length > 0 ? validTypes : types;
    },
    async getData(type) {
      calls.getData.push(type);
      if (Object.prototype.hasOwnProperty.call(entries, type)) {
        const value = entries[type];
        if (value instanceof Error) {
          throw value;
        }
        return value;
      }
      return null;
    },
  };
}

test('hasClipboardData reports the system clipboard state', () => {
  resetState({ data: null });
  assert.equal(hasClipboardData(), false);
  resetState({ data: pasteData([]) });
  assert.equal(hasClipboardData(), true);
});

test('hasClipboardData assumes data when the clipboard throws', () => {
  resetState({ hasDataError: new Error('denied') });
  assert.equal(hasClipboardData(), true);
});

test('a plain record returns its text without any record IPC', async () => {
  const entry = makeRecord({ mimeType: 'text/plain', plainText: 'secret' });
  assert.equal(await extractPasteDataText(pasteData([entry])), 'secret');
  assert.equal(entry.calls.getValidTypes, 0);
  assert.deepEqual(entry.calls.getData, []);
});

test('records are concatenated in order', async () => {
  const first = makeRecord({ mimeType: 'text/plain', plainText: 'foo' });
  const second = makeRecord({ mimeType: 'text/plain', plainText: 'bar' });
  assert.equal(await extractPasteDataText(pasteData([first, second])), 'foobar');
});

test('an HTML record is fetched by type and converted to plain text', async () => {
  const entry = makeRecord({
    mimeType: 'text/html',
    validTypes: ['text/html'],
    entries: { 'text/html': '<b>hi</b>' },
  });
  assert.equal(await extractPasteDataText(pasteData([entry])), 'hi');
  assert.deepEqual(entry.calls.getData, ['text/html']);
});

test('fallback never renders the literal undefined', async () => {
  const plain = makeRecord({ mimeType: 'text/plain', plainText: undefined, validTypes: ['text/plain'] });
  assert.equal(await extractPasteDataText(pasteData([plain])), '');
  const html = makeRecord({ mimeType: 'text/html', htmlText: undefined, validTypes: ['text/html'] });
  assert.equal(await extractPasteDataText(pasteData([html])), '');
});

test('readClipboardText reads the async system data', async () => {
  resetState({ data: pasteData([makeRecord({ mimeType: 'text/plain', plainText: 'async' })]) });
  assert.equal(await readClipboardText(), 'async');
});

test('readClipboardTextSyncStart throws synchronously when the sync read fails', () => {
  resetState({ getDataSyncError: { code: 201, message: 'denied' } });
  assert.throws(() => readClipboardTextSyncStart());
});
