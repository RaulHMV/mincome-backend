import { Injectable } from '@nestjs/common';
import { DataSource, EntityManager } from 'typeorm';
import type { DbMessageRole } from '../common/enums';
import type { MessageRow } from '../conversations/conversation.mapper';

export interface HistoryRow {
  role: DbMessageRole;
  content: string;
}

export interface NewMessage {
  role: DbMessageRole;
  content: string;
  strategy: string | null;
  toolsUsed: string[];
  inputTokens: number;
  outputTokens: number;
}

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
  ): Promise<HistoryRow[]> {
    const rows: HistoryRow[] = await this.dataSource.query(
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

  /**
   * En el orden dado: el id (identidad) decide el orden de la conversación.
   * Regresa las filas en ese mismo orden.
   */
  async insertMessages(
    manager: EntityManager,
    conversationId: string,
    messages: NewMessage[],
  ): Promise<MessageRow[]> {
    const inserted: MessageRow[] = [];
    for (const message of messages) {
      const rows: MessageRow[] = await manager.query(
        `INSERT INTO mensajes_chat (conversacion_id, rol, contenido, estrategia_usada,
                                    herramientas_usadas, tokens_entrada, tokens_salida)
         VALUES ($1, $2, $3, $4, $5, $6, $7)
         RETURNING id::text AS id, conversacion_id AS "conversationId", rol AS role,
                   contenido AS content, creado_en AS "createdAt"`,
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
      inserted.push(rows[0]);
    }
    return inserted;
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
}
