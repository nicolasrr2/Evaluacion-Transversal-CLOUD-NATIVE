import { provideHttpClient, withInterceptors } from '@angular/common/http';
import {
  HttpTestingController,
  provideHttpClientTesting,
} from '@angular/common/http/testing';
import { TestBed } from '@angular/core/testing';
import { provideRouter, Router } from '@angular/router';
import { ApiService } from './api.service';
import { authInterceptor } from './auth.interceptor';
import { AuthService } from './auth.service';
import { RuntimeConfigService } from './runtime-config.service';

describe('ApiService', () => {
  let service: ApiService;
  let httpMock: HttpTestingController;
  let authMock: jasmine.SpyObj<AuthService>;
  let routerMock: jasmine.SpyObj<Router>;

  const configMock = {
    value: {
      COGNITO_DOMAIN: 'https://cognito.example',
      COGNITO_CLIENT_ID: 'client-test',
      REDIRECT_URI: 'https://app.example/',
      API_URL: 'https://api.example',
    },
    missingApiValues: () => [],
    isAuthorizedApiUrl: (url: string) => url.startsWith('https://api.example'),
  } as unknown as RuntimeConfigService;

  beforeEach(() => {
    authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'getAccessToken',
      'isExpired',
      'clearSession',
    ]);
    authMock.getAccessToken.and.returnValue('access-token-test');
    authMock.isExpired.and.returnValue(false);

    routerMock = jasmine.createSpyObj<Router>('Router', ['navigate']);
    routerMock.navigate.and.returnValue(Promise.resolve(true));

    TestBed.configureTestingModule({
      providers: [
        provideRouter([]),
        provideHttpClient(withInterceptors([authInterceptor])),
        provideHttpClientTesting(),
        ApiService,
        { provide: AuthService, useValue: authMock },
        { provide: RuntimeConfigService, useValue: configMock },
        { provide: Router, useValue: routerMock },
      ],
    });

    service = TestBed.inject(ApiService);
    httpMock = TestBed.inject(HttpTestingController);
  });

  afterEach(() => {
    httpMock.verify();
  });

  it('should send the access token as Bearer when listing requests', async () => {
    const promise = service.listMyRequests();

    const req = httpMock.expectOne('https://api.example/solicitudes/mias');
    expect(req.request.method).toBe('GET');
    expect(req.request.headers.get('Authorization')).toBe(
      'Bearer access-token-test',
    );
    req.flush([]);

    const result = await promise;
    expect(result).toEqual([]);
  });

  it('should fetch single request detail by id', async () => {
    const promise = service.getRequest(42);

    const req = httpMock.expectOne('https://api.example/solicitudes/42');
    expect(req.request.method).toBe('GET');
    req.flush({
      id: 42,
      tipo: 'Vacaciones',
      fechaInicio: '2026-12-20',
      fechaFin: '2026-12-24',
      motivo: 'Descanso',
      estado: 'PENDIENTE',
    });

    const result = await promise;
    expect(result.id).toBe(42);
    expect(result.tipo).toBe('Vacaciones');
  });

  it('should propagate HTTP 403 error message without clearing session', async () => {
    const promise = service.listPendingRequests();

    const req = httpMock.expectOne(
      'https://api.example/solicitudes/pendientes',
    );
    req.flush(
      { message: 'Operacion no autorizada' },
      { status: 403, statusText: 'Forbidden' },
    );

    await expectAsync(promise).toBeRejectedWithError(
      'Operacion no autorizada',
    );
    expect(authMock.clearSession).not.toHaveBeenCalled();
  });

  it('should handle HTTP 401 by clearing session and redirecting to /login', async () => {
    const promise = service.listMyRequests();

    const req = httpMock.expectOne('https://api.example/solicitudes/mias');
    req.flush({}, { status: 401, statusText: 'Unauthorized' });

    await expectAsync(promise).toBeRejectedWithError(
      'Tu sesión no es válida o ha expirado.',
    );
    expect(authMock.clearSession).toHaveBeenCalled();
    expect(routerMock.navigate).toHaveBeenCalledWith(['/login']);
  });

  it('should handle HTTP 404 and sanitized HTTP 500 errors', async () => {
    const notFoundPromise = service.getRequest(999);
    const req404 = httpMock.expectOne('https://api.example/solicitudes/999');
    req404.flush({}, { status: 404, statusText: 'Not Found' });
    await expectAsync(notFoundPromise).toBeRejectedWithError(
      'La solicitud no fue encontrada.',
    );

    const serverErrorPromise = service.listMyRequests();
    const req500 = httpMock.expectOne('https://api.example/solicitudes/mias');
    req500.flush('<html>Internal Stack Trace</html>', {
      status: 500,
      statusText: 'Internal Server Error',
    });
    await expectAsync(serverErrorPromise).toBeRejectedWithError(
      'Error interno del servidor (HTTP 500). Intenta nuevamente más tarde.',
    );
  });

  it('should reject invalid decision or empty comment before HTTP call', async () => {
    await expectAsync(
      service.decideRequest(1, 'APROBADA', '   '),
    ).toBeRejectedWithError(
      'El comentario es obligatorio para decidir una solicitud.',
    );
    await expectAsync(service.getRequest(0)).toBeRejectedWithError(
      'El identificador de la solicitud no es válido.',
    );
  });

  it('should reject decision comments longer than 1000 characters', async () => {
    await expectAsync(
      service.decideRequest(1, 'APROBADA', 'x'.repeat(1001)),
    ).toBeRejectedWithError(
      'El comentario no puede superar los 1000 caracteres.',
    );
  });

  it('should reject invalid request input before HTTP call', async () => {
    await expectAsync(
      service.createRequest({
        tipo: '',
        fechaInicio: '2026-12-20',
        fechaFin: '2026-12-21',
        motivo: 'Test',
      }),
    ).toBeRejectedWithError('Completa todos los campos obligatorios.');

    await expectAsync(
      service.updateRequest(1, {
        tipo: 'Permiso',
        fechaInicio: '2026-12-21',
        fechaFin: '2026-12-20',
        motivo: 'Test',
      }),
    ).toBeRejectedWithError(
      'La fecha fin no puede ser anterior a la fecha inicio.',
    );
  });
});
