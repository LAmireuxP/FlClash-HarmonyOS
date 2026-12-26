export class Bundle {
  packageName: string = '';
  label: string = '';
  system: boolean = false;
  internet: boolean = false;
  lastUpdateTime: number = 0;

  constructor() {}

  toJson(): Record<string, Object> {
    return {
      'packageName': this.packageName,
      'label': this.label,
      'system': this.system,
      'internet': this.internet,
      'lastUpdateTime': this.lastUpdateTime,
    };
  }
}
