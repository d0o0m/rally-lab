-- Security tests for schema.sql, run against a LOCAL PostgreSQL test database only.
-- See supabase/SETUP.md ("Re-running the security tests"). Never run this in
-- Supabase: it creates fake users, scorekeepers and matches.
-- Every check prints PASS or FAIL; the last line counts the failures.
\set QUIET on
\pset footer off
\pset tuples_only on
create table public.t_results (n serial, label text, ok boolean, got text, want text);
grant insert, select on public.t_results to anon, authenticated;
grant usage on sequence public.t_results_n_seq to anon, authenticated;
-- Run a statement; return 'ok' or the error message.
create or replace function public.t_err(q text) returns text language plpgsql as $$
begin execute q; return 'ok'; exception when others then return 'ERROR: '||sqlerrm; end $$;
-- Run a query returning one value; return it as text (or the error).
create or replace function public.t_val(q text) returns text language plpgsql as $$
declare v text; begin execute q into v; return coalesce(v, '<null>'); exception when others then return 'ERROR: '||sqlerrm; end $$;
-- Record a check: passes when got contains want.
create or replace function public.t_check(label text, got text, want text) returns text language plpgsql as $$
declare ok boolean := position(want in coalesce(got, '<null>')) > 0;
begin insert into public.t_results(label, ok, got, want) values (label, ok, got, want);
  return (case when ok then 'PASS  ' else 'FAIL  ' end) || label || case when ok then '' else '   got: ' || coalesce(got,'<null>') || '   want: ' || want end; end $$;
grant execute on function public.t_err(text), public.t_val(text), public.t_check(text,text,text) to anon, authenticated;

insert into auth.users values ('00000000-0000-0000-0000-00000000000a'),('00000000-0000-0000-0000-00000000000b'),
 ('00000000-0000-0000-0000-00000000000c'),('00000000-0000-0000-0000-00000000000e');
-- a = organizer's phone, e = organizer's second phone, b = a non-organizer
-- scorekeeper (added directly, as a future backup would be), c = stranger
select id as org from scorers where is_organizer \gset
select id as s2027 from seasons where name = '2027' \gset

\echo '=== 1. Anyone with the app (signed out) ==='
set role anon;
select t_check('reads season list', t_val('select name from seasons'), '2027');
select t_check('reads players', t_val('select count(*)::text from players'), '0');
select t_check('reads matches', t_val('select count(*)::text from matches'), '0');
select t_check('sees organizer name', t_val('select display_name from list_scorers()'), 'Organizer');
select t_check('cannot read scorers table', t_err('select * from scorers'), 'permission denied');
select t_check('cannot read devices', t_err('select * from scorer_devices'), 'permission denied');
select t_check('cannot call save_match', t_err($$select save_match('{}')$$), 'permission denied');
select t_check('cannot sign in', t_err(format($$select scorer_sign_in(%L,'1234')$$, :'org')), 'permission denied');
select t_check('cannot insert match', t_err(format($$insert into matches(id,season_id,scorer_id,scorer_name,opponent,match_date,data,version) values (gen_random_uuid(),%L,%L,'x','x',current_date,'{}',1)$$, :'s2027', :'org')), 'permission denied');
select t_check('cannot add player', t_err(format($$insert into players(season_id,number,name) values (%L,'1','x')$$, :'s2027')), 'permission denied');
select t_check('cannot change season', t_err($$update seasons set name='x'$$), 'permission denied');
reset role;

\echo '=== 2. Stranger with a session, not signed in ==='
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false) \gset
select t_check('my_scorer is empty', t_val('select my_scorer()::text'), '<null>');
select t_check('save_match refused', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','version',1,'data','{}'::jsonb))::text$$, :'s2027')), 'not_signed_in');
select t_check('rename organizer refused', t_val(format($$select admin_rename_scorer(%L,'Hacker')::text$$, :'org')), 'not_organizer');
select t_check('add player refused', t_val($$select admin_save_player(null,'9','Hacker')::text$$), 'not_organizer');
select t_check('start season refused', t_val($$select admin_start_season('2099','2099-01-01','2099-12-31',false)::text$$), 'not_organizer');
select t_check('delete match refused', t_val($$select admin_delete_match(gen_random_uuid())::text$$), 'not_organizer');
select t_check('read pin hashes refused', t_err('select pin_hash from scorers'), 'permission denied');
select t_check('link device directly refused', t_err(format($$insert into scorer_devices values (auth.uid(), %L)$$, :'org')), 'permission denied');
select t_check('direct match update refused', t_err($$update matches set opponent='x'$$), 'permission denied');
select t_check('old add-scorer function gone', t_err($$select admin_add_scorer('X')$$), 'does not exist');
select t_check('old take-over function gone', t_err($$select take_over_match(gen_random_uuid())$$), 'does not exist');
reset role;

\echo '=== 3. Organizer sets up ==='
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select t_check('bad PIN format', t_val(format($$select scorer_set_pin(%L,'12a4')::text$$, :'org')), 'pin_format');
select t_check('set PIN', t_val(format($$select scorer_set_pin(%L,'1234')::text$$, :'org')), '"ok": true');
select t_check('set PIN twice refused', t_val(format($$select scorer_set_pin(%L,'9999')::text$$, :'org')), 'already_has_pin');
select t_check('is organizer', t_val($$select my_scorer()->>'is_organizer'$$), 'true');
select t_check('rename self', t_val(format($$select admin_rename_scorer(%L,'Coach K')::text$$, :'org')), '"ok": true');
select t_check('31-char name refused', t_val(format($$select admin_rename_scorer(%L,%L)::text$$, :'org', repeat('x',31))), 'name_format');
select t_check('add player #7', t_val($$select admin_save_player(null,'7','Maya R.')::text$$), '"ok": true');
select t_check('add player #12', t_val($$select admin_save_player(null,'12','Jordan L.')::text$$), '"ok": true');
select t_check('duplicate number refused', t_val($$select admin_save_player(null,'7','Someone')::text$$), 'number_taken');
select t_check('3-digit number refused', t_val($$select admin_save_player(null,'100','X')::text$$), 'number_format');
reset role;
select id as p12 from players where number='12' \gset
select gen_random_uuid() as m1 \gset
select gen_random_uuid() as m2 \gset

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select t_check('edit player', t_val(format($$select admin_save_player(%L,'12','Jordan L.')::text$$, :'p12')), '"ok": true');
select t_check('remove player', t_val(format($$select admin_remove_player(%L)::text$$, :'p12')), '"ok": true');
select t_check('number reusable after removal', t_val($$select admin_save_player(null,'12','New K.')::text$$), '"ok": true');
select t_check('save match v1', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','Eagles','event_name','Winter Classic','match_date','2027-01-10','version',1,'data',jsonb_build_object('rallies','[]'::jsonb)))::text$$, :'m1', :'s2027')), '"ok": true');
select t_check('save match v3', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','Eagles','match_date','2027-01-10','version',3,'sets_us',1,'data',jsonb_build_object('rallies','[1,2,3]'::jsonb)))::text$$, :'m1', :'s2027')), '"version": 3');
select t_check('late v2 copy ignored', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','OLD','match_date','2027-01-10','version',2,'data','{}'::jsonb))::text$$, :'m1', :'s2027')), '"stale": true');
select t_check('same v3 again is fine', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','Eagles','match_date','2027-01-10','version',3,'data','{}'::jsonb))::text$$, :'m1', :'s2027')), '"stale": false');
select t_check('stored copy is v3', t_val(format($$select opponent || ' ' || sets_us || ' ' || (data->'rallies')::text from matches where id=%L$$, :'m1')), 'Eagles 1 [1, 2, 3]');
select t_check('scorer name stored', t_val(format($$select scorer_name from matches where id=%L$$, :'m1')), 'Coach K');
select t_check('scrimmage', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','Hawks','match_date','2027-01-11','version',1,'counts_for_season',false,'data','{}'::jsonb))::text$$, :'m2', :'s2027')), '"ok": true');
select t_check('scrimmage flag stored', t_val(format($$select counts_for_season::text from matches where id=%L$$, :'m2')), 'false');
\echo '--- bad matches'
select t_check('missing opponent', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'match_date','2027-01-10','version',1,'data','{}'::jsonb))::text$$, :'s2027')), 'bad_match');
select t_check('bad status', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','status','won','version',1,'data','{}'::jsonb))::text$$, :'s2027')), 'bad_match');
select t_check('4 sets won', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','sets_us',4,'version',1,'data','{}'::jsonb))::text$$, :'s2027')), 'bad_match');
select t_check('data not an object', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','version',1,'data','[1]'::jsonb))::text$$, :'s2027')), 'bad_match');
select t_check('bad id', t_val(format($$select save_match(jsonb_build_object('id','abc','season_id',%L,'opponent','X','match_date','2027-01-10','version',1,'data','{}'::jsonb))::text$$, :'s2027')), 'bad_match');
select t_check('version 0', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','version',0,'data','{}'::jsonb))::text$$, :'s2027')), 'bad_match');
select t_check('unknown season', t_val($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',gen_random_uuid(),'opponent','X','match_date','2027-01-10','version',1,'data','{}'::jsonb))::text$$), 'unknown_season');
select t_check('match over 2 MB', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','version',1,'data',jsonb_build_object('x',repeat('a',2100000))))::text$$, :'s2027')), 'bad_match');
reset role;

\echo '=== 4. A non-organizer scorekeeper (e.g. a future backup) cannot write ==='
insert into scorers (display_name, pin_hash) values ('Dave', extensions.crypt('5678', extensions.gen_salt('bf')));
select id as dave from scorers where display_name='Dave' \gset
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false) \gset
select t_check('Dave signs in', t_val(format($$select scorer_sign_in(%L,'5678')::text$$, :'dave')), '"ok": true');
select t_check('not organizer', t_val($$select my_scorer()->>'is_organizer'$$), 'false');
select t_check('new match refused', t_val(format($$select save_match(jsonb_build_object('id',gen_random_uuid(),'season_id',%L,'opponent','X','match_date','2027-01-10','version',1,'data','{}'::jsonb))::text$$, :'s2027')), 'not_organizer');
select t_check('overwrite organizer match refused', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','HACK','match_date','2027-01-10','version',99,'data','{}'::jsonb))::text$$, :'m1', :'s2027')), 'not_organizer');
select t_check('edit roster refused', t_val($$select admin_save_player(null,'3','X')::text$$), 'not_organizer');
select t_check('delete match refused', t_val(format($$select admin_delete_match(%L)::text$$, :'m1')), 'not_organizer');
select t_check('rename refused', t_val(format($$select admin_rename_scorer(%L,'Dave')::text$$, :'org')), 'not_organizer');
reset role;
select t_check('organizer match untouched', t_val(format($$select opponent || ' v' || version from matches where id=%L$$, :'m1')), 'Eagles v3');

\echo '=== 5. Someone guessing the organizer PIN ==='
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false) \gset
select t_check('wrong PIN 1', t_val(format($$select scorer_sign_in(%L,'0000')::text$$, :'org')), '"attempts_left": 4');
select scorer_sign_in(:'org','0000'); select scorer_sign_in(:'org','0000'); select scorer_sign_in(:'org','0000');
select t_check('5th wrong PIN locks', t_val(format($$select scorer_sign_in(%L,'0000')::text$$, :'org')), 'locked');
select t_check('right PIN while locked', t_val(format($$select scorer_sign_in(%L,'1234')::text$$, :'org')), 'locked');
select t_check('stranger still not signed in', t_val('select my_scorer()::text'), '<null>');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select t_check('organizer phone still signed in', t_val($$select my_scorer()->>'display_name'$$), 'Coach K');
select t_check('and can still save', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','Eagles','match_date','2027-01-10','version',4,'status','final','sets_us',2,'data','{}'::jsonb))::text$$, :'m1', :'s2027')), '"version": 4');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000e',false) \gset
select t_check('second phone blocked during lock', t_val(format($$select scorer_sign_in(%L,'1234')::text$$, :'org')), 'locked');
reset role;
update scorers set locked_until = now() - interval '1 second' where is_organizer;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000e',false) \gset
select t_check('second phone signs in after lock', t_val(format($$select scorer_sign_in(%L,'1234')::text$$, :'org')), '"ok": true');
select scorer_sign_out();
select t_check('second phone signed out', t_val('select my_scorer()::text'), '<null>');
select t_check('signed out cannot save', t_val(format($$select save_match(jsonb_build_object('id',%L,'season_id',%L,'opponent','Eagles','match_date','2027-01-10','version',9,'data','{}'::jsonb))::text$$, :'m1', :'s2027')), 'not_signed_in');
reset role;

\echo '=== 6. Organizer: seasons and deleting ==='
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false) \gset
select t_check('start 2028 (copy roster)', t_val($$select admin_start_season('2028','2028-01-01','2028-12-31',true)::text$$), '"ok": true');
select t_check('2028 is current', t_val($$select name from seasons where is_current$$), '2028');
select t_check('roster copied', t_val($$select string_agg(number, ',' order by number::int) from players p join seasons s on s.id=p.season_id where s.is_current$$), '7,12');
select t_check('2028 again refused', t_val($$select admin_start_season('2028','2028-01-01','2028-12-31',false)::text$$), 'name_taken');
select t_check('still one current season', t_val($$select count(*)::text || ' ' || max(name) from seasons where is_current$$), '1 2028');
select t_check('delete scrimmage', t_val(format($$select admin_delete_match(%L)::text$$, :'m2')), '"ok": true');
reset role;
set role anon;
select t_check('public sees 1 match', t_val('select count(*)::text from matches'), '1');
select t_check('public sees both seasons', t_val($$select string_agg(name, ',' order by name) from seasons$$), '2027,2028');
reset role;

\echo '=== 7. Keep-awake heartbeat ==='
update heartbeat set beat_at = now() - interval '1 day';
set role anon;
select t_check('anyone can call keep_awake', t_val($$select keep_awake()->>'ok'$$), 'true');
reset role;
select t_check('keep_awake stamped the time', t_val($$select (beat_at > now() - interval '1 minute')::text from heartbeat$$), 'true');
update heartbeat set beat_at = now() - interval '5 minutes';
set role anon;
select t_check('second call within 10 min', t_val($$select keep_awake()->>'ok'$$), 'true');
reset role;
select t_check('changes nothing (throttled)', t_val($$select (beat_at < now() - interval '4 minutes')::text from heartbeat$$), 'true');
set role anon;
select t_check('cannot read heartbeat table', t_err('select * from heartbeat'), 'permission denied');
select t_check('cannot write heartbeat table', t_err($$update heartbeat set beat_at = now()$$), 'permission denied');
select t_check('cannot add heartbeat rows', t_err($$insert into heartbeat (id) values (2)$$), 'permission denied');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false) \gset
select t_check('stranger can call keep_awake', t_val($$select keep_awake()->>'ok'$$), 'true');
select t_check('stranger cannot write heartbeat', t_err($$update heartbeat set beat_at = now()$$), 'permission denied');
reset role;
select t_check('still one heartbeat row', t_val('select count(*)::text from heartbeat'), '1');

\echo '=== Summary ==='
select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from t_results;
