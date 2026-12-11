import type { MigrationInterface, QueryRunner } from 'typeorm';

/**
 * Sube el tope mensual de tokens de premium. Va aquí y no en SeedCatalogs:
 * donde esa migración ya corrió, no se vuelve a ejecutar.
 */
export class RaisePremiumTokenLimit1795089613000 implements MigrationInterface {
  name = 'RaisePremiumTokenLimit1795089613000';

  async up(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(
      `UPDATE planes SET limite_tokens_mes = 600000 WHERE nombre = 'premium'`,
    );
  }

  async down(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(
      `UPDATE planes SET limite_tokens_mes = 200000 WHERE nombre = 'premium'`,
    );
  }
}
