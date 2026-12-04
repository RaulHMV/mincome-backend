import { listTransactionsQuerySchema } from './dto/transaction.dto';
import { escapeLike } from './transactions.repository';

describe('GET /transactions', () => {
  it('convierte los filtros del query string', () => {
    expect(
      listTransactionsQuerySchema.parse({
        from: '2026-11-01',
        to: '2026-11-30',
        type: 'expense',
        categoryId: '7',
        accountId: 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',
        search: '  oxxo ',
        pageSize: '50',
      }),
    ).toEqual({
      from: '2026-11-01',
      to: '2026-11-30',
      type: 'expense',
      categoryId: 7,
      accountId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      search: 'oxxo',
      page: 1,
      pageSize: 50,
    });
  });

  it('rechaza un rango al revés y una categoría que no es entero', () => {
    const result = listTransactionsQuerySchema.safeParse({
      from: '2026-11-30',
      to: '2026-11-01',
      categoryId: 'comida',
    });
    expect(result.success).toBe(false);
    expect(result.error?.issues.map((issue) => issue.path.join('.'))).toEqual(
      expect.arrayContaining(['categoryId']),
    );
    expect(
      listTransactionsQuerySchema.safeParse({
        from: '2026-11-30',
        to: '2026-11-01',
      }).error?.issues[0].path,
    ).toEqual(['to']);
  });

  it('escapa los comodines de LIKE en la búsqueda', () => {
    expect(escapeLike('50%_off\\')).toBe('50\\%\\_off\\\\');
  });
});
