-- Update server-side push deep links to the current AYSER production domain.
do $$
declare r record; v_definition text;
begin
  for r in select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.prokind='f' and p.prosrc like '%https://tasairati-dz.vercel.app%'
  loop
    v_definition := replace(pg_get_functiondef(r.oid),'https://tasairati-dz.vercel.app','https://ayser-dz.vercel.app');
    execute v_definition;
  end loop;
end $$;
