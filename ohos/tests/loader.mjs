import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import * as nodeModule from 'node:module';

const stripTypeScriptTypes = nodeModule.stripTypeScriptTypes;

const HERE = dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = resolve(HERE, '..', '..');

let workDir = null;
let fileCounter = 0;

function tempFile(name) {
  if (workDir === null) {
    workDir = mkdtempSync(join(tmpdir(), 'flclash-ohos-tests-'));
    process.on('exit', () => {
      try {
        rmSync(workDir, { recursive: true, force: true });
      } catch {
      }
    });
  }
  const file = join(workDir, `${fileCounter++}_${name}`);
  return file;
}

function stripTypes(source, sourceUrl) {
  if (typeof stripTypeScriptTypes !== 'function') {
    throw new Error(`node:module.stripTypeScriptTypes is unavailable on ${process.version}`);
  }
  return stripTypeScriptTypes(source, { mode: 'strip', sourceUrl });
}

function rewriteImports(source, resolveSpecifier) {
  const lines = source.split('\n');
  const output = [];
  let index = 0;
  while (index < lines.length) {
    const line = lines[index];
    if (/^\s*import\s/.test(line) && !/^\s*import\s*\(/.test(line)) {
      let statement = line;
      let end = index;
      while (!/;\s*$/.test(statement) && end + 1 < lines.length) {
        end += 1;
        statement += `\n${lines[end]}`;
      }
      const match = statement.match(/(?:from\s*|import\s*)['"]([^'"]+)['"]/);
      if (match !== null) {
        const target = resolveSpecifier(match[1]);
        statement = statement.replace(match[0], match[0].replace(match[1], target));
      }
      output.push(statement);
      index = end + 1;
      continue;
    }
    output.push(line);
    index += 1;
  }
  return output.join('\n');
}

export function loadEts(relativePath, stubs = {}) {
  const stubsKey = new Map();
  const resolveSpecifier = (specifier) => {
    if (!Object.prototype.hasOwnProperty.call(stubs, specifier)) {
      throw new Error(`no stub for import "${specifier}" while loading ${relativePath}`);
    }
    const key = `${specifier}\u0000${stubs[specifier]}`;
    let file = stubsKey.get(key);
    if (file === undefined) {
      file = tempFile('stub.mjs');
      writeFileSync(file, stubs[specifier], 'utf8');
      stubsKey.set(key, file);
    }
    return pathToFileURL(file).href;
  };
  const absolute = resolve(REPO_ROOT, relativePath);
  const source = readFileSync(absolute, 'utf8');
  const stripped = stripTypes(source, pathToFileURL(absolute).href);
  const rewritten = rewriteImports(stripped, resolveSpecifier);
  const moduleFile = tempFile('module.mjs');
  writeFileSync(moduleFile, rewritten, 'utf8');
  return import(pathToFileURL(moduleFile).href);
}

export function stubSource(exportsText) {
  return `${exportsText}\n`;
}
