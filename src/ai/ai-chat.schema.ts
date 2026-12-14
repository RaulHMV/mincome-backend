import { z } from 'zod';

export type ChatLanguage = 'es' | 'en';

/** Request de POST /v1/chat del API de IA (mincome-ai-wrapper). */
export interface AiChatRequest {
  message: string;
  /** Hasta 20 mensajes, del más viejo al más nuevo. */
  history: { role: 'user' | 'assistant'; content: string }[];
  timeZone?: string;
  /** "Hoy" del usuario, YYYY-MM-DD. */
  today?: string;
  /** Idioma en el que Piggy debe responder. */
  language?: ChatLanguage;
}

const tokenCount = z.number().int().min(0).max(1_000_000_000);

/** Lo que el backend acepta de la respuesta del API de IA; lo demás se ignora. */
export const aiChatResponseSchema = z.object({
  answer: z.string().min(1),
  strategy: z.string().min(1),
  toolsUsed: z.array(z.string()).default([]),
  /** Los datos que el front pinta como tablas y gráficas; `data` pasa sin validar. */
  blocks: z
    .array(z.object({ type: z.string().min(1), data: z.unknown() }))
    .default([]),
  usage: z.object({
    inputTokens: tokenCount,
    outputTokens: tokenCount,
  }),
});

export type AiChatResponse = z.infer<typeof aiChatResponseSchema>;

/** La respuesta que `@codegenie/serverless-express` regresa al invocar la Lambda de IA. */
export const lambdaHttpResponseSchema = z.object({
  statusCode: z.number().int(),
  body: z.string().optional(),
  isBase64Encoded: z.boolean().optional(),
});
