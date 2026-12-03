-- Edge Function admin-users memakai service_role untuk membaca/menulis tabel profiles.
-- service_role hanya dipakai di server (tidak pernah dikirim ke browser).
grant usage on schema public to service_role;
grant select, insert, update, delete on all tables in schema public to service_role;
alter default privileges in schema public grant select, insert, update, delete on tables to service_role;
