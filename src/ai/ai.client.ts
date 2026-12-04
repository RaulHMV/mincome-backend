import { InvokeCommand, type LambdaClient } from '@aws-sdk/client-lambda';
import { HttpStatus, Logger } from '@nestjs/common';
import { randomUUID } from 'node:crypto';
import { AiTimeoutError, AiUnavailableError } from '../common/errors/api-error';
import type { AiConfig } from '../config/app-config';
import {
  aiChatResponseSchema,
  lambdaHttpResponseSchema,
  type AiChatRequest,
  type AiChatResponse,
} from './ai-chat.schema';

export const AI_CHAT_PATH = '/v1/chat';
export const USER_AUTHORIZATION_HEADER = 'x-user-authorization';
export const INTERNAL_API_KEY_HEADER = 'x-internal-api-key';

export type LambdaInvoker = Pick<LambdaClient, 'send'>;

interface HttpReply {
  statusCode: number;
  body: string;
}

/**
 * El cliente del API de IA (mincome-ai-wrapper, contrato "AI API"). Manda el
 * token del usuario en `x-user-authorization` para que la IA consulte el API
 * público del backend a su nombre; nunca le pasa identidad en el body.
 *
 * Toda falla sale como `AiUnavailableError` (502, 503 sin configurar, 504 por
 * tiempo) para que quien llama devuelva la consulta reservada.
 */
export class AiClient {
  private readonly logger = new Logger(AiClient.name);

  constructor(
    private readonly config: AiConfig,
    private readonly internalApiKey: string | null,
    private readonly lambda: LambdaInvoker | null,
    private readonly fetchFn: typeof fetch = fetch,
  ) {}

  isConfigured(): boolean {
    return this.config.transport === 'lambda'
      ? Boolean(this.config.functionArn && this.lambda)
      : Boolean(this.config.apiUrl);
  }

  async chat(
    request: AiChatRequest,
    userAuthorization: string,
  ): Promise<AiChatResponse> {
    if (!this.isConfigured()) {
      throw new AiUnavailableError(
        HttpStatus.SERVICE_UNAVAILABLE,
        'Piggy todavía no está disponible en este ambiente.',
      );
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.config.timeoutMs);
    try {
      const reply =
        this.config.transport === 'lambda'
          ? await this.invokeLambda(request, userAuthorization, controller)
          : await this.postHttp(request, userAuthorization, controller);
      return this.parseReply(reply);
    } catch (error) {
      if (error instanceof AiUnavailableError) {
        throw error;
      }
      if (controller.signal.aborted) {
        this.logger.warn(
          `AI call timed out after ${this.config.timeoutMs} ms (${this.config.transport})`,
        );
        throw new AiTimeoutError();
      }
      this.logger.error(
        `AI call failed (${this.config.transport}): ${error instanceof Error ? error.message : String(error)}`,
        error instanceof Error ? error.stack : undefined,
      );
      throw new AiUnavailableError();
    } finally {
      clearTimeout(timer);
    }
  }

  private async invokeLambda(
    request: AiChatRequest,
    userAuthorization: string,
    controller: AbortController,
  ): Promise<HttpReply> {
    const result = await this.lambda!.send(
      new InvokeCommand({
        FunctionName: this.config.functionArn!,
        InvocationType: 'RequestResponse',
        Payload: Buffer.from(
          JSON.stringify(httpApiEventFor(request, userAuthorization)),
        ),
      }),
      { abortSignal: controller.signal },
    );
    const payload = Buffer.from(result.Payload ?? []).toString('utf8');
    if (result.FunctionError) {
      this.logger.error(
        `AI Lambda failed (${result.FunctionError}): ${payload.slice(0, 1000)}`,
      );
      throw new AiUnavailableError();
    }
    const parsed = lambdaHttpResponseSchema.safeParse(JSON.parse(payload));
    if (!parsed.success) {
      throw new Error(
        'AI Lambda returned something that is not an HTTP response',
      );
    }
    const { statusCode, body = '', isBase64Encoded } = parsed.data;
    return {
      statusCode,
      body: isBase64Encoded
        ? Buffer.from(body, 'base64').toString('utf8')
        : body,
    };
  }

  private async postHttp(
    request: AiChatRequest,
    userAuthorization: string,
    controller: AbortController,
  ): Promise<HttpReply> {
    const headers: Record<string, string> = {
      'content-type': 'application/json',
      accept: 'application/json',
      [USER_AUTHORIZATION_HEADER]: userAuthorization,
    };
    if (this.internalApiKey) {
      headers[INTERNAL_API_KEY_HEADER] = this.internalApiKey;
    }
    const response = await this.fetchFn(
      `${this.config.apiUrl}${AI_CHAT_PATH}`,
      {
        method: 'POST',
        headers,
        body: JSON.stringify(request),
        signal: controller.signal,
      },
    );
    return { statusCode: response.status, body: await response.text() };
  }

  private parseReply({ statusCode, body }: HttpReply): AiChatResponse {
    if (statusCode === 200) {
      const parsed = aiChatResponseSchema.safeParse(JSON.parse(body));
      if (parsed.success) {
        return parsed.data;
      }
      this.logger.error(
        `AI response does not match the contract: ${parsed.error.message}`,
      );
      throw new AiUnavailableError();
    }
    this.logger.error(
      `AI answered ${statusCode}: ${errorCodeOf(body) ?? body.slice(0, 300)}`,
    );
    if (statusCode === 504) {
      throw new AiTimeoutError();
    }
    throw new AiUnavailableError();
  }
}

/** El `error.code` del sobre de error del API de IA, si viene. */
function errorCodeOf(body: string): string | null {
  try {
    const code = (JSON.parse(body) as { error?: { code?: unknown } }).error
      ?.code;
    return typeof code === 'string' ? code : null;
  } catch {
    return null;
  }
}

/**
 * Un evento de API Gateway HTTP API (payload 2.0), que `@codegenie/serverless-express`
 * de la Lambda de IA enruta a su app de Nest como si viniera por API Gateway.
 */
export function httpApiEventFor(
  request: AiChatRequest,
  userAuthorization: string,
  now = new Date(),
) {
  return {
    version: '2.0',
    routeKey: '$default',
    rawPath: AI_CHAT_PATH,
    rawQueryString: '',
    headers: {
      'content-type': 'application/json',
      accept: 'application/json',
      [USER_AUTHORIZATION_HEADER]: userAuthorization,
    },
    requestContext: {
      http: {
        method: 'POST',
        path: AI_CHAT_PATH,
        protocol: 'HTTP/1.1',
        sourceIp: '127.0.0.1',
        userAgent: 'mincome-backend',
      },
      requestId: randomUUID(),
      stage: '$default',
      routeKey: '$default',
      time: now.toISOString(),
      timeEpoch: now.getTime(),
    },
    body: JSON.stringify(request),
    isBase64Encoded: false,
  };
}
