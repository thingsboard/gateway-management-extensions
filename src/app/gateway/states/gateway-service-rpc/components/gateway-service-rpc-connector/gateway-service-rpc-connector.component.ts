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

import { Component, EventEmitter, forwardRef, Input, OnDestroy, OnInit, Output } from '@angular/core';
import {
  ControlValueAccessor,
  FormArray,
  FormBuilder,
  FormControl,
  FormGroup,
  NG_VALUE_ACCESSOR,
  Validators
} from '@angular/forms';
import {
  BACnetObjectTypes,
  BACnetObjectTypesTranslates,
  BACnetRequestTypes,
  BACnetRequestTypesTranslates,
  BLEMethods,
  BLEMethodsTranslates,
  CANByteOrders,
  RPCCommand,
  RPCTemplateConfig,
  SNMPMethods,
  SNMPMethodsTranslations,
  SNMPMappingValueTypes,
  SNMPMultisetMapping,
} from '../../models/public-api';
import {
  ConnectorType,
  GatewayConnectorDefaultTypesTranslatesMap,
  noLeadTrailSpacesRegex,
  jsonRequired,
  HTTPMethods,
} from '../../../../shared/public-api';
import { MatDialog } from '@angular/material/dialog';
import {
  JsonObjectEditDialogComponent,
  JsonObjectEditDialogData
} from '@shared/components/dialog/json-object-edit-dialog.component';
import { deepClone } from '@core/public-api';
import { Subject } from "rxjs";
import { takeUntil } from 'rxjs/operators';

import { SharedModule } from '@shared/public-api';

@Component({
  selector: 'tb-gateway-service-rpc-connector',
  templateUrl: './gateway-service-rpc-connector.component.html',
  styleUrls: ['./gateway-service-rpc-connector.component.scss'],
  providers: [
    {
      provide: NG_VALUE_ACCESSOR,
      useExisting: forwardRef(() => GatewayServiceRPCConnectorComponent),
      multi: true
    }
  ],
  standalone: true,
  imports: [
    SharedModule,
  ]
})
export class GatewayServiceRPCConnectorComponent implements OnInit, OnDestroy, ControlValueAccessor {

  @Input()
  connectorType: ConnectorType;

  @Output()
  sendCommand: EventEmitter<RPCCommand> = new EventEmitter();

  @Output()
  saveTemplate: EventEmitter<RPCTemplateConfig> = new EventEmitter();

  commandForm: FormGroup;
  ConnectorType = ConnectorType;
  bACnetRequestTypes = Object.values(BACnetRequestTypes) as BACnetRequestTypes[];
  bACnetObjectTypes = Object.values(BACnetObjectTypes) as BACnetObjectTypes[];
  bLEMethods = Object.values(BLEMethods) as BLEMethods[];
  cANByteOrders = Object.values(CANByteOrders) as CANByteOrders[];
  sNMPMethods = Object.values(SNMPMethods) as SNMPMethods[];
  sNMPMappingValueTypes = Object.values(SNMPMappingValueTypes) as SNMPMappingValueTypes[];
  SNMPMethods = SNMPMethods;
  hTTPMethods = Object.values(HTTPMethods) as HTTPMethods[];

  bACnetRequestTypesTranslates = BACnetRequestTypesTranslates;
  bACnetObjectTypesTranslates = BACnetObjectTypesTranslates;
  bLEMethodsTranslates = BLEMethodsTranslates;
  SNMPMethodsTranslations = SNMPMethodsTranslations;
  gatewayConnectorDefaultTypesTranslates = GatewayConnectorDefaultTypesTranslatesMap;

  urlPattern = /^[-a-zA-Zd_$:{}?~+=\/.0-9-]*$/;
  numbersOnlyPattern = /^[0-9]*$/;
  hexOnlyPattern = /^[0-9A-Fa-f ]+$/;

  private propagateChange = (v: any) => {
  }
  private destroy$ = new Subject<void>();

  constructor(private fb: FormBuilder,
              private dialog: MatDialog,) {
  }

  ngOnInit() {
    this.commandForm = this.connectorParamsFormGroupByType(this.connectorType);
    if (this.connectorType === ConnectorType.SNMP) {
      this.observeSNMPMethodChanges();
    }
    this.observeFormChanges();
  }

  ngOnDestroy(): void {
    this.destroy$.next();
    this.destroy$.complete();
  }

  connectorParamsFormGroupByType(type: ConnectorType): FormGroup {
    let formGroup: FormGroup;

    switch (type) {
      case ConnectorType.BACNET:
        formGroup = this.fb.group({
          method: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          requestType: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          requestTimeout: [null, [Validators.required, Validators.min(1), Validators.pattern(this.numbersOnlyPattern)]],
          objectType: [null, []],
          identifier: [null, [Validators.required, Validators.min(1), Validators.pattern(this.numbersOnlyPattern)]],
          propertyId: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]]
        })
        break;
      case ConnectorType.BLE:
        formGroup = this.fb.group({
          methodRPC: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          characteristicUUID: ["00002A00-0000-1000-8000-00805F9B34FB", [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          methodProcessing: [null, [Validators.required]]
        })
        break;
      case ConnectorType.CAN:
        formGroup = this.fb.group({
          method: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          nodeID: [null, [Validators.required, Validators.min(0), Validators.pattern(this.numbersOnlyPattern)]],
          isExtendedID: [false, []],
          isFD: [false, []],
          bitrateSwitch: [false, []],
          dataLength: [null, [Validators.min(1), Validators.pattern(this.numbersOnlyPattern)]],
          dataByteorder: [null, []],
          dataBefore: [null, [Validators.pattern(noLeadTrailSpacesRegex), Validators.pattern(this.hexOnlyPattern)]],
          dataAfter: [null, [Validators.pattern(noLeadTrailSpacesRegex), Validators.pattern(this.hexOnlyPattern)]],
          dataInHEX: [null, [Validators.pattern(noLeadTrailSpacesRegex), Validators.pattern(this.hexOnlyPattern)]],
          dataExpression: [null, [Validators.pattern(noLeadTrailSpacesRegex)]]
        })
        break;
      case ConnectorType.FTP:
        formGroup = this.fb.group({
          methodFilter: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          valueExpression: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]]
        })
        break;
      case ConnectorType.OCPP:
        formGroup = this.fb.group({
          methodRPC: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          valueExpression: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]]
        })
        break;
      case ConnectorType.XMPP:
        formGroup = this.fb.group({
          methodRPC: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          valueExpression: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]]
        })
        break;
      case ConnectorType.SNMP:
        formGroup = this.fb.group({
          requestFilter: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          method: [null, [Validators.required]],
          oid: this.fb.array([], [Validators.required]),
          mappings: this.fb.array([], [Validators.required])
        })
        break;
      case ConnectorType.REST:
        formGroup = this.fb.group({
          methodFilter: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          httpMethod: [null, [Validators.required]],
          requestUrlExpression: [null, [Validators.required, Validators.pattern(this.urlPattern)]],
          responseTimeout: [null, [Validators.required, Validators.min(10), Validators.pattern(this.numbersOnlyPattern)]],
          timeout: [null, [Validators.required, Validators.min(10), Validators.pattern(this.numbersOnlyPattern)]],
          tries: [null, [Validators.required, Validators.min(1), Validators.pattern(this.numbersOnlyPattern)]],
          valueExpression: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          httpHeaders: this.fb.array([]),
          security: [{}, [Validators.required]]
        })
        break;
      case ConnectorType.REQUEST:
        formGroup = this.fb.group({
          httpMethod: [null, [Validators.required]],
          requestUrlExpression: [null, [Validators.required, Validators.pattern(this.urlPattern)]],
          responseTimeout: [null, [Validators.required, Validators.min(10), Validators.pattern(this.numbersOnlyPattern)]],
          timeout: [null, [Validators.required, Validators.min(10), Validators.pattern(this.numbersOnlyPattern)]],
          tries: [null, [Validators.required, Validators.min(1), Validators.pattern(this.numbersOnlyPattern)]],
          requestValueExpression: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          responseValueExpression: [null, [Validators.pattern(noLeadTrailSpacesRegex)]],
          httpHeaders: this.fb.array([]),
        });
        formGroup.get('httpMethod').valueChanges.pipe(takeUntil(this.destroy$)).subscribe((method: HTTPMethods) => {
          const requestValueExpression = formGroup.get('requestValueExpression');
          if (method === HTTPMethods.GET || method === HTTPMethods.HEAD) {
            requestValueExpression.disable({emitEvent: false});
          } else {
            requestValueExpression.enable({emitEvent: false});
          }
        });
        break;
      default:
        formGroup = this.fb.group({
          command: [null, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
          params: [{}, [jsonRequired]],
        })
    }
    return formGroup;
  }

  addSNMPoid(value: string = null) {
    const oidsFA = this.commandForm.get('oid') as FormArray;
    if (oidsFA) {
      oidsFA.push(this.fb.control(value, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]), {emitEvent: false});
    }
  }

  removeSNMPoid(index: number) {
    const oidsFA = this.commandForm.get('oid') as FormArray;
    oidsFA.removeAt(index);
  }

  addSNMPMapping(value: SNMPMultisetMapping = {oid: null, type: SNMPMappingValueTypes.OCTETSTRING, value: null}) {
    const mappingsFA = this.commandForm.get('mappings') as FormArray;
    if (mappingsFA) {
      mappingsFA.push(this.fb.group({
        oid: [value.oid, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
        type: [value.type ?? SNMPMappingValueTypes.OCTETSTRING, [Validators.required]],
        value: [value.value, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]]
      }), {emitEvent: false});
    }
  }

  removeSNMPMapping(index: number) {
    const mappingsFA = this.commandForm.get('mappings') as FormArray;
    mappingsFA.removeAt(index);
  }

  addHTTPHeader(value: { headerName: string, value: string } = {headerName: null, value: null}) {
    const headerFA = this.commandForm.get('httpHeaders') as FormArray;
    const formGroup = this.fb.group({
      headerName: [value.headerName, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
      value: [value.value, [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]]
    })
    if (headerFA) {
      headerFA.push(formGroup, {emitEvent: false});
    }
  }

  removeHTTPHeader(index: number) {
    const oidsFA = this.commandForm.get('httpHeaders') as FormArray;
    oidsFA.removeAt(index);
  }

  getFormArrayControls(path: string) {
    return (this.commandForm.get(path) as FormArray).controls as FormControl[];
  }

  openEditJSONDialog($event: Event) {
    if ($event) {
      $event.stopPropagation();
    }
    this.dialog.open<JsonObjectEditDialogComponent, JsonObjectEditDialogData, object>(JsonObjectEditDialogComponent, {
      disableClose: true,
      panelClass: ['tb-dialog', 'tb-fullscreen-dialog'],
      data: {
        jsonValue: this.commandForm.get('params').value,
        required: true
      }
    }).afterClosed().subscribe(
      (res) => {
        if (res) {
          this.commandForm.get('params').setValue(res);
        }
      }
    );
  }

  save() {
    this.saveTemplate.emit();
  }

  registerOnChange(fn: any): void {
    this.propagateChange = fn;
  }

  registerOnTouched(fn: any): void {
  }

  clearFromArrayByName(name: string) {
    const formArray = this.commandForm.get(name) as FormArray;
    while (formArray.length !== 0) {
      formArray.removeAt(0)
    }
  }

  writeValue(value: RPCTemplateConfig): void {
    if (typeof value == "object") {
      value = deepClone(value);
      switch (this.connectorType) {
        case ConnectorType.SNMP: {
          this.clearFromArrayByName("oid");
          this.clearFromArrayByName("mappings");
          value.oid?.forEach(value => {
            this.addSNMPoid(value)
          })
          const mappings = value.mappings ?? (value.method === SNMPMethods.MULTISET
            ? value.oid?.map(oid => ({oid, type: SNMPMappingValueTypes.OCTETSTRING, value: null}))
            : null);
          mappings?.forEach(mapping => {
            this.addSNMPMapping(mapping)
          })
          delete value.oid;
          delete value.mappings;
          break;
        }
        case ConnectorType.REQUEST:
          this.clearFromArrayByName("httpHeaders");
          value.httpHeaders && Object.entries(value.httpHeaders).forEach(httpHeader => {
            this.addHTTPHeader({headerName: httpHeader[0], value: httpHeader[1] as string})
          })
          delete value.httpHeaders;
          break;
        case ConnectorType.REST:
          this.clearFromArrayByName("httpHeaders");
          value.httpHeaders && Object.entries(value.httpHeaders).forEach(httpHeader => {
            this.addHTTPHeader({headerName: httpHeader[0], value: httpHeader[1] as string})
          })
          delete value.httpHeaders;
          break;
      }
      this.commandForm.patchValue(value, {onlySelf: false});
    }
  }

  private observeSNMPMethodChanges(): void {
    this.toggleSNMPMethodFields(this.commandForm.get('method').value);
    this.commandForm.get('method').valueChanges.pipe(takeUntil(this.destroy$)).subscribe(method => {
      this.toggleSNMPMethodFields(method);
    });
  }

  private toggleSNMPMethodFields(method: SNMPMethods): void {
    const isMultiset = method === SNMPMethods.MULTISET;
    const oidControl = this.commandForm.get('oid');
    const mappingsControl = this.commandForm.get('mappings');
    if (isMultiset) {
      oidControl.disable({emitEvent: false});
      mappingsControl.enable({emitEvent: false});
    } else {
      mappingsControl.disable({emitEvent: false});
      oidControl.enable({emitEvent: false});
    }
  }

  private observeFormChanges(): void {
    this.commandForm.valueChanges.pipe(takeUntil(this.destroy$)).subscribe(value => {
      if (this.connectorType === ConnectorType.REST || this.connectorType === ConnectorType.REQUEST) {
        value.httpHeaders = value.httpHeaders.reduce((acc, data) => {
          acc[data.headerName] = data.value;
          return acc;
        }, {});
      }
      if (this.commandForm.valid) {
        this.propagateChange({...this.commandForm.value, ...value});
      }
    });
  }
}
