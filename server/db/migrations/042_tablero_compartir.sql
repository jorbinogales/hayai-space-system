-- 042_tablero_compartir: enlace público de solo lectura de una tarjeta del tablero (/compartido/<token>, sin sesión y no indexable).
-- Lo aplica server/db/migrate.mjs dentro de una transacción; no lo edites una vez aplicado (crea 043_*.sql).
--
-- Decisiones:
--  - Una columna en board_cards, no una tabla: un enlace por tarjeta. NULL = no compartida; revocar = volver a NULL (el token viejo no
--    queda en ningún lado) y compartir de nuevo genera otro.
--  - El token lo genera la app (randomBytes(24).toString('base64url')) y va en claro: la web tiene que volver a mostrar el enlace. El CHECK
--    solo impide guardar algo corto o adivinable por error (22 caracteres base64url = 128 bits).
--  - UNIQUE global, no por tenant: el enlace se busca solo por token y de la fila sale el tenant.
--  - Papelera: la tarjeta deja de existir en board_cards, así que el enlace da 404. El token viaja en la foto (trash.data, que la API no
--    devuelve) y al restaurar el mismo enlace vuelve a funcionar; las fotos anteriores a esta migración vuelven sin compartir.
--  - No toca updated_at (If-Match): share_token no está en la lista del trigger board_cards_updated_at (040). Compartir y revocar sí avisan en
--    vivo (canal 'tablero', sin el token).
--  - Nullable y sin DEFAULT: no reescribe la tabla ni dispara triggers. Idempotente: correrla otra vez no cambia nada.

ALTER TABLE board_cards ADD COLUMN IF NOT EXISTS share_token text
  CONSTRAINT board_cards_share_token_ck CHECK (share_token ~ '^[A-Za-z0-9_-]{22,64}$');
CREATE UNIQUE INDEX IF NOT EXISTS board_cards_share_token_uq ON board_cards (share_token) WHERE share_token IS NOT NULL;
