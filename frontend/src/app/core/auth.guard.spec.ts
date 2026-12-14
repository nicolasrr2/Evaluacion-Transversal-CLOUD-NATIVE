import { Component } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { provideRouter, Router, UrlTree } from '@angular/router';
import { authGuard, guestGuard, roleGuard } from './auth.guard';
import { AuthService } from './auth.service';

@Component({ template: '', standalone: true })
class DummyComponent {}

describe('Route Guards', () => {
  let authMock: jasmine.SpyObj<AuthService>;
  let router: Router;

  beforeEach(() => {
    authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'isAuthenticated',
      'hasPermission',
    ]);

    TestBed.configureTestingModule({
      providers: [
        provideRouter([
          { path: 'login', component: DummyComponent, canActivate: [guestGuard] },
          {
            path: 'dashboard',
            component: DummyComponent,
            canActivate: [authGuard],
          },
          {
            path: 'solicitante',
            component: DummyComponent,
            canActivate: [authGuard, roleGuard],
            data: { roles: ['solicitantes'], scopes: ['solicitudes/write'] },
          },
          {
            path: 'aprobador',
            component: DummyComponent,
            canActivate: [authGuard, roleGuard],
            data: { roles: ['aprobadores'], scopes: ['solicitudes/approve'] },
          },
          {
            path: 'acceso-denegado',
            component: DummyComponent,
            canActivate: [authGuard],
          },
        ]),
        { provide: AuthService, useValue: authMock },
      ],
    });

    router = TestBed.inject(Router);
  });

  it('authGuard should redirect unauthenticated users to /login', async () => {
    authMock.isAuthenticated.and.returnValue(false);

    const result = TestBed.runInInjectionContext(() =>
      authGuard({} as never, {} as never),
    );
    expect(result instanceof UrlTree).toBeTrue();
    expect(router.serializeUrl(result as UrlTree)).toBe('/login');

    await router.navigateByUrl('/dashboard');
    expect(router.url).toBe('/login');
  });

  it('guestGuard should redirect authenticated users to /dashboard', async () => {
    authMock.isAuthenticated.and.returnValue(true);

    await router.navigateByUrl('/login');
    expect(router.url).toBe('/dashboard');
  });

  it('roleGuard should block unauthorized role and redirect to /acceso-denegado', async () => {
    authMock.isAuthenticated.and.returnValue(true);
    authMock.hasPermission.and.returnValue(false);

    await router.navigateByUrl('/aprobador');
    expect(router.url).toBe('/acceso-denegado');
  });

  it('roleGuard should allow authorized role onto protected route', async () => {
    authMock.isAuthenticated.and.returnValue(true);
    authMock.hasPermission.and.returnValue(true);

    await router.navigateByUrl('/aprobador');
    expect(router.url).toBe('/aprobador');
  });
});
