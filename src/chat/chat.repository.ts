import { Injectable } from '@nestjs/common';
import { DataSource, EntityManager } from 'typeorm';
import type { DbMessageRole } from '../common/enums';
import { offsetOf, type PageRequest } from '../common/pagination';

export interface ConversationRow {
  id: string;
  title: string | null;
  createdAt: Date;
  updatedAt: Date;
}

export interface MessageRow {
  /** BIGINT: `pg` lo entrega como texto. */
  id: string;
  role: DbMessageRole;
  content: string;
  strategy: string | null;
  toolsUsed: string[];
  inputTokens: number;
  outputTokens: number;
  createdAt: Date;
}

export interface NewMessage {
  role: DbMessageRole;
  content: string;
  strategy: string | null;
  toolsUsed: string[];
  inputTokens: number;
  outputTokens: number;
}

const MESSAGE_SELECT = `
  SELECT id::text AS id, rol AS role, contenido AS content, estrategia_usada AS strategy,
         herramientas_usadas AS "toolsUsed", tokens_entrada AS "inputTokens",
         tokens_salida AS "outputTokens", creado_en AS "createdAt"
  FROM mensajes_chat`;

/** Conversaciones y mensajes de Piggy (RF7). */
@Injectable()
export class ChatRepository {
  constructor(private readonly dataSource: DataSource) {}

  async isOwnedConversation(
    userId: string,
    conversationId: string,
    manager: EntityManager = this.dataSource.manager,
  ): Promise<boolean> {
    const rows: unknown[] = await manager.query(
      `SELECT 1 FROM conversaciones_chat WHERE id = $1 AND usuario_id = $2`,
      [conversationId, userId],
    );
    return rows.length > 0;
  }

  /** Los últimos `limit` mensajes del usuario y del asistente, del más viejo al más nuevo. */
  async recentHistory(
    conversationId: string,
    limit: number,
  ): Promise<Pick<MessageRow, 'role' | 'content'>[]> {
    const rows: Pick<MessageRow, 'role' | 'content'>[] =
      await this.dataSource.query(
        `SELECT role, content FROM (
           SELECT id, rol AS role, contenido AS content FROM mensajes_chat
           WHERE conversacion_id = $1 AND rol IN ('usuario', 'asistente')
           ORDER BY id DESC
           LIMIT $2
         ) recientes
         ORDER BY id`,
        [conversationId, limit],
      );
    return rows;
  }

  async createConversation(
    manager: EntityManager,
    userId: string,
    title: string,
  ): Promise<string> {
    const rows: { id: string }[] = await manager.query(
      `INSERT INTO conversaciones_chat (usuario_id, titulo) VALUES ($1, $2) RETURNING id`,
      [userId, title],
    );
    return rows[0].id;
  }

  /** En el orden dado: el id (identidad) decide el orden de la conversación. */
  async insertMessages(
    manager: EntityManager,
    conversationId: string,
    messages: NewMessage[],
  ): Promise<void> {
    for (const message of messages) {
      await manager.query(
        `INSERT INTO mensajes_chat (conversacion_id, rol, contenido, estrategia_usada,
                                    herramientas_usadas, tokens_entrada, tokens_salida)
         VALUES ($1, $2, $3, $4, $5, $6, $7)`,
        [
          conversationId,
          message.role,
          message.content,
          message.strategy,
          message.toolsUsed,
          message.inputTokens,
          message.outputTokens,
        ],
      );
    }
  }

  async touchConversation(
    manager: EntityManager,
    conversationId: string,
  ): Promise<void> {
    await manager.query(
      `UPDATE conversaciones_chat SET actualizado_en = now() WHERE id = $1`,
      [conversationId],
    );
  }

  /** La más reciente primero. */
  async findConversationsPage(
    userId: string,
    page: PageRequest,
  ): Promise<{ rows: ConversationRow[]; total: number }> {
    const [rows, [{ total }]] = await Promise.all([
      this.dataSource.query(
        `SELECT id, titulo AS title, creado_en AS "createdAt", actualizado_en AS "updatedAt"
         FROM conversaciones_chat
         WHERE usuario_id = $1
         ORDER BY actualizado_en DESC, id DESC
         LIMIT $2 OFFSET $3`,
        [userId, page.pageSize, offsetOf(page)],
      ) as Promise<ConversationRow[]>,
      this.dataSource.query(
        `SELECT count(*)::int AS total FROM conversaciones_chat WHERE usuario_id = $1`,
        [userId],
      ) as Promise<{ total: number }[]>,
    ]);
    return { rows, total };
  }

  /** En orden cronológico. */
  async findMessagesPage(
    conversationId: string,
    page: PageRequest,
  ): Promise<{ rows: MessageRow[]; total: number }> {
    const [rows, [{ total }]] = await Promise.all([
      this.dataSource.query(
        `${MESSAGE_SELECT}
         WHERE conversacion_id = $1
         ORDER BY id
         LIMIT $2 OFFSET $3`,
        [conversationId, page.pageSize, offsetOf(page)],
      ) as Promise<MessageRow[]>,
      this.dataSource.query(
        `SELECT count(*)::int AS total FROM mensajes_chat WHERE conversacion_id = $1`,
        [conversationId],
      ) as Promise<{ total: number }[]>,
    ]);
    return { rows, total };
  }
}
