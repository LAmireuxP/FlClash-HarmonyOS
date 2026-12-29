import { connection } from '@kit.NetworkKit';

export class Network {
  bearerTypes: connection.NetBearType[] = [];
  networkCap: connection.NetCap[] = [];
  dnses: connection.NetAddress[] = [];

  constructor() {}
}
