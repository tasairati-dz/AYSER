-- Apply Supabase's recommended init-plan pattern to RLS predicates.
-- This preserves each policy's roles, command, permissiveness, USING, and WITH CHECK.
DO $$
DECLARE
  pol record;
  v_using text;
  v_check text;
BEGIN
  FOR pol IN
    SELECT *
    FROM pg_policies
    WHERE schemaname = 'public'
      AND (
        position('auth.uid()' in coalesce(qual, '')) > 0
        OR position('auth.uid()' in coalesce(with_check, '')) > 0
      )
      AND coalesce(qual, '') NOT LIKE '%( SELECT auth.uid()%'
  LOOP
    v_using := CASE
      WHEN pol.qual IS NULL THEN NULL
      ELSE replace(pol.qual, 'auth.uid()', '(select auth.uid())')
    END;
    v_check := CASE
      WHEN pol.with_check IS NULL THEN NULL
      ELSE replace(pol.with_check, 'auth.uid()', '(select auth.uid())')
    END;

    EXECUTE format('DROP POLICY %I ON %I.%I',
      pol.policyname, pol.schemaname, pol.tablename);

    EXECUTE format(
      'CREATE POLICY %I ON %I.%I AS %s FOR %s TO %s%s%s',
      pol.policyname,
      pol.schemaname,
      pol.tablename,
      pol.permissive,
      pol.cmd,
      array_to_string(pol.roles, ', '),
      CASE WHEN v_using IS NOT NULL THEN format(' USING (%s)', v_using) ELSE '' END,
      CASE WHEN v_check IS NOT NULL THEN format(' WITH CHECK (%s)', v_check) ELSE '' END
    );
  END LOOP;
END
$$;
