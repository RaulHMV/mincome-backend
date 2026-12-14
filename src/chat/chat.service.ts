import { Injectable, Logger } from '@nestjs/common';
import { DataSource } from 'typeorm';
import { AiClient } from '../ai/ai.client';
import type { AuthUser } from '../auth/auth-user';
import { todayIn } from '../common/dates';
import { MESSAGE_ROLE_DB, MessageRole, PlanName } from '../common/enums';
import {
  NotFoundError,
  PremiumRequiredError,
  QuotaExceededError,
} from '../common/errors/api-error';
import { titleFrom, toMessageDto } from '../conversations/conversation.mapper';
import { AiQuotasRepository } from '../plans/ai-quotas.repository';
import { PlansRepository } from '../plans/plans.repository';
import { currentQuotaPeriod } from '../users/users.service';
import { type ChatResponseDto } from './chat.mapper';
import { ChatRepository } from './chat.repository';
import type { ChatRequestDto } from './dto/chat.dto';

/** Mensajes previos que van como contexto al API de IA. */
export const HISTORY_LIMIT = 10;
/** estrategia_usada es VARCHAR(40). */
const STRATEGY_LENGTH = 40;

/**
 * Piggy (RF7). El backend lleva la cuota, las conversaciones y el historial;
 * el API de IA (mincome-ai-wrapper) elige la herramienta, consulta el API
 * público con el token del usuario y redacta la respuesta.
 */
@Injectable()
export class ChatService {
  private readonly logger = new Logger(ChatService.name);

  constructor(
    private readonly dataSource: DataSource,
    private readonly chatRepository: ChatRepository,
    private readonly plansRepository: PlansRepository,
    private readonly aiQuotasRepository: AiQuotasRepository,
    private readonly aiClient: AiClient,
  ) {}

  /**
   * Reserva la consulta antes de llamar a la IA, para que dos mensajes
   * simultáneos no rebasen el tope; si algo falla después, la devuelve.
   */
  async chat(
    user: AuthUser,
    dto: ChatRequestDto,
    userAuthorization: string,
  ): Promise<ChatResponseDto> {
    if (user.plan !== PlanName.PREMIUM) {
      throw new PremiumRequiredError();
    }
    const period = currentQuotaPeriod(user.timeZone);
    const plan = await this.plansRepository.findByName(user.plan);
    const reserved = await this.aiQuotasRepository.reserveQuery(
      this.dataSource.manager,
      user.id,
      period,
      { queries: plan.monthlyQueryLimit, tokens: plan.monthlyTokenLimit },
    );
    if (!reserved) {
      throw new QuotaExceededError();
    }

    try {
      return await this.answer(user, dto, userAuthorization, period);
    } catch (error) {
      await this.refund(user.id, period);
      throw error;
    }
  }

  private async answer(
    user: AuthUser,
    dto: ChatRequestDto,
    userAuthorization: string,
    period: string,
  ): Promise<ChatResponseDto> {
    let history: { role: 'user' | 'assistant'; content: string }[] = [];
    if (dto.conversationId) {
      await this.requireOwned(user.id, dto.conversationId);
      const rows = await this.chatRepository.recentHistory(
        dto.conversationId,
        HISTORY_LIMIT,
      );
      history = rows.map((row) => ({
        role:
          row.role === MESSAGE_ROLE_DB[MessageRole.ASSISTANT]
            ? 'assistant'
            : 'user',
        content: row.content,
      }));
    }

    const reply = await this.aiClient.chat(
      {
        message: dto.content,
        history,
        timeZone: user.timeZone,
        today: todayIn(user.timeZone),
        ...(dto.language ? { language: dto.language } : {}),
      },
      userAuthorization,
    );
    const { inputTokens, outputTokens } = reply.usage;

    return this.dataSource.transaction(async (manager) => {
      const conversationId =
        dto.conversationId ??
        (await this.chatRepository.createConversation(
          manager,
          user.id,
          titleFrom(dto.content),
        ));
      const [, assistantMessage] = await this.chatRepository.insertMessages(
        manager,
        conversationId,
        [
          {
            role: MESSAGE_ROLE_DB[MessageRole.USER],
            content: dto.content,
            strategy: null,
            toolsUsed: [],
            inputTokens: 0,
            outputTokens: 0,
          },
          {
            role: MESSAGE_ROLE_DB[MessageRole.ASSISTANT],
            content: reply.answer,
            strategy: reply.strategy.slice(0, STRATEGY_LENGTH),
            toolsUsed: reply.toolsUsed,
            inputTokens,
            outputTokens,
          },
        ],
      );
      await this.chatRepository.touchConversation(manager, conversationId);
      const aiUsage = await this.aiQuotasRepository.addTokens(
        manager,
        user.id,
        period,
        inputTokens + outputTokens,
      );
      return {
        conversationId,
        message: toMessageDto(assistantMessage, user.timeZone),
        blocks: reply.blocks,
        aiUsage,
      };
    });
  }

  private async requireOwned(
    userId: string,
    conversationId: string,
  ): Promise<void> {
    if (
      !(await this.chatRepository.isOwnedConversation(userId, conversationId))
    ) {
      throw new NotFoundError();
    }
  }

  /** Si la devolución falla, se registra y sale el error original. */
  private async refund(userId: string, period: string): Promise<void> {
    try {
      await this.aiQuotasRepository.refundQuery(
        this.dataSource.manager,
        userId,
        period,
      );
    } catch (error) {
      this.logger.error(
        `Could not refund the AI query of user ${userId}: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }
}
