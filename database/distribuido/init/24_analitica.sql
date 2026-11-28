-- =====================================================================
-- BANKDOIT · 24_analitica.sql  (#62)
-- Extracción de apuestas para el análisis en MongoDB, con SEUDONIMIZACIÓN
-- de los datos personales. Se aplica en cada PRIMARIO (desde
-- 20_acceso_api.sh) y llega a su réplica por WAL. Idempotente.
--
--   * seudonimo(valor): HMAC-SHA256 con una llave que NO vive en la base
--     (parámetro bankdoit.clave_seudonimo, desde BANKDOIT_CLAVE_SEUDONIMO
--     en .env). Es estable: el mismo usuario siempre da el mismo seudónimo,
--     así los resúmenes se pueden agrupar por persona sin saber quién es.
--     Sin la llave no se puede volver al usuario_id.
--   * extraer_apuestas_analitica(): las apuestas del fragmento con el
--     usuario y la clave de operación seudonimizados; sin alias, fotos,
--     saldos ni movimientos.
--   * bankdoit_analitica: rol de solo lectura que solo puede ejecutar la
--     extracción (sin acceso a tablas).
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE OR REPLACE FUNCTION seudonimo(p_valor TEXT)
RETURNS TEXT
LANGUAGE plpgsql STABLE SET search_path = public, pg_temp AS $$
DECLARE
    v_llave TEXT := NULLIF(current_setting('bankdoit.clave_seudonimo', true), '');
BEGIN
    IF v_llave IS NULL OR length(v_llave) < 32 THEN
        RAISE EXCEPTION 'llave_de_seudonimo_no_configurada'
            USING DETAIL = 'Define BANKDOIT_CLAVE_SEUDONIMO (32+ caracteres) en .env y recrea los contenedores.';
    END IF;
    RETURN 'u_' || substr(encode(hmac(p_valor, v_llave, 'sha256'), 'hex'), 1, 20);
END $$;
REVOKE ALL ON FUNCTION seudonimo(TEXT) FROM PUBLIC;

-- Mismas columnas que el CSV sintético de analytics/, para reutilizar la
-- limpieza y validación de procesar.py.
CREATE OR REPLACE FUNCTION extraer_apuestas_analitica()
RETURNS TABLE (apuesta_id BIGINT, usuario_id TEXT, partido_id BIGINT, clave_operacion TEXT,
               deporte TEXT, equipo_local TEXT, equipo_visitante TEXT, fecha_partido TIMESTAMPTZ,
               seleccion TEXT, monto NUMERIC, cuota NUMERIC, estado TEXT, origen TEXT,
               registrada_en TIMESTAMPTZ, resuelta_en TIMESTAMPTZ)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT a.apuesta_id,
           seudonimo('usuario:' || a.usuario_id),
           a.partido_id,
           seudonimo('clave:' || a.usuario_id || ':' || a.clave_operacion),
           d.nombre, el.nombre, ev.nombre, p.fecha_hora,
           a.seleccion, a.monto, a.cuota, a.estado, a.origen, a.registrada_en, a.resuelta_en
      FROM apuesta a
      JOIN partido p  ON p.partido_id = a.partido_id
      JOIN deporte d  ON d.deporte_id = p.deporte_id
      JOIN equipo el ON el.equipo_id = p.equipo_local_id
      JOIN equipo ev ON ev.equipo_id = p.equipo_visitante_id
     ORDER BY a.apuesta_id;
$$;
REVOKE ALL ON FUNCTION extraer_apuestas_analitica() FROM PUBLIC;

-- Rol de análisis (opcional: solo si hay contraseña).
SELECT format('CREATE ROLE bankdoit_analitica LOGIN PASSWORD %L', :'clave_analitica')
 WHERE :'clave_analitica' <> ''
   AND NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bankdoit_analitica') \gexec
SELECT format('ALTER ROLE bankdoit_analitica WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOINHERIT CONNECTION LIMIT 3 PASSWORD %L', :'clave_analitica')
 WHERE :'clave_analitica' <> '' \gexec
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'bankdoit_analitica') THEN
        EXECUTE format('GRANT CONNECT ON DATABASE %I TO bankdoit_analitica', current_database());
        GRANT USAGE ON SCHEMA public TO bankdoit_analitica;
        REVOKE ALL ON ALL TABLES IN SCHEMA public FROM bankdoit_analitica;
        GRANT SELECT ON fragmento_local TO bankdoit_analitica;
        GRANT EXECUTE ON FUNCTION extraer_apuestas_analitica() TO bankdoit_analitica;
        ALTER ROLE bankdoit_analitica SET default_transaction_read_only = on;
    END IF;
END $$;

COMMIT;
SELECT 'extracción seudonimizada lista en el fragmento ' || nombre AS resultado FROM fragmento_local;
