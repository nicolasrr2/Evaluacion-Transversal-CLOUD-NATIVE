import { Injectable } from '@angular/core';
import { environment } from '../../environments/environment';

export interface RuntimeConfig {
  COGNITO_DOMAIN: string;
  COGNITO_CLIENT_ID: string;
  REDIRECT_URI: string;
  API_URL: string;
}

const EMPTY_CONFIG: RuntimeConfig = {
  COGNITO_DOMAIN: '',
  COGNITO_CLIENT_ID: '',
  REDIRECT_URI: '',
  API_URL: '',
};

@Injectable({
  providedIn: 'root',
})
export class RuntimeConfigService {
  private config: RuntimeConfig = { ...EMPTY_CONFIG };
  private loaded = false;

  get isProduction(): boolean {
    return environment.production;
  }

  async load(): Promise<void> {
    if (this.loaded) {
      return;
    }

    let response = await fetch(environment.configUrl, {
      cache: 'no-store',
    });

    if (
      !response.ok
      && environment.fallbackConfigUrl
      && response.status === 404
    ) {
      response = await fetch(environment.fallbackConfigUrl, {
        cache: 'no-store',
      });
    }

    if (!response.ok) {
      throw new Error(
        `No fue posible cargar la configuración (${environment.configUrl}). HTTP ${response.status}.`,
      );
    }

    const data = (await response.json()) as Partial<RuntimeConfig>;

    const apiUrl = data.API_URL?.trim().replace(/\/+$/, '') ?? '';
    const cognitoDomain =
      data.COGNITO_DOMAIN?.trim().replace(/\/+$/, '') ?? '';

    if (
      environment.production
      && apiUrl
      && !apiUrl.startsWith('https://')
    ) {
      throw new Error(
        'En producción, API_URL debe utilizar HTTPS (AWS API Gateway).',
      );
    }

    this.config = {
      COGNITO_DOMAIN: cognitoDomain,
      COGNITO_CLIENT_ID: data.COGNITO_CLIENT_ID?.trim() ?? '',
      REDIRECT_URI: data.REDIRECT_URI?.trim() ?? '',
      API_URL: apiUrl,
    };

    this.loaded = true;
  }

  get value(): Readonly<RuntimeConfig> {
    return this.config;
  }

  missingAuthValues(): string[] {
    return [
      ['COGNITO_DOMAIN', this.config.COGNITO_DOMAIN],
      ['COGNITO_CLIENT_ID', this.config.COGNITO_CLIENT_ID],
      ['REDIRECT_URI', this.config.REDIRECT_URI],
    ]
      .filter(([, value]) => !value)
      .map(([name]) => name);
  }

  missingApiValues(): string[] {
    return this.config.API_URL ? [] : ['API_URL'];
  }

  isAuthorizedApiUrl(requestUrl: string): boolean {
    const apiBase = this.config.API_URL;

    if (!apiBase || !requestUrl) {
      return false;
    }

    try {
      const origin =
        typeof window !== 'undefined' && window.location?.origin
          ? window.location.origin
          : 'http://localhost';

      const parsedApi = new URL(apiBase, origin);
      const parsedRequest = new URL(requestUrl, origin);

      if (parsedRequest.origin !== parsedApi.origin) {
        return false;
      }

      const basePath = parsedApi.pathname.replace(/\/+$/, '');
      if (!basePath || basePath === '/') {
        return true;
      }

      return (
        parsedRequest.pathname === basePath
        || parsedRequest.pathname.startsWith(`${basePath}/`)
      );
    } catch {
      return false;
    }
  }
}
