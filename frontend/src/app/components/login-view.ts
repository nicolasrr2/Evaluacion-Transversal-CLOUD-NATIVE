import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { AuthService } from '../core/auth.service';

@Component({
  selector: 'app-login-view',
  standalone: true,
  imports: [CommonModule],
  templateUrl: './login-view.html',
})
export class LoginView implements OnInit {
  error = '';
  loading = false;

  constructor(private readonly auth: AuthService) {}

  ngOnInit(): void {
    this.error = this.auth.consumeAuthError();
  }

  async login(): Promise<void> {
    this.error = '';
    this.loading = true;

    try {
      await this.auth.login();
    } catch (error) {
      this.error =
        error instanceof Error
          ? error.message
          : 'No fue posible iniciar sesión.';
      this.loading = false;
    }
  }
}
