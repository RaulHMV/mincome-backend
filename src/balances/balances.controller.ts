import { Controller, Get, Query } from '@nestjs/common';
import { z } from 'zod';
import type { AuthUser } from '../auth/auth-user';
import { CurrentUser } from '../auth/auth.decorators';
import { todayIn } from '../common/dates';
import { fromCents } from '../common/money';
import { isoDateSchema } from '../common/validation/schemas';
import { BalancesService } from './balances.service';

const summaryQuerySchema = z.object({
  /** Por omisión, hoy en la zona del usuario. */
  date: isoDateSchema.optional(),
});

/** Saldos al cierre de `date` (requerimientos-backend.md §3.1). */
export interface BalanceSummaryDto {
  date: string;
  freeBalance: number;
  creditUsed: number;
  pocketsBalance: number;
  netWorth: number;
}

@Controller('balances')
export class BalancesController {
  constructor(private readonly balancesService: BalancesService) {}

  @Get('summary')
  async summary(
    @CurrentUser() user: AuthUser,
    @Query({ schema: summaryQuerySchema }) query: { date?: string },
  ): Promise<BalanceSummaryDto> {
    const date = query.date ?? todayIn(user.timeZone);
    const summary = await this.balancesService.summaryOn(user.id, date);
    return {
      date,
      freeBalance: fromCents(summary.freeBalanceCents),
      creditUsed: fromCents(summary.creditUsedCents),
      pocketsBalance: fromCents(summary.pocketsBalanceCents),
      netWorth: fromCents(summary.netWorthCents),
    };
  }
}
