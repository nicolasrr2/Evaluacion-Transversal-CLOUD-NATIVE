import { Injectable } from '@angular/core';
import { BehaviorSubject } from 'rxjs';
import { JwtClaims, OAuthTokens, SessionState } from './models';
import { RuntimeConfigService } from './runtime-config.service';

const TOKENS_KEY = 'DSY1107_tokens';
const PKCE_VERIFIER_KEY = 'DSY1107_pkce_verifier';
const OAUTH_STATE_KEY = 'DSY1107_oauth_state';

const EMPTY_SESSION: SessionState = {
  authenticated: false,
  groups: [],
  scopes: [],
  claims: null,
};

@Injectable({
  providedIn: 'root',
})
export class AuthService {
  private readonly scopes = 'openid email profile';
  private readonly sessionSubject = new BehaviorSubject<SessionState>(
    EMPTY_SESSION,
  );
  readonly session$ = this.sessionSubject.asObservable();

  private authErrorMessage = '';

  constructor(
    private readonly runtimeConfig: RuntimeConfigService,
  ) {
    this.syncSession();
  }

  setAuthError(message: string): void {
    this.authErrorMessage = message;
  }

  getAuthError(): string {
    return this.authErrorMessage;
  }

  consumeAuthError(): string {
    const message = this.authErrorMessage;
    this.authErrorMessage = '';
    return message;
  }

  async login(): Promise<void> {
    const missing = this.runtimeConfig.missingAuthValues();

    if (missing.length > 0) {
      throw new Error(
        `Falta configuracion: ${missing.join(', ')}`,
      );
    }

    this.authErrorMessage = '';

    const verifier = this.randomText(32);
    const state = this.randomText(32);
    const challenge = await this.createCodeChallenge(verifier);

    sessionStorage.setItem(PKCE_VERIFIER_KEY, verifier);
    sessionStorage.setItem(OAUTH_STATE_KEY, state);

    const config = this.runtimeConfig.value;

    const params = new URLSearchParams({
      response_type: 'code',
      client_id: config.COGNITO_CLIENT_ID,
      redirect_uri: config.REDIRECT_URI,
      scope: this.scopes,
      state,
      code_challenge: challenge,
      code_challenge_method: 'S256',
    });

    this.redirectTo(
      `${config.COGNITO_DOMAIN}/oauth2/authorize?${params.toString()}`,
    );
  }

  async processReturn(): Promise<OAuthTokens | null> {
    const url = new URL(window.location.href);

    const oauthError = url.searchParams.get('error');

    if (oauthError) {
      const description =
        url.searchParams.get('error_description') ?? oauthError;

      sessionStorage.removeItem(PKCE_VERIFIER_KEY);
      sessionStorage.removeItem(OAUTH_STATE_KEY);
      this.cleanOAuthParameters(url);

      const message = `Cognito rechazo el inicio de sesion: ${description}`;
      this.authErrorMessage = message;
      throw new Error(message);
    }

    const code = url.searchParams.get('code');

    if (!code) {
      this.syncSession();
      return null;
    }

    try {
      const state = url.searchParams.get('state');
      const storedState = sessionStorage.getItem(OAUTH_STATE_KEY);

      if (!state || !storedState || state !== storedState) {
        throw new Error(
          'El estado OAuth no coincide. Se detuvo el retorno por seguridad.',
        );
      }

      const verifier =
        sessionStorage.getItem(PKCE_VERIFIER_KEY);

      if (!verifier) {
        throw new Error(
          'No se encontro el code_verifier de PKCE en la sesion.',
        );
      }

      const missing = this.runtimeConfig.missingAuthValues();

      if (missing.length > 0) {
        throw new Error(
          `Falta configuracion: ${missing.join(', ')}`,
        );
      }

      const config = this.runtimeConfig.value;

      const body = new URLSearchParams({
        grant_type: 'authorization_code',
        client_id: config.COGNITO_CLIENT_ID,
        code,
        redirect_uri: config.REDIRECT_URI,
        code_verifier: verifier,
      });

      let response: Response;

      try {
        response = await fetch(
          `${config.COGNITO_DOMAIN}/oauth2/token`,
          {
            method: 'POST',
            headers: {
              'Content-Type':
                'application/x-www-form-urlencoded',
            },
            body,
          },
        );
      } catch {
        throw new Error(
          'No fue posible comunicarse con Cognito para canjear el codigo.',
        );
      }

      const text = await response.text();

      let data: Record<string, unknown>;

      try {
        data = JSON.parse(text) as Record<string, unknown>;
      } catch {
        throw new Error(
          'Cognito devolvio una respuesta invalida durante el canje del codigo.',
        );
      }

      if (!response.ok) {
        throw new Error(
          String(
            data['error_description'] ??
              data['error'] ??
              `Error de Cognito HTTP ${response.status}.`,
          ),
        );
      }

      const tokens = data as unknown as OAuthTokens;

      if (!tokens.access_token) {
        throw new Error(
          'Cognito no devolvio un access_token.',
        );
      }

      if (this.isExpired(tokens.access_token)) {
        throw new Error(
          'El access_token devuelto por Cognito es invalido o esta expirado.',
        );
      }

      sessionStorage.setItem(
        TOKENS_KEY,
        JSON.stringify(tokens),
      );
      this.authErrorMessage = '';
      this.syncSession();

      return tokens;
    } catch (error) {
      const message =
        error instanceof Error
          ? error.message
          : 'Error procesando el retorno de autenticacion.';
      this.authErrorMessage = message;
      throw error;
    } finally {
      sessionStorage.removeItem(PKCE_VERIFIER_KEY);
      sessionStorage.removeItem(OAUTH_STATE_KEY);
      this.cleanOAuthParameters(url);
    }
  }

  getTokens(): OAuthTokens | null {
    const stored = sessionStorage.getItem(TOKENS_KEY);

    if (!stored) {
      return null;
    }

    try {
      return JSON.parse(stored) as OAuthTokens;
    } catch {
      sessionStorage.removeItem(TOKENS_KEY);
      return null;
    }
  }

  getAccessToken(): string | null {
    return this.getTokens()?.access_token ?? null;
  }

  getIdToken(): string | null {
    return this.getTokens()?.id_token ?? null;
  }

  isAuthenticated(): boolean {
    const token = this.getAccessToken();

    if (!token) {
      if (this.sessionSubject.value.authenticated) {
        this.syncSession();
      }
      return false;
    }

    if (this.isExpired(token)) {
      this.clearSession('Tu sesión ha expirado. Inicia sesión nuevamente.');
      return false;
    }

    if (!this.sessionSubject.value.authenticated) {
      this.syncSession();
    }

    return true;
  }

  getAccessTokenClaims(): JwtClaims | null {
    const token = this.getAccessToken();

    if (!token || this.isExpired(token)) {
      return null;
    }

    return this.decodeJwt(token);
  }

  getGroups(): string[] {
    const groups =
      this.getAccessTokenClaims()?.['cognito:groups'];

    if (Array.isArray(groups)) {
      return groups.map(String);
    }

    if (typeof groups === 'string') {
      return groups.split(' ').filter(Boolean);
    }

    return [];
  }

  getScopes(): string[] {
    const scope =
      this.getAccessTokenClaims()?.scope;

    if (Array.isArray(scope)) {
      return scope.map(String);
    }

    if (typeof scope === 'string') {
      return scope.split(' ').filter(Boolean);
    }

    return [];
  }

  hasGroup(group: string): boolean {
    return this.getGroups().includes(group);
  }

  hasScope(scope: string): boolean {
    return this.getScopes().includes(scope);
  }

  hasPermission(
    roles: string[] = [],
    scopes: string[] = [],
    match: 'any' | 'all' = 'any',
  ): boolean {
    if (!this.isAuthenticated()) {
      return false;
    }

    if (roles.length === 0 && scopes.length === 0) {
      return true;
    }

    const userGroups = this.getGroups();
    const userScopes = this.getScopes();

    if (match === 'all') {
      const hasAllRoles = roles.every((role) => userGroups.includes(role));
      const hasAllScopes = scopes.every((scope) => userScopes.includes(scope));
      return hasAllRoles && hasAllScopes;
    }

    return (
      roles.some((role) => userGroups.includes(role))
      || scopes.some((scope) => userScopes.includes(scope))
    );
  }

  canAccessSolicitante(): boolean {
    return this.hasPermission(['solicitantes'], ['solicitudes/write']);
  }

  canAccessAprobador(): boolean {
    return this.hasPermission(['aprobadores'], ['solicitudes/approve']);
  }

  canReadSolicitudes(): boolean {
    return this.hasPermission(
      ['solicitantes', 'aprobadores'],
      ['solicitudes/read'],
    );
  }

  decodeJwt(token: string): JwtClaims | null {
    try {
      const encodedPayload = token.split('.')[1];

      if (!encodedPayload) {
        return null;
      }

      const normalized = encodedPayload
        .replace(/-/g, '+')
        .replace(/_/g, '/');

      const padding =
        '='.repeat((4 - (normalized.length % 4)) % 4);

      const binary = atob(normalized + padding);

      const bytes = Uint8Array.from(
        binary,
        (character) => character.charCodeAt(0),
      );

      const json = new TextDecoder().decode(bytes);

      return JSON.parse(json) as JwtClaims;
    } catch {
      return null;
    }
  }

  isExpired(token: string): boolean {
    const claims = this.decodeJwt(token);

    return (
      !claims
      || typeof claims.exp !== 'number'
      || !Number.isFinite(claims.exp)
      || claims.exp * 1000 <= Date.now()
    );
  }

  clearSession(reason = ''): void {
    sessionStorage.removeItem(TOKENS_KEY);
    sessionStorage.removeItem(PKCE_VERIFIER_KEY);
    sessionStorage.removeItem(OAUTH_STATE_KEY);

    if (reason) {
      this.authErrorMessage = reason;
    }

    this.syncSession();
  }

  syncSession(): void {
    const token = this.getAccessToken();
    const valid = Boolean(token && !this.isExpired(token));

    if (!valid) {
      this.sessionSubject.next(EMPTY_SESSION);
      return;
    }

    this.sessionSubject.next({
      authenticated: true,
      groups: this.getGroups(),
      scopes: this.getScopes(),
      claims: this.getAccessTokenClaims(),
    });
  }

  logout(): void {
    this.authErrorMessage = '';
    this.clearSession();

    const config = this.runtimeConfig.value;

    if (
      !config.COGNITO_DOMAIN ||
      !config.COGNITO_CLIENT_ID ||
      !config.REDIRECT_URI
    ) {
      this.reloadPage();
      return;
    }

    const params = new URLSearchParams({
      client_id: config.COGNITO_CLIENT_ID,
      logout_uri: config.REDIRECT_URI,
    });

    this.redirectTo(
      `${config.COGNITO_DOMAIN}/logout?${params.toString()}`,
    );
  }

  protected redirectTo(url: string): void {
    window.location.assign(url);
  }

  protected reloadPage(): void {
    window.location.reload();
  }

  private cleanOAuthParameters(url: URL): void {
    [
      'code',
      'state',
      'error',
      'error_description',
      'error_uri',
    ].forEach((key) => {
      url.searchParams.delete(key);
    });

    window.history.replaceState(
      {},
      document.title,
      `${url.pathname}${url.search}${url.hash}`,
    );
  }

  private randomText(byteLength = 32): string {
    const bytes = new Uint8Array(byteLength);

    crypto.getRandomValues(bytes);

    let binary = '';

    bytes.forEach((byte) => {
      binary += String.fromCharCode(byte);
    });

    return btoa(binary)
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '');
  }

  private async createCodeChallenge(
    verifier: string,
  ): Promise<string> {
    const data =
      new TextEncoder().encode(verifier);

    const hash =
      await crypto.subtle.digest('SHA-256', data);

    let binary = '';

    new Uint8Array(hash).forEach((byte) => {
      binary += String.fromCharCode(byte);
    });

    return btoa(binary)
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '');
  }
}
