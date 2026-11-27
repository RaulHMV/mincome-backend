import {
  Body,
  Controller,
  Get,
  Headers,
  HttpCode,
  HttpStatus,
  Param,
  Post,
  Query,
  UseGuards,
} from '@nestjs/common';
import type { AuthUser } from '../auth/auth-user';
import { CurrentUser } from '../auth/auth.decorators';
import { PremiumGuard } from '../auth/premium.guard';
import { UnauthenticatedError } from '../common/errors/api-error';
import type { Page, PageRequest } from '../common/pagination';
import { ParseUuidPipe } from '../common/validation/id.pipes';
import { paginationQuerySchema } from '../common/validation/schemas';
import type {
  ChatMessageDto,
  ChatResponseDto,
  ConversationDto,
} from './chat.mapper';
import { ChatService } from './chat.service';
import { chatRequestSchema, type ChatRequestDto } from './dto/chat.dto';

@Controller()
export class ChatController {
  constructor(private readonly chatService: ChatService) {}

  /** Un turno con Piggy; solo premium. */
  @Post('chat')
  @HttpCode(HttpStatus.OK)
  @UseGuards(PremiumGuard)
  chat(
    @CurrentUser() user: AuthUser,
    @Body({ schema: chatRequestSchema }) dto: ChatRequestDto,
    @Headers('authorization') authorization: string | undefined,
  ): Promise<ChatResponseDto> {
    // El mismo token que validó el autorizador (o el AuthGuard) viaja a la IA
    // para que consulte el API público a nombre del usuario.
    const token = /^Bearer (\S+)$/i.exec(authorization ?? '')?.[1];
    if (!token) {
      throw new UnauthenticatedError('Falta el token de sesión.');
    }
    return this.chatService.chat(user, dto, `Bearer ${token}`);
  }

  @Get('conversations')
  listConversations(
    @CurrentUser() user: AuthUser,
    @Query({ schema: paginationQuerySchema }) page: PageRequest,
  ): Promise<Page<ConversationDto>> {
    return this.chatService.listConversations(user, page);
  }

  @Get('conversations/:conversationId/messages')
  listMessages(
    @CurrentUser() user: AuthUser,
    @Param('conversationId', ParseUuidPipe) conversationId: string,
    @Query({ schema: paginationQuerySchema }) page: PageRequest,
  ): Promise<Page<ChatMessageDto>> {
    return this.chatService.listMessages(user, conversationId, page);
  }
}
