import { Routes } from '@angular/router';
import { AccessDeniedView } from './components/access-denied-view';
import { AprobadorView } from './components/aprobador-view';
import { DashboardView } from './components/dashboard-view';
import { LoginView } from './components/login-view';
import { SolicitanteView } from './components/solicitante-view';
import { SolicitudDetailView } from './components/solicitud-detail-view';
import { authGuard, guestGuard, roleGuard } from './core/auth.guard';

export const routes: Routes = [
  {
    path: '',
    redirectTo: 'dashboard',
    pathMatch: 'full',
  },
  {
    path: 'login',
    component: LoginView,
    canActivate: [guestGuard],
  },
  {
    path: 'dashboard',
    component: DashboardView,
    canActivate: [authGuard],
  },
  {
    path: 'solicitante',
    component: SolicitanteView,
    canActivate: [authGuard, roleGuard],
    data: {
      roles: ['solicitantes'],
      scopes: ['solicitudes/write'],
      match: 'any',
    },
  },
  {
    path: 'aprobador',
    component: AprobadorView,
    canActivate: [authGuard, roleGuard],
    data: {
      roles: ['aprobadores'],
      scopes: ['solicitudes/approve'],
      match: 'any',
    },
  },
  {
    path: 'solicitudes/:id',
    component: SolicitudDetailView,
    canActivate: [authGuard, roleGuard],
    data: {
      roles: ['solicitantes', 'aprobadores'],
      scopes: ['solicitudes/read'],
      match: 'any',
    },
  },
  {
    path: 'acceso-denegado',
    component: AccessDeniedView,
    canActivate: [authGuard],
  },
  {
    path: '**',
    redirectTo: 'dashboard',
  },
];
