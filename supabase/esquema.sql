-- =====================================================================
-- VENDE FÁCIL · Base de datos (Supabase)
-- Se pega completo en: Supabase > SQL Editor > New query > Run
-- =====================================================================

-- Correo del administrador (el único que puede aprobar publicaciones)
create or replace function public.es_admin() returns boolean
language sql stable as $$
  select coalesce(auth.jwt() ->> 'email', '') = 'vendefacilchileapp@gmail.com'
$$;

-- ---------- Tabla de publicaciones ----------
create table if not exists public.publicaciones (
  id           bigint generated always as identity primary key,
  codigo       text generated always as ('VF-' || lpad(id::text, 4, '0')) stored unique,
  estado       text not null default 'pendiente'
               check (estado in ('pendiente','aprobada','rechazada','vendida')),
  creada       timestamptz not null default now(),
  -- Datos PRIVADOS (nunca se muestran a los compradores)
  nombre       text not null,
  telefono     text not null,
  direccion    text,
  rol          text,
  comentarios  text,
  servicios    text[] default '{}',
  -- Datos públicos de la propiedad
  tipo         text not null check (tipo in ('Casa','Departamento')),
  comuna       text not null,
  sector       text,
  precio       bigint not null check (precio > 0),
  terreno      numeric,
  utiles       numeric,
  dorm         int default 0,
  banos        int default 0,
  fotos        text[] default '{}',
  -- Los define el administrador al revisar
  lat          double precision,     -- ubicación YA aproximada
  lng          double precision,
  credito      boolean default false,
  subsidio     boolean default false,
  nuevo        boolean default false,
  problema     text,
  verificada   jsonb,                 -- {"fecha":"dic 2026","estado":{"titulos":1,"posesion":0,...}}
  cerca        jsonb                  -- servicios cercanos que marca el administrador [{"t":"metro","n":"…","min":10}]
);

alter table public.publicaciones enable row level security;
-- El panel (usuario conectado) necesita estos permisos; las reglas de abajo limitan al administrador
grant select, update, delete on public.publicaciones to authenticated;
revoke all on public.publicaciones from anon;

-- Solo el administrador puede leer, cambiar y borrar todo
drop policy if exists admin_todo on public.publicaciones;
create policy admin_todo on public.publicaciones
  for all to authenticated using (public.es_admin()) with check (public.es_admin());

-- ---------- Publicar (para cualquier persona) ----------
-- Guarda la publicación como PENDIENTE y devuelve su código (VF-0001)
create or replace function public.publicar(d jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare nuevo_codigo text;
begin
  if coalesce(trim(d->>'nombre'),'') = '' or coalesce(trim(d->>'telefono'),'') = ''
     or coalesce(d->>'tipo','') not in ('Casa','Departamento')
     or coalesce(trim(d->>'comuna'),'') = '' or coalesce((d->>'precio')::bigint, 0) <= 0 then
    raise exception 'Faltan datos obligatorios';
  end if;
  insert into publicaciones (nombre, telefono, direccion, rol, comentarios, servicios,
                             tipo, comuna, precio, terreno, utiles, dorm, banos, fotos, lat, lng)
  values (left(d->>'nombre', 80), left(d->>'telefono', 30), left(d->>'direccion', 150),
          left(d->>'rol', 20), left(d->>'comentarios', 1000),
          coalesce(array(select jsonb_array_elements_text(d->'servicios')), '{}'),
          d->>'tipo', d->>'comuna', (d->>'precio')::bigint,
          nullif(d->>'terreno','')::numeric, nullif(d->>'utiles','')::numeric,
          coalesce(nullif(d->>'dorm','')::int, 0), coalesce(nullif(d->>'banos','')::int, 0),
          coalesce(array(select jsonb_array_elements_text(d->'fotos') limit 10), '{}'),
          -- ubicación aproximada (solo si cae dentro de Santiago)
          case when (d->>'lat')::float between -34.0 and -33.2 and (d->>'lng')::float between -71.0 and -70.4 then (d->>'lat')::float end,
          case when (d->>'lat')::float between -34.0 and -33.2 and (d->>'lng')::float between -71.0 and -70.4 then (d->>'lng')::float end)
  returning codigo into nuevo_codigo;
  return nuevo_codigo;
end $$;
revoke all on function public.publicar(jsonb) from public;
grant execute on function public.publicar(jsonb) to anon, authenticated;

-- ---------- Lo que ven los compradores ----------
-- Solo publicaciones APROBADAS y solo datos públicos (sin nombre, teléfono, dirección ni rol)
create or replace view public.propiedades_publicas as
  select codigo, tipo, comuna, sector, precio, utiles, terreno, dorm, banos, fotos,
         lat, lng, credito, subsidio, nuevo, problema, verificada, creada, cerca
  from public.publicaciones
  where estado = 'aprobada';
grant select on public.propiedades_publicas to anon, authenticated;

-- ---------- Fotos ----------
-- Carpeta pública "fotos": cualquiera puede subir imágenes (máx. 5 MB), todos pueden verlas,
-- solo el administrador puede borrarlas.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('fotos', 'fotos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 5242880,
  allowed_mime_types = array['image/jpeg','image/png','image/webp'];

drop policy if exists fotos_subir on storage.objects;
create policy fotos_subir on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'fotos');

drop policy if exists fotos_borrar on storage.objects;
create policy fotos_borrar on storage.objects for delete to authenticated
  using (bucket_id = 'fotos' and public.es_admin());

-- ============ MENSAJES DE CONSULTAS (formulario "Escríbenos") ============
create table if not exists public.mensajes (
  id bigint generated always as identity primary key,
  creada timestamptz not null default now(),
  nombre text not null,
  contacto text not null,
  mensaje text not null,
  idioma text,
  leido boolean not null default false
);
alter table public.mensajes enable row level security;
revoke all on public.mensajes from anon;
grant select, update, delete on public.mensajes to authenticated;
drop policy if exists admin_mensajes on public.mensajes;
create policy admin_mensajes on public.mensajes for all to authenticated using (public.es_admin()) with check (public.es_admin());

create or replace function public.enviar_mensaje(d jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare nuevo bigint;
begin
  if coalesce(length(trim(d->>'nombre')),0) not between 1 and 80
     or coalesce(length(trim(d->>'contacto')),0) not between 5 and 120
     or coalesce(length(trim(d->>'mensaje')),0) not between 5 and 2000 then
    raise exception 'Datos inválidos';
  end if;
  insert into public.mensajes(nombre, contacto, mensaje, idioma)
  values (trim(d->>'nombre'), trim(d->>'contacto'), trim(d->>'mensaje'), left(d->>'idioma', 5))
  returning id into nuevo;
  return nuevo;
end $$;
revoke all on function public.enviar_mensaje(jsonb) from public;
grant execute on function public.enviar_mensaje(jsonb) to anon, authenticated;
-- ============ PORTADA: fotos grandes del inicio (las sube el administrador) ============
create table if not exists public.portada (
  id bigint generated always as identity primary key,
  creada timestamptz not null default now(),
  url text not null,
  frase text,
  activa boolean not null default true,
  orden int not null default 0
);
alter table public.portada enable row level security;
grant select on public.portada to anon;
grant select, insert, update, delete on public.portada to authenticated;
drop policy if exists portada_publica on public.portada;
create policy portada_publica on public.portada for select to anon using (activa);
drop policy if exists portada_admin on public.portada;
create policy portada_admin on public.portada for all to authenticated using (public.es_admin()) with check (public.es_admin());

-- ============ LEASING HABITACIONAL (lo marca el administrador) ============
alter table public.publicaciones add column if not exists leasing boolean not null default false;
create or replace view public.propiedades_publicas as
  select codigo, tipo, comuna, sector, precio, utiles, terreno, dorm, banos, fotos,
         lat, lng, credito, subsidio, nuevo, problema, verificada, creada, cerca, leasing
  from public.publicaciones
  where estado = 'aprobada';
grant select on public.propiedades_publicas to anon, authenticated;
