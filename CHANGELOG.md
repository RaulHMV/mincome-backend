# Changelog

Todos los cambios importantes de este proyecto se anotan aquí, con el formato de [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) y [versionado semántico](https://semver.org/lang/es/).

## [Sin publicar]

### Agregado

- Esquema completo en migraciones de TypeORM escritas a mano: el diccionario de datos más los cambios de requerimientos-backend.md §2 (cuentas, traspasos, datos de tarjetas, reglas de recurrencia, vigencia de presupuestos, zona horaria, términos, hora del movimiento, notificaciones leídas, integridad, índices y búsqueda sin acentos) y los catálogos de planes y categorías.
- Autenticación con Cognito: el usuario se crea en su primer `GET /me` o con el trigger *Post confirmation*, y el plan sale del grupo `normal` o `premium`.
- `GET` y `PATCH /me`, `GET /plans`, y `GET`, `POST` y `PATCH /categories`.
- Cuentas de efectivo, débito y crédito, con saldos calculados y patrimonio neto (D1, D2).
- Mis Tarjetas: alta, edición y baja (D16), crédito usado y disponible, fechas de corte y de pago, pago para no generar intereses y el pago de tarjeta como traspaso.
- Presupuestos por mes con vigencia, porcentaje truncado y alerta al cruzar el umbral (D4).
- Transacciones con `?dryRun=true`, validación de saldo disponible (D14) y sin fechas futuras.
- Recurrentes que se registran solas (D5), al crearlas y en el proceso diario.
- Apartados: abonos, retiros, liberación (D7) y tope de 10 activos.
- `GET /movements` con filtros, búsqueda sin acentos y totales.
- `GET /dashboard`, `GET /calendar` y `GET /balance-projections` con la fórmula corregida de §3.8.
- `GET` y `PATCH /alerts`, con las leídas guardadas en `notificaciones`.
- Historial de Piggy (`/conversations`, solo premium) y las rutas internas de turnos para mincome-ai-wrapper, con cuota por consultas y tokens.
- `Idempotency-Key` obligatoria en los POST que mueven dinero, con las respuestas guardadas en PostgreSQL y cifradas.
- Handler de Lambda para API Gateway, Cognito, el proceso diario y las migraciones, empaquetado con esbuild (~2 MB en zip).
- Plantilla de AWS SAM, RDS Proxy y usuaria de la app en Terraform, CI y despliegue con OIDC (docs/despliegue.md).
- Pruebas unitarias de los cálculos, e2e de cada endpoint y escenarios de falla cercanos a producción.
- `POST /chat` regresa `blocks`: los datos de la IA que el front pinta como tablas y gráficas.

### Cambiado

- La llave que firma el APK de Android la genera Terraform y la guarda en Secrets Manager; el rol de deploy del front puede leerla.
- El front se hospeda en la cuenta nueva: bucket S3 privado detrás de CloudFront con HTTPS (`terraform/frontend.tf`) y un rol `mincome-frontend-deploy` para su workflow. Su URL entra sola al CORS del API.
- Cognito: MFA opcional con app autenticadora (TOTP) y dispositivos recordados, que el usuario elige recordar y que ya no piden el código. El CORS del API permite `http://localhost:5173` (Vite en desarrollo).
- Las Lambdas (backend y wrapper de IA), el HTTP API, el proceso diario y las alarmas pasan de SAM/CloudFormation a Terraform. Los workflows Deploy solo suben el código, publican una versión, corren las migraciones con ella y mueven el alias `live`; sus roles ya no tienen permisos de CloudFormation.
- El esquema ya no vive en `terraform/tables.tf`: pasó a migraciones.
- Los planes se llaman `normal` y `premium`, igual que los grupos de Cognito.
- Un JSON mal formado responde `422 validation_error`, como cualquier body inválido.
- `POST /chat` cambia de formato: recibe `{ content, conversationId }` (antes `message`) y responde con `message`, el mensaje guardado de Piggy, en lugar de `answer`, `strategy` y `toolsUsed`.
- El tope mensual de premium sube de 200,000 a 600,000 tokens.
