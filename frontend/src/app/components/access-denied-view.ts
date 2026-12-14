import { CommonModule } from '@angular/common';
import { Component } from '@angular/core';
import { RouterLink } from '@angular/router';

@Component({
  selector: 'app-access-denied-view',
  standalone: true,
  imports: [CommonModule, RouterLink],
  templateUrl: './access-denied-view.html',
})
export class AccessDeniedView {}
