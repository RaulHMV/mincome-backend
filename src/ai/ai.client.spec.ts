import { InvokeCommand } from '@aws-sdk/client-lambda';
import { Logger } from '@nestjs/common';
import { ApiError, AiTimeoutError } from '../common/errors/api-error';
import type { AiConfig } from '../config/app-config';
import { AiClient, type LambdaInvoker } from './ai.client';

const ARN = 'arn:aws:lambda:us-east-1:123456789012:function:mincome-ai:live';
const AUTH = 'Bearer user-access-token';
const REQUEST = {
  message: '¿Cuánto tengo?',
  history: [{ role: 'user' as const, content: 'Hola' }],
  timeZone: 'America/Mexico_City',
  today: '2026-11-26',
};
const REPLY = {
  answer: 'Tienes $1,000.00 de saldo libre.',
  strategy: 'get_balance',
  toolsUsed: ['get_balance'],
  blocks: [
    {
      type: 'table',
      data: { columns: ['Cuenta', 'Saldo'], rows: [['Nómina', 1000]] },
    },
  ],
  usage: { inputTokens: 120, outputTokens: 30 },
};

function lambdaConfig(changes: Partial<AiConfig> = {}): AiConfig {
  return {
    transport: 'lambda',
    functionArn: ARN,
    apiUrl: null,
    timeoutMs: 25_000,
    ...changes,
  };
}

function payloadOf(value: unknown): Uint8Array {
  return Buffer.from(JSON.stringify(value));
}

function lambdaReturning(result: {
  Payload?: Uint8Array;
  FunctionError?: string;
}) {
  const send = jest.fn().mockResolvedValue(result);
  return { send, client: { send } as unknown as LambdaInvoker };
}

function httpReply(statusCode: number, body: unknown) {
  return {
    Payload: payloadOf({
      statusCode,
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
      isBase64Encoded: false,
    }),
  };
}

async function statusOf(promise: Promise<unknown>): Promise<number> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof ApiError) {
      return error.getStatus();
    }
    throw error;
  }
  throw new Error('Expected the call to fail');
}

describe('AiClient', () => {
  beforeAll(() => {
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterAll(() => jest.restoreAllMocks());

  describe('transporte lambda', () => {
    it('invoca la Lambda con un evento de HTTP API 2.0 y lee la respuesta', async () => {
      const { send, client } = lambdaReturning(httpReply(200, REPLY));
      const ai = new AiClient(lambdaConfig(), null, client);

      await expect(ai.chat(REQUEST, AUTH)).resolves.toEqual(REPLY);

      const [command, options] = send.mock.calls[0] as [
        InvokeCommand,
        { abortSignal: AbortSignal },
      ];
      expect(command).toBeInstanceOf(InvokeCommand);
      expect(command.input.FunctionName).toBe(ARN);
      expect(command.input.InvocationType).toBe('RequestResponse');
      expect(options.abortSignal).toBeInstanceOf(AbortSignal);
      const event = JSON.parse(
        Buffer.from(command.input.Payload as Uint8Array).toString('utf8'),
      );
      expect(event).toMatchObject({
        version: '2.0',
        routeKey: '$default',
        rawPath: '/v1/chat',
        rawQueryString: '',
        headers: {
          'content-type': 'application/json',
          'x-user-authorization': AUTH,
        },
        requestContext: {
          http: {
            method: 'POST',
            path: '/v1/chat',
            protocol: 'HTTP/1.1',
            sourceIp: '127.0.0.1',
            userAgent: 'mincome-backend',
          },
          stage: '$default',
          routeKey: '$default',
        },
        isBase64Encoded: false,
      });
      expect(typeof event.requestContext.requestId).toBe('string');
      expect(typeof event.requestContext.timeEpoch).toBe('number');
      expect(JSON.parse(event.body)).toEqual(REQUEST);
    });

    it('decodifica un body en base64 y completa toolsUsed', async () => {
      const { toolsUsed: _omitted, ...withoutTools } = REPLY;
      const { client } = lambdaReturning({
        Payload: payloadOf({
          statusCode: 200,
          body: Buffer.from(JSON.stringify(withoutTools)).toString('base64'),
          isBase64Encoded: true,
        }),
      });
      const ai = new AiClient(lambdaConfig(), null, client);
      await expect(ai.chat(REQUEST, AUTH)).resolves.toEqual({
        ...REPLY,
        toolsUsed: [],
      });
    });

    it('sin blocks los completa con []', async () => {
      const { blocks: _omitted, ...withoutBlocks } = REPLY;
      const { client } = lambdaReturning(httpReply(200, withoutBlocks));
      const ai = new AiClient(lambdaConfig(), null, client);
      await expect(ai.chat(REQUEST, AUTH)).resolves.toEqual({
        ...REPLY,
        blocks: [],
      });
    });

    it('deja pasar los data de los blocks sin validarlos', async () => {
      const blocks = [
        { type: 'chart', data: { series: [1, 2], nested: { any: true } } },
        { type: 'table', data: null },
        { type: 'text', data: 'hola' },
      ];
      const { client } = lambdaReturning(httpReply(200, { ...REPLY, blocks }));
      const ai = new AiClient(lambdaConfig(), null, client);
      await expect(ai.chat(REQUEST, AUTH)).resolves.toEqual({
        ...REPLY,
        blocks,
      });
    });

    it('FunctionError es 502 ai_unavailable', async () => {
      const { client } = lambdaReturning({
        FunctionError: 'Unhandled',
        Payload: payloadOf({ errorMessage: 'boom' }),
      });
      const ai = new AiClient(lambdaConfig(), null, client);
      await expect(statusOf(ai.chat(REQUEST, AUTH))).resolves.toBe(502);
    });

    it('un error del API de IA es 502, y su 504 es 504', async () => {
      const failing = new AiClient(
        lambdaConfig(),
        null,
        lambdaReturning(httpReply(502, { error: { code: 'upstream_error' } }))
          .client,
      );
      await expect(statusOf(failing.chat(REQUEST, AUTH))).resolves.toBe(502);

      const slow = new AiClient(
        lambdaConfig(),
        null,
        lambdaReturning(httpReply(504, { error: { code: 'timeout' } })).client,
      );
      await expect(slow.chat(REQUEST, AUTH)).rejects.toBeInstanceOf(
        AiTimeoutError,
      );
    });

    it('una respuesta fuera del contrato es 502', async () => {
      const { client } = lambdaReturning(httpReply(200, { answer: '' }));
      const ai = new AiClient(lambdaConfig(), null, client);
      await expect(statusOf(ai.chat(REQUEST, AUTH))).resolves.toBe(502);
    });

    it('si tarda más de timeoutMs, aborta y responde 504', async () => {
      const send = jest.fn(
        (_command: unknown, { abortSignal }: { abortSignal: AbortSignal }) =>
          new Promise((_resolve, reject) =>
            abortSignal.addEventListener('abort', () =>
              reject(new Error('Request aborted')),
            ),
          ),
      );
      const ai = new AiClient(lambdaConfig({ timeoutMs: 10 }), null, {
        send,
      } as unknown as LambdaInvoker);
      await expect(ai.chat(REQUEST, AUTH)).rejects.toBeInstanceOf(
        AiTimeoutError,
      );
    });

    it('sin AI_FUNCTION_ARN responde 503 sin invocar nada', async () => {
      const { send, client } = lambdaReturning(httpReply(200, REPLY));
      const ai = new AiClient(
        lambdaConfig({ functionArn: null }),
        null,
        client,
      );
      await expect(statusOf(ai.chat(REQUEST, AUTH))).resolves.toBe(503);
      expect(send).not.toHaveBeenCalled();
    });
  });

  describe('transporte http', () => {
    it('hace POST a AI_API_URL/v1/chat con la llave interna y el token', async () => {
      const fetchFn = jest
        .fn()
        .mockResolvedValue(new Response(JSON.stringify(REPLY)));
      const ai = new AiClient(
        lambdaConfig({ transport: 'http', apiUrl: 'http://localhost:3001' }),
        'internal-key-of-at-least-32-characters',
        null,
        fetchFn as unknown as typeof fetch,
      );

      await expect(ai.chat(REQUEST, AUTH)).resolves.toEqual(REPLY);
      const [url, init] = fetchFn.mock.calls[0] as [string, RequestInit];
      expect(url).toBe('http://localhost:3001/v1/chat');
      expect(init.method).toBe('POST');
      expect(init.headers).toMatchObject({
        'x-internal-api-key': 'internal-key-of-at-least-32-characters',
        'x-user-authorization': AUTH,
      });
      expect(JSON.parse(init.body as string)).toEqual(REQUEST);
    });

    it('si fetch falla, responde 502', async () => {
      const fetchFn = jest
        .fn()
        .mockRejectedValue(new TypeError('fetch failed'));
      const ai = new AiClient(
        lambdaConfig({ transport: 'http', apiUrl: 'http://localhost:3001' }),
        null,
        null,
        fetchFn as unknown as typeof fetch,
      );
      await expect(statusOf(ai.chat(REQUEST, AUTH))).resolves.toBe(502);
    });
  });
});
