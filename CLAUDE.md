# ERP web multiempresa (Argentina): guía para agentes

Lee este archivo completo antes de tocar código. Las reglas de "Reglas innegociables" no se negocian dentro de una tarea: si una tarea las contradice, detente y pregunta al dueño del proyecto.

## Qué estamos construyendo

ERP web que corre en el navegador, desplegable en múltiples plataformas con Docker. Módulos: **contabilidad, ventas, compras, stock e impuestos**. Es **multiempresa** y la localización fiscal es **Argentina**. La integración con facturación electrónica de ARCA se hace al final (ver "Fuera de alcance por ahora").

## Stack

Decidido:
- **PostgreSQL 17** (en Docker en local; el mismo motor en la nube después).
- **Migraciones SQL puras versionadas con dbmate** (`db/migrations/`). El esquema nunca se cambia a mano desde un cliente gráfico.
- **TypeScript de punta a punta.** Backend y frontend **separados**; el contrato entre ambos es una API REST.
- **Docker / docker compose** para todo el entorno. La configuración va en variables de entorno.
- **Monolito modular** (un solo backend, módulos internos con límites claros).

Pendiente de confirmar con el dueño (no decidir en silencio; resolver con la skill `brainstorming` y dejar un ADR en `docs/decisiones.md`):
- Framework del backend (propuesta: NestJS o Fastify).
- Acceso a datos (propuesta: Kysely, SQL-first, en lugar de un ORM que oculte el SQL).
- Frontend (propuesta: React + Vite + TypeScript).
- Autenticación (sesiones con cookie httpOnly vs JWT).

## Estructura objetivo del repo

```
apps/api/            backend (módulos en src/modulos/*)
apps/web/            frontend
packages/shared/     tipos y esquemas compartidos
db/migrations/       migraciones SQL (dbmate)
infra/postgres/init/ scripts de primer arranque de la base
docs/decisiones.md   decisiones de arquitectura (ADR)
docker-compose.yml
```

## Comandos

```
cp .env.example .env                       # primera vez; cambia las contraseñas
docker compose up -d                       # base de datos + migraciones pendientes
docker compose run --rm migrate new nombre # crea una migración nueva
docker compose run --rm migrate down       # revierte la última (SOLO en desarrollo)
docker compose exec db sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' > backups/antes-de-cambio.sql
```

## Reglas innegociables

### Datos
1. **Dinero:** `NUMERIC(19,4)`. Cantidades: `NUMERIC(18,6)`. Tipos de cambio: `NUMERIC(19,6)`. Nunca `float`, `real`, `double` ni `number` de JavaScript para importes: usar una librería decimal (decimal.js) y enviar los importes como **string** en la API.
2. **Fechas:** `timestamptz` (UTC). Fecha contable: `date`. Mostrar en `America/Argentina/Buenos_Aires`.
3. **Nombres:** tablas y columnas en español, `snake_case`, tablas en singular (`factura`, `cliente`).
4. **Claves:** PK `bigint GENERATED ALWAYS AS IDENTITY`. FK siempre declaradas. `NOT NULL` por defecto. Invariantes de negocio como `CHECK` en la base, no solo en el código.
5. **Moneda:** ARS como moneda base. Cada documento guarda su moneda y el tipo de cambio usado.

### Multiempresa (dos niveles)
- **Organización** (el "tenant"): agrupa varias **empresas** (cada una con su CUIT). Nada se comparte entre organizaciones.
- **Compartido a nivel organización:** artículos, clientes, proveedores y plan de cuentas. Estas tablas llevan `organizacion_id`.
- **Propio de cada empresa:** documentos, asientos, stock y depósitos, cuenta corriente, numeración, parámetros fiscales e impositivos, permisos. Estas tablas llevan `organizacion_id` **y** `empresa_id`, con FK compuesta `(empresa_id, organizacion_id) -> empresa(id, organizacion_id)`.
- Los índices únicos de negocio incluyen siempre la empresa (ej.: número de comprobante único por empresa y punto de venta).

### Seguridad
- **Row Level Security** por `organizacion_id` en toda tabla de negocio. La aplicación se conecta como `erp_app` (no superusuario). En cada request, dentro de una transacción: `SET LOCAL app.organizacion_id = ...` y `SET LOCAL app.usuario_id = ...`. Toda funcionalidad nueva incluye un test que pruebe que una organización no ve datos de otra.
- **Permisos (RBAC):** cada endpoint verifica un permiso con formato `modulo.entidad.accion` (ej.: `ventas.factura.anular`) sobre la empresa activa del usuario.
- **Auditoría:** todo cambio en tablas de negocio pasa por el trigger `auditar()`. La tabla `auditoria` es inmutable (no se actualiza ni se borra) y nunca guarda contraseñas.
- Nunca secretos ni `.env` en el repo.

### Documentos: borrador, emitido, anulado
- **Borrador:** editable y **eliminable físicamente**.
- **Emitido:** inmutable. No se edita ni se elimina. Solo se puede **anular**.
- **Anulado:** el documento **sigue visible en el historial con una marca clara**. La anulación se hace en una sola transacción: cambia el estado, registra `anulado_en`, `anulado_por`, `motivo_anulacion` (obligatorios) y genera sus reversiones (contra-asiento, reingreso de stock, ajuste de cuenta corriente). El número de un documento anulado **no se reutiliza**.
- Columnas estándar de documento:
  ```sql
  estado estado_documento NOT NULL DEFAULT 'borrador',
  anulado_en timestamptz, anulado_por bigint, motivo_anulacion text,
  CHECK ((estado = 'anulado') = (anulado_en IS NOT NULL AND anulado_por IS NOT NULL AND motivo_anulacion IS NOT NULL))
  ```
  y el trigger `bloquear_borrado_documento` (solo permite `DELETE` de borradores).
- **Datos maestros** (cliente, artículo, proveedor, cuenta): no se borran, se **inactivan** (`activo = false`). Solo se eliminan físicamente si nunca tuvieron movimientos.
- `erp_app` no tiene permiso `DELETE` por defecto; se concede tabla por tabla solo donde corresponde.

### Contabilidad
- **Partida doble:** todo asiento cumple debe = haber, validado en la base con un *constraint trigger*, no solo en el código.
- Los asientos son inmutables. Una corrección se hace con un **contra-asiento**.
- Los períodos cerrados no aceptan movimientos.

### Stock
- Los movimientos de stock son inmutables (tipo kardex). El saldo se deriva de los movimientos. Nunca se edita una cantidad directamente.

### Migraciones y reversibilidad
1. Una migración ya aplicada o mergeada **nunca se edita**: se agrega otra.
2. Cada migración tiene `-- migrate:up` y `-- migrate:down`. El `down` es una ayuda de desarrollo. En producción se corrige hacia adelante o se restaura un backup.
3. PostgreSQL ejecuta el DDL dentro de transacción: si una migración falla, se revierte completa.
4. **Antes de aplicar migraciones en un entorno con datos reales, backup obligatorio.**
5. Los cambios destructivos van en **dos pasos**: primero se agrega lo nuevo y se migran los datos (expandir); cuando está verificado, en una migración posterior se elimina lo viejo (contraer). Nunca `DROP COLUMN` o `DROP TABLE` con datos en la misma migración que crea el reemplazo.

## Módulos y límites

Módulos: `contabilidad`, `ventas`, `compras`, `stock`, `impuestos`, más `sistema` (usuarios, roles, empresas, auditoría).

- Cada módulo expone una API pública (`index.ts`). **Prohibido importar archivos internos de otro módulo y prohibido consultar tablas de otro módulo.**
- La comunicación entre módulos es por servicios exportados o eventos de dominio (ej.: al emitir una factura de venta, `ventas` publica un evento que consumen `stock` y `contabilidad`).
- `impuestos` es un **servicio compartido** que consultan ventas, compras y contabilidad. Alícuotas, montos y vigencias son **datos configurables**, nunca constantes en el código.

## Cómo trabajar (Superpowers y Git)

- Toda funcionalidad nueva empieza con `brainstorming`, sigue con un plan (`writing-plans`) y se implementa con TDD.
- `main` está protegida: solo entra código por Pull Request con CI en verde (lint, tipos, tests).
- Ramas cortas por funcionalidad. Commits convencionales (`feat:`, `fix:`, `docs:`, `refactor:`, `test:`).
- Un solo flujo completo y sólido antes de ampliar módulos (cotización → venta → stock → factura → asiento).
- Si algo es ambiguo o choca con estas reglas, pregunta; no improvises.

## Fuera de alcance por ahora

- **Facturación electrónica ARCA:** no implementar todavía. El dueño aportará su estructura y se integrará en el módulo de facturación al final, mediante un adaptador aislado. Sí se reserva desde ya: `cliente.condicion_iva` obligatoria, y los documentos de venta deben poder extenderse con datos fiscales sin romper el modelo. No inventar estructuras fiscales.
