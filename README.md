# Pedidos360 — DSY1107 EV3

Pedidos360 es una aplicación cloud-native para crear, consultar y resolver solicitudes. EV3 conserva la aplicación funcional de EV2 (Angular, Spring Boot, PostgreSQL, Cognito/JWT y RabbitMQ) e incorpora un flujo Kafka opcional, de ejecución local. El detalle de sus topics, consumers, administración y rúbrica está en [README-EV3.md](README-EV3.md).

## Estado de implementación

- **Local:** siete módulos Java, frontend Angular, PostgreSQL, clúster RabbitMQ y plataforma Kafka EV3.
- **AWS:** en la cuenta `370935937254`, región `us-east-1`, se verificaron ECS, ALB, RDS privado, Amplify y RabbitMQ EC2. El flujo Cognito del 2026-12-02 mostró los estados finales de las solicitudes ID 1 e ID 2 al volver a consultar desde la aplicación. El 2026-12-03 se comprobó `GET /solicitudes/pendientes` con una sesión solicitante y se obtuvo HTTP **403**. La persistencia está comprobada funcionalmente mediante la aplicación; no se hizo una consulta SQL directa a RDS.
- **Versión cloud:** los task definitions usan las cuatro imágenes ECR fijadas por digest, construidas desde `8370645abd3afd36ea0444c36275dc354b758e12`; no representan automáticamente el código EV3 local actual.
- **Kafka cloud:** no se despliega. El productor del backend está desactivado por defecto (`KAFKA_ENABLED=false`).
- No se ha implementado outbox ni transacción distribuida entre PostgreSQL, RabbitMQ y Kafka.

## Arquitectura

```text
Navegador Angular
    | OAuth2 Authorization Code + PKCE
    v
Amazon Cognito (grupos/scopes) -- JWT Bearer
    |
    v
API Gateway HTTP (JWT authorizer y scopes)
    |
    v
ALB interno / VPC Link
    |
    v
Spring Boot backend --- PostgreSQL
    |
    +-- RabbitMQ topic exchange
    |      +-- notificaciones.queue --> Notificaciones Service
    |      +-- documentos.queue ------> Documentos Service
    |      +-- DLX --> DLQ de cada consumer
    |
    +-- Kafka opcional, después del commit (solo local EV3)
           --> Analytics --> Metrics

Rabbit Admin: API administrativa independiente de RabbitMQ
Kafka Admin: API administrativa local de los brokers EV3
```

La arquitectura cloud del diagrama corresponde a recursos desplegados y verificados. El flujo Kafka EV3 y sus garantías se describen en [README-EV3.md](README-EV3.md); la topología aislada para el bloque Kafka de la EFT está en [README-EFT.md](README-EFT.md). Ambos permanecen locales; no se atribuye Kafka a AWS.

## Tecnologías y componentes

| Componente | Tecnología / función |
|---|---|
| Frontend | Angular 20, TypeScript, RxJS; vistas de solicitante y aprobador |
| Backend | Java 17, Spring Boot 3.3.5, Spring MVC, JPA, Validation y Spring Security Resource Server |
| Persistencia | PostgreSQL 16 local y Amazon RDS PostgreSQL 16 privado, actualmente `available`; las filas de esta prueba cloud no se consultaron directamente |
| Identidad | Amazon Cognito, OAuth2 PKCE, grupos `solicitantes`/`aprobadores` y scopes |
| Mensajería EV2 | RabbitMQ 4, tres nodos Docker Compose, exchanges, colas quorum, ACK manual y DLQ |
| Mensajería EV3 | Apache Kafka con ZooKeeper, tres brokers, Kafka UI, Analytics, Metrics y Kafka Admin; solo local |
| Infraestructura | Terraform aislado en `terraform/recovery-block008`; state local no versionado |
| CI/CD | GitHub Actions; workflows de despliegue frontend/backend son manuales |

### Microservicios

- **Notificaciones Service:** consume eventos de solicitud desde RabbitMQ y registra la operación en logs; no envía correos reales.
- **Documentos Service:** consume aprobaciones y registra la operación documental en logs; no genera archivos PDF reales.
- **Rabbit Admin:** administra recursos RabbitMQ mediante REST.
- **Analytics Service:** consume eventos Kafka y publica eventos analíticos.
- **Metrics Service:** consume eventos analíticos y persiste métricas en H2 local.
- **Kafka Admin:** administra topics y consumer groups del clúster local.

Kafka agrega tres microservicios Java independientes (Analytics, Metrics y Kafka Admin) más el productor integrado en el backend. Son cuatro componentes Kafka, no cuatro microservicios; están descritos en [README-EV3.md](README-EV3.md) y no se incluyen en el despliegue AWS preparado.

## Seguridad, identidad y autorización

La SPA usa Cognito con OAuth2 Authorization Code + PKCE; no debe contener un client secret. El API Gateway y el backend validan JWT/issuer y scopes. El backend aplica roles derivados de `cognito:groups` junto con scopes por operación:

| Grupo | Scopes | Acceso |
|---|---|---|
| `solicitantes` | `solicitudes/read`, `solicitudes/write` | Consultar solicitudes propias, crear, actualizar y eliminar |
| `aprobadores` | `solicitudes/read`, `solicitudes/approve` | Consultar pendientes y decidir solicitudes |

No se deben desactivar filtros JWT/autorización para pruebas. Los scripts locales de negocio usan JWT RS256 y JWKS efímeros de laboratorio: no son Cognito ni una prueba de login cloud. No versionar `rabbitmq/.env`, credenciales, tokens, state Terraform ni configuración privada.

## API y endpoints

### Backend de solicitudes

Base local: `http://localhost:8080`. Todas las rutas de negocio requieren Bearer JWT y las condiciones de rol/scope indicadas.

| Método | Ruta | Acceso |
|---|---|---|
| `GET` | `/solicitudes/mias` | Solicitante: `SOLICITANTES` + `solicitudes/read` |
| `GET` | `/solicitudes/pendientes` | Aprobador: `APROBADORES` + `solicitudes/read` |
| `GET` | `/solicitudes/{id}` | `solicitudes/read`; la autorización del recurso se valida en servicio |
| `POST` | `/solicitudes` | Solicitante: `SOLICITANTES` + `solicitudes/write` |
| `PUT` | `/solicitudes/{id}` | Solicitante: `SOLICITANTES` + `solicitudes/write` |
| `DELETE` | `/solicitudes/{id}` | Solicitante: `SOLICITANTES` + `solicitudes/write` |
| `PATCH` | `/solicitudes/{id}/decision` | Aprobador: `APROBADORES` + `solicitudes/approve` |

### Servicios auxiliares

| Servicio | Base local | Rutas |
|---|---|---|
| Rabbit Admin | `http://localhost:8084` | `POST/PUT/DELETE /admin/queues`; `POST/PUT/DELETE /admin/exchanges`; `POST/DELETE /admin/bindings` |
| Metrics (Kafka EV3) | `http://localhost:8085` | `GET /api/metrics`; `GET /api/metrics/requests/{solicitudId}` |
| Kafka Admin (Kafka EV3) | `http://127.0.0.1:8086` | Ver rutas y límites de protección en [README-EV3.md](README-EV3.md) |
| Kafka UI | `http://127.0.0.1:8088` | Consola web local |
| RabbitMQ Management | `http://localhost:15672` | Consola del primer nodo; nodos 2 y 3 en puertos 15673 y 15674 |

Rabbit Admin y Kafka Admin son herramientas administrativas; manténgalas en redes locales/controladas. Kafka Admin está enlazado a loopback y no debe publicarse en Internet.

## Requisitos

- Git.
- JDK 17 y Maven 3.9 o posterior.
- Node.js 22 y npm.
- Docker Desktop con el plugin Docker Compose.
- Puertos locales disponibles según los servicios que se ejecuten: PostgreSQL 5432, RabbitMQ 5672–5674, Kafka 9092–9094 y consolas 8088/15672–15674.

## Instalación y ejecución local

Desde PowerShell, en la raíz del repositorio:

1. Levantar PostgreSQL y RabbitMQ:

```powershell
docker compose -f backend\docker-compose.yml up -d
if (-not (Test-Path rabbitmq\.env)) {
    Copy-Item rabbitmq\.env.example rabbitmq\.env
}
docker compose -f rabbitmq\docker-compose.yml up -d
```

`backend/docker-compose.yml` y los valores de `application.yml` incluyen credenciales de **desarrollo local solamente**. No reutilizarlas en cloud ni en producción. Si `rabbitmq/.env` ya existe, conservarlo; no sobrescribirlo ni publicarlo.

2. Ejecutar backend y consumidores RabbitMQ en terminales separadas. Antes de iniciar cada proceso Java, define las variables de esa terminal con los valores locales de `rabbitmq/.env` (no guardes estos valores en archivos versionados):

```powershell
$env:RABBITMQ_ADDRESSES = "localhost:5672,localhost:5673,localhost:5674"
$env:RABBITMQ_USERNAME = "<usuario-local>"
$env:RABBITMQ_PASSWORD = "<contraseña-local>"
```

```powershell
Set-Location backend
mvn spring-boot:run
```

```powershell
Set-Location microservices\notificaciones-service
mvn spring-boot:run
```

```powershell
Set-Location microservices\documentos-service
mvn spring-boot:run
```

```powershell
Set-Location microservices\rabbit-admin-service
mvn spring-boot:run
```

El backend y los tres procesos RabbitMQ Java usan las variables `RABBITMQ_ADDRESSES`, `RABBITMQ_USERNAME` y `RABBITMQ_PASSWORD`. En cada terminal, defina los valores locales de proceso antes de ejecutar `mvn spring-boot:run`; `rabbitmq/.env` usa `RABBITMQ_USER` para Compose, mientras que las aplicaciones Java esperan `RABBITMQ_USERNAME`. No copie contraseñas a comandos versionados ni al README. El backend usa PostgreSQL `localhost:5432`.

Para validar Cognito con el backend local, configure el issuer del user pool (no el dominio Hosted UI) y el mismo client ID público de la SPA:

```powershell
Set-Location backend
$config = Get-Content ..\frontend\public\config.json -Raw | ConvertFrom-Json
$env:COGNITO_ISSUER = "https://cognito-idp.us-east-1.amazonaws.com/us-east-1_JmQfZuP0u"
$env:COGNITO_CLIENT_ID = $config.COGNITO_CLIENT_ID
```

El issuer corresponde al pool Cognito `us-east-1_JmQfZuP0u`; el backend sigue validando firma, issuer, audiencia y autorización JWT.

3. Configurar `frontend/public/config.json` con los valores públicos del entorno local (sin secretos ni tokens) y ejecutar Angular:

```powershell
Set-Location frontend
npm ci
npm start
```

La SPA queda en `http://localhost:4200/`. `frontend/public/config.json` es configuración de ejecución, no almacena un secreto. Para usar Cognito desde Angular local, conserva el dominio y client ID públicos, cambia `REDIRECT_URI` a `http://localhost:4200/` y mantén `API_URL` en el API Gateway cloud ya configurado: Terraform autoriza ese callback y el origen CORS `http://localhost:4200` con `Authorization` y `Content-Type`. No uses el dominio Hosted UI como `COGNITO_ISSUER`, y no añadas un client secret.

El backend local no configura CORS para `http://localhost:4200`; por eso, no apuntes el navegador directamente a `http://localhost:8080`. Si necesitas usar el backend local, establece temporalmente `API_URL` en `/api` y crea el proxy fuera del repositorio:

```powershell
Set-Location frontend
$proxyPath = Join-Path $env:TEMP "pedidos360-angular-proxy.json"
@'
{
  "/api": {
    "target": "http://localhost:8080",
    "pathRewrite": { "^/api": "" }
  }
}
'@ | Set-Content -Encoding utf8 -Path $proxyPath
npm start -- --proxy-config $proxyPath
```

El proxy solo resuelve el origen del navegador; reenvía el Bearer token y no desactiva la validación JWT ni los scopes. No versionar el proxy ni la modificación temporal de `config.json`; restaurar la configuración al terminar. El flujo cloud (Amplify/Cognito/API Gateway) y las pruebas Kafka locales son demostraciones separadas: las pruebas locales usan JWT sintéticos de laboratorio, no una sesión Cognito. Para el clúster aislado EFT, siga [README-EFT.md](README-EFT.md); la arquitectura/evidencia histórica EV3 está en [README-EV3.md](README-EV3.md). No habilitar Kafka por defecto ni en el backend cloud.

## Pruebas y estado de QA

Resultados verificados al cierre local de EV3; esta consolidación documental no vuelve a ejecutar las suites:

- Java: la suite de referencia previa registró 29 pruebas en los módulos no afectados. Para las correcciones EV3, `mvn -B clean verify` pasó en Kafka Admin (24 aprobadas, 0 fallidas, 1 integración condicionada omitida), Analytics (7/7) y Metrics (3/3); la integración Admin real pasó luego 1/1 contra el clúster y recursos temporales. En conjunto, los tres módulos afectados tienen **35/35 casos distintos aprobados, 0 fallidos y 0 pendientes de ejecución**; el conteo incluye la integración ejecutada por separado. El catálogo total suma **64 casos distintos con evidencia de aprobación** (29 de la suite previa y 35 de los módulos afectados); no se repitió una compilación completa de los siete módulos.
- Angular: `npm run build` aprobado y **8/8** pruebas ChromeHeadless aprobadas el 2026-12-03.
- `npm audit --omit=dev`: **0 vulnerabilidades** el 2026-12-03.
- Flujo local de negocio: creación y aprobación/rechazo con PostgreSQL, RabbitMQ y Kafka; detalles y correlaciones en [README-EV3.md](README-EV3.md).
- Resiliencia Kafka y Kafka Admin real: pruebas temporales/sintéticas y limpieza documentadas en [README-EV3.md](README-EV3.md).
- `npm audit` del cierre: 13 hallazgos de desarrollo (2 altos, 10 moderados, 1 bajo); `npm audit --omit=dev`: 0 vulnerabilidades de producción. No se usó `npm audit fix --force`. Estos resultados corresponden a la ejecución registrada, no a una nueva auditoría.

Comprobar todas las suites Java, ejecutando desde la raíz:

```powershell
$modules = @(
    "backend",
    "microservices\notificaciones-service",
    "microservices\documentos-service",
    "microservices\rabbit-admin-service",
    "microservices\analytics-service",
    "microservices\metrics-service",
    "microservices\kafka-admin-service"
)
foreach ($module in $modules) {
    Push-Location $module
    mvn -B clean verify
    $result = $LASTEXITCODE
    Pop-Location
    if ($result -ne 0) { throw "Maven verification failed: $module" }
}
```

Angular:

```powershell
Set-Location frontend
npm ci
npm run build
npm test -- --watch=false --browsers=ChromeHeadless
```

Pruebas reproducibles de integración:

```powershell
Set-Location (git rev-parse --show-toplevel)
.\kafka\business-flow-e2e.ps1
.\kafka\error-resilience-e2e.ps1
.\kafka\admin-e2e.ps1
```

`business-flow-e2e.ps1` inicia sus propios procesos Java para Notificaciones, Documentos y Backend; requiere sus JAR compilados, los contenedores locales correspondientes y los puertos 8080, 8082 y 8083 libres. Usa autenticación firmada solo para laboratorio y persiste solicitudes locales; no apuntarlo a PostgreSQL cloud/compartido. `error-resilience-e2e.ps1` usa mensajes sintéticos, topics temporales `ev3-lab-*` y H2 en memoria. No emplear mensajes directos de Kafka CLI como sustituto del flujo real.

## RabbitMQ EV2

La configuración local de [`rabbitmq/docker-compose.yml`](rabbitmq/docker-compose.yml) conserva tres nodos RabbitMQ 4, con volúmenes separados, puertos AMQP 5672/5673/5674 y consola 15672/15673/15674. Los exchanges son durables y las colas operativas y DLQ son quorum queues.

| Exchange | Routing key | Cola |
|---|---|---|
| `pedidos360.solicitudes.events` | `solicitud.creada` | `pedidos360.notificaciones.queue` |
| `pedidos360.solicitudes.events` | `solicitud.aprobada` | Notificaciones y `pedidos360.documentos.queue` |
| `pedidos360.solicitudes.events` | `solicitud.rechazada` | `pedidos360.notificaciones.queue` |
| `pedidos360.dlx` | `notificaciones.dead` / `documentos.dead` | DLQ correspondiente |

Los consumers usan ACK manual, prefetch 1 y reintentos limitados; los errores agotados se rechazan con `requeue=false` y se enrutan por DLX. La topología la declaran `RabbitTopologyConfig`, `RabbitNotificationConfig` y `RabbitDocumentConfig`; las pruebas incluyen `NotificationConsumerTest`, `DocumentConsumerTest`, `RabbitAdminControllerTest` y `RabbitAdminServiceTest`. Rabbit Admin valida los DTO y solo actualiza una cola si está vacía y sin consumidores, eliminándola y recreándola. El productor llama `RabbitTemplate.convertAndSend`; el código no configura explícitamente el modo de entrega por mensaje, por lo que no se afirma persistencia del mensaje por esa propiedad.

Una prueba local controlada confirmó failover de líder de quorum queue: `rabbit@rabbitmq-2` fue reemplazado por `rabbit@rabbitmq-3`, y el mensaje de prueba siguió disponible; luego se restauró el tercer nodo y se eliminó la cola temporal. No acredita alta disponibilidad ante pérdida del host.

**Evidencia cloud del 2026-12-02:** el estudiante reportó cuatro notificaciones RabbitMQ procesadas con ACK en el primer intento. En CloudWatch, `DocumentConsumer` registró para la solicitud 1 `Documento generado` a las 23:48:11.935 UTC y `ACK documento enviado` a las 23:48:12.017 UTC (intento 1). El log de Notificaciones registró la solicitud 2 como `RECHAZADA` a las 23:48:14.131 UTC. La consulta del grupo de logs Documentos entre 23:30 y 23:56 UTC no encontró eventos para la solicitud 2; el código rechaza estados distintos de `APROBADA`. “Documento generado” es únicamente un registro de operación: el procesador no crea un PDF real. La instancia EC2 de RabbitMQ estaba `running` y pasó sus comprobaciones de estado el 2026-12-03; no se inspeccionó directamente la salud interna del clúster. Los tres nodos comparten un host y no ofrecen alta disponibilidad ante la pérdida de este.

La configuración [`rabbitmq/docker-compose.yml`](rabbitmq/docker-compose.yml) de EV3 tiene el mismo SHA-256 que la del checkout EV2 desde el que Docker identifica los contenedores actuales. Los tres contenedores están `running/healthy`; el Compose EV3 también pasa `docker compose config -q`. Se confirma equivalencia de definición/topología sin reiniciar contenedores ni alterar volúmenes.

## Estado AWS y endpoints

Validación de solo lectura: 2026-12-03, cuenta `370935937254`, región `us-east-1` (STS). El despliegue base se aplicó el 2026-12-02 con **56 recursos creados, 0 modificados y 0 destruidos**.

| Recurso | Estado verificado |
|---|---|
| Cognito | User Pool y cliente SPA público activos; login con cuentas existentes de solicitante y aprobador reportado por el estudiante el 2026-12-02; scopes diferenciados |
| API Gateway | HTTP API operativo; rutas protegidas con JWT y scopes; `GET /solicitudes/mias` sin token devuelve **401** |
| VPC Link / ALB | ALB interno; target del backend **healthy** en `/actuator/health` |
| ECS | Cuatro servicios `ACTIVE`, cada uno con 1 tarea `RUNNING`; target del ALB `healthy` |
| RDS PostgreSQL | `available`, base `pedidos360`, **no público**, single-AZ; no se consultaron las filas de solicitudes |
| RabbitMQ | EC2 interna `running`, comprobaciones de instancia `ok`; ACK de consumidores en CloudWatch para el flujo del 2026-12-02; inspección directa del estado de nodos no disponible |
| Amplify | Rama `main`, despliegue manual completado; build Angular servido por HTTPS |
| Kafka EV3 | Solo local; no se desplegó Kafka, Kafka UI, Kafka Admin ni Analytics/Metrics en AWS |

URLs verificadas:

- Frontend: <https://main.dtxusjagr41he.amplifyapp.com/>
- API Gateway: <https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com>
- Cognito Hosted UI: <https://dsy1107-romo3219801-us-east-1-jmqfzup0u.auth.us-east-1.amazoncognito.com>
- `GET /solicitudes/mias` sin JWT: **401**; preflight CORS desde Amplify: **204** con el origen correcto.
- `/` y `/config.json` de Amplify responden **200**. La configuración pública del cliente Cognito y API está en `frontend/public/config.json`; no contiene client secret.

La instancia RabbitMQ falló inicialmente porque el script cloud-init comenzaba con espacios antes del shebang. También se detectó que montar su configuración desde `/tmp` impedía recuperar los contenedores tras un stop/start. Se corrigió el shebang, se trasladó su configuración a `/etc/pedidos360/rabbitmq/rabbitmq.conf` y se aplicaron dos actualizaciones in-place (0 altas, 0 destrucciones). El bootstrap SSM volvió a levantar el clúster usando los volúmenes existentes. No se abrió AMQP a Internet ni se eliminaron volúmenes.

El estudiante informó que el 2026-12-02 inició sesión en Cognito como solicitante y aprobador, comprobó scopes `read`, `write` y `approve`, creó dos solicitudes sintéticas, verificó fechas incorrectas y volvió a consultar los estados ID 1 `APROBADA` e ID 2 `RECHAZADA` desde la aplicación. Esto acredita persistencia mediante el flujo funcional, no mediante SQL directo. El 2026-12-03, desde una sesión Cognito solicitante, `GET /solicitudes/pendientes` devolvió HTTP **403 Forbidden**; la captura no expuso el JWT. CloudWatch corrobora el ACK documental de la ID 1 y la ausencia de evento documental de la ID 2. No se consultaron directamente las filas RDS: AWS STS confirma la cuenta autorizada, Session Manager Plugin 1.2.896.0 está instalado y el host SSM figura `Online`, pero la regla de entrada RDS para 5432 permite un security group distinto del host y no hay una regla CIDR aplicable. No se abrió túnel ni se modificaron permisos o security groups; RDS sigue privado. El backend cloud usa las cuatro imágenes EV2 publicadas desde `8370645abd3afd36ea0444c36275dc354b758e12`; no representa el código EV3 local. Kafka cloud está deshabilitado (`KAFKA_ENABLED=false`).

### Imágenes ECR y estado Terraform

Los cuatro repositorios ECR y task definitions coinciden por digest. Los tags del commit `8370645abd3afd36ea0444c36275dc354b758e12` y `latest` apuntan a:

| ECR | Digest SHA-256 |
|---|---|
| `dsy1107-romo3219801-backend` | `61cd3e3331ffbf1b9ff5226555df826b981f60a50577862c987a5dae531a27f0` |
| `dsy1107-romo3219801-notificaciones` | `bd1f7413fac15dd51a20967f601b4863724942403ae3eeca87ee1f697e5fe886` |
| `dsy1107-romo3219801-documentos` | `b919938c036e14d13766068554d5d5fe71a6b4bacab59fd1615e08c1667fe78e` |
| `dsy1107-romo3219801-rabbit-admin` | `873e078122c733e0bb77c76f2012c258a31c455404037da308990724a6161424` |

El state vigente y su respaldo están fuera de Git, en almacenamiento privado; el state EV2 antiguo no se copió. Un clon limpio no contiene el state aplicado: restaurar el respaldo autorizado en `terraform/recovery-block008` antes de planificar. Si no se dispone de ese respaldo, detenerse y preparar importación revisada de los recursos existentes; un state vacío podría proponer duplicarlos. Mantener fuera de Git state, planes, tfvars privados, credenciales y ZIP de Lambda.

```powershell
$account = aws sts get-caller-identity --query Account --output text
if ($LASTEXITCODE -ne 0 -or $account -ne "370935937254") { throw "Cuenta AWS incorrecta" }
Set-Location terraform\recovery-block008
terraform init -lockfile=readonly
terraform fmt -check -recursive
terraform validate
terraform plan -lock=true
```

Revisar siempre la cuenta y cada acción antes de cualquier apply. No ejecutar `destroy` como parte de esta validación.

### Reproducir el despliegue de Angular

`frontend/public/config.json` contiene valores públicos de este entorno. Para otro entorno, ajustar únicamente URL, client ID y redirect URI autorizados; no añadir secretos. La rama Amplify `main` tiene builds automáticos desactivados. Desde PowerShell:

```powershell
Set-Location frontend
npm ci
npm run build
$appId = "dtxusjagr41he"
$branch = "main"
$zip = Join-Path $env:TEMP "pedidos360-frontend.zip"
Compress-Archive -Path "dist\frontend\browser\*" -DestinationPath $zip -Force
$deployment = aws amplify create-deployment --app-id $appId --branch-name $branch --region us-east-1 --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw "No se pudo crear el despliegue Amplify" }
$uploadCode = curl.exe --silent --show-error --request PUT --upload-file $zip $deployment.zipUploadUrl --output NUL --write-out "%{http_code}"
if ($LASTEXITCODE -ne 0 -or $uploadCode -ne "200") { throw "Falló la carga del paquete Amplify" }
aws amplify start-deployment --app-id $appId --branch-name $branch --job-id $deployment.jobId --region us-east-1
if ($LASTEXITCODE -ne 0) { throw "No se pudo iniciar el despliegue Amplify" }
Remove-Item -LiteralPath $zip -Force
```

No imprimir ni registrar `zipUploadUrl`; es una URL temporal firmada. Confirmar el estado final del job con `aws amplify get-job`.

Después de la demostración, reducir tareas ECS a cero y detener la EC2 de RabbitMQ; RDS puede detenerse temporalmente (AWS la reinicia tras el límite del servicio). ALB, VPC Link, almacenamiento, ECR y otros componentes aún pueden generar cargos. No asumir que End Lab detiene todos los recursos. Estas medidas se documentan como opciones y no se ejecutaron; no se ejecutó `destroy`.

### Validaciones

El HTTP 403 ya fue comprobado el 2026-12-03 con una cuenta solicitante autenticada. Para reproducir la petición desde Chrome, con una sesión solicitante activa en la SPA de Amplify:

1. Abrir DevTools → **Console** en la SPA de Amplify y ejecutar:

   ```javascript
   fetch('https://rg1s7zzjuc.execute-api.us-east-1.amazonaws.com/solicitudes/pendientes', {
     headers: {
       Authorization: `Bearer ${JSON.parse(sessionStorage.getItem('DSY1107_tokens') || '{}').access_token}`
     }
   }).then(response => console.log('HTTP', response.status));
   ```

   El resultado confirmado fue **HTTP 403**. El comando solo imprime el estado; no imprimir, copiar ni compartir el token ni los headers de la solicitud.

La consulta SQL directa de las filas ID 1 e ID 2 no se realizó. RDS es privado y su regla de entrada no permite el security group del host SSM; no abrir RDS a Internet ni cambiar security groups para esta comprobación. El estado final visible en la aplicación acredita persistencia funcional, pero no sustituye una inspección SQL.

## Estructura principal

| Ruta | Contenido |
|---|---|
| `backend/` | API Spring Boot, entidades/repositorios PostgreSQL, seguridad y productores RabbitMQ/Kafka |
| `frontend/` | Aplicación Angular y configuración runtime |
| `microservices/` | Notificaciones, documentos, Rabbit Admin, Analytics, Metrics y Kafka Admin |
| `rabbitmq/` | Docker Compose, configuración de nodos y ejemplo de entorno local |
| `kafka/` | Docker Compose, inicialización de topics y pruebas E2E |
| `terraform/recovery-block008/` | Copia aislada Terraform para recuperación AWS; state local no versionado |
| `.github/workflows/` | Workflows de compilación y despliegues manuales |
| `README-EV3.md` | Diseño y evidencias históricas de los componentes Kafka EV3 |
| `README-EFT.md` | Topología Kafka EFT aislada, comandos y validador del clúster |


