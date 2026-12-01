-- migrate:up

-- ---------------------------------------------------------------------------
-- Rol de la aplicación: no superusuario y sujeto a Row Level Security.
-- En desarrollo lo crea con login infra/postgres/init/01-roles.sh; si no existe
-- (por ejemplo en la nube) se crea aquí sin login y se le asigna después.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'erp_app') THEN
    CREATE ROLE erp_app NOLOGIN NOSUPERUSER NOBYPASSRLS;
  END IF;
END
$$;

CREATE TYPE estado_documento AS ENUM ('borrador', 'emitido', 'anulado');

-- ---------------------------------------------------------------------------
-- Organización (tenant) y empresas
-- ---------------------------------------------------------------------------
CREATE TABLE organizacion (
  id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre    text NOT NULL CHECK (length(btrim(nombre)) > 0),
  activa    boolean NOT NULL DEFAULT true,
  creado_en timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE empresa (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  organizacion_id bigint NOT NULL REFERENCES organizacion (id),
  razon_social    text NOT NULL CHECK (length(btrim(razon_social)) > 0),
  cuit            text NOT NULL CHECK (cuit ~ '^[0-9]{11}$'),
  activa          boolean NOT NULL DEFAULT true,
  creado_en       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organizacion_id, cuit),
  UNIQUE (id, organizacion_id)
);

-- ---------------------------------------------------------------------------
-- Usuarios y permisos (RBAC por empresa)
-- ---------------------------------------------------------------------------
CREATE TABLE usuario (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  organizacion_id bigint NOT NULL REFERENCES organizacion (id),
  email           text NOT NULL CHECK (length(btrim(email)) > 0),
  nombre          text NOT NULL CHECK (length(btrim(nombre)) > 0),
  password_hash   text NOT NULL,
  activo          boolean NOT NULL DEFAULT true,
  creado_en       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, organizacion_id)
);
CREATE UNIQUE INDEX usuario_email_uk ON usuario (lower(email));

-- Catálogo global de permisos, con formato modulo.entidad.accion
CREATE TABLE permiso (
  codigo      text PRIMARY KEY CHECK (codigo ~ '^[a-z_]+(\.[a-z_]+)+$'),
  descripcion text NOT NULL
);

CREATE TABLE rol (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  organizacion_id bigint NOT NULL REFERENCES organizacion (id),
  nombre          text NOT NULL CHECK (length(btrim(nombre)) > 0),
  UNIQUE (organizacion_id, nombre),
  UNIQUE (id, organizacion_id)
);

CREATE TABLE rol_permiso (
  organizacion_id bigint NOT NULL,
  rol_id          bigint NOT NULL,
  permiso_codigo  text NOT NULL REFERENCES permiso (codigo),
  PRIMARY KEY (rol_id, permiso_codigo),
  FOREIGN KEY (rol_id, organizacion_id) REFERENCES rol (id, organizacion_id)
);

CREATE TABLE usuario_empresa_rol (
  organizacion_id bigint NOT NULL,
  usuario_id      bigint NOT NULL,
  empresa_id      bigint NOT NULL,
  rol_id          bigint NOT NULL,
  PRIMARY KEY (usuario_id, empresa_id, rol_id),
  FOREIGN KEY (usuario_id, organizacion_id) REFERENCES usuario (id, organizacion_id),
  FOREIGN KEY (empresa_id, organizacion_id) REFERENCES empresa (id, organizacion_id),
  FOREIGN KEY (rol_id, organizacion_id)     REFERENCES rol (id, organizacion_id)
);

INSERT INTO permiso (codigo, descripcion) VALUES
  ('sistema.usuario.administrar', 'Crear, editar e inactivar usuarios'),
  ('sistema.empresa.administrar', 'Crear y editar empresas'),
  ('sistema.auditoria.ver',       'Consultar el registro de auditoría');

-- ---------------------------------------------------------------------------
-- Auditoría inmutable (sin FK a propósito: debe sobrevivir a cualquier cambio)
-- ---------------------------------------------------------------------------
CREATE TABLE auditoria (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  organizacion_id bigint,
  empresa_id      bigint,
  usuario_id      bigint,
  tabla           text NOT NULL,
  registro_id     text,
  accion          text NOT NULL CHECK (accion IN ('INSERT', 'UPDATE', 'DELETE')),
  datos_antes     jsonb,
  datos_despues   jsonb,
  creado_en       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX auditoria_busqueda_idx ON auditoria (organizacion_id, tabla, registro_id);
CREATE INDEX auditoria_creado_en_idx ON auditoria (creado_en);

CREATE FUNCTION auditoria_inmutable() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'La tabla auditoria es inmutable (operacion % no permitida)', TG_OP;
END
$$;

CREATE TRIGGER auditoria_sin_update_delete
  BEFORE UPDATE OR DELETE ON auditoria
  FOR EACH ROW EXECUTE FUNCTION auditoria_inmutable();

CREATE TRIGGER auditoria_sin_truncate
  BEFORE TRUNCATE ON auditoria
  FOR EACH STATEMENT EXECUTE FUNCTION auditoria_inmutable();

-- Trigger genérico: se asocia a toda tabla de negocio. Lee el usuario de la
-- variable de sesión app.usuario_id (la fija la aplicación por request).
CREATE FUNCTION auditar() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_antes   jsonb;
  v_despues jsonb;
  v_fila    jsonb;
  v_org     bigint;
  v_emp     bigint;
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    v_antes := to_jsonb(OLD) - 'password_hash';
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    v_despues := to_jsonb(NEW) - 'password_hash';
  END IF;

  v_fila := COALESCE(v_despues, v_antes);

  IF TG_TABLE_NAME = 'organizacion' THEN
    v_org := (v_fila ->> 'id')::bigint;
  ELSE
    v_org := (v_fila ->> 'organizacion_id')::bigint;
  END IF;

  IF TG_TABLE_NAME = 'empresa' THEN
    v_emp := (v_fila ->> 'id')::bigint;
  ELSE
    v_emp := (v_fila ->> 'empresa_id')::bigint;
  END IF;

  INSERT INTO auditoria
    (organizacion_id, empresa_id, usuario_id, tabla, registro_id, accion, datos_antes, datos_despues)
  VALUES
    (v_org, v_emp,
     NULLIF(current_setting('app.usuario_id', true), '')::bigint,
     TG_TABLE_NAME, v_fila ->> 'id', TG_OP, v_antes, v_despues);

  RETURN NULL;
END
$$;

CREATE TRIGGER trg_auditar AFTER INSERT OR UPDATE OR DELETE ON organizacion
  FOR EACH ROW EXECUTE FUNCTION auditar();
CREATE TRIGGER trg_auditar AFTER INSERT OR UPDATE OR DELETE ON empresa
  FOR EACH ROW EXECUTE FUNCTION auditar();
CREATE TRIGGER trg_auditar AFTER INSERT OR UPDATE OR DELETE ON usuario
  FOR EACH ROW EXECUTE FUNCTION auditar();
CREATE TRIGGER trg_auditar AFTER INSERT OR UPDATE OR DELETE ON rol
  FOR EACH ROW EXECUTE FUNCTION auditar();
CREATE TRIGGER trg_auditar AFTER INSERT OR UPDATE OR DELETE ON rol_permiso
  FOR EACH ROW EXECUTE FUNCTION auditar();
CREATE TRIGGER trg_auditar AFTER INSERT OR UPDATE OR DELETE ON usuario_empresa_rol
  FOR EACH ROW EXECUTE FUNCTION auditar();

-- ---------------------------------------------------------------------------
-- Regla "borrador sí se elimina, emitido o anulado no": se asocia con
-- BEFORE DELETE a cada tabla de documentos (que tengan columna estado).
-- ---------------------------------------------------------------------------
CREATE FUNCTION bloquear_borrado_documento() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.estado <> 'borrador' THEN
    RAISE EXCEPTION 'No se puede eliminar un documento % en %: debe anularse', OLD.estado, TG_TABLE_NAME;
  END IF;
  RETURN OLD;
END
$$;

-- ---------------------------------------------------------------------------
-- Aislamiento por organización (Row Level Security)
-- La aplicación fija SET LOCAL app.organizacion_id en cada request.
-- Sin esa variable la política no devuelve filas. organizacion y usuario no
-- llevan RLS porque el login busca al usuario por email antes de conocer su
-- organización.
-- ---------------------------------------------------------------------------
CREATE FUNCTION org_actual() RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT NULLIF(current_setting('app.organizacion_id', true), '')::bigint
$$;

ALTER TABLE empresa             ENABLE ROW LEVEL SECURITY;
ALTER TABLE rol                 ENABLE ROW LEVEL SECURITY;
ALTER TABLE rol_permiso         ENABLE ROW LEVEL SECURITY;
ALTER TABLE usuario_empresa_rol ENABLE ROW LEVEL SECURITY;
ALTER TABLE auditoria           ENABLE ROW LEVEL SECURITY;

CREATE POLICY aislamiento_organizacion ON empresa
  USING (organizacion_id = org_actual()) WITH CHECK (organizacion_id = org_actual());
CREATE POLICY aislamiento_organizacion ON rol
  USING (organizacion_id = org_actual()) WITH CHECK (organizacion_id = org_actual());
CREATE POLICY aislamiento_organizacion ON rol_permiso
  USING (organizacion_id = org_actual()) WITH CHECK (organizacion_id = org_actual());
CREATE POLICY aislamiento_organizacion ON usuario_empresa_rol
  USING (organizacion_id = org_actual()) WITH CHECK (organizacion_id = org_actual());
CREATE POLICY lectura_organizacion ON auditoria
  FOR SELECT USING (organizacion_id = org_actual());

-- ---------------------------------------------------------------------------
-- Permisos del rol de aplicación. Sin DELETE por defecto: borrar es excepción.
-- ---------------------------------------------------------------------------
GRANT USAGE ON SCHEMA public TO erp_app;
GRANT SELECT, INSERT, UPDATE ON organizacion, empresa, usuario, rol TO erp_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON rol_permiso, usuario_empresa_rol TO erp_app;
GRANT SELECT ON permiso, auditoria TO erp_app;
GRANT EXECUTE ON FUNCTION org_actual() TO erp_app;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE ON TABLES TO erp_app;

-- migrate:down
-- Solo para desarrollo. En producción se corrige hacia adelante o se restaura un backup.
DROP TABLE IF EXISTS usuario_empresa_rol;
DROP TABLE IF EXISTS rol_permiso;
DROP TABLE IF EXISTS permiso;
DROP TABLE IF EXISTS rol;
DROP TABLE IF EXISTS usuario;
DROP TABLE IF EXISTS empresa;
DROP TABLE IF EXISTS auditoria;
DROP TABLE IF EXISTS organizacion;
DROP FUNCTION IF EXISTS bloquear_borrado_documento();
DROP FUNCTION IF EXISTS auditar();
DROP FUNCTION IF EXISTS auditoria_inmutable();
DROP FUNCTION IF EXISTS org_actual();
DROP TYPE IF EXISTS estado_documento;
