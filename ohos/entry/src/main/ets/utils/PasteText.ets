import { pasteboard } from '@kit.BasicServicesKit';

const TEXT_TYPES: string[] = [
  pasteboard.MIMETYPE_TEXT_PLAIN,
  pasteboard.MIMETYPE_TEXT_HTML,
];

export function hasClipboardData(): boolean {
  try {
    return pasteboard.getSystemPasteboard().hasDataSync();
  } catch (_error) {
    return true;
  }
}

export async function readClipboardText(): Promise<string> {
  const pasteData: pasteboard.PasteData = await pasteboard.getSystemPasteboard().getData();
  return extractPasteDataText(pasteData);
}

export function readClipboardTextSyncStart(): Promise<string> {
  const pasteData: pasteboard.PasteData = pasteboard.getSystemPasteboard().getDataSync();
  return extractPasteDataText(pasteData);
}

export async function extractPasteDataText(pasteData: pasteboard.PasteData): Promise<string> {
  let text = '';
  const count = pasteData.getRecordCount();
  for (let i = 0; i < count; i++) {
    text += await recordText(pasteData.getRecord(i));
  }
  return text;
}

async function recordText(record: pasteboard.PasteDataRecord): Promise<string> {
  if (
    record.mimeType === pasteboard.MIMETYPE_TEXT_PLAIN &&
    typeof record.plainText === 'string' &&
    record.plainText.length > 0
  ) {
    return record.plainText;
  }
  let types: string[] = TEXT_TYPES;
  try {
    types = record.getValidTypes(TEXT_TYPES);
  } catch (_error) {
  }
  for (let i = 0; i < types.length; i++) {
    const text = await typedText(record, types[i]);
    if (text.length > 0) {
      return text;
    }
  }
  return fallbackText(record);
}

async function typedText(record: pasteboard.PasteDataRecord, type: string): Promise<string> {
  try {
    const value = await record.getData(type);
    if (typeof value !== 'string' || value.length === 0) {
      return '';
    }
    if (type === pasteboard.MIMETYPE_TEXT_HTML) {
      return htmlText(value);
    }
    return value;
  } catch (_error) {
    return '';
  }
}

async function fallbackText(record: pasteboard.PasteDataRecord): Promise<string> {
  try {
    if (record.mimeType === pasteboard.MIMETYPE_TEXT_PLAIN) {
      const text = record.plainText;
      if (typeof text === 'string' && text.length > 0) {
        return text;
      }
      return '';
    }
    if (record.mimeType === pasteboard.MIMETYPE_TEXT_HTML) {
      const html = record.htmlText;
      if (typeof html === 'string' && html.length > 0) {
        return htmlText(html);
      }
      return '';
    }
  } catch (_error) {
  }
  return '';
}

async function htmlText(html: string): Promise<string> {
  try {
    const styled: StyledString = await StyledString.fromHtml(html);
    return styled.getString();
  } catch (_error) {
    return '';
  }
}
