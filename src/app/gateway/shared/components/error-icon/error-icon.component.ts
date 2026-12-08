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
import { Component, Input } from '@angular/core';
import { SharedModule } from '@shared/public-api';

@Component({
  selector: 'tb-error-icon',
  template: `
    <mat-icon
      matTooltipPosition="above"
      [matTooltipClass]="type === 'warning' ? 'gw-warning-tooltip' : 'tb-error-tooltip'"
      [matTooltip]="tooltipText"
      [class.tb-error]="type === 'error'"
      [class.gw-warning]="type === 'warning'"
    >
      warning
    </mat-icon>
  `,
  standalone: true,
  imports: [
    SharedModule,
  ],
  styles: [`
    :host {
      display: flex;
      width: 40px;
      height: 40px;
      padding: 10px;
    }
    mat-icon {
      font-size: 20px;
    }
    .mat-icon.gw-warning {
      color: var(--gw-warning-color);
      pointer-events: auto;
    }
  `]
})
export class ErrorTooltipIconComponent {
  @Input() tooltipText: string = '';
  @Input() type: 'error' | 'warning' = 'error';
}
