import type { AiChatResponse } from '../ai/ai-chat.schema';
import type { MessageDto } from '../conversations/conversation.mapper';
import type { AiUsageRow } from '../plans/ai-quotas.repository';

/** Respuesta de POST /chat. */
export interface ChatResponseDto {
  conversationId: string;
  /** La respuesta de Piggy, como queda en el historial. */
  message: MessageDto;
  /** Tal como los manda el API de IA; no se guardan. */
  blocks: AiChatResponse['blocks'];
  aiUsage: AiUsageRow;
}
