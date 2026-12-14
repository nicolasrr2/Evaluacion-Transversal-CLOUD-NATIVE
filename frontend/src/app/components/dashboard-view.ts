import { CommonModule } from '@angular/common';
import { Component, OnDestroy, OnInit } from '@angular/core';
import { RouterLink } from '@angular/router';
import { Subscription } from 'rxjs';
import { AuthService } from '../core/auth.service';
import { JwtClaims } from '../core/models';
import { TokenClaims } from './token-claims';

@Component({
  selector: 'app-dashboard-view',
  standalone: true,
  imports: [CommonModule, RouterLink, TokenClaims],
  templateUrl: './dashboard-view.html',
})
export class DashboardView implements OnInit, OnDestroy {
  groups: string[] = [];
  scopes: string[] = [];
  claims: JwtClaims | null = null;
  private sub?: Subscription;

  constructor(private readonly auth: AuthService) {}

  get userDisplay(): string {
    return (
      this.claims?.email
      || this.claims?.username
      || this.claims?.sub
      || 'Usuario autenticado'
    );
  }

  get showSolicitante(): boolean {
    return this.auth.canAccessSolicitante();
  }

  get showAprobador(): boolean {
    return this.auth.canAccessAprobador();
  }

  ngOnInit(): void {
    this.sub = this.auth.session$.subscribe((session) => {
      this.groups = session.groups;
      this.scopes = session.scopes;
      this.claims = session.claims;
    });
  }

  ngOnDestroy(): void {
    this.sub?.unsubscribe();
  }
}
