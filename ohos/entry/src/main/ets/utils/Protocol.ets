export enum RpcCode {
  COMMAND = 1,
  BIND_CALLBACK = 2,
  FRAME_SEND = 3,
}

export enum CallbackCode {
  TEXT = 0,
  FRAME = 1,
}

export const PACKAGE_NAME = 'com.follow.clash';
export const ACTION_DISCONNECT_VPN = 'com.follow.clash.action.DISCONNECT_VPN';
export const SERVICE_CHANNEL = `${PACKAGE_NAME}/service`;
export const OBSERVATION_CHANNEL = `${PACKAGE_NAME}/service/observation`;
export const FRAMES_CHANNEL = `${PACKAGE_NAME}/service/frames`;
export const APP_CHANNEL = `${PACKAGE_NAME}/app`;
export const LINK_CHANNEL = `${PACKAGE_NAME}/link`;
export const WIFI_SSID_CHANNEL = `${PACKAGE_NAME}/wifi_ssid`;
