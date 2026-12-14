import { CommonModule } from '@angular/common';
import { Component, OnDestroy, OnInit } from '@angular/core';
import { RouterLink, RouterLinkActive, RouterOutlet } from '@angular/router';
import { Subscription } from 'rxjs';
import { AuthService } from './core/auth.service';

@Component({
  selector: 'app-root',
  standalone: true,
  imports: [CommonModule, RouterOutlet, RouterLink, RouterLinkActive],
  templateUrl: './app.html',
  styleUrl: './app.css',
})
export class App implements OnInit, OnDestroy {
  authenticated = false;
  showSolicitante = false;
  showAprobador = false;
  private sub?: Subscription;

  constructor(private readonly auth: AuthService) {}

  ngOnInit(): void {
    this.sub = this.auth.session$.subscribe((session) => {
      this.authenticated = session.authenticated;
      this.showSolicitante =
        session.authenticated && this.auth.canAccessSolicitante();
      this.showAprobador =
        session.authenticated && this.auth.canAccessAprobador();
    });
  }

  ngOnDestroy(): void {
    this.sub?.unsubscribe();
  }

  logout(): void {
    this.auth.logout();
  }
}
