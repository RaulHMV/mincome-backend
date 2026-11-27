import { z } from 'zod';
import { requiredText, uuidSchema } from '../../common/validation/schemas';

export const MAX_CHAT_MESSAGE_LENGTH = 2000;

export const chatRequestSchema = z.object({
  message: requiredText(MAX_CHAT_MESSAGE_LENGTH),
  /** Sin él, se abre una conversación nueva. */
  conversationId: uuidSchema.optional(),
});

export type ChatRequestDto = z.infer<typeof chatRequestSchema>;
