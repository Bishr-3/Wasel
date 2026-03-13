-- =====================================================
-- Fix admin/supervisor in-app notifications
-- Migration: 026_fix_admin_notifications.sql
-- Purpose: Ensure supervisors and admins who exist only in
-- admin_users (not in public.users) still receive in-app
-- notifications when new orders are created.
-- =====================================================

BEGIN;

-- 1. Drop the foreign key constraint on notifications.user_id so that
--    admin_users IDs (which may not exist in public.users) can be used.
DO $$
DECLARE
  fk_name text;
BEGIN
  SELECT tc.constraint_name INTO fk_name
  FROM information_schema.table_constraints tc
  JOIN information_schema.key_column_usage kcu
    ON tc.constraint_name = kcu.constraint_name
    AND tc.table_schema = kcu.table_schema
  WHERE tc.constraint_type = 'FOREIGN KEY'
    AND tc.table_schema = 'public'
    AND tc.table_name = 'notifications'
    AND kcu.column_name = 'user_id'
  LIMIT 1;

  IF fk_name IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.notifications DROP CONSTRAINT %I', fk_name);
    RAISE NOTICE 'Dropped FK constraint % on notifications.user_id', fk_name;
  END IF;
END $$;

-- 2. Update the trigger function to also insert notifications for
--    admin_users who have supervisor/admin roles.
CREATE OR REPLACE FUNCTION public.notify_admins_on_new_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_title text;
  v_message text;
  v_link text;
BEGIN
  v_title := 'طلب جديد في النظام';
  v_message := format('تم إنشاء الطلب %s', COALESCE(NEW.order_number, NEW.id::text));
  v_link := '/TrackOrder?order=' || COALESCE(NEW.order_number, NEW.id::text);

  -- Notify staff from public.users table
  INSERT INTO public.notifications (
    user_id, title, message, type, is_read, link, created_at
  )
  SELECT
    u.id, v_title, v_message, 'new_order', false, v_link, now()
  FROM public.users u
  WHERE lower(COALESCE(u.role, '')) IN ('admin', 'super_admin', 'support', 'operator', 'supervisor');

  -- Also notify staff from admin_users table who may not exist in public.users
  INSERT INTO public.notifications (
    user_id, title, message, type, is_read, link, created_at
  )
  SELECT
    au.id, v_title, v_message, 'new_order', false, v_link, now()
  FROM public.admin_users au
  WHERE lower(COALESCE(au.role, '')) IN ('admin', 'super_admin', 'support', 'operator', 'supervisor')
    AND COALESCE(au.is_active, true) = true
    AND au.id NOT IN (
      SELECT u.id FROM public.users u
      WHERE lower(COALESCE(u.role, '')) IN ('admin', 'super_admin', 'support', 'operator', 'supervisor')
    );

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_admins_on_new_order ON public.orders;
CREATE TRIGGER trg_notify_admins_on_new_order
AFTER INSERT ON public.orders
FOR EACH ROW
EXECUTE FUNCTION public.notify_admins_on_new_order();

COMMIT;
