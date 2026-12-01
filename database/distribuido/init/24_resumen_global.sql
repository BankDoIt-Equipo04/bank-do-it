\set ON_ERROR_STOP on
BEGIN;
CREATE OR REPLACE FUNCTION resumen_global_fragmento()
RETURNS TABLE(deporte text, partido_id bigint, estado text, apuestas bigint, monto_centavos bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
    SELECT d.nombre::text, p.partido_id, a.estado::text, count(a.apuesta_id),
           coalesce(sum(a.monto) * 100, 0)::bigint
    FROM deporte d
    LEFT JOIN partido p ON p.deporte_id = d.deporte_id
    LEFT JOIN apuesta a ON a.partido_id = p.partido_id
    GROUP BY d.nombre, p.partido_id, a.estado
$$;
REVOKE ALL ON FUNCTION resumen_global_fragmento() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION resumen_global_fragmento() TO bankdoit_api;
COMMIT;
