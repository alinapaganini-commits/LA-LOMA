# Plantilla de caja

App web para llevar la caja de un local chico: plata, adelantos, personal, pagos a proveedores, cobros, temas internos y usuarios con permisos.

- Toda la app está en `index.html` (HTML + CSS + JavaScript en un solo archivo, sin compilar). Se publica con GitHub Pages.
- Los datos viven en Supabase y solo se ven con usuario y contraseña.
- `supabase/instalar.sql` crea toda la base (tablas, permisos, funciones) en un proyecto nuevo, sin datos.
- Los datos del negocio (nombre, razón social, RUT, dirección) y la conexión a Supabase se cambian arriba de todo del `<script>` de `index.html`, en `NEGOCIO`, `SUPABASE_URL` y `SUPABASE_KEY`.

Instrucciones para Claude y para adaptar la app: ver `CLAUDE.md`.
