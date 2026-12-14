import { AuthService } from './auth.service';
import { RuntimeConfigService } from './runtime-config.service';

class TestableAuthService extends AuthService {
  redirectedTo = '';
  reloaded = false;

  protected override redirectTo(url: string): void {
    this.redirectedTo = url;
  }

  protected override reloadPage(): void {
    this.reloaded = true;
  }
}

describe('AuthService', () => {
  let service: TestableAuthService;

  const configMock = {
    value: {
      COGNITO_DOMAIN: 'https://cognito.example',
      COGNITO_CLIENT_ID: 'client-test',
      REDIRECT_URI: 'http://localhost:4200/',
      API_URL: 'https://api.example',
    },
    missingAuthValues: () => [],
  } as unknown as RuntimeConfigService;

  function encode(value: unknown): string {
    return btoa(JSON.stringify(value))
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '');
  }

  function token(payload: Record<string, unknown>): string {
    return [
      encode({ alg: 'none', typ: 'JWT' }),
      encode(payload),
      'signature',
    ].join('.');
  }

  beforeEach(() => {
    sessionStorage.clear();
    service = new TestableAuthService(configMock);
  });

  afterEach(() => {
    sessionStorage.clear();
    jasmine.getEnv().allowRespy(true);
  });

  it('should decode access token claims', () => {
    const jwt = token({
      sub: 'usuario-123',
      token_use: 'access',
      exp: Math.floor(Date.now() / 1000) + 3600,
    });

    const claims = service.decodeJwt(jwt);

    expect(claims?.sub).toBe('usuario-123');
    expect(claims?.token_use).toBe('access');
  });

  it('should read groups and scopes from the access token', () => {
    const jwt = token({
      exp: Math.floor(Date.now() / 1000) + 3600,
      'cognito:groups': ['solicitantes'],
      scope: 'openid solicitudes/read solicitudes/write',
    });

    sessionStorage.setItem(
      'DSY1107_tokens',
      JSON.stringify({ access_token: jwt }),
    );

    expect(service.getGroups()).toEqual(['solicitantes']);
    expect(service.getScopes()).toContain('solicitudes/read');
    expect(service.getScopes()).toContain('solicitudes/write');
    expect(service.canAccessSolicitante()).toBeTrue();
    expect(service.canAccessAprobador()).toBeFalse();
  });

  it('should detect expired access tokens and clear session on isAuthenticated()', () => {
    const jwt = token({
      exp: Math.floor(Date.now() / 1000) - 60,
    });

    sessionStorage.setItem(
      'DSY1107_tokens',
      JSON.stringify({ access_token: jwt }),
    );

    expect(service.isExpired(jwt)).toBeTrue();
    expect(service.isAuthenticated()).toBeFalse();
    expect(sessionStorage.getItem('DSY1107_tokens')).toBeNull();
    expect(service.getAuthError()).toContain('expirado');
  });

  it('should generate PKCE verifier, state, and Cognito authorize URL on login()', async () => {
    await service.login();

    const verifier = sessionStorage.getItem('DSY1107_pkce_verifier');
    const state = sessionStorage.getItem('DSY1107_oauth_state');

    expect(verifier).toBeTruthy();
    expect((verifier ?? '').length).toBeGreaterThanOrEqual(43);
    expect(state).toBeTruthy();

    const redirectUrl = new URL(service.redirectedTo);
    expect(`${redirectUrl.origin}${redirectUrl.pathname}`).toBe(
      'https://cognito.example/oauth2/authorize',
    );
    expect(redirectUrl.searchParams.get('response_type')).toBe('code');
    expect(redirectUrl.searchParams.get('client_id')).toBe('client-test');
    expect(redirectUrl.searchParams.get('code_challenge_method')).toBe('S256');
    expect(redirectUrl.searchParams.get('state')).toBe(state);
    expect(redirectUrl.searchParams.get('code_challenge')).toBeTruthy();
  });

  it('should reject OAuth return when state mismatches and clean session/URL', async () => {
    sessionStorage.setItem('DSY1107_oauth_state', 'expected-state');
    sessionStorage.setItem('DSY1107_pkce_verifier', 'verifier-123');
    window.history.replaceState({}, '', '/?code=auth-code&state=wrong-state');

    let message = '';
    try {
      await service.processReturn();
    } catch (error) {
      message = error instanceof Error ? error.message : '';
    } finally {
      window.history.replaceState({}, '', '/');
    }

    expect(message).toContain('estado OAuth no coincide');
    expect(sessionStorage.getItem('DSY1107_oauth_state')).toBeNull();
    expect(sessionStorage.getItem('DSY1107_pkce_verifier')).toBeNull();
  });

  it('should exchange authorization code with PKCE verifier and store tokens', async () => {
    const validToken = token({
      sub: 'user-abc',
      'cognito:groups': ['aprobadores'],
      scope: 'openid solicitudes/read solicitudes/approve',
      exp: Math.floor(Date.now() / 1000) + 3600,
    });

    sessionStorage.setItem('DSY1107_oauth_state', 'valid-state');
    sessionStorage.setItem('DSY1107_pkce_verifier', 'valid-verifier');
    window.history.replaceState({}, '', '/?code=cognito-code&state=valid-state');

    const fetchSpy = spyOn(window, 'fetch').and.returnValue(
      Promise.resolve(
        new Response(
          JSON.stringify({
            access_token: validToken,
            token_type: 'Bearer',
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        ),
      ),
    );

    try {
      const result = await service.processReturn();
      expect(result?.access_token).toBe(validToken);
      expect(service.isAuthenticated()).toBeTrue();
      expect(service.canAccessAprobador()).toBeTrue();
      expect(fetchSpy).toHaveBeenCalled();
      const [tokenUrl] = fetchSpy.calls.mostRecent().args;
      expect(tokenUrl).toBe('https://cognito.example/oauth2/token');
    } finally {
      window.history.replaceState({}, '', '/');
    }
  });

  it('should clear storage and redirect to Cognito logout endpoint on logout()', () => {
    sessionStorage.setItem(
      'DSY1107_tokens',
      JSON.stringify({ access_token: 'abc' }),
    );

    service.logout();

    expect(sessionStorage.getItem('DSY1107_tokens')).toBeNull();
    expect(service.redirectedTo).toBe(
      'https://cognito.example/logout?client_id=client-test&logout_uri=http%3A%2F%2Flocalhost%3A4200%2F',
    );
  });
});
