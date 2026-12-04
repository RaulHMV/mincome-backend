# Colección de Insomnia

`mincome-backend.json` es un export v4 de Insomnia con todas las rutas y dos ambientes:
**Producción** (URLs reales en AWS) y **Local**.

## Importar

1. Insomnia → **Import** (o *Create → Import*) → **From File** → elige `mincome-backend.json`.
2. Arriba a la izquierda elige el ambiente **Producción**.
3. *Manage Environments → Base Environment*: pon tu `email` y `password` de Mincome.
4. Corre **0. Auth (Cognito) → Login**. Las demás peticiones toman el
   `access_token` de esa respuesta solas (y la repiten cuando vence, 1 h).

¿No tienes usuario? Corre *Crear cuenta* y luego *Confirmar cuenta* con el código
que llega al correo (o regístrate en el frontend).

## Notas

- Producción: `https://an3dxsmrt0.execute-api.us-east-2.amazonaws.com/api/v1`.
- Los `POST` que mueven dinero (gasto, pago de tarjeta, depósito a apartado)
  mandan `Idempotency-Key` con un UUID nuevo en cada envío. Con `?dryRun=true`
  solo calculan el efecto, sin guardar.
- Los ids (`account_id`, `card_id`, `pocket_id`, `category_id`, ...) están en el
  Base Environment; cópialos de las respuestas de *Listar*.
- *Preguntar al asistente* llama al wrapper de IA, que necesita la llave de OpenAI.