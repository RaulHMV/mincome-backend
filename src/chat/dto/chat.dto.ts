import { z } from 'zod';
import { requiredText, uuidSchema } from '../../common/validation/schemas';

export const MAX_CHAT_MESSAGE_LENGTH = 2000;

export const chatRequestSchema = z.object({
  content: requiredText(MAX_CHAT_MESSAGE_LENGTH),
  /** Con null o sin él, se abre una conversación nueva. */
  conversationId: uuidSchema.nullish(),
});

export type ChatRequestDto = z.infer<typeof chatRequestSchema>;
