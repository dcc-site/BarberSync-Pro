-- Tiruan minimal lingkungan bawaan Supabase (role, schema auth/extensions, auth.uid(),
-- hak akses bawaan) agar migrasi bisa diuji di PostgreSQL biasa.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema auth;
create schema extensions;
create extension pgcrypto schema extensions;
create extension "uuid-ossp" schema extensions;
create table auth.users (id uuid primary key, email text);
-- Seperti auth.uid() asli Supabase: klaim kosong atau tanpa "sub" berarti tidak login (null).
create function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'sub'
  )::uuid
$$;
grant usage on schema auth to anon, authenticated, service_role;
alter database verify set search_path to "$user", public, extensions;
-- Hak akses bawaan platform Supabase untuk objek baru di schema public
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
