# CLAUDE.md: plantilla de caja

Esta app nació como la caja de un restorán y se comparte como base para otros negocios chicos.
Quien la usa no es programador: hablale en español rioplatense (vos), claro y sin jerga, y mostrale capturas o ejemplos antes de cambios grandes.

## Estructura

- `index.html`: toda la app. Un solo archivo con `<style>`, el HTML base y un `<script>` grande. No hay build, ni npm, ni framework. Librerías por CDN (jsdelivr): `supabase-js` al cargar y `jsPDF` + `jspdf-autotable` solo cuando se arma un PDF (`cargarScript`).
- Arriba del `<script>`: `NEGOCIO` (nombre, razón social, RUT, dirección, textos de recibos), `SUPABASE_URL` y `SUPABASE_KEY` (la *publishable key*, nunca la secret).
- El logo está embebido en base64 en `<img class="logo">` (JPEG). Los PDF lo toman de ahí. Para cambiarlo, reemplazar ese base64 por el del logo nuevo (JPEG, apaisado ~5:3).
- `supabase/instalar.sql`: base completa. Correr una vez en el SQL Editor de un proyecto nuevo. Se puede volver a correr sin romper nada.
- `.nojekyll`: para que GitHub Pages sirva el archivo tal cual.

### Cómo está armado el código
- Estado global `S` (una lista por tabla, ver `COLS`) y `S.cfg` (cotización del dólar, etc., en la tabla `config`).
- `makeDb()` envuelve Supabase con una interfaz tipo colección: `save(col, id, datos)`, `patch(col, id, cambios)`, borrar, y escucha en tiempo real (`postgres_changes`), así todos los aparatos se actualizan solos.
- Pestañas: `TABS` (lo que se ve) y `SECS` (permisos por sección). Cada pestaña tiene su función que arma el HTML como texto (`innerHTML` con template strings) y los clics se manejan por `data-act` en un solo listener.
- Siempre escapar lo que viene del usuario con `esc()` antes de meterlo en HTML.
- Fechas en `aaaa-mm-dd` en la base y `dd/mm/aaaa` en pantalla (`fmtD`). Montos con `pesos()` / `usd()`.
- PDF: comprobantes A4 en dos mitades (original y copia) con firma y aclaración, y listados con `autoTable`. Pie de página con `NEGOCIO.nombre`.

### Base de datos
- Columnas en camelCase entre comillas (`"fechaPago"`), igual que los campos de la app.
- `perfiles`: un perfil por usuario de Auth. El primer usuario creado queda **admin**. El admin crea los demás en la pestaña Usuarios (función `crear_usuario`). Cualquier otro usuario que aparezca en Auth (por ejemplo, alguien que se registre solo) nace **desactivado** y sin acceso. Igual conviene desactivar "Allow new users to sign up" en Supabase > Authentication.
- Permisos por sección en `perfiles.permisos` (`{"secciones": {"caja": "ver"|"cargar"|"editar"}, "privado": {"sueldos": true, ...}}`), chequeados en la base con RLS usando `nivel(sección)` (0 nada, 1 ver, 2 cargar, 3 editar) y `privado(grupo)`.
- Datos sensibles del personal (sueldo, documento, teléfono, cuenta) van en `personalPrivado`, aparte, con su propio permiso.
- Cuenta corriente de proveedores: cada factura en `comprobantesProveedor` se suma sola (triggers `cc_*`) a una única línea pendiente por proveedor y moneda en `pagos`.
- Fotos/PDF de comprobantes de pago en el bucket privado `comprobantes-pagos`.
- Cada tabla nueva: RLS activado, políticas con `nivel()`, `grant` a `authenticated` y agregarla a la publicación `supabase_realtime`. Guardar el SQL nuevo en `supabase/` y agregarlo también a `instalar.sql`.

## Estilo
- Claro y sobrio: fondo `#f5f4f2`, tarjetas blancas, acento naranja `#d9561e` (variable `--accent`), verde/amarillo/rojo para estados. Modo oscuro automático. Colores en variables CSS de `:root`.
- Títulos en Cinzel, texto en Inter (Google Fonts).
- Pensada para celular primero: tarjetas en columna, pestañas desplazables con flechas ‹ ›, botones grandes.
- Listas largas: se ven los últimos 7 y un botón "Expandir lista".
- Textos de la app en español, frases cortas y concretas ("Marcar pagado", "Guardar nota").

## Reglas
1. **Nunca** subir al repo datos reales: nombres de empleados, sueldos, documentos, teléfonos, cuentas bancarias, contraseñas o claves secretas. Los datos van solo en Supabase. La única clave que puede ir en `index.html` es la *publishable key*.
2. Antes de cambiar algo que se nota (pantallas, cálculos, permisos), contarle a la dueña qué vas a cambiar y esperar el OK. Las dudas, de a una, con opciones.
3. Trabajar en una rama y abrir un pull request; la página se publica desde `main` cuando se aprueba.
4. Cambios en la base: escribir el SQL, dárselo para que lo corra en Supabase > SQL Editor, y recién después publicar la parte de la app que lo usa.
5. No borrar datos por SQL: si hay que borrar, que lo haga desde la app.
6. Probar en celular y compu antes de dar algo por terminado.

## Para adaptarla a una panadería (lista de cambios sugeridos)
Hacerlos de a uno, con el OK de la dueña en cada paso.

1. **Datos del negocio**: completar `NEGOCIO` (nombre, razón social, RUT, dirección, celular) y cambiar el logo.
2. **Conexión**: poner `SUPABASE_URL` y `SUPABASE_KEY` del proyecto nuevo.
3. **Sacar lo que no se usa** (quitar la pestaña de `TABS`/`SECS` alcanza para empezar):
   - Propinas (es de restorán).
   - "Nuevos para pasar a Drive" en Ajustes (era un pase a una planilla de Google, no viene armado).
   - Marcar alta/baja en BPS, carné de manipulador, período de prueba de 90 días: dejar o sacar según cómo maneje el personal.
4. **Sectores del personal**: cambiar las listas `["Sala","Cocina","Barra",...]` por los de la panadería (Producción, Mostrador, Reparto, Limpieza...).
5. **Productos** (nuevo): tabla `productos` (nombre, categoría, unidad, precio, activo) y pestaña para cargarlos y editarlos. Precios con historial si los cambian seguido.
6. **Ventas / caja del día** (adaptar Caja): cierre por turno (mañana/tarde), formas de cobro (efectivo, débito, crédito, transferencia, Mercado Pago) y arqueo.
7. **Pedidos y encargos** (nuevo): tabla `pedidos` (cliente, teléfono, fecha y hora de entrega, productos y cantidades, seña, saldo, estado Pendiente / Listo / Entregado). Lista del día y de mañana arriba de todo, y comprobante en PDF con la seña (se puede partir de la pestaña Cobros).
8. **Proveedores e insumos**: Proveedores y Pagos sirven tal cual (harina, levadura, envases, gas...). Opcional: tabla `insumos` con stock mínimo y aviso cuando falta.
9. **Producción** (opcional): planilla de cuánto hornear por día según pedidos + venta habitual.
10. **Cobros**: la pestaña arma un recibo con "mayores" y "niños" (era para eventos). Cambiar a lista de productos o a un monto con concepto.
11. **Moneda**: la app maneja pesos y dólares con cotización fija en Ajustes. Si no usan dólares, se puede esconder.
