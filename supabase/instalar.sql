-- =========================================================================
-- Plantilla de caja: base de datos completa en Supabase (Postgres).
-- Correr UNA sola vez en un proyecto nuevo: Supabase > SQL Editor > pegar todo > Run.
-- Crea tablas, permisos (RLS), funciones, tiempo real y el depósito de comprobantes.
-- No trae datos. El PRIMER usuario que se cree queda como administrador.
-- Las columnas van en camelCase entre comillas para coincidir con los campos de la app.
-- =========================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- usuarios y permisos ----------
create table if not exists public.perfiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nombre text not null default '',
  email text,
  rol text not null default 'lectura' check (rol in ('admin','carga','lectura')),
  activo boolean not null default true,
  creado timestamptz not null default now(),
  permisos jsonb not null default '{}'::jsonb
);

-- Cada usuario nuevo de Auth recibe un perfil. El primero que se crea es admin.
-- Los demás nacen desactivados y sin rol propio: solo quedan habilitados si los crea el admin
-- desde la pestaña Usuarios (crear_usuario). Así nadie puede registrarse solo y entrar.
create or replace function public.nuevo_perfil() returns trigger
language plpgsql security definer set search_path = public as $$
declare primero boolean := (select count(*) from public.perfiles) = 0;
begin
  insert into public.perfiles (id, email, nombre, rol, activo)
  values (new.id, new.email,
          coalesce(new.raw_user_meta_data->>'nombre', split_part(new.email, '@', 1)),
          case when primero then 'admin' else 'lectura' end,
          primero);
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.nuevo_perfil();

create or replace function public.mi_rol() returns text
language sql stable security definer set search_path = public as $$
  select rol from public.perfiles where id = auth.uid() and activo
$$;

-- Nivel por sección: 0 nada, 1 ver, 2 cargar, 3 editar. Admin = 3 en todo.
-- perfiles.permisos = {"secciones": {"caja": "editar", "pagos": "ver", ...}, "privado": {"sueldos": true, ...}, "bps": true}
create or replace function public.nivel(sec text) returns integer
language sql stable security definer set search_path = public as $$
  select case
    when p.rol = 'admin' then 3
    when jsonb_typeof(p.permisos->'secciones') = 'object' then
      case p.permisos->'secciones'->>sec when 'editar' then 3 when 'cargar' then 2 when 'ver' then 1 else 0 end
    when p.rol = 'carga' then 3
    when p.rol = 'lectura' then 1
    else 0 end
  from public.perfiles p where p.id = auth.uid() and p.activo
$$;

create or replace function public.privado(grupo text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(p.rol = 'admin' or coalesce((p.permisos->'privado'->>grupo)::boolean, false), false)
  from public.perfiles p where p.id = auth.uid() and p.activo
$$;

create or replace function public.grupo_privado(campo text) returns text
language sql immutable as $$
  select case when campo in ('sueldoLiquido','sueldoNominal') then 'sueldos'
              when campo in ('documento','telefono','nacimiento') then 'documentos'
              when campo in ('email','domicilio','emergenciaNombre','emergenciaTel') then 'contacto'
              else 'cuentas' end
$$;

-- Alta y edición de usuarios desde la pestaña Usuarios (solo admin).
create or replace function public.crear_usuario(p_email text, p_password text, p_nombre text, p_rol text) returns uuid
language plpgsql security definer set search_path = public, auth, extensions as $$
declare uid uuid := gen_random_uuid();
begin
  if public.mi_rol() is distinct from 'admin' then raise exception 'Solo un administrador puede crear usuarios'; end if;
  if p_rol not in ('admin','carga','lectura') then raise exception 'Rol no válido'; end if;
  if length(coalesce(p_password,'')) < 8 then raise exception 'La contraseña tiene que tener al menos 8 caracteres'; end if;
  if exists (select 1 from auth.users where lower(email) = lower(p_email)) then raise exception 'Ya existe un usuario con ese email'; end if;
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change)
  values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', lower(p_email),
    crypt(p_password, gen_salt('bf')), now(),
    '{"provider":"email","providers":["email"]}', jsonb_build_object('nombre', p_nombre, 'rol', p_rol), now(), now(),
    '', '', '', '');
  insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  values (gen_random_uuid(), uid, uid::text, jsonb_build_object('sub', uid::text, 'email', lower(p_email), 'email_verified', true),
    'email', now(), now(), now());
  update public.perfiles set rol = p_rol, activo = true where id = uid;
  return uid;
end $$;

create or replace function public.editar_usuario(p_id uuid, p_nombre text, p_email text, p_password text default null) returns void
language plpgsql security definer set search_path = public, auth, extensions as $$
declare v_email text := lower(trim(p_email));
begin
  if public.mi_rol() is distinct from 'admin' then raise exception 'Solo un administrador puede editar usuarios'; end if;
  if coalesce(trim(p_nombre), '') = '' then raise exception 'Poné el nombre'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'El email no es válido'; end if;
  if exists (select 1 from auth.users where lower(email) = v_email and id <> p_id) then raise exception 'Ya existe otro usuario con ese email'; end if;
  if p_password is not null and p_password <> '' and length(p_password) < 8 then raise exception 'La contraseña tiene que tener al menos 8 caracteres'; end if;
  update auth.users set email = v_email,
    encrypted_password = case when coalesce(p_password, '') <> '' then crypt(p_password, gen_salt('bf')) else encrypted_password end,
    raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('nombre', trim(p_nombre)),
    updated_at = now()
  where id = p_id;
  if not found then raise exception 'No existe ese usuario'; end if;
  update auth.identities set identity_data = coalesce(identity_data, '{}'::jsonb) || jsonb_build_object('email', v_email), updated_at = now()
  where user_id = p_id and provider = 'email';
  update public.perfiles set nombre = trim(p_nombre), email = v_email where id = p_id;
end $$;

-- ---------- tablas de la app ----------
create table if not exists public.personal (
  id text primary key default gen_random_uuid()::text,
  nombre text not null, apellido text, sector text, cargo text, alta date, baja date, "bajaMotivo" text,
  laudo boolean default false, horario text, contrato text, notas text,
  "altaBps" date, "altaBpsPor" text, "bajaBps" date, "bajaBpsPor" text, "fechaAltaBps" date,
  "carneSalud" date, "carneManipulador" date,
  prueba90 text check (prueba90 in ('Queda','No queda')), "prueba90Fecha" date, "prueba90Por" text,
  actualizado timestamptz default now()
);
-- Datos sensibles del personal (sueldo, documento, teléfono, cuenta...), con permiso aparte.
create table if not exists public."personalPrivado" (
  id text primary key,
  persona text not null references public.personal(id) on delete cascade,
  campo text not null check (campo in ('sueldoLiquido','sueldoNominal','documento','telefono','cuenta','banco','nacimiento','email','domicilio','emergenciaNombre','emergenciaTel')),
  valor text not null,
  actualizado timestamptz default now()
);
create table if not exists public.movimientos (
  id text primary key default gen_random_uuid()::text,
  fecha date not null, turno text, tipo text not null, categoria text, concepto text,
  persona text, monto numeric not null, moneda text default '$', cotizacion numeric, dolares numeric,
  "formaPago" text, notas text, "cargadoPor" text, estado text not null default 'Pagado',
  "pagoId" text, "semanaPropina" text, "empleadoId" text, cuenta text,
  actualizado timestamptz default now()
);
create table if not exists public.adelantos (
  id text primary key default gen_random_uuid()::text,
  empleado text not null, "personaId" text references public.personal(id) on delete set null,
  fecha date, turno text, monto numeric not null, dolares numeric, cotizacion numeric,
  estado text default 'Entregado', descontado boolean default false, "descontadoFecha" date,
  origen text not null default 'Fondo de dueños', notas text,
  actualizado timestamptz default now()
);
create table if not exists public."cajaFuerte" (
  id text primary key default gen_random_uuid()::text,
  fecha date, tipo text, pesos numeric, dolares numeric, cotizacion numeric, motivo text,
  "pagoId" text, estado text, "semanaPropina" text, "empleadoId" text,
  actualizado timestamptz default now()
);
create table if not exists public.arqueos (
  id text primary key default gen_random_uuid()::text,
  fecha date, turno text, responsable text, cuenta text not null default 'Fondo de dueños',
  "saldoSistema" numeric, contado numeric, "saldoUsd" numeric, "contadoUsd" numeric, lotes numeric, comentario text,
  creado timestamptz default now(), actualizado timestamptz default now()
);
create table if not exists public.propinas (
  id text primary key, fecha date not null, turno text not null, monto numeric,
  actualizado timestamptz default now()
);
create table if not exists public."semanasPropina" (
  id text primary key, acreditada boolean default false, entregada boolean default false, recibe text,
  actualizado timestamptz default now()
);
create table if not exists public."propinasEfectivo" (
  id text primary key default gen_random_uuid()::text,
  "semanaPropina" text not null, fecha date, monto numeric, moneda text default '$', cotizacion numeric,
  estado text default 'Pendiente', notas text, "cargadoPor" text,
  actualizado timestamptz default now()
);
create table if not exists public.pagos (
  id text primary key default gen_random_uuid()::text,
  proveedor text not null, tipo text, concepto text, monto numeric, moneda text default '$',
  vencimiento date, estado text default 'Pendiente', "fechaPago" date, "pagadoDesde" text,
  formas jsonb not null default '[]'::jsonb, repetir text, notas text, "notasTema" text,
  automatico boolean not null default false, referencia text, "comprobanteArchivo" text,
  "cargadoSistema" boolean not null default false, "cargadoSistemaPor" text, "cargadoSistemaEn" timestamptz,
  actualizado timestamptz default now()
);
create table if not exists public.proveedores (
  id text primary key default gen_random_uuid()::text,
  nombre text not null, tipo text, rut text, "nroCliente" text, contacto text, telefono text, email text,
  banco text, cuenta text, titular text, notas text, "estadoCuenta" date, "cargadoPor" text,
  creado timestamptz default now(), actualizado timestamptz default now()
);
create unique index if not exists proveedores_nombre_unico on public.proveedores (lower(trim(nombre)));
create table if not exists public."comprobantesProveedor" (
  id text primary key default gen_random_uuid()::text,
  proveedor text not null,
  tipo text not null default 'Factura' check (tipo in ('Factura','Nota de crédito','Entrega a cuenta')),
  numero text, fecha date, vence date, monto numeric not null check (monto >= 0), moneda text not null default '$',
  "aplicaA" text, "pagoId" text references public.pagos(id) on delete set null, notas text, "cargadoPor" text,
  creado timestamptz default now(), actualizado timestamptz default now()
);
create index if not exists comprobantes_prov_nombre on public."comprobantesProveedor" (lower(trim(proveedor)));
create index if not exists comprobantes_prov_pago on public."comprobantesProveedor" ("pagoId");
create table if not exists public."pendientesDrive" (
  id text primary key, tipo text, nombre text, desde text, fecha date,
  resuelto boolean default false, "resueltoFecha" date, actualizado timestamptz default now()
);
create table if not exists public.temas (
  id text primary key default gen_random_uuid()::text,
  titulo text not null, detalle text, responsable text, "fechaLimite" date,
  estado text not null default 'Abierto' check (estado in ('Abierto','Resuelto')), "resueltoFecha" date,
  creado timestamptz default now(), actualizado timestamptz default now()
);
create table if not exists public."temasNovedades" (
  id text primary key default gen_random_uuid()::text,
  tema text not null references public.temas(id) on delete cascade,
  texto text not null check (length(trim(texto)) > 0),
  autor text, "autorId" uuid,
  creado timestamptz not null default now(), actualizado timestamptz default now()
);
create index if not exists "temasNovedades_tema_idx" on public."temasNovedades" (tema, creado);
create table if not exists public.cobros (
  id text primary key default gen_random_uuid()::text,
  cliente text, fecha date, concepto text, moneda text not null default '$' check (moneda in ('US$','$')),
  "pMay" numeric, "cMay" numeric, "pNin" numeric, "cNin" numeric, total numeric not null, celular text, "cargadoPor" text,
  creado timestamptz default now(), actualizado timestamptz default now()
);
create table if not exists public.liquidaciones (
  id text primary key references public.personal(id) on delete cascade,
  estado text not null default 'Pendiente' check (estado in ('Pendiente','Pagada')),
  "fechaPago" date, monto numeric, origen text, notas text, "movId" text, "movCol" text, "cargadoPor" text,
  "reciboFirmado" boolean not null default false, "fechaFirma" date,
  actualizado timestamptz default now()
);
create table if not exists public."diasLibres" (
  id text primary key, "personaId" text references public.personal(id) on delete set null,
  empleado text not null, tipo text not null default 'Horas', cantidad numeric not null,
  fecha date not null default current_date, "diasTrabajados" text, "paraCuando" text,
  estado text not null default 'Pendiente', "fechaTomado" date, "deId" text,
  actualizado timestamptz default now()
);
create table if not exists public.config (
  id text primary key, cotizacion numeric default 41, "diasAcreditacion" numeric default 15,
  actualizado timestamptz default now()
);

-- ---------- funciones de la app ----------
create or replace function public.marcar_bps(p_persona text, p_tipo text, p_deshacer boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare yo record;
begin
  select * into yo from public.perfiles where id = auth.uid() and activo;
  if yo is null or not (yo.rol = 'admin' or coalesce((yo.permisos->>'bps')::boolean, false)) then
    raise exception 'Sin permiso para marcar BPS';
  end if;
  if p_tipo = 'alta' then
    update public.personal set "altaBps" = case when p_deshacer then null else current_date end,
      "altaBpsPor" = case when p_deshacer then null else yo.nombre end, actualizado = now() where id = p_persona;
  elsif p_tipo = 'baja' then
    update public.personal set "bajaBps" = case when p_deshacer then null else current_date end,
      "bajaBpsPor" = case when p_deshacer then null else yo.nombre end, actualizado = now() where id = p_persona;
  else
    raise exception 'Tipo inválido';
  end if;
end $$;

create or replace function public.marcar_cargado_sistema(pid text, valor boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(public.nivel('pagos'), 0) < 1 then raise exception 'Sin permiso para Pagos'; end if;
  update pagos set "cargadoSistema" = valor,
    "cargadoSistemaPor" = case when valor then (select nombre from perfiles where id = auth.uid()) end,
    "cargadoSistemaEn" = case when valor then now() end
  where id = pid and estado = 'Pagado';
end $$;

-- Autor y fecha de las novedades de Temas los pone la base, no la app.
create or replace function public.tema_novedad_autor() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new."autorId" := auth.uid();
  new.autor := coalesce((select nombre from public.perfiles where id = auth.uid()), '');
  new.creado := now();
  new.actualizado := now();
  return new;
end $$;
drop trigger if exists tema_novedad_autor on public."temasNovedades";
create trigger tema_novedad_autor before insert on public."temasNovedades"
  for each row execute function public.tema_novedad_autor();

-- Cuenta corriente de proveedores: cada factura / nota de crédito suma a UNA línea de Pagos por proveedor y moneda.
create or replace function public.cc_recalcular(pid text) returns void
language plpgsql security definer set search_path = public as $$
declare
  l record; nf int; nn int; ne int; tot numeric; v date; d1 date; d2 date; con text;
begin
  if pid is null then return; end if;
  select * into l from pagos where id = pid;
  if not found or not l.automatico or l.estado = 'Pagado' then return; end if;
  select count(*) filter (where tipo = 'Factura'), count(*) filter (where tipo = 'Nota de crédito'), count(*) filter (where tipo = 'Entrega a cuenta'),
         coalesce(sum(case when tipo = 'Factura' then monto else -monto end), 0),
         min(coalesce(vence, fecha)) filter (where tipo = 'Factura'), min(fecha) filter (where tipo = 'Factura'), max(fecha) filter (where tipo = 'Factura')
    into nf, nn, ne, tot, v, d1, d2
    from "comprobantesProveedor" where "pagoId" = pid;
  if nf + nn + ne = 0 then
    if coalesce(jsonb_array_length(case when jsonb_typeof(l.formas) = 'array' then l.formas else '[]'::jsonb end), 0) = 0 and coalesce(trim(l."notasTema"), '') = '' then
      delete from pagos where id = pid;
    else
      update pagos set monto = 0, concepto = 'Sin facturas pendientes', actualizado = now() where id = pid;
    end if;
    return;
  end if;
  con := case when nf = 1 then '1 factura' else nf || ' facturas' end
      || case when d1 is null then '' when d1 = d2 then ' del ' || to_char(d1, 'DD/MM') else ' del ' || to_char(d1, 'DD/MM') || ' al ' || to_char(d2, 'DD/MM') end
      || case when nn = 0 then '' when nn = 1 then ', menos 1 nota de crédito' else ', menos ' || nn || ' notas de crédito' end
      || case when ne = 0 then '' else ', menos entrega a cuenta' end;
  update pagos set monto = greatest(tot, 0), vencimiento = coalesce(v, vencimiento), concepto = con, actualizado = now() where id = pid;
end $$;

create or replace function public.cc_antes() returns trigger
language plpgsql security definer set search_path = public as $$
declare pid text;
begin
  new.proveedor := trim(new.proveedor);
  if new.moneda is null or new.moneda = '' then new.moneda := '$'; end if;
  if new."pagoId" is null then
    select id into pid from pagos
      where automatico and estado <> 'Pagado' and lower(trim(proveedor)) = lower(new.proveedor) and coalesce(nullif(moneda, ''), '$') = new.moneda
      order by actualizado nulls last limit 1;
    if pid is null then
      insert into pagos (proveedor, tipo, concepto, monto, moneda, vencimiento, estado, notas, formas, automatico)
        values (new.proveedor, 'Proveedor', 'Facturas', 0, new.moneda, coalesce(new.vence, new.fecha), 'Pendiente', '', '[]'::jsonb, true)
        returning id into pid;
    end if;
    new."pagoId" := pid;
  end if;
  new.actualizado := now();
  return new;
end $$;

create or replace function public.cc_despues() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op in ('UPDATE', 'DELETE') then perform public.cc_recalcular(old."pagoId"); end if;
  if tg_op in ('INSERT', 'UPDATE') and (tg_op = 'INSERT' or new."pagoId" is distinct from old."pagoId") then perform public.cc_recalcular(new."pagoId"); end if;
  return null;
end $$;
drop trigger if exists cc_antes on public."comprobantesProveedor";
create trigger cc_antes before insert or update on public."comprobantesProveedor" for each row execute function public.cc_antes();
drop trigger if exists cc_despues on public."comprobantesProveedor";
create trigger cc_despues after insert or update or delete on public."comprobantesProveedor" for each row execute function public.cc_despues();

-- ---------- permisos (RLS) ----------
grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
revoke all on all tables in schema public from anon;

do $$
declare t text;
begin
  foreach t in array array['perfiles','personal','personalPrivado','movimientos','adelantos','cajaFuerte','arqueos','propinas',
    'semanasPropina','propinasEfectivo','pagos','proveedores','comprobantesProveedor','pendientesDrive','temas','temasNovedades',
    'cobros','liquidaciones','diasLibres','config'] loop
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

-- Ayuda: crea las 4 políticas (ver / cargar / editar / borrar) de una tabla.
create or replace function pg_temp.politicas(t text, sel text, ins text, upd text, del text) returns void language plpgsql as $$
begin
  execute format('drop policy if exists p_sel on public.%I', t);
  execute format('drop policy if exists p_ins on public.%I', t);
  execute format('drop policy if exists p_upd on public.%I', t);
  execute format('drop policy if exists p_del on public.%I', t);
  if sel is not null then execute format('create policy p_sel on public.%I for select to authenticated using (%s)', t, sel); end if;
  if ins is not null then execute format('create policy p_ins on public.%I for insert to authenticated with check (%s)', t, ins); end if;
  if upd is not null then execute format('create policy p_upd on public.%I for update to authenticated using (%s) with check (%s)', t, upd, upd); end if;
  if del is not null then execute format('create policy p_del on public.%I for delete to authenticated using (%s)', t, del); end if;
end $$;

drop policy if exists ver_perfiles on public.perfiles;
create policy ver_perfiles on public.perfiles for select to authenticated using (id = auth.uid() or public.mi_rol() = 'admin');
drop policy if exists admin_perfiles on public.perfiles;
create policy admin_perfiles on public.perfiles for update to authenticated using (public.mi_rol() = 'admin') with check (public.mi_rol() = 'admin');

select pg_temp.politicas('personal', 'greatest(public.nivel(''personal''), public.nivel(''adelantos''), public.nivel(''libres'')) >= 1', 'public.nivel(''personal'') >= 2', 'public.nivel(''personal'') >= 3', 'public.nivel(''personal'') >= 3');
select pg_temp.politicas('personalPrivado',
  'public.nivel(''personal'') >= 1 and public.privado(public.grupo_privado(campo))',
  'public.nivel(''personal'') >= 2 and public.privado(public.grupo_privado(campo))',
  'public.nivel(''personal'') >= 3 and public.privado(public.grupo_privado(campo))',
  'public.nivel(''personal'') >= 3 and public.privado(public.grupo_privado(campo))');
select pg_temp.politicas('movimientos',
  'public.nivel(''caja'') >= 1 or ("pagoId" is not null and public.nivel(''pagos'') >= 3)',
  'public.nivel(''caja'') >= 2 or ("pagoId" is not null and public.nivel(''pagos'') >= 3)',
  'public.nivel(''caja'') >= 3',
  'public.nivel(''caja'') >= 3 or ("pagoId" is not null and public.nivel(''pagos'') >= 3)');
select pg_temp.politicas('cajaFuerte',
  'public.nivel(''fuerte'') >= 1 or ("pagoId" is not null and public.nivel(''pagos'') >= 3)',
  'public.nivel(''fuerte'') >= 2 or ("pagoId" is not null and public.nivel(''pagos'') >= 3)',
  'public.nivel(''fuerte'') >= 3',
  'public.nivel(''fuerte'') >= 3 or ("pagoId" is not null and public.nivel(''pagos'') >= 3)');
select pg_temp.politicas('arqueos',
  'public.nivel(case when cuenta = ''Retiros de caja'' then ''fuerte'' else ''caja'' end) >= 1',
  'public.nivel(case when cuenta = ''Retiros de caja'' then ''fuerte'' else ''caja'' end) >= 2',
  'public.nivel(case when cuenta = ''Retiros de caja'' then ''fuerte'' else ''caja'' end) >= 3',
  'public.nivel(case when cuenta = ''Retiros de caja'' then ''fuerte'' else ''caja'' end) >= 3');
select pg_temp.politicas('adelantos', 'greatest(public.nivel(''adelantos''), public.nivel(''caja''), public.nivel(''fuerte'')) >= 1', 'public.nivel(''adelantos'') >= 2', 'public.nivel(''adelantos'') >= 3', 'public.nivel(''adelantos'') >= 3');
select pg_temp.politicas(t, format('public.nivel(%L) >= 1', s), format('public.nivel(%L) >= 2', s), format('public.nivel(%L) >= 3', s), format('public.nivel(%L) >= 3', s))
  from (values ('propinas','propinas'), ('semanasPropina','propinas'), ('propinasEfectivo','propinas'),
               ('pagos','pagos'), ('proveedores','pagos'), ('comprobantesProveedor','pagos'),
               ('temas','temas'), ('cobros','cobros'), ('diasLibres','libres')) v(t, s);
select pg_temp.politicas('temasNovedades', 'public.nivel(''temas'') >= 1', 'public.nivel(''temas'') >= 2', null, null);
select pg_temp.politicas('liquidaciones',
  'public.nivel(''personal'') >= 1 and public.privado(''sueldos'')', 'public.nivel(''personal'') >= 2 and public.privado(''sueldos'')',
  'public.nivel(''personal'') >= 3 and public.privado(''sueldos'')', 'public.nivel(''personal'') >= 3 and public.privado(''sueldos'')');
select pg_temp.politicas('pendientesDrive', 'public.mi_rol() is not null', 'public.mi_rol() is not null', 'public.mi_rol() = ''admin''', 'public.mi_rol() = ''admin''');
select pg_temp.politicas('config', 'public.mi_rol() is not null', 'public.mi_rol() = ''admin''', 'public.mi_rol() = ''admin''', 'public.mi_rol() = ''admin''');

-- ---------- tiempo real (la app se actualiza sola en todos los aparatos) ----------
do $$
declare t text;
begin
  foreach t in array array['personal','personalPrivado','movimientos','adelantos','cajaFuerte','arqueos','propinas','semanasPropina',
    'propinasEfectivo','pagos','proveedores','comprobantesProveedor','pendientesDrive','temas','temasNovedades','cobros',
    'liquidaciones','diasLibres','config'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------- fotos y PDF de comprobantes de pago (privado) ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('comprobantes-pagos', 'comprobantes-pagos', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','application/pdf'])
  on conflict (id) do nothing;
drop policy if exists cp_sel on storage.objects;
create policy cp_sel on storage.objects for select to authenticated using (bucket_id = 'comprobantes-pagos' and coalesce(public.nivel('pagos'), 0) >= 1);
drop policy if exists cp_ins on storage.objects;
create policy cp_ins on storage.objects for insert to authenticated with check (bucket_id = 'comprobantes-pagos' and coalesce(public.nivel('pagos'), 0) >= 2);
drop policy if exists cp_del on storage.objects;
create policy cp_del on storage.objects for delete to authenticated using (bucket_id = 'comprobantes-pagos' and coalesce(public.nivel('pagos'), 0) >= 3);

-- Listo. Ahora: Authentication > Users > Add user (con "Auto Confirm"), ese primer usuario queda como admin.
