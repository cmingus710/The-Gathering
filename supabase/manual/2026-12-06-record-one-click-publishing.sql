-- One-click publishing · Record migration
-- 20261206000100_one_click_publishing on the hosted project when its SQL was
-- already run without a history row.
--
-- Use this ONLY if the migration's SQL was pasted and run on its own (so
-- media.show_artwork_public exists) and 20261206000100 isn't recorded.
-- Otherwise use 2026-12-06-apply-one-click-publishing.sql.
--   https://supabase.com/dashboard/project/ymuiutwdnhxdqsetnwkt/sql/new
--
-- Changes nothing but the history row. The same post-checks as the apply
-- script run first, and only then is the version recorded
-- (created_by = one-click-publishing).
begin;

do $preflight$
begin
  if exists (select 1 from supabase_migrations.schema_migrations where version = '20261206000100') then
    raise exception 'Nothing was changed: 20261206000100 is already recorded.';
  end if;
  if to_regprocedure('media.show_artwork_public()') is null then
    raise exception 'Nothing was changed: 20261206000100 is not (fully) in this database. Run 2026-12-06-apply-one-click-publishing.sql instead.';
  end if;
end
$preflight$;

do $check$
declare
  v_fn text;
begin
  if to_regprocedure('media.show_artwork_public()') is null
     or not exists (select 1 from pg_trigger where tgname = 'shows_artwork_public' and tgrelid = 'media.shows'::regclass) then
    raise exception 'Nothing was changed: the show artwork trigger was not created. Send this message to the developer.';
  end if;
  if has_function_privilege('anon', 'media.show_artwork_public()', 'execute')
     or has_function_privilege('authenticated', 'media.show_artwork_public()', 'execute')
     or has_function_privilege('service_role', 'media.show_artwork_public()', 'execute') then
    raise exception 'Nothing was changed: media.show_artwork_public is not closed. Send this message to the developer.';
  end if;
  if pg_get_functiondef('community.has_acked(uuid)'::regprocedure) not like '%p_profile is not null%'
     or pg_get_functiondef('community.require_poster()'::regprocedure) like '%has_acked%'
     or pg_get_functiondef('public.media_admin_item_status(uuid, text, timestamptz, timestamptz, text)'::regprocedure) like '%rights_confirmed_at%'
     or pg_get_functiondef('public.media_admin_asset_update(uuid, jsonb)'::regprocedure) like '%Confirm the rights%'
     or pg_get_functiondef('media.feed_episode_ok(media.items, media.shows)'::regprocedure) like '%rights_confirmed_at%'
     or pg_get_functiondef('public.media_photo_ready(uuid, text, text, integer, integer, bigint, text, text, text)'::regprocedure) not like '%v_published%'
     or pg_get_functiondef('public.youth_admin_activity_status(uuid, text, text)'::regprocedure) like '%Type "publish"%' then
    raise exception 'Nothing was changed: a replaced function is not the new one. Send this message to the developer.';
  end if;
  -- Replaced functions keep the grants they had.
  foreach v_fn in array array[
    'public.media_admin_item_status(uuid, text, timestamptz, timestamptz, text)',
    'public.media_admin_asset_update(uuid, jsonb)',
    'public.media_photo_ready(uuid, text, text, integer, integer, bigint, text, text, text)',
    'public.media_can_write_object(text, text)',
    'public.media_admin_album_video_add(uuid, uuid, text, text, text, text, text, text)',
    'public.youth_admin_activity_status(uuid, text, text)']
  loop
    if not has_function_privilege('authenticated', v_fn, 'execute')
       or has_function_privilege('anon', v_fn, 'execute') then
      raise exception 'Nothing was changed: the grants on % are not as expected. Send this message to the developer.', v_fn;
    end if;
  end loop;
end
$check$;

insert into supabase_migrations.schema_migrations (version, name, created_by)
values ('20261206000100', 'one_click_publishing', 'one-click-publishing');

commit;
