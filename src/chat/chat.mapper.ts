import { formatTimestamp } from '../common/dates';
import { fromDb, MESSAGE_ROLE_DB, MessageRole } from '../common/enums';
import type { AiUsageRow } from '../plans/ai-quotas.repository';
import type { ConversationRow, MessageRow } from './chat.repository';

/** Respuesta de POST /chat. */
export interface ChatResponseDto {
  conversationId: string;
  answer: string;
  strategy: string;
  toolsUsed: string[];
  aiUsage: AiUsageRow;
}

export interface ConversationDto {
  id: string;
  title: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface ChatMessageDto {
  /** BIGINT como texto. */
  id: string;
  role: MessageRole;
  content: string;
  strategy: string | null;
  toolsUsed: string[];
  inputTokens: number;
  outputTokens: number;
  createdAt: string;
}

export function toConversationDto(
  row: ConversationRow,
  timeZone: string,
): ConversationDto {
  return {
    id: row.id,
    title: row.title,
    createdAt: formatTimestamp(row.createdAt, timeZone),
    updatedAt: formatTimestamp(row.updatedAt, timeZone),
  };
}

export function toChatMessageDto(
  row: MessageRow,
  timeZone: string,
): ChatMessageDto {
  return {
    id: row.id,
    role: fromDb(MESSAGE_ROLE_DB, row.role),
    content: row.content,
    strategy: row.strategy,
    toolsUsed: row.toolsUsed ?? [],
    inputTokens: row.inputTokens,
    outputTokens: row.outputTokens,
    createdAt: formatTimestamp(row.createdAt, timeZone),
  };
}
