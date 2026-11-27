import { Logger } from '@nestjs/common';
import type { DataSource, EntityManager } from 'typeorm';
import type { AiClient } from '../ai/ai.client';
import type { AuthUser } from '../auth/auth-user';
import { PlanName } from '../common/enums';
import {
  AiUnavailableError,
  NotFoundError,
  PremiumRequiredError,
  QuotaExceededError,
} from '../common/errors/api-error';
import type { AiQuotasRepository } from '../plans/ai-quotas.repository';
import type { PlansRepository } from '../plans/plans.repository';
import type { ChatRepository } from './chat.repository';
import { ChatService, HISTORY_LIMIT } from './chat.service';

const USER: AuthUser = {
  id: '11111111-1111-4111-8111-111111111111',
  cognitoSub: 'sub',
  email: 'ana@example.com',
  name: 'Ana',
  plan: PlanName.PREMIUM,
  timeZone: 'America/Mexico_City',
};
const CONVERSATION_ID = '22222222-2222-4222-8222-222222222222';
const AUTH = 'Bearer token';
const REPLY = {
  answer: 'Tienes $1,000.00 de saldo libre.',
  strategy: 'get_balance',
  toolsUsed: ['get_balance'],
  usage: { inputTokens: 120, outputTokens: 30 },
};

function setup() {
  const manager = {} as EntityManager;
  const transactionManager = {
    inTransaction: true,
  } as unknown as EntityManager;
  const dataSource = {
    manager,
    transaction: jest.fn((work: (manager: EntityManager) => Promise<unknown>) =>
      work(transactionManager),
    ),
  };
  const chatRepository = {
    isOwnedConversation: jest.fn().mockResolvedValue(true),
    recentHistory: jest.fn().mockResolvedValue([
      { role: 'usuario', content: 'Hola' },
      { role: 'asistente', content: '¡Hola! ¿En qué te ayudo?' },
    ]),
    createConversation: jest.fn().mockResolvedValue(CONVERSATION_ID),
    insertMessages: jest.fn().mockResolvedValue(undefined),
    touchConversation: jest.fn().mockResolvedValue(undefined),
  };
  const plansRepository = {
    findByName: jest
      .fn()
      .mockResolvedValue({ monthlyQueryLimit: 100, monthlyTokenLimit: 50_000 }),
  };
  const aiQuotasRepository = {
    reserveQuery: jest.fn().mockResolvedValue({
      period: '2026-11-01',
      queriesUsed: 3,
      tokensUsed: 1000,
    }),
    refundQuery: jest.fn().mockResolvedValue(undefined),
    addTokens: jest.fn().mockResolvedValue({
      period: '2026-11-01',
      queriesUsed: 3,
      tokensUsed: 1150,
    }),
  };
  const aiClient = { chat: jest.fn().mockResolvedValue(REPLY) };
  const service = new ChatService(
    dataSource as unknown as DataSource,
    chatRepository as unknown as ChatRepository,
    plansRepository as unknown as PlansRepository,
    aiQuotasRepository as unknown as AiQuotasRepository,
    aiClient as unknown as AiClient,
  );
  return {
    service,
    manager,
    transactionManager,
    dataSource,
    chatRepository,
    aiQuotasRepository,
    aiClient,
  };
}

describe('ChatService.chat', () => {
  beforeAll(() => {
    jest.useFakeTimers({ now: new Date('2026-11-26T18:00:00Z') });
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
  });
  afterAll(() => {
    jest.useRealTimers();
    jest.restoreAllMocks();
  });

  it('sin premium responde premium_required sin tocar la cuota', async () => {
    const { service, aiQuotasRepository } = setup();
    await expect(
      service.chat(
        { ...USER, plan: PlanName.NORMAL },
        { message: 'Hola' },
        AUTH,
      ),
    ).rejects.toBeInstanceOf(PremiumRequiredError);
    expect(aiQuotasRepository.reserveQuery).not.toHaveBeenCalled();
  });

  it('sin cuota responde quota_exceeded sin llamar a la IA', async () => {
    const { service, aiQuotasRepository, aiClient } = setup();
    aiQuotasRepository.reserveQuery.mockResolvedValue(null);
    await expect(
      service.chat(USER, { message: 'Hola' }, AUTH),
    ).rejects.toBeInstanceOf(QuotaExceededError);
    expect(aiQuotasRepository.reserveQuery).toHaveBeenCalledWith(
      expect.anything(),
      USER.id,
      '2026-11-01',
      { queries: 100, tokens: 50_000 },
    );
    expect(aiClient.chat).not.toHaveBeenCalled();
    expect(aiQuotasRepository.refundQuery).not.toHaveBeenCalled();
  });

  it('devuelve la consulta si la conversación es de otro usuario', async () => {
    const { service, chatRepository, aiQuotasRepository, aiClient } = setup();
    chatRepository.isOwnedConversation.mockResolvedValue(false);
    await expect(
      service.chat(
        USER,
        { message: 'Hola', conversationId: CONVERSATION_ID },
        AUTH,
      ),
    ).rejects.toBeInstanceOf(NotFoundError);
    expect(aiClient.chat).not.toHaveBeenCalled();
    expect(aiQuotasRepository.refundQuery).toHaveBeenCalledWith(
      expect.anything(),
      USER.id,
      '2026-11-01',
    );
  });

  it('devuelve la consulta y no guarda nada si la IA falla', async () => {
    const { service, aiClient, aiQuotasRepository, dataSource } = setup();
    aiClient.chat.mockRejectedValue(new AiUnavailableError());
    await expect(
      service.chat(USER, { message: 'Hola' }, AUTH),
    ).rejects.toBeInstanceOf(AiUnavailableError);
    expect(aiQuotasRepository.refundQuery).toHaveBeenCalledTimes(1);
    expect(dataSource.transaction).not.toHaveBeenCalled();
  });

  it('devuelve la consulta si falla al guardar', async () => {
    const { service, chatRepository, aiQuotasRepository } = setup();
    chatRepository.insertMessages.mockRejectedValue(new Error('db down'));
    await expect(service.chat(USER, { message: 'Hola' }, AUTH)).rejects.toThrow(
      'db down',
    );
    expect(aiQuotasRepository.refundQuery).toHaveBeenCalledTimes(1);
  });

  it('en una conversación nueva guarda ambos mensajes y los tokens en una transacción', async () => {
    const {
      service,
      chatRepository,
      aiQuotasRepository,
      aiClient,
      transactionManager,
    } = setup();
    const message = 'x'.repeat(150);

    await expect(service.chat(USER, { message }, AUTH)).resolves.toEqual({
      conversationId: CONVERSATION_ID,
      answer: REPLY.answer,
      strategy: 'get_balance',
      toolsUsed: ['get_balance'],
      aiUsage: { period: '2026-11-01', queriesUsed: 3, tokensUsed: 1150 },
    });

    expect(aiClient.chat).toHaveBeenCalledWith(
      {
        message,
        history: [],
        timeZone: USER.timeZone,
        today: '2026-11-26',
      },
      AUTH,
    );
    expect(chatRepository.createConversation).toHaveBeenCalledWith(
      transactionManager,
      USER.id,
      'x'.repeat(100),
    );
    expect(chatRepository.insertMessages).toHaveBeenCalledWith(
      transactionManager,
      CONVERSATION_ID,
      [
        {
          role: 'usuario',
          content: message,
          strategy: null,
          toolsUsed: [],
          inputTokens: 0,
          outputTokens: 0,
        },
        {
          role: 'asistente',
          content: REPLY.answer,
          strategy: 'get_balance',
          toolsUsed: ['get_balance'],
          inputTokens: 120,
          outputTokens: 30,
        },
      ],
    );
    expect(chatRepository.touchConversation).toHaveBeenCalledWith(
      transactionManager,
      CONVERSATION_ID,
    );
    expect(aiQuotasRepository.addTokens).toHaveBeenCalledWith(
      transactionManager,
      USER.id,
      '2026-11-01',
      150,
    );
    expect(aiQuotasRepository.refundQuery).not.toHaveBeenCalled();
  });

  it('en una conversación existente manda el historial y no crea otra', async () => {
    const { service, chatRepository, aiClient } = setup();
    const result = await service.chat(
      USER,
      { message: '¿Y mañana?', conversationId: CONVERSATION_ID },
      AUTH,
    );
    expect(result.conversationId).toBe(CONVERSATION_ID);
    expect(chatRepository.recentHistory).toHaveBeenCalledWith(
      CONVERSATION_ID,
      HISTORY_LIMIT,
    );
    expect(aiClient.chat).toHaveBeenCalledWith(
      expect.objectContaining({
        history: [
          { role: 'user', content: 'Hola' },
          { role: 'assistant', content: '¡Hola! ¿En qué te ayudo?' },
        ],
      }),
      AUTH,
    );
    expect(chatRepository.createConversation).not.toHaveBeenCalled();
  });
});
