# Despliegue en AWS

El backend corre en **una Lambda** detrás de **API Gateway HTTP API**, dentro de la VPC, y llega a **RDS PostgreSQL** por **RDS Proxy**. La misma Lambda atiende el trigger *Post confirmation* de Cognito y el proceso diario de EventBridge Scheduler.

```text
Front ──JWT──▶ API Gateway ──▶ Lambda mincome-backend (alias live) ──IAM──▶ RDS Proxy ──▶ RDS
                 │  · /api/v1/* con autorizador JWT de Cognito    (VPC, sin NAT)
                 │  · /api/v1/health sin autorización                   │
                 │                                                      └─ POST /chat: lambda:InvokeFunction
                 │                                                         por el VPC endpoint de Lambda
                 │                                                         ──▶ Lambda mincome-ai-wrapper
Cognito ──Post confirmation──▶ Lambda
EventBridge Scheduler ──{"job":"daily"}──▶ Lambda
CodeDeploy (hook PreTraffic) ──{"job":"migrate"}──▶ versión nueva, antes de recibir tráfico
```

| Pieza | Dónde vive |
|---|---|
| VPC, RDS, RDS Proxy, Cognito, VPC endpoint de Lambda, rol de la Lambda de IA, roles de despliegue | [`terraform/`](../terraform/README.md) |
| Lambda, API Gateway, Scheduler, alarmas, hook de migraciones | [`template.yaml`](../template.yaml) (AWS SAM) |
| Despliegue | [`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml), con OIDC |
| Pruebas, incluido el paquete de la Lambda | [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) |

## El paquete de la Lambda

`sam build` corre el [`Makefile`](../Makefile): `nest build` y después [`scripts/bundle-lambda.mjs`](../scripts/bundle-lambda.mjs) (esbuild). A AWS solo sube:

| Archivo | Tamaño aprox. |
|---|---|
| `lambda.js`: el código de la app y solo lo que usa de sus dependencias (incluido `@aws-sdk/client-lambda`), minificado | 4.5 MB |
| `lambda.js.map`: para que los errores en CloudWatch digan archivo y línea del código fuente | 4.9 MB |
| `lambda.js.LEGAL.txt`: las licencias de las dependencias | 7 KB |

Unos **2.4 MB en zip**. No sube `node_modules` (289 MB con las devDependencies), `src/`, `test/` ni los `.ts`. Se empaqueta la salida de `nest build` y no los `.ts` porque esbuild no emite la metadata de los decoradores que la inyección de dependencias de Nest necesita.

`npm run test:lambda-bundle` corre las e2e de la Lambda contra ese archivo, copiado a una carpeta sin `node_modules` como `/var/task` en AWS. Así, si al paquete le falta algo, falla en CI y no en producción. CI lo corre en cada PR.

## Primera vez

1. **Infraestructura y variables de GitHub**: sigue [`terraform/README.md`](../terraform/README.md). Ahí están el bootstrap (incluido el rol `mincome-backend-deploy` que asume este repo por OIDC desde el ambiente `production`) y la plataforma (VPC, RDS y RDS Proxy, Cognito, la llave de idempotencia en Secrets Manager, el VPC endpoint de Lambda, la Lambda de IA). De [`deploy/production.env`](../deploy/production.env) solo hay que llenar `AWS_ACCOUNT_ID`: lo demás se deriva de la cuenta o lo publica Terraform en SSM Parameter Store (`/mincome/production/*`) y el workflow lo lee de ahí; una variable del ambiente `production` con el mismo nombre gana. Estas son las que lee [`deploy.yml`](../.github/workflows/deploy.yml) y el parámetro de [`template.yaml`](../template.yaml) que llenan:

   | Variable | Parámetro |
   |---|---|
   | `PRIVATE_SUBNET_IDS`, `LAMBDA_SECURITY_GROUP_ID` | `PrivateSubnetIds`, `LambdaSecurityGroupId` |
   | `DATABASE_PROXY_ENDPOINT`, `DATABASE_PROXY_RESOURCE_ID` | `DatabaseProxyEndpoint`, `DatabaseProxyResourceId` |
   | `DATABASE_USER` | `DatabaseUser`: la usuaria con la que la Lambda pide el token IAM (terraform usa la maestra, `mincome_admin`). Vacía usa `mincome_admin` |
   | `COGNITO_USER_POOL_ID`, `COGNITO_CLIENT_IDS` | `CognitoUserPoolId`, `CognitoClientIds` |
   | `WEB_APP_ORIGIN` | `WebAppOrigin` |
   | `AI_FUNCTION_ARN` | `AiFunctionArn`: la Lambda de `mincome-ai-wrapper` que invoca `POST /chat`. Vacía, el chat responde 503 `ai_unavailable` |
   | `AI_WRAPPER_ROLE_ARN` | `AiWrapperRoleArn`: único rol aceptado en `/internal/*`; vacía las deja cerradas |
   | `IDEMPOTENCY_KEYS_SECRET_ARN` | `IdempotencyKeysSecretArn` |
   | `ALARM_EMAIL` | `AlarmEmail` (opcional) |

   La llave de idempotencia cifra las respuestas guardadas por `Idempotency-Key`. Para rotarla, pon la nueva primero y la anterior después, separadas por coma; cuando pasen 24 horas (lo que dura una llave), quita la anterior.
2. **Desplegar**: Actions → Deploy → Run workflow. El backend va antes que `mincome-ai-wrapper`: solo invoca la IA al atender un `POST /chat`.
3. **Trigger de Cognito**: en el user pool, pon como *Post confirmation* la salida `BackendFunctionAliasArn`. Hazlo desde la consola o desde la infraestructura que maneja el pool. Con `aws cognito-idp update-user-pool`, todo lo que no mandes vuelve a su valor por omisión.

## Cómo llega el chat a la IA

El front solo habla con el backend. `POST /api/v1/chat` revisa premium, aparta una consulta de la cuota del mes (`cuotas_ia`), arma el historial de la conversación e **invoca la Lambda de `mincome-ai-wrapper`** con `@aws-sdk/client-lambda` (`InvokeCommand`, `RequestResponse`). La invocación sale de la VPC por el **VPC endpoint de Lambda** que crea terraform (no hay NAT) y el rol del backend solo tiene `lambda:InvokeFunction` sobre `AiFunctionArn`.

El payload es un evento de API Gateway HTTP API 2.0 para `POST /v1/chat`, con el `Authorization` del usuario en `x-user-authorization`: la IA lo usa para leer los datos del usuario en este mismo API. Si la IA contesta, se guardan en una transacción los dos mensajes (`mensajes_chat`), la conversación y los tokens. Si algo falla (IA caída, `FunctionError`, respuesta que no cumple el contrato, más de `AI_TIMEOUT_MS`, conversación ajena), se devuelve la consulta apartada y no se guarda nada.

| Variable de la Lambda | Valor |
|---|---|
| `AI_TRANSPORT` | `lambda` en AWS. En local, `http`: `POST {AI_API_URL}/v1/chat` con `x-internal-api-key: INTERNAL_API_KEY` |
| `AI_FUNCTION_ARN` | Parámetro `AiFunctionArn` |
| `AI_TIMEOUT_MS` | 25000 por omisión (máx. 28000): API Gateway corta a los 30 s |

Errores: `ai_unavailable` con 503 (IA sin configurar), 502 (falló o respondió algo inválido) o 504 (no respondió a tiempo); `premium_required` 403; `quota_exceeded` 429.

## Endpoints

Además de los anteriores, todos bajo `/api/v1` y con el JWT de Cognito:

| Ruta | Qué hace |
|---|---|
| `POST /chat` | Solo premium. Cuerpo `{ content, conversationId }`: `content` de 1 a 2000 caracteres; con `conversationId` en `null` o ausente se abre una conversación nueva. Responde `{ conversationId, message: { id, role, content, createdAt }, blocks: [{ type, data }], aiUsage: { period, queriesUsed, tokensUsed } }`. `blocks` son los datos que el front pinta como tablas y gráficas: llegan tal cual de la IA (`[]` si no manda) y no se guardan |
| `GET /conversations`, `GET /conversations/:id`, `DELETE /conversations/:id` | Historial del chat (premium); ver el README |
| `GET /balances/summary?date` | `{ date, freeBalance, creditUsed, pocketsBalance, netWorth }` al día `date` (hoy en la zona del usuario si no se manda) |
| `GET /transactions?page&pageSize&from&to&type&categoryId&accountId&cardId&search` | `Page<Transaction>`, del más reciente al más viejo. `search` busca en concepto, comercio y notas |

## Cada despliegue

1. `sam build` arma el paquete y `sam deploy` publica una versión nueva de la Lambda.
2. CodeDeploy corre el hook *PreTraffic* (`MigrationsHookFunction`). El hook invoca **la versión nueva** con `{"job": "migrate"}` mientras el tráfico sigue en la anterior.
3. Si las migraciones pasan, el alias `live` se mueve a la versión nueva. Si fallan, o si `BackendErrorsAlarm` o `Api5xxAlarm` suenan durante el despliegue, CodeDeploy deja el alias donde estaba.
4. El workflow vuelve a pedir las migraciones (no hace nada si ya están; el primer despliegue no pasa por CodeDeploy) y prueba `GET /api/v1/health`.

Como la versión anterior sigue atendiendo mientras corren las migraciones, cada migración debe ser compatible con el código anterior. Agrega columnas o tablas en un despliegue y quita lo viejo en otro, después.

Para regresar a la versión anterior sin desplegar: `aws lambda update-alias --function-name <BackendFunctionName> --name live --function-version <versión>`.

## Buenas prácticas por servicio

### Lambda

| Práctica | Cómo |
|---|---|
| Paquete mínimo | esbuild con tree-shaking y minificado: ~2.4 MB en zip (arriba) |
| Graviton | `arm64`: más barato por milisegundo que x86 |
| Arranque en frío una vez | La app de Nest y el pool se arman fuera del handler y se reutilizan entre invocaciones (`src/lambda.ts`) |
| Pool chico | 2 conexiones por instancia, sin mínimo: cada instancia atiende una petición a la vez y RDS Proxy reparte. Las e2e pasan con 1 |
| Sin contraseñas | Token IAM para RDS Proxy (`DB_IAM_AUTH`); el rol solo tiene `rds-db:connect` sobre `DatabaseUser` y `lambda:InvokeFunction` sobre la Lambda de IA |
| Versiones y alias | `AutoPublishAlias: live`: API Gateway, Cognito y Scheduler apuntan al alias, y regresar es mover el alias |
| Despliegue seguro | CodeDeploy con hook de migraciones y rollback automático por alarmas |
| Logs | Una línea JSON por log (Nest), grupo con retención de 30 días. Formato `Text`: el filtro por nivel del formato `JSON` de Lambda no entiende los niveles de Nest |
| Trazas | X-Ray activo; source maps con `NODE_OPTIONS=--enable-source-maps` |
| Concurrencia | `ReservedConcurrency` (parámetro) pone un tope para proteger la base. Por omisión no reserva, porque las cuentas nuevas solo tienen 10 en total |
| Sin URL pública propia | Sin Function URL: solo se entra por API Gateway |

### API Gateway (HTTP API)

| Práctica | Cómo |
|---|---|
| Autenticación en la orilla | Autorizador JWT de Cognito por omisión (issuer y audiencias = app clients) |
| Rutas internas | `/api/v1/internal/*` con IAM; la Lambda además revisa que quien firma sea `AiWrapperRoleArn`. El chat ya no pasa por aquí: el backend invoca la IA directamente |
| CORS sin invocar la Lambda | Un método por ruta (no `ANY`), así API Gateway contesta el preflight `OPTIONS` sin pasar por el autorizador. Orígenes, headers y `MaxAge` explícitos |
| Throttling | 50 req/s sostenidas y ráfagas de 100 (parámetros) |
| Access logs | JSON con id, ruta, estado y latencias; sin correo ni claims |

### RDS y RDS Proxy (`terraform/`)

| Práctica | Cómo |
|---|---|
| Red privada | Sin acceso público. Security groups encadenados: Lambda → proxy → base; los CIDR solo para administrar |
| TLS | El proxy exige TLS y la app verifica el certificado (los de RDS Proxy son de ACM, que Node ya reconoce) |
| Mínimo privilegio | Ver [`terraform/README.md`](../terraform/README.md): qué usuaria usa la Lambda (`DatabaseUser`) y quién lee su contraseña |
| Protección | `deletion_protection` y snapshot final por omisión; backups de 7 días; almacenamiento cifrado |
| Logs | Exportados a CloudWatch con retención, en vez de grupos que crecen sin fin |
| Alta disponibilidad | `database_multi_az` (apagado por costo; recomendado en producción) |

### Cognito

| Práctica | Cómo |
|---|---|
| Verificar el token una vez | Lo hace API Gateway. La Lambda vuelve a revisar, sin criptografía, issuer, app client y vencimiento (`src/auth/cognito-claims.ts`); sin autorizador responde 401 |
| Trigger acotado | El permiso de invocación solo vale para este user pool (`SourceArn` y `SourceAccount`) |
| No bloquear el alta | Si el trigger falla, lo registra y deja confirmar; `GET /me` crea al usuario después |

### EventBridge Scheduler

| Práctica | Cómo |
|---|---|
| Zona horaria explícita | `cron(15 0 * * ? *)` en `America/Mexico_City` |
| Reintentos y DLQ | 2 reintentos en una hora; si fallan, el evento queda en SQS y suena `DailyJobFailedAlarm` |
| Idempotente | Repetir el proceso no duplica movimientos (índice único por plantilla y fecha) |

### Secretos, IAM y CI/CD

| Práctica | Cómo |
|---|---|
| Sin llaves de AWS en GitHub | OIDC con un rol que solo asume este repo desde `production` |
| Acciones fijadas | Por commit, no por etiqueta (una etiqueta se puede mover) |
| Sin inyección en el shell | Las variables de GitHub pasan por `env:`, no dentro de `run:` |
| Secretos | La llave de idempotencia viene de Secrets Manager. Se resuelve al desplegar y queda cifrada con KMS en la configuración de la Lambda |
| Alarmas | Errores y throttles de la Lambda, 5xx del API y DLQ del proceso diario, a un tema SNS cifrado |

## Pendiente o a decidir

- **Secretos en tiempo de ejecución.** Leer la llave de idempotencia desde Secrets Manager al arrancar, en vez de ponerla en la configuración, necesita un VPC endpoint de Secrets Manager (unos US$7 al mes por zona).
- **NestJS Observe** no puede reportar desde la VPC sin salida a internet. Está apagado mientras no haya `OBSERVE_APP_KEY` y `OBSERVE_APP_SECRET`.
- **Dominio propio** para el API (`api.mincome.mx`) con un certificado de ACM. Después se puede apagar el endpoint `execute-api`.
- **Estado de Terraform** en S3 cifrado con bloqueo (ver `terraform/README.md`).
- **Despliegue gradual** (`Canary10Percent5Minutes`) en vez de `AllAtOnce` cuando haya tráfico real.
