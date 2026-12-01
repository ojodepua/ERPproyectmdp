# Decisiones de arquitectura

Cada decisión indica qué se decidió, por qué y qué implica. Si una decisión cambia, se agrega una nueva entrada que la reemplaza; no se reescribe la historia.

## ADR-001: Monolito modular
- **Decisión:** un solo backend con módulos internos: contabilidad, ventas, compras, stock, impuestos y sistema.
- **Motivo:** equipo chico, una sola base de datos transaccional, despliegue simple. Los límites entre módulos permiten extraer alguno en el futuro.
- **Implica:** un módulo no importa internals ni consulta tablas de otro. `impuestos` es un servicio compartido.

## ADR-002: PostgreSQL desde el primer día
- **Decisión:** PostgreSQL 17, en Docker en local y el mismo motor en la nube.
- **Motivo:** el DDL es transaccional (una migración fallida se revierte completa), soporta Row Level Security y la migración local -> nube es restaurar un backup y cambiar la conexión.
- **Implica:** cliente gráfico compatible (DBeaver, pgAdmin o DataGrip). SQLyog no sirve para PostgreSQL.

## ADR-003: Esquema solo por migraciones versionadas (dbmate)
- **Decisión:** todo cambio de estructura es un archivo SQL en `db/migrations/`. Prohibido modificar el esquema a mano.
- **Motivo:** reproducibilidad entre local, pruebas y nube; trazabilidad en Git.
- **Implica:** reversibilidad por `down` (solo desarrollo), backups antes de producción y cambios destructivos en dos pasos.

## ADR-004: Backend y frontend separados por API
- **Decisión:** SPA en el navegador y API REST.
- **Motivo:** tras un login no se necesita SEO; la API permite luego app móvil e integraciones.

## ADR-005: Docker para el despliegue
- **Decisión:** todo corre con `docker compose` en local; las mismas imágenes en la nube.
- **Implica:** configuración por variables de entorno; sin secretos en el repo.

## ADR-006: Multiempresa en dos niveles con catálogos compartidos
- **Decisión:** Organización -> Empresas (cada una con CUIT). Artículos, clientes, proveedores y plan de cuentas se comparten dentro de la organización. Documentos, asientos, stock, saldos, numeración y parámetros fiscales son por empresa. Nada se comparte entre organizaciones.
- **Motivo:** cubre un grupo con varias razones sociales y, si el producto se vende a terceros, cada cliente es una organización aislada.
- **Implica:** `organizacion_id` en todo; `empresa_id` en lo transaccional con FK compuesta; RLS por organización.

## ADR-007: Documentos con estado y anulación visible
- **Decisión:** borrador (eliminable) -> emitido (inmutable) -> anulado (visible en el historial con marca; genera reversiones). Maestros se inactivan.
- **Motivo:** integridad referencial, conservación legal de registros y auditoría. La anulación nunca borra.

## ADR-008: Dinero en NUMERIC y librería decimal
- **Decisión:** `NUMERIC(19,4)` en base de datos y decimal.js en código; importes como string en la API.

## ADR-009: Contabilidad por partida doble con asientos inmutables
- **Decisión:** debe = haber validado en la base; correcciones por contra-asiento; períodos cerrables.

## ADR-010: Auditoría inmutable por trigger
- **Decisión:** trigger genérico `auditar()` sobre tablas de negocio; `auditoria` no admite UPDATE, DELETE ni TRUNCATE y no guarda contraseñas.

## ADR-011: ARCA al final
- **Decisión:** la facturación electrónica se integra como último módulo, detrás de un adaptador aislado. Se reserva `cliente.condicion_iva` obligatoria desde el diseño.

## Pendientes de decidir
- Framework del backend, acceso a datos, frontend y autenticación (ver propuestas en `CLAUDE.md`).
- Si cada empresa puede tener un subconjunto o variantes del plan de cuentas compartido (propuesta: cuentas compartidas más una tabla de habilitación por empresa).
- Política de backups y retención en la nube, y plazos de conservación a validar con el contador.
