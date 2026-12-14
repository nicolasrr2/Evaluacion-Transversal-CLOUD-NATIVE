import {
  HttpErrorResponse,
  HttpInterceptorFn,
} from '@angular/common/http';
import { inject } from '@angular/core';
import { Router } from '@angular/router';
import { catchError, throwError } from 'rxjs';
import { AuthService } from './auth.service';
import { RuntimeConfigService } from './runtime-config.service';

export function formatHttpErrorMessage(
  error: HttpErrorResponse,
): string {
  if (error.status === 0) {
    return 'No fue posible comunicarse con la API. Revisa la conexión o CORS.';
  }

  if (error.status >= 500) {
    return `Error interno del servidor (HTTP ${error.status}). Intenta nuevamente más tarde.`;
  }

  const body = error.error;
  let detail = '';

  if (body && typeof body === 'object') {
    const record = body as Record<string, unknown>;
    const rawDetail = record['message'] ?? record['error'];
    if (typeof rawDetail === 'string' && rawDetail.trim()) {
      detail = rawDetail.trim();
    }
  } else if (typeof body === 'string' && body.trim()) {
    detail = body.trim();
  }

  if (detail) {
    return detail;
  }

  const defaults: Record<number, string> = {
    400: 'La solicitud contiene datos inválidos.',
    401: 'Tu sesión no es válida o ha expirado.',
    403: 'No tienes permisos para realizar esta operación.',
    404: 'La solicitud no fue encontrada.',
    409: 'Existe un conflicto al procesar la solicitud.',
  };

  return (
    defaults[error.status]
    ?? `La API respondió con HTTP ${error.status}.`
  );
}

export const authInterceptor: HttpInterceptorFn = (req, next) => {
  const runtimeConfig = inject(RuntimeConfigService);
  const auth = inject(AuthService);
  const router = inject(Router);

  if (!runtimeConfig.isAuthorizedApiUrl(req.url)) {
    return next(req);
  }

  const token = auth.getAccessToken();

  if (!token || auth.isExpired(token)) {
    auth.clearSession(
      'Tu sesión no es válida o ha expirado. Inicia sesión nuevamente.',
    );
    void router.navigate(['/login']);

    return throwError(
      () => new Error('Tu sesión no es válida o ha expirado.'),
    );
  }

  const authorizedRequest = req.clone({
    setHeaders: {
      Authorization: `Bearer ${token}`,
      'Cache-Control': 'no-store',
    },
  });

  return next(authorizedRequest).pipe(
    catchError((error: unknown) => {
      if (error instanceof HttpErrorResponse) {
        const message = formatHttpErrorMessage(error);

        if (error.status === 401) {
          auth.clearSession(message);
          void router.navigate(['/login']);
        }

        return throwError(() => new Error(message));
      }

      return throwError(() => error);
    }),
  );
};
