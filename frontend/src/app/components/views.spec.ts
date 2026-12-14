import { TestBed } from '@angular/core/testing';
import { ActivatedRoute, convertToParamMap, provideRouter } from '@angular/router';
import { BehaviorSubject } from 'rxjs';
import { ApiService } from '../core/api.service';
import { AuthService } from '../core/auth.service';
import { SessionState, Solicitud } from '../core/models';
import { AprobadorView } from './aprobador-view';
import { DashboardView } from './dashboard-view';
import { LoginView } from './login-view';
import { SolicitanteView } from './solicitante-view';
import { SolicitudDetailView } from './solicitud-detail-view';
import { SolicitudForm } from './solicitud-form';

describe('Frontend Views & Functional Flows', () => {
  const sampleSolicitud: Solicitud = {
    id: 10,
    tipo: 'Vacaciones',
    fechaInicio: '2026-12-20',
    fechaFin: '2026-12-25',
    motivo: 'Descanso anual',
    estado: 'PENDIENTE',
    creadoPorEmail: 'solicitante@duoc.cl',
  };

  it('LoginView should display auth errors and invoke AuthService.login()', async () => {
    const authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'consumeAuthError',
      'login',
    ]);
    authMock.consumeAuthError.and.returnValue('Sesión expirada');
    authMock.login.and.returnValue(Promise.resolve());

    await TestBed.configureTestingModule({
      imports: [LoginView],
      providers: [{ provide: AuthService, useValue: authMock }],
    }).compileComponents();

    const fixture = TestBed.createComponent(LoginView);
    fixture.detectChanges();

    const el = fixture.nativeElement as HTMLElement;
    expect(el.textContent).toContain('Sesión expirada');

    el.querySelector('button')?.click();
    expect(authMock.login).toHaveBeenCalled();
  });

  it('DashboardView should show role cards and token claims', async () => {
    const session$ = new BehaviorSubject<SessionState>({
      authenticated: true,
      groups: ['solicitantes'],
      scopes: ['solicitudes/read', 'solicitudes/write'],
      claims: {
        email: 'katya@duoc.cl',
        'cognito:groups': ['solicitantes'],
        scope: 'openid solicitudes/read solicitudes/write',
      },
    });

    const authMock = jasmine.createSpyObj<AuthService>(
      'AuthService',
      ['canAccessSolicitante', 'canAccessAprobador'],
      { session$: session$.asObservable() },
    );
    authMock.canAccessSolicitante.and.returnValue(true);
    authMock.canAccessAprobador.and.returnValue(false);

    await TestBed.configureTestingModule({
      imports: [DashboardView],
      providers: [provideRouter([]), { provide: AuthService, useValue: authMock }],
    }).compileComponents();

    const fixture = TestBed.createComponent(DashboardView);
    fixture.detectChanges();

    const el = fixture.nativeElement as HTMLElement;
    expect(el.textContent).toContain('katya@duoc.cl');
    expect(el.textContent).toContain('Mis solicitudes');
    expect(el.textContent).not.toContain('Bandeja de aprobación');
    expect(el.textContent).toContain('Información de seguridad');
  });

  it('SolicitudForm should validate mandatory fields and date order', async () => {
    await TestBed.configureTestingModule({
      imports: [SolicitudForm],
    }).compileComponents();

    const fixture = TestBed.createComponent(SolicitudForm);
    const component = fixture.componentInstance;
    const emitted: unknown[] = [];
    component.submitted.subscribe((v) => emitted.push(v));

    component.submit();
    expect(component.error).toBe('Completa todos los campos obligatorios.');
    expect(emitted.length).toBe(0);

    component.model = {
      tipo: 'Permiso',
      fechaInicio: '2026-12-25',
      fechaFin: '2026-12-20',
      motivo: 'Trámite',
    };
    component.submit();
    expect(component.error).toBe(
      'La fecha fin no puede ser anterior a la fecha inicio.',
    );
    expect(emitted.length).toBe(0);

    component.model.fechaFin = '2026-12-26';
    component.submit();
    expect(component.error).toBe('');
    expect(emitted.length).toBe(1);
  });

  it('SolicitanteView should create requests and enforce write scope programmatically', async () => {
    const apiMock = jasmine.createSpyObj<ApiService>('ApiService', [
      'listMyRequests',
      'createRequest',
      'updateRequest',
      'deleteRequest',
    ]);
    apiMock.listMyRequests.and.returnValue(Promise.resolve([sampleSolicitud]));
    apiMock.createRequest.and.returnValue(Promise.resolve(sampleSolicitud));

    const authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'getScopes',
    ]);
    authMock.getScopes.and.returnValue(['solicitudes/read']);

    await TestBed.configureTestingModule({
      imports: [SolicitanteView],
      providers: [
        provideRouter([]),
        { provide: ApiService, useValue: apiMock },
        { provide: AuthService, useValue: authMock },
      ],
    }).compileComponents();

    const fixture = TestBed.createComponent(SolicitanteView);
    const component = fixture.componentInstance;
    fixture.detectChanges();
    await fixture.whenStable();

    // Without write scope, programmatic save must be blocked
    await component.guardar({
      tipo: 'Vacaciones',
      fechaInicio: '2026-12-20',
      fechaFin: '2026-12-21',
      motivo: 'Test',
    });
    expect(apiMock.createRequest).not.toHaveBeenCalled();
    expect(component.error).toContain('No tienes permisos');

    // With write scope, creation succeeds and increments resetFormCounter
    component.scopes = ['solicitudes/read', 'solicitudes/write'];
    await component.guardar({
      tipo: 'Vacaciones',
      fechaInicio: '2026-12-20',
      fechaFin: '2026-12-21',
      motivo: 'Test',
    });
    expect(apiMock.createRequest).toHaveBeenCalled();
    expect(component.resetFormCounter).toBe(1);
    expect(component.mensaje).toBe('Solicitud creada correctamente.');
  });

  it('AprobadorView should require comment and enforce approve scope programmatically', async () => {
    const apiMock = jasmine.createSpyObj<ApiService>('ApiService', [
      'listPendingRequests',
      'decideRequest',
    ]);
    apiMock.listPendingRequests.and.returnValue(
      Promise.resolve([sampleSolicitud]),
    );
    apiMock.decideRequest.and.returnValue(
      Promise.resolve({ ...sampleSolicitud, estado: 'APROBADA' }),
    );

    const authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'getScopes',
    ]);
    authMock.getScopes.and.returnValue(['solicitudes/read']);

    await TestBed.configureTestingModule({
      imports: [AprobadorView],
      providers: [
        provideRouter([]),
        { provide: ApiService, useValue: apiMock },
        { provide: AuthService, useValue: authMock },
      ],
    }).compileComponents();

    const fixture = TestBed.createComponent(AprobadorView);
    const component = fixture.componentInstance;
    fixture.detectChanges();
    await fixture.whenStable();

    await component.decidir(10, 'APROBADA');
    expect(apiMock.decideRequest).not.toHaveBeenCalled();
    expect(component.error).toContain('No tienes permisos');

    component.scopes = ['solicitudes/read', 'solicitudes/approve'];
    component.comentarios[10] = '   ';
    await component.decidir(10, 'APROBADA');
    expect(apiMock.decideRequest).not.toHaveBeenCalled();
    expect(component.error).toContain('comentario es obligatorio');

    component.comentarios[10] = 'Aprobado por cumplimiento';
    await component.decidir(10, 'APROBADA');
    expect(apiMock.decideRequest).toHaveBeenCalledWith(
      10,
      'APROBADA',
      'Aprobado por cumplimiento',
    );
    expect(component.mensaje).toContain('aprobada correctamente');
  });

  it('SolicitudDetailView should load detail and handle 404/403 errors', async () => {
    const apiMock = jasmine.createSpyObj<ApiService>('ApiService', [
      'getRequest',
    ]);
    apiMock.getRequest.and.returnValue(Promise.resolve(sampleSolicitud));

    const authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'canReadSolicitudes',
      'canAccessSolicitante',
      'canAccessAprobador',
    ]);
    authMock.canReadSolicitudes.and.returnValue(true);
    authMock.canAccessSolicitante.and.returnValue(true);
    authMock.canAccessAprobador.and.returnValue(false);

    await TestBed.configureTestingModule({
      imports: [SolicitudDetailView],
      providers: [
        provideRouter([]),
        {
          provide: ActivatedRoute,
          useValue: { snapshot: { paramMap: convertToParamMap({ id: '10' }) } },
        },
        { provide: ApiService, useValue: apiMock },
        { provide: AuthService, useValue: authMock },
      ],
    }).compileComponents();

    const fixture = TestBed.createComponent(SolicitudDetailView);
    fixture.detectChanges();
    await fixture.whenStable();
    fixture.detectChanges();

    const el = fixture.nativeElement as HTMLElement;
    expect(apiMock.getRequest).toHaveBeenCalledWith(10);
    expect(el.textContent).toContain('Solicitud #10');
    expect(el.textContent).toContain('Descanso anual');

    apiMock.getRequest.and.returnValue(
      Promise.reject(new Error('La solicitud no fue encontrada.')),
    );
    await fixture.componentInstance.cargar(999);
    fixture.detectChanges();
    expect(el.textContent).toContain('La solicitud no fue encontrada.');
  });
});
