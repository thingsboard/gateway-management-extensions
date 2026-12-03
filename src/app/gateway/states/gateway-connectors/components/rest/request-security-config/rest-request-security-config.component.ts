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

import { ChangeDetectionStrategy, ChangeDetectorRef, Component, DestroyRef, forwardRef, input } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import {
  AbstractControl,
  ControlValueAccessor,
  FormBuilder,
  FormGroup,
  NG_VALIDATORS,
  NG_VALUE_ACCESSOR,
  ValidationErrors,
  Validator,
  ValidatorFn,
  Validators,
} from '@angular/forms';
import { SharedModule } from '@shared/public-api';
import { isDefinedAndNotNull } from '@core/public-api';

import {
  ErrorTooltipIconComponent,
  noLeadTrailSpacesRegex,
  numberInputPattern,
  TruncateWithTooltipDirective,
} from '../../../../../shared/public-api';
import {
  RestOAuth2ClientAuthentication,
  RestOAuth2ClientAuthenticationTranslationsMap,
  RestOAuth2SecurityDefaults,
  RestRequestSecurity,
  RestRequestSecurityType,
  RestRequestSecurityTypeFieldsMap,
  RestRequestSecurityTypeTranslationsMap,
} from '../../../models/public-api';

const positiveNumberValidator: ValidatorFn = (control: AbstractControl): ValidationErrors | null => {
  const value = control.value;
  if (!isDefinedAndNotNull(value) || value === '') {
    return null;
  }
  return Number(value) > 0 ? null : { min: true };
};

const tokenRefreshRatioValidator: ValidatorFn = (control: AbstractControl): ValidationErrors | null => {
  const value = control.value;
  if (!isDefinedAndNotNull(value) || value === '') {
    return null;
  }
  const ratio = Number(value);
  return ratio > 0 && ratio <= 1 ? null : { range: true };
};

@Component({
  selector: 'tb-rest-request-security-config',
  templateUrl: './rest-request-security-config.component.html',
  changeDetection: ChangeDetectionStrategy.OnPush,
  providers: [
    {
      provide: NG_VALUE_ACCESSOR,
      useExisting: forwardRef(() => RestRequestSecurityConfigComponent),
      multi: true
    },
    {
      provide: NG_VALIDATORS,
      useExisting: forwardRef(() => RestRequestSecurityConfigComponent),
      multi: true
    }
  ],
  standalone: true,
  imports: [
    SharedModule,
    TruncateWithTooltipDirective,
    ErrorTooltipIconComponent,
  ],
  styles: [`
    :host {
      display: block;
      width: 100%;
    }
  `]
})
export class RestRequestSecurityConfigComponent implements ControlValueAccessor, Validator {

  securityTypes = input<RestRequestSecurityType[]>(Object.values(RestRequestSecurityType) as RestRequestSecurityType[]);

  readonly SecurityType = RestRequestSecurityType;
  readonly SecurityTypeTranslationsMap = RestRequestSecurityTypeTranslationsMap;
  readonly clientAuthenticationTypes = Object.values(RestOAuth2ClientAuthentication) as RestOAuth2ClientAuthentication[];
  tokenSettingsExpanded = false;
  readonly ClientAuthenticationTranslationsMap = RestOAuth2ClientAuthenticationTranslationsMap;

  securityFormGroup: FormGroup = this.fb.group({
    type: [RestRequestSecurityType.ANONYMOUS],
    username: ['', [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
    password: ['', [Validators.pattern(noLeadTrailSpacesRegex)]],
    tokenUrl: ['', [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
    clientId: ['', [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
    clientSecret: ['', [Validators.required]],
    scope: ['', [Validators.pattern(noLeadTrailSpacesRegex)]],
    clientAuthentication: [RestOAuth2SecurityDefaults.clientAuthentication],
    tokenPrefix: [RestOAuth2SecurityDefaults.tokenPrefix, [Validators.pattern(noLeadTrailSpacesRegex)]],
    tokenRefreshRatio: [RestOAuth2SecurityDefaults.tokenRefreshRatio, [tokenRefreshRatioValidator]],
    tokenRequestTimeout: [
      RestOAuth2SecurityDefaults.tokenRequestTimeout, [positiveNumberValidator, Validators.pattern(numberInputPattern)]
    ],
    tokenRetryDelay: [RestOAuth2SecurityDefaults.tokenRetryDelay, [positiveNumberValidator, Validators.pattern(numberInputPattern)]],
    defaultExpiresIn: [null, [positiveNumberValidator, Validators.pattern(numberInputPattern)]],
    cert: ['', [Validators.required, Validators.pattern(noLeadTrailSpacesRegex)]],
    key: ['', [Validators.pattern(noLeadTrailSpacesRegex)]],
  });

  private onChange: (value: RestRequestSecurity) => void;
  private onTouched: () => void;

  constructor(private fb: FormBuilder,
              private cdr: ChangeDetectorRef,
              private destroyRef: DestroyRef) {
    this.toggleFieldsByType(RestRequestSecurityType.ANONYMOUS);

    this.securityFormGroup.get('type').valueChanges
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe((type: RestRequestSecurityType) => this.toggleFieldsByType(type));

    this.securityFormGroup.valueChanges
      .pipe(takeUntilDestroyed(this.destroyRef))
      .subscribe(() => {
        this.onChange?.(this.getSecurityValue());
        this.onTouched?.();
      });
  }

  get type(): RestRequestSecurityType {
    return this.securityFormGroup.get('type').value;
  }

  registerOnChange(fn: (value: RestRequestSecurity) => void): void {
    this.onChange = fn;
  }

  registerOnTouched(fn: () => void): void {
    this.onTouched = fn;
  }

  writeValue(security: RestRequestSecurity): void {
    const type = security?.type ?? RestRequestSecurityType.ANONYMOUS;
    this.securityFormGroup.reset({
      ...RestOAuth2SecurityDefaults,
      ...(security ?? {}),
      type,
    }, { emitEvent: false });
    this.toggleFieldsByType(type);
    this.revealInvalidTokenSettings();
    this.cdr.markForCheck();
  }

  validate(): ValidationErrors | null {
    return this.securityFormGroup.valid ? null : { securityForm: { valid: false } };
  }

  private static readonly tokenSettingsFields = [
    'scope', 'clientAuthentication', 'tokenPrefix', 'tokenRefreshRatio', 'tokenRequestTimeout', 'tokenRetryDelay', 'defaultExpiresIn'
  ];

  private revealInvalidTokenSettings(): void {
    const invalidControls = RestRequestSecurityConfigComponent.tokenSettingsFields
      .map(field => this.securityFormGroup.get(field))
      .filter(control => control?.enabled && control.invalid);
    invalidControls.forEach(control => control.markAsTouched());
    this.tokenSettingsExpanded = invalidControls.length > 0;
  }

  private toggleFieldsByType(type: RestRequestSecurityType): void {
    const enabledFields = RestRequestSecurityTypeFieldsMap.get(type) ?? [];
    Object.keys(this.securityFormGroup.controls)
      .filter(field => field !== 'type')
      .forEach(field => {
        const control = this.securityFormGroup.get(field);
        if (enabledFields.includes(field)) {
          control.enable({ emitEvent: false });
        } else {
          control.disable({ emitEvent: false });
        }
      });
  }

  private getSecurityValue(): RestRequestSecurity {
    const { type, ...fields } = this.securityFormGroup.getRawValue();
    const enabledFields = RestRequestSecurityTypeFieldsMap.get(type) ?? [];
    const value = { type } as RestRequestSecurity;
    enabledFields.forEach(field => {
      const fieldValue = fields[field];
      if (isDefinedAndNotNull(fieldValue) && fieldValue !== '') {
        value[field] = fieldValue;
      }
    });
    return value;
  }
}
