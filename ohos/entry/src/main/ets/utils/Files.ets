import { fileIo } from '@kit.CoreFileKit';

export function fileExists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (_error) {
    return false;
  }
}

export function readTextFile(path: string): string {
  return fileIo.readTextSync(path);
}

export function writeTextFile(path: string, text: string): void {
  const file = fileIo.openSync(
    path,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC,
  );
  try {
    fileIo.writeSync(file.fd, text);
  } finally {
    fileIo.closeSync(file);
  }
}

export function renameFile(from: string, to: string): void {
  fileIo.renameSync(from, to);
}

export function removeFile(path: string): void {
  fileIo.unlinkSync(path);
}

export function listFiles(path: string): string[] {
  return fileIo.listFileSync(path);
}

export function makeDirectory(path: string): void {
  fileIo.mkdirSync(path);
}

export function removeDirectory(path: string): void {
  const names = fileIo.listFileSync(path);
  for (let i = 0; i < names.length; i++) {
    fileIo.unlinkSync(`${path}/${names[i]}`);
  }
  fileIo.rmdirSync(path);
}

export function closeDescriptor(fd: number): void {
  fileIo.closeSync(fd);
}
