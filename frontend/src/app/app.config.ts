import { provideHttpClient, withInterceptors } from '@angular/common/http';
import {
  ApplicationConfig,
  inject,
  provideAppInitializer,
  provideBrowserGlobalErrorListeners,
  provideZoneChangeDetection,
} from '@angular/core';
import { provideRouter } from '@angular/router';
import { routes } from './app.routes';
import { authInterceptor } from './core/auth.interceptor';
import { AuthService } from './core/auth.service';
import { RuntimeConfigService } from './core/runtime-config.service';

export function initializeApp(): Promise<void> {
  const runtimeConfig = inject(RuntimeConfigService);
  const auth = inject(AuthService);

  return runtimeConfig
    .load()
    .then(() => auth.processReturn())
    .then(() => undefined)
    .catch((error: unknown) => {
      const message =
        error instanceof Error
          ? error.message
          : 'No fue posible iniciar la aplicación.';
      auth.setAuthError(message);
    });
}

export const appConfig: ApplicationConfig = {
  providers: [
    provideBrowserGlobalErrorListeners(),
    provideZoneChangeDetection({ eventCoalescing: true }),
    provideRouter(routes),
    provideHttpClient(withInterceptors([authInterceptor])),
    provideAppInitializer(initializeApp),
  ],
};
