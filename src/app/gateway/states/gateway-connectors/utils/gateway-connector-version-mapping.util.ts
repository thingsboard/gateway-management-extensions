///
/// Copyright © 2016-2025 The Thingsboard Authors
///
/// Licensed under the Apache License, Version 2.0 (the "License");
/// you may not use this file except in compliance with the License.
/// You may obtain a copy of the License at
///
///     http://www.apache.org/licenses/LICENSE-2.0
///
/// Unless required by applicable law or agreed to in writing, software
/// distributed under the License is distributed on an "AS IS" BASIS,
/// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
/// See the License for the specific language governing permissions and
/// limitations under the License.
///

import {
  BacnetBasicConfig,
  ConnectorBaseInfo,
  ModbusBasicConfig,
  MQTTBasicConfig,
  OPCBasicConfig,
  RestBasicConfig,
  SocketBasicConfig,
} from '../models/public-api';
import {
  ConnectorBaseConfig,
  ConnectorType,
  GatewayConnector,
  GatewayVersion,
  GatewayVersionedDefaultConfig,
  getDefaultConfig,
} from '../../../shared/models/public-api';
import {
  MqttVersionProcessor,
  OpcVersionProcessor,
  ModbusVersionProcessor,
  SocketVersionProcessor,
  BacnetVersionProcessor,
  RestVersionProcessor,
} from '../abstract/public-api';
import { isNumber, isString } from '@core/public-api';

export abstract class GatewayConnectorVersionMappingUtil {

  static getConfig(connector: GatewayConnector, gatewayVersion: string): GatewayConnector {
    switch(connector.type) {
      case ConnectorType.MQTT:
        return new MqttVersionProcessor(gatewayVersion, connector as GatewayConnector<MQTTBasicConfig>).getProcessedByVersion();
      case ConnectorType.OPCUA:
        return new OpcVersionProcessor(gatewayVersion, connector as GatewayConnector<OPCBasicConfig>).getProcessedByVersion();
      case ConnectorType.MODBUS:
        return new ModbusVersionProcessor(gatewayVersion, connector as GatewayConnector<ModbusBasicConfig>).getProcessedByVersion();
      case ConnectorType.SOCKET:
        return new SocketVersionProcessor(gatewayVersion, connector as GatewayConnector<SocketBasicConfig>).getProcessedByVersion();
      case ConnectorType.BACNET:
        return new BacnetVersionProcessor(gatewayVersion, connector as GatewayConnector<BacnetBasicConfig>).getProcessedByVersion();
      case ConnectorType.REST:
        return new RestVersionProcessor(gatewayVersion, connector as GatewayConnector<RestBasicConfig>).getProcessedByVersion();
      default:
        return connector;
    }
  }

  static getDefaultConfigByVersion(type: ConnectorType, gatewayVersion: string): GatewayVersionedDefaultConfig | GatewayConnector {
    const defaultConfig = getDefaultConfig(type);
    const parsedGatewayVersion = this.parseVersion(gatewayVersion);
    const matchingVersion = Object.keys(defaultConfig)
      .filter(key => /^\d+(\.\d+)*$/.test(key) && this.parseVersion(key) <= parsedGatewayVersion)
      .sort((a, b) => this.parseVersion(b) - this.parseVersion(a))[0];
    return defaultConfig[matchingVersion ?? GatewayVersion.Legacy] ?? defaultConfig;
  }

  static parseVersion(version: string | number): number {
    if (isNumber(version)) return version as number;

    if (isString(version)) {
      const [major, minor = '0', patch = '0'] = (version as string).split('.');
      return parseFloat(`${major}.${minor}${patch.slice(0, 1)}`);
    }

    return 0;
  }

  static compareVersions(left: string, right: string): number | null {
    const leftParts = this.splitVersion(left);
    const rightParts = this.splitVersion(right);
    if (!leftParts || !rightParts) {
      return null;
    }
    for (let i = 0; i < Math.max(leftParts.length, rightParts.length); i++) {
      const diff = (leftParts[i] ?? 0) - (rightParts[i] ?? 0);
      if (diff !== 0) {
        return diff;
      }
    }
    return 0;
  }

  static isVersionBefore(gatewayVersion: string, version: GatewayVersion): boolean {
    const comparison = this.compareVersions(gatewayVersion, version);
    return comparison === null || comparison < 0;
  }

  static isVersionAtLeast(gatewayVersion: string, version: GatewayVersion): boolean {
    return !this.isVersionBefore(gatewayVersion, version);
  }

  static isBefore386(gatewayVersion: string): boolean {
    return this.isVersionBefore(gatewayVersion, GatewayVersion.v3_8_6);
  }

  static isAtLeast387(gatewayVersion: string): boolean {
    return this.isVersionAtLeast(gatewayVersion, GatewayVersion.v3_8_7);
  }

  private static splitVersion(version: string): number[] | null {
    const numericPrefix = isString(version) ? version.trim().match(/^\d+(\.\d+)*/) : null;
    return numericPrefix ? numericPrefix[0].split('.').map(part => parseInt(part, 10)) : null;
  }

  static cleanUpConfigBaseInfo(config: ConnectorBaseConfig): ConnectorBaseConfig {
    const { name, id, enableRemoteLogging, logLevel, reportStrategy, configVersion, ...restConfig } = config as ConnectorBaseInfo;
    return restConfig as ConnectorBaseConfig;
  }
}
