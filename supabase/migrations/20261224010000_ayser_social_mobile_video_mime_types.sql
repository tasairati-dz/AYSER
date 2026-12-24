-- Permit common mobile video formats in the private AYSER social-media bucket.
update storage.buckets
set allowed_mime_types = (
  select array_agg(distinct mime_type order by mime_type)
  from unnest(
    coalesce(allowed_mime_types, array[]::text[])
    || array['video/quicktime','video/x-m4v','video/3gpp']::text[]
  ) as mime_type
)
where id = 'social-media';
