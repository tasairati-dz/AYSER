alter table public.daily_market_ads
  add column if not exists image_urls jsonb not null default '[]'::jsonb;

alter table public.flash_deals
  add column if not exists image_urls jsonb not null default '[]'::jsonb;

alter table public.daily_market_ads
  drop constraint if exists daily_market_ads_image_urls_limit,
  add constraint daily_market_ads_image_urls_limit
    check (jsonb_typeof(image_urls) = 'array' and jsonb_array_length(image_urls) <= 10);

alter table public.flash_deals
  drop constraint if exists flash_deals_image_urls_limit,
  add constraint flash_deals_image_urls_limit
    check (jsonb_typeof(image_urls) = 'array' and jsonb_array_length(image_urls) <= 10);

-- Preserve all existing single-image records as the first gallery item.
update public.daily_market_ads
set image_urls = jsonb_build_array(coalesce(image_data, image_url))
where jsonb_array_length(image_urls) = 0
  and coalesce(image_data, image_url) is not null
  and coalesce(image_data, image_url) <> '';

update public.flash_deals
set image_urls = jsonb_build_array(image_url)
where jsonb_array_length(image_urls) = 0
  and image_url is not null
  and image_url <> '';
