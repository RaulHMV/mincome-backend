import {
  Body,
  Controller,
  Headers,
  HttpCode,
  HttpStatus,
  Post,
  UseGuards,
} from '@nestjs/common';
import type { AuthUser } from '../auth/auth-user';
import { CurrentUser } from '../auth/auth.decorators';
import { PremiumGuard } from '../auth/premium.guard';
import { UnauthenticatedError } from '../common/errors/api-error';
import type { ChatResponseDto } from './chat.mapper';
import { ChatService } from './chat.service';
import {
  chatRequestSchema,
  languageFromHeader,
  type ChatRequestDto,
} from './dto/chat.dto';

/** El historial (GET/DELETE /conversations) lo sirve ConversationsModule. */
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
    @Headers('accept-language') acceptLanguage: string | undefined,
  ): Promise<ChatResponseDto> {
    // El mismo token que validó el autorizador (o el AuthGuard) viaja a la IA
    // para que consulte el API público a nombre del usuario.
    const token = /^Bearer (\S+)$/i.exec(authorization ?? '')?.[1];
    if (!token) {
      throw new UnauthenticatedError('Falta el token de sesión.');
    }
    const language = dto.language ?? languageFromHeader(acceptLanguage);
    return this.chatService.chat(
      user,
      language ? { ...dto, language } : dto,
      `Bearer ${token}`,
    );
  }
}
