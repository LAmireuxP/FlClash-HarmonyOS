import assert from 'node:assert/strict';
import test from 'node:test';
import { loadEts } from './loader.mjs';

const coordinator = await loadEts(
  'ohos/entry/src/main/ets/utils/PasteCoordinator.ets',
  {},
);

const { PasteCoordinator, PASTE_PROMPT_TIMEOUT_MS, pasteCoordinator } = coordinator;

test('the module exports one shared coordinator with a 60 s default timeout', () => {
  assert.ok(pasteCoordinator instanceof PasteCoordinator);
  assert.equal(PASTE_PROMPT_TIMEOUT_MS, 60000);
});

test('request resolves with the text passed to complete', async () => {
  const paste = new PasteCoordinator();
  const seen = [];
  paste.setPromptListener((visible) => seen.push(visible));
  assert.equal(paste.hasListener(), true);
  const pending = paste.request(1000);
  assert.equal(paste.isPending(), true);
  paste.complete('secret');
  assert.equal(await pending, 'secret');
  assert.equal(paste.isPending(), false);
  assert.deepEqual(seen, [true, false]);
});

test('a listener attached while a request is pending shows the prompt at once', async () => {
  const paste = new PasteCoordinator();
  const pending = paste.request(1000);
  const seen = [];
  paste.setPromptListener((visible) => seen.push(visible));
  assert.deepEqual(seen, [true]);
  paste.complete('late');
  assert.equal(await pending, 'late');
  assert.deepEqual(seen, [true, false]);
});

test('a listener attached with nothing pending stays silent', () => {
  const paste = new PasteCoordinator();
  const seen = [];
  paste.setPromptListener((visible) => seen.push(visible));
  assert.deepEqual(seen, []);
  assert.equal(paste.hasListener(), true);
});

test('cancel settles a pending request with null and hides the prompt', async () => {
  const paste = new PasteCoordinator();
  const seen = [];
  paste.setPromptListener((visible) => seen.push(visible));
  const pending = paste.request(1000);
  paste.cancel();
  assert.equal(await pending, null);
  assert.equal(paste.isPending(), false);
  assert.deepEqual(seen, [true, false]);
});

test('a newer request settles the older one with null', async () => {
  const paste = new PasteCoordinator();
  const first = paste.request(1000);
  const second = paste.request(1000);
  assert.equal(await first, null);
  assert.equal(paste.isPending(), true);
  paste.complete('second');
  assert.equal(await second, 'second');
  assert.equal(paste.isPending(), false);
});

test('a request times out to null', async () => {
  const paste = new PasteCoordinator();
  const started = Date.now();
  const text = await paste.request(20);
  assert.equal(text, null);
  assert.equal(paste.isPending(), false);
  assert.ok(Date.now() - started >= 10);
});

test('complete cancels the timeout so a later request is not settled early', async () => {
  const paste = new PasteCoordinator();
  const first = paste.request(20);
  paste.complete('done');
  assert.equal(await first, 'done');
  const second = paste.request(200);
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.equal(paste.isPending(), true);
  paste.complete('later');
  assert.equal(await second, 'later');
});

test('cancel and complete are idempotent when nothing is pending', () => {
  const paste = new PasteCoordinator();
  assert.equal(paste.isPending(), false);
  paste.cancel();
  paste.complete('ignored');
  assert.equal(paste.isPending(), false);
});

test('an empty completed text still resolves the request', async () => {
  const paste = new PasteCoordinator();
  const pending = paste.request(1000);
  paste.complete('');
  assert.equal(await pending, '');
  assert.equal(paste.isPending(), false);
});
