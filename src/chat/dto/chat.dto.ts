import { z } from 'zod';
import type { ChatLanguage } from '../../ai/ai-chat.schema';
import { requiredText, uuidSchema } from '../../common/validation/schemas';

export const MAX_CHAT_MESSAGE_LENGTH = 2000;
export const CHAT_LANGUAGES = ['es', 'en'] as const;

export const chatRequestSchema = z.object({
  content: requiredText(MAX_CHAT_MESSAGE_LENGTH),
  /** Con null o sin él, se abre una conversación nueva. */
  conversationId: uuidSchema.nullish(),
  /** Idioma deseado para la respuesta de Piggy ('es' o 'en'). */
  language: z.enum(CHAT_LANGUAGES).optional(),
});

export type ChatRequestDto = z.infer<typeof chatRequestSchema>;

/** Extrae 'es' o 'en' del encabezado Accept-Language si viene. */
export function languageFromHeader(
  header: string | undefined,
): ChatLanguage | undefined {
  if (!header) {
    return undefined;
  }
  const primary = header.split(',')[0]?.trim().toLowerCase();
  if (primary?.startsWith('en')) {
    return 'en';
  }
  if (primary?.startsWith('es')) {
    return 'es';
  }
  return undefined;
}
