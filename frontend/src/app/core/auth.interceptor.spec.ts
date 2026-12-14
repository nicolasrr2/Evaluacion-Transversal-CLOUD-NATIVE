import { HttpClient, provideHttpClient, withInterceptors } from '@angular/common/http';
import {
  HttpTestingController,
  provideHttpClientTesting,
} from '@angular/common/http/testing';
import { TestBed } from '@angular/core/testing';
import { provideRouter, Router } from '@angular/router';
import { firstValueFrom } from 'rxjs';
import { authInterceptor } from './auth.interceptor';
import { AuthService } from './auth.service';
import { RuntimeConfigService } from './runtime-config.service';

describe('authInterceptor & RuntimeConfigService URL authorization', () => {
  let http: HttpClient;
  let httpMock: HttpTestingController;
  let authMock: jasmine.SpyObj<AuthService>;
  let routerMock: jasmine.SpyObj<Router>;
  let runtimeConfig: RuntimeConfigService;

  beforeEach(() => {
    authMock = jasmine.createSpyObj<AuthService>('AuthService', [
      'getAccessToken',
      'isExpired',
      'clearSession',
    ]);
    authMock.getAccessToken.and.returnValue('jwt-secret-token');
    authMock.isExpired.and.returnValue(false);

    routerMock = jasmine.createSpyObj<Router>('Router', ['navigate']);
    routerMock.navigate.and.returnValue(Promise.resolve(true));

    runtimeConfig = new RuntimeConfigService();
    (
      runtimeConfig as unknown as {
        config: {
          COGNITO_DOMAIN: string;
          COGNITO_CLIENT_ID: string;
          REDIRECT_URI: string;
          API_URL: string;
        };
      }
    ).config = {
      COGNITO_DOMAIN: 'https://cognito.example',
      COGNITO_CLIENT_ID: 'client-id',
      REDIRECT_URI: 'https://app.example/',
      API_URL: 'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com',
    };

    TestBed.configureTestingModule({
      providers: [
        provideRouter([]),
        provideHttpClient(withInterceptors([authInterceptor])),
        provideHttpClientTesting(),
        { provide: AuthService, useValue: authMock },
        { provide: RuntimeConfigService, useValue: runtimeConfig },
        { provide: Router, useValue: routerMock },
      ],
    });

    http = TestBed.inject(HttpClient);
    httpMock = TestBed.inject(HttpTestingController);
  });

  afterEach(() => {
    httpMock.verify();
  });

  it('should attach Bearer JWT ONLY to the authorized API Gateway URL', async () => {
    const apiPromise = firstValueFrom(
      http.get('https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com/solicitudes/mias'),
    );

    const apiReq = httpMock.expectOne(
      'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com/solicitudes/mias',
    );
    expect(apiReq.request.headers.get('Authorization')).toBe(
      'Bearer jwt-secret-token',
    );
    apiReq.flush([]);
    await apiPromise;

    const thirdPartyPromise = firstValueFrom(
      http.get('https://evil.example/collect'),
    );
    const evilReq = httpMock.expectOne('https://evil.example/collect');
    expect(evilReq.request.headers.has('Authorization')).toBeFalse();
    evilReq.flush({});
    await thirdPartyPromise;

    const spoofedPromise = firstValueFrom(
      http.get('https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com.evil.com/solicitudes'),
    );
    const spoofedReq = httpMock.expectOne(
      'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com.evil.com/solicitudes',
    );
    expect(spoofedReq.request.headers.has('Authorization')).toBeFalse();
    spoofedReq.flush({});
    await spoofedPromise;
  });

  it('should not attach Authorization to Cognito or runtime config URLs', async () => {
    const cognitoPromise = firstValueFrom(
      http.post('https://cognito.example/oauth2/token', {}),
    );
    const cognitoReq = httpMock.expectOne('https://cognito.example/oauth2/token');
    expect(cognitoReq.request.headers.has('Authorization')).toBeFalse();
    cognitoReq.flush({});
    await cognitoPromise;
  });

  it('should reject expired token before sending API request and redirect to /login', async () => {
    authMock.isExpired.and.returnValue(true);

    const promise = firstValueFrom(
      http.get('https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com/solicitudes/mias'),
    );

    httpMock.expectNone(
      'https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com/solicitudes/mias',
    );
    await expectAsync(promise).toBeRejectedWithError(
      'Tu sesión no es válida o ha expirado.',
    );
    expect(authMock.clearSession).toHaveBeenCalled();
    expect(routerMock.navigate).toHaveBeenCalledWith(['/login']);
  });
});
