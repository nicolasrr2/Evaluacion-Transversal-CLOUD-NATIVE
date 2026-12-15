import { HttpClient } from '@angular/common/http';
import { Injectable } from '@angular/core';
import { firstValueFrom } from 'rxjs';
import {
  DecisionSolicitud,
  Solicitud,
  SolicitudInput,
} from './models';
import { RuntimeConfigService } from './runtime-config.service';

@Injectable({
  providedIn: 'root',
})
export class ApiService {
  constructor(
    private readonly http: HttpClient,
    private readonly runtimeConfig: RuntimeConfigService,
  ) {}

  listMyRequests(): Promise<Solicitud[]> {
    return this.request<Solicitud[]>('GET', '/solicitudes/mias');
  }

  listPendingRequests(): Promise<Solicitud[]> {
    return this.request<Solicitud[]>(
      'GET',
      '/solicitudes/pendientes',
    );
  }

  getRequest(id: number): Promise<Solicitud> {
    if (!Number.isInteger(id) || id <= 0) {
      return Promise.reject(
        new Error('El identificador de la solicitud no es válido.'),
      );
    }

    return this.request<Solicitud>(
      'GET',
      `/solicitudes/${encodeURIComponent(id)}`,
    );
  }

  createRequest(input: SolicitudInput): Promise<Solicitud> {
    const validationError = this.validateRequestInput(input);
    if (validationError) {
      return Promise.reject(new Error(validationError));
    }
    return this.request<Solicitud>('POST', '/solicitudes', input);
  }

  updateRequest(
    id: number,
    input: SolicitudInput,
  ): Promise<Solicitud> {
    const validationError = this.validateRequestInput(input);
    if (validationError) {
      return Promise.reject(new Error(validationError));
    }
    return this.request<Solicitud>(
      'PUT',
      `/solicitudes/${encodeURIComponent(id)}`,
      input,
    );
  }

  deleteRequest(id: number): Promise<void> {
    return this.request<void>(
      'DELETE',
      `/solicitudes/${encodeURIComponent(id)}`,
    );
  }

  decideRequest(
    id: number,
    decision: DecisionSolicitud,
    comentario: string,
  ): Promise<Solicitud> {
    if (decision !== 'APROBADA' && decision !== 'RECHAZADA') {
      return Promise.reject(
        new Error('La decision debe ser APROBADA o RECHAZADA.'),
      );
    }

    const cleanComment = comentario.trim();
    if (!cleanComment) {
      return Promise.reject(
        new Error(
          'El comentario es obligatorio para decidir una solicitud.',
        ),
      );
    }
    if (cleanComment.length > 1000) {
      return Promise.reject(
        new Error(
          'El comentario no puede superar los 1000 caracteres.',
        ),
      );
    }

    return this.request<Solicitud>(
      'PATCH',
      `/solicitudes/${encodeURIComponent(id)}/decision`,
      {
        decision,
        comentario: cleanComment,
      },
    );
  }

  private async request<T>(
    method: string,
    path: string,
    body?: unknown,
  ): Promise<T> {
    const missing = this.runtimeConfig.missingApiValues();

    if (missing.length > 0) {
      throw new Error(
        `Falta configuracion: ${missing.join(', ')}`,
      );
    }

    const url = `${this.runtimeConfig.value.API_URL}${path}`;

    const observable =
      body !== undefined
        ? this.http.request<T>(method, url, { body })
        : this.http.request<T>(method, url);

    return firstValueFrom(observable);
  }

  private validateRequestInput(input: SolicitudInput): string | null {
    const tipo = input.tipo?.trim() ?? '';
    const motivo = input.motivo?.trim() ?? '';

    if (!tipo || !input.fechaInicio || !input.fechaFin || !motivo) {
      return 'Completa todos los campos obligatorios.';
    }
    if (tipo.length > 80) {
      return 'El tipo no puede superar los 80 caracteres.';
    }
    if (motivo.length > 500) {
      return 'El motivo no puede superar los 500 caracteres.';
    }
    if (input.fechaFin < input.fechaInicio) {
      return 'La fecha fin no puede ser anterior a la fecha inicio.';
    }
    return null;
  }
}
