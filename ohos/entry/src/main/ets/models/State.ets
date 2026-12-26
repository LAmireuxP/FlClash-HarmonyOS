export enum AccessControlMode {
  ACCEPT_SELECTED = 'acceptSelected',
  REJECT_SELECTED = 'rejectSelected',
}

export class AccessControlProps {
  enable: boolean = false;
  mode: AccessControlMode = AccessControlMode.ACCEPT_SELECTED;
  acceptList: string[] = [];
  rejectList: string[] = [];

  constructor() {}

  static fromJson(raw: Record<string, Object> | null): AccessControlProps {
    const props = new AccessControlProps();
    if (raw === null) {
      return props;
    }
    const enable = raw['enable'];
    if (enable instanceof Boolean) {
      props.enable = enable.valueOf();
    } else if (typeof enable === 'boolean') {
      props.enable = enable as boolean;
    }
    const mode = raw['mode'];
    if (mode === AccessControlMode.REJECT_SELECTED) {
      props.mode = AccessControlMode.REJECT_SELECTED;
    }
    const acceptList = raw['acceptList'];
    if (acceptList instanceof Array) {
      props.acceptList = (acceptList as Object[]).map((item: Object): string => `${item}`);
    }
    const rejectList = raw['rejectList'];
    if (rejectList instanceof Array) {
      props.rejectList = (rejectList as Object[]).map((item: Object): string => `${item}`);
    }
    return props;
  }
}

export class VpnOptions {
  enable: boolean = false;
  port: number = 0;
  ipv6: boolean = false;
  dnsHijacking: boolean = false;
  inet4Address: string = '';
  inet6Address: string = '';
  accessControlProps: AccessControlProps = new AccessControlProps();
  allowBypass: boolean = false;
  systemProxy: boolean = false;
  bypassDomain: string[] = [];
  routes: string[] = [];
  mtu: number = 0;
  congestionController: string = '';

  constructor() {}

  static fromJson(raw: Object | null | undefined): VpnOptions {
    const options = new VpnOptions();
    if (!(raw instanceof Object)) {
      return options;
    }
    const value = raw as Record<string, Object>;
    options.enable = boolOf(value['enable'], false);
    options.port = intOf(value['port'], 0);
    options.ipv6 = boolOf(value['ipv6'], false);
    options.dnsHijacking = boolOf(value['dnsHijacking'], false);
    options.inet4Address = stringOf(value['inet4Address'], '');
    options.inet6Address = stringOf(value['inet6Address'], '');
    const access = value['accessControlProps'];
    options.accessControlProps = AccessControlProps.fromJson(
      access instanceof Object ? access as Record<string, Object> : null,
    );
    options.allowBypass = boolOf(value['allowBypass'], false);
    options.systemProxy = boolOf(value['systemProxy'], false);
    options.bypassDomain = stringListOf(value['bypassDomain']);
    const routes = value['routes'];
    const legacyRoutes = value['routeAddress'];
    options.routes = routes !== undefined ? stringListOf(routes) : stringListOf(legacyRoutes);
    options.mtu = intOf(value['mtu'], 0);
    options.congestionController = stringOf(value['congestionController'], '');
    return options;
  }

  toJson(): Record<string, Object> {
    return {
      'enable': this.enable,
      'port': this.port,
      'ipv6': this.ipv6,
      'dnsHijacking': this.dnsHijacking,
      'inet4Address': this.inet4Address,
      'inet6Address': this.inet6Address,
      'accessControlProps': {
        'enable': this.accessControlProps.enable,
        'mode': this.accessControlProps.mode,
        'acceptList': this.accessControlProps.acceptList,
        'rejectList': this.accessControlProps.rejectList,
      } as Record<string, Object>,
      'allowBypass': this.allowBypass,
      'systemProxy': this.systemProxy,
      'bypassDomain': this.bypassDomain,
      'routes': this.routes,
      'mtu': this.mtu,
      'congestionController': this.congestionController,
    };
  }

  sameAs(other: VpnOptions): boolean {
    return JSON.stringify(this.toJson()) === JSON.stringify(other.toJson());
  }
}

export class SharedState {
  startTip: string = 'Starting VPN...';
  stopTip: string = 'Stopping VPN...';
  currentProfileName: string = 'FlClash';
  stopText: string = 'Stop';
  onlyStatisticsProxy: boolean = false;
  showStopAction: boolean = true;
  mitm: boolean = false;
  vpnOptions: VpnOptions | null = null;
  externalController: string = '';
  externalControllerCors: boolean = false;

  constructor() {}

  static fromJson(raw: Object | null | undefined): SharedState {
    const state = new SharedState();
    if (!(raw instanceof Object)) {
      return state;
    }
    const value = raw as Record<string, Object>;
    state.startTip = stringOf(value['startTip'], state.startTip);
    state.stopTip = stringOf(value['stopTip'], state.stopTip);
    state.currentProfileName = stringOf(value['currentProfileName'], state.currentProfileName);
    state.stopText = stringOf(value['stopText'], state.stopText);
    state.onlyStatisticsProxy = boolOf(value['onlyStatisticsProxy'], false);
    state.showStopAction = boolOf(value['showStopAction'], true);
    state.mitm = boolOf(value['mitm'], false);
    const vpn = value['vpnOptions'];
    state.vpnOptions = vpn instanceof Object ? VpnOptions.fromJson(vpn) : null;
    state.externalController = stringOf(value['externalController'], '');
    state.externalControllerCors = boolOf(value['externalControllerCors'], false);
    return state;
  }
}

export class RunObservation {
  options: VpnOptions;
  startedAt: number;

  constructor(options: VpnOptions, startedAt: number) {
    this.options = options;
    this.startedAt = startedAt;
  }

  toJson(): Record<string, Object> {
    return {
      'options': this.options.toJson(),
      'startedAt': this.startedAt,
    };
  }
}

export class RunId {
  generation: number;
  serial: number;

  constructor(generation: number, serial: number) {
    this.generation = generation;
    this.serial = serial;
  }

  equals(other: RunId | null): boolean {
    return other !== null && this.generation === other.generation && this.serial === other.serial;
  }

  toJson(): Record<string, Object> {
    return { 'generation': this.generation, 'serial': this.serial };
  }
}

export class SetupParams {
  'test-url': string = '';
  'selected-map': Record<string, string> = {};

  constructor() {}
}

export class State {
  startTip: string = 'Starting VPN...';
  stopTip: string = 'Stopping VPN...';
  crashlytics: boolean = true;
  currentProfileName: string = 'FlClash';
  stopText: string = 'Stop';
  onlyStatisticsProxy: boolean = false;
  vpnOptions: VpnOptions | null = null;
  setupParams: SetupParams | null = null;

  constructor() {}
}

export function boolOf(value: Object | null | undefined, fallback: boolean): boolean {
  if (typeof value === 'boolean') {
    return value as boolean;
  }
  return fallback;
}

export function intOf(value: Object | null | undefined, fallback: number): number {
  if (typeof value === 'number') {
    return Math.trunc(value as number);
  }
  return fallback;
}

export function numberOrNull(value: Object | null | undefined): number | null {
  if (typeof value === 'number') {
    return value as number;
  }
  return null;
}

export function stringOf(value: Object | null | undefined, fallback: string): string {
  if (typeof value === 'string') {
    return value as string;
  }
  return fallback;
}

export function stringListOf(value: Object | null | undefined): string[] {
  if (!(value instanceof Array)) {
    return [];
  }
  return (value as Object[]).map((item: Object): string => `${item}`);
}

export function recordOf(value: Object | null | undefined): Record<string, Object> {
  if (value instanceof Object) {
    return value as Record<string, Object>;
  }
  return {};
}
