-- =====================================================================
-- BANKDOIT · 20_acceso_api.sql  (#32)
-- Cuenta con la que se conecta la API de Python a cada PRIMARIO.
-- Se ejecuta como administrador (POSTGRES_USER) con:
--   psql -v clave_api=... -v base=... -f 20_acceso_api.sql
-- Es idempotente: se puede correr de nuevo sobre una instalación
-- existente; no borra ni duplica datos (solo crea/ajusta funciones,
-- el rol y sus permisos).
--
-- Roles separados:
--   POSTGRES_USER (bankdoit) administración: dueño del esquema, superusuario.
--   replicador               replicación física y suscripción del catálogo.
--   bankdoit_api             la API: solo ejecuta funciones de negocio y lee
--                            el catálogo. No lee ni modifica tablas directo.
-- =====================================================================
\set ON_ERROR_STOP on

BEGIN;

-- ---------------------------------------------------------------------
-- 1. Consultas que la API necesita y aún no existían en PostgreSQL.
--    Devuelven lo mismo que hoy responde la API (docs/api-bankroll.md);
--    propuesta pendiente de confirmar con Luis.
-- ---------------------------------------------------------------------

-- GET /usuarios/{id}/bankroll
CREATE OR REPLACE FUNCTION consultar_bankroll(p_usuario_id BIGINT)
RETURNS TABLE (saldo_disponible NUMERIC, monto_en_juego NUMERIC,
               limite_semanal NUMERIC, apostado_semana NUMERIC)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
        SELECT b.saldo_disponible, b.monto_en_juego, b.limite_semanal,
               public.apostado_semana(b.usuario_id)
          FROM bankroll b WHERE b.usuario_id = p_usuario_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'usuario_inexistente';
    END IF;
END $$;

-- GET /usuarios/{id}/historial  (mismo JSON que la API actual)
CREATE OR REPLACE FUNCTION consultar_historial(p_usuario_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_bankroll bankroll;
BEGIN
    SELECT * INTO v_bankroll FROM bankroll WHERE usuario_id = p_usuario_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'usuario_inexistente';
    END IF;
    RETURN jsonb_build_object(
        'bankroll', jsonb_build_object(
            'disponible', v_bankroll.saldo_disponible::TEXT,
            'en_juego',   v_bankroll.monto_en_juego::TEXT),
        'presupuesto', jsonb_build_object(
            'limite_centavos', (v_bankroll.limite_semanal * 100)::BIGINT,
            'usado_centavos',  (apostado_semana(p_usuario_id) * 100)::BIGINT),
        'apuestas', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', a.apuesta_id, 'partido_id', a.partido_id,
                       'seleccion', a.seleccion, 'monto', a.monto::TEXT,
                       'cuota', a.cuota::TEXT, 'estado', a.estado, 'origen', a.origen)
                   ORDER BY a.apuesta_id DESC)
              FROM apuesta a WHERE a.usuario_id = p_usuario_id), '[]'::JSONB),
        'partidos', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id', p.partido_id, 'deporte', d.nombre,
                       'local', el.nombre, 'visitante', ev.nombre)
                   ORDER BY p.partido_id)
              FROM partido p
              JOIN deporte d ON d.deporte_id = p.deporte_id
              JOIN equipo el ON el.equipo_id = p.equipo_local_id
              JOIN equipo ev ON ev.equipo_id = p.equipo_visitante_id), '[]'::JSONB));
END $$;

-- Permite reanudar un registro interrumpido sin adoptar un bankroll ajeno.
CREATE OR REPLACE FUNCTION asegurar_usuario_api(p_id BIGINT, p_alias VARCHAR,
                                                 p_marca TEXT, p_saldo NUMERIC)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    PERFORM crear_usuario(p_alias, p_marca, p_saldo, NULL, 'usuario', p_id);
EXCEPTION WHEN unique_violation THEN
    IF NOT EXISTS (SELECT 1 FROM usuario WHERE usuario_id = p_id AND alias = p_alias
                   AND hash_contrasena = p_marca) THEN
        RAISE EXCEPTION 'alias_duplicado';
    END IF;
END $$;

-- Alias: mismas reglas que valida la API (letras ASCII, números, punto,
-- guion y guion bajo). Antes no se aceptaba el guion.
ALTER TABLE usuario DROP CONSTRAINT IF EXISTS ck_usuario_alias;
ALTER TABLE usuario ADD CONSTRAINT ck_usuario_alias CHECK (alias ~ '^[A-Za-z0-9_.-]{3,40}$');

-- ---------------------------------------------------------------------
-- 2. Las funciones de negocio se ejecutan con los permisos de su dueño
--    (SECURITY DEFINER) y con search_path fijo. Así la API no necesita
--    permisos sobre las tablas: solo puede cambiar datos a través de
--    estas funciones, que validan saldo, idempotencia y transiciones.
-- ---------------------------------------------------------------------
ALTER FUNCTION crear_usuario(VARCHAR, TEXT, NUMERIC, NUMERIC, VARCHAR, BIGINT)
    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION registrar_aportacion(BIGINT, NUMERIC)
    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION registrar_retiro(BIGINT, NUMERIC)
    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION registrar_apuesta(BIGINT, VARCHAR, BIGINT, VARCHAR, NUMERIC, NUMERIC, VARCHAR)
    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION resolver_apuesta(BIGINT, BIGINT, VARCHAR)
    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION apostado_semana(BIGINT, TIMESTAMPTZ)
    SECURITY DEFINER SET search_path = public, pg_temp;
ALTER FUNCTION ganancia_neta(BIGINT)
    SECURITY DEFINER SET search_path = public, pg_temp;
-- El trigger diferido que exige la reserva de cada apuesta corre al hacer
-- COMMIT, ya fuera de registrar_apuesta, con el usuario de la sesión. Sin
-- esto, la API fallaría con "permission denied for table apuesta".
ALTER FUNCTION tg_apuesta_con_movimiento()
    SECURITY DEFINER SET search_path = public, pg_temp;

-- ---------------------------------------------------------------------
-- 3. Nadie ejecuta funciones ni se conecta por omisión (PUBLIC).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION movimientos_resultados(p_usuario BIGINT)
RETURNS TABLE (movimiento_id BIGINT, fecha TIMESTAMPTZ, tipo VARCHAR, disponible BIGINT,
               en_juego BIGINT, estado VARCHAR, deporte VARCHAR)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT m.movimiento_id, m.creado_en, m.tipo, (100 * m.cambio_disponible)::BIGINT,
           (100 * m.cambio_en_juego)::BIGINT, a.estado, d.nombre
      FROM movimiento m
      LEFT JOIN apuesta a ON a.apuesta_id = m.apuesta_id AND a.usuario_id = m.usuario_id
      LEFT JOIN partido p USING (partido_id)
      LEFT JOIN deporte d USING (deporte_id)
     WHERE m.usuario_id = p_usuario;
$$;

-- #87: la clave se conserva junto al movimiento para que sobreviva a reintentos y failover.
ALTER TABLE movimiento ADD COLUMN IF NOT EXISTS clave_operacion VARCHAR(128);
CREATE UNIQUE INDEX IF NOT EXISTS uq_movimiento_clave_operacion
    ON movimiento (usuario_id, clave_operacion) WHERE clave_operacion IS NOT NULL;

CREATE OR REPLACE FUNCTION registrar_movimiento_api(
    p_usuario BIGINT, p_tipo TEXT, p_importe NUMERIC, p_clave TEXT
)
RETURNS TABLE (id BIGINT, repetido BOOLEAN)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_saldo bankroll;
    v_previo movimiento;
BEGIN
    IF p_tipo IS NULL OR p_tipo NOT IN ('aportacion', 'retiro')
       OR p_importe IS NULL OR p_importe <= 0 OR p_importe > 99999999.99
       OR p_importe <> round(p_importe, 2) OR p_clave IS NULL
       OR p_clave !~ '^[!-~]{1,128}$' THEN
        RAISE EXCEPTION 'movimiento_invalido';
    END IF;

    v_saldo := bloquear_bankroll(p_usuario);
    SELECT * INTO v_previo FROM movimiento
     WHERE usuario_id = p_usuario AND clave_operacion = p_clave;
    IF FOUND THEN
        IF v_previo.tipo <> p_tipo OR abs(v_previo.cambio_disponible) <> p_importe THEN
            RAISE EXCEPTION 'clave_reutilizada';
        END IF;
        RETURN QUERY SELECT v_previo.movimiento_id, TRUE;
        RETURN;
    END IF;

    IF p_tipo = 'retiro' AND v_saldo.saldo_disponible < p_importe THEN
        RAISE EXCEPTION 'saldo_insuficiente';
    END IF;
    RETURN QUERY
        INSERT INTO movimiento (usuario_id, tipo, cambio_disponible, cambio_en_juego, clave_operacion)
        VALUES (p_usuario, p_tipo, CASE WHEN p_tipo = 'retiro' THEN -p_importe ELSE p_importe END,
                0, p_clave)
        RETURNING movimiento_id, FALSE;
END $$;

CREATE OR REPLACE FUNCTION consultar_movimientos_api(p_usuario BIGINT)
RETURNS TABLE (id BIGINT, tipo VARCHAR, apuesta_id BIGINT, creado_en TIMESTAMPTZ,
               cambio_disponible NUMERIC, cambio_en_juego NUMERIC)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT m.movimiento_id, m.tipo, m.apuesta_id, m.creado_en, m.cambio_disponible, m.cambio_en_juego
      FROM movimiento m WHERE m.usuario_id = p_usuario ORDER BY m.movimiento_id DESC;
$$;

CREATE OR REPLACE FUNCTION cambiar_limite_api(p_usuario BIGINT, p_limite NUMERIC)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF p_limite IS NOT NULL AND
       (p_limite <= 0 OR p_limite > 99999999.99 OR p_limite <> round(p_limite, 2)) THEN
        RAISE EXCEPTION 'movimiento_invalido';
    END IF;
    UPDATE bankroll SET limite_semanal = p_limite WHERE usuario_id = p_usuario;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'usuario_inexistente';
    END IF;
END $$;

-- #88: una foto por apuesta.
CREATE UNIQUE INDEX IF NOT EXISTS uq_recuerdo_usuario_apuesta
    ON public.recuerdo (usuario_id, apuesta_id);

CREATE OR REPLACE FUNCTION public.leer_recuerdo_api(
    p_usuario BIGINT, p_apuesta BIGINT
)
RETURNS TABLE (ruta_objeto VARCHAR, tipo_mime VARCHAR)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.apuesta a
        WHERE a.usuario_id = p_usuario AND a.apuesta_id = p_apuesta
    ) THEN
        RAISE EXCEPTION 'apuesta_inexistente';
    END IF;

    RETURN QUERY
        SELECT r.ruta_objeto, r.tipo_mime
        FROM public.recuerdo r
        WHERE r.usuario_id = p_usuario AND r.apuesta_id = p_apuesta;
END;
$$;

CREATE OR REPLACE FUNCTION public.guardar_recuerdo_api(
    p_usuario BIGINT, p_apuesta BIGINT, p_ruta VARCHAR,
    p_mime VARCHAR, p_tamano INTEGER
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.apuesta a
        WHERE a.usuario_id = p_usuario AND a.apuesta_id = p_apuesta
    ) THEN
        RAISE EXCEPTION 'apuesta_inexistente';
    END IF;

    INSERT INTO public.recuerdo
        (usuario_id, apuesta_id, ruta_objeto, tipo_mime, tamano_bytes)
    VALUES (p_usuario, p_apuesta, p_ruta, p_mime, p_tamano)
    ON CONFLICT (usuario_id, apuesta_id) DO UPDATE SET
        ruta_objeto = EXCLUDED.ruta_objeto,
        tipo_mime = EXCLUDED.tipo_mime,
        tamano_bytes = EXCLUDED.tamano_bytes;
END;
$$;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE CONNECT, TEMPORARY ON DATABASE :"base" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"base" TO replicador;

-- ---------------------------------------------------------------------
-- 4. Rol de la API (se crea una vez; después solo se ajusta).
-- ---------------------------------------------------------------------
SELECT format('CREATE ROLE bankdoit_api LOGIN PASSWORD %L', :'clave_api')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bankdoit_api') \gexec

ALTER ROLE bankdoit_api WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION
    NOBYPASSRLS NOINHERIT CONNECTION LIMIT 20 PASSWORD :'clave_api';
ALTER ROLE bankdoit_api SET search_path = public;
-- Libera transacciones olvidadas. No se usa statement_timeout: cancelar
-- un COMMIT que espera a la réplica síncrona lo dejaría confirmado en el
-- primario sin copia (ver #18).
ALTER ROLE bankdoit_api SET idle_in_transaction_session_timeout = '30s';

GRANT CONNECT ON DATABASE :"base" TO bankdoit_api;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM bankdoit_api;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM bankdoit_api;
GRANT USAGE ON SCHEMA public TO bankdoit_api;

-- Lectura del catálogo y del fragmento al que está conectada.
GRANT SELECT ON deporte, equipo, partido, fragmento_local TO bankdoit_api;

-- Operaciones de negocio permitidas.
GRANT EXECUTE ON FUNCTION
    public.leer_recuerdo_api(BIGINT, BIGINT),
    public.guardar_recuerdo_api(BIGINT, BIGINT, VARCHAR, VARCHAR, INTEGER),
    movimientos_resultados(BIGINT),
    registrar_movimiento_api(BIGINT, TEXT, NUMERIC, TEXT),
    consultar_movimientos_api(BIGINT),
    cambiar_limite_api(BIGINT, NUMERIC),
    asegurar_usuario_api(BIGINT, VARCHAR, TEXT, NUMERIC),
    crear_usuario(VARCHAR, TEXT, NUMERIC, NUMERIC, VARCHAR, BIGINT),
    registrar_apuesta(BIGINT, VARCHAR, BIGINT, VARCHAR, NUMERIC, NUMERIC, VARCHAR),
    resolver_apuesta(BIGINT, BIGINT, VARCHAR),
    registrar_aportacion(BIGINT, NUMERIC),
    registrar_retiro(BIGINT, NUMERIC),
    consultar_bankroll(BIGINT),
    consultar_historial(BIGINT),
    apostado_semana(BIGINT, TIMESTAMPTZ),
    ganancia_neta(BIGINT)
  TO bankdoit_api;

COMMIT;

SELECT 'rol bankdoit_api listo en el fragmento ' || nombre AS resultado FROM fragmento_local;
