-- One-click publishing · Apply migration
-- 20261206000100_one_click_publishing to the hosted project.
--
-- Run once in the SQL editor of The Gathering project, ONLY after the owner
-- approves applying it (docs/migration-history.md, "One-click publishing"):
--   https://supabase.com/dashboard/project/ymuiutwdnhxdqsetnwkt/sql/new
--
-- Replaces nine functions with the same signatures and grants, and adds one
-- internal trigger function and its trigger on media.shows. No table, column,
-- constraint, or policy changes. No existing post, photo, file, or account is
-- changed (the show artwork trigger acts only when a show is next saved).
--
-- It copies supabase/migrations/20261206000100_one_click_publishing.sql
-- verbatim and records it under its repository version
-- (created_by = one-click-publishing). All or nothing: one transaction; out
-- of order or a second run stops at the preflight with "Nothing was changed".
begin;

do $preflight$
begin
  if to_regprocedure('public.media_admin_album_video_add(uuid, uuid, text, text, text, text, text, text)') is null
     or to_regprocedure('public.youth_admin_activity_status(uuid, text, text)') is null
     or to_regprocedure('public.media_photo_ready(uuid, text, text, integer, integer, bigint, text, text, text)') is null
     or to_regprocedure('community.require_poster()') is null then
    raise exception 'Nothing was changed: the media videos step (20261109000200) or the youth activities step (20261118000200) is not in this database.';
  end if;
  if not exists (select 1 from supabase_migrations.schema_migrations where version = '20261109000200')
     or not exists (select 1 from supabase_migrations.schema_migrations where version = '20261118000200') then
    raise exception 'Nothing was changed: 20261109000200 and 20261118000200 must be recorded first. Run the steps in order.';
  end if;
  if exists (select 1 from supabase_migrations.schema_migrations where version = '20261206000100') then
    raise exception 'Nothing was changed: 20261206000100 is already applied.';
  end if;
  if to_regprocedure('media.show_artwork_public()') is not null then
    raise exception 'Nothing was changed: the one-click publishing functions are already in this database but 20261206000100 isn''t recorded. Run 2026-12-06-record-one-click-publishing.sql instead.';
  end if;
end
$preflight$;

-- =========================================================================
-- 20261206000100_one_click_publishing.sql
-- =========================================================================
-- One-click publishing: every kind of post goes live in one step, with no
-- confirmation, consent, rights, or description prerequisite.
--
--   * Community: posting no longer needs the guidelines acknowledged first
--     (and every member counts as having accepted them).
--     Membership, moderator restrictions, group membership, and rate limits
--     are unchanged.
--   * Content (lessons, devotionals, episodes, videos, books): publishing no
--     longer needs the files' rights confirmed, nor a "visible to anyone"
--     confirmation for public items. Publishing a public item also makes its
--     files (those not marked members-only) and its cover available to
--     visitors, so it's complete in one click.
--   * Media library: a file can be shown to visitors without confirming its
--     rights first, and the public podcast feed no longer requires it. A
--     public show's artwork is shown to visitors automatically.
--   * Gallery: a member's photo is published as soon as it's processed (no
--     moderator queue). The app stores the server-cleaned copies straight in
--     the published location. Moderators can still hide or remove photos.
--     Videos a moderator adds to an album are published at once.
--   * Youth activities: publishing no longer needs "publish" typed, nor a
--     cover description.
--
-- Every function keeps its signature and grants (create or replace).

-- ---------------------------------------------------------------------------
-- Community
-- ---------------------------------------------------------------------------
create or replace function community.require_poster()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := community.require_member();
begin
  if community.restricted(v_uid, 'posting') then
    raise exception 'Your community posting is paused by a moderator. You can still read discussions.' using errcode = '42501';
  end if;
  return v_uid;
end;
$$;

-- Everyone counts as having accepted the guidelines, so every check that
-- decides whether to offer posting (feeds, threads, groups) agrees. The
-- guidelines stay readable; nothing has to be accepted.
create or replace function community.has_acked(p_profile uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_profile is not null;
$$;

-- ---------------------------------------------------------------------------
-- Content publishing
-- ---------------------------------------------------------------------------
create or replace function public.media_admin_item_status(p_id uuid, p_action text, p_publish_at timestamptz, p_expires_at timestamptz, p_confirm text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := media.require_cap('content.publish');
  i media.items;
  v_missing text;
  v_at timestamptz;
begin
  select * into i from media.items where id = p_id for update;
  if i.id is null then
    raise exception 'Content not found.' using errcode = 'P0002';
  end if;
  if p_action = 'publish' then
    if i.status = 'archived' then
      raise exception 'Restore this item before publishing it.' using errcode = '22023';
    end if;
    if char_length(btrim(i.title)) < 3 or i.title = 'Untitled' then
      raise exception 'Give it a title before publishing.' using errcode = '22023';
    end if;
    if i.kind = 'episode' and not exists (select 1 from media.item_media where item_id = i.id and role = 'audio') then
      raise exception 'Attach the episode''s audio before publishing.' using errcode = '22023';
    end if;
    if i.kind = 'video' and not exists (select 1 from media.item_media im join media.assets a on a.id = im.asset_id
                                         where im.item_id = i.id and im.role = 'video' and a.status = 'ready') then
      raise exception 'Choose the video before publishing.' using errcode = '22023';
    end if;
    -- Files still uploading or processing can't be served yet.
    select string_agg(a.title, ', ' order by a.title) into v_missing
      from media.item_media im join media.assets a on a.id = im.asset_id
     where im.item_id = i.id and a.status <> 'ready';
    if v_missing is not null then
      raise exception 'These files aren''t ready yet: %.', v_missing using errcode = '22023';
    end if;
    if not media.thread_fits(i.discussion_thread_id, i.audience, i.group_id) then
      raise exception 'The linked discussion would reach people outside this content''s audience.' using errcode = '22023';
    end if;
    v_at := coalesce(p_publish_at, now());
    if p_expires_at is not null and p_expires_at <= v_at then
      raise exception 'The expiry time must be after the publish time.' using errcode = '22023';
    end if;
    if i.audience = 'public' then
      update media.assets a
         set public_ok = true, updated_at = now()
       where not a.public_ok
         and (a.id = i.cover_asset_id
              or exists (select 1 from media.item_media im where im.item_id = i.id and im.asset_id = a.id and not im.members_only));
    end if;
    update media.items
       set status = case when v_at > now() then 'scheduled'::media.pub_status else 'published'::media.pub_status end,
           publish_at = v_at, expires_at = p_expires_at,
           first_published_at = coalesce(first_published_at, v_at),
           updated_by = v_uid, updated_at = now()
     where id = i.id
    returning * into i;
  elsif p_action = 'unpublish' then
    update media.items set status = 'draft', updated_by = v_uid, updated_at = now() where id = i.id returning * into i;
  elsif p_action = 'archive' then
    update media.items set status = 'archived', archived_at = now(), featured = false, book_current = false,
                           updated_by = v_uid, updated_at = now()
     where id = i.id returning * into i;
  elsif p_action = 'restore' then
    update media.items set status = 'draft', archived_at = null, updated_by = v_uid, updated_at = now()
     where id = i.id and status = 'archived' returning * into i;
  elsif p_action = 'expiry' then
    if p_expires_at is not null and i.publish_at is not null and p_expires_at <= i.publish_at then
      raise exception 'The expiry time must be after the publish time.' using errcode = '22023';
    end if;
    update media.items set expires_at = p_expires_at, updated_by = v_uid, updated_at = now() where id = i.id returning * into i;
  else
    raise exception 'Unknown action.' using errcode = '22023';
  end if;
  perform media.audit('media.item_' || p_action, 'media_item', i.id,
                      jsonb_build_object('kind', i.kind, 'state', media.item_state(i), 'audience', i.audience));
  return jsonb_build_object('id', i.id, 'state', media.item_state(i));
end;
$$;

-- ---------------------------------------------------------------------------
-- Media library and podcast feed: no rights confirmation
-- ---------------------------------------------------------------------------
create or replace function public.media_admin_asset_update(p_id uuid, p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := media.require_cap('media.manage');
  a media.assets;
  v_fields text[] := array(select jsonb_object_keys(p));
  v_rights media.rights;
begin
  select * into a from media.assets where id = p_id and status <> 'removed' for update;
  if a.id is null then
    raise exception 'File not found.' using errcode = 'P0002';
  end if;
  v_rights := coalesce(nullif(p ->> 'rights', '')::media.rights, a.rights);
  update media.assets
     set title = case when p ? 'title' then left(coalesce(nullif(btrim(p ->> 'title'), ''), title), 160) else title end,
         alt_text = case when p ? 'alt_text' then nullif(left(btrim(p ->> 'alt_text'), 500), '') else alt_text end,
         transcript = case when p ? 'transcript' and kind in ('audio', 'video', 'external_video')
                           then nullif(left(p ->> 'transcript', 200000), '') else transcript end,
         label = case when p ? 'label' and kind = 'captions' then nullif(left(btrim(p ->> 'label'), 60), '') else label end,
         language = case when p ? 'language' and kind = 'captions' then coalesce(nullif(p ->> 'language', ''), language) else language end,
         rights = v_rights,
         source = case when p ? 'source' then nullif(left(btrim(p ->> 'source'), 300), '') else source end,
         attribution = case when p ? 'attribution' then nullif(left(btrim(p ->> 'attribution'), 300), '') else attribution end,
         rights_notes = case when p ? 'rights_notes' then nullif(left(btrim(p ->> 'rights_notes'), 1000), '') else rights_notes end,
         rights_confirmed_at = case when (p ->> 'confirm_rights')::boolean and v_rights <> 'unknown' then now()
                                    when v_rights = 'unknown' or v_rights is distinct from a.rights then null
                                    else rights_confirmed_at end,
         rights_confirmed_by = case when (p ->> 'confirm_rights')::boolean and v_rights <> 'unknown' then v_uid
                                    when v_rights = 'unknown' or v_rights is distinct from a.rights then null
                                    else rights_confirmed_by end,
         public_ok = case when p ? 'public_ok' then coalesce((p ->> 'public_ok')::boolean, false) else public_ok end,
         updated_at = now()
   where id = a.id
  returning * into a;
  perform media.audit('media.asset_updated', 'media_asset', a.id, jsonb_build_object('fields', v_fields));
  return jsonb_build_object('id', a.id, 'public_ok', a.public_ok, 'rights', a.rights);
end;
$$;

create or replace function media.feed_episode_ok(i media.items, s media.shows)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select i.kind = 'episode' and i.show_id = s.id and i.audience = 'public'
     and media.is_live(i.status, i.publish_at, i.expires_at)
     and s.public_feed and s.kind = 'church' and s.status = 'published' and s.audience = 'public'
     and exists (select 1 from media.item_media im join media.assets a on a.id = im.asset_id
                  where im.item_id = i.id and im.role = 'audio' and not im.members_only
                    and a.status = 'ready' and a.public_ok);
$$;

-- A public show's artwork reaches visitors without a separate approval.
create function media.show_artwork_public()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.audience = 'public' and new.artwork_asset_id is not null then
    update media.assets set public_ok = true, updated_at = now() where id = new.artwork_asset_id and not public_ok;
  end if;
  return new;
end;
$$;
revoke execute on function media.show_artwork_public() from public, anon, authenticated, service_role;

create trigger shows_artwork_public
  after insert or update of audience, artwork_asset_id on media.shows
  for each row execute function media.show_artwork_public();

-- ---------------------------------------------------------------------------
-- Gallery: member photos publish on upload
-- ---------------------------------------------------------------------------
-- Unchanged from 20261025000200 except that a member may also store the
-- published copies of their own photo while it's being processed.
create or replace function public.media_can_write_object(p_bucket text, p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null or not media.is_member(v_uid) then
    return false;
  end if;
  if p_bucket = 'media' then
    if p_name like 'assets/%' then
      return public.has_capability('media.manage') and exists (
        select 1 from media.assets a
         where a.status in ('uploading', 'processing') and a.created_by = v_uid
           and (p_name = a.upload_path or p_name like 'assets/' || a.id::text || '/%'));
    elsif p_name like 'gallery/%' then
      return (public.has_capability('gallery.moderate') and exists (
               select 1 from media.photos ph
                where ph.status in ('pending', 'approved', 'hidden')
                  and p_name like 'gallery/' || ph.album_id::text || '/' || ph.id::text || '/%'))
          or exists (
               select 1 from media.photos ph
                where ph.uploader_id = v_uid and ph.status = 'processing'
                  and p_name like 'gallery/' || ph.album_id::text || '/' || ph.id::text || '/%');
    end if;
    return false;
  elsif p_bucket = 'media-uploads' then
    return exists (
      select 1 from media.photos ph
       where ph.uploader_id = v_uid
         and ((ph.status = 'uploading' and p_name = ph.original_path)
              or (ph.status = 'processing' and p_name like 'photos/' || v_uid::text || '/' || ph.id::text || '/review-%')));
  end if;
  return false;
end;
$$;

-- Copies stored under gallery/<album>/<photo>/ in the `media` bucket publish
-- the photo at once. Review copies under photos/ (an app from before this
-- migration) still wait for a moderator as before.
create or replace function public.media_photo_ready(p_id uuid, p_display text, p_thumb text, p_width integer, p_height integer, p_size bigint,
                                                    p_hash text, p_caption text, p_alt text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := media.require_member();
  ph media.photos;
  a media.albums;
  v_prefix text;
  v_published boolean;
begin
  select * into ph from media.photos where id = p_id and uploader_id = v_uid for update;
  if ph.id is null or ph.status <> 'processing' then
    raise exception 'Not found.' using errcode = 'P0002';
  end if;
  select * into a from media.albums where id = ph.album_id;
  if not media.album_visible(a, v_uid) or not a.uploads_open then
    raise exception 'This album isn''t accepting photos right now.' using errcode = '22023';
  end if;
  v_published := p_display like 'gallery/%';
  if v_published then
    v_prefix := 'gallery/' || ph.album_id || '/' || ph.id || '/';
    if p_display not like v_prefix || '%' or p_thumb not like v_prefix || '%'
       or media.object_meta('media', p_display) is null or media.object_meta('media', p_thumb) is null then
      raise exception 'The processed photo wasn''t found.' using errcode = '22023';
    end if;
  else
    v_prefix := 'photos/' || v_uid || '/' || ph.id || '/review-';
    if p_display not like v_prefix || '%' or p_thumb not like v_prefix || '%'
       or media.object_meta('media-uploads', p_display) is null or media.object_meta('media-uploads', p_thumb) is null then
      raise exception 'The processed photo wasn''t found.' using errcode = '22023';
    end if;
  end if;
  if p_hash is not null and exists (select 1 from media.photos x
                                     where x.album_id = ph.album_id and x.content_hash = p_hash and x.id <> ph.id
                                       and x.status in ('processing', 'pending', 'approved', 'hidden')) then
    -- The app then marks the upload failed and deletes its copies.
    raise exception 'This photo is already in the album.' using errcode = '22023';
  end if;
  if v_published then
    update media.photos
       set status = 'approved', minors = 'none', display_path = p_display, thumb_path = p_thumb,
           review_display_path = null, review_thumb_path = null, original_path = null,
           width = p_width, height = p_height, size_bytes = coalesce(p_size, size_bytes), content_hash = p_hash,
           caption = left(btrim(coalesce(p_caption, '')), 500), alt_text = left(btrim(coalesce(p_alt, '')), 500),
           approved_at = now(), error = null,
           sort_order = coalesce((select max(sort_order) + 1 from media.photos where album_id = ph.album_id and status in ('approved', 'hidden')), 0),
           updated_at = now()
     where id = ph.id
    returning * into ph;
  else
    update media.photos
       set status = 'pending', review_display_path = p_display, review_thumb_path = p_thumb, original_path = null,
           width = p_width, height = p_height, size_bytes = coalesce(p_size, size_bytes), content_hash = p_hash,
           caption = left(btrim(coalesce(p_caption, '')), 500), alt_text = left(btrim(coalesce(p_alt, '')), 500),
           error = null, updated_at = now()
     where id = ph.id
    returning * into ph;
  end if;
  return jsonb_build_object('id', ph.id, 'status', ph.status);
end;
$$;

-- Unchanged from 20261109000200 except that the video is published at once.
create or replace function public.media_admin_album_video_add(p_album uuid, p_asset uuid, p_provider text, p_ref text, p_hash text, p_url text, p_title text, p_caption text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := media.require_cap('gallery.moderate');
  al media.albums;
  a media.assets;
  v_asset uuid := p_asset;
  v_id uuid;
begin
  select * into al from media.albums where id = p_album for update;
  if al.id is null then
    raise exception 'Album not found.' using errcode = 'P0002';
  end if;
  if al.status = 'archived' then
    raise exception 'Restore the album before adding videos.' using errcode = '22023';
  end if;
  if v_asset is null then
    v_asset := (media.external_video_upsert(v_uid, p_provider, p_ref, p_hash, p_url, p_title) ->> 'id')::uuid;
  end if;
  select * into a from media.assets where id = v_asset;
  if a.id is null or a.status <> 'ready' or a.kind not in ('video', 'external_video') then
    raise exception 'Choose a ready video.' using errcode = '22023';
  end if;
  if exists (select 1 from media.photos where album_id = al.id and asset_id = a.id and status in ('pending', 'approved', 'hidden')) then
    raise exception 'This video is already in the album.' using errcode = '22023';
  end if;
  insert into media.photos (album_id, uploader_id, status, kind, asset_id, caption, permission_confirmed, client_key,
                            minors, reviewed_by, reviewed_at, approved_at, sort_order)
  values (al.id, v_uid, 'approved', 'video', a.id, left(btrim(coalesce(p_caption, '')), 500), true, gen_random_uuid(),
          'none', v_uid, now(), now(),
          coalesce((select max(sort_order) + 1 from media.photos where album_id = al.id and status in ('approved', 'hidden')), 0))
  returning id into v_id;
  perform media.mod_log('video.added', v_id, al.id);
  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Youth activities: publish without a typed confirmation or cover description
-- ---------------------------------------------------------------------------
create or replace function public.youth_admin_activity_status(p_id uuid, p_action text, p_confirm text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := youth.require_cap('youth.activities');
  a youth.activities;
  d youth.activity_versions;
  x youth.activity_assets;
begin
  select * into a from youth.activities where id = p_id for update;
  if a.id is null then
    raise exception 'Not found.' using errcode = 'P0002';
  end if;
  select * into d from youth.activity_versions where activity_id = a.id and state in ('draft', 'preview') for update;

  if p_action in ('ready', 'unready') then
    if d.id is null or a.status = 'archived' then
      raise exception 'There is no draft to change.' using errcode = '22023';
    end if;
    update youth.activity_versions set state = case when p_action = 'ready' then 'preview' else 'draft' end, updated_by = v_uid where id = d.id;
    if a.status in ('draft', 'preview') then
      update youth.activities set status = case when p_action = 'ready' then 'preview' else 'draft' end, updated_by = v_uid where id = a.id;
    end if;

  elsif p_action = 'publish' then
    if d.id is null or a.status = 'archived' then
      raise exception 'There is no draft to publish.' using errcode = '22023';
    end if;
    if d.cover_asset_id is not null then
      select * into x from youth.activity_assets where id = d.cover_asset_id;
      if x.status <> 'active' then
        raise exception 'The cover artwork was removed. Choose another before publishing.' using errcode = '22023';
      end if;
    end if;
    update youth.activity_versions set state = 'retired', retired_at = now() where activity_id = a.id and state = 'published';
    update youth.activity_versions
       set state = 'published', published_by = v_uid, published_at = now(),
           cover_alt = case when cover_decorative then '' else coalesce(nullif(btrim(cover_alt), ''),
                         (select y.alt from youth.activity_assets y where y.id = cover_asset_id), '') end
     where id = d.id;
    update youth.activities
       set status = 'published', published_version_id = d.id, updated_by = v_uid, first_published_at = coalesce(first_published_at, now())
     where id = a.id;
    perform youth.audit('youth.activity_published', 'youth_activity', a.id, jsonb_build_object('version', d.version));

  elsif p_action = 'archive' then
    if coalesce(p_confirm, '') <> 'archive' then
      raise exception 'Type "archive" to confirm.' using errcode = '22023';
    end if;
    if a.status = 'archived' then
      return jsonb_build_object('status', a.status);
    end if;
    update youth.activities set status = 'archived', archived_at = now(), updated_by = v_uid where id = a.id;
    perform youth.audit('youth.activity_archived', 'youth_activity', a.id, '{}'::jsonb);

  elsif p_action = 'restore' then
    if a.status <> 'archived' then
      raise exception 'This activity isn''t archived.' using errcode = '22023';
    end if;
    update youth.activities
       set status = case when published_version_id is not null then 'published'
                         when d.state = 'preview' then 'preview' else 'draft' end,
           archived_at = null, updated_by = v_uid
     where id = a.id;
    perform youth.audit('youth.activity_restored', 'youth_activity', a.id, '{}'::jsonb);

  elsif p_action = 'discard_draft' then
    if d.id is null or a.published_version_id is null then
      raise exception 'Only an unpublished change to a published activity can be discarded.' using errcode = '22023';
    end if;
    delete from youth.activity_versions where id = d.id;

  else
    raise exception 'Unknown action.' using errcode = '22023';
  end if;
  select * into a from youth.activities where id = p_id;
  return jsonb_build_object('status', a.status, 'published_version_id', a.published_version_id);
end;
$$;

-- =========================================================================
-- Post-checks
-- =========================================================================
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
