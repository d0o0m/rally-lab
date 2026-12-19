-- Stand-ins for the parts of Supabase that schema.sql uses (auth.uid(),
-- auth.users, the anon/authenticated roles, the extensions schema).
-- For LOCAL TESTING ONLY with plain PostgreSQL. Never run this in Supabase.
create role anon nologin; create role authenticated nologin;
create schema auth; create schema extensions;
grant usage on schema auth, extensions, public to anon, authenticated;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid $$;
grant execute on function auth.uid() to anon, authenticated;
