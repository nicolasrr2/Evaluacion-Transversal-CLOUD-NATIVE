import { TestBed } from '@angular/core/testing';
import { provideRouter } from '@angular/router';
import { BehaviorSubject } from 'rxjs';
import { App } from './app';
import { AuthService } from './core/auth.service';
import { SessionState } from './core/models';

describe('App', () => {
  let sessionSubject: BehaviorSubject<SessionState>;
  let authMock: jasmine.SpyObj<AuthService>;

  beforeEach(async () => {
    sessionSubject = new BehaviorSubject<SessionState>({
      authenticated: false,
      groups: [],
      scopes: [],
      claims: null,
    });

    authMock = jasmine.createSpyObj<AuthService>(
      'AuthService',
      ['canAccessSolicitante', 'canAccessAprobador', 'logout'],
      { session$: sessionSubject.asObservable() },
    );

    authMock.canAccessSolicitante.and.returnValue(false);
    authMock.canAccessAprobador.and.returnValue(false);

    await TestBed.configureTestingModule({
      imports: [App],
      providers: [
        provideRouter([]),
        { provide: AuthService, useValue: authMock },
      ],
    }).compileComponents();
  });

  it('should create the Pedidos360 app', () => {
    const fixture = TestBed.createComponent(App);
    expect(fixture.componentInstance).toBeTruthy();
  });

  it('should render Pedidos360 title and hide nav when unauthenticated', () => {
    const fixture = TestBed.createComponent(App);
    fixture.detectChanges();

    const compiled = fixture.nativeElement as HTMLElement;
    expect(compiled.querySelector('h1')?.textContent).toContain('Pedidos360');
    expect(compiled.querySelector('nav.top-nav')).toBeNull();
    expect(compiled.textContent).not.toContain('Cerrar sesión');
  });

  it('should render role-appropriate navigation links and logout when authenticated', () => {
    authMock.canAccessSolicitante.and.returnValue(true);
    authMock.canAccessAprobador.and.returnValue(false);

    const fixture = TestBed.createComponent(App);
    fixture.detectChanges();

    sessionSubject.next({
      authenticated: true,
      groups: ['solicitantes'],
      scopes: ['solicitudes/read', 'solicitudes/write'],
      claims: { sub: 'u1' },
    });
    fixture.detectChanges();

    const compiled = fixture.nativeElement as HTMLElement;
    expect(compiled.querySelector('nav.top-nav')?.textContent).toContain(
      'Dashboard',
    );
    expect(compiled.querySelector('nav.top-nav')?.textContent).toContain(
      'Mis solicitudes',
    );
    expect(compiled.querySelector('nav.top-nav')?.textContent).not.toContain(
      'Aprobador',
    );

    const logoutBtn = compiled.querySelector(
      'header button',
    ) as HTMLButtonElement;
    logoutBtn.click();
    expect(authMock.logout).toHaveBeenCalled();
  });
});
