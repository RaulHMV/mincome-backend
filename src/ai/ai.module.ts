import { LambdaClient } from '@aws-sdk/client-lambda';
import { Module } from '@nestjs/common';
import { APP_CONFIG, type AppConfig } from '../config/app-config';
import { AiClient } from './ai.client';

@Module({
  providers: [
    {
      provide: AiClient,
      inject: [APP_CONFIG],
      useFactory: (config: AppConfig) =>
        new AiClient(
          config.ai,
          config.internalApiKey,
          config.ai.transport === 'lambda' && config.ai.functionArn
            ? // Sin reintentos: cada llamada gasta tokens de OpenAI y el
              // tiempo ya está acotado por AI_TIMEOUT_MS.
              new LambdaClient({ maxAttempts: 1 })
            : null,
        ),
    },
  ],
  exports: [AiClient],
})
export class AiModule {}
