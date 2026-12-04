import type { AiUsageRow } from '../plans/ai-quotas.repository';

/** Respuesta de POST /chat. */
export interface ChatResponseDto {
  conversationId: string;
  answer: string;
  strategy: string;
  toolsUsed: string[];
  aiUsage: AiUsageRow;
}
