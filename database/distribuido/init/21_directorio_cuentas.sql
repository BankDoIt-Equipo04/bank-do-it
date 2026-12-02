-- =====================================================================
-- BANKDOIT · 21_directorio_cuentas.sql  (#32, acordado con Luis)
-- Directorio único de cuentas y sesiones. Vive SOLO en el primario
-- impar (Nodo A), igual que el dueño del catálogo, y se respalda en su
-- réplica síncrona del Nodo B.
--
--   * Asigna el usuario_id al registrar (secuencia global 1001, 1002...);
--     la paridad del id decide el fragmento del bankroll y las apuestas.
--   * Garantiza alias único en todo BANKDOIT sin importar mayúsculas.
--   * Guarda sal y clave derivada (PBKDF2, calculadas por la API) y las
--     sesiones (huella SHA-256 del token, usuario_id, vencimiento).
--
-- Idempotente. Lo ejecuta 20_acceso_api.sh en el primario impar con:
--   psql -f 21_directorio_cuentas.sql
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

CREATE TABLE IF NOT EXISTS cuenta (
    usuario_id      BIGINT GENERATED ALWAYS AS IDENTITY (START WITH 1001) PRIMARY KEY,
    alias           VARCHAR(40) NOT NULL,
    sal             BYTEA NOT NULL,
    clave_derivada  BYTEA NOT NULL,
    rol             VARCHAR(13) NOT NULL DEFAULT 'usuario',
    -- pendiente: registrada en el directorio, falta crear su bankroll en el fragmento.
    estado          VARCHAR(10) NOT NULL DEFAULT 'pendiente',
    creada_en       TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT ck_cuenta_alias  CHECK (alias ~ '^[A-Za-z0-9_.-]{3,40}$'),
    CONSTRAINT ck_cuenta_sal    CHECK (length(sal) >= 16),
    CONSTRAINT ck_cuenta_clave  CHECK (length(clave_derivada) >= 32),
    CONSTRAINT ck_cuenta_rol    CHECK (rol IN ('usuario', 'administrador')),
    CONSTRAINT ck_cuenta_estado CHECK (estado IN ('pendiente', 'activa', 'suspendida'))
);
-- Alias único sin importar mayúsculas: "Luis" y "luis" son el mismo.
CREATE UNIQUE INDEX IF NOT EXISTS uq_cuenta_alias ON cuenta (lower(alias));

CREATE TABLE IF NOT EXISTS sesion (
    huella      BYTEA PRIMARY KEY,                 -- SHA-256 del token; el token nunca se guarda
    usuario_id  BIGINT NOT NULL REFERENCES cuenta (usuario_id),
    vence       TIMESTAMPTZ NOT NULL,
    creada_en   TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT ck_sesion_huella CHECK (length(huella) = 32),
    CONSTRAINT ck_sesion_vence  CHECK (vence > creada_en)
);
CREATE INDEX IF NOT EXISTS ix_sesion_usuario ON sesion (usuario_id);
CREATE INDEX IF NOT EXISTS ix_sesion_vence ON sesion (vence);

-- ---------------------------------------------------------------------
-- Cifrado en reposo de la clave derivada (#63).
-- La clave derivada (PBKDF2) se guarda cifrada con AES-256 (pgcrypto).
-- La llave NO vive en la base: llega como parámetro del servidor
-- (bankdoit.clave_cifrado, desde BANKDOIT_CLAVE_CIFRADO en .env), así que
-- no aparece en pg_dump, en los respaldos físicos ni en el volumen de
-- datos. Quien obtenga un respaldo no puede atacar las contraseñas sin
-- esa llave.
-- ---------------------------------------------------------------------
CREATE EXTENSION IF NOT EXISTS pgcrypto;
ALTER TABLE cuenta ADD COLUMN IF NOT EXISTS clave_cifrada BOOLEAN NOT NULL DEFAULT FALSE;

-- Devuelve la llave o NULL si el servidor no la tiene configurada.
CREATE OR REPLACE FUNCTION llave_cifrado()
RETURNS TEXT
LANGUAGE sql STABLE SET search_path = public, pg_temp AS $$
    SELECT NULLIF(current_setting('bankdoit.clave_cifrado', true), '');
$$;
REVOKE ALL ON FUNCTION llave_cifrado() FROM PUBLIC;

-- Cifra las claves que todavía estén en claro (instalaciones anteriores).
DO $$
DECLARE
    v_llave TEXT := llave_cifrado();
BEGIN
    IF v_llave IS NULL THEN
        RAISE NOTICE 'bankdoit.clave_cifrado no está configurada: las claves derivadas quedan sin cifrar.';
    ELSIF length(v_llave) < 32 THEN
        RAISE EXCEPTION 'llave_de_cifrado_corta' USING DETAIL = 'BANKDOIT_CLAVE_CIFRADO debe tener al menos 32 caracteres.';
    ELSE
        UPDATE cuenta
           SET clave_derivada = pgp_sym_encrypt_bytea(clave_derivada, v_llave, 'cipher-algo=aes256'),
               clave_cifrada = TRUE
         WHERE NOT clave_cifrada;
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- Funciones para la API (SECURITY DEFINER: la API no toca las tablas).
-- Errores: SQLSTATE P0001 con mensaje estable.
-- ---------------------------------------------------------------------

-- POST /auth/registro, paso 1: reserva alias e id. Devuelve el id.
CREATE OR REPLACE FUNCTION registrar_cuenta(p_alias VARCHAR, p_sal BYTEA, p_clave BYTEA)
RETURNS BIGINT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_id    BIGINT;
    v_llave TEXT := llave_cifrado();
BEGIN
    IF p_clave IS NULL OR length(p_clave) < 32 THEN
        RAISE EXCEPTION 'cuenta_invalida' USING DETAIL = 'La clave derivada debe tener al menos 32 bytes.';
    END IF;
    INSERT INTO cuenta (alias, sal, clave_derivada, clave_cifrada)
    VALUES (p_alias, p_sal,
            CASE WHEN v_llave IS NULL THEN p_clave
                 ELSE pgp_sym_encrypt_bytea(p_clave, v_llave, 'cipher-algo=aes256') END,
            v_llave IS NOT NULL)
    RETURNING usuario_id INTO v_id;
    RETURN v_id;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'alias_duplicado' USING DETAIL = 'El alias ya existe (sin distinguir mayúsculas).';
    WHEN check_violation THEN
        RAISE EXCEPTION 'cuenta_invalida' USING DETAIL = SQLERRM;
END $$;

-- POST /auth/registro, paso 3: la cuenta queda activa cuando su bankroll
-- ya existe en el fragmento. Repetirlo no tiene efecto.
CREATE OR REPLACE FUNCTION activar_cuenta(p_usuario_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    UPDATE cuenta SET estado = 'activa'
     WHERE usuario_id = p_usuario_id AND estado = 'pendiente';
    IF NOT FOUND AND NOT EXISTS (SELECT 1 FROM cuenta WHERE usuario_id = p_usuario_id) THEN
        RAISE EXCEPTION 'cuenta_inexistente';
    END IF;
END $$;

-- POST /auth/login: la API recibe sal y clave derivada (ya descifrada) y
-- compara en Python. La respuesta no cambia para la API (#63).
CREATE OR REPLACE FUNCTION buscar_cuenta(p_alias VARCHAR)
RETURNS TABLE (usuario_id BIGINT, alias VARCHAR, sal BYTEA, clave_derivada BYTEA,
               rol VARCHAR, estado VARCHAR)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
#variable_conflict use_column
DECLARE
    v_llave TEXT := llave_cifrado();
BEGIN
    IF v_llave IS NULL AND EXISTS (SELECT 1 FROM cuenta c WHERE lower(c.alias) = lower(p_alias) AND c.clave_cifrada) THEN
        RAISE EXCEPTION 'llave_de_cifrado_no_configurada'
            USING DETAIL = 'La cuenta está cifrada y el servidor no tiene bankdoit.clave_cifrado.';
    END IF;
    RETURN QUERY
        SELECT c.usuario_id, c.alias, c.sal,
               CASE WHEN c.clave_cifrada THEN pgp_sym_decrypt_bytea(c.clave_derivada, v_llave)
                    ELSE c.clave_derivada END,
               c.rol, c.estado
          FROM cuenta c WHERE lower(c.alias) = lower(p_alias);
END $$;

CREATE OR REPLACE FUNCTION crear_sesion(p_huella BYTEA, p_usuario_id BIGINT, p_vence TIMESTAMPTZ)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM cuenta WHERE usuario_id = p_usuario_id AND estado = 'activa') THEN
        RAISE EXCEPTION 'cuenta_no_activa';
    END IF;
    DELETE FROM sesion WHERE vence <= now();          -- limpieza de vencidas
    INSERT INTO sesion (huella, usuario_id, vence) VALUES (p_huella, p_usuario_id, p_vence);
END $$;

-- Devuelve el usuario_id de una sesión vigente o NULL.
CREATE OR REPLACE FUNCTION validar_sesion(p_huella BYTEA)
RETURNS BIGINT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT s.usuario_id FROM sesion s JOIN cuenta c USING (usuario_id)
     WHERE s.huella = p_huella AND s.vence > now() AND c.estado = 'activa';
$$;

-- POST /auth/logout. Devuelve true si había una sesión.
CREATE OR REPLACE FUNCTION cerrar_sesion(p_huella BYTEA)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    DELETE FROM sesion WHERE huella = p_huella;
    RETURN FOUND;
END $$;

-- Lista del directorio para la pantalla de administración.
CREATE OR REPLACE FUNCTION exigir_administrador(p_huella BYTEA)
RETURNS VOID
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_id BIGINT := validar_sesion(p_huella);
BEGIN
    IF v_id IS NULL THEN
        RAISE EXCEPTION 'sesion_invalida';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM cuenta c WHERE c.usuario_id = v_id AND c.rol = 'administrador') THEN
        RAISE EXCEPTION 'administrador_requerido';
    END IF;
END $$;
REVOKE ALL ON FUNCTION exigir_administrador(BYTEA) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION exigir_administrador(BYTEA) TO bankdoit_api;

CREATE OR REPLACE FUNCTION listar_cuentas_admin(p_huella BYTEA)
RETURNS TABLE (alias VARCHAR, estado VARCHAR)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
    PERFORM exigir_administrador(p_huella);
    RETURN QUERY SELECT c.alias, c.estado FROM cuenta c ORDER BY lower(c.alias), c.usuario_id;
END $$;
REVOKE ALL ON FUNCTION listar_cuentas_admin(BYTEA) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION listar_cuentas_admin(BYTEA) TO bankdoit_api;

CREATE OR REPLACE FUNCTION crear_partido_admin(p_huella BYTEA, p_deporte SMALLINT,
    p_local BIGINT, p_visitante BIGINT, p_fecha TIMESTAMPTZ)
RETURNS BIGINT LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
    v_id BIGINT;
BEGIN
    PERFORM exigir_administrador(p_huella);
    INSERT INTO partido (deporte_id, equipo_local_id, equipo_visitante_id, fecha_hora)
    VALUES (p_deporte, p_local, p_visitante, p_fecha)
    ON CONFLICT ON CONSTRAINT uq_partido DO NOTHING RETURNING partido_id INTO v_id;
    IF v_id IS NULL THEN
        RAISE EXCEPTION 'partido_duplicado';
    END IF;
    RETURN v_id;
EXCEPTION WHEN foreign_key_violation OR check_violation THEN
    RAISE EXCEPTION 'equipos_invalidos';
END $$;
REVOKE ALL ON FUNCTION crear_partido_admin(BYTEA, SMALLINT, BIGINT, BIGINT, TIMESTAMPTZ) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION crear_partido_admin(BYTEA, SMALLINT, BIGINT, BIGINT, TIMESTAMPTZ) TO bankdoit_api;

REVOKE ALL ON cuenta, sesion FROM PUBLIC, bankdoit_api;
REVOKE EXECUTE ON FUNCTION registrar_cuenta(VARCHAR, BYTEA, BYTEA), activar_cuenta(BIGINT),
    buscar_cuenta(VARCHAR), crear_sesion(BYTEA, BIGINT, TIMESTAMPTZ),
    validar_sesion(BYTEA), cerrar_sesion(BYTEA) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION registrar_cuenta(VARCHAR, BYTEA, BYTEA), activar_cuenta(BIGINT),
    buscar_cuenta(VARCHAR), crear_sesion(BYTEA, BIGINT, TIMESTAMPTZ),
    validar_sesion(BYTEA), cerrar_sesion(BYTEA) TO bankdoit_api;

-- Recuperación sin correo. La cuenta de servicio sólo ejecuta las funciones.
ALTER TABLE cuenta ADD COLUMN IF NOT EXISTS huella_recuperacion BYTEA;
CREATE UNIQUE INDEX IF NOT EXISTS uq_cuenta_recuperacion ON cuenta(huella_recuperacion)
    WHERE huella_recuperacion IS NOT NULL;
CREATE TABLE IF NOT EXISTS limite_recuperacion (
    origen BYTEA PRIMARY KEY, ventana BIGINT NOT NULL, intentos INTEGER NOT NULL
);
CREATE OR REPLACE FUNCTION contar_recuperacion(p_origen BYTEA) RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_ventana BIGINT := floor(extract(epoch FROM now()) / 600); v_total INTEGER;
BEGIN
    DELETE FROM limite_recuperacion WHERE ventana < v_ventana;
    INSERT INTO limite_recuperacion VALUES (p_origen,v_ventana,1)
    ON CONFLICT(origen) DO UPDATE SET ventana=excluded.ventana,
        intentos=CASE WHEN limite_recuperacion.ventana=excluded.ventana
                      THEN limite_recuperacion.intentos+1 ELSE 1 END
    RETURNING intentos INTO v_total;
    RETURN v_total;
END $$;

CREATE OR REPLACE FUNCTION guardar_codigo(p_id BIGINT, p_sal BYTEA, p_huella BYTEA, p_inicial BOOLEAN)
RETURNS VARCHAR LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    UPDATE cuenta SET huella_recuperacion=p_huella
    WHERE usuario_id=p_id AND sal=p_sal AND estado='activa'
      AND (NOT p_inicial OR huella_recuperacion IS NULL) RETURNING alias;
$$;

CREATE OR REPLACE FUNCTION recuperar_cuenta(p_anterior BYTEA, p_nueva BYTEA, p_sal BYTEA, p_clave BYTEA)
RETURNS VARCHAR LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_id BIGINT; v_alias VARCHAR; v_llave TEXT := llave_cifrado();
BEGIN
    SELECT usuario_id INTO v_id FROM cuenta WHERE huella_recuperacion=p_anterior AND estado='activa';
    IF v_id IS NULL THEN RETURN NULL; END IF;
    PERFORM pg_advisory_xact_lock(v_id);
    IF v_llave IS NULL AND EXISTS(SELECT 1 FROM cuenta WHERE usuario_id=v_id AND clave_cifrada) THEN
        RAISE EXCEPTION 'llave_de_cifrado_no_configurada';
    END IF;
    UPDATE cuenta SET sal=p_sal, huella_recuperacion=p_nueva, clave_cifrada=v_llave IS NOT NULL,
        clave_derivada=CASE WHEN v_llave IS NULL THEN p_clave
            ELSE pgp_sym_encrypt_bytea(p_clave,v_llave,'cipher-algo=aes256') END
    WHERE usuario_id=v_id AND huella_recuperacion=p_anterior AND estado='activa' RETURNING alias INTO v_alias;
    IF FOUND THEN DELETE FROM sesion WHERE usuario_id=v_id; END IF;
    RETURN v_alias;
END $$;

REVOKE ALL ON FUNCTION guardar_codigo(BIGINT,BYTEA,BYTEA,BOOLEAN), recuperar_cuenta(BYTEA,BYTEA,BYTEA,BYTEA),
    contar_recuperacion(BYTEA) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION guardar_codigo(BIGINT,BYTEA,BYTEA,BOOLEAN), recuperar_cuenta(BYTEA,BYTEA,BYTEA,BYTEA),
    contar_recuperacion(BYTEA) TO bankdoit_api;

COMMIT;
SELECT 'directorio de cuentas listo en el primario impar' AS resultado;
