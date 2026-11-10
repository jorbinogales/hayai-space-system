-- 041_tablero_imagenes: imágenes adjuntas a las tarjetas del tablero (040). Como el logo del cliente (037) y los comprobantes, la imagen
-- vive en la BD: PNG/JPEG/WebP de hasta 4 MB, tipo verificado por magic bytes en la app (sniffLogo). Lo aplica server/db/migrate.mjs dentro
-- de una transacción; no lo edites una vez aplicado (crea 042_*.sql).
--
-- Decisiones:
--  - Papelera: las imágenes NO viajan en la foto JSON. Una columna se lleva todas sus tarjetas y el bytea en jsonb va en hex (el doble):
--    4 tarjetas con 10 imágenes de 4 MB ya pasan el límite de jsonb (~255 MB), y la foto cruza la memoria de Node al borrar y al restaurar.
--    La imagen se queda en su tabla mientras su tarjeta está en la papelera; restaurar la tarjeta (vuelve con el mismo id) la trae de vuelta
--    sin copiar un byte, y al purgar o vencer la fila de trash un trigger borra las imágenes de las tarjetas que no volvieron. trash.ts no cambia.
--  - Por eso card_id NO tiene FK (la tarjeta deja de existir hasta 30 días). Un trigger hace lo que haría la FK compuesta al insertar: exige la
--    tarjeta en el MISMO tenant y la bloquea FOR KEY SHARE, así no se puede mandar a la papelera a medio subir. Error 23503, como una FK.
--    ponytail: un DELETE de board_cards que no pase por la papelera (hoy solo borra trash.ts) deja sus imágenes huérfanas: invisibles, pero
--    ocupando espacio. Si algún día otro camino borra tarjetas, barrerlas con:
--      DELETE FROM board_card_images i WHERE NOT EXISTS (SELECT 1 FROM board_cards k WHERE k.tenant_id = i.tenant_id AND k.id = i.card_id)
--        AND NOT EXISTS (SELECT 1 FROM trash t WHERE t.tenant_id = i.tenant_id AND t.entity IN ('tarjeta', 'columna') AND (t.entity_id = i.card_id
--          OR t.data #> '{children,board_cards}' @> jsonb_build_array(jsonb_build_object('id', i.card_id))));
--  - Mientras su tarjeta está en la papelera, la imagen sigue en la tabla: la app SIEMPRE la sirve con JOIN a board_cards (tarjeta viva).
--  - Varias por tarjeta. El tope (10) lo pone la app contando con la tarjeta bloqueada FOR NO KEY UPDATE: dos subidas a la vez no lo pasan.
--  - Subir o borrar una imagen no toca board_cards.updated_at (versión del contenido para If-Match): basta el aviso en vivo. Borrar una
--    imagen es definitivo (como un comentario), sin papelera.
--  - size = octet_length(data) lo garantiza un CHECK: el tope de 4 MB vale para los bytes reales, no para lo que diga la app.
--  - En vivo: canal 'tablero', sección 'imagenes', id = la TARJETA. Función propia: notify_tablero (040) hace to_jsonb(fila) y con el bytea
--    serializaría ~8 MB de hex por imagen solo para leer dos campos.
--  - Sin datos que sembrar ni rellenar: no hace falta bloque de comprobación. Idempotente: correrla otra vez no cambia nada.

-- =====================================================================================================================
-- 1) Tabla
-- =====================================================================================================================
CREATE TABLE IF NOT EXISTS board_card_images (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES tenants (id) ON DELETE RESTRICT,
  card_id     uuid NOT NULL,                                 -- sin FK a propósito (ver arriba); la garantiza board_card_images_card_fk
  filename    text NOT NULL CHECK (filename = btrim(filename) AND filename <> '' AND length(filename) <= 120),
  mime        text NOT NULL CHECK (mime IN ('image/png', 'image/jpeg', 'image/webp')),
  size        integer NOT NULL,
  data        bytea NOT NULL,
  uploaded_by uuid NOT NULL REFERENCES users (id) ON DELETE RESTRICT,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT board_card_images_size_ck CHECK (size > 0 AND size <= 4194304 AND octet_length(data) = size)
);
-- Galería de la tarjeta en orden, contador del tablero, y la purga de la papelera (card_id = ANY).
CREATE INDEX IF NOT EXISTS board_card_images_card_idx ON board_card_images (tenant_id, card_id, created_at);

-- La FK que card_id no tiene: al insertar (o cambiar de tarjeta) la tarjeta debe existir en el mismo tenant; queda bloqueada hasta el COMMIT.
CREATE OR REPLACE FUNCTION board_card_images_card_fk() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  PERFORM 1 FROM board_cards WHERE tenant_id = NEW.tenant_id AND id = NEW.card_id FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'board_card_images: la tarjeta % no existe en el tenant %', NEW.card_id, NEW.tenant_id USING ERRCODE = 'foreign_key_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE OR REPLACE TRIGGER board_card_images_card_fk BEFORE INSERT OR UPDATE OF tenant_id, card_id ON board_card_images
  FOR EACH ROW EXECUTE FUNCTION board_card_images_card_fk();

-- =====================================================================================================================
-- 2) Papelera: al salir una fila 'tarjeta' o 'columna' de trash (purga, vencimiento o restauración), se borran las imágenes de sus tarjetas
--    que NO existen. Al restaurar, la tarjeta ya se reinsertó antes del DELETE de trash: sus imágenes se quedan. Las tarjetas de una columna
--    salen de la foto (data.children.board_cards, el formato de trash.ts); entity_id de una columna nunca coincide con una tarjeta.
-- =====================================================================================================================
CREATE OR REPLACE FUNCTION trash_purge_board_card_images() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  DELETE FROM board_card_images i
  WHERE i.tenant_id = OLD.tenant_id
    AND i.card_id = ANY (OLD.entity_id || ARRAY(
      SELECT (k ->> 'id')::uuid FROM jsonb_array_elements(COALESCE(OLD.data #> '{children,board_cards}', '[]'::jsonb)) k))
    AND NOT EXISTS (SELECT 1 FROM board_cards c WHERE c.tenant_id = i.tenant_id AND c.id = i.card_id);
  RETURN NULL;
END $$;
CREATE OR REPLACE TRIGGER trash_purge_board_card_images AFTER DELETE ON trash
  FOR EACH ROW WHEN (OLD.entity IN ('tarjeta', 'columna')) EXECUTE FUNCTION trash_purge_board_card_images();

-- =====================================================================================================================
-- 3) En vivo: mismo canal y forma que la 040 ({ op, seccion, id, tenant_id }, sin datos), leyendo solo card_id y tenant_id.
-- =====================================================================================================================
CREATE OR REPLACE FUNCTION notify_tablero_imagenes() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    PERFORM pg_notify('tablero', json_build_object('op', 'borrado', 'seccion', 'imagenes', 'id', OLD.card_id, 'tenant_id', OLD.tenant_id)::text);
  ELSE
    PERFORM pg_notify('tablero', json_build_object('op', CASE TG_OP WHEN 'INSERT' THEN 'nuevo' ELSE 'editado' END,
      'seccion', 'imagenes', 'id', NEW.card_id, 'tenant_id', NEW.tenant_id)::text);
  END IF;
  RETURN NULL;
END $$;
CREATE OR REPLACE TRIGGER board_card_images_en_vivo AFTER INSERT OR UPDATE OR DELETE ON board_card_images
  FOR EACH ROW EXECUTE FUNCTION notify_tablero_imagenes();
