import { RuntimeConfigService } from './runtime-config.service';

describe('RuntimeConfigService', () => {
  afterEach(() => {
    jasmine.getEnv().allowRespy(true);
  });

  it('should authorize only exact origin and path boundary of API_URL', () => {
    const service = new RuntimeConfigService();
    (
      service as unknown as {
        config: {
          COGNITO_DOMAIN: string;
          COGNITO_CLIENT_ID: string;
          REDIRECT_URI: string;
          API_URL: string;
        };
      }
    ).config = {
      COGNITO_DOMAIN: 'https://cognito.example',
      COGNITO_CLIENT_ID: 'client',
      REDIRECT_URI: 'https://app.example/',
      API_URL: 'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com',
    };

    expect(
      service.isAuthorizedApiUrl(
        'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com/solicitudes/mias',
      ),
    ).toBeTrue();
    expect(
      service.isAuthorizedApiUrl(
        'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com.evil.com/solicitudes/mias',
      ),
    ).toBeFalse();
    expect(
      service.isAuthorizedApiUrl('https://cognito.example/oauth2/token'),
    ).toBeFalse();
    expect(service.isAuthorizedApiUrl('/config.json')).toBeFalse();
  });

  it('should authorize relative /api base path without matching /api-other', () => {
    const service = new RuntimeConfigService();
    (
      service as unknown as {
        config: {
          COGNITO_DOMAIN: string;
          COGNITO_CLIENT_ID: string;
          REDIRECT_URI: string;
          API_URL: string;
        };
      }
    ).config = {
      COGNITO_DOMAIN: 'https://cognito.example',
      COGNITO_CLIENT_ID: 'client',
      REDIRECT_URI: 'http://localhost:4200/',
      API_URL: '/api',
    };

    expect(service.isAuthorizedApiUrl('/api/solicitudes/mias')).toBeTrue();
    expect(service.isAuthorizedApiUrl('/api-other/solicitudes')).toBeFalse();
    expect(service.isAuthorizedApiUrl('/config.json')).toBeFalse();
  });

  it('should load and normalize runtime config from JSON', async () => {
    const service = new RuntimeConfigService();
    spyOn(window, 'fetch').and.returnValue(
      Promise.resolve(
        new Response(
          JSON.stringify({
            COGNITO_DOMAIN: 'https://auth.example/',
            COGNITO_CLIENT_ID: ' abc ',
            REDIRECT_URI: 'https://app.example/',
            API_URL: 'https://api.example/',
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        ),
      ),
    );

    await service.load();

    expect(service.value.COGNITO_DOMAIN).toBe('https://auth.example');
    expect(service.value.COGNITO_CLIENT_ID).toBe('abc');
    expect(service.value.API_URL).toBe('https://api.example');
    expect(service.missingAuthValues()).toEqual([]);
    expect(service.missingApiValues()).toEqual([]);
  });
});
