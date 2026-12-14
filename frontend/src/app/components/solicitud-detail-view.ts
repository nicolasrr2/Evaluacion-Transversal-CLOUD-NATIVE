import { CommonModule } from '@angular/common';
import { Component, OnInit } from '@angular/core';
import { ActivatedRoute, RouterLink } from '@angular/router';
import { ApiService } from '../core/api.service';
import { AuthService } from '../core/auth.service';
import { Solicitud } from '../core/models';

@Component({
  selector: 'app-solicitud-detail-view',
  standalone: true,
  imports: [CommonModule, RouterLink],
  templateUrl: './solicitud-detail-view.html',
})
export class SolicitudDetailView implements OnInit {
  solicitud: Solicitud | null = null;
  cargando = true;
  error = '';

  constructor(
    private readonly route: ActivatedRoute,
    private readonly api: ApiService,
    private readonly auth: AuthService,
  ) {}

  get backRoute(): string {
    if (this.auth.canAccessSolicitante()) {
      return '/solicitante';
    }
    if (this.auth.canAccessAprobador()) {
      return '/aprobador';
    }
    return '/dashboard';
  }

  ngOnInit(): void {
    const rawId = this.route.snapshot.paramMap.get('id');
    const id = Number(rawId);

    if (!rawId || !Number.isInteger(id) || id <= 0) {
      this.cargando = false;
      this.error = 'El identificador de solicitud no es válido.';
      return;
    }

    if (!this.auth.canReadSolicitudes()) {
      this.cargando = false;
      this.error = 'No tienes permisos para consultar el detalle de solicitudes.';
      return;
    }

    void this.cargar(id);
  }

  async cargar(id: number): Promise<void> {
    this.cargando = true;
    this.error = '';

    try {
      this.solicitud = await this.api.getRequest(id);
    } catch (error) {
      this.solicitud = null;
      this.error =
        error instanceof Error
          ? error.message
          : 'No se pudo cargar el detalle de la solicitud.';
    } finally {
      this.cargando = false;
    }
  }

  estadoClass(estado: string): string {
    return `estado-${String(estado ?? '').toLowerCase()}`;
  }
}
