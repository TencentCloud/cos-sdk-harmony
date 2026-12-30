import fs, { ReadOptions } from '@ohos.file.fs';
import { ContentType } from './HttpConstants';

import { RequestBodySerializer } from './RequestBodySerializer';

export class RequestFileBodyWrapper extends RequestBodySerializer {
  filePath :string;
  offset :number = 0;
  length :number = 0;
  constructor(file: string, offset: number, length: number) {
    super();
    this.filePath = file;
    this.offset = offset;
    this.length = length;
  }

  private readOptions(): ReadOptions {
    return {
      offset: this.offset,
      length: this.length
    };
  }

  body(): ArrayBuffer {
    const file: fs.File = fs.openSync(this.filePath, fs.OpenMode.READ_ONLY);
    try {
      if (this.length == 0) {
        this.length = fs.statSync(file.fd).size;
        this.offset = 0;
      }
      const buffer: ArrayBuffer = new ArrayBuffer(this.length);
      fs.readSync(file.fd, buffer, this.readOptions());
      return buffer;
    } finally {
      fs.closeSync(file);
    }
  }

  async bodyAsync(): Promise<ArrayBuffer> {
    const file: fs.File = await fs.open(this.filePath, fs.OpenMode.READ_ONLY);
    try {
      if (this.length == 0) {
        this.length = (await fs.stat(file.fd)).size;
        this.offset = 0;
      }
      const buffer: ArrayBuffer = new ArrayBuffer(this.length);
      await fs.read(file.fd, buffer, this.readOptions());
      return buffer;
    } finally {
      await fs.close(file);
    }
  }

  contentType(): string {
    return ContentType.OCTET_STREAM;
  }

  contentLength(): number {
    return this.length;
  }

}